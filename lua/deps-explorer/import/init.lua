--- Import search for members that the language server does not import by itself.
---
--- Two user-facing workflows:
--- - `M.quick_import()`: fast ripgrep lookup for the word under cursor, with automatic
---   insertion when there is one import candidate.
--- - `M.find()`: interactive Snacks picker for browsing members and widening the search scope.
---
--- Search scope:
--- - Quick import loads dependency sources, then searches the project sources plus the
---   `preferred_main` / `preferred_test` dependencies. This keeps the fast path small and predictable.
--- - When dependency sources cannot be loaded, quick import and the picker fallback degrade to
---   project sources only.
--- - The picker starts with project sources plus preferred dependencies when dependency sources are
---   already loaded. Inside the picker, `<C-d>` toggles filtered dependency dirs and `<C-a>` toggles
---   all dependency dirs.

local config = require("deps-explorer.config")
local lang = require("deps-explorer.lang")
local picker = require("deps-explorer.import.picker")
local sources = require("deps-explorer.sources")
local util = require("deps-explorer.import.util")

local M = {}

--- Create isolated picker/search state for one user invocation.
--- The state keeps the source buffer, current word, picker toggles and a per-invocation cache,
--- so quick-import and picker paths do not share stale buffer-specific data.
---@param ctx DepsExplorerContext
---@return DepsExplorerImportState|nil state nil when the language has no import search, or the buffer
---is not a source file of the language
local function new_state(ctx)
    local import = ctx.lang.import
    if not import then
        vim.notify("[Deps Explorer] No import search for " .. ctx.lang.name, vim.log.levels.WARN)
        return nil
    end
    -- The language of a build file or a resource comes from its project, but an import line has a
    -- meaning only in a source file.
    if not lang.is_source_buffer(ctx.lang, ctx.bufnr) then
        util.notify(import, "This buffer is not a " .. ctx.lang.name .. " file", vim.log.levels.WARN)
        return nil
    end
    -- Capture the identifier and its buffer range together so prefix completion
    -- (e.g. cursor on SIGNE -> SIGNED_NUM) can rewrite exactly the typed text.
    local word_range, cword = util.cword_range()
    return {
        ctx = ctx,
        import = import,
        options = config.get(ctx.lang).import,
        source_file = vim.api.nvim_buf_get_name(ctx.bufnr),
        include_deps = false,
        include_all_deps = false,
        starts_with = false,
        current_word = cword or "",
        word_range = word_range,
        cache = {},
    }
end

--- Format a quick-import choice for `vim.ui.select`.
---@param state DepsExplorerImportState
---@return fun(item: DepsExplorerImportCandidate): string label in `Class.member  (package)` form
local function make_format_select_item(state)
    return function(item)
        return item.owner .. state.import.separator .. (item.member or "*") .. "  (" .. item.package .. ")"
    end
end

--- Open the full picker after a quick-import miss or cancelled selection.
--- The fallback starts in all-dependencies mode so missed preferred-dep results
--- are discoverable without requiring another keypress.
---@param state DepsExplorerImportState
local function fallback_to_find(state)
    if not state.options.fallback_to_find then
        return
    end
    state.include_all_deps = true
    state.include_deps = false
    local function open_picker()
        picker.open(state)
    end
    -- Without dependency sources the picker still covers the project sources.
    sources.ensure_loaded(state.ctx, open_picker, open_picker)
end

--- Parse rg output lines into deduplicated import candidates.
---@param state DepsExplorerImportState
---@param stdout string
---@return DepsExplorerImportCandidate[]
local function parse_rg_results(state, stdout)
    local import, word = state.import, state.current_word
    local seen = {}
    local items = {}

    for _, line in ipairs(vim.split(stdout, "\n", { trimempty = true })) do
        local file, lnum, text = line:match("^(.-):(%d+):(.*)")
        if file and text and file ~= state.source_file and not import.is_excluded_line(text) then
            local candidate = import.resolve(file, tonumber(lnum), text, word, state.options, state.cache)
            if candidate and candidate.line and not seen[candidate.line] then
                seen[candidate.line] = true
                table.insert(items, candidate)
            end
        end
    end

    -- Rank exact `member == word` matches above prefix matches; alphabetical within each tier.
    -- Equal members (same name in several classes) are ordered by import line: table.sort is
    -- not stable, so without the tiebreak the select menu would reshuffle between runs.
    table.sort(items, function(a, b)
        local a_exact = a.member == word
        local b_exact = b.member == word
        if a_exact ~= b_exact then
            return a_exact
        end
        local a_member, b_member = a.member or "", b.member or ""
        if a_member ~= b_member then
            return a_member < b_member
        end
        return a.line < b.line
    end)

    return items
