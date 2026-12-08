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
local BYTES = 267
local SLOTS, SLOT_BYTES = 5, 51 -- each update carries five slots, each about one map
local TEXT = 65535 -- a slot's first pin index when it carries tip text in place of pins
local world -- the client the addon is loaded in just now

-- A frame or texture. It keeps what the checks look at and takes the calls that only draw.
local Widget = {}
Widget.__index = Widget
for _, draws in ipairs({ "SetFrameStrata", "SetSize", "SetSnapToPixelGrid", "SetTexelSnappingBias", "SetAlpha",
    "EnableMouse" }) do
    Widget[draws] = function() end
end
function Widget:SetPoint() self.placed = true end
function Widget:GetCenter() if self.placed then return 960, 540 end end -- nil, as in the game, until it's placed
function Widget:SetTexture(file) self.file, self.coords = file, { 0, 0, 0, 1, 1, 0, 1, 1 } end
function Widget:GetTexture() return self.file end
function Widget:SetTexCoord(l, r, t, b) self.coords = { l, t, l, b, r, t, r, b } end
function Widget:GetTexCoord() return table.unpack(self.coords) end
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
    world.addons = world.addons or { OpenMap = true } -- the addons loaded in game, besides those faked below
    local frame -- the strip: the first frame the addon makes
    _G.CreateFrame = function()
        local made = setmetatable({ textures = {}, scripts = {}, events = {}, shown = true }, Widget)
        frame = frame or made
        return made
    end
    _G.UIParent = setmetatable({ textures = {}, placed = true }, Widget)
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
        GetMapInfo = function(map) return { mapID = map, parentMapID = world.parents and world.parents[map] or 0,
            mapType = world.types and world.types[map] or 3 } end,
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
            if name == "QuestieQuest" then -- Questie's own checks: a quest you don't track, when it hides those; and
                -- a finished one whose turn-in pin it keeps anyway
                return { ShouldShowQuestNotes = function(_, id) return not (world.untracked and world.untracked[id]) end,
                    KeepsUntrackedTurnIn = function(id) return world.keepsTurnIn and world.complete[id] or false end }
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
    _G.UnitClass = function() return "Class", world.class or "WARRIOR", 1 end
    _G.C_TaxiMap = { GetTaxiNodesForMap = function(map) return world.taxis and world.taxis[map] or {} end }
    _G.NumTaxiNodes = function() return #(world.taxiMap or {}) end
    _G.TaxiNodeName = function(i) return world.taxiMap[i][1] end
    _G.TaxiNodeGetType = function(i) return world.taxiMap[i][2] end
    _G.Questie = (world.usedIcons or world.questieDb) and { usedIcons = world.usedIcons, db = world.questieDb } or nil
    _G.ForeverDungeonJournal_NS = world.journal -- ForeverDungeonJournal: its maps of the dungeons
    _G.UnitLevel = function() return world.level or 1 end
    _G.C_SkillInfo = { GetSkillLineInfoByID = function(id)
        if id == 356 and world.fishing then return { name = "Fishing", rank = world.fishing } end
    end }
    _G.C_MapExplorationInfo = { GetExploredMapTextures = function(map) return world.explored and world.explored[map] or {} end }
    _G.debugprofilestop = function() return world.ms or 0 end
    _G.C_AddOns = { IsAddOnLoaded = function(name) return world.addons[name] == true, world.addons[name] == true end } -- the game's clock in milliseconds: still, unless a read costs
    _G.hooksecurefunc = function(t, name, after)
        local before = t[name]
        t[name] = function(...)
            before(...)
            after(...)
        end
    end
    -- GameTooltip, as plugins write into it: lines, owned by a frame, shown or not
    local tip = { lines = {}, shown = world.tooltipUp == true }
    _G.GameTooltip = {
        SetOwner = function(_, owner) tip.lines, tip.owner = {}, owner end,
        ClearAllPoints = function() end,
        AddLine = function(_, text) tip.lines[#tip.lines + 1] = { text } end,
        AddDoubleLine = function(_, left, right) tip.lines[#tip.lines + 1] = { left, right } end,
        NumLines = function() return #tip.lines end,
        Show = function() tip.shown = true end,
        Hide = function() tip.shown = false end,
        IsShown = function() return tip.shown end,
    }
    world.tip = tip
    for i = 1, 30 do
        _G["GameTooltipTextLeft" .. i] = { GetText = function() return tip.lines[i] and tip.lines[i][1] end }
        _G["GameTooltipTextRight" .. i] = { GetText = function() return tip.lines[i] and tip.lines[i][2] end,
            IsShown = function() return tip.lines[i] and tip.lines[i][2] ~= nil end }
    end
    _G.C_Texture = { GetAtlasInfo = function(atlas)
        if atlas == "Artifacts-PerkRing-WhiteGlow" then
            return { file = 1121272, leftTexCoord = 0.5, rightTexCoord = 0.75, topTexCoord = 0, bottomTexCoord = 0.25 }
        end
    end }
    -- HereBeDragons, which HandyNotes loads: Durotar (1411) sits on Kalimdor (1414) from 0.5,0.4 to 0.7,0.6
    _G.LibStub = function(name)
        if name == "HereBeDragons-2.0" then
            return { TranslateZoneCoordinates = function(_, x, y, from, to)
                if from == 1411 and to == 1414 then return 0.5 + x * 0.2, 0.4 + y * 0.2 end
                if from == 1414 and to == 1411 then return (x - 0.5) / 0.2, (y - 0.4) / 0.2 end -- off Durotar's edges
            end }
        end
    end
    -- HandyNotes and its plugins: world.handy = { enabled, scale, plugins = { name = { off, nodes = { [map] =
    -- { { coord, map2, icon, scale } } }, tips = { [coord] = { { left, right } } }, frost = { [coord] = node } } } }
    _G.HandyNotes = nil
    if world.handy then
        local hn = { plugins = {}, db = { profile = { enabled = world.handy.enabled ~= false,
            icon_scale = world.handy.scale or 1, enabledPlugins = {} } } }
        function hn.IsEnabled() return hn.db.profile.enabled end
        function hn.UpdatePluginMap() end
        function hn.UpdateWorldMap() end
        for name, plugin in pairs(world.handy.plugins) do
            hn.db.profile.enabledPlugins[name] = not plugin.off
            local handler = {}
            function handler.GetNodes2(_, map)
                world.ms = (world.ms or 0) + (world.handy.cost or 0) -- what reading a map costs, in milliseconds
                local list, i = plugin.nodes[map] or {}, 0
                return function()
                    i = i + 1
                    local n = list[i]
                    if n then return n[1], n[2], n[3], n[4], 1 end
                end
            end
            function handler.OnEnter(self, _, coord)
                if plugin.asksWhere and self:GetCenter() > 0 then end -- as the dungeon plugin: errors with no place
                GameTooltip:SetOwner(self)
                for _, line in ipairs(plugin.tips and plugin.tips[coord] or {}) do
                    if line[2] then GameTooltip:AddDoubleLine(line[1], line[2]) else GameTooltip:AddLine(line[1]) end
                end
                GameTooltip:Show()
            end
            function handler.OnLeave() GameTooltip:Hide() end
            if plugin.frost then -- as the Frost Forever plugins: the art Pins.lua paints into the ring
                handler.ART_SIZE = 0.74
                function handler.FindNode(_, coord) return plugin.frost[coord] end
                function handler.SetArt(texture, node)
                    texture:SetTexture(node.art)
                    texture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                end
                function handler.RoundArt() return false end
                function handler.Aura(node) if node.aura then return 0.75, 0.3, 1 end end
            end
            hn.plugins[name] = handler
        end
        _G.HandyNotes = hn
    end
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
    for i = 1, BYTES - 2 do a = (a + bytes[i]) % 255; b = (b + a) % 255 end
    if a ~= bytes[BYTES - 1] or b ~= bytes[BYTES] then return nil, "bad checksum" end
    local got = { version = bytes[1], counter = bytes[2], map = bytes[3] * 256 + bytes[4],
        x = (bytes[5] * 256 + bytes[6]) / 65535, y = (bytes[7] * 256 + bytes[8]) / 65535,
        facing = bytes[9], flags = bytes[10] }
    local slots = {}
    for s = 0, SLOTS - 1 do
        local function B(k) return bytes[10 + s * SLOT_BYTES + k + 1] end -- byte k of the slot, from 0
        local slot = { subject = B(0) * 256 + B(1), set = B(2), first = B(3) * 256 + B(4), count = B(5) * 256 + B(6),
            pins = {} }
        local text = slot.first == TEXT
        for i = 0, 2 do
            local at = 7 + i * 8
            if not text and i < slot.count then
                local color = B(at + 5) * 256 + B(at + 6)
                slot.pins[#slot.pins + 1] = { index = (slot.first + i) % slot.count,
                    x = (B(at) * 256 + B(at + 1)) / 65535 * 100, y = (B(at + 2) * 256 + B(at + 3)) / 65535 * 100,
                    icon = B(at + 4) % 64, overlay = math.floor(B(at + 4) / 64),
                    r = math.floor(color / 2048), g = math.floor(color / 32) % 64, b = color % 32, tip = B(at + 7) }
            end
        end
        local chars = {} -- 16 bytes of text, or 40 with the pins' 24 before them
        for k = text and 7 or 35, 50 do
            if k < 31 or k > 34 then chars[#chars + 1] = string.char(B(k)) end
        end
        slot.tip = { set = slot.set, index = B(31), count = B(32), offset = math.floor(B(33) / 8),
            last = B(33) % 8 >= 4, stamp = B(34), chunk = table.concat(chars) }
        for k, v in pairs(got) do slot[k] = v end -- the update's own fields, for the checks
        slots[#slots + 1] = slot
    end
    for k, v in pairs(slots[1]) do if got[k] == nil then got[k] = v end end -- the first slot's, on the update
    got.slots = slots
    return got
end

-- Ticks until an update with a slot about this map comes; returns that slot.
local function Next(frame, map, seconds)
    for _ = 1, 400 do
        Tick(frame, seconds or 0.1)
        for _, slot in ipairs(Decode(frame).slots) do
            if slot.subject == map then return slot end
        end
    end
end

-- The slots about this map in each update, as they come.
local function Slots(frame, map)
    local pending = {}
    return function()
        if #pending == 0 then
            for _ = 1, 400 do
                Tick(frame, 0.1)
                for _, slot in ipairs(Decode(frame).slots) do
                    if slot.subject == map then pending[#pending + 1] = slot end
                end
                if #pending > 0 then break end
            end
        end
        return table.remove(pending, 1)
    end
end

-- Ticks until every pin of this map's current set has come round once; returns them by index.
local function Collect(frame, map)
    local all, set, count = {}, nil, nil
    local next = Slots(frame, map)
    for _ = 1, 2000 do
        local got = next()
        if set ~= got.set or count ~= got.count then all, set, count = {}, got.set, got.count end
        for _, pin in ipairs(got.pins) do all[pin.index] = pin end
        local have = 0
        for _ in pairs(all) do have = have + 1 end
        if have == count then return all, got end
    end
end

-- Puts one tip's pieces together: 8-byte steps at their places, whole once the piece with its end and every step
-- before it are in. Returns the text, zeros off the end, or nil.
local function Piece(pieces, tip)
    local key = tip.index .. " " .. tip.stamp
    local got = pieces[key] or { steps = {} }
    pieces[key] = got
    for k = 0, #tip.chunk // 8 - 1 do got.steps[tip.offset + k] = tip.chunk:sub(k * 8 + 1, k * 8 + 8) end
    if tip.last then got.total = math.min(got.total or math.huge, tip.offset + #tip.chunk // 8) end
    if not got.total then return nil end
    local whole = {}
    for s = 0, got.total - 1 do whole[#whole + 1] = got.steps[s] end
    if #whole == got.total then return (table.concat(whole):gsub("\0+$", "")) end
end

-- Ticks until every tip of this map's current pin set has come in whole; returns their texts by number.
local function CollectTips(frame, map)
    local texts, pieces, set = {}, {}, nil
    local next = Slots(frame, map)
    for _ = 1, 4000 do
        local tip = next().tip
        if tip.set ~= set then texts, pieces, set = {}, {}, tip.set end
        if tip.count == 0 then return texts, tip end
        texts[tip.index] = Piece(pieces, tip) or texts[tip.index]
        local have = 0
        for i in pairs(texts) do if i < tip.count then have = have + 1 end end
        if have == tip.count then return texts, tip end
    end
end

local function Near(a, b, within) return math.abs(a - b) < (within or 1 / 65535) end

-- Out in the world: map, position, facing
local frame = Load({ map = 1429, x = 0.4321, y = 0.2468, facing = math.pi / 2 })

if arg[1] == "--fixture" then
    -- One strip with Questie on and two pins on the map, for SideMapApp's decoder test. Its first set is number 1.
    math.random = function() return 0 end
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
check("364 blocks: 4 sync, 4 calibration, 356 data", #frame.textures, 364)
check("first block is white", table.concat(frame.textures[1].rgb, ","), "255,255,255")
check("calibration starts with black", table.concat(frame.textures[5].rgb, ","), "0,0,0")
check("calibration ends with white", table.concat(frame.textures[8].rgb, ","), "255,255,255")
check("strip shown on first load", frame.shown, true)

Tick(frame, 0.05)
check("nothing sent before a tenth of a second", frame.textures[9].rgb, nil)
Tick(frame, 0.06)
local got = Decode(frame)
check("decodes after a tenth of a second", got ~= nil, true)
check("strip version", got.version, 8)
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
check("/sidemap info prints the map", world.said[#world.said - 1]:find("map 1429") ~= nil, true)
check("/sidemap info says Questie is missing", world.said[#world.said - 1]:find("Questie not found") ~= nil, true)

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
for _ = 1, 2 do -- the tip being sent finishes first
    Tick(frame, 0.6)
    for _, slot in ipairs(Decode(frame).slots) do
        if slot.subject == 1429 and slot.tip.index == kill.tip and slot.tip.stamp == 1 then changed = slot.tip end
    end
    if changed then break end
end
check("progress keeps the pin set", Next(frame, 1429).set, set)
check("the changed tip goes out within 2 updates, with a new stamp", changed ~= nil, true)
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
    for _, slot in ipairs(Decode(frame).slots) do
        if slot.subject == 1429 then mine = mine + 1 end
    end
end
check("with nothing new, your map gets every other slot", mine, 25)

world.map = 1436
Tick(frame, 0.1)
got = Decode(frame)
check("a map you walk into goes first straight away", got.subject, 1436)
check("Westfall has its one pin", got.count, 1)
check("a set of one sends that pin once in its slot", #got.pins, 1)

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
    for _, slot in ipairs(Decode(frame).slots) do
        if slot.subject == 1436 and slot.count == 0 then got = slot end
    end
    if got then break end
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
check("/sidemap info counts every map's pins", world.said[#world.said - 1]:find("All maps: 9 pins on 2 maps") ~= nil, true)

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

-- A corpse outside a city: the game gives it on the city's map too, off the edge, and it goes on the zone round it
frame = Load({ map = 1458, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, ghost = true,
    parents = { [1458] = 1420 }, corpse = { [1458] = { 1.004, -0.05 }, [1420] = { 0.6, 0.7 } } })
all, last = Collect(frame, 1420)
check("a corpse off the city's map goes on the zone round it", all[0] and Near(all[0].x, 60, 0.002), true)
all, last = Collect(frame, 1458)
check("and the city's map still goes out", last ~= nil, true)

-- Any pin off its map's edge is left out, so the rest still go
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
QuestiePin(4030, 1429, 100.4, -5, 1)
QuestiePin(4031, 1429, 40, 40, 1)
all, last = Collect(frame, 1429)
check("a pin off its map's edge is left out, and the rest still go", last and last.count, 1)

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
        { nodeID = 84, name = "Plaguewood Tower, Eastern Plaguelands", position = { x = 0.6, y = 0.6 }, faction = 0 },
        { nodeID = 63, name = "Nighthaven, Moonglade", position = { x = 0.7, y = 0.7 }, faction = 1 },
    } } })
pictures = CollectTips(frame, 65534)
all, last = Collect(frame, 1413)
check("your faction's flight points and the neutral ones, not the other side's, a test one, one off the map, "
    .. "one nobody can learn or a druid's", last.count, 2)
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
frame = Load({ map = 1413, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, faction = "Horde",
    class = "DRUID", taxis = world.taxis })
all, last = Collect(frame, 1413)
check("a druid's for a druid", last.count, 3)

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
world.usedIcons[2] = nil
for _ = 1, 4 do Tick(frame, 0.6) end
local shrunk = Next(frame, 65535).tip
world.usedIcons[2] = "Interface\\Addons\\Questie\\Icons\\slay.blp"
for _ = 1, 4 do Tick(frame, 0.6) end
local regrown
for _ = 1, 20 do
    local tip = Next(frame, 65535).tip
    if tip.index == 2 then regrown = tip break end -- the end again, after the list was two long
end
check("a list that shrinks and grows again gives the tip back on its end a new stamp", shrunk.count == 2 and regrown
    and regrown.stamp ~= 0, true)

-- Blizzard's marker stays out of Questie's way: only for a quest Questie would show but has no pins for
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} }, untracked = { [4002] = true } })
QuestiePin(4003, 1429, 30, 30, 1, { hidden = true }) -- a finished objective, hidden by Questie
world.onMap[1429] = { { questID = 4002, x = 0.2, y = 0.2 }, { questID = 4003, x = 0.3, y = 0.3 },
    { questID = 4004, x = 0.4, y = 0.4 } }
all, last = Collect(frame, 1429)
check("no marker for a quest Questie hides as untracked, or whose pins it hid", last.count, 1)
check("a quest Questie has nothing for still gets one", all[0] and Near(all[0].x, 40, 0.002), true)

-- Questie's later rules: a quest you hid in Questie, the focused quest's objectives only, untracked turn-ins kept
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} },
    untracked = { [4024] = true, [4025] = true }, complete = { [4023] = true, [4024] = true }, keepsTurnIn = true,
    questieDb = { char = { hidden = { [4020] = true }, TrackerFocus = 4021 },
        profile = { hideUnfocusedQuestObjectiveIcons = true } } })
world.onMap[1429] = { { questID = 4020, x = 0.1, y = 0.1 }, { questID = 4021, x = 0.2, y = 0.2 },
    { questID = 4022, x = 0.3, y = 0.3 }, { questID = 4023, x = 0.4, y = 0.4 }, { questID = 4024, x = 0.5, y = 0.5 },
    { questID = 4025, x = 0.6, y = 0.6 } }
all, last = Collect(frame, 1429)
local marked = {}
for _, pin in pairs(all) do marked[#marked + 1] = math.floor(pin.x / 10 + 0.5) end
table.sort(marked)
-- 4020 hidden: none. 4021 the focus: yes. 4022 in progress, not the focus: none. 4023 finished: yes, focus or not.
-- 4024 finished and untracked, its turn-in kept: yes. 4025 untracked, in progress: none.
check("markers only where Questie's rules would show the quest", table.concat(marked, " "), "2 4 5")

-- Only where the game's map shows quest markers: zones and the like, not a continent or the world
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, types = { [1415] = 2, [947] = 1 } })
world.children = { { mapID = 1429 }, { mapID = 1415 }, { mapID = 947 } }
world.onMap[1429] = { { questID = 4010, x = 0.2, y = 0.2 }, { questID = 4011, x = 0.3, y = 0.3, isMapIndicatorQuest = true } }
world.onMap[1415] = { { questID = 4010, x = 0.4, y = 0.6 } }
world.onMap[947] = { { questID = 4010, x = 0.7, y = 0.6 } }
all, last = Collect(frame, 1429)
check("no marker for a map indicator quest", last.count, 1)
local onContinent, onWorld = 0, 0
for _ = 1, 400 do -- 40 seconds: full rereads reach the other maps
    Tick(frame, 0.1)
    local update = Decode(frame)
    for _, slot in ipairs(update.slots) do
        if slot.subject == 1415 then onContinent = onContinent + #slot.pins end
        if slot.subject == 947 then onWorld = onWorld + #slot.pins end
    end
end
check("no markers on a continent", onContinent, 0)
check("nor on the world", onWorld, 0)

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
check("unexplored land hidden, as the game's map", player[2], nil)
SlashCmdList.SIDEMAP("unexplored")
check("/sidemap unexplored is saved", SideMapDB.showUnexplored, true)
check("/sidemap unexplored says so", world.said[#world.said]:find("shown") ~= nil, true)
for _ = 1, 4 do Tick(frame, 0.6) end
check("and the app is told", CollectTips(frame, 65533)[2], "unexplored 1")
SlashCmdList.SIDEMAP("unexplored")
for _ = 1, 4 do Tick(frame, 0.6) end
check("/sidemap unexplored again hides it", CollectTips(frame, 65533)[2], nil)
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

-- HandyNotes: the pins of the plugins you have on, as its world map shows them, with their own tooltips
local function Coord(x, y) return math.floor(x * 10000 + 0.5) * 10000 + math.floor(y * 10000 + 0.5) end
local BOOK = "Interface\\AddOns\\HandyNotes_ForeverBooks\\media\\ForeverBooks"
local function Handy(extra)
    local client = { map = 1411, x = 0.5, y = 0.5, facing = 0, children = { { mapID = 1411 }, { mapID = 1414 } },
        handy = { plugins = {
            Books = { asksWhere = true,
                nodes = { [1411] = { { Coord(0.425, 0.69), nil, BOOK, 1.5 } }, [1414] = { { Coord(0.5, 0.5), 1411, 136065, 1 } } },
                tips = { [Coord(0.425, 0.69)] = { { "HandyNotes - Forever Books" }, { "Durotar  42.5 / 69.0" }, { " " },
                    { "Arcanic Systems Manual" }, { "|cffff0000Not collected|r" }, { "Zeppelin to Undercity", "Tirisfal Glades" },
                    { "   Departs in:", "~4:08" }, { "World map: Shift-left-click to mark collected." },
                    { "Durotar", "42.5, 69.0" },
                    { "Neck  ", "|cffa335ee|Hitem:277203::::::::14:1482:::::::::|hScholarly Pendant|h|r (10 books)" },
                    { " ", "WoW Forever" } } } },
            Trainers = { frost = { [Coord(0.6, 0.7)] = { art = 136249, aura = true } },
                nodes = { [1411] = { { Coord(0.6, 0.7), nil, { icon = 4556093, tCoordLeft = 0.107, tCoordRight = 0.131,
                    tCoordTop = 0.556, tCoordBottom = 0.604, r = 0.75, g = 0.3, b = 1, a = 1 }, 1.25 } } } },
            Off = { off = true, nodes = { [1411] = { { Coord(0.1, 0.1), nil, 136065, 1 } } } },
            Far = { nodes = { [1411] = { { Coord(0.9, 0.9), 1414, 136065, 1 } } } }, -- placed far off Durotar's map
        } } }
    for k, v in pairs(extra or {}) do client[k] = v end
    local made = Load(client)
    for _ = 1, 30 do Tick(made, 0.1) end -- the background read: a map an update, then a few tooltips an update
    return made
end
local function PinAt(pins, count, x, y)
    for i = 0, count - 1 do
        if pins[i] and Near(pins[i].x, x, 0.01) and Near(pins[i].y, y, 0.01) then return pins[i] end
    end
end
local function PictureOf(pin, list)
    return pin and list[pin.icon - 32 + 30 * pin.overlay]
end
frame = Handy()
pictures = CollectTips(frame, 65534)
all, last = Collect(frame, 1411)
check("HandyNotes: the pins of the plugins you have on", last.count, 2)
local book, trainer = PinAt(all, last.count, 42.5, 69), PinAt(all, last.count, 60, 70)
check("a plain picture: its file, whole, white, at HandyNotes' scale", PictureOf(book, pictures),
    "h:1.50;" .. BOOK .. ",0.0000,1.0000,0.0000,1.0000,ffffffff,1.00,n")
check("a Frost plugin's: its glow, the ring HandyNotes draws, and the art round inside", PictureOf(trainer, pictures),
    "h:1.25;1121272,0.5000,0.7500,0.0000,0.2500,bf4dffe6,1.70,a;4556093,0.1070,0.1310,0.5560,0.6040,bf4dffff,1.00,n;"
    .. "136249,0.0800,0.9200,0.0800,0.9200,ffffffff,0.74,r")
texts = CollectTips(frame, 1411)
check("its tooltip as the plugin writes it, without click hints, the map's place or its header",
    book and texts[book.tip], "Arcanic Systems Manual\nNot collected\nZeppelin to Undercity: Tirisfal Glades\nDeparts in: ~4:08"
    .. "\nNeck: Scholarly Pendant (10 books)\nWoW Forever")
check("a plugin that writes no tooltip: its name", trainer and texts[trainer.tip], "Trainers")
check("the tooltip isn't left on screen", world.tip.shown, false)
all, last = Collect(frame, 1414)
check("a zone's pin a plugin puts on the continent, placed there", last.count == 1 and Near(all[0].x, 60, 0.01)
    and Near(all[0].y, 50, 0.01), true)
SlashCmdList.SIDEMAP("info")
check("/sidemap info counts HandyNotes' pins", world.said[#world.said]:find("HandyNotes: 2 pins here, 3 on 3 maps", 1, true) ~= nil,
    true)
HandyNotes.db.profile.enabledPlugins.Off = true
HandyNotes:UpdatePluginMap("HandyNotes_NotifyUpdate", "Off")
for _ = 1, 30 do Tick(frame, 0.1) end
all, last = Collect(frame, 1411)
check("a plugin switched on in HandyNotes shows", last.count, 3)
HandyNotes.db.profile.enabled = false
for _ = 1, 30 do Tick(frame, 0.1) end
all, last = Collect(frame, 1411)
check("HandyNotes switched off: none", last.count, 0)

frame = Handy({ tooltipUp = true })
texts = CollectTips(frame, 1411)
local shown = {}
for _, text in pairs(texts) do shown[#shown + 1] = text end
table.sort(shown)
check("no tooltip read while yours is up", table.concat(shown, ","), "Books,Trainers")
world.tip.shown = false
for _ = 1, 30 do Tick(frame, 0.1) end
texts = CollectTips(frame, 1411)
check("then it is", texts[0], "Arcanic Systems Manual\nNot collected\nZeppelin to Undercity: Tirisfal Glades\nDeparts in: ~4:08"
    .. "\nNeck: Scholarly Pendant (10 books)\nWoW Forever")
frame = Handy({ combat = true })
texts = CollectTips(frame, 1411)
check("nor in combat", texts[0], "Books")

-- A plugin you have on for dungeon doors, or for boats, zeppelins, trams and portals, shows them by its own filters:
-- the app is told, and leaves SideMap's own off. Without one, SideMap's own.
local function Told(plugins, enabled)
    local made = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0, handy = { enabled = enabled, plugins = plugins } })
    for _ = 1, 30 do Tick(made, 0.1) end
    local said = {}
    for _, text in pairs(CollectTips(made, 65533)) do
        if text == "doors 1" or text == "travel 1" then said[#said + 1] = text end
    end
    table.sort(said)
    return table.concat(said, ",")
end
check("no plugin for doors or travel: SideMap's own", Told({ Books = { nodes = {} } }), "")
check("DungeonRaidLocations on: its doors", Told({ DungeonRaidLocationsForever = { nodes = {} } }), "doors 1")
check("WoW Forever on: its doors", Told({ WoWForever = { nodes = {} } }), "doors 1")
check("DungeonRaidLocations off: SideMap's", Told({ DungeonRaidLocationsForever = { off = true, nodes = {} } }), "")
check("Traveler on: its boats, zeppelins, trams and portals", Told({ Traveler = { nodes = {} } }), "travel 1")
check("HandyNotes off: SideMap's own", Told({ Traveler = { nodes = {} }, WoWForever = { nodes = {} } }, false), "")

local many = {}
for i = 1, 35 do many[i] = { Coord(i / 100, 0.5), nil, 140000 + i, 1 } end
frame = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0, children = { { mapID = 1411 } },
    handy = { plugins = { Many = { nodes = { [1411] = many } } } } })
for _ = 1, 30 do Tick(frame, 0.1) end
pictures = CollectTips(frame, 65534)
all, last = Collect(frame, 1411)
local right = 0
for i = 0, last.count - 1 do
    if PictureOf(all[i], pictures) == ("h:1.00;%d,0.0000,1.0000,0.0000,1.0000,ffffffff,1.00,n"):format(
        140000 + math.floor(all[i].x + 0.5)) then right = right + 1 end
end
check("past 30 pictures, the overlay bits count thirties", right, 35)

-- Dungeon maps: ForeverDungeonJournal's map of the dungeon you're in (the game has none on Forever), for the app
local PATCH = "Interface\\AddOns\\ForeverDungeonJournal\\Media\\MapPatches\\TheDeadmines1_s1"
local JOURNAL = {
    DUNGEON_MAPS = { ["The Deadmines"] = {
        floors = {
            { uiMapID = 291, tiles = "Interface\\WorldMap\\TheDeadmines\\TheDeadmines1_",
                patches = { { tex = PATCH, x0 = 0.3313, y0 = 0.5898, x1 = 0.3653, y1 = 0.6407 } } },
            { texture = "Interface\\AddOns\\ForeverDungeonJournal\\Media\\Maps\\TheDeadmines2", texRight = 1002 / 1024,
                texBottom = 668 / 1024 },
        },
        entrance = { floor = 1, x = 0.35308, y = 0.16042, angle = 180 },
        bosses = { { name = "Rhahk'Zor", floor = 1, x = 0.43, y = 0.5 }, { name = "Edwin VanCleef", floor = 2, x = 0.6, y = 0.2 },
            { name = "Cookie", x = 0.7, y = 0.7 }, { name = "Mr. Smite", x = 0.2, y = 0.3 },
            { name = "Sneed", npcID = 643, x = 0.5, y = 0.6 } },
    } },
    -- Its bosses' looks, and the portraits it ships for some
    DB = { ["The Deadmines"] = { bosses = { { name = "Rhahk'Zor", npcID = 644 }, { name = "Edwin VanCleef", displayID = 2029 },
        { name = "Cookie", customIcon = "Interface\\AddOns\\ForeverDungeonJournal\\Media\\CookiePortrait.tga" },
        { name = "Mr. Smite", npcID = 646 } } } },
    STATIC_DISPLAY_IDS = { [643] = 7124, [644] = 7314, [646] = 9999 },
    BAKED_PORTRAITS = { [7124] = true, [7314] = true, [2029] = 2 },
    CurrentDungeon = function() return world.instance and "The Deadmines" or nil end,
    SavedMapFloor = function() return 2 end,
}
local PORTRAITS = "Interface\\AddOns\\ForeverDungeonJournal\\Media\\Portraits\\"
frame = Load({ instance = true, facing = 0, journal = JOURNAL })
for _ = 1, 8 do Tick(frame, 0.6) end
local dungeon = CollectTips(frame, 65531)
check("in a dungeon: its name first", dungeon[0], "dungeon The Deadmines")
check("the floor the journal's map last showed", dungeon[1], "start 2")
check("a floor of the game's tiles", dungeon[2], "floor 1 tiles Interface\\WorldMap\\TheDeadmines\\TheDeadmines1_")
check("the journal's patch on it", dungeon[3], "patch 1 0.3313 0.5898 0.3653 0.6407 1.00 " .. PATCH)
check("a floor of the journal's own picture, cropped", dungeon[4],
    "floor 2 picture 0.9785 0.6523 Interface\\AddOns\\ForeverDungeonJournal\\Media\\Maps\\TheDeadmines2")
check("its bosses on their floors, each with the portrait the journal ships for its look",
    tostring(dungeon[5]) .. "|" .. tostring(dungeon[6]),
    "boss 1 0.4300 0.5000 " .. PORTRAITS .. "7314 Rhahk'Zor|boss 2 0.6000 0.2000 " .. PORTRAITS .. "128\\2029 Edwin VanCleef")
check("or its own icon, the ending left off", dungeon[7],
    "boss 1 0.7000 0.7000 Interface\\AddOns\\ForeverDungeonJournal\\Media\\CookiePortrait Cookie")
check("none for a look it only draws live", dungeon[8], "boss 1 0.2000 0.3000 - Mr. Smite")
check("a boss of the map's alone, by its npc", dungeon[9], "boss 1 0.5000 0.6000 " .. PORTRAITS .. "7124 Sneed")
check("and its entrance", dungeon[10], "entrance 1 0.3531 0.1604")
check("nothing more", dungeon[11], nil)
world.instance, world.map, world.x, world.y = false, 1429, 0.5, 0.5
local left, emptied = Slots(frame, 65531), false
for _ = 1, 50 do
    local slot = left()
    if slot and slot.tip.count == 0 then emptied = true break end
end
check("out of it again: the list goes out empty", emptied, true)
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, journal = JOURNAL })
for _ = 1, 8 do Tick(frame, 0.6) end
check("out of a dungeon: none sent", Slots(frame, 65531)(), nil)
frame = Load({ instance = true, facing = 0 })
for _ = 1, 8 do Tick(frame, 0.6) end
check("without the journal: none sent", Slots(frame, 65531)(), nil)

-- Load speed
-- Ten updates a second, even when frames don't divide a tenth evenly
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0 })
local sends, lastCounter = 0, nil
for _ = 1, 600 do -- 10 seconds at 60 frames a second
    Tick(frame, 1 / 60)
    local update = Decode(frame)
    if update and update.counter ~= lastCounter then sends, lastCounter = sends + 1, update.counter end
