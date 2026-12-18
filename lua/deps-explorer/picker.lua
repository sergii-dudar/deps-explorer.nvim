--- Snacks pickers over the dependency sources: files, grep and a tree explorer.
---
--- Search scope of the files/grep pickers:
--- - The default search uses the filtered dependency list for speed and lower noise, plus the project
---   sources of the buffer.
--- - `<C-a>` switches to all loaded dependency source dirs.
--- - `<C-s>` searches a single dependency module.

local sources = require("deps-explorer.sources")

local M = {}

-- Choices of the picker keys, kept for the Neovim session.
local use_lang_opener = true
local use_all_dirs = false
---@type table<string, DepsExplorerModule> explored module by project module, see `sources.key()`
local selected_modules = {}

--- Open a dependency file through the language module, else as a plain file.
---@param lang DepsExplorerLanguage
---@param source_dirs string[] dependency source dirs of the picker
---@param file string
---@param line? integer
local function open_file(lang, source_dirs, file, line)
    if lang.open(file, line, source_dirs) then
        return
    end
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    if line and line > 1 then
        pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
    end
end

--- Build the confirm handler of the files/grep pickers. With the language opener on, files of a
--- dependency open through the language module; otherwise Snacks performs a raw jump. The picker keeps
--- the dependency dirs from the moment it opens: a reset empties the loaded sources, and a picker that is
--- still open or is resumed later must open its files in the same way as before.
---@param ctx DepsExplorerContext
---@return fun(picker: table, item?: table)
local function make_confirm(ctx)
    local lang = ctx.lang
    local source_dirs = sources.get_dirs_all(ctx)
    return function(picker, item)
        if not item then
            return
        end
        local file = item.file or ""
        if not lang.open or not use_lang_opener or not sources.is_dependency_file(ctx, file, source_dirs) then
            return picker:action("jump")
        end
        picker:close()
        open_file(lang, source_dirs, file, item.pos and item.pos[1] or 1)
    end
end

--- Add the opener toggle to the actions and keys of a picker, when the language has its own opener.
---@param lang DepsExplorerLanguage
---@param actions table<string, fun(picker: table)>
---@param keys table<string, table>
local function add_opener_toggle(lang, actions, keys)
    if not lang.open then
        return
    end
    local opener = lang.opener or lang.name
    actions.toggle_opener = function()
        use_lang_opener = not use_lang_opener
        local mode = use_lang_opener and opener or "file"
        vim.notify("[Deps Explorer] Open mode: " .. mode, vim.log.levels.INFO)
    end
    keys["<C-o>"] = { "toggle_opener", mode = { "n", "i" }, desc = "Toggle " .. opener .. "/file opener" }
end

--- Build the active picker directory list from dependency scope and local project sources. The start
--- buffer can be wiped while the sources load or before the picker is resumed; then only the dependencies
--- are searched.
---@param ctx DepsExplorerContext
---@return string[] dirs current dependency source dirs, with the project sources prepended when present
local function get_current_dirs(ctx)
    local dirs = use_all_dirs and sources.get_dirs_all(ctx) or sources.get_dirs(ctx)
    local src_dir = vim.api.nvim_buf_is_valid(ctx.bufnr) and ctx.lang.project_src_dir(ctx.bufnr) or nil
    if src_dir then
        dirs = vim.list_extend({ src_dir }, dirs)
    end
    return dirs
end

--- Prompt for one dependency module.
---@param ctx DepsExplorerContext
---@param prompt string
---@param on_choice fun(mod: DepsExplorerModule|nil)
local function select_module(ctx, prompt, on_choice)
    local modules = sources.get_modules(ctx)
    local labels = vim.tbl_map(function(mod)
        return mod.label
    end, modules)
    vim.ui.select(labels, { prompt = prompt }, function(choice)
        for _, mod in ipairs(modules) do
            if mod.label == choice then
                return on_choice(mod)
            end
        end
        on_choice(nil)
    end)
end

