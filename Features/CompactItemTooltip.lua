-- Rewrites verbose stat effects on item tooltips into short stat lines and puts them, in a fixed
-- order, ahead of the other effects (Equip, Use, Chance on hit).
local ADDON, ESF = ...

local active = false   -- module on and available
local settingOn = {}   -- checkbox key -> value

-- Print effect lines that no pattern handles.
local DEBUG_UNMATCHED = false

----------------------------------------------------------------------
-- Checkboxes, in menu order
----------------------------------------------------------------------
local SETTINGS = {
    { key = "attackPower",       group = "Melee and Ranged", label = "Attack Power" },
    { key = "rangedAttackPower", group = "Melee and Ranged", label = "Ranged Attack Power" },
    { key = "hit",               group = "Melee and Ranged", label = "Hit Chance" },
    { key = "crit",              group = "Melee and Ranged", label = "Crit Chance" },
    { key = "spellPower",        group = "Spell",            label = "Spell Damage and Healing",
      tooltip = "Also covers damage of a single school, e.g. +15 Fire Spell Damage." },
    { key = "spellHit",          group = "Spell",            label = "Spell Hit Chance" },
    { key = "spellCrit",         group = "Spell",            label = "Spell Crit Chance" },
    { key = "mp5",               group = "Spell",            label = "Mana per 5 Sec." },
    { key = "defense",           group = "Defenses",         label = "Defense" },
    { key = "dodge",             group = "Defenses",         label = "Dodge Chance" },
    { key = "parry",             group = "Defenses",         label = "Parry Chance" },
    { key = "blockChance",       group = "Defenses",         label = "Block Chance" },
    { key = "blockValue",        group = "Defenses",         label = "Block Value" },
    { key = "conditional",       group = "Conditions",       label = "Conditional Effects",
      tooltip = "Stats with an area bonus, e.g. tripled in Forest and Grassland areas. Unchecked, these lines stay as written on the item." },
}

----------------------------------------------------------------------
-- Stats, in display order on the tooltip
----------------------------------------------------------------------
local STATS = {
    { key = "attackPower",       setting = "attackPower",       suffix = " Attack Power" },
    { key = "rangedAttackPower", setting = "rangedAttackPower", suffix = " Ranged Attack Power" },
    { key = "hit",               setting = "hit",               suffix = "% Hit Chance" },
    { key = "crit",              setting = "crit",              suffix = "% Crit Chance" },
    { key = "spellDamage",       setting = "spellPower",        suffix = " Spell Damage" },
    { key = "spellHealing",      setting = "spellPower",        suffix = " Spell Healing" },
    { key = "spellHit",          setting = "spellHit",          suffix = "% Spell Hit Chance" },
    { key = "spellCrit",         setting = "spellCrit",         suffix = "% Spell Crit Chance" },
    { key = "mp5",               setting = "mp5",               suffix = " Mana per 5 sec." },
    { key = "defense",           setting = "defense",           suffix = " Defense" },
    { key = "dodge",             setting = "dodge",             suffix = "% Dodge Chance" },
    { key = "parry",             setting = "parry",             suffix = "% Parry Chance" },
    { key = "blockChance",       setting = "blockChance",       suffix = "% Block Chance" },
    { key = "blockValue",        setting = "blockValue",        suffix = " Block Value" },
}
local statByKey = {}
for i, s in ipairs(STATS) do
    s.order = i
    statByKey[s.key] = s
end

-- lower case name -> display name
local SCHOOLS = { arcane = "Arcane", fire = "Fire", frost = "Frost", holy = "Holy", nature = "Nature", shadow = "Shadow" }

