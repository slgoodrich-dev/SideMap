-- Loads the addon against a stubbed WoW API, reads its strip back the way the app does, and checks what it sends.
-- Run from the addon folder:  lua tests/harness.lua
-- lua tests/harness.lua --fixture prints one strip's colors, for SideMapApp's decoder test.
local failures = 0
local say = print -- the addon's own print is caught below, so results go out through this
local function check(name, got, want)
    local ok = got == want
    if not ok then failures = failures + 1 end
    say((ok and "PASS  " or "FAIL  ") .. name .. (ok and "" or ("  -> got " .. tostring(got) .. ", want " .. tostring(want))))
end

local SECRET = {} -- stands for a value the game hides from addons
local BYTES = 62
local world -- the client the addon is loaded in just now

-- A frame or texture. It keeps what the checks look at and takes the calls that only draw.
local Widget = {}
Widget.__index = Widget
for _, draws in ipairs({ "SetFrameStrata", "SetPoint", "SetSize", "SetSnapToPixelGrid", "SetTexelSnappingBias" }) do
    Widget[draws] = function() end
end
function Widget:CreateTexture()
    local tex = setmetatable({}, Widget)
    self.textures[#self.textures + 1] = tex
    return tex
end
function Widget:SetColorTexture(r, g, b)
    self.rgb = { math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5) }
end
function Widget:SetScale(scale) self.scale = scale end
function Widget:SetScript(script, fn) self.scripts[script] = fn end
function Widget:RegisterEvent(event) self.events[event] = true end
function Widget:SetShown(shown) self.shown = shown end
function Widget:IsShown() return self.shown end

-- A Questie world map pin, as QuestieMap:DrawWorldIcon leaves it. Icon 6 is a quest giver and 8 a turn-in; the
-- rest are objectives, number options.objective (1 by default) of their quest.
local pinCount = 0
local function QuestiePin(questId, map, x, y, icon, options)
    options = options or {}
    pinCount = pinCount + 1
    local name = "QuestieFrame" .. pinCount
    local data = { Id = questId, Icon = icon, StarterType = options.starter,
        QuestData = { name = options.title or ("Quest number " .. questId) } }
    if icon == 6 then
        data.Type = "available"
    elseif icon == 8 then
        data.Type = "complete"
    else
        data.Type, data.ObjectiveIndex = "monster", options.objective or 1
        data.ObjectiveData = options.objectiveData or { Description = "Thing", Collected = 0, Needed = 1 }
    end
    _G[name] = { data = data, x = x, y = y, UiMapID = map,
        miniMapIcon = options.minimap or false, hidden = options.hidden,
        texture = { r = options.r or 1, g = options.g or 1, b = options.b or 1 } }
    local frames = world.questie.questIdFrames
    frames[questId] = frames[questId] or {}
    frames[questId][name] = name
    return _G[name]
end

