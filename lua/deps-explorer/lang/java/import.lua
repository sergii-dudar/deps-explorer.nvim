--- Java import search: static fields, enum constants and methods, inserted as `import static` lines.
---
--- This module contains the source directory composition, ripgrep regex construction, static member
--- extraction, FQCN lookup/caching and import-line insertion.

local java_common = require("reef.java.common")

---@type DepsExplorerImport
---@diagnostic disable-next-line: missing-fields
local M = {
    name = "Static Import",
    glob = "*.java",
    separator = ".",
}

--- Resolve the dependency scope of a buffer.
---@param bufnr integer
---@return "main"|"test"
function M.scope(bufnr)
    return java_common.is_test_file(bufnr) and "test" or "main"
end

--- Add an existing directory to a list.
--- Missing directories are ignored so callers can list Maven/Gradle generated
--- source conventions without checking each path first.
---@param dirs string[]
---@param dir string
local function add_existing_dir(dirs, dir)
    if vim.fn.isdirectory(dir) == 1 then
        table.insert(dirs, dir)
    end
end

--- Returns generated Java source directories for a module root.
--- Includes Maven `target/generated-sources`, Gradle `build/generated/sources`,
--- and Maven test generated sources when the invocation buffer is a test file.
---@param module_root string
---@param include_test boolean
---@return string[]
local function get_generated_src_dirs(module_root, include_test)
    local dirs = {}

    add_existing_dir(dirs, module_root .. "/target/generated-sources")
    add_existing_dir(dirs, module_root .. "/build/generated/sources")

    if include_test then
        add_existing_dir(dirs, module_root .. "/target/generated-test-sources")
    end

    return dirs
end

--- Return Java source dirs based on buffer context.
--- Main files search `src/main/java` plus generated main sources when enabled.
--- Test files search `src/main/java`, `src/test/java`, and generated main/test
--- sources when enabled.
---@param bufnr? integer
---@param include_generated_sources? boolean defaults to true
---@return string[]
function M.get_module_src_dirs(bufnr, include_generated_sources)
    local module_root = java_common.get_buffer_project_path(bufnr)
    if not module_root then
        return {}
    end
    local dirs = {}
    local main_dir = module_root .. "/src/main/java"
    if vim.fn.isdirectory(main_dir) == 1 then
        table.insert(dirs, main_dir)
    end
    local is_test = java_common.is_test_file(bufnr)
    if include_generated_sources ~= false then
        vim.list_extend(dirs, get_generated_src_dirs(module_root, is_test))
    end
    if is_test then
        local test_dir = module_root .. "/src/test/java"
        if vim.fn.isdirectory(test_dir) == 1 then
            table.insert(dirs, test_dir)
        end
    end
    return dirs
end

--- Return the Java source dirs of the project module of a buffer.
---@param bufnr integer
---@param options table import options
---@return string[]
function M.project_dirs(bufnr, options)
    return M.get_module_src_dirs(bufnr, options.include_generated_sources)
end

--- Return true when a grep match line is noise rather than an importable member:
--- a `return` statement, or a `private`/`protected` declaration. Matched as whole
--- words (frontier pattern) so identifiers like `returnValue`/`protectedName` are kept.
--- Single source of truth shared by the import picker and quick import.
---@param text string
---@return boolean
function M.is_excluded_line(text)
    return text:match("%f[%w]return%f[%W]") ~= nil
        or text:match("%f[%w]private%f[%W]") ~= nil
        or text:match("%f[%w]protected%f[%W]") ~= nil
end

