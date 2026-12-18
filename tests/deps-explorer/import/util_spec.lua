local fake_lang = require("deps-explorer.fake_lang")
local helper = require("reef.spec_helper")

describe("deps-explorer.import.util", function()
    local util
    local state
    local lang
    local calls
    local import_state
    local loaded
    local scope

    local SOURCES = {
        main = { all = { "/deps/alpha", "/deps/beta" }, filtered = { "/deps/alpha" } },
        test = { all = { "/deps/alpha", "/deps/beta", "/deps/testkit" }, filtered = { "/deps/testkit" } },
    }
    --- The project module "/repo/two" has one other dependency.
    local SOURCES_TWO = {
        main = { all = { "/deps/gamma" }, filtered = { "/deps/gamma" } },
        test = { all = { "/deps/gamma" }, filtered = { "/deps/gamma" } },
    }

    --- Return the sources of the project module of a context. Fails for a call with the language only.
    ---@param ctx table
    ---@return table
    local function sources_of(ctx)
        assert.is_table(ctx.lang)
        return ctx.root == "/repo/two" and SOURCES_TWO or SOURCES
    end

    before_each(function()
        _, state = helper.reset_vim()
        loaded, scope = true, "main"
        helper.stub_module("deps-explorer.sources", {
            key = function(ctx)
                return ctx.lang.id .. " " .. (ctx.root or "")
            end,
            is_loaded = function(ctx)
                return sources_of(ctx) and loaded
            end,
            get_dirs = function(ctx, wanted)
                return sources_of(ctx)[wanted].filtered
            end,
            get_dirs_all = function(ctx, wanted)
                return sources_of(ctx)[wanted].all
            end,
            matches_any = function(language, dir, entries)
                for _, entry in ipairs(entries) do
                    if language.dep_matches(dir, entry) then
                        return true
                    end
                end
                return false
            end,
        })
        util = helper.reload("deps-explorer.import.util")
        lang, calls = fake_lang.new()
        lang.import.scope = function()
            return scope
        end
        import_state = {
            ctx = { bufnr = 1, lang = lang },
            import = lang.import,
            options = { preferred_main = {}, preferred_test = {} },
            include_deps = false,
            include_all_deps = false,
            current_word = "",
            cache = {},
        }
    end)

    after_each(function()
        helper.clear_stub_modules({ "deps-explorer.import.util", "deps-explorer.sources" })
    end)

    it("deduplicates directories while preserving first-seen order", function()
        -- given
        local dirs = { "/a", "", "/b", "/a", "/c", "/b" }

        -- when
        local deduped = util.dedup_dirs(dirs)

        -- then
        assert.are.same({ "/a", "/b", "/c" }, deduped)
    end)

    describe("search dirs", function()
        it("searches the project and the preferred dependencies for quick import", function()
            -- given
            import_state.options.preferred_main = { "beta" }
            import_state.include_all_deps = true -- only for the picker

            -- when
            local dirs = util.get_quick_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, dirs)
        end)

        it("searches only the project while the dependencies are not loaded", function()
            -- given
            import_state.options.preferred_main = { "beta" }
            loaded = false

            -- when
            local before_load = util.get_quick_search_dirs(import_state)
            loaded = true
            local after_load = util.get_quick_search_dirs(import_state)

            -- then: the empty result from before the load is not cached
            assert.are.same({ "/project-1/src/main" }, before_load)
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, after_load)
        end)

        it("adds the main preferred dependencies to the test scope, not the other way round", function()
            -- given
            import_state.options = { preferred_main = { "beta" }, preferred_test = { "testkit", "alpha" } }

            -- when
            local main_dirs = util.get_quick_search_dirs(import_state)
            scope = "test"
            local test_dirs = util.get_quick_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, main_dirs)
            assert.are.same({ "/project-1/src/main", "/deps/alpha", "/deps/beta", "/deps/testkit" }, test_dirs)
            assert.are.same({ "beta" }, import_state.options.preferred_main)
            assert.are.same({ "testkit", "alpha" }, import_state.options.preferred_test)
        end)

        it("offers no dependency of the test scope to a main file", function()
            -- given
            import_state.options.preferred_main = { "beta", "testkit" }

            -- when
            local dirs = util.get_quick_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, dirs)
        end)

        it("uses the buffer where the search started, not the current one", function()
            -- given
            state.current_buf = 99 -- the picker window has its own buffer
            lang.import.scope = function(bufnr)
                return bufnr == 1 and "test" or "main"
            end
            import_state.options.preferred_test = { "beta" }
            import_state.include_all_deps = true

            -- when
            local quick = util.get_quick_search_dirs(import_state)
            local all = util.get_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, quick)
            assert.are.same({ "/project-1/src/main", "/deps/beta", "/deps/alpha", "/deps/testkit" }, all)
        end)

        it("keeps the dependencies of two languages apart and their project dirs unchanged", function()
            -- given
            local other = fake_lang.new({ id = "other" })
            local project_dirs = { "/other/src" }
            other.import.project_dirs = function()
                return project_dirs
            end
            local other_state = {
                ctx = { bufnr = 1, lang = other },
                import = other.import,
                options = { preferred_main = { "alpha" }, preferred_test = {} },
            }
            import_state.options.preferred_main = { "beta" }

            -- when
            local dirs = util.get_quick_search_dirs(import_state)
            local other_dirs = util.get_quick_search_dirs(other_state)
            util.get_search_dirs(other_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, dirs)
            assert.are.same({ "/other/src", "/deps/alpha" }, other_dirs)
            assert.are.same({ "/other/src" }, project_dirs)
        end)

        it("excludes '!' entries and restricts '#' entries to existing sub-directories", function()
            -- given
            scope = "test"
            import_state.options.preferred_main = { "/deps", "!alpha", "!testkit" }
            import_state.options.preferred_test = { "testkit#core/api;core/missing;core/util;", "beta#" }
            vim.fn.glob = function(path, _, list)
                return list and { path } or path
            end
            vim.fn.isdirectory = function(path)
                return path:match("missing") and 0 or 1
            end

            -- when
            local with_exclude = util.get_quick_search_dirs(import_state)
            util.clear_preferred_cache()
            import_state.options.preferred_main = { "alpha" }
            local with_subpath = util.get_quick_search_dirs(import_state)

            -- then: an exclusion also removes the sub-directories of the dependency
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, with_exclude)
            assert.are.same({
                "/project-1/src/main",
                "/deps/alpha",
                "/deps/testkit/core/api",
                "/deps/testkit/core/util",
            }, with_subpath)
        end)

        it("keeps the dependencies of each project module apart", function()
            -- given
            local two = {}
            for key, value in pairs(import_state) do
                two[key] = value
            end
            two.ctx = { bufnr = 1, lang = lang, root = "/repo/two" }
            import_state.options.preferred_main = { "/deps" }

            -- when
            local one_dirs = util.get_quick_search_dirs(import_state)
            local two_dirs = util.get_quick_search_dirs(two)
            import_state.options.preferred_main = {}
            util.clear_preferred_cache()
            two.include_deps = true
            local two_filtered = util.get_search_dirs(two)
            two.include_deps, two.include_all_deps = false, true
            local two_all = util.get_search_dirs(two)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/alpha", "/deps/beta" }, one_dirs)
            assert.are.same({ "/project-1/src/main", "/deps/gamma" }, two_dirs)
            assert.are.same({ "/project-1/src/main", "/deps/gamma" }, two_filtered)
            assert.are.same({ "/project-1/src/main", "/deps/gamma" }, two_all)
        end)

        it("caches the preferred dependencies until clear_preferred_cache()", function()
            -- given
            import_state.options.preferred_main = { "beta" }
            util.get_quick_search_dirs(import_state)
            import_state.options.preferred_main = { "alpha" }

            -- when
            local cached = util.get_quick_search_dirs(import_state)
            util.clear_preferred_cache()
            local cleared = util.get_quick_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, cached)
            assert.are.same({ "/project-1/src/main", "/deps/alpha" }, cleared)
        end)

        it("widens the picker search to the filtered or to all dependencies of the scope", function()
            -- given
            scope = "test"
            import_state.options.preferred_main = { "beta" }

            -- when
            local default = util.get_search_dirs(import_state)
            import_state.include_deps = true
            local filtered = util.get_search_dirs(import_state)
            import_state.include_deps, import_state.include_all_deps = false, true
            local all = util.get_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src/main", "/deps/beta" }, default)
            assert.are.same({ "/project-1/src/main", "/deps/beta", "/deps/testkit" }, filtered)
            assert.are.same({ "/project-1/src/main", "/deps/beta", "/deps/alpha", "/deps/testkit" }, all)
        end)

        it("falls back to the project dir of the pickers when there are no import source dirs", function()
            -- given
            lang.import.project_dirs = function()
                return {}
            end

            -- when
            local with_src = util.get_search_dirs(import_state)
            lang.project_src_dir = function()
                return nil
            end
            local without_src = util.get_search_dirs(import_state)

            -- then
            assert.are.same({ "/project-1/src" }, with_src)
            assert.are.same({}, without_src)
        end)
    end)

    describe("cword_range", function()
        --- Return the range and the word for a line and a 0-indexed cursor column.
        ---@param line string
        ---@param col integer
        local function at(line, col)
            state.current_line = line
            state.cursor = { 3, col }
            return util.cword_range()
        end

        it("takes the whole identifier around the cursor", function()
            -- when
            local range, word = at("int x = MAX_VALUE;", 11)

            -- then
            assert.are.equal("MAX_VALUE", word)
            assert.are.same({ row = 2, col_start = 8, col_end = 17 }, range)
        end)

        it("takes the next identifier when the cursor is between two of them", function()
            -- when
            local range, word = at("call( foo );", 4)

            -- then
            assert.are.equal("foo", word)
            assert.are.same({ row = 2, col_start = 6, col_end = 9 }, range)
            assert.are.equal("a", select(2, at("x = a", 2)))
        end)

        it("returns nothing without an identifier at or after the cursor", function()
            -- when / then
            assert.is_nil(at("", 0))
            assert.is_nil(at("foo();", 5))
        end)

        it("reaches an identifier at both ends of the line", function()
            -- when
            local _, first = at("foo", 0)
            local _, past_end = at("foo", 3)

            -- then
            assert.are.equal("foo", first)
            assert.are.equal("foo", past_end)
        end)
    end)

    describe("complete_word_in_buffer", function()
        local range = { row = 0, col_start = 0, col_end = 8 }

        before_each(function()
            state.buffer_lines[1] = { "assertTh(1);" }
        end)

        it("completes the cursor word only when the member extends it", function()
            -- when
            util.complete_word_in_buffer(1, range, "assertTh", "fail")
            util.complete_word_in_buffer(1, range, "assertTh", "ASSERTTHAT")
            local unrelated = state.set_text
            util.complete_word_in_buffer(1, range, "assertTh", "assertThat")
            local completed = state.set_text

            -- then
            assert.is_nil(unrelated)
            assert.are.same(
                { bufnr = 1, start_row = 0, start_col = 0, end_row = 0, end_col = 8, lines = { "assertThat" } },
                completed
            )
        end)

        it("writes the member into the row of the word", function()
            -- given
            state.buffer_lines[1] = { "first", "second", "assertTh(1);" }

            -- when
            util.complete_word_in_buffer(1, { row = 2, col_start = 0, col_end = 8 }, "assertTh", "assertThat")

            -- then
            assert.are.equal(2, state.set_text.start_row)
            assert.are.equal(2, state.set_text.end_row)
        end)

        it("leaves the buffer alone when there is nothing to complete or the text has changed", function()
            -- when
            util.complete_word_in_buffer(1, range, "assertTh", "assertTh")
            util.complete_word_in_buffer(1, range, "assertTh", nil)
            util.complete_word_in_buffer(1, nil, "assertTh", "assertThat")
            state.buffer_lines[1] = { "somethingElse" }
            util.complete_word_in_buffer(1, range, "assertTh", "assertThat")

            -- then
            assert.is_nil(state.set_text)
        end)
    end)

    it("completes the word before it inserts the import line above it", function()
        -- given
        state.buffer_lines[1] = { "assertTh(1);" }
        import_state.current_word = "assertTh"
        import_state.word_range = { row = 0, col_start = 0, col_end = 8 }
        local completed_before_insert
        lang.import.insert = function(line, bufnr)
            completed_before_insert = state.set_text ~= nil
            table.insert(calls.insert, { line = line, bufnr = bufnr })
        end

        -- when
        util.apply(import_state, { line = "use pkg::Assert::assertThat", member = "assertThat" })

        -- then
        assert.is_true(completed_before_insert)
        assert.are.same({ { line = "use pkg::Assert::assertThat", bufnr = 1 } }, calls.insert)
    end)

    it("inserts the import line also when the row of the word no longer exists", function()
        -- given
        import_state.current_word = "assertTh"
        import_state.word_range = { row = 50, col_start = 0, col_end = 8 }
        vim.api.nvim_buf_get_text = function()
            error("Index out of bounds") -- as Neovim does for a row after the last line
        end

        -- when
        util.apply(import_state, { line = "use pkg::Assert::assertThat", member = "assertThat" })

        -- then
        assert.is_nil(state.set_text)
        assert.are.equal("use pkg::Assert::assertThat", calls.insert[1].line)
    end)

    it("shows messages with the name of the import feature", function()
        -- when
        util.notify(lang.import, "Added")
        util.notify(lang.import, "Broken", vim.log.levels.WARN)

        -- then
        assert.are.same({
            { message = "[Toy Import] Added", level = vim.log.levels.INFO },
            { message = "[Toy Import] Broken", level = vim.log.levels.WARN },
        }, state.notifications)
    end)
end)
