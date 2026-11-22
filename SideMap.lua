-- Feeds the SideMap app on a side monitor: your map, position, facing and Questie's map pins.  /sidemap hides or
-- shows it.
--   It draws a thin strip of colored blocks along the top edge, in the top left corner, ten times a second.
--   The SideMap app (Windows) reads the strip off the screen and draws the map with your arrow and the pins. Nothing
--   comes back into the game.
--   The pins are the ones Questie has drawn on the world map, for every map, already clustered, colored and hidden
--   by Questie's own settings, so you can browse other maps in the app. A quest Questie would show but has no pins
--   for on a map gets Blizzard's quest marker instead; one Questie hides (untracked, when it's set to) gets none. Each update is about one map: your own while it has something new, then
--   other maps one at a time, then yours every other update and the rest in turn. Three pins ride along with each
--   update, so your map's pins arrive in a few seconds and every map's within a minute or two.
--   Each pin points at a tip: its quest's name, and for an objective the game's progress line, like
--   "1/10 Boar Meat". Tips go a part at a time, a changed one first, so progress shows in the app within a second.
--   /sidemap info prints what the strip is sending.
-- Alt+Z doesn't hide the strip: the app would lose you.

local BLOCK = 4 -- physical pixels per block side: the app reads the middle pixel, clear of edge blending
local RATE = 0.1 -- seconds between updates: the app reads ten times a second
local PIN_REFRESH = 0.5 -- seconds between rereading your map's pins: going through them every update is waste
local FULL_EVERY = 4 -- every 4th reread takes in every map, so other maps are at most 2 seconds old
local MARKER_MAPS = 4 -- maps whose Blizzard markers each full reread asks the game for, in turn
local AZEROTH = 947 -- the world map, whose maps are the ones asked about for Blizzard's markers
local ICONS = 65535 -- no map: the number Questie's pin pictures go out under, as if they were a map's tips
local PICTURES = 65534 -- no map either: the pictures Questie's townsfolk pins use, in their numbered order
local PLAYER = 65533 -- nor this: your level and Fishing rank, for the app's zone levels and fishing on hover
local EXPLORED = 65532 -- nor this: the pieces of each zone's map you've explored, for the app to shade the rest
local SPECIAL = { [ICONS] = true, [PICTURES] = true, [PLAYER] = true, [EXPLORED] = true }
local VERSION = 5 -- the strip's layout, so the app can tell when it's talking to an addon it doesn't know
local LEVELS = { 0, 85, 170, 255 } -- 2 bits per color channel: colors arrive up to 8 off on Forever, these survive it
local SYNC = { { 255, 255, 255 }, { 0, 0, 0 }, { 255, 255, 255 }, { 0, 0, 0 } } -- the app finds the strip by this
local CALIBRATION = { { 0, 0, 0 }, { 85, 85, 85 }, { 170, 170, 170 }, { 255, 255, 255 } } -- the app reads data against these as they arrive
local PINS_PER_UPDATE = 3
local PIN_BYTES = 8 -- x (2), y (2), kind, color (2), tip
local MAX_PINS = 1000 -- a map's most, its count in two bytes: the Barrens alone has over 255. More would take minutes
local MAX_TIPS = 255 -- the tip number travels in one byte
local TIP_CHUNK = 16 -- bytes of tip text per update
local TIP_MOST = 15 * TIP_CHUNK -- a tip's longest: its part number and part count share a byte
-- 10 about you, the map this update is about (2), 5 of pin header, the pins, 4 of tip header, the tip text, the
-- checksum
local BYTES = 12 + 5 + PINS_PER_UPDATE * PIN_BYTES + 4 + TIP_CHUNK + 1
local DATA_BLOCKS = math.ceil(BYTES * 8 / 6) -- 6 bits a block, the last bits zero

-- Flag bits, sent in one byte
local IN_COMBAT = 1
local DEAD = 2
local IN_INSTANCE = 4
local NO_POSITION = 8 -- the game gives no position here (instances, some boats and zeppelins)
local HIDDEN_POSITION = 16 -- the game hid the position as a secret value
local NO_FACING = 32
local NO_QUESTIE = 64 -- Questie isn't loaded, or keeps its pins somewhere this addon doesn't know

-- Pin kinds beyond Questie's own icon numbers (1-24, Questie.ICON_TYPE_*)
local BLIZZARD_MARKER = 62 -- a quest Questie has no pins for here, at Blizzard's marker
local BLIZZARD_MARKER_DONE = 63
local TOWNSFOLK = 32 -- 32-61: one of Questie's townsfolk pins (vendors, trainers ...), drawn with picture n - 32
local TOWNSFOLK_PICTURES = 30
local CORPSE = 31 -- your corpse, while you're a ghost
local LOOT_OVERLAY, OBJECT_OVERLAY = 1, 2 -- the small bag or cog Questie puts on quests started by an item or object

-- SideMapDB, set up when the game hands over the saved variables (ADDON_LOADED):
--   hidden = true while /sidemap has the strip turned off
local db

local strip = CreateFrame("Frame", "SideMapStrip", nil) -- no parent, so Alt+Z doesn't hide it
strip:SetFrameStrata("TOOLTIP")
strip:SetPoint("TOPLEFT", 0, 0)