-- Effect text (without "Equip: " / "(n) Set: ") -> list of { stat, value [, school] }.
-- Anchored templates; only wording known from the English client is listed here. Capitalization
-- differs between items ("critical strike" / "Critical Strike"), so text and patterns are
-- compared in lower case.
local RULES = {
    { "^%+(%d+) Attack Power%.$", function(v) return { { "attackPower", v } } end },
    { "^%+(%d+) ranged Attack Power%.$", function(v) return { { "rangedAttackPower", v } } end },
    { "^Improves your chance to hit by (%d+%.?%d*)%%%.$", function(v) return { { "hit", v } } end },
    { "^Improves your chance to get a critical strike by (%d+%.?%d*)%%%.$", function(v) return { { "crit", v } } end },
    { "^Increases damage and healing done by magical spells and effects by up to (%d+)%.$",
        function(v) return { { "spellDamage", v }, { "spellHealing", v } } end },
    { "^Increases healing done by up to (%d+) and damage done by up to (%d+) for all magical spells and effects%.$",
        function(heal, dmg) return { { "spellDamage", dmg }, { "spellHealing", heal } } end },
    { "^Increases damage done by magical spells and effects by up to (%d+)%.$",
        function(v) return { { "spellDamage", v } } end },
    { "^Increases damage done by (%a+) spells and effects by up to (%d+)%.$",
        function(school, v) if SCHOOLS[school] then return { { "spellDamage", v, SCHOOLS[school] } } end end },
    { "^Increases healing done by spells and effects by up to (%d+)%.$", function(v) return { { "spellHealing", v } } end },
    { "^Improves your chance to hit with spells by (%d+%.?%d*)%%%.$", function(v) return { { "spellHit", v } } end },
    { "^Improves your chance to get a critical strike with spells by (%d+%.?%d*)%%%.$", function(v) return { { "spellCrit", v } } end },
    { "^Restores (%d+) mana per 5 sec%.$", function(v) return { { "mp5", v } } end },
    { "^Increased Defense %+(%d+)%.$", function(v) return { { "defense", v } } end },
    { "^Increases your chance to dodge an attack by (%d+%.?%d*)%%%.$", function(v) return { { "dodge", v } } end },
    { "^Increases your chance to parry an attack by (%d+%.?%d*)%%%.$", function(v) return { { "parry", v } } end },
    { "^Increases your chance to block attacks with a shield by (%d+%.?%d*)%%%.$", function(v) return { { "blockChance", v } } end },
    { "^Increases the block value of your shield by (%d+)%.$", function(v) return { { "blockValue", v } } end },
}

for _, r in ipairs(RULES) do r[1] = strlower(r[1]) end

