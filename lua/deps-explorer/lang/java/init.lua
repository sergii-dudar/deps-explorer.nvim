--- Java language module: Maven and Gradle dependencies through jdtls.
---
--- Resolves dependency source directories from the active jdtls classpath: the `*-sources.jar` of
--- every dependency jar in the Maven repository and in the Gradle cache.

local classpath_util = require("reef.java.classpath")
local java_common = require("reef.java.common")

---@type DepsExplorerLanguage
---@diagnostic disable-next-line: missing-fields
local M = {
    name = "Java",
    opener = "jdtls",
    import = require("deps-explorer.lang.java.import"),
    defaults = {
        import = {
            -- "wildcard": import static pkg.Class.*;
            -- "explicit": import static pkg.Class.memberName;
            mode = "explicit",
            -- include generated Java sources from target/generated-sources and build/generated/sources
            include_generated_sources = false,
        },
    },
    missing_hint = {
        "Run in project root to download sources, then re-run the search:",
        "  maven : mvn dependency:resolve -Dclassifier=sources",
        "  gradle: ./gradlew eclipse  (or enable downloadSources in your IDE plugin)",
    },
}

-- stylua: ignore
local ignored_extensions = {
        "txt",
        "MD",
        "md",
        "MF",
        "mf",
        "html",
        "css",
        "js",
        "png",
        "gif",
        "jpg",
        "svg",
        "dtd",
        "factories",
        "imports",
        "Provider"
}

local ignored_file_names = {
    "module-info.java",
    "package-info.java",
    "DEPENDENCIES",
    "NOTICE",
    "LICENSE",
}

-- it's filtering inside particular library directory
local ignored_packages = {
    -- "org.springframework.*",
    -- "org.junit.*",
}

--- Build the Snacks exclude globs for the ignored file types, names and packages.
---@return string[]
local function build_exclude()
    local exclude = {}
    for _, ext in ipairs(ignored_extensions) do
        table.insert(exclude, "*." .. ext)
    end
    for _, file_name in ipairs(ignored_file_names) do
        table.insert(exclude, file_name)
    end
    for _, pkg in ipairs(ignored_packages) do
        local dir_pattern = "**/" .. pkg:gsub("%.", "/"):gsub("%*$", "**")
        table.insert(exclude, dir_pattern)
    end
    return exclude
end

M.exclude = build_exclude()