local fixed = {}
for _, list in ipairs({ SYNC, CALIBRATION }) do
    for _, rgb in ipairs(list) do fixed[#fixed + 1] = rgb end
end

local blocks = {}
for i = 1, #fixed + DATA_BLOCKS do
    local tex = strip:CreateTexture(nil, "OVERLAY")
    tex:SetSize(BLOCK, BLOCK)
    tex:SetPoint("TOPLEFT", (i - 1) * BLOCK, 0)
    tex:SetSnapToPixelGrid(false)
    tex:SetTexelSnappingBias(0)
    blocks[i] = tex
end

local function Paint(i, rgb)
    blocks[i]:SetColorTexture(rgb[1] / 255, rgb[2] / 255, rgb[3] / 255)
end

for i, rgb in ipairs(fixed) do Paint(i, rgb) end

-- One UI unit becomes one physical pixel, so every block lands on whole pixels.
local function Fit()
    local _, height = GetPhysicalScreenSize()
    strip:SetScale(768 / height)
    strip:SetSize(#blocks * BLOCK, BLOCK)
end

local function Say(text)
    print("|cffffd24dSideMap:|r " .. text)
end

local function Secret(value)
    return issecretvalue and issecretvalue(value)
end

local sent = { counter = 0, map = 0, x = 0, y = 0, facing = 0, flags = 0 }

-- What the game says about you right now, as the strip's numbers.
local function Read()
    local flags = 0
    if InCombatLockdown() then flags = flags + IN_COMBAT end
    if UnitIsDeadOrGhost("player") then flags = flags + DEAD end
    if IsInInstance() then flags = flags + IN_INSTANCE end

    local map, x, y = C_Map.GetBestMapForUnit("player"), 0, 0
    if Secret(map) then
        map, flags = 0, flags + HIDDEN_POSITION
    elseif not map then
        map, flags = 0, flags + NO_POSITION
    else
        local pos = C_Map.GetPlayerMapPosition(map, "player")
        local px, py
        if pos then px, py = pos:GetXY() end
        if Secret(px) or Secret(py) then
            flags = flags + HIDDEN_POSITION
        elseif not px then
            flags = flags + NO_POSITION
        else
            x, y = math.floor(px * 65535 + 0.5), math.floor(py * 65535 + 0.5)
        end
    end

    -- Facing is radians counterclockwise from north; the strip sends 256ths of a turn.
    local radians, facing = GetPlayerFacing(), 0
    if Secret(radians) or not radians then
        flags = flags + NO_FACING
    else
        facing = math.floor(radians / (2 * math.pi) * 256 + 0.5) % 256
    end

    sent.counter = (sent.counter + 1) % 256
    sent.map, sent.x, sent.y, sent.facing, sent.flags = map, x, y, facing, flags
end

----------------------------------------------------------------------------------------------------------------------
-- Pins

-- Every map with pins is a subject the strip sends about, with where the strip is in sending it round. Your own map
-- always is one, pins or not, so the app learns when it has none.
--   set: moves on when the pin list changes, so the app starts collecting it again
--   due: updates still needed to send every pin and tip of a new set once; while above 0, the map goes ahead
--   tips: texts, stamps (each moves on when its text changes, so the app never mixes parts of old and new text),
--   queue (changed tips, sent ahead of the round), and where the round is
local subjects = {}
local order = {} -- the subjects' map IDs as first seen: the background round goes through them
local round = 0 -- where the background round is in order
local turn = 0 -- with nothing new anywhere, every other update goes to your map
local questieFound = false
local pinsAge = PIN_REFRESH -- seconds since the pins were last read: read on the first update
local passes = 0 -- pin reads so far: every FULL_EVERY-th one reads every map, the rest only yours
local readMap = -1 -- your map at the last read: a new one is read straight away
local known -- every map under Azeroth, for Blizzard's markers; read once
local markerNext = 0 -- where the round of reading Blizzard's markers on other maps is
local markers = {} -- map ID = Blizzard's quest markers there, as last read
local diedAt -- where you last died ({ map, x, y }), for when the game gives no place for your corpse
local taxis = {} -- map ID = the flight points the game lists there, as last read
local charDb -- SideMapCharDB: flights = { [flight point's name] = true } this character's flight masters listed as learned
-- The game's pictures for your map pin and a flight point that names none (atlases): always in the pictures list.
-- A flight point's own is the atlas the game names for it, as EllesmereUI's Map Markers draws it.
local MAP_PIN_PICTURE = "a:waypoint-mappin-untracked"
local FLIGHT_PICTURE = "a:flightmaster"
local LEARNED = { CURRENT = true, REACHABLE = true, UNREACHABLE = true } -- a flight master's kinds of learned node
local pictures = { list = {}, number = {} } -- the townsfolk pins' pictures, as of the last full pass: in order, and
                                            -- each one's number

-- One of Questie's modules, or nil when Questie isn't loaded.
local function QuestieModule(name)
    if type(QuestieLoader) ~= "table" or type(QuestieLoader.ImportModule) ~= "function" then return nil end
    local ok, module = pcall(QuestieLoader.ImportModule, QuestieLoader, name)
    return ok and type(module) == "table" and module or nil
end

-- Questie's map module, read only: its tables are looked at, never changed.
local function QuestieMap()
    local map = QuestieModule("QuestieMap")
    return map and type(map.questIdFrames) == "table" and map or nil
end

-- Whether Questie shows a quest's pins at all. It doesn't for a quest you don't track, when its "Hide icons of
-- untracked quests" is on, and then Blizzard's marker mustn't show it either. Asks Questie's own check, which only
-- reads; without Questie, every quest shows.
local function QuestieShows(questId)
    local quest = QuestieModule("QuestieQuest")
    if not quest or type(quest.ShouldShowQuestNotes) ~= "function" then return true end
    local ok, shows = pcall(quest.ShouldShowQuestNotes, quest, questId)
    return not ok or shows ~= false
end

-- The picture Questie draws for each pin type, as your Questie options set it (Questie.usedIcons): the app draws the
-- same. As tips, "<type> <file>" ("1 node": kill objectives as dots), sent as if they were a map's under the number
-- ICONS. Only pictures from Questie's Icons folder; for any other the app keeps the default.
local function IconChoices()
    local used = type(Questie) == "table" and Questie.usedIcons
    if type(used) ~= "table" then return nil end
    local texts = {}
    for icon = 1, 63 do
        local file = type(used[icon]) == "string" and used[icon]:match("[Qq]uestie[\\/][Ii]cons[\\/]([%w_]+)%.%a+$")
        if file then texts[#texts + 1] = icon .. " " .. file end
    end
    return texts
end

-- Your level and Fishing rank, as tips: "level 23", "fishing 150" (none without Fishing). WoW Forever has the skill by
-- its ID; older clients only as a skill line, found by the spell's name.
local FISHING_SKILL, FISHING_SPELL = 356, 7620
local function PlayerTips()
    local texts = {}
    local level = type(UnitLevel) == "function" and UnitLevel("player")
    if type(level) == "number" and not Secret(level) and level > 0 then texts[#texts + 1] = "level " .. level end
    local rank
    local byId = C_SkillInfo and C_SkillInfo.GetSkillLineInfoByID
    if byId then
        local ok, info = pcall(byId, FISHING_SKILL)
        if ok and type(info) == "table" and type(info.rank) == "number" and not Secret(info.rank) then rank = info.rank end
    end
    if not rank and type(GetNumSkillLines) == "function" and type(GetSkillLineInfo) == "function" then
        local name = type(GetSpellInfo) == "function" and GetSpellInfo(FISHING_SPELL)
        for i = 1, GetNumSkillLines() do
            local skill, header, _, skillRank = GetSkillLineInfo(i)
            if name and not header and skill == name then rank = skillRank break end
        end
    end
    if type(rank) == "number" and rank > 0 then texts[#texts + 1] = "fishing " .. rank end
    return texts
end

-- The pieces of each zone's map you've explored, one tip a zone: "<map> <piece> <piece> ...", each piece its width,
-- height and place on the zone's art ("w.h.x.y", in base 36 to keep it short). A zone with none still says so, so the
-- app shades all of it; a long one goes in several tips. Made again when the game says you've explored somewhere.
local explored
local function Base36(n)
    local digits, out = "0123456789abcdefghijklmnopqrstuvwxyz", ""
    n = math.max(0, math.floor(n))
    repeat
        local d = n % 36
        out = digits:sub(d + 1, d + 1) .. out
        n = math.floor(n / 36)
    until n == 0
    return out
end
local function ExploredTips()
    local texts = {}
    local ok, zones = pcall(C_Map.GetMapChildrenInfo, AZEROTH, 3, true) -- 3: zones (cities too), every continent
    if not ok or type(zones) ~= "table" or not C_MapExplorationInfo then return texts end
    local ids = {}
    for _, info in ipairs(zones) do
        if type(info) == "table" and type(info.mapID) == "number" then ids[#ids + 1] = info.mapID end
    end
    table.sort(ids)
    for _, map in ipairs(ids) do
        local got, pieces = pcall(C_MapExplorationInfo.GetExploredMapTextures, map)
        local line = tostring(map)
        for _, info in ipairs(got and type(pieces) == "table" and pieces or {}) do
            local w, h, x, y = info.textureWidth, info.textureHeight, info.offsetX, info.offsetY
            if type(w) == "number" and type(h) == "number" and type(x) == "number" and type(y) == "number" then
                local piece = Base36(w) .. "." .. Base36(h) .. "." .. Base36(x) .. "." .. Base36(y)
                if #line + 1 + #piece > TIP_MOST then
                    texts[#texts + 1] = line
                    line = tostring(map)
                end
                line = line .. " " .. piece
            end
        end
        texts[#texts + 1] = line
    end
    for i = #texts, MAX_TIPS + 1, -1 do texts[i] = nil end
    return texts
end

local function Channel(value) -- 0..1 to 0..255
    return math.floor(math.max(0, math.min(1, value or 1)) * 255 + 0.5)
end

-- One pin as 8 bytes: x, y, kind (icon number plus overlay bits), color as 5-6-5 bits, tip number.
local function Pin(spot, tip)
    local px, py = math.floor(spot.x / 100 * 65535 + 0.5), math.floor(spot.y / 100 * 65535 + 0.5)
    local color = math.floor(Channel(spot.r) / 8) * 2048 + math.floor(Channel(spot.g) / 4) * 32
        + math.floor(Channel(spot.b) / 8)
    return { math.floor(px / 256), px % 256, math.floor(py / 256), py % 256, spot.overlay * 64 + spot.icon,
        math.floor(color / 256), color % 256, tip }
end

-- Game text as plain text: no color codes, pictures or line breaks.
local function Plain(text)
    if type(text) ~= "string" or Secret(text) then return "" end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:]*:", ""):gsub("|r", "")
    text = text:gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|n", " "):gsub("[\r\n]", " ")
    return text
end

-- Cuts text to at most this many bytes, never inside a letter.
local function Cut(text, most)
    if #text <= most then return text end
    local cut = most
    while cut > 0 and text:byte(cut + 1) >= 0x80 and text:byte(cut + 1) < 0xC0 do cut = cut - 1 end
    return text:sub(1, cut)
end

-- A quest's name: Questie's, as its tooltips show it, or the game's when Questie has none.
local function Title(questId, quest)
    local name = type(quest) == "table" and quest.name or nil
    if type(name) ~= "string" or name == "" then
        local ok, title = pcall(C_QuestLog.GetTitleForQuestID, questId)
        name = ok and title or nil
    end
    name = Plain(name)
    return name ~= "" and name or ("Quest " .. questId)
end

-- The game's objective rows for a quest in your log, read once per quest per pass.
local function Rows(questId, cache)
    if cache[questId] == nil then
        local ok, rows = pcall(C_QuestLog.GetQuestObjectives, questId)
        cache[questId] = ok and type(rows) == "table" and rows or false
    end
    return cache[questId] or {}
end

-- An objective pin's progress line, worded as Questie's tooltip words it: the game's own line, like
-- "1/10 Boar Meat", or Questie's count and description when the game has none for it.
local function ObjectiveLine(data, rows)
    local objective = data.ObjectiveData
    local row = not objective.IsSourceItem and not objective.IsRequiredSourceItem and rows[data.ObjectiveIndex]
    local text = type(row) == "table" and Plain(row.text) or ""
    if text ~= "" then return text end
    text = Plain(objective.Description)
    if type(objective.Needed) == "number" and type(objective.Collected) == "number" then
        text = objective.Collected .. "/" .. objective.Needed .. " " .. text
    end
    return text
end

-- A tip's text: the quest's name, then its progress line when there is one.
local function TipText(title, line)
    return Cut(line ~= "" and (title .. "\n" .. line) or title, TIP_MOST)
end

local function Overlay(data)
    local starter = data and data.StarterType
    if starter == "itemFromMonster" or starter == "itemFromObject" then return LOOT_OVERLAY end
    if starter == "Object" then return OBJECT_OVERLAY end
    return 0
end

-- A townsfolk pin's picture, as the app finds it: "q:<name>" from Questie's Icons folder, "g:<path>" a game texture
-- ("Interface\Minimap\tracking\flightmaster"), "f:<number>" a game file by ID. Nil for anything else.
local function Picture(icon)
    if type(icon) == "number" then return "f:" .. icon end
    if type(icon) ~= "string" then return nil end
    local own = icon:match("[Qq]uestie[\\/][Ii]cons[\\/]([%w_]+)%.%a+$")
    if own then return "q:" .. own end
    if icon:match("^[Ii]nterface[\\/][%w_\\/%-]+$") then return "g:" .. icon end
    return nil
end

-- A townsfolk pin's tip: the name, then the role Questie gives it ("Doras (Wind Rider Master)").
local function TownsfolkText(data)
    local tip = type(data.ManualTooltipData) == "table" and data.ManualTooltipData.Title or data.Name
    local title = Plain(tip)
    local name, role = title:match("^(.-) %((.+)%)$")
    return TipText(name or title, role or "")
end

-- Every map under Azeroth, for reading Blizzard's markers on maps you aren't on.
-- A flight point's picture: the atlas the game names for it, or the flight master's.
local function FlightPicture(node)
    local atlas = node.atlasName
    if type(atlas) == "string" and not Secret(atlas) and atlas:match("^[%w_%-!%.]+$") then return "a:" .. atlas end
    return FLIGHT_PICTURE
end

-- A position the game hands over: a table with x and y (or GetXY), as 0 to 1; nil for anything else.
local function Position(at)
    if type(at) ~= "table" then return nil end
    local x, y = at.x, at.y
    if (x == nil or y == nil) and type(at.GetXY) == "function" then x, y = at:GetXY() end
    if type(x) == "number" and type(y) == "number" and not Secret(x) and not Secret(y) then return x, y end
end

local function CorpseOn(map)
    local ok, a, b = pcall(C_DeathInfo.GetCorpseMapPosition, map)
    if not ok then return nil end
    local x, y
    if type(a) == "table" then -- a position (x, y), as a rule
        x, y = a.x, a.y
        if (x == nil or y == nil) and a.GetXY then x, y = a:GetXY() end
    elseif type(a) == "number" then
        x, y = a, b
    end
    if type(x) == "number" and type(y) == "number" and not Secret(x) and not Secret(y) and (x > 0 or y > 0) then
        return x, y
    end
end

-- Your corpse while you're a ghost: the map holding it, and where (0 to 1). The game gives it on your map or on one
-- that holds yours; found on a continent, it goes on the zone at that spot. Failing those, where you died.
local function Corpse(playerMap)
    if type(C_DeathInfo) ~= "table" or type(C_DeathInfo.GetCorpseMapPosition) ~= "function" then return nil end
    local ok, ghost = pcall(UnitIsGhost, "player")
    if not ok or Secret(ghost) or ghost ~= true then return nil end
    local map = playerMap
    for _ = 1, 4 do
        if type(map) ~= "number" or map == 0 then break end
        local x, y = CorpseOn(map)
        if x then
            if map ~= playerMap then
                local okZone, zone = pcall(C_Map.GetMapInfoAtPosition, map, x, y)
                zone = okZone and type(zone) == "table" and zone.mapID
                local zx, zy
                if type(zone) == "number" and zone ~= map then zx, zy = CorpseOn(zone) end
                if zx then return zone, zx, zy end
            end
            return map, x, y
        end
        local okInfo, info = pcall(C_Map.GetMapInfo, map)
        map = okInfo and type(info) == "table" and info.parentMapID or nil
    end
    if diedAt then return diedAt.map, diedAt.x, diedAt.y end
end

local function KnownMaps()
    local list = {}
    local ok, children = pcall(C_Map.GetMapChildrenInfo, AZEROTH, nil, true)
    if ok and type(children) == "table" then
        for _, info in ipairs(children) do
            if type(info) == "table" and type(info.mapID) == "number" then list[#list + 1] = info.mapID end
        end
    end
    return list
end

-- The pins Questie shows on every map's world map (only your map's, unless full), plus Blizzard's markers for quests
-- Questie would show but has no pins for there. By map: the spots, each with its tip key, and the tips' texts. A tip
-- is one per quest giver, turn-in, marker or objective, so all the spots of one objective share it.
local function ReadAll(playerMap, full)
    local found, questie = {}, QuestieMap()
    local rows, titles = {}, {} -- read once per quest per pass
    local pinned = {} -- map ID = { quest ID = true } where Questie has pins for it, shown or hidden by its settings
    local function For(map)
        found[map] = found[map] or { spots = {}, texts = {} }
        return found[map]
    end
    local function Add(got, spot, key, text)
        spot.key = key
        got.spots[#got.spots + 1] = spot
        got.texts[key] = got.texts[key] or text()
    end
    local function Shown(frame) -- a world map pin on a map this pass reads
        local map = type(frame) == "table" and frame.UiMapID
        return type(map) == "number" and (full or map == playerMap) and not frame.miniMapIcon and not frame.hidden
            and type(frame.x) == "number" and type(frame.y) == "number" and type(frame.data) == "table"
    end

    -- What the game lists on maps (Blizzard's quest markers, flight points): your map every pass, other maps a few per
    -- full pass, kept from the last time they were read. First, so a flight point's picture is listed this pass.
    local check = { playerMap }
    if full then
        if not known or #known == 0 then known = KnownMaps() end
        for _ = 1, math.min(MARKER_MAPS, #known) do
            markerNext = markerNext % #known + 1
            check[#check + 1] = known[markerNext]
        end
    end
    for _, map in ipairs(check) do
        local ok, onMap = pcall(C_QuestLog.GetQuestsOnMap, map)
        markers[map] = ok and type(onMap) == "table" and onMap or nil
        if type(C_TaxiMap) == "table" and type(C_TaxiMap.GetTaxiNodesForMap) == "function" then
            local okTaxi, nodes = pcall(C_TaxiMap.GetTaxiNodesForMap, map)
            taxis[map] = okTaxi and type(nodes) == "table" and nodes or nil
        end
    end

    -- Townsfolk: the vendors, trainers, flight masters ... you've switched on in Questie's map menu. On a full pass
    -- their pictures are listed afresh first, so every pin has its number.
    local manual = questie and type(questie.manualFrames) == "table" and questie.manualFrames or {}
    local function EachManual(visit)
        for _, byId in pairs(manual) do
            for _, names in pairs(type(byId) == "table" and byId or {}) do
                for _, name in pairs(type(names) == "table" and names or {}) do
                    if Shown(_G[name]) then visit(_G[name]) end
                end
            end
        end
    end
    if full then
        local seen = { [MAP_PIN_PICTURE] = true, [FLIGHT_PICTURE] = true }
        for _, nodes in pairs(taxis) do
            for _, node in ipairs(nodes) do seen[FlightPicture(node)] = true end
        end
        EachManual(function(frame)
            local picture = Picture(frame.data.Icon)
            if picture then seen[picture] = true end
        end)
        local list, number = {}, {}
        for picture in pairs(seen) do list[#list + 1] = picture end
        table.sort(list)
        for i = #list, TOWNSFOLK_PICTURES + 1, -1 do list[i] = nil end
        for i, picture in ipairs(list) do number[picture] = i - 1 end
        pictures.list, pictures.number = list, number
    end
    EachManual(function(frame)
        local data, tex = frame.data, frame.texture or {}
        local n = pictures.number[Picture(data.Icon) or ""]
        if n then
            Add(For(frame.UiMapID), { x = frame.x, y = frame.y, icon = TOWNSFOLK + n, overlay = 0, r = tex.r, g = tex.g,
                b = tex.b }, "townsfolk " .. tostring(data.spawnType) .. " " .. tostring(data.id), function()
                return TownsfolkText(data)
            end)
        end
    end)

    if questie then
        for questId, names in pairs(questie.questIdFrames) do
            for _, name in pairs(names) do
                local frame = _G[name]
                local map = type(frame) == "table" and frame.UiMapID
                if type(map) == "number" and not frame.miniMapIcon then
                    pinned[map] = pinned[map] or {}
                    pinned[map][questId] = true -- a hidden pin is Questie's choice too: a finished objective, say
                end
                if type(map) == "number" and (full or map == playerMap) and not frame.miniMapIcon and not frame.hidden
                    and type(frame.x) == "number" and type(frame.y) == "number" and type(frame.data) == "table" then
                    local got, data, tex = For(map), frame.data, frame.texture or {}
                    local key, objective = questId .. " other", false
                    if data.Type == "available" or data.Type == "complete" then
                        key = questId .. " " .. data.Type
                    elseif type(data.ObjectiveData) == "table" then
                        key, objective = questId .. " objective " .. tostring(data.ObjectiveIndex), true
                    end
                    Add(got, { x = frame.x, y = frame.y, icon = type(data.Icon) == "number" and data.Icon or 0,
                        overlay = Overlay(data), r = tex.r, g = tex.g, b = tex.b }, key, function()
                        titles[questId] = titles[questId] or Title(questId, data.QuestData)
                        return TipText(titles[questId], objective and ObjectiveLine(data, Rows(questId, rows)) or "")
                    end)
                end
            end
        end
    end

    -- Your corpse, on whichever map holds it (read this pass: a map not read now keeps its last pins)
    local corpseMap, cx, cy = Corpse(playerMap)
    if corpseMap and (full or corpseMap == playerMap) then
        Add(For(corpseMap), { x = cx * 100, y = cy * 100, icon = CORPSE, overlay = 0 }, "corpse", function()
            return TipText("Your corpse", "")
        end)
    end


    -- Flight points: your faction's and the neutral ones. Learned is what this character's flight masters have
    -- listed (the game's own "undiscovered" can't be trusted on Forever: OpenMap found it lists every one as found);
    -- before any flight master has been opened, none is marked unlearned.
    local okFaction, faction = pcall(UnitFactionGroup, "player")
    local mine = okFaction and ({ Horde = 1, Alliance = 2 })[faction] or nil
    local flights = charDb and charDb.flights or {}
    for map, nodes in pairs(taxis) do
        if full or map == playerMap then
            for _, node in ipairs(nodes) do
                local x, y = Position(node.position)
                local side = type(node.faction) == "number" and node.faction or 0
                local name = Plain(node.name)
                local n = pictures.number[FlightPicture(node)]
                if x and n and name ~= "" and not name:find("^zz") and x >= 0 and x <= 1 and y >= 0 and y <= 1
                    and (side == 0 or mine == nil or side == mine) then
                    local learned = node.isUndiscovered ~= true and (next(flights) == nil or flights[name] == true)
                    local shade = learned and 1 or 0.45
                    Add(For(map), { x = x * 100, y = y * 100, icon = TOWNSFOLK + n, overlay = 0, r = shade, g = shade,
                        b = shade }, "flight " .. tostring(node.nodeID or name), function()
                        return TipText(name, learned and "Flight point" or "Flight point, not learned")
                    end)
                end
            end
        end
    end

    -- Your map pin (the one Ctrl+click puts on the game's map)
    local okPin, hasPin = pcall(C_Map.HasUserWaypoint)
    if okPin and hasPin == true then
        local okPoint, point = pcall(C_Map.GetUserWaypoint)
        local map = okPoint and type(point) == "table" and point.uiMapID
        local x, y = Position(okPoint and type(point) == "table" and point.position)
        local n = pictures.number[MAP_PIN_PICTURE]
        if type(map) == "number" and x and n and (full or map == playerMap) then
            Add(For(map), { x = x * 100, y = y * 100, icon = TOWNSFOLK + n, overlay = 0 }, "map pin", function()
                return TipText("Map pin", "")
            end)
        end
    end
    for map, list in pairs(markers) do
        if full or map == playerMap then
            for _, quest in ipairs(list) do
                local id = quest.questID
                if id and quest.x and quest.y and not (pinned[map] and pinned[map][id]) and QuestieShows(id) then
                    local done = C_QuestLog.IsComplete and C_QuestLog.IsComplete(id)
                    Add(For(map), { x = quest.x * 100, y = quest.y * 100, overlay = 0,
                        icon = done and BLIZZARD_MARKER_DONE or BLIZZARD_MARKER }, id .. " marker", function()
                        local lines = {}
                        if not done then
                            for _, row in ipairs(Rows(id, rows)) do
                                local line = type(row) == "table" and Plain(row.text) or ""
                                if line ~= "" then lines[#lines + 1] = line end
                            end
                        end
                        return TipText(Title(id), table.concat(lines, ", "))
                    end)
                end
            end
        end
    end
    return found, questie ~= nil
end

-- A map with more spots than MAX_PINS: the busiest tips are thinned, evenly through their spots, so no quest loses
-- its pins and the biggest objectives keep their spread. Steady: the same spots thin the same way every time.
local function Thin(spots, keys)
    if #spots <= MAX_PINS then return spots end
    local groups = {}
    for _, spot in ipairs(spots) do
        groups[spot.key] = groups[spot.key] or {}
        table.insert(groups[spot.key], spot)
    end
    local function Total(limit)
        local sum = 0
        for _, key in ipairs(keys) do sum = sum + math.min(#groups[key], limit) end
        return sum
    end
    local most, high = 1, MAX_PINS -- the most each tip keeps: the largest that fits
    while most < high do
        local mid = math.floor((most + high + 1) / 2)
        if Total(mid) <= MAX_PINS then most = mid else high = mid - 1 end
    end
    local kept = {}
    for _, key in ipairs(keys) do
        local group = groups[key]
        table.sort(group, function(a, b) return a.x < b.x or (a.x == b.x and a.y < b.y) end)
        for i = 0, math.min(#group, most) - 1 do
            kept[#kept + 1] = group[math.floor(i * #group / math.min(#group, most)) + 1]
        end
    end
    return kept
end

-- One map's spots as its pin list and tip texts: tips in key order, so a quest keeps its tip number while its
-- progress changes, and pins in a steady order, so the same pins read as the same list.
local function Lists(got)
    local keys = {}
    for key in pairs(got.texts) do keys[#keys + 1] = key end
    table.sort(keys)
    for i = #keys, MAX_TIPS + 1, -1 do keys[i] = nil end
    local numbers, texts, list = {}, {}, {}
    for i, key in ipairs(keys) do numbers[key], texts[i] = i - 1, got.texts[key] end
    local spots = {}
    for _, spot in ipairs(got.spots) do
        if numbers[spot.key] then spots[#spots + 1] = spot end
    end
    for i, spot in ipairs(Thin(spots, keys)) do list[i] = Pin(spot, numbers[spot.key]) end
    table.sort(list, function(a, b)
        for i = 1, PIN_BYTES do
            if a[i] ~= b[i] then return a[i] < b[i] end
        end
        return false
    end)
    return list, texts
end

-- Updates needed to send every pin and every tip once.
local function PassLength(subject)
    local parts = 0
    for _, text in ipairs(subject.tips.list) do parts = parts + math.max(1, math.ceil(#text / TIP_CHUNK)) end
    return math.max(math.ceil(#subject.list / PINS_PER_UPDATE), parts, 1)
end

local function Queued(tips, i)
    for _, waiting in ipairs(tips.queue) do
        if waiting == i then return true end
    end
    return false
end

-- Takes a map's freshly read pins and tips. A changed pin list starts a new set; with the same pins, a tip whose text
-- changed (progress, mostly) goes out next.
local function Update(map, list, texts)
    local subject = subjects[map]
    if not subject then
        subject = { set = 0, list = {}, next = 1, due = 0,
            tips = { list = {}, stamps = {}, queue = {}, next = 1, part = 0 } }
        subjects[map] = subject
        order[#order + 1] = map
    end
    local parts = {}
    for i, pin in ipairs(list) do parts[i] = string.char(unpack(pin)) end
    local signature = table.concat(parts)
    local tips = subject.tips
    if signature ~= subject.signature or #texts ~= #tips.list then -- (only ICONS changes tips without pins)
        subject.set = (subject.set + 1) % 256
        subject.list, subject.signature, subject.next = list, signature, 1
        tips.list, tips.stamps, tips.queue, tips.next, tips.current = texts, {}, {}, 1, nil
        for i = 1, #texts do tips.stamps[i] = 0 end
        subject.due = PassLength(subject)
        return
    end
    for i, text in ipairs(texts) do
        if text ~= tips.list[i] then
            tips.list[i] = text
            tips.stamps[i] = (tips.stamps[i] + 1) % 256
            if tips.current == i then tips.current = nil end -- partly sent: start it again with the new text
            if not Queued(tips, i) then tips.queue[#tips.queue + 1] = i end
        end
    end
end

-- Rereads the pins: your map every time, every map on a full pass. A map that had pins and has none now still
-- gets an update, so the app clears it. A map you've just walked into is sent whole again, first. Questie's pin
-- pictures are reread on full passes too.
local function Refresh(playerMap, entered)
    passes = passes + 1
    local full = passes % FULL_EVERY == 1
    local found, questie = ReadAll(playerMap, full)
    questieFound = questie
    if playerMap ~= 0 then found[playerMap] = found[playerMap] or { spots = {}, texts = {} } end
    if full then
        for map in pairs(subjects) do
            if not SPECIAL[map] then found[map] = found[map] or { spots = {}, texts = {} } end
        end
    end
    for map, got in pairs(found) do Update(map, Lists(got)) end
    local icons = full and IconChoices()
    if icons then Update(ICONS, {}, icons) end
    if full and (#pictures.list > 0 or subjects[PICTURES]) then Update(PICTURES, {}, pictures.list) end
    if full then
        Update(PLAYER, {}, PlayerTips())
        explored = explored or ExploredTips()
        Update(EXPLORED, {}, explored)
    end
    local mine = subjects[playerMap]
    if entered and mine then mine.due = math.max(mine.due, PassLength(mine)) end
end

-- Which map this update is about: your map while it has something new, then any other map with something new, one
-- at a time; otherwise your map every other update and the rest in turn.
local function NextSubject(playerMap)
    local function New(subject) return subject.due > 0 or #subject.tips.queue > 0 end
    local mine = subjects[playerMap]
    if mine and New(mine) then return mine, playerMap end
    for _, map in ipairs(order) do
        if New(subjects[map]) then return subjects[map], map end
    end
    turn = turn + 1
    if mine and (turn % 2 == 0 or #order < 2) then return mine, playerMap end
    for _ = 1, #order do
        round = round % #order + 1
        if order[round] ~= playerMap then return subjects[order[round]], order[round] end
    end
    return mine, playerMap
end

-- The next three pins round a map's list, as the pin header (set, first pin's index and pin count, 2 bytes each) and
-- the pins.
local function NextPins(subject)
    local list = subject.list
    local first = subject.next - 1
    local bytes = { subject.set, math.floor(first / 256), first % 256, math.floor(#list / 256), #list % 256 }
    for i = 0, PINS_PER_UPDATE - 1 do
        local pin = list[(subject.next - 1 + i) % math.max(1, #list) + 1]
        for k = 1, PIN_BYTES do
            bytes[#bytes + 1] = (i < #list and pin) and pin[k] or 0
        end
    end
    if #list > 0 then subject.next = (subject.next - 1 + PINS_PER_UPDATE) % #list + 1 end
    return bytes
end

-- The next part of a map's tips, as the tip header (tip number, tip count, part and part count, stamp) and up to
-- 16 bytes of its text: changed tips first, then round the list.
local function NextTip(subject)
    local tips = subject.tips
    local count = #tips.list
    if count == 0 then return { 0, 0, 0, 0 }, "" end
    if not tips.current then
        tips.current = table.remove(tips.queue, 1)
        if not tips.current then
            tips.current = tips.next
            tips.next = tips.next % count + 1
        end
        tips.part = 0
    end
    local i = tips.current
    local text = tips.list[i]
    local parts = math.max(1, math.ceil(#text / TIP_CHUNK))
    local header = { i - 1, count, tips.part * 16 + parts, tips.stamps[i] }
    local chunk = text:sub(tips.part * TIP_CHUNK + 1, (tips.part + 1) * TIP_CHUNK)
    tips.part = tips.part + 1
    if tips.part >= parts then tips.current = nil end
    return header, chunk
end

----------------------------------------------------------------------------------------------------------------------
-- Sending

-- Fletcher-style checksum: the app throws away a strip it caught halfway through a redraw.
local function Checksum(bytes)
    local a, b = 0, 0
    for _, v in ipairs(bytes) do
        a = (a + v) % 255
        b = (b + a) % 255
    end
    return b
end

local function Send(elapsed)
    Read()
    pinsAge = pinsAge + elapsed
    if pinsAge >= PIN_REFRESH or sent.map ~= readMap then
        local entered = sent.map ~= readMap
        pinsAge, readMap = 0, sent.map
        Refresh(sent.map, entered)
    end
    local flags = sent.flags + (questieFound and 0 or NO_QUESTIE)
    local bytes = { VERSION, sent.counter, math.floor(sent.map / 256), sent.map % 256,
        math.floor(sent.x / 256), sent.x % 256, math.floor(sent.y / 256), sent.y % 256, sent.facing, flags }
    local subject, map = NextSubject(sent.map)
    bytes[#bytes + 1], bytes[#bytes + 2] = math.floor((map or 0) / 256), (map or 0) % 256
    local header, chunk = { 0, 0, 0, 0 }, ""
    if subject then
        for _, v in ipairs(NextPins(subject)) do bytes[#bytes + 1] = v end
        header, chunk = NextTip(subject)
        subject.due = math.max(0, subject.due - 1)
    else
        for _ = 1, 5 + PINS_PER_UPDATE * PIN_BYTES do bytes[#bytes + 1] = 0 end
    end
    for _, v in ipairs(header) do bytes[#bytes + 1] = v end
    for k = 1, TIP_CHUNK do bytes[#bytes + 1] = chunk:byte(k) or 0 end
    bytes[BYTES] = Checksum(bytes)
    local bits = {}
    for _, v in ipairs(bytes) do
        for shift = 7, 0, -1 do bits[#bits + 1] = math.floor(v / 2 ^ shift) % 2 end
    end
    for block = 0, DATA_BLOCKS - 1 do
        local rgb = {}
        for channel = 1, 3 do
            local at = block * 6 + (channel - 1) * 2
            rgb[channel] = LEVELS[(bits[at + 1] or 0) * 2 + (bits[at + 2] or 0) + 1]
        end
        Paint(#fixed + block + 1, rgb)
    end
end

local waited = 0
strip:SetScript("OnUpdate", function(_, elapsed)
    waited = waited + elapsed
    if waited < RATE then return end
    Send(waited)
    waited = 0
end)

strip:RegisterEvent("ADDON_LOADED")
strip:RegisterEvent("DISPLAY_SIZE_CHANGED")
strip:RegisterEvent("PLAYER_DEAD")
strip:RegisterEvent("PLAYER_UNGHOST")
strip:RegisterEvent("TAXIMAP_OPENED")
strip:RegisterEvent("MAP_EXPLORATION_UPDATED")
strip:SetScript("OnEvent", function(_, event, name)
    if event == "DISPLAY_SIZE_CHANGED" then
        Fit()
    elseif event == "PLAYER_DEAD" then -- where you died, in case the game gives no place for your corpse later
        Read()
        local placed = sent.map ~= 0 and sent.flags % (2 * NO_POSITION) < NO_POSITION
            and sent.flags % (2 * HIDDEN_POSITION) < HIDDEN_POSITION
        diedAt = placed and { map = sent.map, x = sent.x / 65535, y = sent.y / 65535 } or nil
    elseif event == "PLAYER_UNGHOST" then
        diedAt = nil
    elseif event == "MAP_EXPLORATION_UPDATED" then -- somewhere new: the explored pieces are read again
        explored = nil
    elseif event == "TAXIMAP_OPENED" then -- a flight master's map: the flight points it lists as learned are yours
        if charDb and type(NumTaxiNodes) == "function" then
            for i = 1, NumTaxiNodes() do
                local okKind, kind = pcall(TaxiNodeGetType, i)
                local okName, nodeName = pcall(TaxiNodeName, i)
                if okKind and okName and LEARNED[kind] and type(nodeName) == "string" and not Secret(nodeName) then
                    charDb.flights[Plain(nodeName)] = true
                end
            end
        end
    elseif name == "SideMap" then
        SideMapDB = SideMapDB or {}
        db = SideMapDB
        SideMapCharDB = SideMapCharDB or {}
        charDb = SideMapCharDB
        charDb.flights = charDb.flights or {}
        strip:SetShown(not db.hidden)
    end
end)

Fit()

SLASH_SIDEMAP1 = "/sidemap"
SlashCmdList.SIDEMAP = function(msg)
    if msg == "info" then
        local mine = subjects[sent.map]
        local pinCount, mapCount = 0, 0
        for _, subject in pairs(subjects) do
            if #subject.list > 0 then pinCount, mapCount = pinCount + #subject.list, mapCount + 1 end
        end
        Say(("map %d, x %.4f, y %.4f, facing %d/256, flags %d. Here: %d pins, %d tips (set %d). All maps: %d pins on %d"
            .. " maps%s"):format(sent.map, sent.x / 65535, sent.y / 65535, sent.facing, sent.flags,
            mine and #mine.list or 0, mine and #mine.tips.list or 0, mine and mine.set or 0, pinCount, mapCount,
            questieFound and "" or ", Questie not found"))
        return
    end
    db.hidden = not db.hidden
    strip:SetShown(not db.hidden)
    Say(db.hidden and "strip off. The app loses you until /sidemap turns it back on." or "strip on.")
end
