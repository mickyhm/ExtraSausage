-- The PvP window: opponents on the left, the selected opponent's encounters on
-- the right, side tabs for the other histories. Built from the templates and
-- art of the professions window.
local ADDON, ESF = ...
local PvP = ESF.PvP

local FRAME_W, FRAME_H = 673, 594
local LIST_W = 304
local SKULL = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8"

local function TabIcons()
    local banner = UnitFactionGroup("player") == "Horde" and "Interface\\Icons\\INV_BannerPVP_01"
        or "Interface\\Icons\\INV_BannerPVP_02"
    return {
        "Interface\\Icons\\INV_Misc_Map_01",
        "Interface\\Icons\\Ability_DualWield",
        banner,
    }
end

local COLOR_KILL = CreateColor(0.56, 0.80, 1.00)
local COLOR_DEATH = CreateColor(1.00, 0.69, 0.36)
local COLOR_NONE = CreateColor(0.72, 0.67, 0.57)

local OUTCOMES = {
    kill = { "Kill", COLOR_KILL },
    death = { "Death", COLOR_DEATH },
    -- both died: named Trade here, counted as a kill and a death everywhere else
    trade = { "Trade", CreateColor(0.89, 0.83, 1.00) },
    none = { "N/A", COLOR_NONE },
}

local CATEGORIES = {
    { id = "fav", name = "Favorites", icon = CreateAtlasMarkup("auctionhouse-icon-favorite", 14, 14) .. " " },
    { id = "nem", name = "Nemeses", icon = "|T" .. SKULL .. ":14:14|t " },
    { id = "enemy", name = "Enemy Faction" },
    { id = "same", name = "Same Faction" },
}

local COMING_LATER = "Coming later"

local frame
local selectedKey
local stats, totals = {}, nil

local function Collapsed()
    ESFCharDB.pvpCollapsed = ESFCharDB.pvpCollapsed or {}
    return ESFCharDB.pvpCollapsed
end

-- Expanded encounters, remembered per character like the collapsed groups
local function OpenEncounters()
    ESFCharDB.pvpOpen = ESFCharDB.pvpOpen or {}
    return ESFCharDB.pvpOpen
end

local function EncounterID(e)
    return e.key .. "@" .. e.t
end

local function Select(key)
    selectedKey = key
    ESFCharDB.pvpSelected = key
end

local function ComingLaterTooltip(owner, title)
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    if title then
        GameTooltip_SetTitle(GameTooltip, title)
        GameTooltip_AddDisabledLine(GameTooltip, COMING_LATER)
    else
        GameTooltip_SetTitle(GameTooltip, COMING_LATER)
    end
    GameTooltip:Show()
end

----------------------------------------------------------------------
-- Data for the current character
----------------------------------------------------------------------
-- Fights that ran at the same time belong together, even when the meter split
-- them into separate sessions (dying ends one, for example).
local LINK_SLACK = 10

local function SameFight(a, b)
    if a.char ~= b.char then return false end
    if a.died and a.died == b.died then return true end
    local aStart, bStart = a.start or a.t, b.start or b.t
    return aStart - LINK_SLACK <= b.t and bStart - LINK_SLACK <= a.t
end

-- Same fight by time, or entries that list each other
local function Linked(a, b)
    return SameFight(a, b) or (a.char == b.char and tContains(a.enemies or {}, b.key)
        and tContains(b.enemies or {}, a.key))
end

local function Collect()
    local db = PvP.DB()
    local char = PvP.CharKey()
    stats = {}
    totals = { kill = 0, death = 0, n = 0 }
    local mine = {}
    for i = #db.encounters, 1, -1 do   -- newest first
        local e = db.encounters[i]
        if e.char == char and db.players[e.key] then
            local s = stats[e.key]
            if not s then
                s = { kill = 0, killOther = 0, death = 0, deathOther = 0, n = 0, list = {} }
                stats[e.key] = s
            end
            s.n = s.n + 1
            -- killing blows count plain, the ones someone else landed go in brackets
            -- a trade (both died) counts as a kill and a death
            if e.out == "kill" or e.out == "trade" then
                if e.kbThem == "You" or e.kbThemProbable then
                    s.kill = s.kill + 1
                else
                    s.killOther = s.killOther + 1
                end
            end
            if e.out == "death" or e.out == "trade" then
                if e.kbYou and e.kbYou == db.players[e.key].name then
                    s.death = s.death + 1
                else
                    s.deathOther = s.deathOther + 1
                end
            end
            table.insert(s.list, e)
            table.insert(mine, e)
        end
    end

    -- your deaths in a fight they were part of without killing you count in brackets,
    -- even when their own entry ended differently (they died before you did)
    local ownDeaths = {}
    for _, e in ipairs(mine) do
        if e.died then
            ownDeaths[e.key] = ownDeaths[e.key] or {}
            ownDeaths[e.key][e.died] = true
        end
    end
    for _, e in ipairs(mine) do
        if not e.died then
            local s, counted = stats[e.key], ownDeaths[e.key] or {}
            ownDeaths[e.key] = counted
            for _, other in ipairs(mine) do
                if other.died and not counted[other.died] and Linked(e, other) then
                    counted[other.died] = true
                    s.deathOther = s.deathOther + 1
                end
            end
        end
    end

    -- the totals count your deaths, not entries: dying once in a fight against
    -- three players is one death
    local deaths = {}
    for _, e in ipairs(mine) do
        totals.n = totals.n + 1
        if e.out == "kill" or e.out == "trade" then totals.kill = totals.kill + 1 end
        if e.out == "death" or e.out == "trade" then deaths[e.died or e.t] = true end
    end
    for _ in pairs(deaths) do totals.death = totals.death + 1 end