--- Extract static member name from a matched grep line.
--- When `word` is given, the exact identifier wins, then a prefix completion of it
--- (ALL_CAPS words complete with `[A-Z0-9_]`, camelCase words with `[A-Za-z0-9_]`,
--- mirroring `build_search`). Without a word match the heuristics below apply:
--- For fields: ALL_CAPS identifier before '=' or ';' (checked first to avoid matching method calls in initializers)
--- For enum constants: ALL_CAPS at start of trimmed line before ',' ';' or '(' (constructor args)
--- For methods: identifier before '('
---@param text string grep match line
---@param word? string the searched identifier — resolves the correct member in inline declarations like "NONE, DEBTOR, CREDITOR;"
---@return string|nil member extracted import member name
function M.extract_static_member(text, word)
    -- When the searched word is known, find it directly first. Without this, an inline enum
    -- like "    NONE, DEBTOR, CREDITOR;" returns CREDITOR (matched by the field pattern below)
    -- regardless of whether the user searched for NONE, DEBTOR, or CREDITOR.
    if word and word ~= "" then
        local escaped = vim.pesc(word)
        -- Prefix completion must mirror build_search: a camelCase prefix like `assertTh` has to
        -- reach `assertThat`; completing with `[%u%d_]*` only would miss it and fall through to
        -- the ALL_CAPS heuristics below, which then pick up type parameters such as `ELEMENT,`.
        local tail = word:match("^[A-Z_][A-Z0-9_]*$") and "[%u%d_]*" or "[%w_]*"
        -- `%f[%w_]` anchors at an identifier boundary (also at the start of the line), so the
        -- word is never taken from the middle of another identifier. The exact identifier is
        -- preferred over a prefix completion (`of` before `ofNullable` on the same line).
        -- Trailing-whitespace-only variants: last enum constant with no terminator on this line.
        local found = text:match("%f[%w_](" .. escaped .. ")%s*[,;({=]")
            or text:match("%f[%w_](" .. escaped .. ")%s*$")
            or text:match("%f[%w_](" .. escaped .. tail .. ")%s*[,;({=]")
            or text:match("%f[%w_](" .. escaped .. tail .. ")%s*$")
        if found then
            return found
        end
    end
    -- Field: ALL_CAPS with explicit type prefix (e.g. `static final Instant FOO = ...` or `WireMockServer BAR;`)
    local field = text:match("([%u_][%u%d_]+)%s*[=;]")
    if field then
        return field
    end
    -- Enum constant: ALL_CAPS at start of trimmed line, terminated by , ; ( (constructor) or { (body)
    local enum_const = text:match("%s*([%u_][%u%d_]+)%s*[,;({]")
    if enum_const then
        return enum_const
    end
    -- Method: camelCase identifier before (
    local method = text:match("([%a_][%w_]*)%s*%(")
    if method and not vim.tbl_contains({ "if", "for", "while", "switch", "catch" }, method) then
        return method
    end
    return nil
end

--- Build an import statement for the selected class/member.
---@param fqcn string
---@param member? string
---@param import_mode string "wildcard"|"explicit"
---@return string
function M.build_import_line(fqcn, member, import_mode)
    if import_mode == "explicit" and member then
        return "import static " .. fqcn .. "." .. member .. ";"
    end
    return "import static " .. fqcn .. ".*;"
end

--- Add a static import line to the given buffer.
--- Inserts after the last `import` line, otherwise after the `package` line (keeping a
--- blank line on both sides of the new import block), otherwise at the top of the file.
--- No-op when the exact line already exists.
---@param import_line string
---@param bufnr integer
function M.add_import_to_buffer(import_line, bufnr)
    if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
        vim.notify("[Static Import] Source buffer is no longer available", vim.log.levels.WARN)
        return
    end

    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

    for _, line in ipairs(lines) do
        if line == import_line then
            vim.notify("[Static Import] Already exists", vim.log.levels.INFO)
            return
        end
    end

    local insert_after = 0
    for i, line in ipairs(lines) do
        if line:match("^import ") then
            insert_after = i
        elseif insert_after == 0 and line:match("^package ") then
            insert_after = i
        end
    end

    local new_lines = { import_line }
    -- First import of the file: keep the conventional blank line between the package
    -- declaration and the import block, and between the block and whatever follows it.
    if insert_after > 0 and lines[insert_after]:match("^package ") then
        table.insert(new_lines, 1, "")
        local next_line = lines[insert_after + 1]
        if next_line and not next_line:match("^%s*$") then
            table.insert(new_lines, "")
        end
    end

    vim.api.nvim_buf_set_lines(bufnr, insert_after, insert_after, false, new_lines)
    vim.notify("[Static Import] Added: " .. import_line, vim.log.levels.INFO)
end

--- Build a ripgrep regex for a possible static member.
--- ALL_CAPS words use field and enum-constant patterns. Other words use a
--- same-line `static ... word(` method pattern. `starts_with` widens the match
--- for prefix search in quick import and picker toggle mode.
---@param word string
---@param starts_with boolean
---@return string|nil pattern ripgrep expression, or nil for an empty word
function M.build_search(word, starts_with)
    if word == "" then
        return nil
    end
    if word:match("^[A-Z_][A-Z0-9_]*$") then
        -- Static field (ALL_CAPS) — no public/static required (covers interface fields).
        -- Also incidentally catches inline enum constants when terminator is ',' or ';'.
        local suffix = starts_with and "[A-Z0-9_]*[\\s]*[,=;]" or "[\\s]*[,=;]"
        local field_pattern = "[^\\s]+[\\s]+" .. word .. suffix
        -- Enum constant — at start of trimmed line OR after a comma; terminated by , ; ( { or end of line.
        -- End-of-line terminator covers the last constant in vertical layout (";" / "}" on next line).
        local enum_tail = starts_with and "[A-Z0-9_]*" or ""
        local enum_pattern = "(?:^|,)[\\s]*" .. word .. enum_tail .. "[\\s]*(?:[,;({]|$)"
        return field_pattern .. "|" .. enum_pattern
    else
        -- Static method (camelCase) — requires static, public optional (covers interface methods).
        -- NOTE: rg matches per line, so `static` and the method name must be on the same line.
        -- Signatures split across lines (e.g. `public static <T> T\n    mock(...)`) are missed by
        -- design — matching multi-line would require rg -U and inflate false positives.
        local suffix = starts_with and "[a-zA-Z0-9_]*\\(" or "\\("
        return "static[\\s]+.*[\\s]+" .. word .. suffix
    end
end

--- Resolve a Java file to FQCN with an optional per-invocation cache.
---@param file string
---@param line_num? integer
---@param cache? table<string, string|false>
---@return string|nil
function M.file_to_fqcn(file, line_num, cache)
    if not cache then
        return java_common.file_to_fqcn(file, line_num)
    end

    local key = file .. ":" .. tostring(line_num or "")
    local cached = cache[key]
    if cached ~= nil then
        return cached or nil
    end

    local fqcn = java_common.file_to_fqcn(file, line_num)
    cache[key] = fqcn or false
    return fqcn
end

--- Derive FQCN from Java file path (no I/O, uses path structure).
--- Looks for src/main/java/ or src/test/java/ prefix to extract package.
---@param file string
---@return string|nil fqcn, string|nil class_name
function M.fqcn_from_path(file)
    local rel = file:match("src/main/java/(.+)%.java$") or file:match("src/test/java/(.+)%.java$")
    if not rel then
        -- fallback: try any path ending with .java after a known java source root pattern
        rel = file:match("/java/(.+)%.java$")
    end
    if rel then
        local fqcn = rel:gsub("/", ".")
        local class_name = fqcn:match("([^%.]+)$")
        return fqcn, class_name
    end
    local class_name = vim.fn.fnamemodify(file, ":t:r")
    return nil, class_name
end

--- Resolve a ripgrep match to an import candidate.
---@param file string
---@param lnum integer|nil
---@param text string
---@param word string
---@param options table import options
---@param cache table FQCN cache of the invocation
---@return DepsExplorerImportCandidate|nil candidate nil when the file is not a Java file
function M.resolve(file, lnum, text, word, options, cache)
    if not file:match("%.java$") then
        return nil
    end
    local fqcn = M.file_to_fqcn(file, lnum, cache) or vim.fn.fnamemodify(file, ":t:r")
    local member = M.extract_static_member(text, word)
    local candidate = {
        owner = fqcn:match("([^%.]+)$") or fqcn,
        package = fqcn:match("^(.+)%.") or "",
        member = member,
    }
    -- Require a package: file_to_fqcn falls back to the bare class name for files without a
    -- `package` line, and Java forbids importing from the default package, so a dotless FQCN
    -- can never form a valid static import.
    if candidate.package == "" then
        candidate.error = "Could not determine FQCN"
        return candidate
    end
    candidate.line = M.build_import_line(fqcn, member, options.mode)
    if options.mode == "explicit" and not member then
        candidate.warning = "Could not extract member, falling back to wildcard"
    end
    return candidate
end

M.insert = M.add_import_to_buffer

return M
