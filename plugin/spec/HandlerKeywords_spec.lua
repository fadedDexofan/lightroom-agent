local helper = require "spec_helper"

-- tasks.pcallCount counts LrTasks.pcall calls: the plain pcall cannot yield,
-- so a write gate inside it fails in Lightroom.
local tasks = { pcallCount = 0 }

local function setup(keywords, opts)
    local catalog =
        helper.fakeCatalog({ keywords = keywords or {}, writeAccessAborts = opts and opts.writeAccessAborts })
    tasks.pcallCount = 0
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrTasks = {
            pcall = function(fn, ...)
                tasks.pcallCount = tasks.pcallCount + 1
                return pcall(fn, ...)
            end,
        },
    })
    package.loaded["catalog/HandlerKeywords"] = nil
    return catalog, require "catalog/HandlerKeywords"
end

-- zebra
-- Places > Europe > Paris, Europe > Berlin, Places > asia
local function tree()
    local zebra = helper.fakeKeyword("zebra", { synonyms = { "stripy horse" }, includeOnExport = false })
    local places = helper.fakeKeyword("Places")
    local europe = helper.fakeKeyword("Europe", { parent = places })
    helper.fakeKeyword("Paris", { parent = europe })
    helper.fakeKeyword("Berlin", { parent = europe })
    helper.fakeKeyword("asia", { parent = places })
    return { zebra, places }
end

local function paths(result)
    local out = {}
    for _, kw in ipairs(result.keywords) do
        table.insert(out, kw.path)
    end
    return out
end

describe("HandlerKeywords.listKeywords", function()
    it("lists the whole hierarchy as full paths, parents first, in name order", function()
        local _, Handler = setup(tree())

        local r = Handler.listKeywords({})

        assert.are.equal(6, r.count)
        assert.is_false(r.has_more)
        assert.are.same({
            "Places",
            "Places|asia",
            "Places|Europe",
            "Places|Europe|Berlin",
            "Places|Europe|Paris",
            "zebra",
        }, paths(r))
    end)

    it("returns name, synonyms and include_on_export for each keyword", function()
        local _, Handler = setup(tree())

        local r = Handler.listKeywords({})

        local zebra = r.keywords[6]
        assert.are.equal("zebra", zebra.name)
        assert.are.same({ "stripy horse" }, zebra.synonyms)
        assert.is_false(zebra.include_on_export)
        assert.is_true(r.keywords[1].include_on_export)
        assert.are.same({}, r.keywords[1].synonyms)
    end)

    for _, case in ipairs(helper.pageCases()) do
        it("pages_by_limit_and_offset: " .. case.name, function()
            local keywords = {}
            for i = 1, 150 do
                keywords[i] = helper.fakeKeyword(string.format("k%03d", i))
            end
            local _, Handler = setup(keywords)

            assert.are.same(
                case.page,
                helper.pageOf(
                    Handler.listKeywords(case.args),
                    "keywords",
                    function(kw) return tonumber(kw.path:sub(2)) end
                )
            )
        end)
    end

    it("lists only the descendants of parent", function()
        local _, Handler = setup(tree())

        local r = Handler.listKeywords({ parent = "Places|Europe" })

        assert.are.equal(2, r.count)
        assert.are.same({ "Places|Europe|Berlin", "Places|Europe|Paris" }, paths(r))
    end)

    it("filters by query on name or synonym, ignoring case", function()
        local _, Handler = setup(tree())

        local byName = Handler.listKeywords({ query = "EUR" })
        assert.are.equal(1, byName.count)
        assert.are.same({ "Places|Europe" }, paths(byName))

        local bySynonym = Handler.listKeywords({ query = "stripy" })
        assert.are.same({ "zebra" }, paths(bySynonym))

        local scoped = Handler.listKeywords({ query = "a", parent = "Places|Europe" })
        assert.are.same({ "Places|Europe|Paris" }, paths(scoped))
    end)

    it("treats query as plain text, not a Lua pattern", function()
        local _, Handler = setup({ helper.fakeKeyword("50% grey"), helper.fakeKeyword("grey") })

        local r = Handler.listKeywords({ query = "0%" })

        assert.are.same({ "50% grey" }, paths(r))
    end)

    it("returns bare path strings with paths_only", function()
        local _, Handler = setup(tree())

        local r = Handler.listKeywords({ paths_only = true, limit = 3 })

        assert.are.equal(6, r.count)
        assert.is_true(r.has_more)
        assert.are.same({ "Places", "Places|asia", "Places|Europe" }, r.keywords)
    end)

    it("resolves parent ignoring case", function()
        local _, Handler = setup(tree())

        local r = Handler.listKeywords({ parent = "places|EUROPE" })

        assert.are.same({ "Places|Europe|Berlin", "Places|Europe|Paris" }, paths(r))
    end)

    it("folds query case with LrStringUtils.lower, not string.lower", function()
        local catalog = helper.fakeCatalog({ keywords = { helper.fakeKeyword("Zürich"), helper.fakeKeyword("Bern") } })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
            LrTasks = { pcall = pcall },
            -- Stand-in for Lightroom's Unicode-aware lower.
            LrStringUtils = { lower = function(s) return (s:lower():gsub("Ü", "ü")) end },
        })
        package.loaded["catalog/HandlerKeywords"] = nil
        package.loaded["catalog/KeywordTree"] = nil
        local Handler = require "catalog/HandlerKeywords"

        local r = Handler.listKeywords({ query = "ZÜRICH" })

        package.loaded["catalog/KeywordTree"] = nil
        assert.are.same({ "Zürich" }, paths(r))
    end)

    it("refuses an unknown parent as rename_keyword refuses an unknown keyword", function()
        local _, Handler = setup(tree())

        assert.are.equal(
            "Keyword not found: Places|Africa",
            helper.failedOf(function() Handler.listKeywords({ parent = "Places|Africa" }) end)
        )
    end)

    it("never calls into the SDK from inside table.sort", function()
        -- LrKeyword methods yield inside Lightroom, and a yield from a
        -- table.sort comparator raises "Yielding is not allowed within a C or
        -- metamethod call" there. Record any SDK call made while a sort is
        -- running. (Not modelled with coroutines: Lua 5.1 cannot yield across
        -- the pcall in the fake catalog's access gates.)
        local insideSort = false
        local calledInsideSort = {}
        local function watch(keyword)
            for _, method in ipairs({ "getName", "getParent", "getChildren", "getSynonyms", "getAttributes" }) do
                local original = keyword[method]
                keyword[method] = function(...)
                    if insideSort then table.insert(calledInsideSort, method) end
                    return original(...)
                end
            end
            for _, child in ipairs(keyword:getChildren()) do
                watch(child)
            end
        end
        local keywords = tree()
        for _, keyword in ipairs(keywords) do
            watch(keyword)
        end
        local _, Handler = setup(keywords)

        local realSort = table.sort
        table.sort = function(...)
            insideSort = true
            local ok, err = pcall(realSort, ...)
            insideSort = false
            if not ok then error(err, 0) end
        end
        local ok, result = pcall(Handler.listKeywords, {})
        table.sort = realSort

        assert.is_true(ok, tostring(result))
        assert.are.equal(6, result.count)
        assert.are.same({}, calledInsideSort)
    end)

    it("handles an empty catalog and missing args", function()
        local _, Handler = setup({})

        local r = Handler.listKeywords({})

        assert.are.equal(0, r.count)
        assert.are.same({}, r.keywords)
        assert.is_false(r.has_more)
    end)
end)