end

--- Handle ripgrep completion for quick-import.
--- Parses ripgrep output, auto-applies a single candidate when configured, shows
--- a select menu for multiple candidates, or falls back to the full picker.
---@param state DepsExplorerImportState
---@param result { code: integer, stdout?: string, stderr?: string } `vim.system` result
local function on_rg_result(state, result)
    local import = state.import
    -- Decide on output, not on the exit code: rg exits 2 when one search dir is missing or
    -- unreadable (e.g. a dependency whose sources archive failed to extract) but still prints
    -- the matches from every other dir. Exit code 1 is the normal "no match".
    local stdout = result.stdout or ""
    if stdout == "" then
        if result.code ~= 0 and result.code ~= 1 and result.stderr and result.stderr ~= "" then
            util.notify(import, "rg failed: " .. vim.trim(result.stderr), vim.log.levels.WARN)
        end
        util.notify(import, "No matches found")
        fallback_to_find(state)
        return
    end

    local items = parse_rg_results(state, stdout)
    if #items == 0 then
        util.notify(import, "No valid matches found")
        fallback_to_find(state)
        return
    end

    if #items == 1 and state.options.auto_apply_single then
        util.apply(state, items[1])
        return
    end

    vim.ui.select(items, {
        prompt = import.name .. "s (" .. #items .. ")",
        format_item = make_format_select_item(state),
    }, function(choice)
        if choice then
            util.apply(state, choice)
        else
            fallback_to_find(state)
        end
    end)
end

--- Run the quick-import ripgrep search for the invocation state.
---@param state DepsExplorerImportState
---@param pattern string ripgrep pattern of the language module
local function run_search(state, pattern)
    local search_dirs = util.get_quick_search_dirs(state)
    if #search_dirs == 0 then
        util.notify(state.import, "No search directories found", vim.log.levels.WARN)
        return
    end

    -- dd(search_dirs)
    local rg_cmd = { "rg", "-n", "--no-heading", "-e", pattern, "--glob", state.import.glob }
    vim.list_extend(rg_cmd, search_dirs)

    vim.system(
        rg_cmd,
        { text = true },
        vim.schedule_wrap(function(result)
            on_rg_result(state, result)
        end)
    )
end

--- Open the interactive Snacks picker for browsing/selecting imports.
--- Seeds the prompt with the word under cursor and searches the project source
--- dirs plus preferred dependency dirs (scope-aware: main vs test). The picker
--- exposes toggles for including filtered/all dependency sources and for
--- starts-with vs full matching. The selected entry is inserted as an import line.
---
--- When to use: exploratory lookup — you don't know the exact member name, want
--- to fuzzy-search across many candidates, or need to widen the search to all
--- dependencies via the picker's toggles.
---@param ctx DepsExplorerContext
function M.find(ctx)
    local state = new_state(ctx)
    if state then
        -- picker.open computes the search dirs and warns/returns if there are none.
        picker.open(state)
    end
end

--- One-shot import resolver for the identifier under the cursor.
--- Builds a starts-with regex and runs `rg` across project + preferred dependency dirs
--- (loading dep sources first if needed). Behaviour by match count:
---   • 0 matches  -> falls back to the full picker via `fallback_to_find`
---     (which expands the search to all dependencies)
---   • 1 match    -> auto-applied when `auto_apply_single` is set
---   • N matches  -> shown via `vim.ui.select`; cancelling falls back to find
--- Intended as the fast keymap path; `M.find` is the explicit/explorer entry.
---
--- When to use: cursor sits on a known unresolved reference (e.g. `assertThat`,
--- `MAX_VALUE`, `mock`) and you want a single keystroke to import it without
--- leaving the buffer.
---@param ctx DepsExplorerContext
function M.quick_import(ctx)
    local state = new_state(ctx)
    if not state then
        return
    end

    if state.current_word == "" then
        util.notify(state.import, "No word under cursor", vim.log.levels.WARN)
        return
    end

    local pattern = state.import.build_search(state.current_word, true)
    if not pattern then
        return
    end

    sources.ensure_loaded(ctx, function()
        run_search(state, pattern)
    end, function()
        -- No dependencies yet (e.g. right after opening the project): the project's own
        -- sources need none, so search them instead of silently giving up.
        util.notify(state.import, "Dependency sources unavailable, searching module sources only")
        run_search(state, pattern)
    end)
end

return M