--- Check whether a buffer is in a Maven or Gradle project.
---@param bufnr integer
---@return boolean
function M.detect(bufnr)
    local markers = { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts" }
    return vim.fs.root(bufnr, markers) ~= nil
end

-- Gradle module cache layout: <GRADLE_USER_HOME>/caches/modules-<N>/files-<X.Y>/
-- The numeric format versions (e.g. modules-2, files-2.1) have changed across
-- Gradle releases, so match them with wildcards instead of hardcoding.
local GRADLE_CACHE_PATTERN = "/caches/modules%-%d+/files%-[%d.]+/"

--- Check whether a path points into a Gradle dependency cache.
---@param path string
---@return boolean
local function is_gradle_cache_path(path)
    return path:find(GRADLE_CACHE_PATTERN) ~= nil
end

--- Return the coordinate-relative remainder after the gradle cache root, or nil.
---@param path string
---@return string|nil
local function gradle_cache_rel(path)
    return path:match(GRADLE_CACHE_PATTERN .. "(.+)")
end

local coord_match_cache = {}

--- Normalize a jar/dir path to a slash-form coordinate path for pattern matching.
--- Maven already stores the group as nested dirs (org/mapstruct/...), but Gradle
--- uses a single dotted segment (files-2.1/org.mapstruct/...), so we convert that
--- group segment's dots to slashes. Returns the input unchanged for Maven paths.
---@param path string
---@return string
local function coord_match_path(path)
    local cached = coord_match_cache[path]
    if cached then
        return cached
    end
    local g = gradle_cache_rel(path)
    if not g then
        coord_match_cache[path] = path
        return path
    end
    local group, rest = g:match("^([^/]+)/(.+)$")
    local result = g
    if group then
        result = group:gsub("%.", "/") .. "/" .. rest
    end
    coord_match_cache[path] = result
    return result
end

--- Check whether a dependency path has the coordinates of an entry of the dependency lists.
--- "org.apache.commons" matches every artifact in that group ("org/apache/commons/"), while
--- "org.apache.commons:commons-collections4" matches one artifact
--- ("org/apache/commons/commons-collections4/").
---@param path string dependency jar or source-dir path, Maven or Gradle
---@param entry string `groupId` or `groupId:artifactId`
---@return boolean
function M.dep_matches(path, entry)
    local pattern = entry:gsub(":", "/"):gsub("%.", "/") .. "/"
    return coord_match_path(path):find(pattern, 1, true) ~= nil
end

--- Parse dependency coordinates from a Maven or Gradle extracted sources directory.
--- For Maven `~/.m2/repository/org/mapstruct/mapstruct/1.5.5.Final/mapstruct-1.5.5.Final-sources`,
--- returns "org.mapstruct:mapstruct:1.5.5.Final".
---@param dir string absolute extracted sources directory
---@return string|nil label
function M.module_label(dir)
    -- Gradle: <cache>/modules-<N>/files-<X.Y>/<group.dotted>/<artifact>/<version>/<hash>/<artifact>-<version>-sources
    local gradle_rel = gradle_cache_rel(dir)
    if gradle_rel then
        local parts = vim.split(gradle_rel, "/")
        -- parts: {group.dotted, artifactId, version, hash, dirname}
        if #parts < 4 then
            return nil
        end
        return parts[1] .. ":" .. parts[2] .. ":" .. parts[3]
    end

    -- Maven: ~/.m2/repository/<group/parts>/<artifact>/<version>/<artifact>-<version>-sources
    local repo_rel = dir:match(".m2/repository/(.+)")
    if not repo_rel then
        return nil
    end
    local parts = vim.split(repo_rel, "/")
    -- parts: {groupId...}, artifactId, version, dirname
    if #parts < 4 then
        return nil
    end
    local version = parts[#parts - 1]
    local artifact_id = parts[#parts - 2]
    local group_id = table.concat(parts, ".", 1, #parts - 3)
    return group_id .. ":" .. artifact_id .. ":" .. version
end

--- Resolve the sources jar and extraction directory for a binary dependency jar.
--- Handles both Maven and Gradle cache layouts: Maven stores the sources jar
--- beside the binary jar, while Gradle stores each file in a separate hash dir
--- and requires globbing sibling hash dirs under the version directory.
---@param jar string absolute path to a binary dependency jar
---@return string|nil sources_jar, string|nil sources_dir
local function resolve_sources(jar)
    if is_gradle_cache_path(jar) then
        local jar_name = vim.fn.fnamemodify(jar, ":t")
        local sources_name = jar_name:gsub("%.jar$", "-sources.jar")
        local version_dir = vim.fn.fnamemodify(jar, ":h:h")
        local matches = vim.fn.glob(version_dir .. "/*/" .. sources_name, false, true)
        if #matches > 0 then
            local sjar = matches[1]
            return sjar, (sjar:gsub("%.jar$", ""))
        end
        return nil, nil
    end

    local base = jar:gsub("%.jar$", "")
    return base .. "-sources.jar", base .. "-sources"
end

--- Resolve a jdtls classpath into source dirs plus extraction and missing-source lists.
---@param classpath string[] jars and class directories
---@return DepsExplorerScopeSources
local function process_classpath(classpath)
    local result = { dirs = {}, to_extract = {}, missing = {} }
    local seen = {}
    for _, entry in ipairs(classpath) do
        if entry:match("%.jar$") and not seen[entry] then
            seen[entry] = true
            local sources_jar, sources_dir = resolve_sources(entry)
            if sources_dir and vim.fn.isdirectory(sources_dir) == 1 then
                table.insert(result.dirs, sources_dir)
            elseif sources_jar and vim.fn.filereadable(sources_jar) == 1 then
                table.insert(result.dirs, sources_dir)
                table.insert(result.to_extract, { archive = sources_jar, dir = sources_dir })
            else
                table.insert(result.missing, vim.fn.fnamemodify(entry, ":t"))
            end
        end
    end
    return result
end

--- Resolve the dependency sources of the runtime and the test classpath.
---@param bufnr integer
---@return DepsExplorerSources|nil sources
---@return string|nil error
function M.collect(bufnr)
    -- Load runtime (main) scope
    local main_cp = classpath_util.get_classpath_for_main_method_table({ scope = "runtime", bufnr = bufnr })
    if not main_cp then
        return nil, "Failed to get classpath from jdtls"
    end
    -- Load test scope (superset of main)
    local test_cp = classpath_util.get_classpath_for_main_method_table({ scope = "test", bufnr = bufnr })
    return { main = process_classpath(main_cp), test = test_cp and process_classpath(test_cp) or nil }
end

--- Return the root of the Maven or Gradle module of a buffer. A directory without `src`, such as an
--- aggregator project, is not a module with its own dependencies.
---@param bufnr integer
---@return string|nil root
function M.project_root(bufnr)
    local module_root = java_common.get_buffer_project_path(bufnr)
    if module_root and vim.fn.isdirectory(module_root .. "/src") == 1 then
        return module_root
    end
    return nil
end

--- Return the `src` directory of the project module of a buffer, if available.
---@param bufnr integer
---@return string|nil src_dir
function M.project_src_dir(bufnr)
    local module_root = M.project_root(bufnr)
    return module_root and module_root .. "/src" or nil
end

--- Open a dependency file with jdtls: `.java` files by class name, other resources through a
--- `jdt://jarentry/` URI.
---@param file string
---@param line integer|nil
---@param source_dirs string[]
---@return boolean opened false when jdtls cannot open it (jdtls is down, resource of a Gradle dependency)
function M.open(file, line, source_dirs)
    if file:match("%.java$") then
        -- Without a client, `jdt_open_class` only shows a message and nothing opens.
        if not require("reef.lsp").get_client_by_name("jdtls") then
            return false
        end
        require("reef.java.jdtls").jdt_open_class(java_common.file_to_fqcn(file), line)
        return true
    end
    return require("deps-explorer.lang.java.jarentry").open(file, source_dirs, line)
end

return M
