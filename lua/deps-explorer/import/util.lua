--- Helpers shared by quick import and the import picker: search directories (project, preferred,
--- filtered and all dependencies) and the identifier under the cursor.

local sources = require("deps-explorer.sources")

local M = {}

---@class DepsExplorerImportState one user invocation of the import search
---@field ctx DepsExplorerContext
---@field import DepsExplorerImport
---@field options table import options of the language
---@field source_file string
---@field include_deps boolean search the filtered dependency dirs
---@field include_all_deps boolean search all dependency dirs
---@field starts_with boolean
---@field current_word string
---@field word_range { row: integer, col_start: integer, col_end: integer }|nil
---@field cache table cache of the language module, so the searches of one invocation share their lookups

--- Show a message with the name of the import feature.
---@param import DepsExplorerImport
---@param message string
---@param level? integer defaults to INFO
function M.notify(import, message, level)
    vim.notify("[" .. import.name .. "] " .. message, level or vim.log.levels.INFO)
end

--- Return directories without duplicates while preserving their first-seen order.
---@param dirs string[]
---@return string[]
function M.dedup_dirs(dirs)
    local result = {}
    local seen = {}
    for _, dir in ipairs(dirs or {}) do
        if dir ~= "" and not seen[dir] then
            seen[dir] = true
            table.insert(result, dir)
        end
    end
    return result
end

---@type table<string, table<string, string[]>> preferred dirs by language id and scope
local preferred_cache = {}

--- Resolve preferred dependency entries into source directories.
--- Entry formats (with Java coordinates):
--- - `"org.apache.commons"`: include all source dirs matching this group.
--- - `"org.apache.commons:commons-lang3"`: include one artifact.
--- - `"!org.apache.commons.commons-compress"`: exclude matching dirs.
--- - `"org.assertj:assertj-core#org/assertj/core/util;org/assertj/core/api"`:
---   include only specific subdirs inside the matched source dir.
---@param lang DepsExplorerLanguage
---@param entries string[]
---@param all_dirs string[]
---@return string[]
local function resolve_preferred_entries(lang, entries, all_dirs)
    local included = {}
    local with_subpaths = {} -- { entry, subpaths[] }
    local excluded = {}

    for _, entry in ipairs(entries) do
        if entry:match("^!") then
            table.insert(excluded, entry:sub(2))
        elseif entry:find("#", 1, true) then
            local coord, subpaths = entry:match("^(.-)#(.+)$")
            if coord and subpaths then
                table.insert(
                    with_subpaths,
                    { entry = coord, subpaths = vim.split(subpaths, ";", { trimempty = true }) }
                )
            end
        else
            table.insert(included, entry)
        end
    end

    --- Keep the dependency dirs that match at least one entry.
    ---@param wanted string[]
    ---@return string[]
    local function matching_dirs(wanted)
        return vim.tbl_filter(function(dir)
            return sources.matches_any(lang, dir, wanted)
        end, all_dirs)
    end

    -- Resolve full dep dirs
    local dirs = matching_dirs(included)

    -- Resolve deps with subpath restrictions
    for _, item in ipairs(with_subpaths) do
        for _, dep_dir in ipairs(matching_dirs({ item.entry })) do
            for _, subpath in ipairs(item.subpaths) do
                for _, match in ipairs(vim.fn.glob(dep_dir .. "/" .. subpath, false, true)) do
                    if vim.fn.isdirectory(match) == 1 then
                        table.insert(dirs, match)
                    end
                end
            end
        end
    end

    -- Remove excluded dirs
    dirs = vim.tbl_filter(function(dir)
        return not sources.matches_any(lang, dir, excluded)
    end, dirs)

    return M.dedup_dirs(dirs)
end

--- Get cached preferred dependency dirs for the scope of the source buffer.
--- They come from the unfiltered source dirs, so they can include libraries that are outside the
--- default filtered dependency set.
---@param state DepsExplorerImportState
---@return string[]
local function get_preferred_dirs(state)
    local ctx = state.ctx
    if not sources.is_loaded(ctx) then
        return {}
    end
    local scope = state.import.scope(ctx.bufnr)
    local key = sources.key(ctx)
    preferred_cache[key] = preferred_cache[key] or {}
    local cache = preferred_cache[key]
    if not cache[scope] then
        -- Test scope always includes main preferred deps
        local entries = vim.list_extend({}, scope == "test" and state.options.preferred_test or {})
        vim.list_extend(entries, state.options.preferred_main)
        cache[scope] = resolve_preferred_entries(ctx.lang, entries, sources.get_dirs_all(ctx, scope))
    end
    return cache[scope]
end

--- Clear cached preferred dependency directories after a reset of the dependency sources.
function M.clear_preferred_cache()
    preferred_cache = {}
end

--- Build quick-import search directories from project sources and preferred deps.
--- This intentionally excludes full dependency source dirs for speed; the picker
--- path can widen scope with `<C-d>` / `<C-a>` when the focused search misses.
---@param state DepsExplorerImportState
---@return string[] dirs deduplicated source directories for the fast ripgrep pass
function M.get_quick_search_dirs(state)
    local dirs = vim.list_extend({}, state.import.project_dirs(state.ctx.bufnr, state.options))
    vim.list_extend(dirs, get_preferred_dirs(state))
    return M.dedup_dirs(dirs)
