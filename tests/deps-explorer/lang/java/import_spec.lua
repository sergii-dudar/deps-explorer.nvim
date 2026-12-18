local helper = require("reef.spec_helper")

describe("deps-explorer.lang.java.import", function()
    local import
    local state
    local existing_dirs
    local fqcn_calls
    local is_test

    before_each(function()
        _, state = helper.reset_vim()
        existing_dirs = {}
        fqcn_calls = {}
        is_test = true

        vim.fn.isdirectory = function(path)
            return existing_dirs[path] and 1 or 0
        end
        helper.stub_module("reef.java.common", {
            get_buffer_project_path = function(bufnr)
                return bufnr ~= 99 and "/repo/module" or nil
            end,
            is_test_file = function(bufnr)
                return bufnr ~= nil and is_test -- nil = the current buffer, which can be a picker
            end,
            file_to_fqcn = function(file, line_num)
                table.insert(fqcn_calls, { file = file, line_num = line_num })
                if file:match("Outer%.java$") then
                    return line_num < 20 and "org.acme.Outer.First" or "org.acme.Outer.Second"
                end
                if file:match("Assertions%.java$") then
                    return "org.assertj.core.api.Assertions"
                end
                if file:match("Local%.java$") then
                    return "Local"
                end
                return nil
            end,
        })
        import = helper.reload("deps-explorer.lang.java.import")
    end)

    after_each(function()
        helper.clear_stub_modules({ "deps-explorer.lang.java.import", "reef.java.common" })
    end)

    it("uses the dependency scope of the buffer", function()
        -- when
        local test_scope = import.scope(10)
        is_test = false
        local main_scope = import.scope(10)

        -- then
        assert.are.equal("test", test_scope)
        assert.are.equal("main", main_scope)
    end)

    it("returns module source dirs for a test buffer including existing generated sources", function()
        -- given
        existing_dirs["/repo/module/src/main/java"] = true
        existing_dirs["/repo/module/src/test/java"] = true
        existing_dirs["/repo/module/target/generated-sources"] = true
        existing_dirs["/repo/module/target/generated-test-sources"] = true

        -- when
        local dirs = import.get_module_src_dirs(10, true)

        -- then
        assert.are.same({
            "/repo/module/src/main/java",
            "/repo/module/target/generated-sources",
            "/repo/module/target/generated-test-sources",
            "/repo/module/src/test/java",
        }, dirs)
    end)

    it("searches generated sources only when the option is on, and test sources only from a test", function()
        -- given
        for _, dir in ipairs({
            "src/main/java",
            "src/test/java",
            "target/generated-sources",
            "target/generated-test-sources",
            "build/generated/sources",
        }) do
            existing_dirs["/repo/module/" .. dir] = true
        end

        -- when
        local test_dirs = import.project_dirs(10, { include_generated_sources = false })
        is_test = false
        local main_dirs = import.project_dirs(10, { include_generated_sources = false })
        local generated_dirs = import.project_dirs(10, { include_generated_sources = true })
        local no_project = import.project_dirs(99, { include_generated_sources = true })
        existing_dirs, is_test = {}, true
        local no_dirs = import.project_dirs(10, { include_generated_sources = true })

        -- then
        assert.are.same({ "/repo/module/src/main/java", "/repo/module/src/test/java" }, test_dirs)
        assert.are.same({ "/repo/module/src/main/java" }, main_dirs)
        assert.are.same({
            "/repo/module/src/main/java",
            "/repo/module/target/generated-sources",
            "/repo/module/build/generated/sources",
        }, generated_dirs)
        assert.are.same({}, no_project)
        assert.are.same({}, no_dirs)
    end)

    it("extracts importable static members and ignores non-importable lines", function()
        -- given
        local field_line = 'public static final String REQUEST_ID = "requestId";'
        local enum_line = "    NONE, DEBTOR, CREDITOR;"
        local method_line = "public static Payment paymentOf(String id) {"
        local control_flow_line = "if (ready) {"

        -- when
        local field = import.extract_static_member(field_line, "REQUEST_ID")
        local enum = import.extract_static_member(enum_line, "DEBTOR")
        local method = import.extract_static_member(method_line, "paymentOf")
        local control_flow = import.extract_static_member(control_flow_line)

        -- then
        assert.is_true(import.is_excluded_line("return REQUEST_ID;"))
        assert.is_true(import.is_excluded_line('private static final String SECRET = "x";'))
        assert.is_false(import.is_excluded_line('public static final String REQUEST_ID = "x";'))
        assert.are.equal("REQUEST_ID", field)
        assert.are.equal("DEBTOR", enum)
        assert.are.equal("paymentOf", method)
        assert.is_nil(control_flow)
    end)

    it("builds explicit and wildcard static import lines", function()
        -- given
        local fqcn = "org.assertj.core.api.Assertions"

        -- when
        local explicit = import.build_import_line(fqcn, "assertThat", "explicit")
        local wildcard = import.build_import_line(fqcn, "assertThat", "wildcard")

        -- then
        assert.are.equal("import static org.assertj.core.api.Assertions.assertThat;", explicit)
        assert.are.equal("import static org.assertj.core.api.Assertions.*;", wildcard)
    end)

    it("inserts a static import after package and existing imports", function()
        -- given
        state.buffer_lines[1] = {
            "package com.acme;",
            "",
            "import java.util.List;",
            "",
            "class Foo {}",
        }

        -- when
        import.add_import_to_buffer("import static org.assertj.core.api.Assertions.assertThat;", 1)

        -- then
        assert.are.same({
            "package com.acme;",
            "",
            "import java.util.List;",
            "import static org.assertj.core.api.Assertions.assertThat;",
            "",
            "class Foo {}",
        }, state.buffer_lines[1])
    end)

    it("does not insert duplicate static imports", function()
        -- given
        state.buffer_lines[1] = {
            "package com.acme;",
            "import static org.assertj.core.api.Assertions.assertThat;",
        }

        -- when
        import.add_import_to_buffer("import static org.assertj.core.api.Assertions.assertThat;", 1)

        -- then
        assert.are.same({
            "package com.acme;",
            "import static org.assertj.core.api.Assertions.assertThat;",
        }, state.buffer_lines[1])
        assert.are.equal("[Static Import] Already exists", state.notifications[1].message)
    end)

    it("builds rg search patterns for static fields and methods", function()
        -- when
        local field = import.build_search("REQUEST_ID", false)
        local field_prefix = import.build_search("REQUEST", true)
        local method = import.build_search("assertThat", false)
        local method_prefix = import.build_search("assertTh", true)

        -- then: a field or an enum constant for ALL_CAPS words, a method for other words
        assert.are.equal("[^\\s]+[\\s]+REQUEST_ID[\\s]*[,=;]|(?:^|,)[\\s]*REQUEST_ID[\\s]*(?:[,;({]|$)", field)
        assert.are.equal(
            "[^\\s]+[\\s]+REQUEST[A-Z0-9_]*[\\s]*[,=;]|(?:^|,)[\\s]*REQUEST[A-Z0-9_]*[\\s]*(?:[,;({]|$)",
            field_prefix
        )
        assert.are.equal("static[\\s]+.*[\\s]+assertThat\\(", method)
        assert.are.equal("static[\\s]+.*[\\s]+assertTh[a-zA-Z0-9_]*\\(", method_prefix)
        assert.are.equal("static[\\s]+.*[\\s]+Given\\(", import.build_search("Given", false))
        assert.is_nil(import.build_search("", false))
    end)

    it("excludes return, private and protected as words only", function()
        -- when / then
        assert.is_true(import.is_excluded_line("    protected static final int LIMIT = 1;"))
        assert.is_false(import.is_excluded_line("    public static <T> Answer<T> returnsFirstArg() {"))
        assert.is_false(import.is_excluded_line("    public static Key privateKeyOf(String pem) {"))
        assert.is_false(import.is_excluded_line("    public static String protectedName(String name) {"))
    end)

    it("reads the member from a line that does not contain the searched word", function()
        -- given: the user changed the live search of the picker, or opened it without a word under the cursor
        local members = {
            ["    public static final Duration LIMIT = ofSeconds(5);"] = "LIMIT",
            ["    DEBTOR,"] = "DEBTOR",
            ["    public static void fail(String message) {"] = "fail",
        }

        -- when / then
        for _, word in ipairs({ "assertThat", "" }) do
            for line, member in pairs(members) do
                assert.are.equal(member, import.extract_static_member(line, word))
            end
            for _, keyword in ipairs({ "if", "for", "while", "switch", "catch" }) do
                assert.is_nil(import.extract_static_member("        " .. keyword .. " (ready) {", word))
            end
        end
    end)

    it("completes a prefix to the declared name and not to another one in the line", function()
        -- given
        local initial_value = "    public static final int TYPE_A = TYPE_B;"
        local type_parameter = "    public static final Map<URLKey, String> URL_MAP = Map.of();"
        local longer_name = "    UNSIGNED(0), SIGNED_NUM(1);"

        -- when / then
        assert.are.equal("TYPE_A", import.extract_static_member(initial_value, "TYPE"))
        assert.are.equal("URL_MAP", import.extract_static_member(type_parameter, "URL"))
        assert.are.equal("SIGNED_NUM", import.extract_static_member(longer_name, "SIGNE"))
        assert.are.equal("SIGNED_NUM", import.extract_static_member(longer_name, "SIGNED"))
        assert.are.equal("SIGNED_NUM", import.extract_static_member("    SIGNED_NUM", "SIGNE"))
        assert.are.equal("DEBTOR", import.extract_static_member("    DEBTOR_ID, DEBTOR", "DEBTOR"))
    end)

    it("inserts below the import block, not at similar text, and at the top without a package line", function()
        -- given
        local line = "import static org.assertj.core.api.Assertions.assertThat;"
        state.buffer_lines[1] = {
            "package com.acme;",
            "",
            "import java.util.List;",
            "import java.util.Map;",
            "",
            "/** Use it with: import static com.acme.Foo.BAR; */",
            "class Foo {",
            '    String source = """',
            "package com.generated;",
            '""";',
            "}",
        }
        state.buffer_lines[2] = { "class Scratch {}" }
        state.buffer_lines[3] = { "package com.acme;" }

        -- when
        for bufnr = 1, 3 do
            import.add_import_to_buffer(line, bufnr)
        end

        -- then
        assert.are.equal("import java.util.Map;", state.buffer_lines[1][4])
        assert.are.equal(line, state.buffer_lines[1][5])
        assert.are.equal(12, #state.buffer_lines[1])
        assert.are.same({ line, "class Scratch {}" }, state.buffer_lines[2])
        assert.are.same({ "package com.acme;", "", line }, state.buffer_lines[3])
    end)

    it("uses an invocation cache when resolving files to FQCNs", function()
        -- given
        local cache = {}
        local file = "/deps/org/assertj/core/api/Assertions.java"

        -- when
        local first = import.file_to_fqcn(file, 12, cache)
        local second = import.file_to_fqcn(file, 12, cache)

        -- then
        assert.are.equal("org.assertj.core.api.Assertions", first)
        assert.are.equal("org.assertj.core.api.Assertions", second)
        assert.are.equal(1, #fqcn_calls)
    end)

    it("keeps the nested classes of one file apart in the cache", function()
        -- given
        local cache = {}

        -- when
        local first = import.file_to_fqcn("/deps/org/acme/Outer.java", 5, cache)
        local second = import.file_to_fqcn("/deps/org/acme/Outer.java", 25, cache)

        -- then
        assert.are.equal("org.acme.Outer.First", first)
        assert.are.equal("org.acme.Outer.Second", second)
    end)

    it("derives FQCN and class name from Java source paths", function()
        -- given
        local file = "/repo/module/src/test/java/com/acme/FooTest.java"

        -- when
        local fqcn, class_name = import.fqcn_from_path(file)
        local missing_fqcn, fallback_class = import.fqcn_from_path("/tmp/Plain.java")

        -- then
        assert.are.equal("com.acme.FooTest", fqcn)
        assert.are.equal("FooTest", class_name)
        assert.is_nil(missing_fqcn)
        assert.are.equal("Plain", fallback_class)
    end)

    it("completes a camelCase prefix to the method and prefers the exact identifier", function()
        -- given
        local generic_line = "  public static <ELEMENT> AbstractIterableAssert<?, Iterable<? extends ELEMENT>, ELEMENT, "
            .. "ObjectAssert<ELEMENT>> assertThat(Iterable<? extends ELEMENT> actual) {"
        local longer_first_line = "  public static <E> ImmutableList<E> ofNullable(E e) { of("
        local caps_line = "    public static final int SIGNED_NUM = 1;"
        local enum_line = "    FOO(1), FOO_BAR(2);"

        -- when
        local prefix = import.extract_static_member(generic_line, "assertTh")
        local exact = import.extract_static_member(generic_line, "assertThat")
        local shortest_exact = import.extract_static_member(longer_first_line, "of")
        local caps_prefix = import.extract_static_member(caps_line, "SIGNE")
        local enum_exact = import.extract_static_member(enum_line, "FOO")
        local enum_prefix = import.extract_static_member(enum_line, "FOO_B")

        -- then
        assert.are.equal("assertThat", prefix)
        assert.are.equal("assertThat", exact)
        assert.are.equal("of", shortest_exact)
        assert.are.equal("SIGNED_NUM", caps_prefix)
        assert.are.equal("FOO", enum_exact)
        assert.are.equal("FOO_BAR", enum_prefix)
    end)

    it("separates the first import from the package line", function()
        -- given
        state.buffer_lines[1] = { "package com.acme;", "class Foo {}" }
        state.buffer_lines[2] = { "package com.acme;", "", "class Foo {}" }

        -- when
        import.add_import_to_buffer("import static org.assertj.core.api.Assertions.assertThat;", 1)
        import.add_import_to_buffer("import static org.assertj.core.api.Assertions.assertThat;", 2)

        -- then
        local expected = {
            "package com.acme;",
            "",
            "import static org.assertj.core.api.Assertions.assertThat;",
            "",
            "class Foo {}",
        }
        assert.are.same(expected, state.buffer_lines[1])
        assert.are.same(expected, state.buffer_lines[2])
    end)

    it("is the insert function of the language contract and refuses a deleted buffer", function()
        -- given
        vim.api.nvim_buf_is_valid = function()
            return false
        end

        -- when
        import.insert("import static org.assertj.core.api.Assertions.assertThat;", 1)

        -- then
        assert.are.equal(import.add_import_to_buffer, import.insert)
        assert.is_nil(state.buffer_lines[1])
        assert.are.equal("[Static Import] Source buffer is no longer available", state.notifications[1].message)
    end)

    describe("resolve", function()
        local ASSERTIONS = "/deps/org/assertj/core/api/Assertions.java"
        local ASSERT_THAT = " public static void assertThat(Object actual) {"
        local EXPLICIT = { mode = "explicit" }

        it("builds an import candidate from a ripgrep match", function()
            -- given
            local cache = {}

            -- when
            local candidate = import.resolve(ASSERTIONS, 12, ASSERT_THAT, "assertTh", EXPLICIT, cache)
            local constant = import.resolve(ASSERTIONS, 12, "    NONE, DEBTOR, CREDITOR;", "DEBTOR", EXPLICIT, cache)

            -- then
            assert.are.same({
                owner = "Assertions",
                package = "org.assertj.core.api",
                member = "assertThat",
                line = "import static org.assertj.core.api.Assertions.assertThat;",
            }, candidate)
            assert.are.equal("import static org.assertj.core.api.Assertions.DEBTOR;", constant.line)
            assert.are.same({ { file = ASSERTIONS, line_num = 12 } }, fqcn_calls) -- read once
        end)

        it("imports the whole class in wildcard mode, and with a warning when there is no member", function()
            -- when
            local wildcard = import.resolve(ASSERTIONS, 12, ASSERT_THAT, "assertThat", { mode = "wildcard" }, {})
            local no_member = import.resolve(ASSERTIONS, 12, "public class", "assertThat", EXPLICIT, {})
            local both = import.resolve(ASSERTIONS, 12, "public class", "assertThat", { mode = "wildcard" }, {})

            -- then
            assert.are.equal("import static org.assertj.core.api.Assertions.*;", wildcard.line)
            assert.are.equal("assertThat", wildcard.member)
            assert.is_nil(wildcard.warning)
            assert.are.equal("import static org.assertj.core.api.Assertions.*;", no_member.line)
            assert.are.equal("Could not extract member, falling back to wildcard", no_member.warning)
            assert.is_nil(both.warning)
        end)

        it("gives no import line for a class of the default package", function()
            -- when
            local candidate = import.resolve("/deps/Local.java", 1, " public static void go() {", "go", EXPLICIT, {})
            local unknown = import.resolve("/deps/Gone.java", 1, " public static void go() {", "go", EXPLICIT, {})

            -- then
            assert.are.same(
                { owner = "Local", package = "", member = "go", error = "Could not determine FQCN" },
                candidate
            )
            assert.are.same(
                { owner = "Gone", package = "", member = "go", error = "Could not determine FQCN" },
                unknown
            )
        end)

        it("does not read files of other languages", function()
            -- when
            local candidate = import.resolve("/deps/application.yaml", 1, "a: 1", "a", EXPLICIT, {})

            -- then
            assert.is_nil(candidate)
            assert.are.same({}, fqcn_calls)
        end)
    end)
end)
