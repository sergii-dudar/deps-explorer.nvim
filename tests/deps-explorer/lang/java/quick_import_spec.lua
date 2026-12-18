local helper = require("reef.spec_helper")

--- The public API with the real Java module and the real core: only Neovim, jdtls and ripgrep are test doubles.
describe("deps-explorer quick import in Java", function()
    local explorer
    local state
    local classpath
    local classpath_of
    local module_of
    local directories
    local rg_calls
    local grep_pickers

    local GUAVA = "/Users/me/.m2/repository/com/google/guava/guava/33.0/guava-33.0"
    local match_line =
        '/repo/module/src/main/java/com/acme/Constants.java:3:    public static final String REQUEST_ID = "x";'

    --- Unload the plugin, so each test starts without options and loaded sources.
    local function unload_plugin()
        for name in pairs(package.loaded) do
            if name == "deps-explorer" or name:match("^deps%-explorer%.") then
                package.loaded[name] = nil
            end
        end
    end

    --- Complete the captured ripgrep run with a canned result.
    ---@param result { code: integer, stdout?: string, stderr?: string }
    local function finish_rg(result)
        assert.are.equal(1, #rg_calls)
        rg_calls[1].on_exit(result)
    end

    before_each(function()
        _, state = helper.reset_vim()
        unload_plugin()
        rg_calls, grep_pickers = {}, {}
        classpath = { GUAVA .. ".jar" }
        classpath_of, module_of = {}, {}
        directories = { ["/repo/module/src/main/java"] = true, [GUAVA .. "-sources"] = true }

        -- Cursor on `REQUEST_ID` in a main-scope Java buffer.
        vim.bo[1].filetype = "java"
        state.buffer_names[1] = "/repo/module/src/main/java/com/acme/app/Foo.java"
        state.buffer_lines[1] = { "package com.acme.app;", "", "class Foo { String id = REQUEST_ID; }" }
        state.current_line = state.buffer_lines[1][3]
        state.cursor = { 3, 24 }

        vim.fn.isdirectory = function(path)
            return directories[path] and 1 or 0
        end
        vim.schedule_wrap = function(callback)
            return callback
        end
        vim.system = function(command, _, on_exit)
            table.insert(rg_calls, { command = command, on_exit = on_exit })
        end
        _G.Snacks = {
            picker = {
                grep = function(opts)
                    table.insert(grep_pickers, opts)
                end,
            },
        }
        helper.stub_module(
            "reef.ui.spinner",
            { start = function() end, stop = function() end, cancel = function() end }
        )
        helper.stub_module("reef.java.classpath", {
            get_classpath_for_main_method_table = function(opts)
                return classpath_of[opts.bufnr] or classpath
            end,
        })
        helper.stub_module("reef.java.common", {
            get_buffer_project_path = function(bufnr)
                return module_of[bufnr] or "/repo/module"
            end,
            is_test_file = function()
                return false
            end,
            file_to_fqcn = function(file)
                return file:match("Constants%.java$") and "com.acme.Constants" or nil
            end,
        })
        explorer = require("deps-explorer")
        explorer.setup({ java = { import = { preferred_main = { "com.google.guava" } } } })
    end)

    after_each(function()
        _G.Snacks = nil
        unload_plugin()
        helper.clear_stub_modules({ "reef.java.classpath", "reef.java.common", "reef.ui.spinner" })
    end)

    it("loads the dependencies, searches the module and the preferred ones and adds the import", function()
        -- when
        explorer.quick_import()
        finish_rg({ code = 0, stdout = match_line .. "\n" })

        -- then
        local command = rg_calls[1].command
        assert.are.equal("/repo/module/src/main/java", command[#command - 1])
        assert.are.equal(GUAVA .. "-sources", command[#command])
        assert.are.same({
            "package com.acme.app;",
            "",
            "import static com.acme.Constants.REQUEST_ID;",
            "",
            "class Foo { String id = REQUEST_ID; }",
        }, state.buffer_lines[1])
        assert.are.equal(
            "[Static Import] Added: import static com.acme.Constants.REQUEST_ID;",
            state.notifications[1].message
        )
        assert.are.same({}, grep_pickers)
        assert.is_true(explorer.is_loaded())
    end)

    it("searches only the module when jdtls gives no classpath", function()
        -- given
        classpath = nil

        -- when
        explorer.quick_import()
        finish_rg({ code = 0, stdout = match_line .. "\n" })

        -- then
        assert.are.equal("/repo/module/src/main/java", rg_calls[1].command[#rg_calls[1].command])
        assert.are.equal("import static com.acme.Constants.REQUEST_ID;", state.buffer_lines[1][3])
        assert.are.equal("[Deps Explorer] Failed to get classpath from jdtls", state.notifications[1].message)
        assert.are.equal(
            "[Static Import] Dependency sources unavailable, searching module sources only",
            state.notifications[2].message
        )
        assert.are.same({}, grep_pickers)
    end)

    it("opens the static import picker over all dependencies when nothing matches", function()
        -- when
        explorer.quick_import()
        finish_rg({ code = 1, stdout = "" })

        -- then
        assert.are.equal(1, #grep_pickers)
        assert.are.equal("Static Import Search", grep_pickers[1].title)
        assert.are.equal("*.java", grep_pickers[1].glob)
        assert.are.same({ "/repo/module/src/main/java", GUAVA .. "-sources" }, grep_pickers[1].dirs)
        assert.are.equal(3, #state.buffer_lines[1])
    end)

    it("follows a new preferred list after a reset", function()
        -- given
        explorer.load_sources()
        explorer.quick_import()
        explorer.setup({ java = { import = { preferred_main = {} } } })

        -- when
        explorer.reset()
        rg_calls = {}
        explorer.quick_import()

        -- then
        local command = rg_calls[1].command
        assert.are.equal("/repo/module/src/main/java", command[#command])
    end)

    it("keeps the dependencies of two Maven modules apart", function()
        -- given
        local ASSERTJ = "/Users/me/.m2/repository/org/assertj/assertj-core/3.25.1/assertj-core-3.25.1"
        for _, dir in ipairs({ "/repo/module/src", "/repo/api/src", ASSERTJ .. "-sources" }) do
            directories[dir] = true
        end
        vim.bo[1].buftype = "" -- as Neovim has it for a file
        vim.bo[2].filetype, vim.bo[2].buftype = "java", ""
        state.buffer_names[2] = "/repo/api/src/main/java/com/acme/api/Api.java"
        module_of[2] = "/repo/api"
        classpath_of[2] = { ASSERTJ .. ".jar" }

        -- when
        explorer.load_sources({ bufnr = 1 })
        local second_loaded_early = explorer.is_loaded(2)
        explorer.load_sources({ bufnr = 2 })

        -- then
        assert.is_false(second_loaded_early)
        assert.is_true(explorer.is_loaded(1))
        assert.is_true(explorer.is_loaded(2))
        assert.are.same({ GUAVA .. "-sources" }, explorer.get_source_dirs_all(nil, 1))
        assert.are.same({ ASSERTJ .. "-sources" }, explorer.get_source_dirs_all(nil, 2))
    end)
end)
