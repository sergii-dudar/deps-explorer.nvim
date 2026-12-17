--- Dependency source directories, kept per language.
---
--- A language module resolves the dependencies to source directories and archives; this module
--- extracts the archives, applies the include/ignore lists and keeps both the filtered and the
--- unfiltered lists, so the pickers and the import search share one discovery result.

local config = require("deps-explorer.config")
local spinner = require("reef.ui.spinner")

local M = {}

---@class DepsExplorerModule
---@field label string
---@field dir string

---@class DepsExplorerSourcesState
---@field loaded boolean
---@field loading boolean
---@field pending_on_done fun()[]
---@field dirs_main string[]
---@field dirs_main_all string[]
---@field dirs_test string[]
---@field dirs_test_all string[]
---@field modules DepsExplorerModule[] one entry for each source dir

---@type table<string, DepsExplorerSourcesState>
local states = {}

--- Return the state of a language.
---@param lang DepsExplorerLanguage
---@return DepsExplorerSourcesState
local function state_of(lang)
    if not states[lang.id] then
        states[lang.id] = {
            loaded = false,
            loading = false,
            pending_on_done = {},
            dirs_main = {},
            dirs_main_all = {},
            dirs_test = {},
            dirs_test_all = {},
            modules = {},
        }
    end
    return states[lang.id]
end

--- Insert an item into a list once, preserving first-seen order.
---@param list table
---@param seen table
---@param key string
---@param item any
local function insert_once(list, seen, key, item)
    if seen[key] then
        return
    end
    seen[key] = true
    table.insert(list, item)
end

--- Check whether a dependency path matches at least one entry of a dependency list.
---@param lang DepsExplorerLanguage
---@param path string
---@param entries string[]
---@return boolean
function M.matches_any(lang, path, entries)
    for _, entry in ipairs(entries) do
        if lang.dep_matches(path, entry) then
            return true
        end
    end
    return false
end

--- Keep the source dirs that the include/ignore lists allow for the default search.
---@param lang DepsExplorerLanguage
---@param dirs string[]
---@return string[]
local function filter_dirs(lang, dirs)
    local options = config.get(lang)
    return vim.tbl_filter(function(dir)
        if #options.include > 0 then
            return M.matches_any(lang, dir, options.include)
        end
        return not M.matches_any(lang, dir, options.ignore)
    end, dirs)
end

--- Build the sorted module list for the selectors.
---@param lang DepsExplorerLanguage
---@param dirs string[]
---@return DepsExplorerModule[]
local function build_modules(lang, dirs)
    local modules = {}
    local seen = {}
    for _, dir in ipairs(dirs) do
        local label = lang.module_label(dir)
        if label then
            insert_once(modules, seen, label .. "\n" .. dir, { label = label, dir = dir })
        end
    end
    table.sort(modules, function(a, b)
        return a.label < b.label
    end)
    return modules
end

--- Queue a load callback while dependency sources are being resolved.
---@param state DepsExplorerSourcesState
---@param callback? fun()
local function queue_on_done(state, callback)
    if callback then
        table.insert(state.pending_on_done, callback)
    end
end

--- Mark dependency loading as complete and run the queued callbacks.
---@param state DepsExplorerSourcesState
local function finish_load(state)
    state.loaded = true
    state.loading = false
    local callbacks = state.pending_on_done
    state.pending_on_done = {}
    for _, callback in ipairs(callbacks) do
        callback()
    end
end

