local fake_lang = require("deps-explorer.fake_lang")
local helper = require("reef.spec_helper")

describe("deps-explorer.import.picker", function()
    local picker
    local state
    local lang
    local calls
    local import_state
    local opened
    local deps_available

    --- Return the options of the last opened picker.
    ---@return table
    local function last()
        return opened[#opened]
    end

    --- Build a Snacks picker test double with the options of the last opened picker.
    ---@return table
    local function snacks_picker()
        local log = {}
        return {
            opts = last(),
            log = log,
            find = function()
                table.insert(log, "find")
            end,
            close = function()
                table.insert(log, "close")
            end,
        }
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
        opened = {}
        deps_available = true
        _G.Snacks = {
            picker = {
                grep = function(opts)
                    table.insert(opened, opts)
                end,
            },
        }
        helper.stub_module("deps-explorer.sources", {
            ensure_loaded = function(ctx, on_done, on_fail)
                assert.are.equal(import_state.ctx, ctx)
                if deps_available then
                    on_done()
                else
                    on_fail()
                end
            end,
        })
        --- The search dirs only show the toggles; `util_spec.lua` covers the real ones.
        local util = helper.reload("deps-explorer.import.util")
        util.get_search_dirs = function(searched)
            return { searched.include_all_deps and "/all" or searched.include_deps and "/filtered" or "/project" }
        end
        picker = helper.reload("deps-explorer.import.picker")
        lang, calls = fake_lang.new()
        import_state = {
            ctx = { bufnr = 1, lang = lang },
            import = lang.import,
            options = { mode = "explicit" },
            source_file = "/project-1/src/main/app.toy",
            include_deps = false,
            include_all_deps = false,
            starts_with = false,
            current_word = "go",
            word_range = { row = 0, col_start = 0, col_end = 2 },
            cache = {},
        }
        state.buffer_lines[1] = { "go(1);" }
    end)

    after_each(function()
        _G.Snacks = nil
        helper.clear_stub_modules({
            "deps-explorer.import.picker",
            "deps-explorer.import.util",
            "deps-explorer.sources",
        })
    end)

    it("opens a grep picker for the word with the glob of the language", function()
        -- when
        picker.open(import_state)

        -- then
        assert.are.same({ "/project" }, last().dirs)
        assert.are.equal("fn go", last().search)
        assert.are.equal("*.toy", last().glob)
        assert.are.equal("Toy Import Search", last().title)
        local keys = {}
        for lhs, key in pairs(last().win.input.keys) do
            keys[lhs] = key[1]
            assert.are.equal("function", type(last().actions[key[1]]))
            assert.are.same({ "n", "i" }, key.mode)
        end
        assert.are.equal("Clear glob (reset to *.toy)", last().win.input.keys["<C-x>"].desc)
        assert.are.same({
            ["<C-d>"] = "toggle_deps",
            ["<C-a>"] = "toggle_all_deps",
            ["<C-g>"] = "set_glob",
            ["<C-x>"] = "clear_glob",
            ["<C-w>"] = "toggle_starts_with",
        }, keys)
        assert.are.same(last().win.input.keys, last().win.list.keys)
    end)

    it("opens nothing without search directories", function()
        -- given
        require("deps-explorer.import.util").get_search_dirs = function()
            return {}
        end

        -- when
        picker.open(import_state)

        -- then
        assert.are.same({}, opened)
        assert.are.same({ "WARN [Toy Import] No search directories found" }, messages())
    end)

    it("shows the owner and the package of a match", function()
        -- given
        picker.open(import_state)
        local format = last().format

        -- when / then
        assert.are.same(
            { { "List::go", "Function" }, { "  pkg", "Comment" } },
            format({ file = "/deps/List.toy", text = "fn go(x)", pos = { 12, 0 } })
        )
        assert.are.same(
            { { "List::?", "Function" }, { "  pkg", "Comment" } },
            format({ file = "/deps/List.toy", text = "?" })
        )
        assert.are.same({ { "orphan::go", "Function" } }, format({ file = "/deps/orphan.toy", text = "fn go(x)" }))
        assert.are.same({ { "notes.txt", "Function" } }, format({ file = "/deps/notes.txt", text = "fn go(x)" }))
        assert.are.equal(12, calls.resolve[1].lnum)
    end)

    it("resolves a match with the word, the options and the cache of the search", function()
        -- given
        picker.open(import_state)
        local item = { file = "/deps/List.toy", text = "fn go(x)", pos = { 12, 0 } }

        -- when
        last().format(item)
        last().confirm(snacks_picker(), item)

        -- then
        assert.are.equal(2, #calls.resolve)
        for _, call in ipairs(calls.resolve) do
            assert.are.equal("go", call.word)
            assert.are.equal(import_state.options, call.options)
            assert.are.equal(import_state.cache, call.cache)
        end
    end)

    it("hides matches of the own file and excluded lines", function()
        -- given
        picker.open(import_state)
        local transform = last().transform

        -- when / then
        assert.is_false(transform({ file = import_state.source_file, text = "fn go()" }))
        assert.is_false(transform({ file = "/deps/List.toy", text = "hidden fn go()" }))
        assert.is_nil((transform({ file = "/deps/List.toy", text = "fn go()" })))
    end)

    it("reads only the source line of a Snacks grep item, not its file path", function()
        -- given: the text of a Snacks grep item is "<file>:<line>:<col>:<source line>"
        local texts = {}
        local resolve = lang.import.resolve
        lang.import.resolve = function(file, lnum, text, ...)
            table.insert(texts, text)
            return resolve(file, lnum, text, ...)
        end
        picker.open(import_state)
        local in_hidden_dir =
            { file = "/deps/hidden/List.toy", text = "/deps/hidden/List.toy:12:4:fn go(x)", pos = { 12, 3 } }
        local hidden_line = { file = "/deps/List.toy", text = "/deps/List.toy:3:1:hidden fn go()", pos = { 3, 0 } }
        local no_prefix = { file = "/deps/List.toy", text = "12:30: fn go()" }

        -- when
        local kept = last().transform(in_hidden_dir)
        local dropped = last().transform(hidden_line)
        last().format(in_hidden_dir)
        last().confirm(snacks_picker(), in_hidden_dir)
        last().format(no_prefix)

        -- then
        assert.is_nil(kept)
        assert.is_false(dropped)
        assert.are.same({ "fn go(x)", "fn go(x)", "12:30: fn go()" }, texts)
    end)

    it("inserts the selected import into the source buffer and completes the word", function()
        -- given
        picker.open(import_state)
        local snacks = snacks_picker()
        state.current_buf = 99 -- the picker window has its own buffer

        -- when
        last().confirm(snacks, { file = "/deps/List.toy", text = "fn goFar(x)", pos = { 12, 0 } })
        last().confirm(snacks, nil)

        -- then
        assert.are.same({ "close" }, snacks.log)
        assert.are.same({ { line = "use pkg::List::goFar", bufnr = 1 } }, calls.insert)
        assert.are.same({ "goFar" }, state.set_text.lines)
        assert.are.equal(1, state.set_text.bufnr)
        assert.are.same({}, messages())
    end)

    it("shows the warning of a candidate and inserts it", function()
        -- given
        picker.open(import_state)

        -- when
        last().confirm(snacks_picker(), { file = "/deps/List.toy", text = "?" })

        -- then
        assert.are.same({ "WARN [Toy Import] No member, all imported" }, messages())
        assert.are.equal("use pkg::List::*", calls.insert[1].line)
    end)

    it("inserts nothing for a match that cannot be imported", function()
        -- given
        picker.open(import_state)
        local other_file, no_line, no_reason = snacks_picker(), snacks_picker(), snacks_picker()

        -- when
        last().confirm(other_file, { file = "/deps/notes.txt", text = "fn go()" })
        last().confirm(no_line, { file = "/deps/orphan.toy", text = "fn go()" })
        lang.import.resolve = function()
            return { owner = "List", package = "pkg" }
        end
        last().confirm(no_reason, { file = "/deps/List.toy", text = "fn go()" })

        -- then
        assert.are.same({}, calls.insert)
        assert.are.same({}, other_file.log) -- the picker stays open
        assert.are.same({ "close" }, no_line.log)
        assert.are.same({
            "WARN [Toy Import] Not a Toy file",
            "WARN [Toy Import] No package",
            "WARN [Toy Import] No import for this line",
        }, messages())
    end)

    it("toggles the filtered and all dependencies, one at a time", function()
        -- given
        picker.open(import_state)
        local snacks = snacks_picker()
        local actions = last().actions
        local dirs = {}

        -- when
        for _, action in ipairs({ "toggle_deps", "toggle_all_deps", "toggle_deps", "toggle_deps" }) do
            actions[action](snacks)
            table.insert(dirs, snacks.opts.dirs[1])
        end

        -- then
        assert.are.same({ "/filtered", "/all", "/filtered", "/project" }, dirs)
        assert.are.same({ "find", "find", "find", "find" }, snacks.log)
        assert.are.same({
            "INFO [Toy Import] Filtered deps: ON",
            "INFO [Toy Import] All deps: ON",
            "INFO [Toy Import] Filtered deps: ON",
            "INFO [Toy Import] Filtered deps: OFF",
        }, messages())
    end)

    it("keeps the scope when the dependencies cannot be loaded", function()
        -- given
        import_state.include_deps = true
        picker.open(import_state)
        local snacks = snacks_picker()
        deps_available = false

        -- when
        last().actions.toggle_all_deps(snacks)

        -- then
        assert.is_true(import_state.include_deps)
        assert.is_false(import_state.include_all_deps)

        -- and the other way round
        import_state.include_deps, import_state.include_all_deps = false, true
        last().actions.toggle_deps(snacks)
        assert.is_false(import_state.include_deps)
        assert.is_true(import_state.include_all_deps)
        assert.are.same({}, snacks.log)
        local message = "WARN [Toy Import] Dependency sources unavailable"
        assert.are.same({ message, message }, messages())
    end)

    it("changes the scope at the key press, so that a second key during the load sees it", function()
        -- given: the dependency sources still load
        local waiting = {}
        require("deps-explorer.sources").ensure_loaded = function(_, on_done)
            table.insert(waiting, on_done)
        end
        picker.open(import_state)
        local snacks = snacks_picker()

        -- when
        last().actions.toggle_all_deps(snacks)
        local during_load = { import_state.include_deps, import_state.include_all_deps }
        last().actions.toggle_all_deps(snacks)
        last().actions.toggle_deps(snacks)
        for _, on_done in ipairs(waiting) do
            on_done()
        end

        -- then: each message tells the scope at the end of the load
        assert.are.same({ false, true }, during_load)
        assert.are.same({ true, false }, { import_state.include_deps, import_state.include_all_deps })
        assert.are.same({ "/filtered" }, snacks.opts.dirs)
        assert.are.same({
            "INFO [Toy Import] All deps: OFF",
            "INFO [Toy Import] All deps: OFF",
            "INFO [Toy Import] Filtered deps: ON",
        }, messages())
    end)

    it("puts the scope back when the load fails after the key press", function()
        -- given
        import_state.include_deps = true
        local fail
        require("deps-explorer.sources").ensure_loaded = function(_, _, on_fail)
            fail = on_fail
        end
        picker.open(import_state)
        local snacks = snacks_picker()

        -- when
        last().actions.toggle_all_deps(snacks)
        local during_load = { import_state.include_deps, import_state.include_all_deps }
        fail()

        -- then
        assert.are.same({ false, true }, during_load)
        assert.are.same({ true, false }, { import_state.include_deps, import_state.include_all_deps })
        assert.are.same({}, snacks.log)
        assert.are.same({ "WARN [Toy Import] Dependency sources unavailable" }, messages())
    end)

    it("sets and clears the file-name glob", function()
        -- given
        picker.open(import_state)
        local snacks = snacks_picker()
        local input = "Util"
        vim.ui = {
            input = function(opts, on_confirm)
                assert.are.equal("Class name filter: ", opts.prompt)
                on_confirm(input)
            end,
        }

        -- when
        last().actions.set_glob(snacks)
        local set = snacks.opts.glob
        input = nil
        last().actions.set_glob(snacks)
        local cancelled = snacks.opts.glob
        input = ""
        last().actions.set_glob(snacks)
        local empty = snacks.opts.glob
        last().actions.clear_glob(snacks)

        -- then
        assert.are.equal("*Util*.toy", set)
        assert.are.equal("*Util*.toy", cancelled)
        assert.are.equal("**.toy", empty) -- all files again
        assert.are.equal("*.toy", snacks.opts.glob)
        assert.are.same({ "find", "find", "find" }, snacks.log)
        assert.are.same(
            { "INFO [Toy Import] Glob: Util", "INFO [Toy Import] Glob: ", "INFO [Toy Import] Glob reset: *.toy" },
            messages()
        )
    end)

    it("opens the picker again with the other match mode and the same glob", function()
        -- given
        picker.open(import_state)
        local snacks = snacks_picker()
        snacks.opts.glob = "*Util*.toy"

        -- when
        last().actions.toggle_starts_with(snacks)
        local prefix_search, prefix_glob = last().search, last().glob
        last().actions.toggle_starts_with(snacks_picker())

        -- then
        assert.are.equal(3, #opened)
        assert.are.same({ "close" }, snacks.log)
        assert.are.equal("fn go.*", prefix_search)
        assert.are.equal("*Util*.toy", prefix_glob)
        assert.are.equal("fn go", last().search)
        assert.are.same(
            { "INFO [Toy Import] Match mode: starts with", "INFO [Toy Import] Match mode: full match" },
            messages()
        )
    end)
end)