end
check("ten updates a second at 60 frames a second", sends >= 99 and sends <= 101, true)

-- The lists (pictures, icon choices, your level, explored) go ahead of other maps: the app needs them to draw yours
local function Busy()
    local client = { map = 1454, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {}, manualFrames = {} },
        level = 20, children = {}, explored = {} }
    for m = 1, 8 do
        client.children[m] = { mapID = 1400 + m }
        client.explored[1400 + m] = { { textureWidth = 256, textureHeight = 256, offsetX = m, offsetY = m } }
    end
    return client
end
frame = Load(Busy())
for m = 1, 8 do
    for i = 1, 30 do QuestiePin(5000 + m * 100 + i, 1400 + m, i * 3, 50, 1, { title = "A quest with a longish name " .. i }) end
end
for i = 1, 20 do TownsfolkPin("Bags", 6000 + i, 1454, i * 4, 40, 200000 + i, "Merchant " .. i .. " (Bags)") end
local listsDone, otherFirst, pieces, have = {}, nil, { [65534] = {}, [65532] = {} }, { [65534] = {}, [65532] = {} }
for n = 1, 300 do
    Tick(frame, 0.1)
    for _, slot in ipairs(Decode(frame).slots) do
        local s = slot.subject
        if pieces[s] and slot.tip.count > 0 then
            have[s][slot.tip.index] = Piece(pieces[s], slot.tip) or have[s][slot.tip.index]
            local whole = 0
            for _ in pairs(have[s]) do whole = whole + 1 end
            if whole == slot.tip.count and not listsDone[s] then listsDone[s] = n end
        end
        if s ~= 1454 and s < 65532 and not otherFirst then otherFirst = n end
    end
