--- Search and browse the source code of the project dependencies, and insert imports from it.
---
--- The core is language-agnostic. A language module (`lang/<id>/`) resolves the dependencies of a
--- project to source directories, opens their files and parses import candidates; `lang.lua` has the
--- contract. Every command works on the language and the project module of the current buffer: each
--- module of a repository has its own dependencies.
---
--- Public API:
--- - `M.setup(opts)`: Set the options, by language id.
--- - `M.find_files()`: Open a file picker over the dependency sources.
--- - `M.grep()`: Open a grep picker over the dependency sources.
--- - `M.grep_word()`: The same, seeded with the word under the cursor.
--- - `M.explore()`: Open a tree explorer for the sources of one dependency.
--- - `M.quick_import()`: Resolve and insert an import for the word under cursor.
--- - `M.find_import()`: Open the interactive import picker for the word under cursor.
--- - `M.load_sources(opts)`: Load the dependency source dirs, extracting source archives when needed.
--- - `M.reset()`: Forget the loaded sources of all project modules (also `:DepsExplorerReset`).
--- - `M.is_loaded(bufnr)`, `M.get_source_dirs(scope, bufnr)`, `M.get_source_dirs_all(scope, bufnr)`,
---   `M.get_exclude(bufnr)`: State for other tools.

local config = require("deps-explorer.config")
local import = require("deps-explorer.import")
local import_util = require("deps-explorer.import.util")
local lang = require("deps-explorer.lang")
local picker = require("deps-explorer.picker")
local sources = require("deps-explorer.sources")

local M = {}

--- Set the options. Works without this call: then every dependency is in the default search.
---@param opts? table<string, table> options by language id, see `deps-explorer.config`
function M.setup(opts)
    config.setup(opts)
end

--- Open a file picker over dependency sources, loading them first if needed.
function M.find_files()
    local ctx = lang.context()
    if ctx then
        picker.find_files(ctx)
    end
end

--- Open a grep picker over dependency sources, loading them first if needed.
function M.grep()
    local ctx = lang.context()
    if ctx then
        picker.grep(ctx)
    end
end

--- Grep dependency sources, seeding the search with the word under the cursor.
--- Same picker as M.grep, just pre-filled — refine or clear the prompt as usual.
function M.grep_word()
    local ctx = lang.context()
    if ctx then
        local word = vim.fn.expand("<cword>")
        picker.grep(ctx, word ~= "" and word or nil)
    end
end

--- Prompt for a dependency module and open a tree explorer for its extracted sources.
function M.explore()
    local ctx = lang.context()
    if ctx then
        picker.explore(ctx)
    end
end

--- Resolve and insert an import for the word under the cursor.
function M.quick_import()
    local ctx = lang.context()
    if ctx then
        import.quick_import(ctx)
    end
end

--- Open the interactive import picker for the word under the cursor.
function M.find_import()
    local ctx = lang.context()
    if ctx then
        import.find(ctx)
    end
end

--- Load the dependency source dirs, extracting source archives when needed.
--- `on_fail` is called synchronously when loading cannot start (no supported language, no
--- dependencies); `on_done` is never called in that case.
---@param opts? { on_done?: fun(), on_fail?: fun(), bufnr?: integer }
function M.load_sources(opts)
    opts = opts or {}
    local ctx = lang.context(opts.bufnr)
    if ctx then
        sources.load(ctx, opts)
    elseif opts.on_fail then
        opts.on_fail()
    end
end

--- Forget the loaded dependency sources, the explored module and the preferred dependencies.
function M.reset()
    sources.reset()
    picker.reset()
    import_util.clear_preferred_cache()
    vim.notify("[Deps Explorer] Cache cleared. Will reload on next use.", vim.log.levels.INFO)
end

vim.api.nvim_create_user_command("DepsExplorerReset", function()
    M.reset()
end, { desc = "Clear dependency sources cache and reload on next use" })

--- Check whether the dependency source directories are loaded.
---@param bufnr? integer
---@return boolean loaded true when `M.load_sources()` has completed successfully
function M.is_loaded(bufnr)
    local ctx = lang.find_context(bufnr)
    return ctx ~= nil and sources.is_loaded(ctx)
end

--- Return the filtered dependency source dirs of a scope.
---@param scope? "main"|"test" defaults to "test" (superset)
---@param bufnr? integer
---@return string[] dirs filtered source directories
function M.get_source_dirs(scope, bufnr)
    local ctx = lang.find_context(bufnr)
    return ctx and sources.get_dirs(ctx, scope) or {}
end

--- Return all dependency source dirs of a scope before include/ignore filtering.
---@param scope? "main"|"test" defaults to "test" (superset)
---@param bufnr? integer
---@return string[] dirs unfiltered source directories
function M.get_source_dirs_all(scope, bufnr)
    local ctx = lang.find_context(bufnr)
    return ctx and sources.get_dirs_all(ctx, scope) or {}
end

--- Return the Snacks picker exclude globs of the language.
---@param bufnr? integer
---@return string[] exclude glob patterns passed to the Snacks pickers
function M.get_exclude(bufnr)
    local language = lang.resolve(bufnr)
    return language and language.exclude or {}
end

return M
