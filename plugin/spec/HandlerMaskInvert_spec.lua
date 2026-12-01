local helper = require "spec_helper"

local function tool(id, type, inverted)
    return { ID = id, Name = type .. " " .. id, Type = type, Hidden = false, Inverted = inverted }
end

local function mask(id, name, tools) return { ID = id, Name = name, Hidden = false, Tools = tools } end

local function setup(opts)
    local photos, masksOf = {}, {}
    for _, spec in ipairs(opts.photos) do
        local saved = {}
        for index = 1, spec.savedMasks or 0 do
            saved[index] = { What = "Correction", CorrectionID = "s-" .. index, CorrectionMasks = {} }
        end
        local p = helper.fakePhoto({
            id = spec.id,
            path = "/" .. spec.id .. ".jpg",
            developSettings = { MaskGroupBasedCorrections = saved },
        })
        photos[#photos + 1] = p
        masksOf[p] = spec.masks or {}
    end
    local active, switched = photos[1], false
    local module = "library"
    local calls = { modules = {}, selections = {}, goToMasking = 0, invert = {}, duplicate = {}, listed = 0 }
    local unlistedReads = opts.unlistedReads or 0
    local underListedReads = opts.underListedReads or 0
    local listBroken = false
    local selected

    local function currentMasks() return masksOf[active] end
    local function findCurrent(id)
        for _, m in ipairs(currentMasks()) do
            if m.ID == id then return m end
        end
        return nil
    end

    local controller = {
        getAllMasks = function()
            if module ~= "develop" then error("Develop module is not active") end
            calls.listed = calls.listed + 1
            if opts.listError then error(opts.listError) end
            if unlistedReads > 0 then
                unlistedReads = unlistedReads - 1
                error("photo is still loading")
            end
            if listBroken then error("mask list unavailable") end
            local listed = require("fake_mask_store").clone(currentMasks())
            if underListedReads > 0 then
                underListedReads = underListedReads - 1
                listed[#listed] = nil
            end
            return listed
        end,
        selectMask = function(id) selected = id end,
        getSelectedMask = function() return selected end,
        selectMaskTool = function() end,
        goToMasking = function()
            calls.goToMasking = calls.goToMasking + 1
            if opts.switchOnMasking then active = photos[2] end
        end,
        invertMask = function(id)
            calls.invert[#calls.invert + 1] = id
            if opts.switchAfterInvert then active = photos[2] end
            if opts.invertReturns ~= nil then return opts.invertReturns end
            if opts.invertThrows then error(opts.invertThrows) end
            if opts.invertIsIgnored then return true end
            if opts.listUnreadableAfterInvert then
                listBroken = true
                return true
            end
            local target = findCurrent(id)
            for _, t in ipairs(target.Tools) do
                t.Inverted = not t.Inverted
            end
            return true
        end,
        duplicateAndInvertMask = function(id) calls.duplicate[#calls.duplicate + 1] = id end,
    }

    local view = {
        getCurrentModuleName = function() return module end,
        switchToModule = function(name)
            module = name
            calls.modules[#calls.modules + 1] = name
        end,
    }
    local catalog = helper.fakeCatalog({ photos = photos })
    local recordSelection = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, photo, others)
        recordSelection(self, photo, others)
        active = photo
        calls.selections[#calls.selections + 1] = photo.localIdentifier
    end
    catalog.getTargetPhoto = function() return active end
    catalog.kAllPhotos = "all photographs"
    catalog.getActiveSources = function() return { "folder" } end
    catalog.setActiveSources = function() end

    helper.admitMaskWrites()
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = view,
        LrDevelopController = controller,
        LrSelection = { selectNone = function() active = nil end },
        LrTasks = {
            pcall = pcall,
            sleep = function()
                if opts.switchWhileListing and calls.listed > 0 and not switched then
                    active, switched = photos[2], true
                end
            end,
        },
        LrLogger = helper.defaultLrLogger(),
    })
    for _, name in ipairs({ "HandlerMaskInvert", "DevelopSession", "MaskSelection", "MaskValues", "GuardedMaskWrite" }) do
        package.loaded[name] = nil
    end
    local Handler = require "HandlerMaskInvert"
    return Handler, calls, masksOf, catalog
end

local function subjectMasks()
    return {
        mask("m-1", "Subject", { tool("t-1", "aiSelection", false), tool("t-2", "brush", false) }),
        mask("m-2", "Sky", { tool("t-3", "aiSelection", false) }),
    }
end

local function args(overrides)
    local base = { photo_ids = { "1" }, mask_id = "m-1", mode = "in_place" }
    for key, value in pairs(overrides or {}) do
        base[key] = value
    end
    return base
end

describe("HandlerMaskInvert.invertMask in place", function()
    it("inverts the chosen mask and reports the new tool states", function()
        local Handler, calls = setup({ photos = { { id = "1", masks = subjectMasks() } } })

        local r = Handler.invertMask(args())

        assert.are.equal("1", r.photo_id)
        assert.are.equal("in_place", r.mode)
        assert.are.equal("m-1", r.mask_id)
        assert.is_nil(r.source_mask_id)
        assert.are.same({
            id = "m-1",
            name = "Subject",
            tools = { { id = "t-1", inverted = true }, { id = "t-2", inverted = true } },
        }, r.mask)
        assert.are.same({ "m-1" }, calls.invert)
        assert.are.same({}, calls.duplicate)
    end)

    it("leaves the other masks of the photo unchanged", function()
        local Handler, _, masksOf = setup({ photos = { { id = "1", masks = subjectMasks() } } })

        Handler.invertMask(args())

        local masks = masksOf[next(masksOf)]
        assert.is_false(masks[2].Tools[1].Inverted)
    end)

    it("opens the masking tool before inverting and puts back module and selection", function()
        local Handler, calls = setup({
            photos = { { id = "1" }, { id = "2", masks = subjectMasks() } },
        })

        Handler.invertMask(args({ photo_ids = { "2" } }))

        assert.are.equal(1, calls.goToMasking)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.same({ "2", "1" }, calls.selections)
    end)

    it("chooses the mask by id and not by position", function()
        local Handler, calls = setup({ photos = { { id = "1", masks = subjectMasks() } } })

        local r = Handler.invertMask(args({ mask_id = "m-2" }))

        assert.are.equal("m-2", r.mask_id)
        assert.are.same({ "m-2" }, calls.invert)
        assert.are.same({ { id = "t-3", inverted = true } }, r.mask.tools)
    end)

    it("errors for an unknown mask id without calling invertMask", function()
        local Handler, calls = setup({ photos = { { id = "1", masks = subjectMasks() } } })

        local err = helper.failedOf(function() Handler.invertMask(args({ mask_id = "nope" })) end)

        assert.truthy(err:find("Mask not found on photo 1: nope", 1, true))
        assert.are.same({}, calls.invert)
        assert.are.same({}, calls.duplicate)
        assert.are.same({ "develop", "library" }, calls.modules)
    end)

    for _, case in ipairs({
        { while_ = "it cannot list them yet", opts = { unlistedReads = 3 } },
        { while_ = "it lists fewer than the saved settings hold", opts = { underListedReads = 3 }, savedMasks = 2 },
    }) do
        it("waits for Develop's mask list while " .. case.while_ .. ", then inverts", function()
            local opts = { photos = { { id = "1", masks = subjectMasks(), savedMasks = case.savedMasks } } }
            for key, value in pairs(case.opts) do
                opts[key] = value
            end
            local Handler, calls = setup(opts)

            Handler.invertMask(args())

            assert.is_true(calls.listed > 3)
            assert.are.same({ "m-1" }, calls.invert)
        end)
    end

    it("masks_are_listed_from_their_own_photo: a switch while the list is polled ends the poll", function()
        local Handler, calls = setup({
            photos = {
                { id = "1", masks = subjectMasks() },
                { id = "2", masks = { mask("other-1", "Sky", {}) } },
            },
            unlistedReads = 1,
            switchWhileListing = true,
        })

        assert.are.equal(
            "another photo became active before the result was read back",
            helper.failedOf(function() Handler.invertMask(args()) end)
        )
        assert.are.equal(1, calls.listed)
        assert.are.same({}, calls.invert)
    end)

    it("refuses with Lightroom's reason when it never lists the masks", function()
        local Handler, calls =
            setup({ photos = { { id = "1", masks = subjectMasks() } }, listError = "Develop is busy" })

        assert.truthy(
            helper
                .failedOf(function() Handler.invertMask(args()) end)
                :find("Lightroom could not read the masks of photo 1: Develop is busy", 1, true)
        )
        assert.are.same({}, calls.invert)
    end)

    it("refuses while Develop lists fewer masks than the saved settings hold", function()
        local Handler, calls = setup({ photos = { { id = "1", masks = subjectMasks(), savedMasks = 3 } } })

        local err = helper.failedOf(function() Handler.invertMask(args()) end)

        assert.truthy(err:find("Develop lists 2 of the 3 masks in photo 1's saved settings", 1, true), err)
        assert.truthy(err:find("click OK in Lightroom", 1, true), err)
        assert.are.same({}, calls.invert)
    end)

    it("errors when the photo has no masks at all", function()
        local Handler, calls = setup({ photos = { { id = "1" } } })

        local err = helper.failedOf(function() Handler.invertMask(args()) end)

        assert.truthy(err:find("Mask not found on photo 1: m-1", 1, true))
        assert.are.same({}, calls.invert)
    end)

    it("invert_refuses_after_photo_switch: inverts nothing once another photo is active", function()
        local Handler, calls = setup({
            photos = { { id = "1", masks = subjectMasks() }, { id = "2", masks = subjectMasks() } },
            switchOnMasking = true,
        })

        local class, err = helper.outcomeOf(function(context) return Handler.invertMask(args(), context) end)

        assert.are.same({}, calls.invert)
        assert.are.equal("failed", class)
        assert.are.equal("another photo became active before invertMask", err)
    end)

    it("confirms_only_on_its_own_photo: an in-place invert is never read from another photo", function()
        local inverted = subjectMasks()
        inverted[1].Tools[1].Inverted = true
        local Handler, calls = setup({
            photos = { { id = "1", masks = subjectMasks() }, { id = "2", masks = inverted } },
            invertIsIgnored = true,
            switchAfterInvert = true,
        })

        local context = helper.requestContext()
        local class, err = helper.outcomeOf(function() return Handler.invertMask(args(), context) end, context)

        assert.are.equal("unknown", class)
        assert.truthy(err:find("another photo became active", 1, true), err)
        assert.are.same({ "invertMask" }, context.ledger:live())
        assert.are.same({ "m-1" }, calls.invert)
    end)

    it("errors when Lightroom says the inversion failed", function()
        local Handler = setup({ photos = { { id = "1", masks = subjectMasks() } }, invertReturns = false })

        local class, err = helper.outcomeOf(function(context) Handler.invertMask(args(), context) end)

        assert.are.equal("unknown", class)

        assert.truthy(err:find("Lightroom refused invertMask on mask m-1", 1, true))
    end)

    it("reports the reason when invertMask raises", function()
        local Handler = setup({ photos = { { id = "1", masks = subjectMasks() } }, invertThrows = "boom" })

        local class, err = helper.outcomeOf(function(context) Handler.invertMask(args(), context) end)

        assert.are.equal("unknown", class)

        assert.truthy(err:find("could not run invertMask on mask m-1", 1, true))
        assert.truthy(err:find("boom", 1, true))
    end)

    it("errors when Lightroom accepts the call but the mask never changes", function()
        local Handler, calls = setup({
            photos = { { id = "1", masks = subjectMasks() } },
            invertIsIgnored = true,
        })

        local class, err = helper.outcomeOf(function(context) Handler.invertMask(args(), context) end)

        assert.are.equal("unknown", class)

        assert.truthy(err:find("whether it is inverted is unknown", 1, true))
        assert.truthy(err:find("list_masks", 1, true))
        assert.is_nil(err:find("may not have been saved", 1, true))
        assert.are.same({ "develop", "library" }, calls.modules)
    end)

    it("answers unknown when the mask list cannot be read after invertMask", function()
        local Handler = setup({
            photos = { { id = "1", masks = subjectMasks() } },
            listUnreadableAfterInvert = true,
        })

        local class, err = helper.outcomeOf(function(context) Handler.invertMask(args(), context) end)

        assert.are.equal("unknown", class)

        assert.truthy(err:find("whether it is inverted is unknown", 1, true), err)
    end)
end)

local Store = require "fake_mask_store"

local DIGEST = "ABCDEF0123456789ABCDEF0123456789"

local function sourceEntries()
    return {
        Store.correction("Subject", {
            {
                What = "Mask/Image",
                MaskActive = true,
                MaskInverted = false,
                MaskBlendMode = 0,
                MaskValue = 1,
                MaskSubType = 1,
                MaskID = "C1T1",
                MaskSyncID = "SC1T1",
                MaskDigest = DIGEST,
                MaskName = "Subject 1",
            },
        }, {
            CorrectionID = "m-1",
            CorrectionSyncID = "CS1",
            CorrectionReferenceX = 0.3,
            CorrectionReferenceY = 0.7,
            CorrectionAmount = 0.8,
            LocalExposure2012 = 0.3125,
            LocalHue = 0.1,
            LocalCurveRefineSaturation = 100,
            MainCurve = { "0,0", "64,48", "255,255" },
            LocalPointColors = {
                "3.000000, 0.500000, 0.500000, 0.250000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333,"
                    .. " 0.666667, 1.000000, 0.000000, 0.320000, 0.680000, 1.000000, 0.005357, 0.555357, 0.915357, 1.000000",
            },
            LocalColorVariance = { "0.300000" },
        }),
        Store.correction(
            "Sky",
            { Store.linearComponent({ MaskID = "C2T1" }) },
            { CorrectionID = "m-2", LocalExposure2012 = -0.25 }
        ),
    }
end

local function nativeCopy(source, id)
    local copy = {
        What = "Correction",
        CorrectionID = id,
        CorrectionSyncID = "CS-" .. id,
        CorrectionName = source.CorrectionName .. " Inverted",
        CorrectionActive = true,
        CorrectionAmount = 1,
        CorrectionReferenceX = 0.5,
        CorrectionReferenceY = 0.5,
        LocalExposure2012 = 0,
        LocalHue = 0,
        LocalCurveRefineSaturation = 100,
        CorrectionMasks = Store.clone(source.CorrectionMasks),
    }
    for index, component in ipairs(copy.CorrectionMasks) do
        component.MaskID = id .. "T" .. index
        component.MaskSyncID = "S" .. id .. "T" .. index
        if index == 1 then component.MaskInverted = not component.MaskInverted end
    end
    return copy
end

local function copySetup(opts)
    opts = opts or {}
    local photo = helper.fakePhoto({ id = "1", path = "/1.jpg" })
    local store =
        Store.attach(photo, { entries = opts.entries or sourceEntries(), transformWrite = opts.transformWrite })
    local virtualCopy = helper.fakePhoto({ id = "2", path = "/1.jpg" })
    local active, listsAfterCopy, switched, completeReadEnding = photo, 0, false, false
    local catalog = helper.fakeCatalog({ photos = { photo, virtualCopy } })
    Store.trackGates(store, catalog)
    local module, selectedTool, selected = "library", opts.tool or "loupe", "m-2"
    local calls = { duplicate = {}, deleted = {}, modules = {}, tools = {} }
    local unsaved, readsUntilSaved = nil, opts.copySavedAfterReads or 0
    local listedOnly, duplicated, unlisted = {}, false, false
    local getDevelopSettings = photo.getDevelopSettings
    photo.getDevelopSettings = function(self)
        if opts.savedUnreadableAfterLists and listsAfterCopy == opts.savedUnreadableAfterLists then return nil end
        if listsAfterCopy == opts.switchAfterLists and not switched then
            active, switched = virtualCopy, true
        end
        if opts.switchAtDeletion and listsAfterCopy == 2 and not switched then completeReadEnding = true end
        if opts.switchAfterValues and store.attempts > 0 then active = virtualCopy end
        if unsaved then
            if readsUntilSaved <= 0 then
                store.entries[#store.entries + 1] = unsaved
                unsaved = nil
            end
            readsUntilSaved = readsUntilSaved - 1
        end
        return getDevelopSettings(self)
    end
    local controller = {
        getAllMasks = function()
            if module ~= "develop" then error("Develop module is not active") end
            if opts.switchDuringLastRead and store.attempts > 0 then active = virtualCopy end
            if active == virtualCopy then
                local shown = Store.clone(store.entries)
                if opts.otherMask then shown[3] = nativeCopy(store.entries[2], opts.otherMask) end
                return Store.maskListOf(shown)
            end
            if duplicated then listsAfterCopy = listsAfterCopy + 1 end
            local valuesFailed = opts.changesAfterValues and store.attempts > 0
            if
                duplicated and listsAfterCopy == opts.userMaskAtList
                or valuesFailed and opts.changesAfterValues == "user mask" and #store.entries == 3
            then
                store.entries[#store.entries + 1] = nativeCopy(store.entries[2], "user-mask")
            end
            local hidden = {
                ["m-1"] = duplicated and opts.sourceUnlistedAfterCopy,
                ["copy-1"] = unlisted or valuesFailed and opts.changesAfterValues == "copy replaced",
            }
            if duplicated and opts.hides then hidden[opts.hides(listsAfterCopy) or ""] = true end
            local listed = {}
            for _, entry in ipairs(store.entries) do
                if not hidden[entry.CorrectionID] then listed[#listed + 1] = entry end
            end
            if unsaved and not hidden["copy-1"] then listed[#listed + 1] = unsaved end
            if
                valuesFailed and opts.changesAfterValues == "copy replaced"
                or duplicated and opts.unsavedMaskUntilList and listsAfterCopy <= opts.unsavedMaskUntilList
            then
                listed[#listed + 1] = nativeCopy(store.entries[2], "user-mask")
            end
            for _, entry in ipairs(listedOnly) do
                listed[#listed + 1] = entry
            end
            return Store.maskListOf(listed)
        end,
        getSelectedMask = function() return selected end,
        selectMask = function(id) selected = id end,
        getSelectedTool = function() return selectedTool end,
        selectTool = function(name)
            selectedTool = name
            calls.tools[#calls.tools + 1] = name
        end,
        selectMaskTool = function() end,
        goToMasking = function() selectedTool = "masking" end,
        invertMask = function() return true end,
        deleteMask = function(id)
            calls.deleted[#calls.deleted + 1] = id
            if opts.deleteError then error(opts.deleteError, 0) end
            if opts.deleteIgnored then return end
            if opts.deleteOnlyUnlists then
                unlisted = true
                return
            end
            if unsaved and unsaved.CorrectionID == id then unsaved = nil end
            for index = #store.entries, 1, -1 do
                if store.entries[index].CorrectionID == id then table.remove(store.entries, index) end
            end
        end,
        duplicateAndInvertMask = function(id)
            calls.duplicate[#calls.duplicate + 1] = id
            if opts.switchAfterDuplicate then active = virtualCopy end
            if opts.duplicateReturns ~= nil then return opts.duplicateReturns end
            if opts.duplicateIgnored then return true end
            for _, entry in ipairs(store.entries) do
                if entry.CorrectionID == id then
                    unsaved = nativeCopy(entry, "copy-1")
                    if opts.twoCopies then listedOnly[1] = nativeCopy(entry, "copy-2") end
                    if opts.damageSource then entry.CorrectionMasks[1].MaskInverted = true end
                end
            end
            if opts.neverSaved then readsUntilSaved = math.huge end
            duplicated = true
            selected = "copy-1"
            return true
        end,
    }
    local recordSelection = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, selectedPhoto, selection)
        recordSelection(self, selectedPhoto, selection)
        active = selectedPhoto
    end
    catalog.getTargetPhoto = function()
        local target = active
        if opts.photoReturns and switched then active = photo end
        if completeReadEnding then
            active, switched, completeReadEnding = virtualCopy, true, false
        end
        return target
    end
    catalog.getTargetPhotos = function() return { active } end
    catalog.kAllPhotos = "all photographs"
    catalog.getActiveSources = function() return { "folder" } end
    catalog.setActiveSources = function() end
    helper.admitMaskWrites({ refuse = "Mask geometry writes are not certified." })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(name)
                module = name
                calls.modules[#calls.modules + 1] = name
            end,
        },
        LrDevelopController = controller,
        LrSelection = { selectNone = function() end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
    })
    for _, name in ipairs({ "HandlerMaskInvert", "DevelopSession", "MaskSelection", "MaskValues", "GuardedMaskWrite" }) do
        package.loaded[name] = nil
    end
    calls.selected = function() return selected end
    calls.tool = function() return selectedTool end
    return require "HandlerMaskInvert", store, calls
end

describe("HandlerMaskInvert.invertMask as a copy", function()
    it(
        "writes every value of the source onto Lightroom's inverted copy by id and leaves the source as it was",
        function()
            local Handler, store, calls = copySetup()
            local source = Store.clone(store.entries[1])

            local r = Handler.invertMask(args({ mode = "copy" }))

            assert.are.equal("copy", r.mode)
            assert.are.equal("m-1", r.source_mask_id)
            assert.are.equal("copy-1", r.mask_id)
            assert.is_nil(r.not_copied)
            assert.are.same(
                { id = "copy-1", name = "Subject Inverted", tools = { { id = "copy-1T1", inverted = true } } },
                r.mask
            )
            assert.are.same({ "m-1" }, calls.duplicate)
            local copy = store.entries[3]
            assert.are.equal("copy-1", copy.CorrectionID)
            assert.are.equal("CS-copy-1", copy.CorrectionSyncID)
            assert.are.equal("Subject Inverted", copy.CorrectionName)
            assert.is_true(copy.CorrectionMasks[1].MaskInverted)
            assert.are.equal("copy-1T1", copy.CorrectionMasks[1].MaskID)
            assert.are.same({ 0.5, 0.5 }, { copy.CorrectionReferenceX, copy.CorrectionReferenceY })
            for _, key in ipairs({
                "CorrectionAmount",
                "LocalExposure2012",
                "LocalHue",
                "MainCurve",
                "LocalPointColors",
                "LocalColorVariance",
                "LocalCurveRefineSaturation",
            }) do
                assert.are.same(source[key], copy[key])
            end
            assert.are.same(source, store.entries[1])
            assert.are.equal(1, store.attempts)
        end
    )

    it("removes a value the copy holds that the source does not", function()
        local entries = sourceEntries()
        entries[1].LocalHue = nil
        local Handler, store = copySetup({ entries = entries })

        Handler.invertMask(args({ mode = "copy" }))

        assert.is_nil(store.entries[3].LocalHue)
    end)

    it("waits until the copy is in the saved settings before writing to it", function()
        local Handler, store = copySetup({ copySavedAfterReads = 3 })

        local r = Handler.invertMask(args({ mode = "copy" }))

        assert.are.equal("copy-1", r.mask_id)
        assert.are.equal(0.3125, store.entries[3].LocalExposure2012)
    end)

    it("puts back the tool and the selected mask after a copy made from the loupe", function()
        local Handler, _, calls = copySetup({ tool = "loupe" })

        Handler.invertMask(args({ mode = "copy" }))

        assert.are.equal("loupe", calls.tool())
        assert.are.equal("m-2", calls.selected())
    end)

    for _, case in ipairs({
        {
            what = "Lightroom refuses the duplication",
            opts = { duplicateReturns = false },
            text = "Lightroom refused duplicateAndInvertMask on mask m-1",
        },
        {
            what = "no new mask appears",
            opts = { duplicateIgnored = true },
            text = "did not create an inverted copy of mask m-1",
        },
    }) do
        it("answers unknown when " .. case.what, function()
            local Handler, store = copySetup(case.opts)

            local class, message = helper.outcomeOf(
                function(context) Handler.invertMask(args({ mode = "copy" }), context) end
            )

            assert.are.equal("unknown", class)

            assert.matches(case.text, message, 1, true)
            assert.are.equal(0, store.attempts)
        end)
    end

    it("returns the copy and warns when Lightroom changed the source while copying", function()
        local Handler = copySetup({ damageSource = true })
        local context = helper.requestContext()

        local r = Handler.invertMask(args({ mode = "copy" }), context)

        assert.are.equal("copy-1", r.mask_id)
        assert.are.equal(1, #context.warnings)
        assert.truthy(context.warnings[1]:find("changed the source mask m-1", 1, true))
    end)

    local function keptNothing(stored, writeNumber)
        stored[#stored].LocalTexture = 0.5 * writeNumber
        return stored
    end

    local function droppedExposure(stored, writeNumber)
        if writeNumber == 1 then stored[3].LocalExposure2012 = 0 end
        return stored
    end

    local CONTROLLER_WRITES = "written before this stopped: duplicateAndInvertMask, deleteMask"

    for _, case in ipairs({
        {
            what = "the copy never reaches the saved settings and Develop no longer lists it",
            opts = { neverSaved = true },
            texts = {
                "Lightroom did not save the inverted copy copy-1",
                "the copy was removed: read the masks with list_masks",
                CONTROLLER_WRITES,
            },
            deleted = { "copy-1" },
            entries = 2,
        },
        {
            what = "Lightroom does not keep the copied values and Develop no longer lists the copy",
            opts = { transformWrite = droppedExposure },
            texts = { "the copy was removed: read the masks with list_masks", CONTROLLER_WRITES },
            deleted = { "copy-1" },
            entries = 2,
        },
        {
            what = "the restore after a failed copy is not confirmed",
            opts = { transformWrite = keptNothing },
            texts = { "could not be confirmed restored", "the copy was removed: read the masks with list_masks" },
            deleted = { "copy-1" },
        },
        {
            what = "Lightroom still lists the copy after deleting it",
            opts = { neverSaved = true, deleteIgnored = true },
            texts = { "Lightroom did not save the inverted copy copy-1", "copy-1" },
            deleted = { "copy-1" },
        },
        {
            what = "the copy fails after Lightroom changed the source",
            opts = { neverSaved = true, damageSource = true },
            texts = { "the copy was removed, but Lightroom changed the source mask m-1" },
            deleted = { "copy-1" },
        },
        {
            what = "Lightroom made two new masks",
            opts = { twoCopies = true },
            texts = { "Lightroom created 2 new masks on photo 1 while copying mask m-1; cannot tell which is the copy" },
            deleted = {},
        },
    }) do
        it("answers unknown when " .. case.what, function()
            local Handler, store, calls = copySetup(case.opts)

            local class, message = helper.outcomeOf(
                function(context) Handler.invertMask(args({ mode = "copy" }), context) end
            )

            assert.are.equal("unknown", class)

            for _, text in ipairs(case.texts) do
                assert.matches(text, message, 1, true)
            end
            assert.are.same(case.deleted, calls.deleted)
            if case.entries then assert.are.equal(case.entries, #store.entries) end
        end)
    end

    it(
        "leftover_delete_refuses_after_photo_switch: deletes nothing while a virtual copy with the same masks is"
            .. " active",
        function()
            local Handler, _, calls = copySetup({ neverSaved = true, switchAtDeletion = true })

            local class, message = helper.outcomeOf(
                function(context) Handler.invertMask(args({ mode = "copy" }), context) end
            )

            assert.are.same({}, calls.deleted)
            assert.are.equal("unknown", class)
            assert.matches("copy-1", message, 1, true)
            assert.matches("the copy may still be on the photo", message, 1, true)
            assert.matches("written before this stopped: duplicateAndInvertMask", message, 1, true)
            assert.is_nil(message:find("was removed", 1, true), message)
        end
    )

    it("confirms_only_on_its_own_photo: the new copy is never read from another photo", function()
        local Handler, store, calls =
            copySetup({ duplicateIgnored = true, switchAfterDuplicate = true, otherMask = "other-1" })
        local context = helper.requestContext()

        local class, message = helper.outcomeOf(
            function() return Handler.invertMask(args({ mode = "copy" }), context) end,
            context
        )

        assert.are.equal("unknown", class)
        assert.truthy(message:find("another photo became active", 1, true), message)
        assert.is_nil(message:find("other-1", 1, true), message)
        assert.are.same({ "duplicateAndInvertMask" }, context.ledger:live())
        assert.are.equal(0, store.attempts)
        assert.are.same({}, calls.deleted)
    end)

    for _, case in ipairs({
        { when = "before it", opts = { switchAfterValues = true } },
        { when = "during it", opts = { switchDuringLastRead = true } },
    }) do
        it("switch_at_the_last_read_still_answers_done: without `mask` when the photo changes " .. case.when, function()
            case.opts.otherMask = "copy-1"
            local Handler, store, calls = copySetup(case.opts)

            local class, answer = helper.outcomeOf(
                function(context) return Handler.invertMask(args({ mode = "copy" }), context) end
            )

            assert.are.equal("answered", class, answer)
            assert.are.equal("copy-1", answer.data.mask_id)
            assert.are.equal("m-1", answer.data.source_mask_id)
            assert.is_nil(answer.data.mask)
            assert.is_nil(answer.unknown)
            assert.are.equal(1, store.attempts)
            assert.are.same({}, calls.deleted)
        end)
    end

    local function copyOutcome(opts)
        local Handler, store, calls = copySetup(opts)
        local context = helper.requestContext()
        local class, answer = helper.outcomeOf(
            function() return Handler.invertMask(args({ mode = "copy" }), context) end,
            context
        )
        return class, answer, store, calls, context
    end

    for _, case in ipairs({
        {
            when = "deletes the copy when it is the only new mask",
            opts = { neverSaved = true },
            deleted = { "copy-1" },
            removed = true,
        },
        {
            when = "deletes nothing when the user added a mask after the values step failed",
            opts = { transformWrite = droppedExposure, changesAfterValues = "user mask" },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "deletes nothing when the list omits the saved copy and shows another new mask",
            opts = { transformWrite = droppedExposure, changesAfterValues = "copy replaced" },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "does not call the copy removed while another new mask is listed",
            opts = { neverSaved = true, userMaskAtList = 3 },
            deleted = { "copy-1" },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "does not call the copy removed while it is still saved",
            opts = { transformWrite = droppedExposure, deleteOnlyUnlists = true },
            deleted = { "copy-1" },
        },
        {
            when = "deletes nothing when the saved copy is never listed and another new mask hides it from the count",
            opts = { hides = function() return "copy-1" end, unsavedMaskUntilList = math.huge },
            names = { "user-mask" },
        },
        {
            when = "waits for an unsaved copy to be listed before it deletes it",
            opts = {
                neverSaved = true,
                hides = function(list) return list == 2 and "copy-1" or nil end,
            },
            deleted = { "copy-1" },
            removed = true,
        },
        {
            when = "deletes nothing while the list lacks an earlier mask, even when its count matches",
            opts = { neverSaved = true, sourceUnlistedAfterCopy = true },
        },
        {
            when = "stops on a switch at its first read",
            opts = { neverSaved = true, switchAfterLists = 1 },
            states = "another photo became active",
        },
        {
            when = "stops on a switch at its first read, even once the photo is back",
            opts = { neverSaved = true, switchAfterLists = 1, photoReturns = true },
            states = "another photo became active",
        },
        {
            when = "stops on a switch at the deletion",
            opts = { neverSaved = true, switchAtDeletion = true },
            states = "another photo became active before deleteMask",
        },
        {
            when = "stops on a switch at the deletion, even once the photo is back",
            opts = { neverSaved = true, switchAtDeletion = true, photoReturns = true },
            states = "another photo became active before deleteMask",
        },
    }) do
        it("cleanup_deletes_only_its_own_copy: " .. case.when, function()
            local class, message, _, calls = copyOutcome(case.opts)

            assert.are.same(case.deleted or {}, calls.deleted)
            assert.are.equal("unknown", class)
            assert.are.equal(case.removed == true, message:find("the copy was removed", 1, true) ~= nil, message)
            assert.are.equal(case.removed ~= true, message:find("may still be on the photo", 1, true) ~= nil, message)
            for _, id in ipairs(case.names or { "copy-1" }) do
                assert.truthy(message:find(id, 1, true), message)
            end
            assert.truthy(message:find("list_masks", 1, true), message)
            assert.truthy(message:find(case.states or "could not be copied", 1, true), message)
        end)
    end

    for _, case in ipairs({
        {
            when = "Lightroom still lists the copy",
            opts = { neverSaved = true },
            states = "Lightroom still lists new masks: copy-1",
        },
        {
            when = "the mask list stays incomplete",
            opts = {
                neverSaved = true,
                hides = function(list) return list > 2 and "m-2" or nil end,
            },
            states = "Lightroom's mask list could not be read",
        },
    }) do
        it("cleanup_keeps_the_deletion_error: names it when " .. case.when, function()
            case.opts.deleteError = "mask is locked"
            local class, message, _, calls = copyOutcome(case.opts)

            assert.are.same({ "copy-1" }, calls.deleted)
            assert.are.equal("unknown", class)
            for _, text in ipairs({ case.states, "mask is locked", "may still be on the photo" }) do
                assert.truthy(message:find(text, 1, true), message)
            end
        end)
    end

    it("keeps the original failure and the copy's id when a read in the cleanup raises", function()
        local class, message, _, calls = copyOutcome({ neverSaved = true, savedUnreadableAfterLists = 2 })

        assert.are.same({}, calls.deleted)
        assert.are.equal("unknown", class)
        for _, text in ipairs({
            "could not be copied",
            "Lightroom did not save the inverted copy",
            "Lightroom returned no saved settings",
            "copy-1",
            "list_masks",
        }) do
            assert.truthy(message:find(text, 1, true), message)
        end
    end)

    for _, case in ipairs({
        {
            when = "the first list shows only a mask the user added",
            opts = { userMaskAtList = 1, hides = function(list) return list == 1 and "copy-1" or nil end },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "only an incomplete list shows the copy next to a mask the user added",
            opts = {
                neverSaved = true,
                userMaskAtList = 1,
                hides = function(list) return list == 2 and "m-2" or "copy-1" end,
                transformWrite = droppedExposure,
            },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "another photo becomes active while the saved masks are read",
            opts = { switchAfterLists = 2 },
            names = { "copy-1" },
        },
        {
            when = "the first list shows two new masks, even when only one is left later",
            opts = { unsavedMaskUntilList = 1 },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "the user adds a mask before the values step",
            opts = { userMaskAtList = 2 },
            names = { "copy-1", "user-mask" },
        },
        {
            when = "another photo is active before the values step and the photo is back afterwards",
            opts = { switchAfterLists = 1, photoReturns = true },
            names = { "copy-1" },
        },
        {
            when = "Lightroom no longer lists the source",
            opts = { sourceUnlistedAfterCopy = true },
            names = { "copy-1" },
            warning = "no longer lists the source mask m-1",
        },
    }) do
        it("copy_is_the_only_new_mask: writes and deletes nothing when " .. case.when, function()
            local class, message, store, calls, context = copyOutcome(case.opts)

            assert.are.equal(0, store.attempts)
            assert.are.same({}, calls.deleted)
            assert.are.equal("unknown", class)
            for _, id in ipairs(case.names) do
                assert.truthy(message:find(id, 1, true), message)
            end
            assert.truthy(message:find("may still be on the photo", 1, true), message)
            assert.truthy(message:find("list_masks", 1, true), message)
            assert.are.same({ "duplicateAndInvertMask" }, context.ledger:live())
            if case.warning then assert.truthy(context.warnings[1]:find(case.warning, 1, true), context.warnings[1]) end
        end)
    end

    it("copy_is_the_only_new_mask: waits for the saved copy to be listed, then writes its values", function()
        local class, answer, store = copyOutcome({
            hides = function(list) return list == 2 and "copy-1" or nil end,
        })

        assert.are.equal("answered", class, answer)
        assert.are.equal("copy-1", answer.data.mask_id)
        assert.are.equal(1, store.attempts)
    end)

    it("refuses a source that is not in the saved settings without duplicating anything", function()
        local Handler, _, calls = copySetup()

        local refusal = helper.failedOf(function() Handler.invertMask(args({ mode = "copy", mask_id = "m-9" })) end)

        assert.matches("Mask m-9 is not in the saved settings of photo 1", refusal, 1, true)
        assert.are.same({}, calls.duplicate)
    end)
end)

describe("HandlerMaskInvert.invertMask arguments", function()
    it("accepts a numeric photo id and a file path", function()
        local Handler = setup({ photos = { { id = "7", masks = subjectMasks() } } })

        assert.are.equal("7", Handler.invertMask(args({ photo_ids = { 7 } })).photo_id)
        assert.are.equal("7", Handler.invertMask(args({ photo_ids = { "/7.jpg" }, mask_id = "m-2" })).photo_id)
    end)

    it("names the photo id when the photo is unknown and never touches Develop", function()
        local Handler, calls = setup({ photos = { { id = "1" } } })

        assert.are.equal("404", helper.notFoundOf(function() Handler.invertMask(args({ photo_ids = { "404" } })) end))
        assert.are.equal(0, #calls.modules)
    end)

    it("never opens a catalog gate", function()
        local Handler, _, _, catalog = setup({ photos = { { id = "1", masks = subjectMasks() } } })

        Handler.invertMask(args())

        assert.are.equal(0, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)
end)
