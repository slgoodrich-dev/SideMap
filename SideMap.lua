-- Feeds the SideMap app on a side monitor: your map, position, facing and Questie's map pins.  /sidemap hides or
-- shows it.
--   It draws a thin strip of colored blocks along the top edge, from the top left corner, ten times a second.
--   The SideMap app (Windows) reads the strip off the screen and draws the map with your arrow and the pins. Nothing
--   comes back into the game.
--   The pins are the ones Questie has drawn on the world map, for every map, already clustered, colored and hidden
--   by Questie's own settings, so you can browse other maps in the app. A quest Questie would show but has no pins
--   for on a map gets Blizzard's quest marker instead; one Questie hides (hidden, untracked or out of focus, when it's
--   set to) gets none. Each update has five slots, each about one map: your map's pins first, then the lists the
--   app needs to draw it (pictures, icon choices, your level, explored land), then your map's tips, then other maps
--   with something new; with nothing new, your map every other slot and the rest in turn. A slot carries three pins
--   and a little tip text, or only text, so your map's pins arrive within a second or two and every map's soon after.
--   Each pin points at a tip: its quest's name, and for an objective the game's progress line, like
--   "1/10 Boar Meat". Tips go a piece at a time, a changed one first, so progress shows in the app within a second.
--   HandyNotes' pins go too, from the plugins you have on in HandyNotes, with their own tooltips (HnStep).
--   /sidemap info prints what the strip is sending.
--   /sidemap unexplored has the app show unexplored land too, shaded (off: blank, as the game's map). Without OpenMap
--   only: with it, OpenMap's own setting rules.
--   /sidemap questie, /sidemap handynotes (or hn) and /sidemap openmap switch what the app shows from each: off, as if
--   that addon weren't there (Blizzard's quest markers, no HandyNotes pins, the game's own map). On by default.
-- Alt+Z doesn't hide the strip: the app would lose you.

local BLOCK = 4 -- physical pixels per block side: the app reads the middle pixel, clear of edge blending
local RATE = 0.1 -- seconds between updates: the app reads three times to each
local PIN_REFRESH = 0.5 -- seconds between rereading your map's pins: going through them every update is waste
local FULL_EVERY = 4 -- every 4th reread takes in every map, so other maps are at most 2 seconds old
local MARKER_MAPS = 4 -- maps whose Blizzard markers each full reread asks the game for, in turn
local AZEROTH = 947 -- the world map, whose maps are the ones asked about for Blizzard's markers
local ICONS = 65535 -- no map: the number Questie's pin pictures go out under, as if they were a map's tips
local PICTURES = 65534 -- no map either: the pictures Questie's townsfolk pins use, in their numbered order
local PLAYER = 65533 -- nor this: your level and Fishing rank, for the app's zone levels and fishing on hover
local EXPLORED = 65532 -- nor this: the pieces of each zone's map you've explored, for the app to shade the rest
local DUNGEON = 65531 -- nor this: the dungeon you're in, from ForeverDungeonJournal's map of it
local SPECIAL = { [ICONS] = true, [PICTURES] = true, [PLAYER] = true, [EXPLORED] = true, [DUNGEON] = true }
local VERSION = 8 -- the strip's layout, so the app can tell when it's talking to an addon it doesn't know
local LEVELS = { 0, 85, 170, 255 } -- 2 bits per color channel: colors arrive up to 8 off on Forever, these survive it
local SYNC = { { 255, 255, 255 }, { 0, 0, 0 }, { 255, 255, 255 }, { 0, 0, 0 } } -- the app finds the strip by this
local CALIBRATION = { { 0, 0, 0 }, { 85, 85, 85 }, { 170, 170, 170 }, { 255, 255, 255 } } -- the app reads data against these as they arrive
local SLOTS = 5 -- per update, each about one map: your map, the lists and other maps share an update
local PINS_PER_SLOT = 3
local PIN_BYTES = 8 -- x (2), y (2), kind, color (2), tip
local MAX_PINS = 1000 -- a map's most, its count in two bytes: the Barrens alone has over 255. More would take minutes
local MAX_TIPS = 255 -- the tip number travels in one byte
local TIP_CHUNK = 16 -- bytes of tip text in a slot with pins
local TEXT_CHUNK = PINS_PER_SLOT * PIN_BYTES + TIP_CHUNK -- in a slot with text where the pins would go: 40
local TEXT_IN_PINS = 65535 -- a slot's first pin index when it carries text where the pins would go
local STEP = 8 -- a tip's pieces start every 8 bytes: a piece's place goes in the top 5 bits of a byte
local TIP_MOST = 240 -- a tip's longest
-- A slot: the map it's about (2), 5 of pin header, the pins (or text), 4 of tip header, the tip text
local SLOT_BYTES = 2 + 5 + PINS_PER_SLOT * PIN_BYTES + 4 + TIP_CHUNK
local BYTES = 10 + SLOTS * SLOT_BYTES + 2 -- 10 about you, the slots, the checksum (2)
local DATA_BLOCKS = math.ceil(BYTES * 8 / 6) -- 6 bits a block

-- Flag bits, sent in one byte
local IN_COMBAT = 1
local DEAD = 2
local IN_INSTANCE = 4
local NO_POSITION = 8 -- the game gives no position here (instances, some boats and zeppelins)
local HIDDEN_POSITION = 16 -- the game hid the position as a secret value
local NO_FACING = 32
local NO_QUESTIE = 64 -- Questie isn't loaded, is switched off (/sidemap questie), or keeps its pins elsewhere
local NO_OPENMAP = 128 -- OpenMap isn't loaded, or is switched off (/sidemap openmap): the app draws the game's map

-- Pin kinds beyond Questie's own icon numbers (1-24, Questie.ICON_TYPE_*)
local BLIZZARD_MARKER = 62 -- a quest Questie has no pins for here, at Blizzard's marker
local BLIZZARD_MARKER_DONE = 63
local TOWNSFOLK = 32 -- 32-61: a picture pin (Questie's townsfolk, flight points, HandyNotes ...), drawn with picture
-- n - 32 + 30 x its overlay bits (PictureSpot)
local TOWNSFOLK_PICTURES = 120
local CORPSE = 31 -- your corpse, while you're a ghost
local LOOT_OVERLAY, OBJECT_OVERLAY = 1, 2 -- a quest started by an item or object: Questie draws a bag or cog, with the
-- quest's icon as a badge
-- Map types the game's map shows no quest markers on (Enum.UIMapType Cosmic, World, Continent), as its
-- MapUtil.ShouldMapTypeShowQuests: there a quest is its zone's marker again.
local NO_QUEST_MARKERS = { [0] = true, [1] = true, [2] = true }

-- SideMapDB, set up when the game hands over the saved variables (ADDON_LOADED):
--   hidden = true while /sidemap has the strip turned off
--   showUnexplored = true while /sidemap unexplored has the app show unexplored land (shaded) without OpenMap
--   noQuestie, noHandyNotes, noOpenMap = true while /sidemap questie, handynotes or openmap has that one off
--   pictures = the picture pins' pictures, in number order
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
-- Flight points the game lists that no character can learn (its TaxiNodes give them no character bit): Eastern
-- Plaguelands' four towers. And Nighthaven's, for druids only.
local UNLEARNABLE = { [84] = true, [85] = true, [86] = true, [87] = true }
local DRUIDS_ONLY = { [62] = true, [63] = true }
local pictures = { list = {}, number = {} } -- the picture pins' pictures, in number order (SideMapDB.pictures), and
                                            -- each one's number

-- One of Questie's modules, or nil when Questie isn't loaded or is switched off.
local function QuestieModule(name)
    if db and db.noQuestie then return nil end
    if type(QuestieLoader) ~= "table" or type(QuestieLoader.ImportModule) ~= "function" then return nil end
    local ok, module = pcall(QuestieLoader.ImportModule, QuestieLoader, name)
    return ok and type(module) == "table" and module or nil
end

-- Questie's map module, read only: its tables are looked at, never changed.
local function QuestieMap()
    local map = QuestieModule("QuestieMap")
    return map and type(map.questIdFrames) == "table" and map or nil
end

-- Whether Questie shows a quest's pins at all; where it doesn't, Blizzard's marker mustn't either. Not for a quest
-- you hid in Questie; nor, while it shows only the focused quest's objectives, another quest still in progress; nor a
-- quest you don't track, when its "Hide icons of untracked quests" is on, unless it's finished and Questie keeps
-- untracked turn-ins (QuestieFrame.lua's ShouldBeHidden). Asks Questie's own checks where it has them, which only
-- read; without Questie, every quest shows.
local function QuestieShows(questId, done)
    local quest = QuestieModule("QuestieQuest")
    if not quest or type(quest.ShouldShowQuestNotes) ~= "function" then return true end
    local questieDb = type(Questie) == "table" and type(Questie.db) == "table" and Questie.db or {}
    local char = type(questieDb.char) == "table" and questieDb.char or {}
    local profile = type(questieDb.profile) == "table" and questieDb.profile or {}
    if type(char.hidden) == "table" and char.hidden[questId] then return false end
    if not done and profile.hideUnfocusedQuestObjectiveIcons and char.TrackerFocus and char.TrackerFocus ~= questId then
        return false
    end
    local ok, shows = pcall(quest.ShouldShowQuestNotes, quest, questId)
    if not ok or shows ~= false then return true end
    if not done or type(quest.KeepsUntrackedTurnIn) ~= "function" then return false end
    local kept, keeps = pcall(quest.KeepsUntrackedTurnIn, questId)
    return kept and keeps == true
end

-- The picture Questie draws for each pin type, as your Questie options set it (Questie.usedIcons): the app draws the
-- same. As tips, "<type> <file>" ("1 node": kill objectives as dots), sent as if they were a map's under the number
-- ICONS. Only pictures from Questie's Icons folder; for any other the app keeps the default.
local function IconChoices()
    if db and db.noQuestie then return nil end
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
    if db and db.showUnexplored then texts[#texts + 1] = "unexplored 1" end -- /sidemap unexplored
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

-- A picture pin's spot: picture n (0-119) as icon 32-61, the overlay bits counting thirties (on picture pins they
-- aren't Questie's bag or cog).
local function PictureSpot(n, spot)
    spot.icon, spot.overlay = TOWNSFOLK + n % 30, math.floor(n / 30)
    return spot
end

-- Game text as plain text: no color codes, pictures or line breaks, and a link (an item's, say) its name alone.
local function Plain(text)
    if type(text) ~= "string" or Secret(text) then return "" end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:]*:", ""):gsub("|r", "")
    text = text:gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|n", " "):gsub("[\r\n]", " ")
    text = text:gsub("|H.-|h(.-)|h", "%1")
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
    -- (0, 0) is none; off the map's edges (a corpse outside a city, on the city's map) is a map further up
    if type(x) == "number" and type(y) == "number" and not Secret(x) and not Secret(y) and (x > 0 or y > 0)
        and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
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

-- HandyNotes' pins, as its world map shows them (HandyNotes.lua's RefreshPlugin): each plugin you have on is asked
-- for a map's pins (GetNodes2), and applies its own filters; a zone's pin a plugin puts on a continent is placed there
-- by HereBeDragons, as HandyNotes does. A sweep of every map takes some 40 ms, so they're read in the background, as
-- many maps an update as fit in HN_BUDGET: all of them at first (yours first) and whenever HandyNotes or a plugin says
-- something changed, and your map's again every HN_REREAD seconds (Traveler's timers). Their tooltips are the
-- plugins' own, read off GameTooltip from OnEnter on an invisible stand-in pin before the screen redraws: as many as
-- fit in what's left of the budget, never while a tooltip is up (it's yours) or in combat.
local HN_REREAD = 5
local HN_BUDGET = 2 -- milliseconds an update may spend reading HandyNotes, at least one map when one is waiting
local HN_GLOW = "Artifacts-PerkRing-WhiteGlow" -- the Frost Forever plugins' glow round a pin (their Pins.lua)
local hn = { pins = {}, queue = {}, queued = {}, tips = {}, tipQueue = {}, tipQueued = {}, age = 0 }

