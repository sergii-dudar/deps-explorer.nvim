--- A small made-up language for the core specs: they must not depend on the Java module.
local M = {}

--- Build a language module test double. `calls` records what the core asks it to do.
---@param overrides? table fields to replace
---@return table lang
---@return table calls
function M.new(overrides)
    local calls = { collect = {}, open = {}, insert = {}, resolve = {} }
    local lang = {
        id = "toy",
        name = "Toy",
        exclude = { "*.txt" },
        missing_hint = { "Run toy fetch" },
        opener = "toy-server",
        detect = function()
            return true
        end,
        collect = function(bufnr)
            table.insert(calls.collect, bufnr)
            return {
                main = { dirs = { "/deps/alpha", "/deps/beta" }, to_extract = {}, missing = {} },
                test = { dirs = { "/deps/alpha", "/deps/beta", "/deps/testkit" }, to_extract = {}, missing = {} },
            }
        end,
        dep_matches = function(path, entry)
            return path:find(entry, 1, true) ~= nil
        end,
        module_label = function(dir)
            return "toy:" .. dir:match("([^/]+)$")
        end,
        project_root = function(bufnr)
            return "/project-" .. bufnr
        end,
        project_src_dir = function(bufnr)
            return "/project-" .. bufnr .. "/src"
        end,
        open = function(file, line, source_dirs)
            table.insert(calls.open, { file = file, line = line, source_dirs = source_dirs })
            return true
        end,
        import = {
            name = "Toy Import",
            glob = "*.toy",
            separator = "::",
            scope = function()
                return "main"
            end,
            project_dirs = function(bufnr)
                return { "/project-" .. bufnr .. "/src/main" }
            end,
            build_search = function(word, starts_with)
                return word ~= "" and ("fn " .. word .. (starts_with and ".*" or "")) or nil
            end,
            is_excluded_line = function(text)
                return text:find("hidden", 1, true) ~= nil
            end,
            --- "fn <member>" in /any/<owner>.toy → "use pkg::<owner>::<member>"
            resolve = function(file, lnum, text, word, options, cache)
                table.insert(calls.resolve, { file = file, lnum = lnum, word = word, options = options, cache = cache })
                local owner = file:match("([^/]+)%.toy$")
                if not owner then
                    return nil
                end
                local member = text:match("fn (%w+)")
                if owner == "orphan" then
                    return { owner = owner, package = "", member = member, error = "No package" }
                end
                return {
                    owner = owner,
                    package = "pkg",
                    member = member,
                    line = "use pkg::" .. owner .. "::" .. (member or "*"),
                    warning = not member and "No member, all imported" or nil,
                }
            end,
            insert = function(line, bufnr)
                table.insert(calls.insert, { line = line, bufnr = bufnr })
            end,
        },
    }
    for key, value in pairs(overrides or {}) do
        lang[key] = value
    end
    return lang, calls
end

return M
