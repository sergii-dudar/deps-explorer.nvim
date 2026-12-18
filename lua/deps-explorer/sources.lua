--- Dependency source directories, kept for each project module of a language.
---
--- A language module resolves the dependencies to source directories and archives; this module
--- extracts the archives, applies the include/ignore lists and keeps both the filtered and the
--- unfiltered lists, so the pickers and the import search share one discovery result.
---
--- The modules of one repository have different dependencies, so each module has its own lists. They
--- load at the first command from a buffer of that module.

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

---@type table<string, DepsExplorerSourcesState> state by project module, see `M.key()`
local states = {}

---@type table<string, string> by language id: the project module that the last command used
local active_roots = {}

--- Return the key of the project module of a context, for state that is kept for each module.
---@param ctx DepsExplorerContext
---@return string
function M.key(ctx)
    return ctx.lang.id .. "\n" .. (ctx.root or "")
end

--- Return the state of the project module of a context.
---@param ctx DepsExplorerContext
---@return DepsExplorerSourcesState
local function state_of(ctx)
    local key = M.key(ctx)
    if not states[key] then
        states[key] = {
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
    return states[key]
end

--- Return the project module that the last command of a language used. A buffer that is in no project
--- module, such as a file of a dependency, uses the sources of this module.
---@param lang DepsExplorerLanguage
---@return string|nil root
function M.active_root(lang)
    return active_roots[lang.id]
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

--- Do the steps of a load: collect the dependencies and start the extraction of their source archives.
--- A step can raise an error, which `M.load()` handles. The callbacks of the callers do not run here,
--- so that an error of a callback is not taken for an error of a step.
---@param ctx DepsExplorerContext
---@param state DepsExplorerSourcesState
---@param on_fail? fun()
---@return fun()|nil after what `M.load()` runs after the steps; nil while the extraction runs
local function start_load(ctx, state, on_fail)
    local lang = ctx.lang

    local sources, err = lang.collect(ctx.bufnr)
    if not sources then
        state.loading = false
        state.pending_on_done = {}
        vim.notify("[Deps Explorer] " .. (err or "Failed to get the dependencies"), vim.log.levels.WARN)
        return on_fail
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
        return function()
            finish_load(state)
        end
    end

    if vim.fn.executable("unzip") ~= 1 then
        error("`unzip` is not installed: cannot extract the source archives of the dependencies", 0)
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
                    if states[M.key(ctx)] ~= state then
                        return -- a reset dropped this load; its spinner is gone, and a new load can run
                    end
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

--- Resolve the dependency source dirs of a project module, extracting source archives when needed.
--- `on_fail` is called synchronously when loading cannot start: the language module returned no
--- dependencies, or a step raised an error, which the user gets as a message. `on_done` is never called
--- in that case.
---@param ctx DepsExplorerContext
---@param opts? { on_done?: fun(), on_fail?: fun() }
function M.load(ctx, opts)
    local on_done = opts and opts.on_done
    local on_fail = opts and opts.on_fail
    local state = state_of(ctx)
    active_roots[ctx.lang.id] = ctx.root

    if state.loading then
        queue_on_done(state, on_done)
        return
    end

    state.loading = true
    state.loaded = false
    state.pending_on_done = {}
    queue_on_done(state, on_done)

    local ok, after = pcall(start_load, ctx, state, on_fail)
    if ok then
        if after then
            after()
        end
        return
    end
    -- A step raised an error. Without this, the state stays in `loading` and each later command only
    -- waits in the queue.
    state.loading = false
    state.pending_on_done = {}
    spinner.cancel()
    vim.notify("[Deps Explorer] " .. tostring(after), vim.log.levels.ERROR)
    if on_fail then
        on_fail()
    end
end

--- Run a callback when the dependency sources are loaded, loading them first if needed.
--- `on_fail` runs when they cannot be loaded, so callers can degrade instead of silently doing nothing.
---@param ctx DepsExplorerContext
---@param on_done fun()
---@param on_fail? fun()
function M.ensure_loaded(ctx, on_done, on_fail)
    active_roots[ctx.lang.id] = ctx.root
    if M.is_loaded(ctx) then
        on_done()
    else
        M.load(ctx, { on_done = on_done, on_fail = on_fail })
    end
end

--- Check whether the dependency source directories of a project module are loaded.
---@param ctx DepsExplorerContext
---@return boolean loaded true when `M.load()` has completed successfully
function M.is_loaded(ctx)
    return state_of(ctx).loaded
end

--- Return the filtered dependency source dirs of a scope.
---@param ctx DepsExplorerContext
---@param scope? "main"|"test" defaults to "test" (superset)
---@return string[] dirs filtered source directories
function M.get_dirs(ctx, scope)
    local state = state_of(ctx)
    return scope == "main" and state.dirs_main or state.dirs_test
end

--- Return all dependency source dirs of a scope before include/ignore filtering.
---@param ctx DepsExplorerContext
---@param scope? "main"|"test" defaults to "test" (superset)
---@return string[] dirs unfiltered source directories
function M.get_dirs_all(ctx, scope)
    local state = state_of(ctx)
    return scope == "main" and state.dirs_main_all or state.dirs_test_all
end

--- Return the dependency modules of a project module, sorted by label.
---@param ctx DepsExplorerContext
---@return DepsExplorerModule[]
function M.get_modules(ctx)
    return state_of(ctx).modules
end

--- Check whether a file belongs to a dependency rather than to the current project.
---@param ctx DepsExplorerContext
---@param file string absolute file path
---@param dirs? string[] dependency source dirs to check; defaults to the dirs that are loaded now
---@return boolean
function M.is_dependency_file(ctx, file, dirs)
    for _, dir in ipairs(dirs or M.get_dirs_all(ctx)) do
        if vim.startswith(file, dir .. "/") then
            return true
        end
    end
    return false
end

--- Forget the loaded sources of all project modules. An extraction that still runs finishes into the
--- old state, which nobody reads: its queued callbacks do not run, its spinner goes away here, and its
--- end shows no message.
function M.reset()
    for _, state in pairs(states) do
        state.pending_on_done = {}
        if state.loading then
            spinner.cancel()
        end
    end
    states = {}
    active_roots = {}
end

return M