local function HandyNotesOn()
    if db and db.noHandyNotes then return nil end
    local handy = _G.HandyNotes
    if type(handy) ~= "table" or type(handy.plugins) ~= "table" or type(handy.db) ~= "table"
        or type(handy.db.profile) ~= "table" then
        return nil
    end
    local ok, on = pcall(handy.IsEnabled, handy)
    return ok and on and handy or nil
end

-- The dungeon you're in, as ForeverDungeonJournal maps it (the game has no dungeon maps on Forever), for the app: its
-- name, the floor the journal's map last showed, each floor (the game's old tiles, or one picture of the journal's,
-- cropped) with the journal's patches on it, then the bosses and the entrance, all placed by fractions of the 3:2 map.
-- Empty out of one, and without the journal.
local function Fraction(v) return type(v) == "number" and v >= 0 and v <= 1 end

-- A boss's picture as the journal's map pins it (its SetBossPortrait): the boss's own icon, or the portrait the journal
-- ships for its look (BakedPortraits.lua), the bigger one where there is one. "-" for a look it only draws live, from
-- the model, which the app can't. A path as the app takes it: no ending, no spaces.
local PORTRAITS = "Interface\\AddOns\\ForeverDungeonJournal\\Media\\Portraits\\"
local function BossPicture(fdj, dungeon, boss)
    local record = { npcID = boss.npcID }
    local list = type(fdj.DB) == "table" and type(fdj.DB[dungeon]) == "table" and fdj.DB[dungeon].bosses
    for _, b in ipairs(type(list) == "table" and list or {}) do
        if type(b) == "table" and b.name == boss.name then record = b break end
    end
    if type(record.customIcon) == "string" and not record.customIcon:find(" ") then
        return (record.customIcon:gsub("%.%a+$", ""))
    end
    local npc = record.npcID or record.portraitNpcID
    local look = tonumber(record.displayID)
        or type(fdj.STATIC_DISPLAY_IDS) == "table" and npc and tonumber(fdj.STATIC_DISPLAY_IDS[npc])
    local baked = look and type(fdj.BAKED_PORTRAITS) == "table" and fdj.BAKED_PORTRAITS[look]
    if not baked then return "-" end
    return PORTRAITS .. (baked == 2 and "128\\" or "") .. look
