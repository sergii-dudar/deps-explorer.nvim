local helper = require("reef.spec_helper")

describe("deps-explorer.lang.java", function()
    local java
    local classpaths
    local classpath_calls
    local directories
    local files
    local opened
    local jdtls_client

    local M2 = "/Users/me/.m2/repository"
    local GRADLE = "/Users/me/.gradle/caches/modules-2/files-2.1"
    local ASSERTJ_SOURCES = M2 .. "/org/assertj/assertj-core/3.25.1/assertj-core-3.25.1-sources"

    before_each(function()
        helper.reset_vim()
        classpaths, classpath_calls, directories, files, opened = {}, {}, {}, {}, {}
        vim.fn.isdirectory = function(path)
            return directories[path] and 1 or 0
        end
        vim.fn.filereadable = function(path)
            return files[path] and 1 or 0
        end
        helper.stub_module("reef.java.classpath", {
            get_classpath_for_main_method_table = function(opts)
                table.insert(classpath_calls, opts)
                return classpaths[opts.scope]
            end,
        })
        helper.stub_module("reef.java.common", {
            get_buffer_project_path = function(bufnr)
                return bufnr == 1 and "/repo/module" or nil
            end,
            file_to_fqcn = function(file, line)
                return (line and "nested class in " or "class of ") .. file
            end,
        })
        jdtls_client = {}
        helper.stub_module("reef.lsp", {
            get_client_by_name = function(name)
                assert.are.equal("jdtls", name)
                return jdtls_client
            end,
        })
        helper.stub_module("reef.java.jdtls", {
            jdt_open_class = function(fqcn, line)
                table.insert(opened, { class = fqcn, line = line })
            end,
        })
        helper.stub_module("deps-explorer.lang.java.import", { name = "Static Import" })
        helper.stub_module("deps-explorer.lang.java.jarentry", {
            open = function(file, source_dirs, line)
                table.insert(opened, { entry = file, source_dirs = source_dirs, line = line })
                return file:match("%.xsd$") ~= nil
            end,
        })
        java = helper.reload("deps-explorer.lang.java")
    end)

    after_each(function()
        helper.clear_stub_modules({
            "deps-explorer.lang.java",
            "deps-explorer.lang.java.import",
            "deps-explorer.lang.java.jarentry",
            "reef.java.classpath",
            "reef.java.common",
            "reef.java.jdtls",
            "reef.lsp",
        })
    end)

    it("finds a Maven or Gradle project around a buffer", function()
        -- given
        local asked
        vim.fs.root = function(bufnr, markers)
            asked = { bufnr = bufnr, markers = markers }
            return bufnr == 1 and "/repo/module" or nil
        end

        -- when / then
        assert.is_true(java.detect(1))
        assert.is_false(java.detect(2))
        assert.are.same({
            bufnr = 2,
            markers = { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts" },
        }, asked)
    end)

    it("excludes files that are not source code from the pickers", function()
        -- when / then
        assert.is_true(vim.tbl_contains(java.exclude, "*.html"))
        assert.is_true(vim.tbl_contains(java.exclude, "module-info.java"))
        for _, kept in ipairs({ "*.java", "*.xml", "*.xsd", "*.properties", "*.yaml", "*.json" }) do
            assert.is_false(vim.tbl_contains(java.exclude, kept))
        end
    end)

    it("gives the core its texts and the default import options", function()
        -- when / then
        assert.are.equal("Java", java.name)
        assert.are.equal("jdtls", java.opener)
        assert.truthy(table.concat(java.missing_hint, "\n"):find("mvn dependency:resolve", 1, true))
        assert.are.same({ import = { mode = "explicit", include_generated_sources = false } }, java.defaults)
    end)

    describe("dep_matches", function()
        local GRADLE_SOURCES = GRADLE .. "/org.assertj/assertj-core/3.25.1/hash/assertj-core-3.25.1-sources"

        it("matches a group and one artifact in the Maven repository and in the Gradle cache", function()
            for _, path in ipairs({ ASSERTJ_SOURCES, GRADLE_SOURCES }) do
                assert.is_true(java.dep_matches(path, "org.assertj"))
                assert.is_true(java.dep_matches(path, "org.assertj:assertj-core"))
                assert.is_true(java.dep_matches(path, "org.assertj.assertj-core"))
                assert.is_false(java.dep_matches(path, "org.assertj:assertj-guava"))
                assert.is_false(java.dep_matches(path, "org.junit"))
            end
        end)

        it("matches whole names only at the end of an entry", function()
            assert.is_false(java.dep_matches(ASSERTJ_SOURCES, "org.assert"))
            assert.is_false(java.dep_matches(GRADLE_SOURCES, "org.assertj:assertj"))
        end)

        it("supports other versions of the Gradle cache layout", function()
            -- given
            local dir = GRADLE_SOURCES:gsub("modules%-2/files%-2%.1", "modules-3/files-3.0")

            -- when / then
            assert.is_true(java.dep_matches(dir, "org.assertj:assertj-core"))
            assert.are.equal("org.assertj:assertj-core:3.25.1", java.module_label(dir))
        end)
    end)

    it("labels a source directory with its coordinates", function()
        -- given
        local gradle_dir = GRADLE .. "/org.assertj/assertj-core/3.25.1/hash/assertj-core-3.25.1-sources"
        local short_group = M2 .. "/junit/junit/4.13/junit-4.13-sources"

        -- when / then
        assert.are.equal("org.assertj:assertj-core:3.25.1", java.module_label(ASSERTJ_SOURCES))
        assert.are.equal("org.assertj:assertj-core:3.25.1", java.module_label(gradle_dir))
        assert.are.equal("junit:junit:4.13", java.module_label(short_group))
        assert.is_nil(java.module_label("/opt/libs/lib-1.0-sources"))
        assert.is_nil(java.module_label(M2 .. "/lib/lib-sources"))
    end)

    describe("collect", function()
        it("resolves extracted sources, source jars and missing sources of both scopes", function()
            -- given
            local extracted = M2 .. "/org/acme/extracted/1.0/extracted-1.0"
            local packed = M2 .. "/org/acme/packed/1.0/packed-1.0"
            local missing = M2 .. "/org/acme/missing/1.0/missing-1.0"
            directories[extracted .. "-sources"] = true
            files[extracted .. "-sources.jar"] = true -- still there after the extraction
            files[packed .. "-sources.jar"] = true
            classpaths.runtime = { "/repo/module/target/classes", extracted .. ".jar", extracted .. ".jar" }
            classpaths.test = { extracted .. ".jar", packed .. ".jar", missing .. ".jar" }

            -- when
            local sources, err = java.collect(1)

            -- then
            assert.is_nil(err)
            assert.are.same({ dirs = { extracted .. "-sources" }, to_extract = {}, missing = {} }, sources.main)
            assert.are.same({
                dirs = { extracted .. "-sources", packed .. "-sources" },
                to_extract = { { archive = packed .. "-sources.jar", dir = packed .. "-sources" } },
                missing = { "missing-1.0.jar" },
            }, sources.test)
            assert.are.same({ { scope = "runtime", bufnr = 1 }, { scope = "test", bufnr = 1 } }, classpath_calls)
        end)

        it("finds the source jar of a Gradle dependency in another hash directory", function()
            -- given
            local version_dir = GRADLE .. "/org.acme/lib/1.0"
            local sources_jar = version_dir .. "/bbb/lib-1.0-sources.jar"
            files[sources_jar] = true
            local fnamemodify = vim.fn.fnamemodify
            vim.fn.fnamemodify = function(path, modifier)
                if modifier == ":h:h" then -- unknown to the fake vim
                    return fnamemodify(fnamemodify(path, ":h"), ":h")
                end
                return fnamemodify(path, modifier)
            end
            vim.fn.glob = function(pattern)
                return pattern == version_dir .. "/*/lib-1.0-sources.jar" and { sources_jar } or {}
            end
            classpaths.runtime = { version_dir .. "/aaa/lib-1.0.jar", GRADLE .. "/org.acme/bare/1.0/ccc/bare-1.0.jar" }
            classpaths.test = classpaths.runtime

            -- when
            local sources = java.collect(1)

            -- then
            assert.are.same({
                dirs = { version_dir .. "/bbb/lib-1.0-sources" },
                to_extract = { { archive = sources_jar, dir = version_dir .. "/bbb/lib-1.0-sources" } },
                missing = { "bare-1.0.jar" },
            }, sources.main)
        end)

        it("has no test scope when jdtls gives no test classpath", function()
            -- given
            classpaths.runtime = {}

            -- when
            local sources = java.collect(1)

            -- then
            assert.are.same({ dirs = {}, to_extract = {}, missing = {} }, sources.main)
            assert.is_nil(sources.test)
        end)

        it("returns an error without a jdtls classpath", function()
            -- when
            local sources, err = java.collect(1)

            -- then
            assert.is_nil(sources)
            assert.are.equal("Failed to get classpath from jdtls", err)
            assert.are.equal(1, #classpath_calls)
        end)
    end)

    it("searches the src directory of the project module when it exists", function()
        -- when
        local without_src = java.project_src_dir(1)
        directories["/repo/module/src"] = true
        local with_src = java.project_src_dir(1)
        local no_project = java.project_src_dir(2)

        -- then
        assert.is_nil(without_src)
        assert.are.equal("/repo/module/src", with_src)
        assert.is_nil(no_project)
    end)

    it("takes a Maven or Gradle directory with sources as the project module of a buffer", function()
        -- when: an aggregator project has no sources and no dependencies of its own
        local without_src = java.project_root(1)
        directories["/repo/module/src"] = true
        local with_src = java.project_root(1)
        local no_project = java.project_root(2)

        -- then
        assert.is_nil(without_src)
        assert.are.equal("/repo/module", with_src)
        assert.is_nil(no_project)
    end)

    it("opens Java files by class name and other files as jar entries", function()
        -- when
        local java_opened = java.open("/deps/A.java", 12, { "/deps" })
        local entry_opened = java.open("/deps/schema.xsd", 3, { "/deps" })
        local entry_failed = java.open("/deps/Mapper.java.ftl", nil, { "/deps" })

        -- then
        assert.is_true(java_opened)
        assert.is_true(entry_opened)
        assert.is_false(entry_failed)
        assert.are.same({
            { class = "class of /deps/A.java", line = 12 },
            { entry = "/deps/schema.xsd", source_dirs = { "/deps" }, line = 3 },
            { entry = "/deps/Mapper.java.ftl", source_dirs = { "/deps" } },
        }, opened)
    end)

    it("does not open a Java file when jdtls is not active, so that the core opens the plain file", function()
        -- given
        jdtls_client = nil

        -- when
        local java_opened = java.open("/deps/A.java", 12, { "/deps" })
        local entry_opened = java.open("/deps/schema.xsd", 3, { "/deps" })

        -- then
        assert.is_false(java_opened)
        assert.is_true(entry_opened) -- the jar entry module makes its own check
        assert.are.same({ { entry = "/deps/schema.xsd", source_dirs = { "/deps" }, line = 3 } }, opened)
    end)
end)
