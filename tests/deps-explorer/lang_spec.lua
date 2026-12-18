local helper = require("reef.spec_helper")

--- The choice of the language, with a test double in place of the Java module.
describe("deps-explorer.lang", function()
    local JAVA = "deps-explorer.lang.java"
    local SOURCES = "deps-explorer.sources"
    local lang
    local state
    local java
    local java_project_buffers
    local module_of
    local active
    local loaded_roots

    --- Describe a buffer as Neovim does for a normal file: with an empty buftype.
    ---@param bufnr integer
    ---@param name string
    ---@param filetype string
    local function file_buffer(bufnr, name, filetype)
        state.buffer_names[bufnr] = name
        vim.bo[bufnr].filetype = filetype
        vim.bo[bufnr].buftype = ""
    end

    before_each(function()
        _, state = helper.reset_vim()
        java_project_buffers, module_of, loaded_roots, active = {}, {}, {}, nil
        java = {
            name = "Java",
            detect = function(bufnr)
                return java_project_buffers[bufnr] == true
            end,
            project_root = function(bufnr)
                return module_of[bufnr]
            end,
        }
        helper.stub_module(JAVA, java)
        --- The sources of the modules in `loaded_roots` are loaded; their dependencies are under /deps/<module name>.
        helper.stub_module(SOURCES, {
            active_root = function(language)
                assert.are.equal(java, language)
                return active
            end,
            is_loaded = function(ctx)
                return loaded_roots[ctx.root or "none"] == true
            end,
            is_dependency_file = function(ctx, file)
                return ctx.root ~= nil and vim.startswith(file, "/deps" .. ctx.root .. "/")
            end,
        })
        lang = helper.reload("deps-explorer.lang")
        state.current_buf = 4
    end)

    after_each(function()
        helper.clear_stub_modules({ "deps-explorer.lang", JAVA, SOURCES })
    end)

    it("takes the language of the filetype without a project check", function()
        -- given
        vim.bo[7].filetype = "java"
        java.detect = function()
            error("the filetype is enough")
        end

        -- when
        local language = lang.resolve(7)

        -- then
        assert.are.equal(java, language)
        assert.are.equal("java", language.id)
    end)

    it("finds the language of the project for other buffers, such as a build file", function()
        -- given
        vim.bo[7].filetype = "xml"
        java_project_buffers[7] = true
        vim.bo[8].filetype = "xml"

        -- when / then
        assert.are.equal(java, lang.resolve(7))
        assert.is_nil(lang.resolve(8))
    end)

    it("uses the current buffer by default", function()
        -- given
        vim.bo[4].filetype = "java"

        -- when
        local ctx = lang.context()

        -- then
        assert.are.equal(java, lang.resolve())
        assert.are.same({ bufnr = 4, lang = java }, ctx)
        assert.are.same({}, state.notifications)
    end)

    it("builds the context of the given buffer, not of the current one", function()
        -- given
        vim.bo[7].filetype = "java"

        -- when
        local ctx = lang.context(7)

        -- then
        assert.are.same({ bufnr = 7, lang = java }, ctx)
        assert.are.same({}, state.notifications)
    end)

    it("tells the user when no language supports the buffer, but not for a question of another tool", function()
        -- when
        local found = lang.find_context(9)
        local messages_after_question = #state.notifications
        local ctx = lang.context(9)

        -- then
        assert.is_nil(found)
        assert.are.equal(0, messages_after_question)
        assert.is_nil(ctx)
        assert.are.same({
            { message = "[Deps Explorer] No supported language for this buffer", level = vim.log.levels.WARN },
        }, state.notifications)
    end)

    it("takes the language with loaded sources for a buffer without a language and a project", function()
        -- given: a file of a dependency that was opened as a plain file, and a file above the modules
        file_buffer(7, "/deps/repo/app/lib/schema.xml", "xml")
        file_buffer(8, "/repo/README.md", "markdown")

        -- when
        local nothing_loaded = { lang.resolve(7), lang.resolve(8) }
        active = "/repo/app"
        local module_not_loaded = { lang.resolve(7), lang.resolve(8) }
        loaded_roots["/repo/app"] = true

        -- then: only the module of the last command counts
        assert.are.same({}, nothing_loaded)
        assert.are.same({}, module_not_loaded)
        assert.are.equal(java, lang.resolve(7))
        assert.are.equal(java, lang.resolve(8))
        assert.are.same({ bufnr = 7, lang = java, root = "/repo/app" }, lang.find_context(7))
        assert.are.same({ bufnr = 8, lang = java, root = "/repo/app" }, lang.context(8))
        assert.are.same({}, state.notifications)
    end)

    it("knows the source files of a language by their filetype", function()
        -- given
        vim.bo[7].filetype = "java"
        vim.bo[8].filetype = "yaml"
        local language = lang.resolve(7)

        -- when / then
        assert.is_true(lang.is_source_buffer(language, 7))
        assert.is_false(lang.is_source_buffer(language, 8))
        assert.is_false(lang.is_source_buffer({ id = "unknown" }, 7))
    end)

    describe("project module of a buffer", function()
        --- Return the project module that the commands of a buffer use.
        ---@param bufnr integer
        ---@return string|nil
        local function root_of(bufnr)
            return lang.find_context(bufnr).root
        end

        before_each(function()
            file_buffer(7, "/repo/app/src/App.java", "java")
            module_of[7] = "/repo/app"
            file_buffer(8, "/repo/api/src/Api.java", "java")
            module_of[8] = "/repo/api"
        end)

        it("is the module of a source file, also when the last command was in another module", function()
            -- when
            local first = root_of(7)
            active = "/repo/api"
            loaded_roots["/repo/api"] = true

            -- then
            assert.are.equal("/repo/app", first)
            assert.are.equal("/repo/app", root_of(7))
            assert.are.equal("/repo/api", root_of(8))
        end)

        it("is the module of the last command for a buffer that is not a file of a project", function()
            -- given
            active = "/repo/api"
            for bufnr, name in pairs({
                [10] = "jdt://contents/lib.jar/org.acme/Lib.class",
                [11] = "",
                [12] = "/repo/app/notes",
            }) do
                state.buffer_names[bufnr] = name
                vim.bo[bufnr].filetype = "java"
                vim.bo[bufnr].buftype = bufnr == 12 and "nofile" or ""
                module_of[bufnr] = "/repo/app" -- as vim.fs.root finds it from the working directory
            end

            -- when / then
            assert.are.equal("/repo/api", root_of(10))
            assert.are.equal("/repo/api", root_of(11))
            assert.are.equal("/repo/api", root_of(12))
        end)

        it("is the module of the last command for a file of one of its dependencies", function()
            -- given: an extracted source file can have a build file above it
            active = "/repo/api"
            file_buffer(10, "/deps/repo/api/lib/Lib.java", "java")
            module_of[10] = "/deps/repo/api/lib"
            file_buffer(11, "/deps/repo/app/lib/Lib.java", "java")

            -- when / then
            assert.are.equal("/repo/api", root_of(10))
            assert.are.equal("/repo/api", root_of(11)) -- in no module, so also the last one
        end)

        it("is unknown without a module and without an earlier command", function()
            -- given
            file_buffer(10, "/tmp/Scratch.java", "java")

            -- when / then
            assert.are.same({ bufnr = 10, lang = java }, lang.find_context(10))
        end)

        it("is the own module of a build file or a resource only when its sources are there", function()
            -- given: the language server is not attached to such a file, so it cannot load the sources
            file_buffer(10, "/repo/app/src/main/resources/application.yaml", "yaml")
            module_of[10] = "/repo/app"
            java_project_buffers[10] = true

            -- when
            local nothing_active = root_of(10)
            active = "/repo/api"
            local other_module_active = root_of(10)
            loaded_roots["/repo/app"] = true
            local own_module_loaded = root_of(10)

            -- then
            assert.are.equal("/repo/app", nothing_active)
            assert.are.equal("/repo/api", other_module_active)
            assert.are.equal("/repo/app", own_module_loaded)
        end)
    end)
end)