end

local function NewestKey()
    local db = PvP.DB()
    local char = PvP.CharKey()
    for i = #db.encounters, 1, -1 do
        local e = db.encounters[i]
        if e.char == char and stats[e.key] then return e.key end
    end
end

local COUNT_TIPS = {
    kill = { "Kills", "Your killing blows on them, \"Probably You\" included.\n\nIn brackets: they died in a fight with you, but someone else got the killing blow." },
    death = { "Deaths", "Their killing blows on you.\n\nIn brackets: they were in the fight when you died, but someone else got the killing blow." },
}

local function SetCountTip(region, which)
    region:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip_SetTitle(GameTooltip, COUNT_TIPS[which][1])
        GameTooltip_AddNormalLine(GameTooltip, COUNT_TIPS[which][2], true)
        GameTooltip:Show()
    end)
    region:SetScript("OnLeave", GameTooltip_Hide)
end

-- the bracket number: the cases someone else landed the killing blow
local function OtherText(other)
    return other > 0 and ("(" .. other .. ")") or ""
end

local function ClassColor(class)
    return (class and RAID_CLASS_COLORS[class]) or HIGHLIGHT_FONT_COLOR
end

local function FormatTime(t)
    local day = date("%Y%m%d", t)
    if day == date("%Y%m%d") then return "Today " .. date("%H:%M", t) end
    if day == date("%Y%m%d", time() - 86400) then return "Yesterday " .. date("%H:%M", t) end
    return date("%b %d, %H:%M", t)
end

local function LevelText(level)
    if level == -1 then return "??" end
    return level and tostring(level) or "?"
end

----------------------------------------------------------------------
-- Opponent list
----------------------------------------------------------------------
local RefreshDetail

local function UpdateSelection()
    frame.List.ScrollBox:ForEachFrame(function(button, node)
        local data = node:GetData()
        if button.SelectedOverlay then button.SelectedOverlay:SetShown(data.key == selectedKey) end
    end)
end

local function InitCategory(button, node)
    local data = node:GetData()
    button:SetHeaderText((data.icon or "") .. data.name .. " |cff8c826f(" .. data.count .. ")|r")
    button:SetTitleColor(false, NORMAL_FONT_COLOR)
    button:UpdateCollapsedState(node:IsCollapsed())
    button:SetClickHandler(function()
        node:ToggleCollapsed()
        button:UpdateCollapsedState(node:IsCollapsed())
        Collapsed()[data.id] = node:IsCollapsed() or nil
    end)
end

local function InitOpponent(button, node)
    local data = node:GetData()
    local p = PvP.DB().players[data.key]
    local s = stats[data.key]
    button.Label:SetText(p and p.name or "?")
    button.Label:SetTextColor(ClassColor(p and p.class):GetRGB())
    button.Kills:SetText(s and s.kill or 0)
    button.KillsOther:SetText(s and OtherText(s.killOther) or "")
    button.Kills:SetTextColor(COLOR_KILL:GetRGB())
    button.Deaths:SetText(s and s.death or 0)
    button.DeathsOther:SetText(s and OtherText(s.deathOther) or "")
    button.Deaths:SetTextColor(COLOR_DEATH:GetRGB())
    button.SelectedOverlay:SetShown(data.key == selectedKey)
    button:SetScript("OnClick", function()
        if selectedKey == data.key then return end
        Select(data.key)
        PlaySound(SOUNDKIT.UI_90_BLACKSMITHING_TREEITEMCLICK)
        UpdateSelection()
        RefreshDetail()
    end)
end

-- A level ("47") or level range ("47-49") in the search box, or nil.
local levelRange

local function ParseLevels(search)
    local low, high = strmatch(search, "^%s*(%d+)%s*%-%s*(%d+)%s*$")
    low = tonumber(low or strmatch(search, "^%s*(%d+)%s*$"))
    high = tonumber(high) or low
    if not low then return nil end
    if high < low then low, high = high, low end
    return { low, high }
end

-- At least one side's level in the fight lies within the range, borders included.
local function InLevelRange(e)
    for _, level in ipairs({ e.myLevel or 0, e.level or 0 }) do
        if level >= levelRange[1] and level <= levelRange[2] then return true end
    end
    return false
end

local searchText = ""

local function InLocation(e, search)
    for _, text in ipairs({ e.zone or "", e.sub or "" }) do
        if strfind(strlower(text), search, 1, true) then return true end
    end
    return false
end

-- Name, guild, class or race.
local function Matches(p, search)
    if search == "" then return true end
    for _, field in ipairs({ "name", "guild", "className", "raceName", "class", "race" }) do
        local text = p[field]
        if text and strfind(strlower(text), search, 1, true) then return true end
    end
    return false
end

-- Most recently fought first.
local function ByLastFight(a, b)
    if a.last ~= b.last then return a.last > b.last end
    return (a.name or "") < (b.name or "")
end