--- Open a dependency file or grep picker with shared actions and keybindings.
---@param ctx DepsExplorerContext
---@param source "files"|"grep"
---@param opts? { dirs?: string[], title?: string, search?: string } `dirs` nil = the default search dirs;
---`search` seeds the prompt of the grep picker
local function open_picker(ctx, source, opts)
    opts = opts or {}
    local actions = {
        --- Toggle picker scope between filtered dependency dirs and the complete dependency dir set.
        toggle_all_sources = function(picker)
            use_all_dirs = not use_all_dirs
            local dirs = get_current_dirs(ctx)
            picker.opts.dirs = dirs
            picker:find()
            local label = use_all_dirs and "all" or "filtered"
            vim.notify(string.format("[Deps Explorer] Sources: %s (%d dirs)", label, #dirs), vim.log.levels.INFO)
        end,
        --- Prompt for one dependency module and relaunch the picker scoped to that module.
        select_module = function(picker)
            picker:close()
            select_module(ctx, "Select dependency module", function(mod)
                -- Relaunch with the original dirs on cancel
                open_picker(ctx, source, mod and { dirs = { mod.dir }, title = "Dep: " .. mod.label })
            end)
        end,
    }
    local keys = {
        ["<C-a>"] = { "toggle_all_sources", mode = { "n", "i" }, desc = "Toggle all/filtered sources" },
        ["<C-s>"] = { "select_module", mode = { "n", "i" }, desc = "Scope to single module" },
    }
    add_opener_toggle(ctx.lang, actions, keys)

    local picker_fn = source == "files" and Snacks.picker.files or Snacks.picker.grep
    local default_title = source == "files" and "Dependency Sources" or "Grep Dependency Sources"
    picker_fn({
        dirs = opts.dirs or get_current_dirs(ctx),
        exclude = ctx.lang.exclude,
        title = opts.title or default_title,
        search = opts.search,
        confirm = make_confirm(ctx),
        actions = actions,
        win = {
            input = { keys = keys },
            list = { keys = keys },
        },
    })
end

--- Open a Snacks file picker over dependency sources, loading them first if needed.
---@param ctx DepsExplorerContext
function M.find_files(ctx)
    sources.ensure_loaded(ctx, function()
        open_picker(ctx, "files")
    end)
end

--- Open a Snacks grep picker over dependency sources, loading them first if needed.
---@param ctx DepsExplorerContext
---@param search? string initial search text
function M.grep(ctx, search)
    sources.ensure_loaded(ctx, function()
        open_picker(ctx, "grep", { search = search })
    end)
end

--- Open a Snacks explorer rooted at one dependency module source directory.
---@param ctx DepsExplorerContext
---@param mod DepsExplorerModule
local function open_explorer(ctx, mod)
    local lang = ctx.lang
    selected_modules[sources.key(ctx)] = mod
    -- Kept for the files that this explorer opens, see `make_confirm`.
    local source_dirs = sources.get_dirs_all(ctx)

    local actions = {
        --- Reset the selected explorer module and reopen the dependency explorer prompt.
        change_module = function(picker)
            picker:close()
            selected_modules[sources.key(ctx)] = nil
            -- The explorer can stay open for a long time, so do not keep the buffer it started from. It
            -- stays with its project module.
            M.explore({ lang = lang, bufnr = vim.api.nvim_get_current_buf(), root = ctx.root })
        end,
    }
    local keys = {
        ["<C-s>"] = { "change_module", mode = { "n", "i" }, desc = "Change module" },
    }
    add_opener_toggle(lang, actions, keys)

    Snacks.picker.explorer({
        cwd = mod.dir,
        title = "Explore: " .. mod.label,
        actions = actions,
        win = {
            input = { keys = keys },
            list = { keys = keys },
        },
        -- The explorer source sets `actions.confirm` after it merges the options, so `config` (which runs
        -- last) is the only place where the confirm action can be wrapped.
        config = function(opts)
            local orig_confirm = opts.actions.confirm
            opts.actions.confirm = function(picker, item, action)
                if not item or item.dir or not lang.open or not use_lang_opener then
                    return orig_confirm(picker, item, action)
                end
                -- The picker is closed here, so a file that the language module cannot open falls back to a raw
                -- :edit rather than re-invoking orig_confirm on a dead picker.
                picker:close()
                open_file(lang, source_dirs, item.file or "")
            end
            return opts
        end,
        on_show = function(picker)
            local Tree = require("snacks.explorer.tree")
            --- Recursively expand explorer tree nodes under a dependency source directory.
            ---@param path string directory path to expand
            local function open_all(path)
                Tree:open(path)
                for name, t in vim.fs.dir(path) do
                    if t == "directory" then
                        open_all(path .. "/" .. name)
                    end
                end
            end
            open_all(mod.dir)
            picker:find()
        end,
    })
end

--- Open a tree explorer for the extracted sources of one dependency. Prompts for the dependency,
--- unless one is already selected (`<C-s>` in the explorer selects another one).
---@param ctx DepsExplorerContext
function M.explore(ctx)
    sources.ensure_loaded(ctx, function()
        local selected = selected_modules[sources.key(ctx)]
        if selected then
            open_explorer(ctx, selected)
            return
        end
        select_module(ctx, "Select dependency to explore", function(mod)
            if mod then
                open_explorer(ctx, mod)
            end
        end)
    end)
end

--- Forget the explored modules.
function M.reset()
    selected_modules = {}
end

return M