end

--- Build the directory list for the current import picker state.
--- Always starts with the project source dirs. Preferred dependency dirs are added when
--- dependency sources are loaded. Picker toggles then optionally append filtered dependency
--- dirs (`include_deps`) or every dependency dir (`include_all_deps`).
---@param state DepsExplorerImportState
---@return string[] dirs deduplicated search directories
function M.get_search_dirs(state)
    local lang, bufnr = state.ctx.lang, state.ctx.bufnr
    local dirs = vim.list_extend({}, state.import.project_dirs(bufnr, state.options))
    if #dirs == 0 then
        -- fallback: the project dir of the files/grep pickers
        local src_dir = lang.project_src_dir(bufnr)
        if src_dir then
            table.insert(dirs, src_dir)
        end
    end

    -- Include preferred deps by default (if deps are loaded)
    vim.list_extend(dirs, get_preferred_dirs(state))

    local scope = state.import.scope(bufnr)
    if state.include_all_deps then
        vim.list_extend(dirs, sources.get_dirs_all(state.ctx, scope))
    elseif state.include_deps then
        vim.list_extend(dirs, sources.get_dirs(state.ctx, scope))
    end
    return M.dedup_dirs(dirs)
end

--- Return the range and text of the identifier under the cursor in the current window.
--- Mirrors Vim's `<cword>` semantics: when the cursor is on a keyword char the whole
--- run is taken; otherwise the next keyword run on the line is used. Keyword chars are
--- `[%w_]` (identifier chars). Coordinates are 0-indexed, `col_end` exclusive, ready
--- for `nvim_buf_get_text` / `nvim_buf_set_text`.
---@return { row: integer, col_start: integer, col_end: integer }|nil range
---@return string|nil word
function M.cword_range()
    local pos = vim.api.nvim_win_get_cursor(0)
    local row = pos[1] - 1 -- 0-indexed row
    local line = vim.api.nvim_get_current_line()
    local n = #line
    if n == 0 then
        return nil, nil
    end

    --- Check whether the byte at a 1-indexed column is a keyword char.
    ---@param i integer
    ---@return boolean
    local function is_kw(i)
        return line:sub(i, i):match("[%w_]") ~= nil
    end

    local ci = pos[2] + 1 -- 1-indexed byte column into the line
    if ci > n then
        ci = n
    end
    -- Cursor not on a keyword char: advance to the start of the next keyword run.
    if not is_kw(ci) then
        local j = ci
        while j <= n and not is_kw(j) do
            j = j + 1
        end
        if j > n then
            return nil, nil
        end
        ci = j
    end

    local s = ci
    while s > 1 and is_kw(s - 1) do
        s = s - 1
    end
    local e = ci
    while e < n and is_kw(e + 1) do
        e = e + 1
    end

    return { row = row, col_start = s - 1, col_end = e }, line:sub(s, e)
end

--- Complete a typed prefix under the cursor to the full imported member name.
--- After an import is added for a prefix search (cursor on `SIGNE`, member
--- `SIGNED_NUM`), this rewrites the identifier in place. It is a no-op when there is
--- no member, the text already equals the member, the member does not start with the
--- typed word (an unrelated pick from the picker), or the captured range no longer
--- holds the originally-typed word (buffer edited / cursor moved since invocation).
--- Call this BEFORE the import line is inserted so the captured row stays valid — the
--- import line is inserted above the usage and would otherwise shift it down.
---@param bufnr integer
---@param range { row: integer, col_start: integer, col_end: integer }|nil
---@param expected string the word originally under the cursor
---@param member string|nil the full member name to write
function M.complete_word_in_buffer(bufnr, range, expected, member)
    if not range or not member or member == "" or member == expected then
        return
    end
    -- Only a genuine prefix completion may touch the buffer. The picker lets the user edit
    -- the live search and pick an unrelated member (cursor on `assertThat`, pick `fail`);
    -- that must add the import without swapping the identifier under the cursor.
    if member:sub(1, #expected) ~= expected then
        return
    end
    if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
        return
    end
    local ok, cur = pcall(vim.api.nvim_buf_get_text, bufnr, range.row, range.col_start, range.row, range.col_end, {})
    if not ok or cur[1] ~= expected then
        return
    end
    vim.api.nvim_buf_set_text(bufnr, range.row, range.col_start, range.row, range.col_end, { member })
end

--- Insert the import of a candidate into the source buffer.
---@param state DepsExplorerImportState
---@param candidate DepsExplorerImportCandidate with an import line
function M.apply(state, candidate)
    -- Complete the typed prefix to the full member before inserting the import:
    -- the import line goes above the usage and would shift the captured row.
    M.complete_word_in_buffer(state.ctx.bufnr, state.word_range, state.current_word, candidate.member)
    state.import.insert(candidate.line, state.ctx.bufnr)
end

return M
