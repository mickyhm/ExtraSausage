-- Open world PvP history: who you fought, kills, deaths and trades.
-- Forever gives addons no combat log, so each fight is read from Blizzard's damage
-- meter once combat has ended (its values are secret during combat), deaths come
-- from the death recap, kills from PARTY_KILL and from seeing the enemy die.
local ADDON, ESF = ...

local TRADE_WINDOW = 30   -- seconds between both deaths for a trade
local SLACK = 5           -- seconds a kill or death may fall outside its fight
local PROCESS_DELAY = 1.5 -- seconds after combat before the fight is read
local MERGE_GAP = 30      -- seconds without contact before a fight with a player counts as over
local LINK_GAP = 10       -- players fought this close together share a fight

local PvP = {}
ESF.PvP = PvP

local mod
local function Enabled() return mod and mod:IsOn() end

local function Plain(v)
    if issecretvalue and issecretvalue(v) then return nil end
    return v
end

local function RawName(name)
    name = Plain(name)
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

-- Characters have a first and a last name. Unit and GUID functions return the two
-- separately, the damage meter, death recap and chat as "First Last".
local function FullName(first, last)
    first, last = RawName(first), RawName(last)
    if not first then return nil end
    return last and (first .. " " .. last) or first
end

local function ShortName(name)
    return RawName(name)
end

local function IsPlayerGUID(guid)
    guid = Plain(guid)
    return type(guid) == "string" and strfind(guid, "^Player%-") ~= nil
end

function PvP.CharKey()
    return UnitName("player") .. "-" .. (GetNormalizedRealmName() or "")
end

function PvP.DB()
    ESFDB.pvpData = ESFDB.pvpData or {}
    local db = ESFDB.pvpData
    db.players = db.players or {}
    db.encounters = db.encounters or {}
    if db.realmsSplit then
        -- rejoin last names that were stored separately
        for _, p in pairs(db.players) do
            if p.name and p.realm then p.name = p.name .. " " .. p.realm end
            p.realm = nil
        end
        db.realmsSplit = nil
    end
    return db
end

function PvP:Changed()
    if self.OnDataChanged then self:OnDataChanged() end
end

----------------------------------------------------------------------
-- Open world only
----------------------------------------------------------------------
-- Battlegrounds, arenas and dungeons are all instances; a fight that touched
-- one, or that overlapped a duel, is never recorded.
local function InOpenWorld()
    local inInstance, instanceType = IsInInstance()
    return not inInstance and (instanceType == nil or instanceType == "none")
end

local duelSince = 0      -- a duel was requested or started at this time
local duelEnded = 0
local DUEL_TIMEOUT = 300   -- seconds a request counts without DUEL_FINISHED (declined requests)
local combatStart = 0
local combatInWorld = true

local function DuelStarted() duelSince = time() end

-- Duels are always same faction, so only same-faction opponents are dropped.
local function DuelTouched(startT)
    if duelSince > 0 and time() - duelSince < DUEL_TIMEOUT then return true end
    return duelEnded > 0 and duelEnded >= startT - SLACK
end

if StartDuel then hooksecurefunc("StartDuel", DuelStarted) end

----------------------------------------------------------------------
-- Players seen during a fight (level, guild and faction need a unit token)
----------------------------------------------------------------------
local RACE_FACTION = {
    Human = "Alliance", Dwarf = "Alliance", NightElf = "Alliance", Gnome = "Alliance",
    Orc = "Horde", Scourge = "Horde", Tauren = "Horde", Troll = "Horde",
}

local seenByName = {}   -- short name -> { guid, level, guild, faction }
local seenByGUID = {}   -- the same records by GUID, for when the name is hidden

-- Any player counts, not only attackable ones: a player you target before they
-- flag for PvP isn't attackable yet. Values that come back secret are skipped
-- and don't overwrite what was seen earlier.
local petOwners = {}   -- pet name -> owner name

local function OwnerPattern(fmt)
    return fmt and "^" .. fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%s", "(.+)") .. "$"
end
local OWNER_PATTERNS = {}
for _, fmt in ipairs({ UNITNAME_TITLE_PET, UNITNAME_TITLE_MINION, UNITNAME_TITLE_GUARDIAN,
    UNITNAME_TITLE_CREATION, UNITNAME_TITLE_COMPANION, UNITNAME_TITLE_CHARM }) do
    table.insert(OWNER_PATTERNS, OwnerPattern(fmt))
end

-- Another player's pet or summon (Mechanical Dragonling and the like): the owner
-- is only named in its tooltip ("Name's Pet", "Name's Guardian").
local function RememberPet(unit)
    local name = RawName(UnitName(unit))
    local info = name and C_TooltipInfo and C_TooltipInfo.GetUnit(unit)
    for _, line in ipairs(info and info.lines or {}) do
        local text = Plain(line.leftText)
        if type(text) == "string" then
            for _, pattern in ipairs(OWNER_PATTERNS) do
                local owner = strmatch(text, pattern)
                if owner then
                    petOwners[name] = ShortName(owner)
                    return
                end
            end
        end
    end
end

