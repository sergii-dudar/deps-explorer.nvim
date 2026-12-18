local fake_lang = require("deps-explorer.fake_lang")
local helper = require("reef.spec_helper")

describe("deps-explorer.picker", function()
    local picker
    local sources
    local state
    local lang
    local calls
    local ctx
    local opened
    local answer
    local prompts
    local timeline

    local FILTERED = { "/project-3/src", "/deps/alpha", "/deps/testkit" } -- testkit is only in the test scope
    local ALL = { "/project-3/src", "/deps/alpha", "/deps/beta", "/deps/testkit" }

    --- Return the options of the last opened picker and the kind of it.
    ---@return table opts
    ---@return string kind
    local function last()
        local pick = opened[#opened]
        return pick.opts, pick.kind
    end

    --- Build a Snacks picker test double for an action or a confirm. `timeline` shows the order of its
    --- close() and the next step: a file that opens while the picker has the focus ends in the picker window.
    ---@param opts? table
    ---@return table
    local function snacks_picker(opts)
        local log = {}
        return {
            opts = opts or {},
            log = log,
            find = function()
                table.insert(log, "find")
            end,
            close = function()
                table.insert(log, "close")
                table.insert(timeline, "close")
            end,
            action = function(_, name)
                table.insert(log, name)
            end,
        }
    end

    before_each(function()
        _, state = helper.reset_vim()
        opened, prompts, timeline, answer = {}, {}, {}, nil
        local function open(kind)
            return function(opts)
                table.insert(opened, { kind = kind, opts = opts })
            end
        end
        _G.Snacks = { picker = { files = open("files"), grep = open("grep"), explorer = open("explorer") } }
        vim.ui = {
            select = function(items, opts, on_choice)
                table.insert(timeline, "ask")
                table.insert(prompts, { items = items, prompt = opts.prompt })
                on_choice(answer)
            end,
        }
        helper.stub_module(
            "reef.ui.spinner",
            { start = function() end, stop = function() end, cancel = function() end }
        )
        helper.reload("deps-explorer.config").setup({ toy = { ignore = { "beta" } } })
        sources = helper.reload("deps-explorer.sources")
        picker = helper.reload("deps-explorer.picker")
        lang, calls = fake_lang.new()
        local open_file = lang.open
        lang.open = function(...)
            table.insert(timeline, "open")
            return open_file(...)
        end
        ctx = { bufnr = 3, lang = lang }
    end)

    after_each(function()
        _G.Snacks = nil
        helper.clear_stub_modules({
            "deps-explorer.config",
            "deps-explorer.sources",
            "deps-explorer.picker",
            "reef.ui.spinner",
            "snacks.explorer.tree",
        })
    end)

    it("opens the files picker over the project and the filtered dependencies, after the load", function()
        -- when
        picker.find_files(ctx)

        -- then
        local opts, kind = last()
        assert.are.equal("files", kind)
        assert.are.equal("Dependency Sources", opts.title)
        assert.are.same(FILTERED, opts.dirs)
        assert.are.same({ "*.txt" }, opts.exclude)
        assert.is_nil(opts.search)
        assert.is_true(sources.is_loaded(ctx))
        assert.are.same({ "/deps/alpha", "/deps/testkit" }, sources.get_dirs(ctx)) -- the project dir is not in the loaded list
    end)

    it("seeds the grep picker and omits a project without sources", function()
        -- given
        lang.project_src_dir = function()
            return nil
        end

        -- when
        picker.grep(ctx, "REQUEST_ID")

        -- then
        local opts, kind = last()
        assert.are.equal("grep", kind)
        assert.are.equal("Grep Dependency Sources", opts.title)
        assert.are.equal("REQUEST_ID", opts.search)
        assert.are.same({ "/deps/alpha", "/deps/testkit" }, opts.dirs)
    end)

    it("loads the dependencies once for all pickers", function()
        -- given
        answer = "toy:beta"

        -- when
        for _ = 1, 2 do
            picker.find_files(ctx)
            picker.grep(ctx)
            picker.explore(ctx)
        end

        -- then
        assert.are.equal(6, #opened)
        assert.are.same({ 3 }, calls.collect)
    end)

    it("opens no picker when the dependencies cannot be loaded", function()
        -- given
        lang.collect = function()
            return nil, "Toy server is down"
        end

        -- when
        picker.find_files(ctx)
        picker.grep(ctx)
        picker.explore(ctx)

        -- then
        assert.are.same({}, opened)
        assert.are.equal(3, #state.notifications)
    end)

    it("binds every key to an action in the input and in the list", function()
        -- when
        picker.grep(ctx)

        -- then
        local opts = last()
        assert.are.same({
            ["<C-a>"] = { "toggle_all_sources", mode = { "n", "i" }, desc = "Toggle all/filtered sources" },
            ["<C-s>"] = { "select_module", mode = { "n", "i" }, desc = "Scope to single module" },
            ["<C-o>"] = { "toggle_opener", mode = { "n", "i" }, desc = "Toggle toy-server/file opener" },
        }, opts.win.input.keys)
        assert.are.same(opts.win.input.keys, opts.win.list.keys)
        for _, key in pairs(opts.win.input.keys) do
            assert.are.equal("function", type(opts.actions[key[1]]))
        end
    end)

    it("toggles all dependencies in the open picker and keeps the choice for the next one", function()
        -- given
        picker.grep(ctx)
        local snacks = snacks_picker(last())
        local searched = {}
        snacks.find = function(self) -- Snacks reads the dirs inside find()
            table.insert(searched, self.opts.dirs)
        end
        state.current_buf = 99 -- the picker window has its own buffer

        -- when
        snacks.opts.actions.toggle_all_sources(snacks)
        picker.find_files(ctx)
        local next_dirs = last().dirs
        snacks.opts.actions.toggle_all_sources(snacks)

        -- then
        assert.are.same({ ALL, FILTERED }, searched)
        assert.are.same(ALL, next_dirs)
        assert.are.same({
            { message = "[Deps Explorer] Sources: all (4 dirs)", level = vim.log.levels.INFO },
            { message = "[Deps Explorer] Sources: filtered (3 dirs)", level = vim.log.levels.INFO },
        }, state.notifications)
    end)

    it("searches only the dependencies when the start buffer does not exist any more", function()
        -- given
        picker.find_files(ctx)
        local snacks = snacks_picker(last())
        vim.api.nvim_buf_is_valid = function(bufnr)
            return bufnr ~= 3
        end
        lang.project_src_dir = function()
            error("Invalid buffer id: 3") -- as vim.fs.root does for a wiped buffer
        end

        -- when
        snacks.opts.actions.toggle_all_sources(snacks)
        picker.grep(ctx)

        -- then
        local dependencies = { "/deps/alpha", "/deps/beta", "/deps/testkit" }
        assert.are.same(dependencies, snacks.opts.dirs)
        assert.are.same(dependencies, last().dirs)
    end)

    it("searches the dependencies of the project module of the command", function()
        -- given
        local one = { bufnr = 3, lang = lang, root = "/repo/one" }
        local two = { bufnr = 4, lang = lang, root = "/repo/two" }
        picker.find_files(one)
        lang.collect = function(bufnr)
            table.insert(calls.collect, bufnr)
            return { main = { dirs = { "/deps/gamma" }, to_extract = {}, missing = {} } }
        end

        -- when
        picker.find_files(two)
        local two_opts = last()
        picker.grep(one)
        local one_opts = last()
        local in_two, in_one = snacks_picker(), snacks_picker()
        two_opts.confirm(in_two, { file = "/deps/beta/B.toy" }) -- beta is a dependency of module one only
        one_opts.confirm(in_one, { file = "/deps/beta/B.toy" })
        two_opts.actions.select_module(snacks_picker())

        -- then
        assert.are.same({ "/project-4/src", "/deps/gamma" }, two_opts.dirs)
        assert.are.same(FILTERED, one_opts.dirs)
        assert.are.same({ 3, 4 }, calls.collect)
        assert.are.same({ "jump" }, in_two.log)
        assert.are.same({ "close" }, in_one.log)
        assert.are.same({ "toy:gamma" }, prompts[1].items)
    end)

    it("opens a dependency file with the language and jumps to a project file", function()
        -- given
        picker.grep(ctx)
        local confirm = last().confirm
        local in_dep, without_pos, in_project, no_item =
            snacks_picker(), snacks_picker(), snacks_picker(), snacks_picker()

        -- when
        confirm(in_dep, { file = "/deps/beta/B.toy", pos = { 12, 4 } }) -- beta is outside of the filtered list
        confirm(without_pos, { file = "/deps/alpha/A.toy" })
        confirm(in_project, { file = "/project-3/src/P.toy", pos = { 5, 0 } })
        confirm(no_item, nil)

        -- then
        local all = { "/deps/alpha", "/deps/beta", "/deps/testkit" }
        assert.are.same({
            { file = "/deps/beta/B.toy", line = 12, source_dirs = all },
            { file = "/deps/alpha/A.toy", line = 1, source_dirs = all },
        }, calls.open)
        assert.are.same({ "close", "open", "close", "open" }, timeline)
        assert.are.same({ "close" }, in_dep.log)
        assert.are.same({ "close" }, without_pos.log)
        assert.are.same({ "jump" }, in_project.log)
        assert.are.same({}, no_item.log)
    end)

    it("opens the files of a picker in the same way after a reset", function()
        -- given
        picker.grep(ctx)
        local confirm = last().confirm
        local snacks = snacks_picker()

        -- when
        sources.reset()
        confirm(snacks, { file = "/deps/beta/B.toy", pos = { 12, 4 } })

        -- then: the picker kept the dependency dirs from the moment it opened
        assert.are.same({ "close" }, snacks.log)
        assert.are.same({
            { file = "/deps/beta/B.toy", line = 12, source_dirs = { "/deps/alpha", "/deps/beta", "/deps/testkit" } },
        }, calls.open)
    end)

    it("opens the plain file at the line when the language cannot open it", function()
        -- given
        lang.open = function()
            return false
        end
        vim.fn.fnameescape = function(path)
            return (path:gsub("[ #]", "\\%0"))
        end
        picker.grep(ctx)

        -- when
        last().confirm(snacks_picker(), { file = "/deps/alpha/res #1.cfg", pos = { 7, 2 } })

        -- then
        assert.are.same({ "edit /deps/alpha/res\\ \\#1.cfg" }, state.commands)
        assert.are.same({ 7, 0 }, state.cursor)
    end)

    it("opens the plain file when its line does not exist any more", function()
        -- given
        lang.open = function()
            return false
        end
        local cursor_win
        vim.api.nvim_win_set_cursor = function(win)
            cursor_win = win
            error("Cursor position outside buffer")
        end
        picker.grep(ctx)

        -- when
        last().confirm(snacks_picker(), { file = "/deps/alpha/res.cfg", pos = { 70, 0 } })

        -- then
        assert.are.same({ "edit /deps/alpha/res.cfg" }, state.commands)
        assert.are.equal(0, cursor_win)
    end)

    it("jumps to dependency files too while the language opener is off", function()
        -- given
        picker.grep(ctx)
        local opts = last()
        local snacks = snacks_picker()

        -- when
        opts.actions.toggle_opener(snacks)
        opts.confirm(snacks, { file = "/deps/alpha/A.toy" })
        picker.find_files(ctx) -- the next picker has the same choice
        last().confirm(snacks, { file = "/deps/alpha/A.toy" })
        opts.actions.toggle_opener(snacks)
        opts.confirm(snacks, { file = "/deps/alpha/A.toy" })

        -- then
        assert.are.same({ "jump", "jump", "close" }, snacks.log)
        assert.are.equal(1, #calls.open)
        assert.are.same({
            { message = "[Deps Explorer] Open mode: file", level = vim.log.levels.INFO },
            { message = "[Deps Explorer] Open mode: toy-server", level = vim.log.levels.INFO },
        }, state.notifications)
    end)

    it("names the open mode after the language when the language gives no name for it", function()
        -- given
        lang.opener = nil
        picker.grep(ctx)
        local opts = last()

        -- when
        opts.actions.toggle_opener(snacks_picker())
        opts.actions.toggle_opener(snacks_picker())

        -- then
        assert.are.equal("Toggle Toy/file opener", opts.win.input.keys["<C-o>"].desc)
        assert.are.equal("[Deps Explorer] Open mode: file", state.notifications[1].message)
        assert.are.equal("[Deps Explorer] Open mode: Toy", state.notifications[2].message)
    end)

    it("has no opener key and always jumps for a language without an opener", function()
        -- given
        lang.open, lang.opener = nil, nil
        picker.grep(ctx)
        local opts = last()
        local snacks = snacks_picker()

        -- when
        opts.confirm(snacks, { file = "/deps/alpha/A.toy", pos = { 3, 0 } })

        -- then
        assert.are.same({ "jump" }, snacks.log)
        assert.is_nil(opts.win.input.keys["<C-o>"])
        assert.is_nil(opts.actions.toggle_opener)
    end)

    it("searches one module and returns to the full search on cancel", function()
        -- given
        picker.grep(ctx)
        local full, in_module = snacks_picker(last()), nil

        -- when
        answer = "toy:testkit"
        full.opts.actions.select_module(full)
        local scoped, scoped_kind = last()
        in_module = snacks_picker(scoped)
        answer = nil
        in_module.opts.actions.select_module(in_module)
        local cancelled, cancelled_kind = last()

        -- then
        assert.are.equal("Select dependency module", prompts[1].prompt)
        assert.are.same({ "toy:alpha", "toy:beta", "toy:testkit" }, prompts[1].items)
        assert.are.same({ "close", "ask", "close", "ask" }, timeline)
        assert.are.equal("grep", scoped_kind)
        assert.are.equal("Dep: toy:testkit", scoped.title)
        assert.are.same({ "/deps/testkit" }, scoped.dirs)
        assert.are.equal("grep", cancelled_kind)
        assert.are.equal("Grep Dependency Sources", cancelled.title)
        assert.are.same(FILTERED, cancelled.dirs)
    end)

    it("stays a files picker in one module", function()
        -- given
        picker.find_files(ctx)
        answer = "toy:beta"

        -- when
        last().actions.select_module(snacks_picker())

        -- then
        local opts, kind = last()
        assert.are.equal("files", kind)
        assert.are.same({ "/deps/beta" }, opts.dirs)
    end)

    describe("explore", function()
        it("opens a tree for the selected dependency and remembers it", function()
            -- given
            answer = "toy:beta"

            -- when
            picker.explore(ctx)
            picker.explore(ctx)

            -- then
            local opts, kind = last()
            assert.are.equal(1, #prompts)
            assert.are.equal("Select dependency to explore", prompts[1].prompt)
            assert.are.equal(2, #opened)
            assert.are.equal("explorer", kind)
            assert.are.equal("/deps/beta", opts.cwd)
            assert.are.equal("Explore: toy:beta", opts.title)
            assert.are.same({
                ["<C-s>"] = { "change_module", mode = { "n", "i" }, desc = "Change module" },
                ["<C-o>"] = { "toggle_opener", mode = { "n", "i" }, desc = "Toggle toy-server/file opener" },
            }, opts.win.input.keys)
            assert.are.same(opts.win.input.keys, opts.win.list.keys)
            assert.are.equal("function", type(opts.actions.change_module))
            assert.are.equal("function", type(opts.actions.toggle_opener))
        end)

        it("remembers the dependency of each language", function()
            -- given
            local other = { bufnr = 4, lang = (fake_lang.new({ id = "other" })) }
            answer = "toy:beta"
            picker.explore(ctx)

            -- when
            answer = "toy:alpha"
            picker.explore(other)
            local other_title = last().title
            picker.explore(ctx)

            -- then
            assert.are.equal("Explore: toy:alpha", other_title)
            assert.are.equal("Explore: toy:beta", last().title)
            assert.are.equal(2, #prompts)
        end)

        it("remembers the dependency of each project module", function()
            -- given
            local one = { bufnr = 3, lang = lang, root = "/repo/one" }
            local two = { bufnr = 4, lang = lang, root = "/repo/two" }
            answer = "toy:beta"
            picker.explore(one)

            -- when
            answer = "toy:alpha"
            picker.explore(two)
            local two_title = last().title
            picker.explore(one)

            -- then
            assert.are.equal("Explore: toy:alpha", two_title)
            assert.are.equal("Explore: toy:beta", last().title)
            assert.are.equal(2, #prompts)
        end)

        it("stays with its project module when the dependency changes from the tree", function()
            -- given
            local one = { bufnr = 3, lang = lang, root = "/repo/one" }
            answer = "toy:beta"
            picker.explore(one)
            local snacks = snacks_picker(last())
            state.current_buf = 7 -- the user is in a buffer of another module now
            sources.ensure_loaded({ bufnr = 7, lang = lang, root = "/repo/two" }, function() end)

            -- when
            answer = "toy:alpha"
            snacks.opts.actions.change_module(snacks)
            picker.explore(one)

            -- then
            assert.are.equal("/repo/one", sources.active_root(lang))
            assert.are.equal("Explore: toy:alpha", last().title)
            assert.are.equal(2, #prompts)
            assert.are.same({ 3, 7 }, calls.collect)
        end)

        it("opens nothing on cancel and asks again next time", function()
            -- when
            picker.explore(ctx)
            picker.explore(ctx)

            -- then
            assert.are.same({}, opened)
            assert.are.equal(2, #prompts)
        end)

        it("changes the dependency from the tree", function()
            -- given
            answer = "toy:beta"
            picker.explore(ctx)
            local snacks = snacks_picker(last())

            -- when
            answer = "toy:alpha"
            snacks.opts.actions.change_module(snacks)

            -- then
            assert.are.same({ "ask", "close", "ask" }, timeline)
            assert.are.equal("Explore: toy:alpha", last().title)
        end)

        it("loads the dependencies again from the buffer behind the closed tree", function()
            -- given
            answer = "toy:beta"
            picker.explore(ctx)
            local snacks = snacks_picker(last())
            state.current_buf = 99 -- the tree window has its own buffer
            snacks.close = function()
                state.current_buf = 7
            end
            sources.reset()

            -- when
            snacks.opts.actions.change_module(snacks)

            -- then
            assert.are.same({ 3, 7 }, calls.collect)
        end)

        it("asks again after a reset, which keeps the choices of the keys", function()
            -- given
            answer = "toy:beta"
            picker.explore(ctx)
            picker.grep(ctx)
            local snacks = snacks_picker(last())
            snacks.opts.actions.toggle_all_sources(snacks)
            snacks.opts.actions.toggle_opener(snacks)

            -- when
            picker.reset()
            picker.explore(ctx)
            picker.grep(ctx)
            last().confirm(snacks, { file = "/deps/alpha/A.toy" })

            -- then
            assert.are.equal(2, #prompts)
            assert.are.same(ALL, last().dirs)
            assert.are.same({ "find", "jump" }, snacks.log)
        end)

        --- Open the tree and return its options after Snacks has set its own confirm. The original confirm
        --- records its arguments.
        ---@return table opts
        ---@return table original
        local function open_tree()
            answer = "toy:beta"
            picker.explore(ctx)
            local original = {}
            local opts = last().config({
                actions = {
                    confirm = function(...)
                        table.insert(original, { ... })
                    end,
                },
            })
            timeline = {}
            return opts, original
        end

        it("opens files with the language and leaves directories to the tree", function()
            -- given
            local opts, original = open_tree()
            local snacks = snacks_picker()
            local file, dir, action = { file = "/deps/beta/B.toy" }, { file = "/deps/beta/dir", dir = true }, {}

            -- when
            opts.actions.confirm(snacks, file, action)
            opts.actions.confirm(snacks, dir, action)
            opts.actions.confirm(snacks, nil, action)
            last().actions.toggle_opener(snacks)
            opts.actions.confirm(snacks, file, action)

            -- then
            assert.are.equal(1, #calls.open)
            assert.are.equal("/deps/beta/B.toy", calls.open[1].file)
            assert.is_nil(calls.open[1].line)
            assert.are.same({ "close", "open" }, timeline)
            assert.are.equal(3, #original)
            assert.are.equal(dir, original[1][2])
            assert.is_nil(original[2][2])
            assert.are.equal(file, original[3][2])
            for _, arguments in ipairs(original) do
                assert.are.equal(snacks, arguments[1])
                assert.are.equal(action, arguments[3])
            end
        end)

        it("opens the files of a tree in the same way after a reset", function()
            -- given
            local opts = open_tree()
            sources.reset()

            -- when
            opts.actions.confirm(snacks_picker(), { file = "/deps/beta/B.toy" }, {})

            -- then: the tree kept the dependency dirs from the moment it opened
            assert.are.same({ "/deps/alpha", "/deps/beta", "/deps/testkit" }, calls.open[1].source_dirs)
        end)

        it("leaves every file to the tree for a language without an opener", function()
            -- given
            lang.open, lang.opener = nil, nil
            local opts, original = open_tree()
            local snacks = snacks_picker()

            -- when
            opts.actions.confirm(snacks, { file = "/deps/beta/B.toy" })

            -- then
            assert.are.equal(1, #original)
            assert.are.same({}, snacks.log)
            assert.is_nil(last().win.input.keys["<C-o>"])
        end)

        it("opens the plain file when the language cannot open it", function()
            -- given
            lang.open = function()
                return false
            end
            local opts = open_tree()
            state.cursor = { 9, 3 } -- where :edit puts the cursor in a file that was open before

            -- when
            opts.actions.confirm(snacks_picker(), { file = "/deps/beta/res.cfg" })

            -- then
            assert.are.same({ "edit /deps/beta/res.cfg" }, state.commands)
            assert.are.same({ 9, 3 }, state.cursor)
        end)

        it("expands every directory of the dependency", function()
            -- given
            local tree = {
                ["/deps/beta"] = { { "pkg", "directory" }, { "README", "file" } },
                ["/deps/beta/pkg"] = { { "sub", "directory" } },
                ["/deps/beta/pkg/sub"] = {},
            }
            local expanded = {}
            helper.stub_module("snacks.explorer.tree", {
                open = function(_, path)
                    table.insert(expanded, path)
                end,
            })
            vim.fs.dir = function(path)
                local index = 0
                return function()
                    index = index + 1
                    local entry = tree[path][index]
                    if entry then
                        return entry[1], entry[2]
                    end
                end
            end
            answer = "toy:beta"
            picker.explore(ctx)
            local snacks = snacks_picker()

            -- when
            last().on_show(snacks)

            -- then
            assert.are.same({ "/deps/beta", "/deps/beta/pkg", "/deps/beta/pkg/sub" }, expanded)
            assert.are.same({ "find" }, snacks.log)
        end)
    end)
end)
