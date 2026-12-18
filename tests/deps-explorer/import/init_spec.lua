local fake_lang = require("deps-explorer.fake_lang")
local helper = require("reef.spec_helper")

--- Quick import: ripgrep call, candidates, select menu and the fallback to the picker.
describe("deps-explorer.import", function()
    local import
    local config
    local state
    local lang
    local calls
    local ctx
    local deps_available
    local source_buffer
    local picker_states
    local rg_calls
    local selects
    local answer

    --- Finish the ripgrep run with a canned result.
    ---@param result { code: integer, stdout?: string, stderr?: string }
    local function finish_rg(result)
        assert.are.equal(1, #rg_calls)
        rg_calls[1].on_exit(result)
    end

    --- Finish the ripgrep run with these output lines.
    ---@param ... string
    local function rg_prints(...)
        finish_rg({ code = 0, stdout = table.concat({ ... }, "\n") .. "\n" })
    end

    --- Return the inserted import lines.
    ---@return string[]
    local function inserted()
        return vim.tbl_map(function(call)
            return call.line
        end, calls.insert)
    end

    --- Return the messages shown to the user, each with its level.
    ---@return string[]
    local function messages()
        return vim.tbl_map(function(notification)
            local level = notification.level == vim.log.levels.WARN and "WARN " or "INFO "
            return level .. notification.message
        end, state.notifications)
    end

    before_each(function()
        _, state = helper.reset_vim()
        deps_available = true
        picker_states, rg_calls, selects, answer = {}, {}, {}, nil

        state.buffer_names[1] = "/project-1/src/main/app.toy"
        state.buffer_lines[1] = { "go(1);" }
        state.current_line = "go(1);"
        state.cursor = { 1, 0 }
        vim.schedule_wrap = function(callback)
            return callback
        end
        vim.system = function(command, opts, on_exit)
            table.insert(rg_calls, { command = command, opts = opts, on_exit = on_exit })
        end
        vim.ui = {
            select = function(items, opts, on_choice)
                table.insert(selects, { prompt = opts.prompt, labels = vim.tbl_map(opts.format_item, items) })
                on_choice(answer and items[answer])
            end,
        }
        helper.stub_module("deps-explorer.sources", {
            key = function(context)
                return context.lang.id
            end,
            is_loaded = function(context)
                assert.are.equal(ctx, context)
                return deps_available
            end,
            get_dirs_all = function(context)
                assert.are.equal(ctx, context)
                return { "/deps/alpha", "/deps/beta" }
            end,
            matches_any = function(_, dir, entries)
                return vim.tbl_contains(entries, (dir:gsub("^/deps/", "")))
            end,
            ensure_loaded = function(_, on_done, on_fail)
                if deps_available then
                    on_done()
                else
                    on_fail()
                end
            end,
        })
        source_buffer = true
        helper.stub_module("deps-explorer.lang", {
            is_source_buffer = function(language, bufnr)
                assert.are.equal(lang, language)
                assert.are.equal(1, bufnr)
                return source_buffer
            end,
        })
        helper.stub_module("deps-explorer.import.picker", {
            open = function(picker_state)
                table.insert(picker_states, picker_state or "opened without a state")
            end,
        })
        config = helper.reload("deps-explorer.config")
        config.setup({ toy = { import = { preferred_main = { "alpha" } } } })
        helper.reload("deps-explorer.import.util")
        import = helper.reload("deps-explorer.import")
        lang, calls = fake_lang.new()
        ctx = { bufnr = 1, lang = lang }
    end)

    after_each(function()
        helper.clear_stub_modules({
            "deps-explorer.config",
            "deps-explorer.import",
            "deps-explorer.import.picker",
            "deps-explorer.import.util",
            "deps-explorer.lang",
            "deps-explorer.sources",
        })
    end)

    it("searches the project and the preferred dependencies with the pattern of the language", function()
        -- when
        import.quick_import(ctx)

        -- then
        assert.are.same(
            { "rg", "-n", "--no-heading", "-e", "fn go.*", "--glob", "*.toy", "/project-1/src/main", "/deps/alpha" },
            rg_calls[1].command
        )
        assert.are.same({ text = true }, rg_calls[1].opts)
    end)

    it("inserts a single candidate without a question", function()
        -- given
        import.quick_import(ctx)

        -- when
        rg_prints("/deps/alpha/List.toy:12:fn go(x) -- since 10:30:00", "/deps/alpha/List.toy:40:fn go(x, y)")

        -- then
        assert.are.same({ { line = "use pkg::List::go", bufnr = 1 } }, calls.insert)
        assert.are.same({}, selects)
        assert.are.same({}, picker_states)
        assert.are.equal("/deps/alpha/List.toy", calls.resolve[1].file)
        assert.are.equal(12, calls.resolve[1].lnum)
        assert.are.equal("go", calls.resolve[1].word)
        assert.are.same({ "alpha" }, calls.resolve[1].options.preferred_main)
        assert.are.equal(calls.resolve[1].cache, calls.resolve[2].cache)
    end)

    it("handles the ripgrep result in the main loop", function()
        -- given: the exit callback of vim.system runs in a fast event, where most of the API is not allowed
        local in_main_loop = false
        vim.schedule_wrap = function(callback)
            return function(...)
                in_main_loop = true
                callback(...)
                in_main_loop = false
            end
        end
        local inserted_in_main_loop
        lang.import.insert = function()
            inserted_in_main_loop = in_main_loop
        end

        -- when
        import.quick_import(ctx)
        rg_prints("/deps/alpha/List.toy:12:fn go(x)")

        -- then
        assert.is_true(inserted_in_main_loop)
    end)

    it("completes the typed prefix to the inserted member", function()
        -- given
        import.quick_import(ctx)

        -- when
        rg_prints("/deps/alpha/List.toy:12:fn goFar(x)")

        -- then
        assert.are.same({ "use pkg::List::goFar" }, inserted())
        assert.are.same({ "goFar" }, state.set_text.lines)
    end)

    it("asks also for a single candidate when auto_apply_single is off", function()
        -- given
        config.setup({ toy = { import = { auto_apply_single = false } } })
        answer = 1
        import.quick_import(ctx)

        -- when
        rg_prints("/deps/alpha/List.toy:12:fn go(x)")

        -- then
        assert.are.same({ { prompt = "Toy Imports (1)", labels = { "List::go  (pkg)" } } }, selects)
        assert.are.same({ "use pkg::List::go" }, inserted())
    end)

    it("offers exact members first, then by member and by import line", function()
        -- given
        answer = 2
        import.quick_import(ctx)

        -- when
        rg_prints(
            "/deps/alpha/Alpha.toy:1:fn goFar()",
            "/deps/alpha/Zeta.toy:1:fn go()",
            "/deps/alpha/Beta.toy:1:fn goAway()",
            "/deps/alpha/Beta.toy:2:fn go()",
            "/deps/alpha/Gamma.toy:1:nothing here"
        )

        -- then
        assert.are.same({
            {
                prompt = "Toy Imports (5)",
                labels = {
                    "Beta::go  (pkg)",
                    "Zeta::go  (pkg)",
                    "Gamma::*  (pkg)",
                    "Beta::goAway  (pkg)",
                    "Alpha::goFar  (pkg)",
                },
            },
        }, selects)
        assert.are.same({ "use pkg::Zeta::go" }, inserted())
    end)

    it("shows equal members in the same order for every order of the ripgrep output", function()
        -- given
        local zeta, beta = "/deps/alpha/Zeta.toy:1:fn go()", "/deps/alpha/Beta.toy:1:fn go()"

        -- when
        import.quick_import(ctx)
        rg_prints(zeta, beta)
        rg_calls = {}
        import.quick_import(ctx)
        rg_prints(beta, zeta)

        -- then
        assert.are.same({ "Beta::go  (pkg)", "Zeta::go  (pkg)" }, selects[1].labels)
        assert.are.same(selects[1].labels, selects[2].labels)
    end)

    it("skips the own file, excluded lines, other files and candidates without an import line", function()
        -- given
        import.quick_import(ctx)

        -- when
        rg_prints(
            "/project-1/src/main/app.toy:1:fn go()",
            "/deps/alpha/Hidden.toy:1:hidden fn go()",
            "/deps/alpha/notes.txt:1:fn go()",
            "/deps/alpha/orphan.toy:1:fn go()",
            "not a match line"
        )

        -- then
        assert.are.same({}, calls.insert)
        assert.are.equal("INFO [Toy Import] No valid matches found", messages()[1])
        assert.are.equal(1, #picker_states)
    end)

    it("opens the picker over all dependencies when nothing matches", function()
        -- given
        import.quick_import(ctx)

        -- when
        state.current_buf = 99 -- the user went to another buffer
        finish_rg({ code = 1, stdout = "", stderr = "rg: a message that is no error" })

        -- then
        assert.are.same({ "INFO [Toy Import] No matches found" }, messages())
        assert.are.equal(1, #picker_states)
        assert.is_true(picker_states[1].include_all_deps)
        assert.is_false(picker_states[1].include_deps)
        assert.is_false(picker_states[1].starts_with)
        assert.are.equal("go", picker_states[1].current_word)
        assert.are.same({ bufnr = 1, lang = lang }, picker_states[1].ctx)
        assert.are.equal("/project-1/src/main/app.toy", picker_states[1].source_file)
    end)

    it("opens the picker when the user cancels the menu", function()
        -- given
        import.quick_import(ctx)

        -- when
        rg_prints("/deps/alpha/A.toy:1:fn go()", "/deps/alpha/B.toy:1:fn go()")

        -- then
        assert.are.equal(1, #selects)
        assert.are.same({}, calls.insert)
        assert.are.equal(1, #picker_states)
    end)

    it("does not open the picker when fallback_to_find is off", function()
        -- given
        config.setup({ toy = { import = { fallback_to_find = false } } })
        import.quick_import(ctx)

        -- when
        finish_rg({ code = 1, stdout = "" })

        -- then
        assert.are.same({}, picker_states)
    end)

    it("keeps ripgrep matches when rg reports a partial error", function()
        -- given
        import.quick_import(ctx)

        -- when
        finish_rg({
            code = 2,
            stdout = "/deps/alpha/List.toy:12:fn go(x)\n",
            stderr = "rg: /deps/missing: No such file or directory",
        })

        -- then
        assert.are.same({ "use pkg::List::go" }, inserted())
        assert.are.same({}, messages())
        assert.are.same({}, picker_states)
    end)

    it("reports the rg error and falls back to the picker when there is no output", function()
        -- given
        import.quick_import(ctx)

        -- when
        finish_rg({ code = 2, stdout = "", stderr = "rg: regex parse error\n" })

        -- then
        assert.are.same(
            { "WARN [Toy Import] rg failed: rg: regex parse error", "INFO [Toy Import] No matches found" },
            messages()
        )
        assert.are.same({}, calls.insert)
        assert.are.equal(1, #picker_states)
    end)

    it("shows no empty rg error", function()
        -- given
        import.quick_import(ctx)

        -- when
        finish_rg({ code = 2, stdout = "" })

        -- then
        assert.are.same({ "INFO [Toy Import] No matches found" }, messages())
    end)

    it("searches only the project when the dependencies cannot be loaded", function()
        -- given
        deps_available = false

        -- when
        import.quick_import(ctx)
        finish_rg({ code = 1, stdout = "" })

        -- then
        assert.are.equal("/project-1/src/main", rg_calls[1].command[#rg_calls[1].command])
        assert.are.equal(
            "INFO [Toy Import] Dependency sources unavailable, searching module sources only",
            messages()[1]
        )
        assert.are.equal(1, #picker_states) -- the picker opens without the dependencies too
    end)

    it("tries to load the dependencies again before it opens the picker", function()
        -- given: not available at the start of the quick import
        deps_available = false
        import.quick_import(ctx)
        local finish_load
        require("deps-explorer.sources").ensure_loaded = function(_, on_done)
            finish_load = on_done
        end

        -- when
        finish_rg({ code = 1, stdout = "" })
        local opened_before_load = #picker_states
        finish_load()

        -- then
        assert.are.equal(0, opened_before_load)
        assert.are.equal(1, #picker_states)
    end)

    it("does not search without a word or without directories", function()
        -- when
        state.current_line = ""
        import.quick_import(ctx)
        state.current_line = "go(1);"
        deps_available = false
        lang.import.project_dirs = function()
            return {}
        end
        import.quick_import(ctx)

        -- then
        assert.are.same({}, rg_calls)
        assert.are.equal("WARN [Toy Import] No word under cursor", messages()[1])
        assert.are.equal("WARN [Toy Import] No search directories found", messages()[#messages()])
    end)

    it("opens the picker for find() with the word under the cursor and the default scope", function()
        -- when
        import.find(ctx)

        -- then
        assert.are.same({}, rg_calls)
        assert.are.equal(1, #picker_states)
        assert.are.equal("go", picker_states[1].current_word)
        assert.are.same({ row = 0, col_start = 0, col_end = 2 }, picker_states[1].word_range)
        assert.is_false(picker_states[1].include_all_deps)
        assert.is_false(picker_states[1].include_deps)
    end)

    it("tells the user when the language has no import search", function()
        -- given
        lang.import = nil

        -- when
        import.quick_import(ctx)
        import.find(ctx)

        -- then
        local message = "WARN [Deps Explorer] No import search for Toy"
        assert.are.same({ message, message }, messages())
        assert.are.same({}, rg_calls)
        assert.are.same({}, picker_states)
    end)

    it("does not search from a buffer that is not a source file of the language", function()
        -- given: the language of a build file or a resource comes from its project
        source_buffer = false

        -- when
        import.quick_import(ctx)
        import.find(ctx)

        -- then: an import line has a meaning only in a source file
        local message = "WARN [Toy Import] This buffer is not a Toy file"
        assert.are.same({ message, message }, messages())
        assert.are.same({}, rg_calls)
        assert.are.same({}, picker_states)
        assert.are.same({}, calls.insert)
    end)
end)
