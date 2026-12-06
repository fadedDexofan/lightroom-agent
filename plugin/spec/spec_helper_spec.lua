local helper = require "spec_helper"
local Reply = require "shared/Reply"

local function writing(fn)
    return function()
        helper.requestContext().ledger:record("Set Rating")
        fn()
    end
end

local outcomes = {
    { name = "a success", call = function() return 1 end },
    { name = "a refusal", call = function() Reply.refuse("refused text") end },
    { name = "not found", call = function() Reply.notFound("9") end },
    { name = "a plain error", call = function() error("plain text", 0) end },
    { name = "a refusal after a write", call = writing(function() Reply.refuse("refused text") end) },
    { name = "not found after a write", call = writing(function() Reply.notFound("9") end) },
}

local accepts = {
    failedOf = { ["a refusal"] = "refused text", ["a plain error"] = "plain text" },
    unknownOf = { ["a refusal after a write"] = "refused text", ["not found after a write"] = "Photo not found: 9" },
    notFoundOf = { ["not found"] = "9" },
}

describe("spec_helper class oracles", function()
    before_each(function() helper.installImport({}) end)

    for oracle, accepted in pairs(accepts) do
        for _, outcome in ipairs(outcomes) do
            local wanted = accepted[outcome.name]
            it(oracle .. (wanted and " returns the text of " or " rejects ") .. outcome.name, function()
                local ok, result = pcall(helper[oracle], outcome.call)
                if wanted then
                    assert.is_true(ok, tostring(result))
                    assert.are.equal(wanted, result)
                else
                    assert.is_false(ok)
                    assert.truthy(tostring(result):find("expected ", 1, true), tostring(result))
                end
            end)
        end
    end
end)

describe("spec_helper.outcomeOf", function()
    before_each(function() helper.installImport({}) end)

    local written = function(context) context.ledger:record("Set Rating") end
    local cases = {
        { name = "a success", call = function() return 1 end, class = "answered", detail = { data = 1 } },
        {
            name = "a refusal before any write",
            call = function() Reply.refuse("refused text") end,
            class = "failed",
            detail = "refused text",
        },
        {
            name = "a plain error before any write",
            call = function() error("plain text", 0) end,
            class = "failed",
            detail = "plain text",
        },
        {
            name = "not found before any write",
            call = function() Reply.notFound("9") end,
            class = "answered",
            detail = { not_found = { "9" } },
        },
        {
            name = "a refusal after a write",
            call = function(context)
                written(context)
                Reply.refuse("refused text")
            end,
            class = "unknown",
            detail = "refused text; written before this stopped: Set Rating",
        },
    }
    for _, case in ipairs(cases) do
        it("derives " .. case.class .. " from " .. case.name, function()
            local class, detail = helper.outcomeOf(case.call)
            assert.are.same({ case.class, case.detail }, { class, detail })
        end)
    end
end)

describe("spec_helper.fakeExports", function()
    local function candidateOf(tokens, copyName)
        local exports = helper.fakeExports({ exists = function() return "directory" end })
        local session = exports.LrExportSession({
            photosToExport = { helper.fakePhoto({ path = "/p/jpg-08.jpg", copyName = copyName }) },
            exportSettings = {
                LR_collisionHandling = "overwrite",
                LR_export_destinationPathPrefix = "/out",
                LR_renamingTokensOn = true,
                LR_tokens = tokens,
            },
        })
        local _, rendition = session.renditions()()
        return rendition.destinationPath
    end

    for _, case in ipairs({
        { tokens = "a/b_{{image_name}}", path = "/out/a-b_jpg-08.jpg" },
        { tokens = "a\\b_{{image_name}}", path = "/out/a-b_jpg-08.jpg" },
        { tokens = "../up_{{image_name}}", path = "/out/..-up_jpg-08.jpg" },
        { tokens = "..", path = "/out/...jpg" },
        {
            tokens = "{{image_name}}_{{copy_name}}",
            copyName = 'a/b:c\\d*e?f"g<h>i|j..k',
            path = '/out/jpg-08_a-b-c-d*e?f"g<h>i|j..k.jpg',
        },
    }) do
        it(
            "export_fake_replaces_path_characters: names the file as Lightroom did for " .. case.tokens,
            function() assert.are.equal(case.path, candidateOf(case.tokens, case.copyName)) end
        )
    end

    it("export_fake_refuses_unknown_tokens: raises for a token it does not model", function()
        local ok, err = pcall(candidateOf, "{{custom_token}}_{{image_name}}")
        assert.is_false(ok)
        assert.truthy(tostring(err):find("custom_token", 1, true))
        assert.are.equal("/out/_jpg-08.jpg", candidateOf("{{com.adobe.title}}_{{image_name}}"))
    end)
end)