local function Remember(unit)
    if not UnitExists(unit) or UnitIsUnit(unit, "player") then return end
    if not UnitIsPlayer(unit) and UnitPlayerControlled(unit) then
        if not UnitIsUnit(unit, "pet") then RememberPet(unit) end
        return
    end
    if not UnitIsPlayer(unit) then return end
    local name = FullName(UnitName(unit))
    local guid = Plain(UnitGUID(unit))
    if not IsPlayerGUID(guid) then return end
    local seen = (name and seenByName[name]) or seenByGUID[guid] or {}
    if name then seenByName[name] = seen end
    seenByGUID[guid] = seen
    seen.guid = guid
    seen.level = Plain(UnitLevel(unit)) or seen.level
    seen.guild = Plain((GetGuildInfo(unit))) or seen.guild
    seen.faction = Plain((UnitFactionGroup(unit))) or seen.faction
    seen.name = name or seen.name
    -- an enemy seen dead after being seen alive died just now
    if UnitIsFriend("player", unit) then return end
    local dead = Plain(UnitIsDeadOrGhost(unit))
    if dead == true then
        if seen.alive then seen.diedAt, seen.alive = time(), nil end
    elseif dead == false then
        seen.alive, seen.diedAt = true, nil
    end
end

-- Everyone visible right now, so a fight is read with the freshest levels.
local function RememberVisible()
    Remember("target")
    Remember("focus")
    Remember("mouseover")
    for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
        local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if unit then Remember(unit) end
    end
end

----------------------------------------------------------------------
-- Contacts: moments you and an enemy player actually interacted
----------------------------------------------------------------------
-- The damage meter has no timestamps and merges everything while you stay in
-- combat, mobs included. So when a fight with a player started and ended comes
-- from these contacts, seen through unit tokens (target, pet target, nameplates).
local CONTACT_JOIN = 10   -- seconds; contacts closer than this form one stretch
local contacts = {}       -- guid -> { { first, last }, ... }

