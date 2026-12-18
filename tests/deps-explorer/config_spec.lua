local helper = require("reef.spec_helper")

describe("deps-explorer.config", function()
    local config
    local lang

    before_each(function()
        helper.reset_vim()
        config = helper.reload("deps-explorer.config")
        lang = { id = "toy", defaults = { import = { mode = "explicit" } } }
    end)

    after_each(function()
        helper.unload("deps-explorer.config")
    end)

    it("returns the defaults of the core and of the language without setup()", function()
        -- when
        local options = config.get(lang)

        -- then
        assert.are.same({
            include = {},
            ignore = {},
            import = {
                auto_apply_single = true,
                fallback_to_find = true,
                preferred_main = {},
                preferred_test = {},
                mode = "explicit",
            },
        }, options)
    end)

    it("puts the user options of the language on top, also for a language without defaults", function()
        -- given
        config.setup({
            toy = { include = { "com.acme" }, import = { mode = "wildcard", auto_apply_single = false } },
            other = { ignore = { "noise" } },
        })

        -- when
        local toy = config.get(lang)
        local other = config.get({ id = "other" })

        -- then
        assert.are.same({ "com.acme" }, toy.include)
        assert.are.same({}, toy.ignore)
        assert.are.equal("wildcard", toy.import.mode)
        assert.is_false(toy.import.auto_apply_single)
        assert.is_true(toy.import.fallback_to_find)
        assert.are.same({ "noise" }, other.ignore)
        assert.is_nil(other.import.mode)
    end)

    it("replaces the options of an earlier setup() and leaves the defaults untouched", function()
        -- given
        config.setup({ toy = { include = { "com.acme" }, import = { fallback_to_find = false } } })
        config.get(lang)

        -- when
        config.setup()

        -- then
        assert.are.same({}, config.get(lang).include)
        assert.is_true(config.get(lang).import.fallback_to_find)
        assert.are.same({}, config.defaults.include)
        assert.are.same({ import = { mode = "explicit" } }, lang.defaults)
    end)
end)
