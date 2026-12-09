local helper = require "spec_helper"

local function load(clock, scopes)
    helper.installImport({
        LrDate = {
            currentTime = function() return clock.now end,
            timeFromPosixDate = function(posix) return posix - 978307200 end,
        },
        LrProgressScope = function(options)
            local scope = { options = options, portions = {}, cancelled = false, finished = false }
            function scope.setCancelable() end
            function scope.setPortionComplete(_, done, total) scope.portions[#scope.portions + 1] = { done, total } end
            function scope.setCaption() end
            function scope.isCanceled() return scope.cancelled end
            function scope.done() scope.finished = true end
            scopes[#scopes + 1] = scope
            return scope
        end,
    })
    package.loaded["bridge/RequestContext"] = nil
    return require "bridge/RequestContext"
end

describe("RequestContext", function()
    it("derives its deadline from the budget the server sent", function()
        local clock = { now = 100 }
        local RequestContext = load(clock, {})
        local context = RequestContext.new("export_photos", 30000)
        assert.are.equal(30, context:timeLeft())
        clock.now = 125
        assert.are.equal(5, context:timeLeft())
        assert.is_false(context:stopping(5))
        assert.is_true(context:stopping(6))
    end)

    it("stops at the server's expiry when it comes before the budget's end", function()
        local clock = { now = 100 }
        local RequestContext = load(clock, {})
        local function posixMs(cocoa) return (cocoa + 978307200) * 1000 end

        local delivered = RequestContext.new("set_rating_and_flag", 30000, nil, posixMs(120))
        local early = RequestContext.new("set_rating_and_flag", 30000, nil, posixMs(140))
        local unbounded = RequestContext.new("set_rating_and_flag", 30000)

        assert.are.same({ 20, 30, 30 }, { delivered:timeLeft(), early:timeLeft(), unbounded:timeLeft() })
    end)

    for _, case in ipairs({
        { what = "raises", convert = function() error("no such date", 0) end },
        { what = "returns nothing", convert = function() return nil end },
        { what = "returns text", convert = function() return "soon" end },
    }) do
        it("keeps its own budget when converting the server's expiry " .. case.what, function()
            helper.installImport({
                LrDate = { currentTime = function() return 100 end, timeFromPosixDate = case.convert },
                LrProgressScope = function() end,
            })
            package.loaded["bridge/RequestContext"] = nil
            local RequestContext = require "bridge/RequestContext"

            local context = RequestContext.new("set_rating_and_flag", 30000, nil, 978307300000)

            assert.are.equal(30, context:timeLeft())
        end)
    end

    it("stops when cancelled by the server or from the progress scope", function()
        local scopes = {}
        local RequestContext = load({ now = 0 }, scopes)
        local byServer = RequestContext.new("a", 30000)
        byServer.cancelled = true
        assert.is_true(byServer:stopping(0))
        local byScope = RequestContext.new("b", 30000)
        byScope:report(0, 2, "first")
        scopes[1].cancelled = true
        assert.is_true(byScope:isCanceled())
    end)

    it("keeps a ledger whose live entries are the writes not confirmed undone, each named once", function()
        local ledger = load({ now = 0 }, {}).new("copy", 30000).ledger
        ledger:record("Set Rating")
        local beforeMasks = ledger:mark()
        ledger:record("Set Mask", false)
        ledger:record("setValue", true)
        ledger:record("Set Mask")

        assert.are.same({ "Set Rating", "Set Mask", "setValue" }, ledger:live())
        assert.are.same({ "Set Mask", "setValue" }, ledger:since(beforeMasks))
        assert.is_true(ledger:controllerWroteSince(beforeMasks))

        ledger:undone(beforeMasks)

        assert.are.same({ "Set Rating" }, ledger:live())
        assert.are.same({}, ledger:since(beforeMasks))
        assert.is_false(ledger:controllerWroteSince(ledger:mark()))
    end)

    it("opens a progress scope on first report and sends only increasing progress", function()
        local scopes, sent = {}, {}
        local context = load({ now = 0 }, scopes).new(
            "apply_denoise",
            30000,
            function(progress) sent[#sent + 1] = progress.progress end
        )
        context:finish()
        assert.are.equal(0, #scopes)
        context:report(0, 3, "a")
        context:report(1, 3, "b")
        context:report(1, 3, "b again")
        context:report(3, 3, "c")
        context:finish()
        assert.are.equal(1, #scopes)
        assert.are.same({ 0, 1, 3 }, sent)
        assert.is_true(scopes[1].finished)
    end)
end)
