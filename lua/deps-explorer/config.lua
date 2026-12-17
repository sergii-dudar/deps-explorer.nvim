--- Options of deps-explorer.nvim, one table per language id: `setup({ java = { ... } })`.
---
--- The entries of the dependency lists use the coordinates of the language. Java: "groupId" matches
--- every artifact of the group, "groupId:artifactId" matches one artifact (Maven and Gradle).

local M = {}

---@class DepsExplorerImportOptions
---@field auto_apply_single boolean
---@field fallback_to_find boolean
---@field preferred_main string[]
---@field preferred_test string[]

---@class DepsExplorerOptions
---@field include string[]
---@field ignore string[]
---@field import DepsExplorerImportOptions

--- Defaults for every language. A language module adds its own options with its `defaults` table.
M.defaults = {
    -- The dependencies that the files/grep picker searches by default. This filtered set is faster than
    -- all dependencies and gives less noise; <C-a> in the picker switches to all dependencies.
    -- When `include` is non-empty, ONLY matching dependencies are in the set (whitelist mode).
    -- When it's empty, `ignore` is used as a blacklist instead.
    include = {},
    ignore = {},

    import = {
        -- auto-import without showing multiselect when only one result found
        auto_apply_single = true,
        -- fallback to the import picker when quick import has no results or the user cancels the select
        fallback_to_find = true,
        -- Preferred dependencies included in the default import search alongside the project sources.
        -- Prefix an entry with "!" to exclude a matched dependency, or append "#sub/path;other/path"
        -- to restrict a dependency to selected directories.
        preferred_main = {},
        -- test scope: these + preferred_main
        preferred_test = {},
    },
}

---@type table<string, table>
local user_options = {}
---@type table<string, DepsExplorerOptions>
local merged = {}

--- Set the user options. They replace those of an earlier call.
---@param opts? table<string, table> options by language id
function M.setup(opts)
    user_options = opts or {}
    merged = {}
end

--- Return the options in effect for a language. Callers must not change the returned table.
---@param lang DepsExplorerLanguage
---@return DepsExplorerOptions
function M.get(lang)
    if not merged[lang.id] then
        merged[lang.id] = vim.tbl_deep_extend("force", M.defaults, lang.defaults or {}, user_options[lang.id] or {})
    end
    return merged[lang.id]
end

return M