--- Prepare the missing-sources warning text when dependency sources are unavailable.
---@param lang DepsExplorerLanguage
---@param missing string[]
local function notify_missing(lang, missing)
    if #missing == 0 then
        return
    end
    local lines = {
        string.format("[Deps Explorer] %d dependencies have no sources:", #missing),
    }
    for i, name in ipairs(missing) do
        if i > 10 then
            table.insert(lines, string.format("  ... and %d more", #missing - 10))
            break
        end
        table.insert(lines, "  " .. name)
    end
    table.insert(lines, "")
    vim.list_extend(lines, lang.missing_hint)
    -- NOTE: disable for now notification
    -- vim.notify(table.concat(lines, "\n"), vim.log.levels.WARN)
end

--- Resolve the dependency source dirs of a language, extracting source archives when needed.
--- `on_fail` is called synchronously when loading cannot start because the language module
--- returned no dependencies; `on_done` is never called in that case.
---@param ctx DepsExplorerContext
---@param opts? { on_done?: fun(), on_fail?: fun() }
function M.load(ctx, opts)
    local on_done = opts and opts.on_done
    local on_fail = opts and opts.on_fail
    local lang = ctx.lang
    local state = state_of(lang)

    if state.loading then
        queue_on_done(state, on_done)
        return
    end

    state.loading = true
    state.loaded = false
    state.pending_on_done = {}
    queue_on_done(state, on_done)

    local sources, err = lang.collect(ctx.bufnr)
    if not sources then
        state.loading = false
        state.pending_on_done = {}
        vim.notify("[Deps Explorer] " .. (err or "Failed to get the dependencies"), vim.log.levels.WARN)
        if on_fail then
            on_fail()
        end
        return
    end

    spinner.start("Loading dependency sources...")

    local main = sources.main
    local test = sources.test or main
    state.dirs_main = filter_dirs(lang, main.dirs)
    state.dirs_main_all = main.dirs
    state.dirs_test = filter_dirs(lang, test.dirs)
    state.dirs_test_all = test.dirs
    -- Modules from test (superset) for selectors
    state.modules = build_modules(lang, test.dirs)

    -- Merge the archives and the missing names of both scopes
    local to_extract, missing = {}, {}
    local seen_extract, seen_missing = {}, {}
    for _, scope in ipairs({ test, main }) do
        for _, item in ipairs(scope.to_extract) do
            insert_once(to_extract, seen_extract, item.dir, item)
        end
        for _, name in ipairs(scope.missing) do
            insert_once(missing, seen_missing, name, name)
        end
    end

    if #to_extract == 0 then
        spinner.stop(
            true,
            string.format(
                "[Deps Explorer] Loaded %d main + %d test sources (%d not available)",
                #state.dirs_main,
                #state.dirs_test,
                #missing
            )
        )
        notify_missing(lang, missing)
        finish_load(state)
        return
    end

    -- Extract all pending sources asynchronously
    local pending = #to_extract
    for _, item in ipairs(to_extract) do
        vim.system({ "unzip", "-o", "-q", item.archive, "-d", item.dir }, {}, function(result)
            pending = pending - 1
            if result.code ~= 0 then
                vim.schedule(function()
                    vim.notify(
                        "[Deps Explorer] Failed to extract: " .. vim.fn.fnamemodify(item.archive, ":t"),
                        vim.log.levels.WARN
                    )
                end)
            end
            if pending == 0 then
                vim.schedule(function()
                    spinner.stop(
                        true,
                        string.format(
                            "[Deps Explorer] Loaded %d main + %d test sources (%d extracted, %d not available)",
                            #state.dirs_main,
                            #state.dirs_test,
                            #to_extract,
                            #missing
                        )
                    )
                    notify_missing(lang, missing)
                    finish_load(state)
                end)
            end
        end)
    end
end

--- Run a callback when the dependency sources are loaded, loading them first if needed.
--- `on_fail` runs when they cannot be loaded, so callers can degrade instead of silently doing nothing.
---@param ctx DepsExplorerContext
---@param on_done fun()
---@param on_fail? fun()
function M.ensure_loaded(ctx, on_done, on_fail)
    if M.is_loaded(ctx.lang) then
        on_done()
    else
        M.load(ctx, { on_done = on_done, on_fail = on_fail })
    end
end

--- Check whether the dependency source directories of a language are loaded.
---@param lang DepsExplorerLanguage
---@return boolean loaded true when `M.load()` has completed successfully
function M.is_loaded(lang)
    return state_of(lang).loaded
end

--- Return the filtered dependency source dirs of a scope.
---@param lang DepsExplorerLanguage
---@param scope? "main"|"test" defaults to "test" (superset)
---@return string[] dirs filtered source directories
function M.get_dirs(lang, scope)
    local state = state_of(lang)
    return scope == "main" and state.dirs_main or state.dirs_test
end

--- Return all dependency source dirs of a scope before include/ignore filtering.
---@param lang DepsExplorerLanguage
---@param scope? "main"|"test" defaults to "test" (superset)
---@return string[] dirs unfiltered source directories
function M.get_dirs_all(lang, scope)
    local state = state_of(lang)
    return scope == "main" and state.dirs_main_all or state.dirs_test_all
end

--- Return the dependency modules of a language, sorted by label.
---@param lang DepsExplorerLanguage
---@return DepsExplorerModule[]
function M.get_modules(lang)
    return state_of(lang).modules
end

--- Check whether a file belongs to a dependency rather than to the current project.
---@param lang DepsExplorerLanguage
---@param file string absolute file path
---@return boolean
function M.is_dependency_file(lang, file)
    for _, dir in ipairs(M.get_dirs_all(lang)) do
        if vim.startswith(file, dir .. "/") then
            return true
        end
    end
    return false
end

--- Forget the loaded sources of all languages. An extraction that still runs finishes into the old
--- state, which nobody reads, and its queued callbacks do not run.
function M.reset()
    for _, state in pairs(states) do
        state.pending_on_done = {}
    end
    states = {}
end

return M
