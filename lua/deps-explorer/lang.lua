--- Language modules: the contract, and the choice of the language for a buffer.

local M = {}

---@class DepsExplorerScopeSources sources of the dependencies of one scope
---@field dirs string[] unique source directories, also those that an archive in `to_extract` fills
---@field to_extract { archive: string, dir: string }[] zip archives to extract, each into its directory
---@field missing string[] names of the dependencies without sources

---@class DepsExplorerSources
---@field main DepsExplorerScopeSources
---@field test? DepsExplorerScopeSources superset of `main`; nil = the language has no test scope

---@class DepsExplorerImportCandidate
---@field owner string short name of the class or module that has the member, for the pickers
---@field package string where the owner is, for the pickers; "" = nothing to show
---@field member? string name to import; nil = no name found in the line
---@field line? string import line for the buffer; nil = not importable, see `error`
---@field error? string why there is no import line
---@field warning? string message for the user when the picker inserts the line

---@class DepsExplorerImport
---@field name string feature name for messages and titles, such as "Static Import"
---@field glob string ripgrep glob of the source files, such as "*.java"
---@field separator string text between owner and member in the pickers, such as "."
---@field scope fun(bufnr: integer): "main"|"test" dependency scope of a buffer
---@field project_dirs fun(bufnr: integer, options: table): string[] source directories of the project
---@field build_search fun(word: string, starts_with: boolean): string|nil ripgrep regex for a member; nil for ""
---@field is_excluded_line fun(text: string): boolean true for a match that is never importable
---@field resolve fun(file: string, lnum: integer|nil, text: string, word: string, options: table, cache: table): DepsExplorerImportCandidate|nil
---candidate of a ripgrep match; nil = not a source file of the language; `cache` lives for one invocation
---@field insert fun(line: string, bufnr: integer) add the import line to a buffer

---@class DepsExplorerLanguage
---@field id string set by this module from the table below; also the key in the `setup()` options
---@field name string language name for messages, such as "Java"
---@field defaults? table options of this language on top of `config.defaults`
---@field exclude string[] Snacks exclude globs for the files/grep pickers
---@field missing_hint string[] lines that tell the user how to download missing sources
---@field opener? string name of the `open` mode in messages, such as "jdtls"
---@field detect fun(bufnr: integer): boolean true when the buffer is in a project of this language
---@field collect fun(bufnr: integer): DepsExplorerSources|nil, string|nil sources of all dependencies, or nil + error text
---@field dep_matches fun(path: string, entry: string): boolean does a dependency path match an entry of the dependency lists
---@field module_label fun(dir: string): string|nil name of a source directory for the module selector
---@field project_src_dir fun(bufnr: integer): string|nil project directory that the files/grep pickers also search
---@field open? fun(file: string, line: integer|nil, source_dirs: string[]): boolean open a dependency file with the
---language server; false = could not, open it as a plain file; nil = always plain files
---@field import? DepsExplorerImport nil = the language has no import search

--- Languages in detection order. A new language: add `lua/deps-explorer/lang/<id>/init.lua` and one line here.
---@type { id: string, filetypes: string[] }[]
local languages = {
    { id = "java", filetypes = { "java" } },
}

--- Load a language module.
---@param id string
---@return DepsExplorerLanguage
local function load(id)
    local lang = require("deps-explorer.lang." .. id)
    lang.id = id
    return lang
end

--- Find the language of a buffer: by its filetype, else the first language with a project around the
--- buffer, so that the pickers also work from a build file or a YAML file.
---@param bufnr? integer
---@return DepsExplorerLanguage|nil
function M.resolve(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    local filetype = vim.bo[bufnr].filetype
    for _, entry in ipairs(languages) do
        if vim.tbl_contains(entry.filetypes, filetype) then
            return load(entry.id)
        end
    end
    for _, entry in ipairs(languages) do
        local lang = load(entry.id)
        if lang.detect(bufnr) then
            return lang
        end
    end
    return nil
end

---@class DepsExplorerContext where a command started; the current buffer changes when a picker opens
---@field bufnr integer
---@field lang DepsExplorerLanguage

--- Build the context of a command. Tells the user when no language supports the buffer.
---@param bufnr? integer
---@return DepsExplorerContext|nil
function M.context(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    local lang = M.resolve(bufnr)
    if not lang then
        vim.notify("[Deps Explorer] No supported language for this buffer", vim.log.levels.WARN)
        return nil
    end
    return { bufnr = bufnr, lang = lang }
end

return M