local function RefreshList()
    local list = frame.List
    local players = PvP.DB().players
    local search = strlower(list.SearchBox:GetText() or "")
    levelRange = ParseLevels(search)
    searchText = search
    local groups = { fav = {}, nem = {}, enemy = {}, same = {} }
    for key, s in pairs(stats) do
        local p = players[key]
        local match
        if levelRange then
            for _, e in ipairs(s.list) do
                if InLevelRange(e) then match = true break end
            end
        elseif p then
            match = Matches(p, search)
            for _, e in ipairs(s.list) do
                if match then break end
                match = InLocation(e, search)
            end
        end
        if p and match then
            local entry = { key = key, name = p.name, last = s.list[1] and s.list[1].t or 0 }
            if p.fav then table.insert(groups.fav, entry) end
            if p.nem then table.insert(groups.nem, entry) end
            table.insert(p.same and groups.same or groups.enemy, entry)
        end
    end

    local collapsed = Collapsed()
    local dataProvider = CreateTreeDataProvider()
    for _, c in ipairs(CATEGORIES) do
        local entries = groups[c.id]
        table.sort(entries, ByLastFight)
        local catNode = dataProvider:Insert({ id = c.id, name = c.name, icon = c.icon, count = #entries, isCategory = true })
        for _, entry in ipairs(entries) do catNode:Insert(entry) end
        catNode:SetCollapsed(collapsed[c.id] or false, false, true)
    end
    list.ScrollBox:SetDataProvider(dataProvider, ScrollBoxConstants.RetainScrollPosition)
    list.NoResultsText:SetShown(totals.n == 0)

    frame.Totals:SetFormattedText("Total: %s%d Kills|r, %s%d Deaths|r",
        COLOR_KILL:GenerateHexColorMarkup(), totals.kill, COLOR_DEATH:GenerateHexColorMarkup(), totals.death)
end

----------------------------------------------------------------------
-- Details pane
----------------------------------------------------------------------
-- A killing blow by a player other than this opponent gets their level.
local KB_TIPS = {
    probable = { "Probably You", "The kill was seen, but the game didn't report who landed the killing blow. "
        .. "Your own killing blows are always reported, your pet's are not, so most likely your pet got it. "
        .. "It could also have been a party member's pet, a player outside your group, an NPC or the "
        .. "environment; addons can't tell these apart." },
    someoneElse = { "Someone Else", "The kill was seen, but the game didn't report who landed the killing blow. "
        .. "Your own killing blows are always reported and you had no pet out, so it wasn't you: a party "
        .. "member's pet, a player outside your group, an NPC or the environment (e.g. falling)." },
    unknownDeath = { "Unknown", "The death recap didn't name who killed you." },
}

-- Killing blow text, plus the tooltip key when it isn't certain.
local function Killer(name, level, opponent, probable, unknownTip, notYou)
    if notYou and not name then return "Someone Else", "someoneElse" end
    if not name then
        if unknownTip == "unknownDeath" then return "Unknown", unknownTip end
        return "Probably You", "probable"
    end
    if probable then return "Probably You", "probable" end
    if level and name ~= opponent and name ~= "You" then
        return format("%s (%s)", name, LevelText(level))
    end
    return name
end

-- Labels, values and tooltip keys of the killing blow lines.
local function KillingBlowLines(e)
    local p = PvP.DB().players[e.key]
    local opponent = p and p.name
    local probable = e.kbThemProbable or (e.killSource and strfind(e.killSource, "pet assumed", 1, true))
    local you, youTip = Killer(e.kbYou, e.kbYouLevel, opponent, false, "unknownDeath")
    local them, themTip = Killer(e.kbThem, e.kbThemLevel, opponent, probable, "unknownKill", e.kbThemNotYou)
    if e.out == "trade" then
        return { "Killing Blow on You", "Killing Blow on Them" }, { you, them }, { youTip, themTip }
    elseif e.out == "death" then
        return { "Killing Blow" }, { you }, { youTip }
    elseif e.out == "kill" then
        return { "Killing Blow" }, { them }, { themTip }
    end
    return {}, {}, {}
end

local function InvolvedLists(e)
    local ours = {}
    for _, a in ipairs(e.allies or {}) do
        table.insert(ours, { name = a.name, class = a.class, level = a.level })
    end
    local db = PvP.DB()
    local keys, seen, levels = {}, { [e.key] = true }, {}
    local function Add(key)
        if key and not seen[key] then
            seen[key] = true
            table.insert(keys, key)
        end
    end
    for _, key in ipairs(e.enemies or {}) do Add(key) end
    -- their level at the time, from their own entry of this fight
    for _, other in ipairs(db.encounters) do
        if other ~= e and Linked(e, other) then
            Add(other.key)
            levels[other.key] = other.level
        end
    end
    local theirs = {}
    for _, key in ipairs(keys) do
        local p = db.players[key]
        if p then
            table.insert(theirs, { name = p.name, class = p.class, key = key, level = levels[key] })
        end
    end
    return ours, theirs
end

-- from: the encounter the name was clicked in; the matching one opens
local function SelectOpponent(key, from)
    if not key or key == selectedKey then return end
    Select(key)
    local linked
    if from then
        -- the same fight by time, or entries that list each other; the closest one wins
        for _, other in ipairs(PvP.DB().encounters) do
            if other.key == key and Linked(from, other) then
                if not linked or math.abs(other.t - from.t) < math.abs(linked.t - from.t) then
                    linked = other
                end
            end
        end
        if linked then OpenEncounters()[EncounterID(linked)] = true end
    end
    PlaySound(SOUNDKIT.UI_90_BLACKSMITHING_TREEITEMCLICK)
    -- open the player's group if needed and scroll them into view
    local scrollBox = frame.List.ScrollBox
    local provider = scrollBox:GetDataProvider()
    local node = provider and provider:FindElementDataByPredicate(function(n)
        return n:GetData().key == key
    end, TreeDataProviderConstants.IncludeCollapsed)
    if node then
        local parent = node:GetParent()
        if parent and parent:IsCollapsed() then
            parent:SetCollapsed(false)
            local id = parent:GetData() and parent:GetData().id
            if id then Collapsed()[id] = nil end
        end
        scrollBox:ScrollToElementData(node, ScrollBoxConstants.AlignNearest)
    end
    UpdateSelection()
    RefreshDetail()
    if linked then
        frame.Detail.ScrollBox:ScrollToElementDataByPredicate(function(data)
            return data.e == linked
        end, ScrollBoxConstants.AlignNearest)
    end
end

local HEADER_H = 26
local LINE_H = 20
local LINE_X = 25        -- detail indent, as in the currency list
local OPEN_GAP = 8       -- space below an open encounter

-- The detail rows of an encounter: label, value, optional killing blow tooltip,
-- or a list of names (Allies, Enemies) shown below each other.
local function DetailRows(e)
    local rows = {
        { label = "Levels", value = format("You %s / Them %s", LevelText(e.myLevel), LevelText(e.level)) },
        { label = "Damage Done",
            value = e.done and BreakUpLargeNumbers(e.done) or "?" },
        { label = "Damage Taken",
            value = e.takenShared and format("%s (from all enemy players)", BreakUpLargeNumbers(e.takenShared))
                or (e.taken and BreakUpLargeNumbers(e.taken)) or "?" },
    }
    local kbLabels, kbValues, kbTips = KillingBlowLines(e)
    for i, label in ipairs(kbLabels) do
        table.insert(rows, { label = label, value = kbValues[i], tip = kbTips[i] })
    end
    local allies, enemies = InvolvedLists(e)
    if #allies > 0 then table.insert(rows, { label = "Allies", names = allies }) end
    if #enemies > 0 then table.insert(rows, { label = "Enemies", names = enemies }) end
    return rows
end

local function ExpandedHeight(e)
    local lines = 0
    for _, r in ipairs(DetailRows(e)) do lines = lines + (r.names and #r.names or 1) end
    return HEADER_H + 4 + lines * LINE_H + OPEN_GAP
end

local function NameText(entry)
    return entry.level and format("%s (%s)", entry.name, LevelText(entry.level)) or entry.name
end

local function DetailLabel(row, i)
    row.DetailLabels = row.DetailLabels or {}
    local label = row.DetailLabels[i]
    if not label then
        label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightLeft")
        row.DetailLabels[i] = label
    end
    return label
end

-- Values are buttons so names can be clicked and killing blows explained.
local function DetailValue(row, i)
    row.DetailValues = row.DetailValues or {}
    local b = row.DetailValues[i]
    if not b then
        b = CreateFrame("Button", nil, row)
        b.Text = b:CreateFontString(nil, "ARTWORK", "GameFontHighlightRight")
        b.Text:SetPoint("RIGHT")
        b.Text:SetWordWrap(false)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetColorTexture(1, 1, 1, 0.08)
        hl:SetPoint("TOPLEFT", -3, 0)
        hl:SetPoint("BOTTOMRIGHT", 3, 0)
        b.Highlight = hl
        b:SetScript("OnLeave", GameTooltip_Hide)
        row.DetailValues[i] = b
    end
    return b
end

local function ShowDetails(row, e)
    for _, label in ipairs(row.DetailLabels or {}) do label:Hide() end
    for _, b in ipairs(row.DetailValues or {}) do b:Hide() end
    if not e then return end

    local maxValueW = math.max((row:GetWidth() or 0) - LINE_X - 110, 120)
    local y = -(HEADER_H + 4)
    local nLabel, nValue = 0, 0
    for _, r in ipairs(DetailRows(e)) do
        nLabel = nLabel + 1
        local label = DetailLabel(row, nLabel)
        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", LINE_X, y - 4)
        label:SetText(r.label)
        label:Show()
        local values = r.names or { { text = r.value, tip = r.tip } }
        for _, v in ipairs(values) do
            nValue = nValue + 1
            local b = DetailValue(row, nValue)
            b.Text:SetText(r.names and NameText(v) or v.text)
            if r.names then
                b.Text:SetTextColor(ClassColor(v.class ~= "" and v.class or nil):GetRGB())
            else
                b.Text:SetTextColor(HIGHLIGHT_FONT_COLOR:GetRGB())
            end
            b:SetSize(math.min(b.Text:GetUnboundedStringWidth(), maxValueW), LINE_H)
            b.Text:SetWidth(b:GetWidth())
            b:ClearAllPoints()
            b:SetPoint("TOPRIGHT", -10, y)
            -- enemy names select that player, uncertain killing blows explain themselves
            local clickable = v.key and v.key ~= selectedKey
            local tip = not r.names and v.tip and KB_TIPS[v.tip]
            b.Highlight:SetShown(clickable and true or false)
            b:SetScript("OnClick", clickable and function() SelectOpponent(v.key, e) end or nil)
            b:SetScript("OnEnter", tip and function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip_SetTitle(GameTooltip, tip[1])
                GameTooltip_AddNormalLine(GameTooltip, tip[2], true)
                GameTooltip:Show()
            end or nil)
            b:SetMouseClickEnabled(clickable and true or false)
            b:Show()
            y = y - LINE_H
        end
    end
end

local function InitEncounter(row, data)
    local e = data.e
    local h = row.Header
    local outcome = OUTCOMES[e.out] or OUTCOMES.none
    h.StateIcon:SetAtlas(data.open and "common-button-list-minus" or "common-button-list-plus", true)
    h.Outcome:SetText(outcome[1])
    h.Outcome:SetTextColor(outcome[2]:GetRGB())
    -- just the zone; the subzone shows on hover
    local sub = e.sub ~= "" and e.sub ~= e.zone and e.sub or nil
    h.Zone:SetText(e.zone or "")
    h.fullLocation = sub and (e.zone .. ", " .. sub) or e.zone
    if not h.ZoneHover then
        local hover = CreateFrame("Frame", nil, h)
        hover:SetAllPoints(h.Zone)
        hover:SetScript("OnEnter", function(self)
            if not h.fullLocation or (h.fullLocation == h.Zone:GetText() and not h.Zone:IsTruncated()) then
                return
            end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip_SetTitle(GameTooltip, h.fullLocation)
            GameTooltip:Show()
        end)
        hover:SetScript("OnLeave", GameTooltip_Hide)
        -- setting the scripts turns the mouse on, so clicks go to the header only after them
        hover:SetMouseClickEnabled(false)
        hover:SetPropagateMouseClicks(true)
        hover:SetPropagateMouseMotion(true)
        h.ZoneHover = hover
    end
    h.Time:SetText(FormatTime(e.t))
    ShowDetails(row, data.open and e or nil)
    h:SetScript("OnClick", function()
        local open = OpenEncounters()
        open[EncounterID(e)] = not open[EncounterID(e)] or nil
        PlaySound(SOUNDKIT.UI_90_BLACKSMITHING_TREEITEMCLICK)
        RefreshDetail(true)
    end)
end

local function RaceAtlas(p)
    if not p.race then return end
    local atlas = GetRaceAtlas(strlower(p.race), p.sex == 3 and "female" or "male", true)
    if C_Texture.GetAtlasInfo(atlas) then return atlas end
end

local function UpdateMarkButton(button, on, atlasOn, atlasOff)
    if atlasOn then
        local atlas = on and atlasOn or atlasOff
        button:GetNormalTexture():SetAtlas(atlas)
        button:GetHighlightTexture():SetAtlas(atlas)
    else
        button:GetNormalTexture():SetDesaturated(not on)
        button:GetNormalTexture():SetAlpha(on and 1 or 0.6)
    end
    button:GetHighlightTexture():SetAlpha(on and 0.2 or 0.4)
end

function RefreshDetail(retainScroll)
    local d = frame.Detail
    local p = selectedKey and PvP.DB().players[selectedKey]
    local s = selectedKey and stats[selectedKey]
    d.Content:SetShown(p ~= nil and s ~= nil)
    d.EmptyText:SetShown(not (p and s))
    if not (p and s) then return end

    local atlas = RaceAtlas(p)
    if atlas then
        d.Race:SetAtlas(atlas)
    elseif p.class then
        d.Race:SetAtlas(GetClassAtlas(strlower(p.class)))
    else
        d.Race:SetTexture(134400)   -- question mark icon
    end
    local coords = atlas and p.class and CLASS_ICON_TCOORDS[p.class]
    d.Class:SetShown(coords ~= nil)
    d.ClassRing:SetShown(coords ~= nil)
    if coords then d.Class:SetTexCoord(unpack(coords)) end

    d.Name:SetText(p.name or "?")
    d.Name:SetTextColor(ClassColor(p.class):GetRGB())
    d.Info:SetText(strtrim(format("Level %s %s %s", LevelText(p.level), p.raceName or "", p.className or "")))
    d.Guild:SetText(p.guild and ("<" .. p.guild .. ">") or "")

    UpdateMarkButton(d.Favorite, p.fav, "auctionhouse-icon-favorite", "auctionhouse-icon-favorite-off")
    UpdateMarkButton(d.Nemesis, p.nem)
    UpdateMarkButton(d.NoteButton, p.note)

    -- the note goes under the guild (or in its place); a second line moves the rest down
    local below = p.guild and d.Guild or d.Info
    d.Note:ClearAllPoints()
    d.Note:SetPoint("TOPLEFT", below, "BOTTOMLEFT", 0, -3)
    d.Note:SetPoint("RIGHT", -40, 0)   -- clear of the pencil
    d.Note:SetText(p.note or "")
    d.Note:SetShown(p.note ~= nil)
    local shift = (p.note and p.guild) and 14 or 0
    d.FirstStat:SetPoint("TOPLEFT", 14, -78 - shift)
    d.EncHeader:SetPoint("TOPLEFT", 16, -134 - shift)
    d.ScrollBox:SetPoint("TOPLEFT", 12, -150 - shift)

    d.Stats.kill:SetText(s.kill)
    d.Stats.death:SetText(s.death)
    d.Stats.kill.Other:SetText(OtherText(s.killOther))
    d.Stats.death.Other:SetText(OtherText(s.deathOther))
    d.Stats.n:SetText(s.n)

    local dataProvider = CreateDataProvider()
    -- a player that only matched by location shows just the fights there
    local byLocation = not levelRange and searchText ~= "" and not Matches(p, searchText)
    for _, e in ipairs(s.list) do
        local show
        if levelRange then
            show = InLevelRange(e)
        elseif byLocation then
            show = InLocation(e, searchText)
        else
            show = true
        end
        if show then
            dataProvider:Insert({ e = e, open = OpenEncounters()[EncounterID(e)] == true })
        end
    end
    d.ScrollBox:SetDataProvider(dataProvider,
        retainScroll and ScrollBoxConstants.RetainScrollPosition or ScrollBoxConstants.DiscardScrollPosition)
end

local function Refresh()
    if not frame or not frame:IsShown() then return end
    Collect()
    -- the player selected last time, else the one fought most recently
    if not (selectedKey and stats[selectedKey]) then
        local saved = ESFCharDB.pvpSelected
        Select(saved and stats[saved] and saved or NewestKey())
    end
    RefreshList()
    RefreshDetail(true)
end

----------------------------------------------------------------------
-- Building the window
----------------------------------------------------------------------
local function CreateSideTabs()
    local names = { "Open World", "Duels", "Battlegrounds" }
    local icons = TabIcons()
    local prev
    for i, name in ipairs(names) do
        local active = i == 1
        local tab = CreateFrame("Frame", nil, frame, "LargeSideTabButtonTemplate")
        if prev then
            tab:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, -2)
        else
            tab:SetPoint("TOPLEFT", frame, "TOPRIGHT", 0, -60)
        end
        tab.fillToInterior = true
        tab.Icon:SetTexture(icons[i])
        tab:SetChecked(active)
        tab.Icon:SetDesaturated(not active)
        if not active then
            tab:SetScript("OnMouseDown", nil)
            tab:SetScript("OnMouseUp", nil)
        end
        tab:SetScript("OnEnter", function(self)
            if active then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT", -4, -4)
                GameTooltip_SetTitle(GameTooltip, name)
                GameTooltip:Show()
            else
                ComingLaterTooltip(self, name)
            end
        end)
        tab:SetScript("OnLeave", GameTooltip_Hide)
        prev = tab
    end
end

local function CreateTopStrip()
    local character = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    character:SetSize(100, 22)
    character:SetPoint("TOPLEFT", 60, -36)
    character:SetText("Character")
    character:LockHighlight()

    local account = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    account:SetSize(100, 22)
    account:SetPoint("LEFT", character, "RIGHT", 4, 0)
    account:SetText("Account")
    account:Disable()
    account:SetMotionScriptsWhileDisabled(true)
    account:SetScript("OnEnter", function(self) ComingLaterTooltip(self) end)
    account:SetScript("OnLeave", GameTooltip_Hide)

    frame.Totals = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    frame.Totals:SetPoint("RIGHT", frame, "TOPRIGHT", -14, -47)
end

local function CreateList()
    local list = CreateFrame("Frame", nil, frame)
    frame.List = list
    list:SetWidth(LIST_W)
    list:SetPoint("TOPLEFT", 5, -72)
    list:SetPoint("BOTTOMLEFT", 5, 5)

    local bg = list:CreateTexture(nil, "BACKGROUND")
    bg:SetAtlas("Professions-background-summarylist")
    bg:SetAllPoints()

    local filter = CreateFrame("DropdownButton", nil, list, "WowStyle1FilterDropdownTemplate")
    filter:SetPoint("TOPRIGHT", -8, -9)
    filter:Disable()
    filter:SetMotionScriptsWhileDisabled(true)
    filter:SetScript("OnEnter", function(self) ComingLaterTooltip(self) end)
    filter:SetScript("OnLeave", GameTooltip_Hide)

    local search = CreateFrame("EditBox", nil, list, "SearchBoxTemplate")
    list.SearchBox = search
    search:SetAutoFocus(false)
    search:SetHeight(20)
    search:SetPoint("TOPLEFT", 13, -8)
    search:SetPoint("RIGHT", filter, "LEFT", -4, 0)
    search:HookScript("OnTextChanged", function()
        RefreshList()
        RefreshDetail(true)
    end)

    list.ScrollBox = CreateFrame("Frame", nil, list, "WowScrollBoxList")
    list.ScrollBox:SetPoint("TOPLEFT", 8, -46)
    list.ScrollBox:SetPoint("BOTTOMRIGHT", -20, 5)
    list.ScrollBar = CreateFrame("EventFrame", nil, list, "MinimalScrollBar")
    list.ScrollBar:SetPoint("TOPLEFT", list.ScrollBox, "TOPRIGHT")
    list.ScrollBar:SetPoint("BOTTOMLEFT", list.ScrollBox, "BOTTOMRIGHT")

    local view = CreateScrollBoxListTreeListView(10, 5, 5, 0, 5, 1)
    view:SetElementFactory(function(factory, node)
        if node:GetData().isCategory then
            factory("ESF_PvPCategoryTemplate", InitCategory)
        else
            factory("ESF_PvPOpponentTemplate", InitOpponent)
        end
    end)
    ScrollUtil.InitScrollBoxListWithScrollBar(list.ScrollBox, list.ScrollBar, view)

    list.NoResultsText = list:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    list.NoResultsText:SetWidth(240)
    list.NoResultsText:SetPoint("TOP", list.ScrollBox, "TOP", 0, -144)   -- below the four group headers
    list.NoResultsText:SetText("No open world fights recorded yet.")
end

local function CreateMarkButton(parent, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetNormalTexture(SKULL)
    b:SetHighlightTexture(SKULL, "ADD")
    b:SetScript("OnClick", onClick)
    b:SetScript("OnLeave", GameTooltip_Hide)
    return b
end

local function MarkTooltip(button, text)
    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
    GameTooltip_AddHighlightLine(GameTooltip, text)
    GameTooltip:Show()
end

-- The same dialog the friends list uses for notes
StaticPopupDialogs["ESF_PVP_NOTE"] = {
    text = SET_FRIENDNOTE_LABEL,
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 127,
    countInvisibleLetters = true,
    editBoxWidth = 350,
    OnShow = function(dialog, key)
        local p = PvP.DB().players[key]
        dialog:GetEditBox():SetText(p and p.note or "")
        dialog:GetEditBox():SetFocus()
    end,
    OnAccept = function(dialog, key)
        local p = PvP.DB().players[key]
        if not p then return end
        local text = strtrim(dialog:GetEditBox():GetText())
        p.note = text ~= "" and text or nil
        if frame and frame:IsShown() then RefreshDetail(true) end
    end,
    OnHide = function(dialog)
        dialog:GetEditBox():SetText("")
    end,
    EditBoxOnEnterPressed = function(editBox)
        local dialog = editBox:GetParent()
        StaticPopupDialogs["ESF_PVP_NOTE"].OnAccept(dialog, dialog.data)
        dialog:Hide()
    end,
    EditBoxOnEscapePressed = StaticPopup_StandardEditBoxOnEscapePressed,
    timeout = 0,
    exclusive = 1,
    whileDead = 1,
    hideOnEscape = 1,
}

local function CreateDetail()
    local d = CreateFrame("Frame", nil, frame)
    frame.Detail = d
    d:SetPoint("TOPLEFT", frame.List, "TOPRIGHT", 2, 0)
    d:SetPoint("BOTTOMRIGHT", -5, 5)

    local border = d:CreateTexture(nil, "BORDER")
    border:SetAtlas("common-insideframe")
    border:SetAllPoints()

    d.EmptyText = d:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    d.EmptyText:SetPoint("CENTER")
    d.EmptyText:SetText("Select an opponent.")

    local c = CreateFrame("Frame", nil, d)
    d.Content = c
    c:SetAllPoints()

    -- Round icons with the item border ring of the professions output icon
    d.Race = c:CreateTexture(nil, "ARTWORK")
    d.Race:SetSize(46, 46)
    d.Race:SetPoint("TOPLEFT", 18, -18)
    local raceMask = c:CreateMaskTexture()
    raceMask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    raceMask:SetPoint("TOPLEFT", d.Race, 2, -2)
    raceMask:SetPoint("BOTTOMRIGHT", d.Race, -2, 2)
    d.Race:AddMaskTexture(raceMask)
    local raceRing = c:CreateTexture(nil, "OVERLAY")
    raceRing:SetAtlas("auctionhouse-itemicon-border-white")
    raceRing:SetSize(68, 68)
    raceRing:SetPoint("CENTER", d.Race)

    d.Class = c:CreateTexture(nil, "OVERLAY", nil, 2)
    d.Class:SetTexture("Interface\\TargetingFrame\\UI-Classes-Circles")
    d.Class:SetSize(18, 18)
    d.Class:SetPoint("CENTER", d.Race, "BOTTOMRIGHT", -2, 2)
    d.ClassRing = c:CreateTexture(nil, "OVERLAY", nil, 3)
    d.ClassRing:SetAtlas("auctionhouse-itemicon-border-white")
    d.ClassRing:SetSize(27, 27)
    d.ClassRing:SetPoint("CENTER", d.Class)

    d.Name = c:CreateFontString(nil, "ARTWORK", "GameFontHighlightLarge")
    d.Name:SetPoint("TOPLEFT", d.Race, "TOPRIGHT", 14, -2)
    d.Name:SetPoint("RIGHT", -64, 0)
    d.Name:SetJustifyH("LEFT")
    d.Name:SetWordWrap(false)
    d.Info = c:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    d.Info:SetPoint("TOPLEFT", d.Name, "BOTTOMLEFT", 0, -4)
    d.Guild = c:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    d.Guild:SetPoint("TOPLEFT", d.Info, "BOTTOMLEFT", 0, -3)

    -- Favorite and Nemesis marks
    local function Toggle(field)
        local p = PvP.DB().players[selectedKey]
        if not p then return end
        p[field] = not p[field] or nil
        PlaySound(SOUNDKIT.UI_PROFESSION_TRACK_RECIPE_CHECKBOX)
        Refresh()
    end
    d.Nemesis = CreateMarkButton(c, function(self)
        Toggle("nem")
        MarkTooltip(self, PvP.DB().players[selectedKey].nem and "Remove Nemesis" or "Set Nemesis")
    end)
    d.Nemesis:SetSize(18, 18)
    d.Nemesis:SetPoint("TOPRIGHT", -14, -17)
    d.Nemesis:SetScript("OnEnter", function(self)
        MarkTooltip(self, PvP.DB().players[selectedKey].nem and "Remove Nemesis" or "Set Nemesis")
    end)

    d.Favorite = CreateMarkButton(c, function(self)
        Toggle("fav")
        MarkTooltip(self, PvP.DB().players[selectedKey].fav and BATTLE_PET_UNFAVORITE or BATTLE_PET_FAVORITE)
    end)
    d.Favorite:SetSize(20, 18)
    d.Favorite:SetPoint("RIGHT", d.Nemesis, "LEFT", -6, 0)
    d.Favorite:SetScript("OnEnter", function(self)
        MarkTooltip(self, PvP.DB().players[selectedKey].fav and BATTLE_PET_UNFAVORITE or BATTLE_PET_FAVORITE)
    end)

    -- Note: pencil below the star and skull, the note as a grey line under the guild
    d.Note = c:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    d.Note:SetTextColor(0.75, 0.75, 0.75)
    d.Note:SetJustifyH("LEFT")
    d.Note:SetWordWrap(false)
    local noteHover = CreateFrame("Frame", nil, c)
    noteHover:SetAllPoints(d.Note)
    noteHover:SetScript("OnEnter", function(self)
        if not d.Note:IsTruncated() then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip_AddHighlightLine(GameTooltip, d.Note:GetText(), true)
        GameTooltip:Show()
    end)
    noteHover:SetScript("OnLeave", GameTooltip_Hide)

    local function NoteTooltip(self)
        MarkTooltip(self, PvP.DB().players[selectedKey].note and "Edit Note" or "Add Note")
    end
    d.NoteButton = CreateFrame("Button", nil, c)
    d.NoteButton:SetSize(22, 22)
    d.NoteButton:SetNormalAtlas("Pencil-Icon")
    d.NoteButton:SetHighlightAtlas("Pencil-Icon", "ADD")
    d.NoteButton:SetPoint("TOPRIGHT", d.Nemesis, "BOTTOMRIGHT", 2, -6)
    d.NoteButton:SetScript("OnEnter", NoteTooltip)
    d.NoteButton:SetScript("OnLeave", GameTooltip_Hide)
    d.NoteButton:SetScript("OnClick", function()
        GameTooltip_Hide()
        local p = PvP.DB().players[selectedKey]
        if p then StaticPopup_Show("ESF_PVP_NOTE", p.name, nil, selectedKey) end
    end)

    -- Kills, Deaths, Fights
    d.Stats = {}
    local boxes = { { "kill", "Kills", COLOR_KILL }, { "death", "Deaths", COLOR_DEATH },
        { "n", "Fights", HIGHLIGHT_FONT_COLOR } }
    local prev
    for _, b in ipairs(boxes) do
        local box = CreateFrame("Frame", nil, c)
        box:SetSize(101, 42)
        if prev then
            box:SetPoint("LEFT", prev, "RIGHT", 5, 0)
        else
            box:SetPoint("TOPLEFT", 14, -78)
            d.FirstStat = box
        end
        local label = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetPoint("TOP", 0, -6)
        label:SetText(b[2])
        local value = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
        value:SetPoint("TOP", label, "BOTTOM", 0, -4)
        value:SetTextColor(b[3]:GetRGB())
        d.Stats[b[1]] = value
        -- the bracket number sits right of the centered value
        value.Other = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
        value.Other:SetPoint("LEFT", value, "RIGHT", 3, 0)
        value.Other:SetTextColor(0.55, 0.51, 0.44)
        if COUNT_TIPS[b[1]] then SetCountTip(box, b[1]) end
        prev = box
    end

    local header = c:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    header:SetPoint("TOPLEFT", 16, -134)
    d.EncHeader = header
    header:SetText("Encounters")
    local line = c:CreateTexture(nil, "ARTWORK")
    line:SetAtlas("Options_HorizontalDivider")
    line:SetHeight(2)
    line:SetPoint("LEFT", header, "RIGHT", 8, 0)
    line:SetPoint("RIGHT", -16, 0)

    d.ScrollBox = CreateFrame("Frame", nil, c, "WowScrollBoxList")
    d.ScrollBox:SetPoint("TOPLEFT", 12, -150)
    d.ScrollBox:SetPoint("BOTTOMRIGHT", -26, 10)
    d.ScrollBar = CreateFrame("EventFrame", nil, c, "MinimalScrollBar")
    d.ScrollBar:SetPoint("TOPLEFT", d.ScrollBox, "TOPRIGHT", 6, 0)
    d.ScrollBar:SetPoint("BOTTOMLEFT", d.ScrollBox, "BOTTOMRIGHT", 6, 0)

    local view = CreateScrollBoxListLinearView(0, 0, 0, 0, 2)
    view:SetElementInitializer("ESF_PvPEncounterTemplate", InitEncounter)
    view:SetElementExtentCalculator(function(_, data)
        return data.open and ExpandedHeight(data.e) or HEADER_H
    end)
    ScrollUtil.InitScrollBoxListWithScrollBar(d.ScrollBox, d.ScrollBar, view)
end

local function CreateWindow()
    frame = CreateFrame("Frame", "ESF_PvPFrame", UIParent, "PortraitFrameTemplate")
    frame:SetSize(FRAME_W, FRAME_H)
    frame:SetPoint("TOPLEFT", 16, -116)
    frame:SetToplevel(true)
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:Hide()
    frame:SetTitle("PvP (Beta) - Open World")   -- each tab gets its own title
    frame:SetPortraitToClassIcon(select(2, UnitClass("player")))
    SetTextureWithAddressModeOptions(frame.Bg, "Profession-Background-Overview")
    frame.TopTileStreaks:Hide()
    table.insert(UISpecialFrames, frame:GetName())

    CreateSideTabs()
    CreateTopStrip()
    CreateList()
    CreateDetail()

    frame:SetScript("OnShow", function()
        PlaySound(SOUNDKIT.IG_CHARACTER_INFO_OPEN)
        Refresh()
    end)
    frame:SetScript("OnHide", function()
        PlaySound(SOUNDKIT.IG_CHARACTER_INFO_CLOSE)
    end)
end

function PvP:ToggleWindow()
    if not frame then CreateWindow() end
    frame:SetShown(not frame:IsShown())
end

function PvP:HideWindow()
    if frame then frame:Hide() end
end

function PvP:OnDataChanged()
    Refresh()
end