end
check("the pictures are in before any other map's pins start", listsDone[65534] and otherFirst
    and listsDone[65534] <= otherFirst, true)
check("and the explored pieces", listsDone[65532] and otherFirst and listsDone[65532] <= otherFirst, true)

-- Text where pins would go: a list has no pins, so its slots carry 40 bytes of text
frame = Load(Busy())
local slot = Next(frame, 65532)
check("a list's slot carries 40 bytes of text", slot.first == TEXT and #slot.tip.chunk, 40)

-- A map's tips go 40 bytes at a time once its pins are out
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
for i = 1, 3 do QuestiePin(7000 + i, 1429, i * 10, 50, 6, { title = string.rep("Long quest name " .. i .. " ", 8) }) end
local forms, nextSlot = {}, Slots(frame, 1429)
for _ = 1, 5 do forms[#forms + 1] = nextSlot().first == TEXT and "text" or "pins" end
check("one slot of pins, then text in their place", table.concat(forms, " "), "pins text text text text")
texts = CollectTips(frame, 1429)
check("and the tips come through whole", texts[0], string.rep("Long quest name 1 ", 8))

-- Picture numbers stay put: a new picture goes on the end, and the list keeps its set as it grows
frame = Load({ map = 1454, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {}, manualFrames = {} } })
TownsfolkPin("Bags", 3314, 1454, 50, 70, 133634, "Urtharo (Weapon Merchant)")
TownsfolkPin("Meeting Stones", 178884, 1454, 60, 40, "Interface\\AddOns\\Questie\\Icons\\mstone.blp", "Meeting Stone",
    { spawnType = "object" })
local before, firstTip = CollectTips(frame, 65534)
TownsfolkPin("Repair", 3315, 1454, 55, 55, "Interface\\Minimap\\tracking\\repair", "Grunt (Armorer)")
for _ = 1, 4 do Tick(frame, 0.6) end
local after, lastTip = CollectTips(frame, 65534)
check("a new picture leaves the others' numbers alone", after[2] .. " " .. after[3], before[2] .. " " .. before[3])
check("and goes on the end", after[4], "g:Interface\\Minimap\\tracking\\repair")
check("the list keeps its set as it grows", lastTip.set, firstTip.set)

-- ... and from one session to the next, so the app's pictures stay right across a reload
local saved = SideMapDB
frame = Load({ map = 1454, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {}, manualFrames = {} }, saved = saved })
TownsfolkPin("Repair", 3315, 1454, 55, 55, "Interface\\Minimap\\tracking\\repair", "Grunt (Armorer)")
local again = CollectTips(frame, 65534)
check("picture numbers are kept for the next session", again[4] .. " " .. again[3], after[4] .. " " .. after[3])