describe("HandlerKeywords.renameKeyword", function()
    it("renames a keyword found by its unique name and reports its photos", function()
        local person = helper.fakeKeyword("person", { photos = { {}, {}, {} } })
        local places = helper.fakeKeyword("Places")
        local _, Handler = setup({ person, places })

        local r = Handler.renameKeyword({ keyword = "person", new_name = "people" })

        assert.are.equal("person", r.old_path)
        assert.are.equal("people", r.new_path)
        assert.are.equal(3, r.photo_count)
        assert.is_nil(r.message)
        assert.are.equal("people", person:getName())
    end)

    it("renames a nested keyword by path and keeps it under its parent", function()
        local places = helper.fakeKeyword("Places")
        local usa = helper.fakeKeyword("USA", { parent = places })
        local kc = helper.fakeKeyword("KC", { parent = usa })
        local _, Handler = setup({ places })

        local r = Handler.renameKeyword({ keyword = "Places|USA|KC", new_name = "  Kansas City " })

        assert.are.equal("Places|USA|KC", r.old_path)
        assert.are.equal("Places|USA|Kansas City", r.new_path)
        assert.are.equal("Kansas City", kc:getName())
        assert.are.equal(usa, kc:getParent())
    end)

    it("changes only the case through a temporary name, in two transactions", function()
        local callie = helper.fakeKeyword("callie")
        local catalog, Handler = setup({ callie })

        local r = Handler.renameKeyword({ keyword = "callie", new_name = "Callie" })

        assert.are.equal("Callie", r.new_path)
        assert.are.equal("Callie", callie:getName())
        assert.are.equal(2, catalog.getWriteAccessCount())
        assert.are.equal(1, tasks.pcallCount)
    end)

    it(
        "answers unknown, naming the temporary name it left behind, when the catalog stays busy for the second step",
        function()
            local callie = helper.fakeKeyword("callie")
            local gates = 0
            local _, Handler = setup({ callie }, {
                writeAccessAborts = function()
                    gates = gates + 1
                    return gates == 2
                end,
            })

            assert.are.same({
                "unknown",
                "Keyword 'callie' was left named 'Callie (renaming)' while changing its case: " .. helper.catalogBusy(
                    "Rename Keyword"
                ) .. "; written before this stopped: Rename Keyword",
            }, {
                helper.outcomeOf(
                    function(context) Handler.renameKeyword({ keyword = "callie", new_name = "Callie" }, context) end
                ),
            })
            assert.are.equal("Callie (renaming)", callie:getName())
        end
    )

    it("reports a sibling collision during the final case-only rename", function()
        local callie = helper.fakeKeyword("callie")
        local siblings = { callie }
        local catalog, Handler = setup(siblings)
        local realWrite = catalog.withWriteAccessDo
        local calls = 0
        catalog.withWriteAccessDo = function(self, name, fn, ...)
            calls = calls + 1
            if calls == 2 then table.insert(siblings, helper.fakeKeyword("Callie")) end
            return realWrite(self, name, fn, ...)
        end
        local realSetAttributes = callie.setAttributes
        callie.setAttributes = function(self, attributes)
            for _, sibling in ipairs(siblings) do
                if sibling ~= self and sibling:getName():lower() == attributes.keywordName:lower() then return false end
            end
            return realSetAttributes(self, attributes)
        end

        local class, message = helper.outcomeOf(
            function(context) Handler.renameKeyword({ keyword = "callie", new_name = "Callie" }, context) end
        )
        assert.are.equal("unknown", class)
        assert.matches("Keyword 'callie' was left named 'Callie (renaming)' while changing its case", message, 1, true)
        assert.are.equal("Callie (renaming)", callie:getName())
        assert.are.equal("Callie", siblings[2]:getName())
    end)

    it("reports a rename rejected by Lightroom before claiming success", function()
        local person = helper.fakeKeyword("person")
        local _, Handler = setup({ person })
        person.setAttributes = function() return false end

        assert.are.same({ "failed", "Lightroom refused to rename keyword 'person' to 'people'" }, {
            helper.outcomeOf(
                function(context) Handler.renameKeyword({ keyword = "person", new_name = "people" }, context) end
            ),
        })
        assert.are.equal("person", person:getName())
    end)

    it("picks a temporary name that no sibling has", function()
        local callie = helper.fakeKeyword("callie")
        local taken = helper.fakeKeyword("Callie (renaming)")
        local catalog, Handler = setup({ callie, taken })

        Handler.renameKeyword({ keyword = "callie", new_name = "Callie" })

        assert.are.equal("Callie", callie:getName())
        assert.are.equal("Callie (renaming)", taken:getName())
        assert.are.equal(2, catalog.getWriteAccessCount())
    end)

    it("renames in one transaction when the name really changes", function()
        local person = helper.fakeKeyword("person")
        local catalog, Handler = setup({ person })

        Handler.renameKeyword({ keyword = "person", new_name = "people" })

        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("refuses a rename to the name it already has", function()
        local callie = helper.fakeKeyword("Callie")
        local _, Handler = setup({ callie })

        assert.are.equal(
            "Keyword is already named 'Callie'",
            helper.failedOf(function() Handler.renameKeyword({ keyword = "Callie", new_name = "Callie" }) end)
        )
    end)

    it("rename_keyword_refuses_an_ambiguous_name_with_the_one_text: lists the paths that share the name", function()
        local europe = helper.fakeKeyword("Europe")
        local places = helper.fakeKeyword("Places")
        local nested = helper.fakeKeyword("Europe", { parent = places })
        local _, Handler = setup({ europe, places })

        assert.are.equal(
            "Keyword is ambiguous, give its path: Europe (Europe, Places|Europe)",
            helper.failedOf(function() Handler.renameKeyword({ keyword = "Europe", new_name = "EU" }) end)
        )
        assert.are.equal("Europe", europe:getName())
        assert.are.equal("Europe", nested:getName())
    end)

    it("refuses a name a sibling already has, ignoring case", function()
        local places = helper.fakeKeyword("Places")
        local europe = helper.fakeKeyword("Europe", { parent = places })
        local paris = helper.fakeKeyword("Paris", { parent = europe })
        helper.fakeKeyword("Berlin", { parent = europe })
        local _, Handler = setup({ places })

        assert.are.equal(
            "A keyword named 'Berlin' already exists at Places|Europe|Berlin; rename cannot merge keywords",
            helper.failedOf(
                function() Handler.renameKeyword({ keyword = "Places|Europe|Paris", new_name = "berlin" }) end
            )
        )
        assert.are.equal("Paris", paris:getName())
    end)

    it("allows a name used elsewhere in the hierarchy", function()
        local zebra = helper.fakeKeyword("zebra")
        local places = helper.fakeKeyword("Places")
        local paris = helper.fakeKeyword("Paris", { parent = places })
        local _, Handler = setup({ zebra, places })

        Handler.renameKeyword({ keyword = "Places|Paris", new_name = "zebra" })

        assert.are.equal("zebra", paris:getName())
        assert.are.equal("zebra", zebra:getName())
    end)

    it("reports a keyword or path that does not exist", function()
        local _, Handler = setup(tree())

        assert.are.equal(
            "Keyword not found: nope",
            helper.failedOf(function() Handler.renameKeyword({ keyword = "nope", new_name = "x" }) end)
        )
        assert.are.equal(
            "Keyword not found: Places|Nope",
            helper.failedOf(function() Handler.renameKeyword({ keyword = "Places|Nope", new_name = "x" }) end)
        )
    end)
end)

describe("HandlerKeywords.setKeywordSynonyms", function()
    local function paris()
        local places = helper.fakeKeyword("Places")
        local europe = helper.fakeKeyword("Europe", { parent = places })
        local keyword = helper.fakeKeyword("Paris", {
            parent = europe,
            synonyms = { "Paree", "Lutetia" },
            includeOnExport = false,
            photos = { {}, {} },
        })
        helper.fakeKeyword("Marais", { parent = keyword })
        return places, keyword
    end

    local function recordWrites(keyword)
        local writes = {}
        local setAttributes = keyword.setAttributes
        keyword.setAttributes = function(self, attributes)
            writes[#writes + 1] = attributes
            return setAttributes(self, attributes)
        end
        return writes
    end

    it("set_keyword_synonyms_adds_and_removes_synonyms: by name or path, writing only synonyms", function()
        for _, named in ipairs({ "Paris", "places|EUROPE|paris" }) do
            local places, keyword = paris()
            local writes = recordWrites(keyword)
            local _, Handler = setup({ places })

            local class, result = helper.outcomeOf(
                function(context)
                    return Handler.setKeywordSynonyms(
                        { keyword = named, add = { "City of Light" }, remove = { "paree" } },
                        context
                    )
                end
            )

            assert.are.same({
                "answered",
                { path = "Places|Europe|Paris", synonyms = { "Lutetia", "City of Light" } },
                nil,
            }, { class, result.data, result.warnings })
            assert.are.same({ { synonyms = { "Lutetia", "City of Light" } } }, writes)
            assert.are.same(
                { keywordName = "Paris", synonyms = { "Lutetia", "City of Light" }, includeOnExport = false },
                keyword:getAttributes()
            )
        end
    end)

    it("set_keyword_synonyms_refuses_an_ambiguous_keyword: with the one lookup's text, writing nothing", function()
        local europe = helper.fakeKeyword("Europe", { synonyms = { "EU" } })
        local places = helper.fakeKeyword("Places")
        local nested = helper.fakeKeyword("Europe", { parent = places, synonyms = { "EU" } })
        local writes = { recordWrites(europe), recordWrites(nested) }
        local _, Handler = setup({ europe, places })
        local function named(keyword)
            return function()
                Handler.setKeywordSynonyms({ keyword = keyword, add = { "Continent" } }, helper.requestContext())
            end
        end

        assert.are.same({
            "Keyword is ambiguous, give its path: Europe (Europe, Places|Europe)",
            "Keyword not found: Places|Asia",
            "Keyword not found: Asia",
        }, {
            helper.failedOf(named("Europe")),
            helper.failedOf(named("Places|Asia")),
            helper.failedOf(named("Asia")),
        })
        assert.are.same({ {}, {} }, writes)
    end)

    it("set_keyword_synonyms_names_skipped_entries_in_one_warning: an add it has, a remove it lacks", function()
        local places, keyword = paris()
        local _, Handler = setup({ places })

        local class, result = helper.outcomeOf(
            function(context)
                return Handler.setKeywordSynonyms({
                    keyword = "Paris",
                    add = { "lutetia", "Paname" },
                    remove = { "Ville Lumière", "Paree" },
                }, context)
            end
        )

        assert.are.equal("answered", class)
        assert.are.same({ "Lutetia", "Paname" }, result.data.synonyms)
        assert.are.equal(1, #result.warnings)
        assert.matches("lutetia", result.warnings[1], 1, true)
        assert.matches("Ville Lumière", result.warnings[1], 1, true)
        assert.is_nil(result.warnings[1]:find("Paname", 1, true))
        assert.is_nil(result.warnings[1]:find("Paree", 1, true))
        assert.are.same({ "Lutetia", "Paname" }, keyword:getSynonyms())
    end)

    it("set_keyword_synonyms_names_a_repeated_removal_as_skipped: the second finds nothing left", function()
        local places, keyword = paris()
        local _, Handler = setup({ places })

        local class, result = helper.outcomeOf(
            function(context)
                return Handler.setKeywordSynonyms({ keyword = "Paris", remove = { "Paree", "paree" } }, context)
            end
        )

        assert.are.same({ "answered", { "Lutetia" } }, { class, result.data.synonyms })
        assert.is_table(result.warnings)
        assert.are.equal(1, #result.warnings)
        assert.matches("not present 'paree'", result.warnings[1], 1, true)
        assert.are.same({ "Lutetia" }, keyword:getSynonyms())
    end)

    it("set_keyword_synonyms_names_a_case_variant_repeat_in_add: as repeated in this call", function()
        local places, keyword = paris()
        local _, Handler = setup({ places })

        local class, result = helper.outcomeOf(
            function(context)
                return Handler.setKeywordSynonyms({ keyword = "Paris", add = { "Paname", "PANAME" } }, context)
            end
        )

        assert.are.same({ "answered", { "Paree", "Lutetia", "Paname" } }, { class, result.data.synonyms })
        assert.are.equal(1, #result.warnings)
        assert.matches("repeated in this call 'PANAME'", result.warnings[1], 1, true)
        assert.is_nil(result.warnings[1]:find("already present", 1, true))
        assert.are.same({ "Paree", "Lutetia", "Paname" }, keyword:getSynonyms())
    end)

    it("set_keyword_synonyms_trims_each_entry: as rename_keyword trims new_name", function()
        local places, keyword = paris()
        local writes = recordWrites(keyword)
        local _, Handler = setup({ places })

        local class, result = helper.outcomeOf(
            function(context)
                return Handler.setKeywordSynonyms(
                    { keyword = "Paris", add = { "  Paname ", " lutetia\t" }, remove = { " paree " } },
                    context
                )
            end
        )

        assert.are.same({ "answered", { "Lutetia", "Paname" } }, { class, result.data.synonyms })
        assert.are.same({ { synonyms = { "Lutetia", "Paname" } } }, writes)
        assert.matches("already present 'lutetia'", result.warnings[1], 1, true)
    end)

    it("set_keyword_synonyms_refuses_a_synonym_both_added_and_removed: ignoring case, writing nothing", function()
        local places, keyword = paris()
        local writes = recordWrites(keyword)
        local _, Handler = setup({ places })

        local message = helper.failedOf(
            function()
                Handler.setKeywordSynonyms(
                    { keyword = "Paris", add = { "Paname" }, remove = { "PANAME" } },
                    helper.requestContext()
                )
            end
        )

        assert.matches("Paname", message, 1, true)
        assert.are.same({}, writes)
    end)

    it("set_keyword_synonyms_writes_nothing_when_the_list_stays: answering the list it has", function()
        local places, keyword = paris()
        local writes = recordWrites(keyword)
        local _, Handler = setup({ places })
        local context = helper.requestContext()

        local class, result = helper.outcomeOf(
            function(own) return Handler.setKeywordSynonyms({ keyword = "Paris", add = { "PAREE" } }, own) end,
            context
        )

        assert.are.same({ "answered", { "Paree", "Lutetia" } }, { class, result.data.synonyms })
        assert.are.same({}, writes)
        assert.are.same({}, context.ledger:live())
    end)

    it("set_keyword_synonyms_judges_the_read_back_ignoring_order: another list is unknown", function()
        local function storing(stored)
            local places, keyword = paris()
            local setAttributes = keyword.setAttributes
            keyword.setAttributes = function(self) return setAttributes(self, { synonyms = stored }) end
            local _, Handler = setup({ places })
            return function(context)
                return Handler.setKeywordSynonyms({ keyword = "Paris", add = { "Paname" } }, context)
            end
        end

        local class, result = helper.outcomeOf(storing({ "Paname", "Lutetia", "Paree" }))
        assert.are.same({ "answered", { "Paname", "Lutetia", "Paree" } }, { class, result.data.synonyms })

        assert.are.equal("unknown", (helper.outcomeOf(storing({ "Paree", "Lutetia" }))))
    end)
end)
