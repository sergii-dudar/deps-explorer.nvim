local fake_lang = require("deps-explorer.fake_lang")
local helper = require("reef.spec_helper")

--- The public API: it resolves the language of the current buffer and hands over to the other modules.
describe("deps-explorer", function()
    local MODULES = {
        "deps-explorer",
        "deps-explorer.config",
        "deps-explorer.import",
        "deps-explorer.import.util",
        "deps-explorer.lang",
        "deps-explorer.picker",
        "deps-explorer.sources",
    }
    local explorer
    local state
    local lang
    local calls
    local unsupported
    local loaded

    --- Build a function that records its call and its arguments.
    ---@param name string
    ---@return fun(...)
    local function record(name)
        return function(...)
            table.insert(calls, { name, ... })
        end
    end

    before_each(function()
        _, state = helper.reset_vim()
        calls = {}
        unsupported = false
        loaded = true
        lang = fake_lang.new()
        state.current_buf = 5

        helper.stub_module("deps-explorer.config", { setup = record("config.setup") })
        helper.stub_module("deps-explorer.import", {
            quick_import = record("import.quick_import"),
            find = record("import.find"),
        })
        helper.stub_module("deps-explorer.import.util", { clear_preferred_cache = record("clear_preferred_cache") })
        --- Build the context of a buffer as `deps-explorer.lang` does: language and project module.
        ---@param bufnr? integer
        ---@return table|nil
        local function context(bufnr)
            bufnr = bufnr or state.current_buf
            return not unsupported and { bufnr = bufnr, lang = lang, root = "/repo/module-" .. bufnr } or nil
        end
        helper.stub_module("deps-explorer.lang", {
            resolve = function(bufnr)
                table.insert(calls, { "resolve", bufnr or "current" })
                return not unsupported and lang or nil
            end,
            context = context,
            find_context = function(bufnr)
                table.insert(calls, { "find_context", bufnr or "current" })
                return context(bufnr)
            end,
        })
        helper.stub_module("deps-explorer.picker", {
            find_files = record("picker.find_files"),
            grep = record("picker.grep"),
            explore = record("picker.explore"),
            reset = record("picker.reset"),
        })
        helper.stub_module("deps-explorer.sources", {
            load = record("sources.load"),
            reset = record("sources.reset"),
            is_loaded = function(ctx)
                return ctx.lang == lang and ctx.root == "/repo/module-8" and loaded
            end,
            get_dirs = function(ctx, scope)
                return { "filtered " .. ctx.lang.id .. " " .. ctx.root .. " " .. tostring(scope) }
            end,
            get_dirs_all = function(ctx, scope)
                return { "all " .. ctx.lang.id .. " " .. ctx.root .. " " .. tostring(scope) }
            end,
        })
        explorer = helper.reload("deps-explorer")
    end)

    after_each(function()
        helper.clear_stub_modules(MODULES)
    end)

    it("runs each command with the buffer and the language of the moment", function()
        -- when
        explorer.find_files()
        explorer.grep()
        explorer.explore()
        explorer.quick_import()
        explorer.find_import()

        -- then
        local ctx = { bufnr = 5, lang = lang, root = "/repo/module-5" }
        assert.are.same({
            { "picker.find_files", ctx },
            { "picker.grep", ctx },
            { "picker.explore", ctx },
            { "import.quick_import", ctx },
            { "import.find", ctx },
        }, calls)
    end)

    it("seeds grep_word with the word under the cursor, if there is one", function()
        -- given
        local word = "REQUEST_ID"
        vim.fn.expand = function(what)
            return what == "<cword>" and word or what
        end

        -- when
        explorer.grep_word()
        word = ""
        explorer.grep_word()

        -- then
        assert.are.equal("REQUEST_ID", calls[1][3])
        assert.is_nil(calls[2][3])
        assert.are.equal("picker.grep", calls[2][1])
    end)

    it("passes the options to the config", function()
        -- given
        local opts = { toy = { include = { "com.acme" } } }

        -- when
        explorer.setup(opts)

        -- then
        assert.are.same({ { "config.setup", opts } }, calls)
    end)

    it("loads the sources for the given buffer, or for the current one", function()
        -- given
        local opts = { bufnr = 8, on_done = function() end }

        -- when
        explorer.load_sources(opts)
        explorer.load_sources()

        -- then
        assert.are.same({ "sources.load", { bufnr = 8, lang = lang, root = "/repo/module-8" }, opts }, calls[1])
        assert.are.equal(5, calls[2][2].bufnr)
    end)

    it("gives the loaded state of the project module of a buffer to other tools", function()
        -- when / then
        assert.is_true(explorer.is_loaded(8))
        assert.is_false(explorer.is_loaded()) -- the module of the current buffer is not loaded
        assert.are.same({ "filtered toy /repo/module-8 main" }, explorer.get_source_dirs("main", 8))
        assert.are.same({ "all toy /repo/module-8 main" }, explorer.get_source_dirs_all("main", 8))
        assert.are.same({ "*.txt" }, explorer.get_exclude(8))
        assert.are.same({
            { "find_context", 8 },
            { "find_context", "current" },
            { "find_context", 8 },
            { "find_context", 8 },
            { "resolve", 8 },
        }, calls)
        assert.are.same({ "all toy /repo/module-5 nil" }, explorer.get_source_dirs_all())
        assert.are.same({ "filtered toy /repo/module-5 nil" }, explorer.get_source_dirs())
        loaded = false
        assert.is_false(explorer.is_loaded(8))
    end)

    it("does nothing for a buffer without a supported language", function()
        -- given
        unsupported = true
        local failed = 0

        -- when
        explorer.find_files()
        explorer.grep()
        explorer.grep_word()
        explorer.explore()
        explorer.quick_import()
        explorer.find_import()
        explorer.load_sources()
        explorer.load_sources({
            on_fail = function()
                failed = failed + 1
            end,
        })

        -- then
        assert.are.same({}, calls)
        assert.are.equal(1, failed)
        assert.is_false(explorer.is_loaded())
        assert.are.same({}, explorer.get_source_dirs())
        assert.are.same({}, explorer.get_source_dirs_all())
        assert.are.same({}, explorer.get_exclude())
    end)

    it("resets every cache, also with the user command", function()
        -- when
        explorer.reset()
        state.user_commands.DepsExplorerReset.callback()

        -- then
        local reset = { { "sources.reset" }, { "picker.reset" }, { "clear_preferred_cache" } }
        assert.are.same(vim.list_extend(vim.deepcopy(reset), reset), calls)
        assert.are.same(
            { message = "[Deps Explorer] Cache cleared. Will reload on next use.", level = vim.log.levels.INFO },
            state.notifications[1]
        )
    end)
end)
