local fake_lang = require("deps-explorer.fake_lang")
local helper = require("reef.spec_helper")

describe("deps-explorer.sources", function()
    local config
    local sources
    local state
    local lang
    local calls
    local ctx
    local spinner
    local unzips
    local unzip_installed
    local events

    --- Let the language return these sources.
    ---@param main table
    ---@param test? table
    local function collect_returns(main, test)
        local function scope(value)
            return value and { dirs = value.dirs, to_extract = value.to_extract or {}, missing = value.missing or {} }
        end
        lang.collect = function(bufnr)
            table.insert(calls.collect, bufnr)
            return { main = scope(main), test = scope(test) }
        end
    end

    --- Build a callback that records its name.
    ---@param name string
    ---@return fun()
    local function on(name)
        return function()
            table.insert(events, name)
        end
    end

    before_each(function()
        _, state = helper.reset_vim()
        events, unzips, spinner = {}, {}, {}
        unzip_installed = true
        vim.fn.executable = function(name)
            return name == "unzip" and unzip_installed and 1 or 0
        end
        vim.system = function(command, _, on_exit)
            table.insert(unzips, { command = command, on_exit = on_exit })
        end
        helper.stub_module("reef.ui.spinner", {
            start = function(message)
                table.insert(spinner, "start: " .. message)
            end,
            stop = function(ok, message)
                table.insert(spinner, "stop " .. tostring(ok) .. ": " .. message)
            end,
            cancel = function()
                table.insert(spinner, "cancel")
            end,
        })
        config = helper.reload("deps-explorer.config")
        sources = helper.reload("deps-explorer.sources")
        lang, calls = fake_lang.new()
        ctx = { bufnr = 3, lang = lang }
    end)

    after_each(function()
        helper.clear_stub_modules({ "deps-explorer.config", "deps-explorer.sources", "reef.ui.spinner" })
    end)

    it("loads the source dirs of both scopes for the buffer of the command", function()
        -- when
        sources.load(ctx, { on_done = on("done") })

        -- then
        assert.are.same({ 3 }, calls.collect)
        assert.are.same({ "done" }, events)
        assert.is_true(sources.is_loaded(ctx))
        assert.are.same({ "/deps/alpha", "/deps/beta" }, sources.get_dirs_all(ctx, "main"))
        assert.are.same({ "/deps/alpha", "/deps/beta", "/deps/testkit" }, sources.get_dirs_all(ctx, "test"))
        assert.are.same(sources.get_dirs_all(ctx, "test"), sources.get_dirs_all(ctx))
        assert.are.same(sources.get_dirs(ctx, "test"), sources.get_dirs(ctx))
        assert.are.same({
            "start: Loading dependency sources...",
            "stop true: [Deps Explorer] Loaded 2 main + 3 test sources (0 not available)",
        }, spinner)
    end)

    it("uses the main scope for tests when the language has no test scope", function()
        -- given
        collect_returns({ dirs = { "/deps/alpha" } })

        -- when
        sources.load(ctx)

        -- then
        assert.are.same({ "/deps/alpha" }, sources.get_dirs_all(ctx, "test"))
        assert.are.same({ "/deps/alpha" }, sources.get_dirs(ctx, "test"))
    end)

    it("keeps only the dirs of the include list and then does not read the ignore list", function()
        -- given
        config.setup({ toy = { include = { "beta" }, ignore = { "beta" } } })

        -- when
        sources.load(ctx)

        -- then
        assert.are.same({ "/deps/beta" }, sources.get_dirs(ctx, "main"))
        assert.are.same({ "/deps/beta" }, sources.get_dirs(ctx, "test"))
        assert.are.same({ "/deps/alpha", "/deps/beta" }, sources.get_dirs_all(ctx, "main"))
    end)

    it("drops the dirs of the ignore list when the include list is empty", function()
        -- given
        config.setup({ toy = { ignore = { "beta" } } })

        -- when
        sources.load(ctx)

        -- then
        assert.are.same({ "/deps/alpha" }, sources.get_dirs(ctx, "main"))
        assert.are.same({ "/deps/alpha", "/deps/testkit" }, sources.get_dirs(ctx, "test"))
        assert.are.same({ "/deps/alpha", "/deps/beta", "/deps/testkit" }, sources.get_dirs_all(ctx))
    end)

    it("tells the size of the default search and how many dependencies have no sources", function()
        -- given
        config.setup({ toy = { ignore = { "beta" } } })
        collect_returns(
            { dirs = { "/deps/alpha", "/deps/beta" }, missing = { "gone.jar" } },
            { dirs = { "/deps/alpha", "/deps/beta", "/deps/testkit" }, missing = { "gone.jar", "lost.jar" } }
        )

        -- when
        sources.load(ctx)

        -- then
        assert.are.equal("stop true: [Deps Explorer] Loaded 1 main + 2 test sources (2 not available)", spinner[2])
    end)

    it("extracts each archive once and is loaded only after the last one", function()
        -- given
        config.setup({ toy = { ignore = { "testkit" } } }) -- an ignored dependency is extracted too
        local alpha = { archive = "/zip/alpha.zip", dir = "/deps/alpha" }
        local testkit = { archive = "/zip/testkit.zip", dir = "/deps/testkit" }
        collect_returns(
            { dirs = { "/deps/alpha" }, to_extract = { alpha }, missing = { "gone.jar" } },
            { dirs = { "/deps/alpha", "/deps/testkit" }, to_extract = { alpha, testkit }, missing = { "gone.jar" } }
        )

        -- when
        sources.load(ctx, { on_done = on("first") })
        sources.load(ctx, { on_done = on("queued") })
        unzips[1].on_exit({ code = 0 })
        local loaded_early, events_early = sources.is_loaded(ctx), #events
        unzips[2].on_exit({ code = 0 })

        -- then
        assert.are.equal(2, #unzips)
        assert.are.same({ "unzip", "-o", "-q", "/zip/alpha.zip", "-d", "/deps/alpha" }, unzips[1].command)
        assert.are.same({ "unzip", "-o", "-q", "/zip/testkit.zip", "-d", "/deps/testkit" }, unzips[2].command)
        assert.is_false(loaded_early)
        assert.are.equal(0, events_early)
        assert.is_true(sources.is_loaded(ctx))
        assert.are.same({ "first", "queued" }, events)
        assert.are.same({ 3 }, calls.collect)
        assert.are.equal(
            "stop true: [Deps Explorer] Loaded 1 main + 1 test sources (2 extracted, 1 not available)",
            spinner[2]
        )
    end)

    it("reports an archive that cannot be extracted and still finishes the load, outside the fast event", function()
        -- given: the exit callback of vim.system runs in a fast event, where most of the API is not allowed
        local scheduled = {}
        vim.schedule = function(callback)
            table.insert(scheduled, callback)
        end
        collect_returns({ dirs = { "/deps/bad" }, to_extract = { { archive = "/zip/bad.zip", dir = "/deps/bad" } } })
        sources.load(ctx, { on_done = on("done") })

        -- when
        unzips[1].on_exit({ code = 9 })
        local in_event = { #state.notifications, #spinner, #events, sources.is_loaded(ctx) }
        for _, callback in ipairs(scheduled) do
            callback()
        end

        -- then
        assert.are.same({ 0, 1, 0, false }, in_event) -- the spinner has only its start message
        assert.are.same({
            { message = "[Deps Explorer] Failed to extract: bad.zip", level = vim.log.levels.WARN },
        }, state.notifications)
        assert.are.equal(2, #spinner)
        assert.are.same({ "done" }, events)
        assert.is_true(sources.is_loaded(ctx))
    end)

    it("reports missing dependencies through on_fail only, and the next load tries again", function()
        -- given
        local collect = lang.collect
        lang.collect = function()
            return nil, "Toy server is down"
        end

        -- when
        sources.load(ctx, { on_done = on("done"), on_fail = on("fail") })
        local loaded_after_fail = sources.is_loaded(ctx)
        lang.collect = collect
        sources.load(ctx, { on_done = on("second done") })

        -- then
        assert.is_false(loaded_after_fail)
        assert.are.same({ "fail", "second done" }, events)
        assert.are.same({
            { message = "[Deps Explorer] Toy server is down", level = vim.log.levels.WARN },
        }, state.notifications)
        assert.are.equal(2, #spinner) -- only the second load shows it
    end)

    it("loads again on a direct second load and is not loaded until it ends", function()
        -- given
        sources.load(ctx, { on_done = on("first") })
        collect_returns({ dirs = { "/deps/new" }, to_extract = { { archive = "/zip/new.zip", dir = "/deps/new" } } })

        -- when
        sources.load(ctx, { on_done = on("second") })
        local loaded_early = sources.is_loaded(ctx)
        unzips[1].on_exit({ code = 0 })

        -- then
        assert.is_false(loaded_early)
        assert.is_true(sources.is_loaded(ctx))
        assert.are.same({ "first", "second" }, events)
        assert.are.same({ "/deps/new" }, sources.get_dirs_all(ctx))
    end)

    it("loads once for ensure_loaded and forwards a failure", function()
        -- when
        sources.ensure_loaded(ctx, on("one"), on("fail one"))
        sources.ensure_loaded(ctx, on("two"), on("fail two"))
        sources.reset()
        lang.collect = function()
            return nil
        end
        sources.ensure_loaded(ctx, on("three"), on("fail three"))

        -- then
        assert.are.same({ "one", "two", "fail three" }, events)
        assert.are.same({ 3 }, calls.collect)
        assert.are.equal("[Deps Explorer] Failed to get the dependencies", state.notifications[1].message)
    end)

    it("ignores an extraction that ends after a reset", function()
        -- given
        collect_returns({ dirs = { "/deps/slow" }, to_extract = { { archive = "/zip/slow.zip", dir = "/deps/slow" } } })
        sources.load(ctx, { on_done = on("old") })

        -- when
        sources.reset()
        unzips[1].on_exit({ code = 0 })

        -- then: the reset removes the spinner, and the late end shows no "Loaded" message
        assert.is_false(sources.is_loaded(ctx))
        assert.are.same({}, sources.get_dirs(ctx))
        assert.are.same({}, sources.get_dirs_all(ctx))
        assert.are.same({}, events)
        assert.are.same({ "start: Loading dependency sources...", "cancel" }, spinner)

        -- and a new load works
        sources.load(ctx, { on_done = on("new") })
        unzips[2].on_exit({ code = 0 })
        assert.is_true(sources.is_loaded(ctx))
        assert.are.same({ "new" }, events)
        assert.are.equal(4, #spinner)
    end)

    it("leaves the spinner alone at a reset without a load in progress", function()
        -- given
        sources.load(ctx)

        -- when
        sources.reset()

        -- then
        assert.are.equal(2, #spinner)
        assert.is_false(vim.tbl_contains(spinner, "cancel"))
    end)

    it("lists the modules of the test scope by label and skips dirs without a label", function()
        -- given
        collect_returns({ dirs = {} }, { dirs = { "/deps/zeta", "/deps/unknown", "/deps/alpha" } })
        lang.module_label = function(dir)
            return not dir:match("unknown") and "toy:" .. dir:match("([^/]+)$") or nil
        end

        -- when
        sources.load(ctx)

        -- then
        assert.are.same({
            { label = "toy:alpha", dir = "/deps/alpha" },
            { label = "toy:zeta", dir = "/deps/zeta" },
        }, sources.get_modules(ctx))
    end)

    it("recognises a dependency file by its source dir, not by a common path prefix", function()
        -- given
        sources.load(ctx)

        -- when / then
        assert.is_true(sources.is_dependency_file(ctx, "/deps/testkit/a/B.toy"))
        assert.is_false(sources.is_dependency_file(ctx, "/deps/alpha-fork/B.toy"))
        assert.is_false(sources.is_dependency_file(ctx, "/project/src/B.toy"))
    end)

    it("checks a dependency file against the dirs that a picker kept", function()
        -- given
        sources.load(ctx)
        local kept = { "/old/dep" }

        -- when / then
        assert.is_true(sources.is_dependency_file(ctx, "/old/dep/B.toy", kept))
        assert.is_false(sources.is_dependency_file(ctx, "/deps/testkit/a/B.toy", kept))
    end)

    it("keeps the sources of two languages apart", function()
        -- given
        local other = { bufnr = 3, lang = (fake_lang.new({ id = "other" })) }

        -- when
        sources.load(ctx)

        -- then
        assert.is_true(sources.is_loaded(ctx))
        assert.is_false(sources.is_loaded(other))
        assert.are.same({}, sources.get_dirs_all(other))
        assert.are.same({}, sources.get_modules(other))
    end)

    describe("project modules", function()
        local one, two

        before_each(function()
            one = { bufnr = 3, lang = lang, root = "/repo/one" }
            two = { bufnr = 5, lang = lang, root = "/repo/two" }
        end)

        it("keeps the sources of each module apart and loads each module one time", function()
            -- given
            sources.ensure_loaded(one, on("one"))
            collect_returns({ dirs = { "/deps/gamma" } })

            -- when
            sources.ensure_loaded(two, on("two"))
            sources.ensure_loaded(one, on("one again"))

            -- then
            assert.are.same({ 3, 5 }, calls.collect)
            assert.are.same({ "one", "two", "one again" }, events)
            assert.are.same({ "/deps/alpha", "/deps/beta", "/deps/testkit" }, sources.get_dirs_all(one))
            assert.are.same({ "/deps/alpha", "/deps/beta" }, sources.get_dirs(one, "main"))
            assert.are.same({ "/deps/gamma" }, sources.get_dirs_all(two))
            assert.are.same({ "/deps/gamma" }, sources.get_dirs(two))
            assert.are.same({ { label = "toy:gamma", dir = "/deps/gamma" } }, sources.get_modules(two))
            assert.is_true(sources.is_dependency_file(one, "/deps/beta/B.toy"))
            assert.is_false(sources.is_dependency_file(two, "/deps/beta/B.toy"))
            assert.is_false(sources.is_loaded(ctx)) -- a context without a module has its own state
        end)

        it("gives each module and each language its own key", function()
            -- given
            local other = { bufnr = 3, lang = (fake_lang.new({ id = "other" })), root = "/repo/one" }

            -- when
            local keys = { sources.key(one), sources.key(two), sources.key(ctx), sources.key(other) }

            -- then
            local seen = {}
            for _, key in ipairs(keys) do
                assert.is_nil(seen[key])
                seen[key] = true
            end
            assert.are.equal(sources.key(one), sources.key({ bufnr = 9, lang = lang, root = "/repo/one" }))
        end)

        it("remembers the module of the last command until a reset", function()
            -- when
            local at_start = sources.active_root(lang)
            sources.ensure_loaded(one, on("one"))
            sources.load(two)
            local after_load = sources.active_root(lang)
            sources.ensure_loaded(one, on("one again")) -- loaded already
            local after_command = sources.active_root(lang)
            sources.is_loaded(two) -- a question about a module is not a command
            sources.get_dirs_all(two)
            local after_question = sources.active_root(lang)
            sources.reset()

            -- then
            assert.is_nil(at_start)
            assert.are.equal("/repo/two", after_load)
            assert.are.equal("/repo/one", after_command)
            assert.are.equal("/repo/one", after_question)
            assert.is_nil(sources.active_root(lang))
            assert.is_false(sources.is_loaded(one))
            assert.is_false(sources.is_loaded(two))
        end)

        it(
            "ignores the late end of an extraction of a module that a reset dropped, not that of another module",
            function()
                -- given
                collect_returns({
                    dirs = { "/deps/slow" },
                    to_extract = { { archive = "/zip/slow.zip", dir = "/deps/slow" } },
                })
                sources.load(one, { on_done = on("dropped") })
                sources.reset()
                sources.load(two, { on_done = on("two") })

                -- when
                unzips[1].on_exit({ code = 0 })
                local after_dropped = { sources.is_loaded(one), sources.is_loaded(two), #events }
                unzips[2].on_exit({ code = 0 })

                -- then
                assert.are.same({ false, false, 0 }, after_dropped)
                assert.is_true(sources.is_loaded(two))
                assert.are.same({ "two" }, events)
            end
        )
    end)

    describe("a step of the load that fails", function()
        local archive = { archive = "/zip/a.zip", dir = "/deps/zip" }

        it("tells the user when unzip is not installed, and loads when it is there again", function()
            -- given
            unzip_installed = false
            collect_returns({ dirs = { "/deps/zip" }, to_extract = { archive } })

            -- when
            sources.load(ctx, { on_done = on("done"), on_fail = on("fail") })
            local loaded = sources.is_loaded(ctx)
            unzip_installed = true
            sources.ensure_loaded(ctx, on("second done")) -- must not wait in the queue of the failed load
            unzips[1].on_exit({ code = 0 })

            -- then
            assert.is_false(loaded)
            assert.are.equal(1, #unzips)
            assert.are.same({ "fail", "second done" }, events)
            assert.are.same({
                {
                    message = "[Deps Explorer] `unzip` is not installed: "
                        .. "cannot extract the source archives of the dependencies",
                    level = vim.log.levels.ERROR,
                },
            }, state.notifications)
            assert.are.same({
                "start: Loading dependency sources...",
                "cancel",
                "start: Loading dependency sources...",
                "stop true: [Deps Explorer] Loaded 1 main + 1 test sources (1 extracted, 0 not available)",
            }, spinner)
        end)

        it("does not ask for unzip when there is nothing to extract", function()
            -- given
            unzip_installed = false

            -- when
            sources.load(ctx, { on_done = on("done"), on_fail = on("fail") })

            -- then
            assert.are.same({ "done" }, events)
            assert.are.same({}, state.notifications)
        end)

        it("shows an error of the language module as a message and stays usable", function()
            -- given
            local collect = lang.collect
            lang.collect = function()
                error("toy server went away", 0)
            end

            -- when
            sources.load(ctx, { on_done = on("done"), on_fail = on("fail") })
            sources.load(ctx, { on_done = on("queued?"), on_fail = on("fail again") })
            lang.collect = collect
            sources.ensure_loaded(ctx, on("third done"))

            -- then: no load stays "in progress", so no caller waits in a queue
            assert.are.same({ "fail", "fail again", "third done" }, events)
            assert.are.same({
                { message = "[Deps Explorer] toy server went away", level = vim.log.levels.ERROR },
                { message = "[Deps Explorer] toy server went away", level = vim.log.levels.ERROR },
            }, state.notifications)
        end)

        it("shows an error after the start of the spinner and removes the spinner", function()
            -- given
            lang.module_label = function()
                error("no label", 0)
            end

            -- when
            sources.load(ctx, { on_fail = on("fail") })

            -- then
            assert.are.same({ "fail" }, events)
            assert.are.same({ "start: Loading dependency sources...", "cancel" }, spinner)
            assert.are.same(
                { { message = "[Deps Explorer] no label", level = vim.log.levels.ERROR } },
                state.notifications
            )
            assert.is_false(sources.is_loaded(ctx))
        end)

        it("does not take an error of a caller's callback for an error of the load", function()
            -- when
            local ok, err = pcall(sources.load, ctx, {
                on_done = function()
                    error("picker failed", 0)
                end,
                on_fail = on("fail"),
            })

            -- then
            assert.is_false(ok)
            assert.are.equal("picker failed", err)
            assert.is_true(sources.is_loaded(ctx))
            assert.are.same({}, events)
            assert.are.same({}, state.notifications)
        end)

        it("gives the error of on_fail to the caller when the language has no dependencies", function()
            -- given
            lang.collect = function()
                return nil, "Toy server is down"
            end

            -- when
            local ok, err = pcall(sources.load, ctx, {
                on_fail = function()
                    error("fallback failed", 0)
                end,
            })
            lang.collect = function()
                return { main = { dirs = {}, to_extract = {}, missing = {} } }
            end
            sources.ensure_loaded(ctx, on("next"))

            -- then
            assert.is_false(ok)
            assert.are.equal("fallback failed", err)
            assert.are.equal(1, #state.notifications) -- not a second message for the callback error
            assert.are.same({ "next" }, events)
        end)
    end)
end)