-- Loads the addon fresh into a client with these settings.
local function Load(client)
    world = client
    world.height = world.height or 2160
    world.said = {}
    world.onMap = world.onMap or {}
    world.objectives = world.objectives or {}
    world.titles = world.titles or {}
    world.children = world.children or {}
    local frame
    _G.CreateFrame = function()
        frame = setmetatable({ textures = {}, scripts = {}, events = {}, shown = true }, Widget)
        return frame
    end
    _G.GetPhysicalScreenSize = function() return 3840, world.height end
    _G.InCombatLockdown = function() return world.combat == true end
    _G.UnitIsDeadOrGhost = function() return world.dead == true or world.ghost == true end
    _G.UnitIsGhost = function() return world.ghost == true end
    _G.C_DeathInfo = { GetCorpseMapPosition = function(map)
        local at = world.corpse and world.corpse[map]
        if at then return { x = at[1], y = at[2] } end
    end }
    _G.IsInInstance = function() return world.instance == true end
    _G.C_Map = {
        GetBestMapForUnit = function() return world.map end,
        GetPlayerMapPosition = function()
            if world.x == nil then return nil end
            return { GetXY = function() return world.x, world.y end }
        end,
        GetMapChildrenInfo = function() return world.children end,
        HasUserWaypoint = function() return world.waypoint ~= nil end,
        GetUserWaypoint = function() return world.waypoint end,
        GetMapInfo = function(map) return { mapID = map, parentMapID = world.parents and world.parents[map] or 0 } end,
        GetMapInfoAtPosition = function(map) return world.zoneAt and world.zoneAt[map] and { mapID = world.zoneAt[map] } end,
    }
    _G.C_QuestLog = {
        GetQuestsOnMap = function(map) return world.onMap[map] or {} end,
        IsComplete = function(questId) return world.complete and world.complete[questId] or false end,
        GetQuestObjectives = function(questId) return world.objectives[questId] end,
        GetTitleForQuestID = function(questId) return world.titles[questId] end,
    }
    _G.QuestieLoader = nil
    if world.questie then
        _G.QuestieLoader = { ImportModule = function(_, name)
            if name == "QuestieMap" then return world.questie end
            if name == "QuestieQuest" then -- Questie's own check: a quest you don't track, when it hides those
                return { ShouldShowQuestNotes = function(_, id) return not (world.untracked and world.untracked[id]) end }
            end
            return {}
        end }
    end
    _G.GetPlayerFacing = function() return world.facing end
    _G.issecretvalue = function(v) return v == SECRET end
    _G.print = function(text) world.said[#world.said + 1] = text end
    _G.unpack = table.unpack
    _G.SlashCmdList = {}
    _G.SideMapDB = world.saved
    _G.SideMapCharDB = world.charSaved
    _G.UnitFactionGroup = function() return world.faction or "Horde" end
    _G.C_TaxiMap = { GetTaxiNodesForMap = function(map) return world.taxis and world.taxis[map] or {} end }
    _G.NumTaxiNodes = function() return #(world.taxiMap or {}) end
    _G.TaxiNodeName = function(i) return world.taxiMap[i][1] end
    _G.TaxiNodeGetType = function(i) return world.taxiMap[i][2] end
    _G.Questie = world.usedIcons and { usedIcons = world.usedIcons } or nil
    _G.UnitLevel = function() return world.level or 1 end
    _G.C_SkillInfo = { GetSkillLineInfoByID = function(id)
        if id == 356 and world.fishing then return { name = "Fishing", rank = world.fishing } end
    end }
    _G.C_MapExplorationInfo = { GetExploredMapTextures = function(map) return world.explored and world.explored[map] or {} end }
    dofile("SideMap.lua")
    frame.scripts.OnEvent(frame, "ADDON_LOADED", "SideMap")
    return frame
end

-- Runs the addon's clock forward.
local function Tick(frame, seconds) frame.scripts.OnUpdate(frame, seconds) end

-- Reads the strip the way SideMapApp does: sync, then data against the calibration grays, then the checksum.
local function Decode(frame)
    local px = {}
    for i, tex in ipairs(frame.textures) do px[i] = tex.rgb or { 0, 0, 0 } end
    if px[1][1] < 200 or px[2][1] > 55 or px[3][1] < 200 or px[4][1] > 55 then return nil, "no sync" end
    local cal = { px[5][1], px[6][1], px[7][1], px[8][1] }
    local bits = {}
    for i = 9, #px do
        for c = 1, 3 do
            local best, level = math.huge, 0
            for k = 1, 4 do
                if math.abs(px[i][c] - cal[k]) < best then best, level = math.abs(px[i][c] - cal[k]), k - 1 end
            end
            bits[#bits + 1] = math.floor(level / 2)
            bits[#bits + 1] = level % 2
        end
    end
    local bytes = {}
    for i = 0, BYTES - 1 do
        local v = 0
        for b = 1, 8 do v = v * 2 + bits[i * 8 + b] end
        bytes[i + 1] = v
    end
    local a, b = 0, 0
    for i = 1, BYTES - 1 do a = (a + bytes[i]) % 255; b = (b + a) % 255 end
    if b ~= bytes[BYTES] then return nil, "bad checksum" end
    local got = { version = bytes[1], counter = bytes[2], map = bytes[3] * 256 + bytes[4],
        x = (bytes[5] * 256 + bytes[6]) / 65535, y = (bytes[7] * 256 + bytes[8]) / 65535,
        facing = bytes[9], flags = bytes[10], subject = bytes[11] * 256 + bytes[12], set = bytes[13],
        first = bytes[14] * 256 + bytes[15], count = bytes[16] * 256 + bytes[17], pins = {} }
    for i = 0, 2 do
        local at = 18 + i * 8
        if i < got.count then
            local color = bytes[at + 5] * 256 + bytes[at + 6]
            got.pins[#got.pins + 1] = { index = (got.first + i) % got.count,
                x = (bytes[at] * 256 + bytes[at + 1]) / 65535 * 100, y = (bytes[at + 2] * 256 + bytes[at + 3]) / 65535 * 100,
                icon = bytes[at + 4] % 64, overlay = math.floor(bytes[at + 4] / 64),
                r = math.floor(color / 2048), g = math.floor(color / 32) % 64, b = color % 32, tip = bytes[at + 7] }
        end
    end
    local chars = {}
    for k = 46, 61 do
        if bytes[k] == 0 then break end
        chars[#chars + 1] = string.char(bytes[k])
    end
    got.tip = { set = got.set, index = bytes[42], count = bytes[43], part = math.floor(bytes[44] / 16),
        parts = bytes[44] % 16, stamp = bytes[45], chunk = table.concat(chars) }
    return got
end

-- Ticks until an update about this map comes; returns it decoded.
local function Next(frame, map, seconds)
    for _ = 1, 400 do
        Tick(frame, seconds or 0.1)
        local got = Decode(frame)
        if got.subject == map then return got end
    end
end

-- Ticks until every pin of this map's current set has come round once; returns them by index.
local function Collect(frame, map)
    local all, set, count = {}, nil, nil
    for _ = 1, 400 do
        local got = Next(frame, map)
        if set ~= got.set then all, set, count = {}, got.set, got.count end
        for _, pin in ipairs(got.pins) do all[pin.index] = pin end
        local have = 0
        for _ in pairs(all) do have = have + 1 end
        if have == count then return all, got end
    end
end

-- Ticks until every tip of this map's current pin set has come in whole; returns their texts by number.
local function CollectTips(frame, map)
    local texts, parts, set = {}, {}, nil
    for _ = 1, 800 do
        local tip = Next(frame, map).tip
        if tip.set ~= set then texts, parts, set = {}, {}, tip.set end
        if tip.count == 0 then return texts, tip end
        local key = tip.index .. " " .. tip.stamp
        parts[key] = parts[key] or {}
        parts[key][tip.part] = tip.chunk
        local whole = {}
        for p = 0, tip.parts - 1 do whole[#whole + 1] = parts[key][p] end
        if #whole == tip.parts then texts[tip.index] = table.concat(whole) end
        local have = 0
        for _ in pairs(texts) do have = have + 1 end
        if have == tip.count then return texts, tip end
    end
end

local function Near(a, b, within) return math.abs(a - b) < (within or 1 / 65535) end

-- Out in the world: map, position, facing
local frame = Load({ map = 1429, x = 0.4321, y = 0.2468, facing = math.pi / 2 })

if arg[1] == "--fixture" then
    -- One strip with Questie on and two pins on the map, for SideMapApp's decoder test.
    world.questie = { questIdFrames = {} }
    _G.QuestieLoader = { ImportModule = function() return world.questie end }
    world.objectives[7] = { { text = "3/10 Kobold Vermin slain" } }
    QuestiePin(7, 1429, 48.9, 36.4, 1, { r = 1, g = 0.5, b = 0, title = "Kobold Camp Cleanup" })
    QuestiePin(783, 1429, 48.2, 41.6, 6, { starter = "Object", title = "A Threat Within" })
    Tick(frame, 0.1)
    for _, tex in ipairs(frame.textures) do say(table.concat(tex.rgb, ",")) end
    return
end

check("one physical pixel per UI unit at 2160 tall", frame.scale, 768 / 2160)
check("91 blocks: 4 sync, 4 calibration, 83 data", #frame.textures, 91)
check("first block is white", table.concat(frame.textures[1].rgb, ","), "255,255,255")
check("calibration starts with black", table.concat(frame.textures[5].rgb, ","), "0,0,0")
check("calibration ends with white", table.concat(frame.textures[8].rgb, ","), "255,255,255")
check("strip shown on first load", frame.shown, true)

Tick(frame, 0.05)
check("nothing sent before a tenth of a second", frame.textures[9].rgb, nil)
Tick(frame, 0.06)
local got = Decode(frame)
check("decodes after a tenth of a second", got ~= nil, true)
check("strip version", got.version, 5)
check("map", got.map, 1429)
check("x", Near(got.x, 0.4321), true)
check("y", Near(got.y, 0.2468), true)
check("facing west is a quarter turn", got.facing, 64)
check("no Questie sets its flag", got.flags, 64)
check("the update is about your map", got.subject, 1429)
check("no Questie sends no pins", got.count, 0)
check("no Questie sends no tips", got.tip.count, 0)
check("first update is number 1", got.counter, 1)

for _ = 1, 255 do Tick(frame, 0.1) end
check("counter wraps after 255", Decode(frame).counter, 0)

world.facing = 2 * math.pi - 0.001
Tick(frame, 0.1)
check("facing just short of north rounds to north", Decode(frame).facing, 0)

world.combat, world.dead, world.instance = true, true, true
Tick(frame, 0.1)
check("combat, dead and instance flags", Decode(frame).flags, 1 + 2 + 4 + 64)

-- No position: inside an instance the game gives no map
world.combat, world.dead, world.instance = false, false, true
world.map = nil
Tick(frame, 0.1)
got = Decode(frame)
check("no map sends map 0", got.map, 0)
check("no map sets the no-position flag", got.flags, 4 + 8 + 64)

world.instance, world.map, world.x = false, 1429, nil
Tick(frame, 0.1)
check("a map with no position sets the no-position flag", Decode(frame).flags, 8 + 64)

world.x, world.y = SECRET, SECRET
Tick(frame, 0.1)
got = Decode(frame)
check("a hidden position sets its flag", got.flags, 16 + 64)
check("a hidden position sends 0", got.x, 0)

world.x, world.y, world.facing = 0.5, 0.5, nil
Tick(frame, 0.1)
check("no facing sets its flag", Decode(frame).flags, 32 + 64)

world.facing = SECRET
Tick(frame, 0.1)
check("a hidden facing sets the no-facing flag", Decode(frame).flags, 32 + 64)

-- Corner of the map: largest values still decode
world.x, world.y, world.facing = 1, 1, 0
Tick(frame, 0.1)
got = Decode(frame)
check("x at the right edge", got.x, 1)
check("y at the bottom edge", got.y, 1)

-- Screen size changes
world.height = 1440
frame.scripts.OnEvent(frame, "DISPLAY_SIZE_CHANGED")
check("rescales for a 1440 tall screen", frame.scale, 768 / 1440)

-- /sidemap
SlashCmdList.SIDEMAP("")
check("/sidemap hides the strip", frame.shown, false)
check("hidden is saved", SideMapDB.hidden, true)
check("/sidemap says the app loses you", world.said[#world.said]:find("loses you") ~= nil, true)
SlashCmdList.SIDEMAP("")
check("/sidemap again shows it", frame.shown, true)
SlashCmdList.SIDEMAP("info")
check("/sidemap info prints the map", world.said[#world.said]:find("map 1429") ~= nil, true)
check("/sidemap info says Questie is missing", world.said[#world.said]:find("Questie not found") ~= nil, true)

frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, saved = { hidden = true } })
check("stays hidden after a reload", frame.shown, false)

-- Questie's pins
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
QuestiePin(7, 1429, 48.9, 36.4, 1, { r = 1, g = 0.5, b = 0, title = "Kobold Camp Cleanup" }) -- kill, colored per quest
QuestiePin(7, 1429, 50.0, 30.0, 1, { minimap = true })                  -- its minimap twin: not for the world map
QuestiePin(7, 1429, 47.0, 35.0, 1, { hidden = true })                   -- hidden by a Questie setting
QuestiePin(33, 1436, 40.0, 60.0, 6)                                     -- on Westfall's map
QuestiePin(783, 1429, 48.2, 41.6, 6, { starter = "Object", title = "A Threat Within" }) -- available, from an object
QuestiePin(21, 1429, 41.5, 65.7, 6, { starter = "itemFromMonster" })    -- available, started by a dropped item
QuestiePin(62, 1429, 42.1, 65.9, 8, { title = "The Fargodeep Mine" })   -- turn-in
QuestiePin(76, 1429, 39.5, 60.5, 2, { title = "The Jasperlode Mine",    -- loot objective the game has no row for
    objectiveData = { Description = "Gold Dust", Collected = 2, Needed = 10 } })
world.objectives[7] = { { text = "3/10 Kobold Vermin slain" } }
world.objectives[4000] = { { text = "|cffffffff0/8 Gnoll Paw|r" }, { text = "1/1 Tough Wolf Meat" } }
world.titles[4000], world.titles[4001] = "Gnoll Hunting", "Report to Gryan"
world.onMap[1429] = { { questID = 7, x = 0.5, y = 0.5 }, { questID = 4000, x = 0.25, y = 0.75 },
    { questID = 4001, x = 0.3, y = 0.3 } }
world.complete = { [4001] = true }

Tick(frame, 0.1)
check("your map goes first", Decode(frame).subject, 1429)
local all, last = Collect(frame, 1429)
check("Questie found: no flag", last.flags, 0)
check("seven pins on this map: five Questie, two Blizzard markers", last.count, 7)
local byIcon = {}
for i = 0, last.count - 1 do
    local pin = all[i]
    byIcon[pin.icon] = byIcon[pin.icon] or {}
    table.insert(byIcon[pin.icon], pin)
end
check("hidden, minimap and other-map pins left out", byIcon[1] and #byIcon[1], 1)
local kill = byIcon[1][1]
check("pin x", Near(kill.x, 48.9, 0.002), true)
check("pin y", Near(kill.y, 36.4, 0.002), true)
check("quest color red", kill.r, 31)
check("quest color green", kill.g, 32)
check("quest color blue", kill.b, 0)
check("two available pins", #byIcon[6], 2)
local overlays = {}
for _, pin in ipairs(byIcon[6]) do overlays[pin.overlay] = true end
check("object starter gets the cog overlay", overlays[2], true)
check("item starter gets the bag overlay", overlays[1], true)
check("turn-in pin", byIcon[8] and #byIcon[8], 1)
check("loot pin", byIcon[2] and #byIcon[2], 1)
check("Blizzard marker for a quest Questie has no pins for", byIcon[62] and #byIcon[62], 1)
check("Blizzard marker at Blizzard's spot", Near(byIcon[62][1].x, 25, 0.002), true)
check("a finished one gets the done marker", byIcon[63] and #byIcon[63], 1)
check("no Blizzard marker when Questie has pins", #byIcon[62] + #byIcon[63], 2)

-- Tips: which quest each pin belongs to, and how far along it is
local texts, lastTip = CollectTips(frame, 1429)
check("one tip per giver, turn-in, marker and objective", lastTip.count, 7)
check("tips belong to the pin set", lastTip.set, last.set)
local function TipOf(pin) return texts[pin.tip] end
check("an objective's tip is its quest and the game's progress line", TipOf(kill),
    "Kobold Camp Cleanup\n3/10 Kobold Vermin slain")
check("without a game row, Questie's count and description", TipOf(byIcon[2][1]), "The Jasperlode Mine\n2/10 Gold Dust")
check("a turn-in's tip is its quest's name", TipOf(byIcon[8][1]), "The Fargodeep Mine")
local giverTips = {}
for _, pin in ipairs(byIcon[6]) do giverTips[TipOf(pin)] = true end
check("a quest giver's tip is its quest's name", giverTips["A Threat Within"], true)
check("a Blizzard marker's tip lists every objective, color codes gone", TipOf(byIcon[62][1]),
    "Gnoll Hunting\n0/8 Gnoll Paw, 1/1 Tough Wolf Meat")
check("a done marker's tip is its quest's name", TipOf(byIcon[63][1]), "Report to Gryan")
check("a 44 byte tip goes in 3 parts", math.ceil(#TipOf(kill) / 16), 3)

-- Progress: the same pins, a changed tip, sent ahead of the round
local set = last.set
world.objectives[7][1].text = "4/10 Kobold Vermin slain"
local changed
for _ = 1, 3 do -- the tip being sent finishes first: at most two more parts
    Tick(frame, 0.6)
    local got = Decode(frame)
    if got.subject == 1429 and got.tip.index == kill.tip and got.tip.stamp == 1 then changed = got.tip break end
end
check("progress keeps the pin set", Next(frame, 1429).set, set)
check("the changed tip goes out within 3 updates, with a new stamp", changed ~= nil, true)
texts = CollectTips(frame, 1429)
check("the new progress comes through", texts[kill.tip], "Kobold Camp Cleanup\n4/10 Kobold Vermin slain")

check("same pins keep the same set", Next(frame, 1429, 0.6).set, set)
QuestiePin(99, 1429, 10, 10, 5)
Tick(frame, 0.6)
got = Decode(frame)
check("a new pin starts a new set, sent straight away", got.subject == 1429 and got.set ~= set, true)
check("the new set counts it", got.count, 8)

-- Other maps: Questie's pins everywhere, so the app can browse
all = Collect(frame, 1436)
check("another map's pins come too", all[0] and all[0].icon, 6)
for _ = 1, 40 do Tick(frame, 0.1) end -- every map sent once: nothing new anywhere
local mine = 0
for _ = 1, 10 do
    Tick(frame, 0.1)
    if Decode(frame).subject == 1429 then mine = mine + 1 end
end
check("with nothing new, your map gets every other update", mine, 5)

world.map = 1436
Tick(frame, 0.1)
got = Decode(frame)
check("a map you walk into goes first straight away", got.subject, 1436)
check("Westfall has its one pin", got.count, 1)
check("a set of one sends it in the first slot only", #got.pins, 1)

world.map = 1437
Tick(frame, 0.1)
got = Decode(frame)
check("your map is sent when it has no pins", got.subject, 1437)
check("a map with no pins sends none", got.count, 0)

for name in pairs(world.questie.questIdFrames[33]) do _G[name] = nil end
world.questie.questIdFrames[33] = nil
got = nil
for _ = 1, 40 do
    Tick(frame, 0.1)
    local update = Decode(frame)
    if update.subject == 1436 and update.count == 0 then got = update break end
end
check("a map whose pins are all gone is told so within 4 seconds", got ~= nil, true)

world.children = { { mapID = 1429 }, { mapID = 1436 }, { mapID = 1440 } }
world.onMap[1440] = { { questID = 5000, x = 0.5, y = 0.5 } }
world.titles[5000] = "Ashenvale Outrunners"
all = Collect(frame, 1440)
check("Blizzard's markers on other maps come too", all[0] and all[0].icon, 62)
texts = CollectTips(frame, 1440)
check("with their tips", texts[0], "Ashenvale Outrunners")

SlashCmdList.SIDEMAP("info")
check("/sidemap info counts every map's pins", world.said[#world.said]:find("All maps: 9 pins on 2 maps") ~= nil, true)

frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
for i = 1, 300 do QuestiePin(1000 + i % 3, 1429, i / 4, 50, 1) end
got = Next(frame, 1429)
check("more than 255 pins on a map", got.count, 300)

frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
for i = 1, 300 do QuestiePin(1000 + i, 1429, i / 4, 50, 1) end
got = Next(frame, 1429)
check("at most 255 tips: quests past them lose their pins", got.tip.count .. " " .. got.count, "255 255")

-- Over 1000 pins: the busiest objective is thinned, and every quest keeps its pins
frame = Load({ map = 1413, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
for i = 1, 1200 do QuestiePin(866, 1413, (i % 100) / 1.1, math.floor(i / 100) * 7, 2, { title = "Raptor Thieves" }) end
QuestiePin(848, 1413, 45, 74, 4, { title = "Fungal Spores" })
all, last = Collect(frame, 1413)
check("a map's pins stop at 1000", last.count, 1000)
local spores = 0
for i = 0, last.count - 1 do if all[i].icon == 4 then spores = spores + 1 end end
check("a quest with few pins keeps them all", spores, 1)
local wide = 0
for i = 0, last.count - 1 do if all[i].icon == 2 and all[i].y > 70 then wide = wide + 1 end end
check("the thinned objective keeps its spread", wide > 50, true)
local set = last.set
for _ = 1, 10 do Tick(frame, 0.6) end
check("thinning the same way every time keeps the set", Next(frame, 1413).set, set)

-- Your corpse, while you're a ghost
frame = Load({ map = 1413, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, ghost = true,
    corpse = { [1413] = { 0.47, 0.31 } } })
all, last = Collect(frame, 1413)
check("a ghost's corpse is a pin on its map", all[0] and all[0].icon, 31)
check("where the game says it is", all[0] and Near(all[0].x, 47, 0.002), true)
check("its tip", CollectTips(frame, 1413)[0], "Your corpse")
world.ghost = false
Tick(frame, 0.6)
check("alive again: no corpse", Next(frame, 1413, 0.1).count, 0)

-- A corpse in the next zone: the game gives it on the continent, and it goes on the zone there
frame = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, ghost = true,
    parents = { [1411] = 1414 }, corpse = { [1414] = { 0.45, 0.5 }, [1413] = { 0.6, 0.2 } }, zoneAt = { [1414] = 1413 } })
all = Collect(frame, 1413)
check("a corpse in the next zone goes on that zone", all[0] and Near(all[0].y, 20, 0.002), true)

-- No place from the game: where you died
frame = Load({ map = 1413, x = 0.25, y = 0.75, facing = 0, questie = { questIdFrames = {} } })
frame.scripts.OnEvent(frame, "PLAYER_DEAD")
world.ghost, world.x, world.y = true, 0.6, 0.6
all = Collect(frame, 1413)
check("with no place from the game, the corpse is where you died", all[0] and Near(all[0].x, 25, 0.01), true)

-- Townsfolk: Questie's vendor, trainer, flight master ... pins, as QuestieMap:DrawManualIcon leaves them
local function TownsfolkPin(typ, id, map, x, y, icon, title, options)
    options = options or {}
    pinCount = pinCount + 1
    local name = "QuestieFrame" .. pinCount
    _G[name] = { data = { id = id, Icon = icon, Type = "manual", spawnType = options.spawnType or "monster",
        Name = "npc " .. id, ManualTooltipData = { Title = title } }, x = x, y = y, UiMapID = map,
        hidden = options.hidden, isManualIcon = true, texture = { r = 1, g = 1, b = 1 } }
    local frames = world.questie.manualFrames
    frames[typ] = frames[typ] or {}
    frames[typ][id] = frames[typ][id] or {}
    table.insert(frames[typ][id], name)
end
frame = Load({ map = 1454, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {}, manualFrames = {} } })
TownsfolkPin("Flight Master", 3310, 1454, 45, 63, "Interface\\Minimap\\tracking\\flightmaster",
    "|cFFFFFFFFDoras|r (Wind Rider Master)")
TownsfolkPin("Bags", 3314, 1454, 50, 70, 133634, "|cFFFFFFFFUrtharo|r (Weapon Merchant)")
TownsfolkPin("Meeting Stones", 178884, 1454, 60, 40, "Interface\\AddOns\\Questie\\Icons\\mstone.blp", "Meeting Stone",
    { spawnType = "object" })
TownsfolkPin("Repair", 3315, 1454, 55, 55, "Interface\\Minimap\\tracking\\repair", "Hidden (Armorer)", { hidden = true })
TownsfolkPin("Odd", 3316, 1454, 52, 52, { atlas = true }, "Odd (Kind)")  -- a picture the app couldn't find
local pictures = CollectTips(frame, 65534)
local list = {}
for i = 0, 10 do list[#list + 1] = pictures[i] end
check("the pictures go out in order: the flight master's and the map pin's always, then those in use",
    table.concat(list, " | "), "a:flightmaster | a:waypoint-mappin-untracked | "
    .. "f:133634 | g:Interface\\Minimap\\tracking\\flightmaster | q:mstone")
local function IconOf(picture)
    for i, p in pairs(pictures) do if p == picture then return 32 + i end end
end
all, last = Collect(frame, 1454)
check("three townsfolk pins: not the hidden one, nor one with no picture", last.count, 3)
local byPicture = {}
for i = 0, last.count - 1 do byPicture[all[i].icon] = all[i] end
local doras = byPicture[IconOf("g:Interface\\Minimap\\tracking\\flightmaster")]
check("a pin points at its picture: 32 and up", doras ~= nil and Near(doras.x, 45, 0.002), true)
texts = CollectTips(frame, 1454)
check("a townsfolk tip is the name, then the role", doras and texts[doras.tip], "Doras\nWind Rider Master")
check("one with no role is its title alone", texts[byPicture[IconOf("q:mstone")].tip], "Meeting Stone")

-- Flight points: your faction's and the neutral ones, learned as this character's flight masters list them
frame = Load({ map = 1413, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, faction = "Horde",
    taxis = { [1413] = {
        { nodeID = 25, name = "Crossroads, The Barrens", position = { x = 0.516, y = 0.303 }, faction = 1,
          atlasName = "TaxiNode_Continent_Horde" },
        { nodeID = 80, name = "Ratchet, The Barrens", position = { x = 0.631, y = 0.371 }, faction = 0, atlasName = "" },
        { nodeID = 99, name = "Alliance Camp, The Barrens", position = { x = 0.3, y = 0.3 }, faction = 2 },
        { nodeID = 98, name = "zzOLD Test, The Barrens", position = { x = 0.4, y = 0.4 }, faction = 0 },
        { nodeID = 97, name = "Off the Map", position = { x = 1.4, y = 0.4 }, faction = 0 },
    } } })
pictures = CollectTips(frame, 65534)
all, last = Collect(frame, 1413)
check("your faction's flight points and the neutral ones, not the other side's, a test one or one off the map",
    last.count, 2)
texts = CollectTips(frame, 1413)
local crossroads
for i = 0, last.count - 1 do if Near(all[i].x, 51.6, 0.01) then crossroads = all[i] end end
check("a flight point uses the picture the game names for it", crossroads and crossroads.icon,
    IconOf("a:TaxiNode_Continent_Horde"))
local ratchetPin
for i = 0, last.count - 1 do if Near(all[i].x, 63.1, 0.01) then ratchetPin = all[i] end end
check("one that names none, the flight master's", ratchetPin and ratchetPin.icon, IconOf("a:flightmaster"))
check("before any flight master, none is marked unlearned", texts[crossroads.tip], "Crossroads, The Barrens\nFlight point")
world.taxiMap = { { "Crossroads, The Barrens", "CURRENT" }, { "Ratchet, The Barrens", "DISTANT" } }
frame.scripts.OnEvent(frame, "TAXIMAP_OPENED")
check("a flight master's learned ones are kept for the character", SideMapCharDB.flights["Crossroads, The Barrens"], true)
check("a distant one isn't learned", SideMapCharDB.flights["Ratchet, The Barrens"], nil)
for _ = 1, 4 do Tick(frame, 0.6) end
texts = CollectTips(frame, 1413)
local ratchetTip
for _, t in pairs(texts) do if t:find("^Ratchet") then ratchetTip = t end end
check("then the rest are marked unlearned", ratchetTip, "Ratchet, The Barrens\nFlight point, not learned")
all, last = Collect(frame, 1413)
local ratchet
for i = 0, last.count - 1 do if Near(all[i].x, 63.1, 0.01) then ratchet = all[i] end end
check("and drawn gray", ratchet and ratchet.r, 14)

-- Your map pin
frame = Load({ map = 1413, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} },
    waypoint = { uiMapID = 1413, position = { x = 0.47, y = 0.62 } } })
pictures = CollectTips(frame, 65534)
all = Collect(frame, 1413)
check("your map pin is a pin", all[0] and all[0].icon, IconOf("a:waypoint-mappin-untracked"))
check("where you put it", all[0] and Near(all[0].y, 62, 0.002), true)
check("its tip", CollectTips(frame, 1413)[0], "Map pin")

-- Questie's pin pictures, as your Questie options set them, go out under 65535 for the app to draw the same
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, usedIcons = {
    [1] = "Interface\\Addons\\Questie\\Icons\\node.tga",
    [5] = "Interface\\WorldMap\\WorldMapPartyIcon",          -- a game picture: the app keeps its default
    [6] = "Interface\\Addons\\Questie\\Icons\\available.blp",
} })
local icons = CollectTips(frame, 65535)
check("Questie's pin pictures are sent", (icons[0] or "") .. ", " .. (icons[1] or ""), "1 node, 6 available")
check("a picture from outside Questie's folder isn't", icons[2], nil)
world.usedIcons[1] = "Interface\\Addons\\Questie\\Icons\\slay.blp"
for _ = 1, 4 do Tick(frame, 0.6) end -- a full reread
icons = CollectTips(frame, 65535)
check("a changed choice comes through", icons[0], "1 slay")
world.usedIcons[2] = "Interface\\Addons\\Questie\\Icons\\node.tga"
for _ = 1, 4 do Tick(frame, 0.6) end
icons = CollectTips(frame, 65535)
check("a newly chosen one too", icons[1], "2 node")

-- Blizzard's marker stays out of Questie's way: only for a quest Questie would show but has no pins for
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, untracked = { [4002] = true } })
QuestiePin(4003, 1429, 30, 30, 1, { hidden = true }) -- a finished objective, hidden by Questie
world.onMap[1429] = { { questID = 4002, x = 0.2, y = 0.2 }, { questID = 4003, x = 0.3, y = 0.3 },
    { questID = 4004, x = 0.4, y = 0.4 } }
all, last = Collect(frame, 1429)
check("no marker for a quest Questie hides as untracked, or whose pins it hid", last.count, 1)
check("a quest Questie has nothing for still gets one", all[0] and Near(all[0].x, 40, 0.002), true)

-- Spots of one objective share its tip; long names are cut between letters
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
local E = "\195\169" -- an e with an accent: two bytes
QuestiePin(5, 1429, 10, 10, 1, { title = "Boars" })
QuestiePin(5, 1429, 20, 20, 1, { title = "Boars" })
QuestiePin(6, 1429, 30, 30, 6, { title = string.rep(E, 150) })
QuestiePin(8, 1429, 40, 40, 6, { title = "a" .. string.rep(E, 150) })
all, last = Collect(frame, 1429)
texts = CollectTips(frame, 1429)
check("two spots of one objective, one tip", all[0].tip, all[1].tip)
check("three tips for four pins", last.tip.count, 3)
check("a long name stops at 240 bytes", texts[all[2].tip], string.rep(E, 120))
check("never halfway through a letter", texts[all[3].tip], "a" .. string.rep(E, 119))

-- Your level and Fishing rank, and the zones' explored pieces, go out under 65533 and 65532
frame = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, level = 23, fishing = 150,
    children = { { mapID = 1412 }, { mapID = 1411 } },
    explored = { [1411] = { { textureWidth = 128, textureHeight = 128, offsetX = 464, offsetY = 33 },
        { textureWidth = 512, textureHeight = 256, offsetX = 244, offsetY = 0 } } } })
local player = CollectTips(frame, 65533)
check("your level is sent", player[0], "level 23")
check("and your Fishing rank", player[1], "fishing 150")
local seen = CollectTips(frame, 65532)
check("a zone's explored pieces, in base 36", seen[0], "1411 3k.3k.cw.x e8.74.6s.0")
check("a zone with none explored says so", seen[1], "1412")
world.explored[1412] = { { textureWidth = 100, textureHeight = 100, offsetX = 0, offsetY = 0 } }
for _ = 1, 4 do Tick(frame, 0.6) end
check("explored pieces are kept until the game says you explored more", CollectTips(frame, 65532)[1], "1412")
frame.scripts.OnEvent(frame, "MAP_EXPLORATION_UPDATED")
for _ = 1, 4 do Tick(frame, 0.6) end
check("then read again", CollectTips(frame, 65532)[1], "1412 2s.2s.0.0")
frame = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0, level = 7 })
player = CollectTips(frame, 65533)
check("without Fishing, only the level", (player[0] or "") .. "|" .. tostring(player[1]), "level 7|nil")

say(failures == 0 and "ALL PASS" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