-- Short entries for an effect, or nil if it isn't handled or its checkbox is off.
local function Parse(body)
    body = strlower(body)
    for _, r in ipairs(RULES) do
        local a, b = strmatch(body, r[1])
        if a then
            local list = r[2](a, b)
            if not list then return end
            local entries = {}
            for _, e in ipairs(list) do
                local stat = statByKey[e[1]]
                if not settingOn[stat.setting] then return end
                local name = e[3] and (" " .. e[3] .. stat.suffix) or stat.suffix
                -- single-school damage sorts right after general spell damage
                entries[#entries + 1] = { order = stat.order + (e[3] and 0.5 or 0), text = "+" .. e[2] .. name }
            end
            return entries
        end
    end
end

local function SortEntries(entries)
    for i, e in ipairs(entries) do e.index = i end
    table.sort(entries, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.index < b.index
    end)
end

----------------------------------------------------------------------
-- Conditional effects
----------------------------------------------------------------------
-- A stat that always applies plus an extra in some areas. The stat gets a star, and a darker,
-- indented row below it explains the extra.
--   "... This effect is tripled in Forest and Grassland areas."
--   "Restores 3 Mana per 5 sec. Restores an additional 6 Mana per 5 sec in Haunted areas."
-- Effects that only exist in an area keep their original line.
local STAR_SIZE = 9
local STAR_OFFSET_Y = -1       -- negative moves the star down
local STAR_COLOR = "15:138:0"   -- r:g:b of #0F8A00
local CONDITION_COLOR = "ff0f8a00"
local INDENT_PX = 12           -- condition row indent
local GAP_PX = 2               -- between star and text
local STAR_PATH = "Interface\\AddOns\\" .. ADDON .. "\\Textures\\Asterisk"
local STAR = "|T" .. STAR_PATH .. ":" .. STAR_SIZE .. ":" .. STAR_SIZE .. ":0:" .. STAR_OFFSET_Y
    .. ":64:64:0:64:0:64:" .. STAR_COLOR .. "|t"

-- Empty space of an exact width: a fully transparent corner pixel of the star texture.
local function Spacer(width)
    return "|T" .. STAR_PATH .. ":1:" .. width .. ":0:0:64:64:0:1:0:1|t"
end

local CONDITION_START = Spacer(INDENT_PX) .. STAR .. Spacer(GAP_PX)
local CONDITION_WRAP = Spacer(INDENT_PX + STAR_SIZE + GAP_PX)   -- lines up with the text above

-- Effect text -> entries, condition text (nil if the effect has no condition we handle).
local function ParseConditional(body)
    if not settingOn.conditional then return end
    local lower = strlower(body)

    local cut = strfind(lower, "%. this effect is %a+ in .+ areas%.$")
    if cut then
        local entries = Parse(strsub(body, 1, cut))
        if not entries then return end
        local condition = strsub(body, cut + 17)   -- "tripled in Forest and Grassland areas."
        return entries, strupper(strsub(condition, 1, 1)) .. strsub(condition, 2)
    end

    local base, extra = strmatch(lower, "^restores (%d+) mana per 5 sec%. restores an additional (%d+) mana per 5 sec in .+ areas%.$")
    if base then
        local entries = Parse("Restores " .. base .. " mana per 5 sec.")
        if not entries then return end
        local area = strsub(body, strfind(lower, " in [^.]+ areas%.$") + 4)   -- "Haunted areas."
        return entries, "Additional " .. extra .. " Mana per 5 sec. in " .. area
    end
end

-- Stat rows with a star (the condition row is added by WrapCondition).
local function StarRows(entries, prefix)
    prefix = prefix or ""
    local rows = {}
    for _, e in ipairs(entries) do rows[#rows + 1] = prefix .. e.text .. " " .. STAR end
    return table.concat(rows, "\n")
end

local measure

local function TextWidth(fs, text)
    if not measure then
        measure = UIParent:CreateFontString(nil, "BACKGROUND")
        measure:Hide()
    end
    local font, size, flags = fs:GetFont()
    if not font then return 0 end
    measure:SetFont(font, size, flags)
    measure:SetText(text)
    return measure:GetStringWidth()
end

-- The condition row, broken into lines that fit `width`. Lines after the first are indented to
-- where the text after the star starts, which the tooltip's own wrapping can't do.
local function WrapCondition(fs, condition, width)
    local rows, row = {}, nil
    local lead = CONDITION_START
    for word in string.gmatch(condition, "%S+") do
        local try = row and (row .. " " .. word) or word
        if row and width and TextWidth(fs, lead .. try) > width then
            rows[#rows + 1] = lead .. "|c" .. CONDITION_COLOR .. row .. "|r"
            lead = CONDITION_WRAP
            row = word
        else
            row = try
        end
    end
    rows[#rows + 1] = lead .. "|c" .. CONDITION_COLOR .. (row or "") .. "|r"
    return table.concat(rows, "\n")
end

----------------------------------------------------------------------
-- Tooltip
----------------------------------------------------------------------
local reported = {}

local function ReportUnmatched(text)
    if not reported[text] then
        reported[text] = true
        print("|cff33ff99ESF|r unmatched tooltip line: " .. text)
    end
end

local function IsEffect(text)
    return strfind(text, "^Equip: ") or strfind(text, "^Use: ") or strfind(text, "^Chance on hit: ")
end

local written = setmetatable({}, { __mode = "k" })   -- FontString -> text we set on it

-- Two stats in one tooltip line are split by a line break, which has no gap between the rows.
-- Separate tooltip lines are 2 px apart, so those lines get the same spacing until the tooltip
-- is cleared (the FontStrings are reused for other tooltips).
local LINE_GAP = 2
local spaced = {}   -- tooltip -> { FontString -> original spacing }

local function ResetSpacing(tooltip)
    local list = spaced[tooltip]
    if not list then return end
    for fs, gap in pairs(list) do fs:SetSpacing(gap) end
    spaced[tooltip] = nil
end

local function SetLine(tooltip, fs, text)
    local list = spaced[tooltip]
    if strfind(text, "\n", 1, true) then
        if not list then
            list = {}
            spaced[tooltip] = list
        end
        if list[fs] == nil then list[fs] = fs:GetSpacing() end
        fs:SetSpacing(LINE_GAP)
    elseif list and list[fs] ~= nil then
        fs:SetSpacing(list[fs])
        list[fs] = nil
    end
    fs:SetText(text)
end

local hooked = {}

local function OnItemTooltip(tooltip)
    if not active then return end   -- hooks can't be removed, so the state is checked here
    if not hooked[tooltip] and tooltip.HookScript then
        hooked[tooltip] = true
        tooltip:HookScript("OnTooltipCleared", ResetSpacing)
    end
    local name = tooltip.GetName and tooltip:GetName()
    if not name then return end

    local lines = {}
    for i = 1, tooltip:NumLines() do
        local fs = _G[name .. "TextLeft" .. i]
        local text = fs and fs:GetText()
        if text and issecretvalue and issecretvalue(text) then return end
        if text and written[fs] == text then return end   -- this tooltip is already rewritten
        lines[i] = { fs = fs, text = text }
    end

    local changed = false
    local pending = {}   -- conditional slots to fit once the tooltip has its width

    -- the effect block: the first run of Equip / Use / Chance on hit lines
    local first, last
    for i, l in ipairs(lines) do
        if l.text and IsEffect(l.text) then
            first = first or i
            last = i
        elseif first then
            break
        end
    end

    if first then
        local shorts, slots, blocks, others = {}, 0, {}, {}
        for i = first, last do
            local l = lines[i]
            local body = strmatch(l.text, "^Equip: (.+)$")
            local entries = body and Parse(body)
            local condEntries, condition
            if body and not entries then condEntries, condition = ParseConditional(body) end
            if entries then
                slots = slots + 1
                for _, e in ipairs(entries) do shorts[#shorts + 1] = e end
                l.isShort = true
            elseif condEntries then
                SortEntries(condEntries)
                blocks[#blocks + 1] = { order = condEntries[1].order, head = StarRows(condEntries), condition = condition }
                l.isShort = true
            else
                if DEBUG_UNMATCHED and body then ReportUnmatched(l.text) end
                others[#others + 1] = l
            end
        end

        if slots > 0 or #blocks > 0 then
            SortEntries(shorts)
            SortEntries(blocks)
            -- short lines keep the color of the first shortened line (equip green)
            local r, g, b
            for i = first, last do
                if lines[i].isShort then r, g, b = lines[i].fs:GetTextColor() break end
            end
            local otherColors = {}
            for k, l in ipairs(others) do otherColors[k] = { l.fs:GetTextColor() } end

            -- one entry per slot, the last short slot takes whatever is left
            local texts = {}
            for k = 1, slots do
                if k < slots then
                    texts[k] = shorts[k].text
                else
                    local rest = {}
                    for j = slots, #shorts do rest[#rest + 1] = shorts[j].text end
                    texts[k] = table.concat(rest, "\n")
                end
            end
            local slot = first
            for _, text in ipairs(texts) do
                local fs = lines[slot].fs
                SetLine(tooltip, fs, text)
                fs:SetTextColor(r, g, b)
                written[fs] = text
                slot = slot + 1
            end
            -- conditional blocks follow, one slot each; the condition row is fitted after the
            -- tooltip knows its width
            for _, block in ipairs(blocks) do
                local fs = lines[slot].fs
                local text = block.head .. "\n" .. WrapCondition(fs, block.condition)
                SetLine(tooltip, fs, text)
                fs:SetTextColor(r, g, b)
                written[fs] = text
                pending[#pending + 1] = { fs = fs, head = block.head, condition = block.condition }
                slot = slot + 1
            end
            for k, l in ipairs(others) do
                local fs = lines[slot].fs
                SetLine(tooltip, fs, l.text)
                fs:SetTextColor(unpack(otherColors[k]))
                slot = slot + 1
            end
            changed = true
        end
    end

    -- set bonuses stay in the set section and are shortened in place
    for _, l in ipairs(lines) do
        local prefix, body
        if l.text then prefix, body = strmatch(l.text, "^(%(%d+%) Set: )(.+)$") end
        if body then
            local entries = Parse(body)
            local condEntries, condition
            if not entries then condEntries, condition = ParseConditional(body) end
            local text
            if entries then
                SortEntries(entries)
                local out = {}
                for _, e in ipairs(entries) do out[#out + 1] = prefix .. e.text end
                text = table.concat(out, "\n")
            elseif condEntries then
                SortEntries(condEntries)
                local head = StarRows(condEntries, prefix)
                text = head .. "\n" .. WrapCondition(l.fs, condition)
                pending[#pending + 1] = { fs = l.fs, head = head, condition = condition }
            end
            if text then
                SetLine(tooltip, l.fs, text)
                written[l.fs] = text
                changed = true
            elseif DEBUG_UNMATCHED then
                ReportUnmatched(l.text)
            end
        end
    end

    -- lines changed size: let the tooltip recalculate width and height
    if changed then tooltip:Show() end

    if #pending > 0 then
        local inner = tooltip:GetWidth() - 20   -- left + right inset of tooltip lines
        for _, p in ipairs(pending) do
            local text = p.head .. "\n" .. WrapCondition(p.fs, p.condition, inner)
            SetLine(tooltip, p.fs, text)
            written[p.fs] = text
        end
        tooltip:Show()
    end
end

if TooltipDataProcessor and Enum.TooltipDataType and Enum.TooltipDataType.Item then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, OnItemTooltip)
end

----------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------
-- carry over the on/off state saved under the old key
table.insert(ESF.onLoad, function()
    if ESFDB.compactItemTooltip == nil and ESFDB.spellPowerTooltip ~= nil then
        ESFDB.compactItemTooltip = ESFDB.spellPowerTooltip
    end
    ESFDB.spellPowerTooltip = nil
end)

local mod
mod = ESF:Module({
    name = "Compact Item Tooltip", key = "compactItemTooltip",
    desc = "Shorter item tooltips for many item stats and effects",
    note = "Rewrites long item stats and effects into short lines, like +10 Spell Damage.",
    -- the patterns only match the English tooltip text
    unavailable = function()
        return strsub(ESF:GetLocale(), 1, 2) ~= "en" and "English client only" or nil
    end,
    onChange = function() active = mod:IsOn() end,
})

for _, s in ipairs(SETTINGS) do
    ESF:Section(s.group)
    ESF:Checkbox({
        key = "compactTooltip_" .. s.key, label = s.label, default = true, tooltip = s.tooltip,
        onChange = function(on) settingOn[s.key] = on end,
    })
end