local function AddContact(guid, t)
    t = t or time()
    local list = contacts[guid]
    if not list then
        list = {}
        contacts[guid] = list
    end
    local last = list[#list]
    if last and t - last[2] <= CONTACT_JOIN and t >= last[1] then
        last[2] = math.max(last[2], t)
    else
        table.insert(list, { t, t })
        table.sort(list, function(a, b) return a[1] < b[1] end)
    end
end

local function EnemyGUID(unit)
    if not UnitExists(unit) or not UnitIsPlayer(unit) or UnitIsFriend("player", unit) then return end
    local guid = Plain(UnitGUID(unit))
    return IsPlayerGUID(guid) and guid or nil
end

local function TargetsUs(unit)
    local target = unit .. "target"
    return UnitExists(target) and (UnitIsUnit(target, "player") or UnitIsUnit(target, "pet"))
end

local function EnemyUnits()
    local units = { "target", "focus", "mouseover", "pettarget" }
    for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
        local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if unit then table.insert(units, unit) end
    end
    return units
end

-- Someone took damage or healing (UNIT_COMBAT): an enemy player you or your pet
-- are fighting, or you or your pet while an enemy player has you targeted.
local function OnUnitCombat(unit)
    if not UnitAffectingCombat("player") then return end
    if unit == "player" or unit == "pet" then
        for _, u in ipairs(EnemyUnits()) do
            local guid = EnemyGUID(u)
            if guid and TargetsUs(u) then
                AddContact(guid)
                Remember(u)
            end
        end
        return
    end
    local guid = EnemyGUID(unit)
    if guid and (UnitIsUnit(unit, "target") or UnitIsUnit(unit, "pettarget") or TargetsUs(unit)) then
        AddContact(guid)
        Remember(unit)
    end
end

-- An enemy player in combat turns to you or your pet.
local function OnUnitTarget(unit)
    if not UnitAffectingCombat("player") then return end
    local guid = EnemyGUID(unit)
    if guid and UnitAffectingCombat(unit) and TargetsUs(unit) then AddContact(guid) end
end

-- Stretches of contact with a player within [from, to], joined when the pause
-- between them is shorter than MERGE_GAP.
local function ContactSpans(guid, from, to)
    local spans = {}
    for _, c in ipairs(guid and contacts[guid] or {}) do
        if c[2] >= from and c[1] <= to then
            local last = spans[#spans]
            if last and c[1] - last[2] <= MERGE_GAP then
                last[2] = math.max(last[2], c[2])
            else
                table.insert(spans, { c[1], c[2] })
            end
        end
    end
    return spans
end

local function ForgetOldContacts()
    local limit = time() - 1800
    for guid, list in pairs(contacts) do
        for i = #list, 1, -1 do
            if list[i][2] < limit then table.remove(list, i) end
        end
        if #list == 0 then contacts[guid] = nil end
    end
end

----------------------------------------------------------------------
-- Player records
----------------------------------------------------------------------
-- An opponent only known by name is stored as "name:<Name>" and moved to its
-- GUID as soon as that turns up.
local function MergeNameKey(guid, name)
    local db = PvP.DB()
    local old = "name:" .. name
    local rec = db.players[old]
    if not rec then return end
    local new = db.players[guid] or {}
    for k, v in pairs(rec) do
        if new[k] == nil then new[k] = v end
    end
    db.players[guid] = new
    db.players[old] = nil
    for _, e in ipairs(db.encounters) do
        if e.key == old then e.key = guid end
    end
end

local function UpdatePlayer(guid, name, info)
    local db = PvP.DB()
    local seen = name and seenByName[name]
    guid = guid or (seen and seen.guid)
    if guid and name then MergeNameKey(guid, name) end
    local key = guid or ("name:" .. name)
    local p = db.players[key] or {}
    db.players[key] = p
    p.name = name or p.name
    if guid then
        local className, class, raceName, race, sex = GetPlayerInfoByGUID(guid)
        p.className = Plain(className) or p.className
        p.class = Plain(class) or p.class
        p.raceName = Plain(raceName) or p.raceName
        p.race = Plain(race) or p.race
        p.sex = Plain(sex) or p.sex
    end
    if seen then
        p.level = seen.level or p.level
        p.guild = seen.guild
        p.faction = seen.faction or p.faction
    end
    if info then
        p.class = p.class or info.class
        p.faction = p.faction or info.faction
    end
    if not p.faction and p.race then p.faction = RACE_FACTION[p.race] end
    return key, p
end

----------------------------------------------------------------------
-- Kills and deaths
----------------------------------------------------------------------
local kills = {}        -- { t, guid, name, by, used }
local death             -- your last death: { t, kb, attackers = { [name] = guid }, used }
local aliveSince = 0
local pending = false   -- a fight is about to be read

local function PlayerName(guid)
    return FullName(select(6, GetPlayerInfoByGUID(guid)))
end

-- Level of a player who isn't necessarily targetable right now.
local function LevelOf(guid, name)
    local unit = guid and UnitTokenFromGUID and UnitTokenFromGUID(guid)
    local level = unit and Plain(UnitLevel(unit))
    if level then return level end
    local seen = (guid and seenByGUID[guid]) or (name and seenByName[name])
    if seen and seen.level then return seen.level end
    local p = guid and PvP.DB().players[guid]
    return p and p.level
end

-- Owner of a pet in your group, by the pet's GUID.
local function GroupPetOwner(guid)
    if guid == UnitGUID("pet") then return "player" end
    local prefix = IsInRaid() and "raid" or "party"
    for i = 1, GetNumGroupMembers() do
        local unit = prefix .. i
        if UnitGUID(unit .. "pet") == guid then return unit end
    end
end

-- A pet's or summon's killing blow counts for its owner.
local function KillerText(guid)
    local owner = GroupPetOwner(guid)
    if owner then guid = UnitGUID(owner) end
    if guid == UnitGUID("player") then return "You" end
    local name = PlayerName(guid)
    return name, LevelOf(guid, name)
end

-- A kill that arrives after its fight was read, e.g. a DoT finishing them
-- after you died: upgrades that fight's entry.
local function LateKill(k)
    if pending or UnitAffectingCombat("player") then return end
    local db = PvP.DB()
    local char = PvP.CharKey()
    for i = #db.encounters, math.max(1, #db.encounters - 30), -1 do
        local e = db.encounters[i]
        local p = db.players[e.key]
        if e.char == char and (e.key == k.guid or (p and p.name == k.name)) then
            if k.t - e.t > TRADE_WINDOW then return end
            if e.out == "death" and e.died and aliveSince < e.died and k.t - e.died <= TRADE_WINDOW then
                e.out, e.kbThem, e.kbThemLevel, e.kbThemProbable = "trade", k.by, k.byLevel, k.probable
                e.kbThemNotYou = k.notYou
            elseif e.out == "none" then
                e.out, e.kbThem, e.kbThemLevel, e.kbThemProbable = "kill", k.by, k.byLevel, k.probable
                e.kbThemNotYou = k.notYou
            elseif (e.out == "kill" or e.out == "trade") and (not e.kbThem or e.kbThemProbable or e.kbThemNotYou) then
                e.kbThem, e.kbThemLevel, e.kbThemProbable = k.by, k.byLevel, k.probable
                e.kbThemNotYou = k.notYou
            else
                return
            end
            k.used = true
            PvP:Changed()
            return
        end
    end
end

local function OnPartyKill(attackerGUID, targetGUID)
    attackerGUID, targetGUID = Plain(attackerGUID), Plain(targetGUID)
    if not attackerGUID or not IsPlayerGUID(targetGUID) then return end
    local name = PlayerName(targetGUID)
    -- the same death may already be known from seeing the player dead
    for i = #kills, 1, -1 do
        local k = kills[i]
        if time() - k.t > 10 then break end
        if (not k.by or k.probable) and (k.guid == targetGUID or k.name == name) then
            k.guid, k.probable, k.notYou = targetGUID, nil, nil
            k.by, k.byLevel = KillerText(attackerGUID)
            k.source = k.source .. " + PARTY_KILL"
            if k.used then LateKill(k) end
            return
        end
    end
    local k = { t = time(), guid = targetGUID, name = name, source = "PARTY_KILL" }
    k.by, k.byLevel = KillerText(attackerGUID)
    table.insert(kills, k)
    LateKill(k)
end

-- An enemy died at time t without a killing blow report.
local function DeathSeen(guid, name, t, source)
    for i = #kills, 1, -1 do
        local k = kills[i]
        if k.guid == guid and math.abs(k.t - t) <= 10 then return end
    end
    local k = { t = t, guid = guid, name = name, source = source }
    -- Your own killing blows report PARTY_KILL, your pet's don't. Without a report it
    -- was most likely your pet if you have one out; without a pet it wasn't you.
    if UnitExists("pet") then
        k.by, k.probable, k.source = "You", true, source .. ", pet assumed"
    else
        k.notYou = true
    end
    table.insert(kills, k)
    LateKill(k)
end

-- Enemies seen dying as nameplate, target or mouseover, as a backup to
-- PLAYER_TARGET_DIED and PARTY_KILL.
local function CheckDeaths()
    for guid, seen in pairs(seenByGUID) do
        if seen.diedAt and not seen.deathReported then
            seen.deathReported = true
            DeathSeen(guid, seen.name, seen.diedAt, "seen dead")
        elseif not seen.diedAt then
            seen.deathReported = nil
        end
    end
end

-- PLAYER_TARGET_DIED has no payload, so the target is noted on every change.
-- The target is cleared when it dies, possibly before the event, so the previous one
-- stays usable for a moment.
local targetGUID, targetName
local lostGUID, lostName, lostAt

local function NoteTarget()
    if targetGUID then lostGUID, lostName, lostAt = targetGUID, targetName, GetTime() end
    targetGUID, targetName = nil, nil
    if UnitIsPlayer("target") and not UnitIsFriend("player", "target") then
        local guid = Plain(UnitGUID("target"))
        if IsPlayerGUID(guid) then
            targetGUID, targetName = guid, FullName(UnitName("target"))
        end
    end
end

local ENVIRONMENT = {
    FALLING = "Falling damage", DROWNING = "Drowning", FIRE = "Fire",
    LAVA = "Lava", SLIME = "Slime", FATIGUE = "Fatigue",
}

-- Who killed you and which players hit you, from the death recap.
local function ReadRecap()
    if not (C_DeathRecap and C_DeathRecap.GetRecapEvents) then return end
    local ok, events = pcall(C_DeathRecap.GetRecapEvents)
    if not ok or type(events) ~= "table" then return end
    local attackers, kb, kbLevel = {}, nil, nil
    local me = UnitGUID("player")
    for i, e in ipairs(events) do
        local guid, raw = Plain(e.sourceGUID), RawName(e.sourceName)
        local name = raw
        -- a pet or summon stands for its owner
        if name and type(guid) == "string" and not IsPlayerGUID(guid) and not petOwners[name] then
            local unit = UnitTokenFromGUID and UnitTokenFromGUID(guid)
            if unit then RememberPet(unit) end
        end
        local owner = name and not IsPlayerGUID(guid) and petOwners[name]
        if owner then
            local seen = seenByName[owner]
            name, guid = owner, seen and seen.guid or true
        end
        if (owner or IsPlayerGUID(guid)) and guid ~= me and name ~= FullName(UnitName("player")) then
            attackers[name] = guid
        end
        if i == 1 then
            if Plain(e.event) == "ENVIRONMENTAL_DAMAGE" then
                local env = Plain(e.environmentalType)
                kb = type(env) == "string" and ENVIRONMENT[strupper(env)] or "Environment"
            elseif owner or IsPlayerGUID(guid) then
                kb, kbLevel = name, LevelOf(type(guid) == "string" and guid or nil, name)
            elseif name then
                local isPet = type(guid) == "string" and strfind(guid, "^Pet%-")
                kb = name .. (isPet and " (Pet)" or " (NPC)")
            end
        end
    end
    return kb, kbLevel, attackers
end

----------------------------------------------------------------------
-- Reading a fight from the damage meter
----------------------------------------------------------------------
local DM = C_DamageMeter
local lastSession = 0

local function NewestSession()
    if not (DM and DM.GetAvailableCombatSessions) then return 0 end
    local ok, list = pcall(DM.GetAvailableCombatSessions)
    local newest = 0
    if ok and type(list) == "table" then
        for _, s in ipairs(list) do
            local id = Plain(s.sessionID)
            if id and id > newest then newest = id end
        end
    end
    return newest, ok and list
end

local function Session(id, meterType)
    local ok, s = pcall(DM.GetCombatSessionFromID, id, meterType)
    return ok and s or nil
end

local function SessionSource(id, meterType, guid)
    local ok, s = pcall(DM.GetCombatSessionSourceFromID, id, meterType, guid)
    return ok and s or nil
end

local function SpellAmount(spell)
    local d = spell.combatSpellDetails
    return Plain(d and d.amount) or Plain(spell.totalAmount) or 0
end

-- Every enemy player in one fight, with damage done to and taken from them.
local function Opponents(id)
    local found = {}   -- name -> { guid, class, faction, done, taken }
    local function Get(name)
        found[name] = found[name] or { done = 0, taken = 0 }
        return found[name]
    end
    local me = UnitGUID("player")
    local myName = FullName(UnitName("player"))
    local petName = UnitName("pet")

    local enemies = Session(id, Enum.DamageMeterType.EnemyDamageTaken)
    for _, src in ipairs(enemies and enemies.combatSources or {}) do
        local guid, name = Plain(src.sourceGUID), ShortName(src.name)
        if IsPlayerGUID(guid) and guid ~= me and name then
            local o = Get(name)
            o.guid, o.class, o.faction = guid, Plain(src.classFilename), Plain(src.factionGroup)
            o.total = Plain(src.totalAmount)   -- everything your side did to them
            local detail = SessionSource(id, Enum.DamageMeterType.EnemyDamageTaken, guid)
            for _, spell in ipairs(detail and detail.combatSpells or {}) do
                local d = spell.combatSpellDetails
                local byRaw = RawName(d and d.unitName)
                local by = ShortName(byRaw)
                local pet = RawName(spell.creatureName)
                if by == myName or (petName and (byRaw == petName or pet == petName)) then
                    o.done = o.done + SpellAmount(spell)
                end
            end
        end
    end

    -- Your own breakdown lists each spell's target, your pet's spells included.
    local mine = SessionSource(id, Enum.DamageMeterType.DamageDone, me)
    local doneTo = {}
    for _, spell in ipairs(mine and mine.combatSpells or {}) do
        local d = spell.combatSpellDetails
        local target = ShortName(d and d.unitName)
        local class = Plain(d and d.unitClassFilename)
        if target and not Plain(d.isMob) and type(class) == "string" and class ~= "" then
            doneTo[target] = (doneTo[target] or 0) + SpellAmount(spell)
            Get(target).class = Get(target).class or class
        end
    end
    for name, amount in pairs(doneTo) do
        local o = Get(name)
        o.done = math.max(o.done, amount)
    end

    -- Damage taken names no attacker ("Unknown"), so players' damage can only be
    -- given to an opponent when they were the only enemy player in the fight.
    local taken = SessionSource(id, Enum.DamageMeterType.DamageTaken, me)
    local unnamed = 0
    for _, spell in ipairs(taken and taken.combatSpells or {}) do
        local d = spell.combatSpellDetails
        if d and not Plain(d.isMob) and not Plain(d.isPet) and Plain(d.unitName) == UNKNOWNOBJECT then
            unnamed = unnamed + SpellAmount(spell)
        end
    end
    for _, spell in ipairs(taken and taken.combatSpells or {}) do
        local d = spell.combatSpellDetails
        local raw = RawName(d and d.unitName)
        local name = ShortName(raw)
        local class = Plain(d and d.unitClassFilename)
        local owner = raw and petOwners[raw]
        if owner or (name and Plain(d.isPet)) then
            -- a pet's or summon's damage counts for its owner, if we know who that is
            if owner and owner ~= myName then
                local o = Get(owner)
                o.taken = o.taken + SpellAmount(spell)
            end
        elseif name and name ~= myName and not Plain(d.isMob) and type(class) == "string" and class ~= "" then
            local o = Get(name)
            o.class = o.class or class
            o.taken = o.taken + SpellAmount(spell)
        end
    end
    if unnamed > 0 then
        local only, count = nil, 0
        for _, o in pairs(found) do
            count = count + 1
            only = o
        end
        if count == 1 then
            only.taken = only.taken + unnamed
        else
            for _, o in pairs(found) do o.takenShared = unnamed end
        end
    end
    return found
end

local function FindKill(o, name, from, to)
    for _, k in ipairs(kills) do
        if not k.used and k.t >= from and k.t <= to and (k.guid and k.guid == o.guid or k.name == name) then
            return k
        end
    end
end

local function Position()
    local mapID = C_Map.GetBestMapForUnit("player")
    local pos = mapID and C_Map.GetPlayerMapPosition(mapID, "player")
    if pos then
        local x, y = pos:GetXY()
        return mapID, x, y
    end
    return mapID
end

local function RecentKillEntry(key, char, since)
    local db = PvP.DB()
    for i = #db.encounters, math.max(1, #db.encounters - 30), -1 do
        local e = db.encounters[i]
        if e.t < since then return end
        if e.char == char and e.key == key and e.out == "kill" then return e end
    end
end

local function AlreadyRead(id)
    local db = PvP.DB()
    for i = #db.encounters, math.max(1, #db.encounters - 50), -1 do
        local e = db.encounters[i]
        if e.session == id or (e.sessions and e.sessions[id]) then return true end
    end
end

-- Group members who did damage or healing in the fight: your side, as far as it's certain.
local function Allies(id)
    local allies = {}
    for _, meterType in ipairs({ Enum.DamageMeterType.DamageDone, Enum.DamageMeterType.HealingDone }) do
        local session = Session(id, meterType)
        for _, src in ipairs(session and session.combatSources or {}) do
            local name = RawName(src.name)
            if name and not Plain(src.isLocalPlayer) and (Plain(src.totalAmount) or 0) > 0 then
                local a = allies[name] or {}
                a.class = Plain(src.classFilename) or a.class or ""
                local guid = Plain(src.sourceGUID)
                local unit = type(guid) == "string" and UnitTokenFromGUID(guid)
                a.level = a.level or (unit and UnitLevel(unit)) or nil
                allies[name] = a
            end
        end
    end
    local list = {}
    for name, a in pairs(allies) do
        table.insert(list, { name = name, class = a.class, level = a.level })
    end
    return list
end

local function AddUnique(list, value, same)
    for _, v in ipairs(list) do
        if same(v, value) then return end
    end
    table.insert(list, value)
end

-- A fight in which nobody died, against the same player, continues when the next
-- one starts within MERGE_GAP (combat drops briefly while kiting or feigning).
local function Continued(e, char, upTo)
    local db = PvP.DB()
    upTo = upTo or #db.encounters
    for i = upTo, math.max(1, upTo - 30), -1 do
        local prev = db.encounters[i]
        if prev.char == char and prev.key == e.key then
            if prev.out ~= "none" or e.start - prev.t > MERGE_GAP then return end
            prev.sessions = prev.sessions or {}
            if prev.session then prev.sessions[prev.session] = true end
            if e.session then prev.sessions[e.session] = true end
            prev.t, prev.session = e.t, e.session
            if prev.done or e.done then prev.done = (prev.done or 0) + (e.done or 0) end
            if prev.taken or e.taken then prev.taken = (prev.taken or 0) + (e.taken or 0) end
            if e.takenShared or prev.takenShared then
                prev.takenShared = (prev.takenShared or 0) + (e.takenShared or 0)
            end
            prev.doneByGroup = prev.doneByGroup or e.doneByGroup
            prev.level = e.level or prev.level
            prev.zone, prev.sub, prev.map, prev.x, prev.y = e.zone, e.sub, e.map, e.x, e.y
            for _, field in ipairs({ "out", "died", "kbYou", "kbYouLevel", "kbThem", "kbThemLevel",
                "kbThemProbable", "kbThemNotYou", "killSource" }) do
                prev[field] = e[field]
            end
            prev.allies, prev.enemies = prev.allies or {}, prev.enemies or {}
            for _, a in ipairs(e.allies or {}) do
                AddUnique(prev.allies, a, function(x, y) return x.name == y.name end)
            end
            for _, key in ipairs(e.enemies or {}) do
                AddUnique(prev.enemies, key, function(x, y) return x == y end)
            end
            return prev
        end
    end
end

-- Joins stored entries that the current rule would have kept as one fight.
local function MergeStored()
    local db = PvP.DB()
    local merged = 0
    local i = 2
    while i <= #db.encounters do
        local e = db.encounters[i]
        if e.start and Continued(e, e.char, i - 1) then
            table.remove(db.encounters, i)
            merged = merged + 1
        else
            i = i + 1
        end
    end
    return merged
end

local function ReadFight(id, duration, endT)
    if AlreadyRead(id) then return end
    RememberVisible()
    CheckDeaths()
    local startT = endT - (duration or 0)
    local long = (duration or 0) > MERGE_GAP
    local died = death and not death.used and death.t >= startT - SLACK and death.t <= endT + SLACK and death
    local found = Opponents(id)
    if died then
        for name, guid in pairs(died.attackers or {}) do
            local o = found[name] or { done = 0, taken = 0 }
            if type(guid) == "string" then o.guid = o.guid or guid end
            found[name] = o
        end
    end
    if not next(found) then return end

    local db = PvP.DB()
    local char = PvP.CharKey()
    local myFaction = UnitFactionGroup("player")
    local mapID, x, y = Position()
    local zone, sub = GetRealZoneText(), GetSubZoneText()
    local allies = Allies(id)
    local added, diedUsed = false, false

    -- When each opponent was fought: in a short session the whole session, in a
    -- long one the contact stretches (the whole session if none were seen).
    for name, o in pairs(found) do
        o.key = UpdatePlayer(o.guid, name, o)
        local guid = o.guid or (seenByName[name] and seenByName[name].guid)
        o.spans = long and ContactSpans(guid, startT - SLACK, endT + SLACK) or {}
        if #o.spans == 0 then o.spans = { { startT, endT } } end
    end

    local function EnemiesDuring(span)
        local list = {}
        for _, other in pairs(found) do
            for _, s in ipairs(other.spans) do
                if s[2] >= span[1] - LINK_GAP and s[1] <= span[2] + LINK_GAP then
                    table.insert(list, other.key)
                    break
                end
            end
        end
        return list
    end

    for name, o in pairs(found) do
        local key, p = UpdatePlayer(o.guid, name, o)
        p.level = LevelOf(o.guid or (seenByName[name] and seenByName[name].guid), name) or p.level
        p.same = p.faction ~= nil and p.faction == myFaction
        -- a duel opponent is always same faction: skip the fight, keep the record
        if not (p.same and DuelTouched(startT)) then
            -- your own share isn't broken down by target, so solo the side's total is yours
            local grouped = false
            if o.done == 0 and o.total and o.total > 0 then
                o.done, grouped = o.total, IsInGroup()
            end
            for i, span in ipairs(o.spans) do
                local from, to = span[1] - SLACK, span[2] + SLACK
                local diedHere = died and died.t >= from and died.t <= to and died
                local k = FindKill(o, name, from, to + TRADE_WINDOW)
                -- the meter's damage covers the whole session, so it goes to the last stretch
                local last = i == #o.spans
                local e = {
                    t = span[2], start = span[1], session = id, char = char, key = key,
                    myLevel = UnitLevel("player"), level = p.level,
                    done = last and o.done or nil, doneByGroup = last and grouped or nil,
                    taken = last and o.taken or nil, takenShared = last and o.takenShared or nil,
                    zone = zone, sub = sub, map = mapID, x = x, y = y,
                    same = p.same or nil,
                }
                if diedHere and k and math.abs(k.t - diedHere.t) <= TRADE_WINDOW then
                    e.out, e.died = "trade", diedHere.t
                    e.kbYou, e.kbYouLevel, e.kbThem, e.kbThemLevel = diedHere.kb, diedHere.kbLevel, k.by, k.byLevel
                    e.kbThemProbable = k.probable
                    e.kbThemNotYou = k.notYou
                elseif diedHere then
                    -- they died first in an earlier fight, now you: one trade, not two entries
                    local earlier = RecentKillEntry(key, char, diedHere.t - TRADE_WINDOW)
                    if earlier then
                        earlier.out, earlier.died = "trade", diedHere.t
                        earlier.kbYou, earlier.kbYouLevel = diedHere.kb, diedHere.kbLevel
                        e = nil
                    else
                        e.out, e.died, e.kbYou, e.kbYouLevel = "death", diedHere.t, diedHere.kb, diedHere.kbLevel
                    end
                elseif k then
                    e.out, e.kbThem, e.kbThemLevel, e.kbThemProbable = "kill", k.by, k.byLevel, k.probable
                    e.kbThemNotYou = k.notYou
                else
                    e.out = "none"
                end
                if k then k.used = true end
                if diedHere then diedUsed = true end
                if e and k then e.killSource = k.source end
                if e then
                    e.enemies = EnemiesDuring(span)
                    e.allies = CopyTable(allies)
                    if not Continued(e, char) then table.insert(db.encounters, e) end
                end
                added = true
            end
        end
    end
    if diedUsed then died.used = true end
    if added then PvP:Changed() end
end

local function ProcessFights()
    pending = false
    -- the meter's values are secret in combat; the next end of combat reads the fight
    if UnitAffectingCombat("player") then return end
    local newest, list = NewestSession()
    if newest < lastSession then lastSession = 0 end   -- the meter was reset
    local skip = not Enabled() or not combatInWorld or not InOpenWorld()
    if not skip and type(list) == "table" then
        table.sort(list, function(a, b) return (Plain(a.sessionID) or 0) < (Plain(b.sessionID) or 0) end)
        local endT = time() - PROCESS_DELAY
        for _, s in ipairs(list) do
            local id = Plain(s.sessionID)
            if id and id > lastSession then
                ReadFight(id, Plain(s.durationSeconds), endT)
            end
        end
    end
    lastSession = math.max(lastSession, newest)
    -- forget kills that are too old to matter
    for i = #kills, 1, -1 do
        if time() - kills[i].t > 120 then table.remove(kills, i) end
    end
    ForgetOldContacts()
end

-- /es pvp archive: moves all recorded fights aside (kept in the saved variables)
ESF.commands.pvp = function(rest)
    if strtrim(rest or "") ~= "archive" then
        print("ESF: /es pvp archive moves your PvP history aside and starts empty.")
        return
    end
    ESFDB.pvpArchive = ESFDB.pvpArchive or {}
    ESFDB.pvpArchive[date("%Y-%m-%d %H:%M:%S")] = ESFDB.pvpData
    ESFDB.pvpData = nil
    PvP:Changed()
    print("ESF: PvP history archived, the window starts empty.")
end

local function ScheduleProcess()
    if pending then return end
    pending = true
    C_Timer.After(PROCESS_DELAY, ProcessFights)
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("PLAYER_DEAD")
events:RegisterEvent("PLAYER_ALIVE")
events:RegisterEvent("PLAYER_UNGHOST")
events:RegisterEvent("PARTY_KILL")
events:RegisterEvent("PLAYER_TARGET_DIED")
events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
events:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
events:RegisterEvent("PLAYER_TARGET_CHANGED")
events:RegisterEvent("UNIT_HEALTH")
events:RegisterEvent("UNIT_COMBAT")
events:RegisterEvent("UNIT_TARGET")
events:RegisterEvent("DUEL_REQUESTED")
events:RegisterEvent("DUEL_INBOUNDS")
events:RegisterEvent("DUEL_FINISHED")

events:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
        -- fights from before (and from inside instances) are never read
        lastSession = NewestSession()
        if not UnitIsDeadOrGhost("player") then aliveSince = time() end
        local db = PvP.DB()
        if db.mergeGap ~= MERGE_GAP then
            MergeStored()
            db.mergeGap = MERGE_GAP
        end
        return
    end
    if not Enabled() then return end
    if event == "PLAYER_REGEN_DISABLED" then
        combatStart = time()
        combatInWorld = InOpenWorld()
    elseif event == "PLAYER_REGEN_ENABLED" then
        ScheduleProcess()
    elseif event == "PLAYER_DEAD" then
        if not InOpenWorld() then return end
        death = { t = time(), attackers = {} }
        local d = death
        C_Timer.After(0.5, function()
            local kb, kbLevel, attackers = ReadRecap()
            d.kb, d.kbLevel, d.attackers = kb, kbLevel, attackers or {}
            for _, guid in pairs(d.attackers) do
                if type(guid) == "string" then AddContact(guid, d.t) end
            end
        end)
        ScheduleProcess()
    elseif event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        if not UnitIsDeadOrGhost("player") then aliveSince = time() end
    elseif event == "PARTY_KILL" then
        if InOpenWorld() then OnPartyKill(...) end
    elseif event == "PLAYER_TARGET_DIED" then
        if not InOpenWorld() then return end
        if targetGUID then
            DeathSeen(targetGUID, targetName, time(), "PLAYER_TARGET_DIED")
        elseif lostGUID and GetTime() - lostAt < 1 then
            DeathSeen(lostGUID, lostName, time(), "PLAYER_TARGET_DIED (previous target)")
        end
    elseif event == "UNIT_COMBAT" then
        if InOpenWorld() then OnUnitCombat((...)) end
    elseif event == "UNIT_TARGET" then
        if InOpenWorld() then OnUnitTarget((...)) end
    elseif event == "UNIT_HEALTH" then
        if not InOpenWorld() then return end
        local unit = ...
        if UnitIsPlayer(unit) and not UnitIsFriend("player", unit) and Plain(UnitIsDeadOrGhost(unit)) == true then
            Remember(unit)
            CheckDeaths()
        end
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        if InOpenWorld() then Remember((...)) end
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        if InOpenWorld() then Remember("mouseover") end
    elseif event == "PLAYER_TARGET_CHANGED" then
        -- nothing is recorded in instances, so their units are never looked at
        if not InOpenWorld() then
            targetGUID, targetName, lostGUID = nil, nil, nil
            return
        end
        Remember("target")
        NoteTarget()
        OnUnitTarget("target")
    elseif event == "DUEL_REQUESTED" or event == "DUEL_INBOUNDS" then
        DuelStarted()
    elseif event == "DUEL_FINISHED" then
        duelSince = 0
        duelEnded = time()
    end
end)

----------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------
mod = ESF:Module({
    name = "PvP (Beta)", key = "pvp",
    desc = "History of your open world PvP fights",
    note = "Keeps a history of your open world PvP fights: who you fought, kills, deaths and trades. Battlegrounds and duels are not recorded.",
    onChange = function(on)
        if on then lastSession = NewestSession() end
        if not on and PvP.HideWindow then PvP:HideWindow() end
    end,
})

local BINDING = "EXTRASAUSAGE_PVPWINDOW"
BINDING_NAME_EXTRASAUSAGE_PVPWINDOW = "PvP (Beta) Window"

function ExtraSausage_TogglePvPWindow()
    if Enabled() and PvP.ToggleWindow then PvP:ToggleWindow() end
end

----------------------------------------------------------------------
-- Minimap button: dark grey circle with a green "P", like Hide Damage Meter's "D"
----------------------------------------------------------------------
local MINIMAP_ANGLE = 200   -- degrees, left side, a bit above Hide Damage Meter's default spot

local minimapSpec
local minimapButton = CreateFrame("Button", "ESF_PvPMinimapButton", Minimap)   -- MinimapButtonButton collects it by name
minimapButton:SetSize(31, 31)
minimapButton:SetFrameStrata("MEDIUM")
minimapButton:SetFrameLevel(8)
minimapButton:RegisterForClicks("LeftButtonUp")
minimapButton:RegisterForDrag("LeftButton")
minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
minimapButton:Hide()

do
    local b = minimapButton
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetPoint("CENTER", 0, 1)
    bg:SetColorTexture(0.11, 0.11, 0.12)
    local mask = b:CreateMaskTexture()
    mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:SetAllPoints(bg)
    bg:AddMaskTexture(mask)

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(50, 50)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    local text = b:CreateFontString(nil, "ARTWORK")
    text:SetFont("Fonts\\FRIZQT__.TTF", 14, "")
    text:SetPoint("CENTER", 1.5, 0)   -- a P's bowl pulls it up and left, so it sits a bit lower right than the D
    text:SetText("P")
    local g = GREEN_FONT_COLOR
    text:SetTextColor(g and g.r or 0.1, g and g.g or 1, g and g.b or 0.1)
    text:SetShadowColor(0, 0, 0, 0.9)
    text:SetShadowOffset(1, -1)

    b:SetScript("OnMouseDown", function() text:SetPoint("CENTER", 2.5, -1) end)
    b:SetScript("OnMouseUp", function() text:SetPoint("CENTER", 1.5, 0) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("PvP (Beta)")
        GameTooltip:AddLine("Click to open or close the window", 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", GameTooltip_Hide)
end

-- Drag to move it along the minimap border. Once MinimapButtonButton has
-- collected it, MBB owns the position and dragging is off.
local function OnMinimap()
    return minimapButton:GetParent() == Minimap
end

local function PlaceAt(deg)
    local a = math.rad(deg)
    local r = Minimap:GetWidth() / 2 + 5
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function CursorAngle()
    local mx, my = Minimap:GetCenter()
    local scale = Minimap:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    return math.deg(math.atan2(cy / scale - my, cx / scale - mx)) % 360
end

local dragged = false
minimapButton:HookScript("OnMouseDown", function() dragged = false end)
minimapButton:SetScript("OnDragStart", function(self)
    if not OnMinimap() then return end
    dragged = true
    GameTooltip:Hide()
    self:SetScript("OnUpdate", function() PlaceAt(CursorAngle()) end)
end)
minimapButton:SetScript("OnDragStop", function(self)
    self:SetScript("OnUpdate", nil)
    if not OnMinimap() then return end
    ESFDB.pvpMinimapAngle = CursorAngle()
    PlaceAt(ESFDB.pvpMinimapAngle)
end)
minimapButton:SetScript("OnClick", function()
    if dragged then dragged = false return end   -- a drag must not also toggle the window
    ExtraSausage_TogglePvPWindow()
end)

-- Show/Hide, not SetShown: MinimapButtonButton hooks Show and Hide to update its layout.
local placed = false
local function UpdateMinimapButton()
    if Enabled() and minimapSpec and ESF:Get(minimapSpec) then
        if not placed and OnMinimap() then
            PlaceAt(ESFDB and ESFDB.pvpMinimapAngle or MINIMAP_ANGLE)
            placed = true
        end
        minimapButton:Show()
    else
        minimapButton:Hide()
    end
end

minimapSpec = ESF:Checkbox({
    key = "pvpMinimapButton", label = "Minimap Button", default = true, parent = mod,
    tooltip = "A button on the minimap that opens or closes the PvP window.",
    onChange = UpdateMinimapButton,
})

-- the keybind always comes last on the sub-page
ESF:Custom({
    label = "Keybind", parent = mod,
    tooltip = "A key that opens or closes the PvP window. Click to open the keybindings (AddOns, ExtraSausage).",
    enabledIf = Enabled,
    create = function(row)
        local btn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        btn:SetSize(200, 22)
        btn:SetPoint("LEFT", row, "CENTER", -80, 0)
        btn:SetScript("OnClick", function()
            ESF:OpenKeybindings()
        end)
        return btn
    end,
    update = function(btn, on)
        local key = GetBindingKey(BINDING)
        btn:SetText(key and GetBindingText(key) or "Not Bound")
        btn:SetEnabled(on)
    end,
})