-- When all 120 are taken, a new picture takes the number of one no longer in use
local plenty = {}
for i = 1, 118 do plenty[i] = { Coord(i / 200, 0.5), nil, 150000 + i, 1 } end
frame = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0, children = { { mapID = 1411 } },
    handy = { plugins = { Many = { nodes = { [1411] = plenty } } } } })
for _ = 1, 8 do Tick(frame, 0.6) end
local full = CollectTips(frame, 65534)
local gone = full[119]
plenty[118] = { Coord(0.9, 0.5), nil, 159999, 1 }
HandyNotes:UpdatePluginMap("HandyNotes_NotifyUpdate", "Many")
for _ = 1, 8 do Tick(frame, 0.6) end
local reused = CollectTips(frame, 65534)
check("a full list reuses the number of a picture no longer shown", gone ~= reused[119]
    and reused[119] == "h:1.00;159999,0.0000,1.0000,0.0000,1.0000,ffffffff,1.00,n", true)

-- Each map's sets start at a number of their own, so after a reload the app can't take a new set for one it has
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
local starts = {}
for m = 1, 5 do QuestiePin(8000 + m, 1430 + m, 50, 50, 6) end
QuestiePin(8000, 1429, 50, 50, 6)
for m = 1, 5 do starts[Next(frame, 1430 + m).set] = true end
local distinct = 0
for _ in pairs(starts) do distinct = distinct + 1 end
check("maps' first sets don't all start at the same number", distinct > 1, true)