end

local function DungeonTips()
    local fdj = _G.ForeverDungeonJournal_NS
    if not IsInInstance() or type(fdj) ~= "table" or type(fdj.CurrentDungeon) ~= "function"
        or type(fdj.DUNGEON_MAPS) ~= "table" then
        return {}
    end
    local okName, name = pcall(fdj.CurrentDungeon)
    local data = okName and type(name) == "string" and fdj.DUNGEON_MAPS[name]
    if type(data) ~= "table" or type(data.floors) ~= "table" or #data.floors == 0 then return {} end
    local okStart, start = false, nil
    if type(fdj.SavedMapFloor) == "function" then okStart, start = pcall(fdj.SavedMapFloor, name, data) end
    local tips = { Cut("dungeon " .. Plain(name), TIP_MOST), "start " .. (okStart and tonumber(start) or 1) }
    for n, floor in ipairs(data.floors) do
        floor = type(floor) == "table" and floor or {}
        if type(floor.tiles) == "string" then
            tips[#tips + 1] = ("floor %d tiles %s"):format(n, floor.tiles)
        elseif type(floor.texture) == "string" then
            tips[#tips + 1] = ("floor %d picture %.4f %.4f %s"):format(n, tonumber(floor.texRight) or 1,
                tonumber(floor.texBottom) or 1, floor.texture)
        end
        for _, patch in ipairs(type(floor.patches) == "table" and floor.patches or {}) do
            if type(patch) == "table" and type(patch.tex) == "string" and Fraction(patch.x0) and Fraction(patch.y0)
                and Fraction(patch.x1) and Fraction(patch.y1) then
                tips[#tips + 1] = ("patch %d %.4f %.4f %.4f %.4f %.2f %s"):format(n, patch.x0, patch.y0, patch.x1,
                    patch.y1, tonumber(patch.alpha) or 1, patch.tex)
            end
        end
    end
    for _, boss in ipairs(type(data.bosses) == "table" and data.bosses or {}) do
        if type(boss) == "table" and type(boss.name) == "string" and Fraction(boss.x) and Fraction(boss.y) then
            tips[#tips + 1] = Cut(("boss %d %.4f %.4f %s %s"):format(tonumber(boss.floor) or 1, boss.x, boss.y,
                BossPicture(fdj, name, boss), Plain(boss.name)), TIP_MOST)
        end
    end
    local door = data.entrance
    if type(door) == "table" and Fraction(door.x) and Fraction(door.y) then
        tips[#tips + 1] = ("entrance %d %.4f %.4f"):format(tonumber(door.floor) or 1, door.x, door.y)
    end
    return tips
end

-- The plugins that mark dungeon doors, and boats, zeppelins, skycutters, trams and portals. One you have on shows them
-- by its own filters, so the app leaves SideMap's own off ("doors 1", "travel 1"); without one, SideMap's own show.
local DOOR_PLUGINS = { "DungeonRaidLocationsForever", "WoWForever" }
local TRAVEL_PLUGINS = { "Traveler" }
local function PluginOn(names)
    local handy = HandyNotesOn()
    local enabled = handy and handy.db.profile.enabledPlugins
    for _, name in ipairs(handy and names or {}) do
        if type(handy.plugins[name]) == "table" and (type(enabled) ~= "table" or enabled[name]) then return true end
    end
    return false
end

-- One layer of a HandyNotes picture, as the app reads it: the file (a game file's ID, or a path of letters, digits,
-- _, -, \ and /), its crop, its color as rrggbbaa, its size against the pin, and how it's drawn: n as it is, r cut
-- round, a added on (a glow).
local function HnLayer(file, left, right, top, bottom, r, g, b, a, share, mode)
    if type(file) == "number" then
        file = tostring(math.floor(file))
    elseif type(file) == "string" then
        file = file:gsub("%.%a%a%a$", "") -- the app finds the file's kind itself
        if not file:match("^[%w_\\/%-]+$") then return nil end
    else
        return nil
    end
    return ("%s,%.4f,%.4f,%.4f,%.4f,%02x%02x%02x%02x,%.2f,%s"):format(file, left or 0, right or 1, top or 0, bottom or 1,
        Channel(r), Channel(g), Channel(b), Channel(a), share, mode)
end

-- The Frost Forever plugins paint art into the ring HandyNotes draws for them, and a glow round some (their Pins.lua):
-- read off a spare texture through the plugin's own calls. The glow, the art, and whether the art fills the pin (the
-- ring then hidden); nothing for any other plugin.
local spare
local function FrostLayers(handler, map, coord)
    if type(handler.FindNode) ~= "function" or type(handler.SetArt) ~= "function" then return nil end
    local ok, node = pcall(handler.FindNode, map, coord)
    if not ok or node == nil then return nil end
    spare = spare or CreateFrame("Frame"):CreateTexture()
    spare:SetTexture(nil)
    if not pcall(handler.SetArt, spare, node) then return nil end
    local left, top, _, _, _, _, right, bottom = spare:GetTexCoord()
    local round = type(handler.RoundArt) == "function" and select(2, pcall(handler.RoundArt, node)) == true
    local art = HnLayer(spare:GetTexture(), left, right, top, bottom, 1, 1, 1, 1,
        round and 1 or tonumber(handler.ART_SIZE) or 0.6, "r")
    local glow
    local okAura, r, g, b = false, nil, nil, nil
    if type(handler.Aura) == "function" then okAura, r, g, b = pcall(handler.Aura, node) end
    local info = okAura and r and type(C_Texture) == "table" and C_Texture.GetAtlasInfo(HN_GLOW)
    if info then
        glow = HnLayer(info.file or info.filename, info.leftTexCoord, info.rightTexCoord, info.topTexCoord,
            info.bottomTexCoord, r, g, b, 0.9, 1.7, "a")
    end
    return glow, art, round
