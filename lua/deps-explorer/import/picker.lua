--- Snacks grep picker for import candidates, used by `import.find()` and by the quick-import fallback.
---
--- It formats grep hits as import candidates, inserts the selected import into the buffer where the
--- search started, and exposes search-scope controls:
--- - `<C-d>` toggles filtered dependency sources.
--- - `<C-a>` toggles all dependency sources.
--- - `<C-g>` / `<C-x>` set and clear the file-name glob.
--- - `<C-w>` toggles full-match vs starts-with regex mode.

local sources = require("deps-explorer.sources")
local util = require("deps-explorer.import.util")

local M = {}

--- Return the source line of a picker item. The text of a Snacks grep item is
--- `<file>:<line>:<col>:<source line>`, and a word in the file path must not count as a word of the line.
---@param item table
---@return string
local function source_line(item)
    local text, file = item.text or "", item.file or ""
    if file ~= "" and text:sub(1, #file + 1) == file .. ":" then
        text = text:sub(#file + 2):gsub("^%d+:%d+:", "", 1)
    end
    return text
end

--- Resolve a picker item to an import candidate.
---@param state DepsExplorerImportState
---@param item table
---@return DepsExplorerImportCandidate|nil
local function resolve(state, item)
    local lnum = item.pos and item.pos[1] or nil
    return state.import.resolve(
        item.file or "",
        lnum,
        source_line(item),
        state.current_word,
        state.options,
        state.cache
    )
end

--- Build the picker confirm callback that inserts the selected import.
---@param state DepsExplorerImportState
---@return fun(picker: table, item?: table)
local function make_confirm(state)
    return function(picker, item)
        if not item then
            return
        end
        local candidate = resolve(state, item)
        if not candidate then
            util.notify(state.import, "Not a " .. state.ctx.lang.name .. " file", vim.log.levels.WARN)
            return
        end
        picker:close()
        if not candidate.line then
            util.notify(state.import, candidate.error or "No import for this line", vim.log.levels.WARN)
            return
        end
        if candidate.warning then
            util.notify(state.import, candidate.warning, vim.log.levels.WARN)
        end
        util.apply(state, candidate)
    end
end

--- Build the Snacks formatter for displaying owner/member search results.
---@param state DepsExplorerImportState
---@return fun(item: table): table
local function make_format_item(state)
    return function(item)
        local candidate = resolve(state, item)
        if not candidate then
            return { { vim.fn.fnamemodify(item.file or "", ":t"), "Function" } }
        end
        local ret = {
            { candidate.owner .. state.import.separator .. (candidate.member or "?"), "Function" },
        }
        if candidate.package ~= "" then
            table.insert(ret, { "  " .. candidate.package, "Comment" })
        end
        return ret
    end
end

--- Build custom picker actions for dependency and matching-mode toggles.
--- The filtered/all dependency toggles mutate picker dirs in place because the
--- regex is unchanged. The starts-with toggle reopens the picker because it must
--- rebuild the ripgrep search pattern.
---@param state DepsExplorerImportState
---@return table<string, fun(picker: table)>
local function build_actions(state)
    local import = state.import

    --- Change the dependency scope of the search at once, so that a second key during a load sees it, then
    --- search again when the dependency sources are loaded. The scope goes back when they cannot be loaded.
    ---@param picker table
    ---@param include_deps boolean
    ---@param include_all_deps boolean
    ---@param message fun(): string text for the user, built after the load from the scope of that moment
    local function set_scope(picker, include_deps, include_all_deps, message)
        local prev_deps, prev_all = state.include_deps, state.include_all_deps
        state.include_deps, state.include_all_deps = include_deps, include_all_deps
        sources.ensure_loaded(state.ctx, function()
            picker.opts.dirs = util.get_search_dirs(state)
            picker:find()
            util.notify(import, message())
        end, function()
            state.include_deps, state.include_all_deps = prev_deps, prev_all
            util.notify(import, "Dependency sources unavailable", vim.log.levels.WARN)
        end)
    end

    return {
        toggle_deps = function(picker)
            set_scope(picker, not state.include_deps, false, function()
                return "Filtered deps: " .. (state.include_deps and "ON" or "OFF")
            end)
        end,
        toggle_all_deps = function(picker)
            set_scope(picker, false, not state.include_all_deps, function()
                return "All deps: " .. (state.include_all_deps and "ON" or "OFF")
            end)
        end,
        set_glob = function(picker)
            vim.ui.input({ prompt = "Class name filter: " }, function(input)
                if not input then
                    return
                end
                picker.opts.glob = "*" .. input .. import.glob
                picker:find()
                util.notify(import, "Glob: " .. input)
            end)
        end,
        clear_glob = function(picker)
            picker.opts.glob = import.glob
            picker:find()
            util.notify(import, "Glob reset: " .. import.glob)
        end,
        toggle_starts_with = function(picker)
            state.starts_with = not state.starts_with
            local glob = picker.opts.glob or import.glob
            picker:close()
            M.open(state, glob)
            local label = state.starts_with and "starts with" or "full match"
            util.notify(import, "Match mode: " .. label)
        end,
    }
end

--- Build the picker keys.
---@param import DepsExplorerImport
---@return table<string, table>
local function build_keys(import)
    return {
        ["<C-d>"] = { "toggle_deps", mode = { "n", "i" }, desc = "Toggle filtered dependency sources" },
        ["<C-a>"] = { "toggle_all_deps", mode = { "n", "i" }, desc = "Toggle all dependency sources" },
        ["<C-g>"] = { "set_glob", mode = { "n", "i" }, desc = "Set glob pattern" },
        ["<C-x>"] = { "clear_glob", mode = { "n", "i" }, desc = "Clear glob (reset to " .. import.glob .. ")" },
        ["<C-w>"] = { "toggle_starts_with", mode = { "n", "i" }, desc = "Toggle full match / starts with" },
    }
end

--- Open the Snacks picker for the current import search state.
--- Starts with the project sources plus preferred dependency dirs when available.
--- Users can widen scope with `<C-d>` for filtered dependencies or `<C-a>` for
--- all dependencies. Confirming an item inserts the import line into the source buffer.
---@param state DepsExplorerImportState
---@param glob? string
function M.open(state, glob)
    local import = state.import
    local dirs = util.get_search_dirs(state)
    if #dirs == 0 then
        util.notify(import, "No search directories found", vim.log.levels.WARN)
        return
    end
    local keys = build_keys(import)
    Snacks.picker.grep({
        dirs = dirs,
        search = import.build_search(state.current_word, state.starts_with),
        glob = glob or import.glob,
        title = import.name .. " Search",
        format = make_format_item(state),
        confirm = make_confirm(state),
        transform = function(item)
            if item.file == state.source_file then
                return false
            end
            if import.is_excluded_line(source_line(item)) then
                return false
            end
        end,
        actions = build_actions(state),
        win = {
            input = { keys = keys },
            list = { keys = keys },
        },
    })
end

return M