-- HandyNotes is read several maps an update while time allows, your map first
local cheap = { [1411] = { { Coord(0.3, 0.3), nil, 136065, 1 } } }
frame = Load({ map = 1411, x = 0.5, y = 0.5, facing = 0,
    children = { { mapID = 1415 }, { mapID = 1416 }, { mapID = 1417 }, { mapID = 1418 }, { mapID = 1411 } },
    handy = { cost = 1, plugins = { One = { nodes = cheap } } } })
Tick(frame, 0.1)
SlashCmdList.SIDEMAP("info")
check("a millisecond a map, 2 an update: two maps an update, your map first",
    world.said[#world.said]:find("HandyNotes: 1 pins here, 1 on 2 maps read (4 to read)", 1, true) ~= nil, true)

-- Switches: what the app shows from Questie, HandyNotes and OpenMap, each off as if it weren't there
local function Flag(flags, bit) return math.floor(flags / bit) % 2 == 1 end
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, questie = { questIdFrames = {} } })
QuestiePin(7, 1429, 48.9, 36.4, 1, { title = "Kobold Camp Cleanup" })
world.onMap[1429] = { { questID = 7, x = 0.5, y = 0.5 } }
all, last = Collect(frame, 1429)
check("Questie on: its pin and no marker", last.count == 1 and all[0].icon, 1)
check("OpenMap loaded and on: no flag", Flag(last.flags, 128), false)
SlashCmdList.SIDEMAP("questie")
check("/sidemap questie is saved", SideMapDB.noQuestie, true)
check("and says so", world.said[#world.said]:find("Questie off") ~= nil, true)
for _ = 1, 4 do Tick(frame, 0.6) end
all, last = Collect(frame, 1429)
check("Questie off: Blizzard's marker instead, as without Questie", last.count == 1 and all[0].icon, 62)
check("and the app is told", Flag(last.flags, 64), true)
SlashCmdList.SIDEMAP("questie")
for _ = 1, 4 do Tick(frame, 0.6) end
all, last = Collect(frame, 1429)
check("/sidemap questie again: its pins back", all[0].icon, 1)
SlashCmdList.SIDEMAP("openmap")
check("/sidemap openmap is saved", SideMapDB.noOpenMap, true)
Tick(frame, 0.1)
check("OpenMap off: the app is told to draw the game's map", Flag(Decode(frame).flags, 128), true)
SlashCmdList.SIDEMAP("openmap")
Tick(frame, 0.1)
check("/sidemap openmap again: OpenMap's map", Flag(Decode(frame).flags, 128), false)
frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0, addons = {} })
Tick(frame, 0.1)
check("OpenMap not loaded in game: the game's map", Flag(Decode(frame).flags, 128), true)

frame = Handy()
SlashCmdList.SIDEMAP("handynotes")
check("/sidemap handynotes is saved", SideMapDB.noHandyNotes, true)
for _ = 1, 30 do Tick(frame, 0.1) end
all, last = Collect(frame, 1411)
check("HandyNotes off: its pins go", last.count, 0)
SlashCmdList.SIDEMAP("hn")
for _ = 1, 30 do Tick(frame, 0.1) end
all, last = Collect(frame, 1411)
check("/sidemap hn: back", last.count, 2)

frame = Load({ map = 1429, x = 0.5, y = 0.5, facing = 0 })
SlashCmdList.SIDEMAP("questy")
check("a word /sidemap doesn't know leaves the strip on", frame.shown, true)
check("and lists what it knows", world.said[#world.said]:find("questie", 1, true) ~= nil
    and world.said[#world.said]:find("openmap", 1, true) ~= nil, true)
Tick(frame, 0.1)
SlashCmdList.SIDEMAP(" Info ")
check("case and spaces don't matter", world.said[#world.said - 1]:find("map 1429") ~= nil, true)

say(failures == 0 and "ALL PASS" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