end

-- A pin's picture as one reference: "h:<scale>;<layer>;<layer>...", bottom layer first.
local function HnPicture(handy, handler, icon, scale, map, coord)
    local base
    if type(icon) == "table" then
        base = HnLayer(icon.icon, icon.tCoordLeft, icon.tCoordRight, icon.tCoordTop, icon.tCoordBottom, icon.r, icon.g,
            icon.b, icon.a, 1, "n")
    else
        base = HnLayer(icon, 0, 1, 0, 1, 1, 1, 1, 1, 1, "n")
    end
    local glow, art, round = FrostLayers(handler, map, coord)
    local layers = {}
    if glow then layers[#layers + 1] = glow end
    if base and not round then layers[#layers + 1] = base end
    if art then layers[#layers + 1] = art end
    if #layers == 0 then return nil end
    return ("h:%.2f;%s"):format((tonumber(handy.db.profile.icon_scale) or 1) * (tonumber(scale) or 1),
        table.concat(layers, ";"))
end

local function HnQueue(map)
    if not hn.queued[map] then
        hn.queued[map] = true
        hn.queue[#hn.queue + 1] = map
    end
end

local function HnAll()
    if not known or #known == 0 then known = KnownMaps() end
    if sent.map ~= 0 then HnQueue(sent.map) end
    HnQueue(AZEROTH)
    for _, map in ipairs(known) do HnQueue(map) end
end

-- One map's pins from every plugin you have on, and their tooltips queued for reading.
local function HnRead(handy, map)
    local profile, list = handy.db.profile, {}
    local hbd = type(LibStub) == "function" and LibStub("HereBeDragons-2.0", true)
    for name, handler in pairs(handy.plugins) do
        if type(handler) == "table" and (type(profile.enabledPlugins) ~= "table" or profile.enabledPlugins[name]) then
            local nodes = {}
            pcall(function()
                for coord, from, icon, scale in handler:GetNodes2(map, false) do
                    nodes[#nodes + 1] = { coord, from, icon, scale }
                end
            end)
            for _, node in ipairs(nodes) do
                local coord, from = node[1], type(node[2]) == "number" and node[2] or map
                local x, y
                if type(coord) == "number" then x, y = math.floor(coord / 10000) / 10000, (coord % 10000) / 10000 end
                if x and from ~= map then
                    local ok, tx, ty = false, nil, nil
                    if hbd then ok, tx, ty = pcall(hbd.TranslateZoneCoordinates, hbd, x, y, from, map) end
                    x, y = ok and tx or nil, ok and ty or nil
                end
                if x and (not y or x < 0 or x > 1 or y < 0 or y > 1) then x = nil end -- off this map: HandyNotes can't show it either
                local picture = x and y and HnPicture(handy, handler, node[3], node[4], from, coord)
                if picture then
                    local key = "hn " .. name .. " " .. from .. " " .. coord
                    list[#list + 1] = { x = x * 100, y = y * 100, picture = picture, key = key, plugin = name }
                    if not hn.tipQueued[key] then
                        hn.tipQueued[key] = true
                        hn.tipQueue[#hn.tipQueue + 1] = { key = key, handler = handler, map = from, coord = coord,
                            plugin = name }
                    end
                end
            end
        end
    end
    hn.pins[map] = list
end

-- A plugin's tooltip lines as a tip, its first line the title. Left out, as they mean nothing in the app: blank lines,
-- click hints, the plugin's name as a header, and the map's name with the pin's place on it.
local function HnTipText(lines, plugin)
    local kept = {}
    for _, line in ipairs(lines) do
        local text = line:match("^%s*(.-)%s*$")
        if text ~= "" and not text:lower():find("click") and not text:find("^HandyNotes")
            and not text:find("%d%s*[,/]%s*%-?%d+%.?%d*$") then
            kept[#kept + 1] = text
        end
    end
    if #kept == 0 then return TipText(plugin, "") end
    return TipText(kept[1], table.concat(kept, "\n", 2))
end

local stand
local function HnReadTip(entry)
    if not stand then
        stand = CreateFrame("Frame", nil, UIParent)
        stand:SetSize(12, 12)
        stand:SetPoint("CENTER", UIParent, "CENTER") -- some plugins ask where the pin is, to put the tooltip beside it
        stand:SetAlpha(0)
        stand:EnableMouse(false)
        stand.texture = stand:CreateTexture()
    end
    local lines = {}
    if pcall(entry.handler.OnEnter, stand, entry.map, entry.coord) then
        for i = 1, GameTooltip:NumLines() do
            local left, right = _G["GameTooltipTextLeft" .. i], _G["GameTooltipTextRight" .. i]
            local l = Plain(left and left:GetText()):match("^%s*(.-)%s*$")
            local r = right and right:IsShown() and Plain(right:GetText()):match("^%s*(.-)%s*$") or ""
            if r ~= "" then l = l == "" and r or (l .. (l:find(":$") and " " or ": ") .. r) end -- (" " on the left: none)
            lines[#lines + 1] = l
        end
    end
    if type(entry.handler.OnLeave) == "function" then pcall(entry.handler.OnLeave, stand, entry.map, entry.coord) end
    GameTooltip:Hide()
    hn.tips[entry.key] = HnTipText(lines, entry.plugin)
end

-- Each update: maps' pins, then tooltips, as many as fit in HN_BUDGET. With HandyNotes off, its pins go.
local function HnStep(elapsed, playerMap)
    local handy = HandyNotesOn()
    if not handy then
        hn.pins, hn.started = {}, false
        return
    end
    if not hn.hooked then -- every change goes through these: a plugin's own, and a plugin switched on or off
        hn.hooked = true
        if type(handy.UpdatePluginMap) == "function" then hooksecurefunc(handy, "UpdatePluginMap", HnAll) end
        if type(handy.UpdateWorldMap) == "function" then hooksecurefunc(handy, "UpdateWorldMap", HnAll) end
    end
    if not hn.started then
        hn.started = true
        HnAll()
    end
    hn.age = hn.age + elapsed
    if hn.age >= HN_REREAD and playerMap ~= 0 then
        hn.age = 0
        HnQueue(playerMap)
    end
    local start = debugprofilestop()
    local function TimeLeft() return debugprofilestop() - start < HN_BUDGET end
    repeat
        local map = table.remove(hn.queue, 1)
        if not map then break end
        hn.queued[map] = nil
        HnRead(handy, map)
    until not TimeLeft()
    if type(GameTooltip) ~= "table" or GameTooltip:IsShown() or InCombatLockdown()
        or (GameTooltip.IsForbidden and GameTooltip:IsForbidden()) then
        return
    end
    while TimeLeft() do
        local entry = table.remove(hn.tipQueue, 1)
        if not entry then break end
        hn.tipQueued[entry.key] = nil
        HnReadTip(entry)
    end
end

-- Gives each picture in use a number that never changes: a new one goes on the end, in name order with the others new
-- this pass, or, with all 120 taken, takes the number of one no longer in use (known only on a full pass, which sees
-- every map). Kept in SideMapDB, so after a reload the numbers, and the app's pictures, are still right.
local function NumberPictures(seen, full)
    local new = {}
    for picture in pairs(seen) do
        if not pictures.number[picture] then new[#new + 1] = picture end
    end
    table.sort(new)
    local free = 1 -- where to look for a number no longer in use
    for _, picture in ipairs(new) do
        local n = #pictures.list + 1
        if n > TOWNSFOLK_PICTURES then
            while full and free <= #pictures.list and seen[pictures.list[free]] do free = free + 1 end
            if not full or free > #pictures.list then break end
            n, free = free, free + 1
            pictures.number[pictures.list[n]] = nil
        end
        pictures.list[n], pictures.number[picture] = picture, n - 1
    end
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

    -- Townsfolk: the vendors, trainers, flight masters ... you've switched on in Questie's map menu. Their pictures,
    -- and every other picture pin's, are numbered first, so every pin has its number.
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
    local seen = { [MAP_PIN_PICTURE] = true, [FLIGHT_PICTURE] = true }
    for map, nodes in pairs(taxis) do
        if full or map == playerMap then
            for _, node in ipairs(nodes) do seen[FlightPicture(node)] = true end
        end
    end
    EachManual(function(frame)
        local picture = Picture(frame.data.Icon)
        if picture then seen[picture] = true end
    end)
    for map, list in pairs(hn.pins) do
        if full or map == playerMap then
            for _, pin in ipairs(list) do seen[pin.picture] = true end
        end
    end
    NumberPictures(seen, full)
    EachManual(function(frame)
        local data, tex = frame.data, frame.texture or {}
        local n = pictures.number[Picture(data.Icon) or ""]
        if n then
            Add(For(frame.UiMapID), PictureSpot(n, { x = frame.x, y = frame.y, r = tex.r, g = tex.g, b = tex.b }),
                "townsfolk " .. tostring(data.spawnType) .. " " .. tostring(data.id), function()
                return TownsfolkText(data)
            end)
        end
    end)

    -- HandyNotes' pins, as last read in the background (HnStep), on the maps this pass reads
    for map, list in pairs(hn.pins) do
        if full or map == playerMap then
            for _, pin in ipairs(list) do
                local n = pictures.number[pin.picture]
                if n then
                    Add(For(map), PictureSpot(n, { x = pin.x, y = pin.y }), pin.key, function()
                        return hn.tips[pin.key] or TipText(pin.plugin, "")
                    end)
                end
            end
        end
    end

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
    -- before any flight master has been opened, none is marked unlearned. Not the ones no character can learn, nor a
    -- druid's for anyone else.
    local okFaction, faction = pcall(UnitFactionGroup, "player")
    local mine = okFaction and ({ Horde = 1, Alliance = 2 })[faction] or nil
    local okClass, _, class = pcall(UnitClass, "player")
    local druid = okClass and class == "DRUID"
    local flights = charDb and charDb.flights or {}
    for map, nodes in pairs(taxis) do
        if full or map == playerMap then
            for _, node in ipairs(nodes) do
                local x, y = Position(node.position)
                local side = type(node.faction) == "number" and node.faction or 0
                local name = Plain(node.name)
                local n = pictures.number[FlightPicture(node)]
                if x and n and name ~= "" and not name:find("^zz") and x >= 0 and x <= 1 and y >= 0 and y <= 1
                    and (side == 0 or mine == nil or side == mine) and not UNLEARNABLE[node.nodeID]
                    and (druid or not DRUIDS_ONLY[node.nodeID]) then
                    local learned = node.isUndiscovered ~= true and (next(flights) == nil or flights[name] == true)
                    local shade = learned and 1 or 0.45
                    Add(For(map), PictureSpot(n, { x = x * 100, y = y * 100, r = shade, g = shade, b = shade }),
                        "flight " .. tostring(node.nodeID or name), function()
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
            Add(For(map), PictureSpot(n, { x = x * 100, y = y * 100 }), "map pin", function()
                return TipText("Map pin", "")
            end)
        end
    end
    for map, list in pairs(markers) do
        local okInfo, info = pcall(C_Map.GetMapInfo, map)
        local shows = not (okInfo and type(info) == "table" and NO_QUEST_MARKERS[info.mapType])
        if shows and (full or map == playerMap) then
            for _, quest in ipairs(list) do
                local id = quest.questID
                -- A map indicator quest the game's map leaves out too.
                local done = id and C_QuestLog.IsComplete and C_QuestLog.IsComplete(id)
                if id and quest.x and quest.y and not quest.isMapIndicatorQuest and not (pinned[map] and pinned[map][id])
                    and QuestieShows(id, done) then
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
        -- Only spots on the map: one off its edges can't be sent, and would stop every map after it going out
        if numbers[spot.key] and spot.x >= 0 and spot.x <= 100 and spot.y >= 0 and spot.y <= 100 then
            spots[#spots + 1] = spot
        end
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

local function Copy(list)
    local copy = {}
    for i, v in ipairs(list) do copy[i] = v end
    return copy
end

-- Every pin and tip of a map owed to the app again: a new set, or a map you've walked into. A set with no pins is
-- owed one slot all the same, so the app learns it's empty.
local function SendAll(subject)
    subject.pinsOwed = math.max(1, math.ceil(#subject.list / PINS_PER_SLOT))
    local tips = subject.tips
    tips.unsent, tips.unsentCount = {}, #tips.list
    for i = 1, #tips.list do tips.unsent[i] = true end
end

local function Queued(tips, i)
    for _, waiting in ipairs(tips.queue) do
        if waiting == i then return true end
    end
    return false
end

-- Takes a map's freshly read pins and tips. A changed pin list starts a new set; with the same pins, a tip whose text
-- changed (progress, mostly) goes out next, and a list that grew or shrank (pictures, explored land) keeps its set, so
-- the app keeps the tips it has. A map's first set is a random number: after a reload, the app can't take a new set
-- for the one it already has.
local function Update(map, list, texts)
    local subject = subjects[map]
    if not subject then
        subject = { set = math.random(0, 255), list = {}, next = 1, pinsOwed = 0,
            tips = { list = {}, stamps = {}, queue = {}, next = 1, offset = 0, unsent = {}, unsentCount = 0 } }
        subjects[map] = subject
        order[#order + 1] = map
    end
    local parts = {}
    for i, pin in ipairs(list) do parts[i] = string.char(unpack(pin)) end
    local signature = table.concat(parts)
    local tips = subject.tips
    if signature ~= subject.signature then
        subject.set = (subject.set + 1) % 256
        subject.list, subject.signature, subject.next = list, signature, 1
        tips.list, tips.stamps, tips.queue, tips.next, tips.current = Copy(texts), {}, {}, 1, nil
        for i = 1, #texts do tips.stamps[i] = 0 end
        SendAll(subject)
        return
    end
    for i = #tips.list, #texts + 1, -1 do -- off the end of a shorter list (its stamp stays: should the list grow
        tips.list[i] = nil                  -- again, the new tip's is new to an app that missed the shrinking)
        if tips.unsent[i] then tips.unsent[i], tips.unsentCount = nil, tips.unsentCount - 1 end
        if tips.current == i then tips.current = nil end
    end
    for k = #tips.queue, 1, -1 do
        if tips.queue[k] > #texts then table.remove(tips.queue, k) end
    end
    if tips.next > #texts then tips.next = 1 end
    for i, text in ipairs(texts) do
        if text ~= tips.list[i] then
            tips.list[i] = text
            tips.stamps[i] = tips.stamps[i] and (tips.stamps[i] + 1) % 256 or 0
            if tips.current == i then tips.current = nil end -- partly sent: start it again with the new text
            if not Queued(tips, i) then tips.queue[#tips.queue + 1] = i end
        end
    end
end

-- Rereads the pins: your map every time, every map on a full pass. A map that had pins and has none now still
-- gets an update, so the app clears it. A map you've just walked into is sent whole again, first. Questie's pin
-- pictures are reread on full passes too; the townsfolk pins' pictures go whenever a new one comes.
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
    if #pictures.list > 0 or subjects[PICTURES] then Update(PICTURES, {}, pictures.list) end
    if full then
        local tips = PlayerTips()
        if PluginOn(DOOR_PLUGINS) then tips[#tips + 1] = "doors 1" end
        if PluginOn(TRAVEL_PLUGINS) then tips[#tips + 1] = "travel 1" end
        Update(PLAYER, {}, tips)
        local dungeon = DungeonTips()
        if #dungeon > 0 or subjects[DUNGEON] then Update(DUNGEON, {}, dungeon) end
        explored = explored or ExploredTips()
        Update(EXPLORED, {}, explored)
    end
    local mine = subjects[playerMap]
    if entered and mine then SendAll(mine) end
end

local function TextOwed(subject)
    return subject.tips.unsentCount > 0 or #subject.tips.queue > 0
end

local LISTS = { ICONS, PLAYER, PICTURES, EXPLORED } -- smallest first

-- Which map a slot is about: your map while its pins or a changed tip are owed; then the lists the app needs to draw
-- it; then your map's other tips; then any other map with something owed, one at a time. With nothing owed anywhere,
-- your map every other slot and the rest in turn (true: going round).
local function NextSubject(playerMap)
    local mine = subjects[playerMap]
    if mine and (mine.pinsOwed > 0 or #mine.tips.queue > 0) then return mine, playerMap end
    for _, map in ipairs(LISTS) do
        if subjects[map] and TextOwed(subjects[map]) then return subjects[map], map end
    end
    if mine and TextOwed(mine) then return mine, playerMap end
    for _, map in ipairs(order) do
        local subject = subjects[map]
        if subject.pinsOwed > 0 or TextOwed(subject) then return subject, map end
    end
    turn = turn + 1
    if mine and (turn % 2 == 0 or #order < 2) then return mine, playerMap, true end
    for _ = 1, #order do
        round = round % #order + 1
        if order[round] ~= playerMap then return subjects[order[round]], order[round], true end
    end
    return mine, playerMap, true
end

-- Whether a slot about this map carries pins, or text where they'd go: pins while any are owed, then text while any
-- is owed; going round, each in turn. A list has no pins, so always text.
local function PinsNext(subject, going)
    if #subject.list == 0 then return false end
    if subject.pinsOwed > 0 then return true end
    if not going then return false end
    subject.flip = not subject.flip
    return subject.flip
end

-- The next three pins round a map's list, as the pin header (set, first pin's index and pin count, 2 bytes each) and
-- the pins.
local function NextPins(subject)
    local list = subject.list
    local first = subject.next - 1
    local bytes = { subject.set, math.floor(first / 256), first % 256, math.floor(#list / 256), #list % 256 }
    for i = 0, PINS_PER_SLOT - 1 do
        local pin = list[(subject.next - 1 + i) % math.max(1, #list) + 1]
        for k = 1, PIN_BYTES do
            bytes[#bytes + 1] = (i < #list and pin) and pin[k] or 0
        end
    end
    if #list > 0 then subject.next = (subject.next - 1 + PINS_PER_SLOT) % #list + 1 end
    subject.pinsOwed = math.max(0, subject.pinsOwed - 1)
    return bytes
end

-- The next piece of a map's tips, `size` bytes of it, as the tip header (tip number, tip count, the piece's place in
-- the text with 4 added when it holds the end, stamp) and the text: changed tips first, then round the list.
local function NextTip(subject, size)
    local tips = subject.tips
    local count = #tips.list
    if count == 0 then return { 0, 0, 0, 0 }, "" end
    if not tips.current then
        tips.current = table.remove(tips.queue, 1)
        if not tips.current then
            tips.current = tips.next
            tips.next = tips.next % count + 1
        end
        tips.offset = 0
    end
    local i = tips.current
    local text, from = tips.list[i], tips.offset
    local last = from + size >= #text
    tips.offset = from + size
    if last then
        tips.current = nil
        if tips.unsent[i] then tips.unsent[i], tips.unsentCount = nil, tips.unsentCount - 1 end
    end
    return { i - 1, count, from + (last and 4 or 0), tips.stamps[i] }, text:sub(from + 1, from + size)
end

----------------------------------------------------------------------------------------------------------------------
-- Sending

-- Whether the app draws OpenMap's map: OpenMap loaded in game, and not switched off.
local function OpenMapOn()
    if db and db.noOpenMap then return false end
    local loaded = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    return type(loaded) == "function" and loaded("OpenMap") == true
end

-- Fletcher-style checksum, both sums: the app throws away a strip it caught halfway through a redraw.
local function Checksum(bytes)
    local a, b = 0, 0
    for _, v in ipairs(bytes) do
        a = (a + v) % 255
        b = (b + a) % 255
    end
    return a, b
end

-- One slot: the map it's about, then three of its pins and 16 bytes of tip text, or 40 bytes of text with the pin
-- header's first index TEXT_IN_PINS.
local function Slot(playerMap)
    local subject, map, going = NextSubject(playerMap)
    map = map or 0
    local bytes = { math.floor(map / 256), map % 256 }
    local function Add(list)
        for _, v in ipairs(list) do bytes[#bytes + 1] = v end
    end
    local function Text(chunk, from, to)
        for k = from, to do bytes[#bytes + 1] = chunk:byte(k) or 0 end
    end
    if not subject then
        for _ = 3, SLOT_BYTES do bytes[#bytes + 1] = 0 end
    elseif PinsNext(subject, going) then
        Add(NextPins(subject))
        local header, chunk = NextTip(subject, TIP_CHUNK)
        Add(header)
        Text(chunk, 1, TIP_CHUNK)
    else
        local count, pinBytes = #subject.list, PINS_PER_SLOT * PIN_BYTES
        if count == 0 then subject.pinsOwed = 0 end -- (no pins: this slot tells the app so)
        Add({ subject.set, math.floor(TEXT_IN_PINS / 256), TEXT_IN_PINS % 256, math.floor(count / 256), count % 256 })
        local header, chunk = NextTip(subject, TEXT_CHUNK)
        Text(chunk, 1, pinBytes)
        Add(header)
        Text(chunk, pinBytes + 1, TEXT_CHUNK)
    end
    return bytes
end

local function Send(elapsed)
    Read()
    HnStep(elapsed, sent.map)
    pinsAge = pinsAge + elapsed
    if pinsAge >= PIN_REFRESH or sent.map ~= readMap then
        local entered = sent.map ~= readMap
        pinsAge, readMap = 0, sent.map
        Refresh(sent.map, entered)
    end
    local flags = sent.flags + (questieFound and 0 or NO_QUESTIE) + (OpenMapOn() and 0 or NO_OPENMAP)
    local bytes = { VERSION, sent.counter, math.floor(sent.map / 256), sent.map % 256,
        math.floor(sent.x / 256), sent.x % 256, math.floor(sent.y / 256), sent.y % 256, sent.facing, flags }
    for _ = 1, SLOTS do
        for _, v in ipairs(Slot(sent.map)) do bytes[#bytes + 1] = v end
    end
    bytes[#bytes + 1], bytes[#bytes + 2] = Checksum(bytes)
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

-- Ten updates a second: the time past each tenth carries on (up to half a tenth), so however frames fall, they
-- average ten a second.
local waited, since = 0, 0
strip:SetScript("OnUpdate", function(_, elapsed)
    waited, since = waited + elapsed, since + elapsed
    if waited < RATE then return end
    Send(since)
    waited, since = math.min(waited - RATE, RATE / 2), 0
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
        local kept = {} -- the picture numbers from last time, as long as they still make sense
        for i, picture in ipairs(type(db.pictures) == "table" and db.pictures or {}) do
            if type(picture) ~= "string" or pictures.number[picture] or i > TOWNSFOLK_PICTURES then break end
            kept[i], pictures.number[picture] = picture, i - 1
        end
        db.pictures, pictures.list = kept, kept
        SideMapCharDB = SideMapCharDB or {}
        charDb = SideMapCharDB
        charDb.flights = charDb.flights or {}
        strip:SetShown(not db.hidden)
    end
end)

Fit()

SLASH_SIDEMAP1 = "/sidemap"
-- What /sidemap questie, handynotes and openmap switch: the saved key, and what the app shows with it off and on.
local SWITCHES = {
    questie = { "noQuestie", "Questie off in the app: Blizzard's quest markers instead, as without Questie.",
        "Questie on in the app." },
    handynotes = { "noHandyNotes", "HandyNotes off in the app: none of its pins.",
        "HandyNotes on in the app: the pins of the plugins you have on in it." },
    openmap = { "noOpenMap", "OpenMap off in the app: the game's own map instead.", "OpenMap on in the app." },
}
SWITCHES.hn = SWITCHES.handynotes

SlashCmdList.SIDEMAP = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    local switch = SWITCHES[msg]
    if switch then
        db[switch[1]] = not db[switch[1]] or nil
        local loaded = msg ~= "openmap" or db.noOpenMap or OpenMapOn()
        Say(db[switch[1]] and switch[2] or switch[3] .. (loaded and "" or " (OpenMap isn't loaded in game, so the app"
            .. " draws the game's map.)"))
        return
    end
    if msg == "info" then
        local mine = subjects[sent.map]
        local pinCount, mapCount = 0, 0
        for _, subject in pairs(subjects) do
            if #subject.list > 0 then pinCount, mapCount = pinCount + #subject.list, mapCount + 1 end
        end
        Say(("map %d, x %.4f, y %.4f, facing %d/256, flags %d. Here: %d pins, %d tips (set %d). All maps: %d pins on %d"
            .. " maps%s"):format(sent.map, sent.x / 65535, sent.y / 65535, sent.facing, sent.flags,
            mine and #mine.list or 0, mine and #mine.tips.list or 0, mine and mine.set or 0, pinCount, mapCount,
            questieFound and "" or db.noQuestie and ", Questie off" or ", Questie not found"))
        -- HandyNotes: its pins read here and on every map, and the pictures the app is sent (and how many are still to go)
        local hnHere, hnAll, hnMaps = #(hn.pins[sent.map] or {}), 0, 0
        for _, list in pairs(hn.pins) do hnAll, hnMaps = hnAll + #list, hnMaps + 1 end
        local sending = subjects[PICTURES]
        Say(HandyNotesOn() and ("HandyNotes: %d pins here, %d on %d maps read (%d to read), %d tooltips to read. %d"
            .. " pictures, %d still to send"):format(hnHere, hnAll, hnMaps, #hn.queue, #hn.tipQueue,
            #pictures.list, sending and sending.tips.unsentCount + #sending.tips.queue or 0)
            or "HandyNotes: off or not loaded")
        return
    end
    if msg == "unexplored" then
        db.showUnexplored = not db.showUnexplored or nil
        Say(db.showUnexplored and "unexplored land shown in the app, shaded. (Without OpenMap; OpenMap's own setting"
            .. " rules its map.)" or "unexplored land hidden in the app, as on the game's map.")
        return
    end
    if msg ~= "" then
        Say("/sidemap turns the strip on or off. /sidemap info, unexplored, questie, handynotes (or hn), openmap.")
        return
    end
    db.hidden = not db.hidden
    strip:SetShown(not db.hidden)
    Say(db.hidden and "strip off. The app loses you until /sidemap turns it back on." or "strip on.")
end
