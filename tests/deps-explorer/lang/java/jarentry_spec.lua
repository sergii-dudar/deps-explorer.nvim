local helper = require("reef.spec_helper")

describe("deps-explorer.lang.java.jarentry", function()
    local jarentry
    local state
    local jdtls_client
    local artifact_id

    local ASSERTJ = "/Users/me/.m2/repository/org/assertj/assertj-core/3.25.1/assertj-core-3.25.1-sources"

    before_each(function()
        _, state = helper.reset_vim()
        jdtls_client = { config = { root_dir = "/repo/payments-service" } }
        artifact_id = "payments-app" -- not the name of the project directory

        helper.stub_module("reef.lsp", {
            get_client_by_name = function(name)
                if name == "jdtls" then
                    return jdtls_client
                end
                return nil
            end,
        })
        helper.stub_module("reef.java.pom", {
            get_artifact_id = function(root_dir)
                assert.are.equal("/repo/payments-service", root_dir)
                return artifact_id
            end,
        })

        jarentry = helper.reload("deps-explorer.lang.java.jarentry")
    end)

    after_each(function()
        helper.clear_stub_modules({
            "deps-explorer.lang.java.jarentry",
            "reef.java.pom",
            "reef.lsp",
        })
    end)

    it("builds a JDT jarentry URI for a file inside an extracted Maven sources directory", function()
        -- when
        local uri = jarentry.build_uri(ASSERTJ .. "/META-INF/schema.xsd", { ASSERTJ })

        -- then
        assert.are.equal(
            "jdt://jarentry/META-INF/schema.xsd?=payments-app/"
                .. "%5C/Users%5C/me%5C/.m2%5C/repository%5C/org%5C/assertj%5C/assertj-core%5C/3.25.1%5C/"
                .. "assertj-core-3.25.1.jar=/maven.pomderived=/true=/"
                .. "=/maven.groupId=/org.assertj=/=/maven.artifactId=/assertj-core=/=/maven.version=/3.25.1=/"
                .. "=/maven.scope=/compile=/=/maven.pomderived=/true=/",
            uri
        )
    end)

    it("uses the directory name of the project when the pom has no artifactId", function()
        -- given
        artifact_id = nil

        -- when
        local uri = jarentry.build_uri(ASSERTJ .. "/META-INF/LICENSE.txt", { ASSERTJ })

        -- then
        assert.matches("^jdt://jarentry/META%-INF/LICENSE%.txt%?=payments%-service/", uri)
    end)

    it("finds the source directory of the file among all source directories", function()
        -- given
        local junit = "/Users/me/.m2/repository/junit/junit/4.13/junit-4.13-sources"

        -- when
        local uri = jarentry.build_uri(junit .. "/META-INF/schema.xsd", { ASSERTJ, junit })

        -- then
        assert.matches("^jdt://jarentry/META%-INF/schema%.xsd%?=payments%-app/", uri)
        assert.truthy(uri:find("maven.groupId=/junit=", 1, true))
        assert.truthy(uri:find("maven.artifactId=/junit=", 1, true))
    end)

    it("returns nil when the file is not under a known source directory", function()
        -- when / then
        assert.is_nil(jarentry.build_uri("/tmp/Assertions.java", { ASSERTJ }))
        assert.is_nil(jarentry.build_uri(ASSERTJ .. "-old/Assertions.java", { ASSERTJ }))
    end)

    it("returns nil when jdtls is unavailable", function()
        -- given
        jdtls_client = nil

        -- when
        local uri = jarentry.build_uri(ASSERTJ .. "/org/assertj/core/api/Assertions.java", { ASSERTJ })

        -- then
        assert.is_nil(uri)
    end)

    it("does not open a resource of a Gradle dependency", function()
        -- given
        local source_dir = "/Users/me/.gradle/caches/modules-2/files-2.1/org.acme/lib/1.0/abc/lib-1.0-sources"

        -- when
        local opened = jarentry.open(source_dir .. "/META-INF/LICENSE.txt", { source_dir }, 3)

        -- then
        assert.is_false(opened)
        assert.are.same({}, state.commands)
    end)

    it("opens a resource through the generated URI and jumps to a requested line", function()
        -- given
        vim.fn.fnameescape = function(path)
            return (path:gsub("[%%?]", "\\%0")) -- without it, :edit replaces each "%" with the current file name
        end

        -- when
        local opened = jarentry.open(ASSERTJ .. "/schema.xsd", { ASSERTJ }, 2)

        -- then
        assert.is_true(opened)
        assert.matches("^edit jdt://jarentry/schema%.xsd\\%?=payments%-app/\\%%5C/Users\\%%5C/", state.commands[1])
        assert.are.same({ 2, 0 }, state.cursor)
    end)

    it("keeps the cursor without a line, and when the line does not exist", function()
        -- given
        state.cursor = { 7, 2 } -- where :edit puts the cursor in a file that was open before

        -- when
        local without_line = jarentry.open(ASSERTJ .. "/schema.xsd", { ASSERTJ })
        local first_line = jarentry.open(ASSERTJ .. "/schema.xsd", { ASSERTJ }, 1)
        vim.api.nvim_win_set_cursor = function()
            error("Cursor position outside buffer")
        end
        local past_end = jarentry.open(ASSERTJ .. "/schema.xsd", { ASSERTJ }, 99)

        -- then
        assert.are.same({ true, true, true }, { without_line, first_line, past_end })
        assert.are.same({ 7, 2 }, state.cursor)
    end)
end)
