--[[
    HealHelper - High Performance Minimalist Healing Engine
    Vanilla WoW 1.12 - Optimized for ClassicAPI
]]

-- Localize table lookups for speed
local _G = _G
local UnitHealth, UnitHealthMax, UnitExists = UnitHealth, UnitHealthMax, UnitExists
local UnitIsDeadOrGhost, UnitIsFriend = UnitIsDeadOrGhost, UnitIsFriend
local UnitIsUnit, UnitName, UnitMana = UnitIsUnit, UnitName, UnitMana
local CastSpellByName, GetSpellInfo = CastSpellByName, GetSpellInfo
local TargetUnit, TargetLastTarget = TargetUnit, TargetLastTarget
local GetNumRaidMembers, GetNumPartyMembers = GetNumRaidMembers, GetNumPartyMembers
local GetTime = GetTime
local UnitClassBase = UnitClassBase
local UnitGUID = UnitGUID
local UnitHealthMissing = UnitHealthMissing
local UnitInRange = UnitInRange
local UnitInLineOfSight = UnitInLineOfSight
local C_UnitAuras, C_Spell = C_UnitAuras, C_Spell
local table_insert, table_getn, table_sort = table.insert, table.getn, table.sort
local string_find, string_lower, string_format = string.find, string.lower, string.format
local math_floor, math_min = math.floor, math.min
local tonumber, tostring = tonumber, tostring

-- Engine Definition
local HH = {
    Spells = {},
    Ready = false,
    Debug = false,
    LastAnnounce = "",
}

-- Settings (Synced to SavedVariables)
local Config = {
    Threshold = 95,
    HoTThreshold = 75,
    MsgMode = 1,
    UseLOS = true,
    HealMode = "smart", -- "smart" or "efficient"
}

-- Create Engine Frame
local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_ENTERING_WORLD")

f:SetScript("OnEvent", function()
    if event == "ADDON_LOADED" and arg1 == "HealHelper" then
        if not HealHelper_Saved then HealHelper_Saved = {} end
        for k, v in pairs(Config) do
            if HealHelper_Saved[k] == nil then HealHelper_Saved[k] = v end
        end
        Config = HealHelper_Saved
    elseif event == "PLAYER_ENTERING_WORLD" then
        HH:Scan()
        _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HealHelper]|r Engine v2.4 Initialized. /hh")
    end
end)

-- [[ Logic Implementation ]]

-- [[ Core Logic ]]

function HH:DebugPrint(msg)
    if self.Debug and _G.DEFAULT_CHAT_FRAME then
        _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffff[HH-Debug]|r " .. tostring(msg))
    end
end

function HH:Scan()
    self.Spells = {}
    local class = UnitClassBase("player")
    local patterns = {
        ["SHAMAN"] = { "healing wave", "chain heal", "lesser healing wave" },
        ["PRIEST"] = { "flash heal", "greater heal", "holy fire", "heal", "lesser heal", "prayer", "renew", "shield" },
        ["PALADIN"] = { "flash of light", "holy light", "holy shock" },
        ["DRUID"] = { "regrowth", "healing touch", "rejuvenation" },
    }
    local pList = patterns[class]

    if not pList then return end

    local i = 1
    while true do
        -- ClassicAPI GetSpellInfo(slot, bookType): name, rank, icon, cost, isFunnel,
        -- powerType, castTime, minRange, maxRange, spellID
        local name, rankText, _, mana, _, _, _, _, _, spellID = GetSpellInfo(i, "spell")
        if not name then break end

        local lowName = string_lower(name)
        local match = false

        -- Exclude self-only spells
        if string_find(lowName, "desperate prayer") then
            match = false
        else
            for _, p in ipairs(pList) do
                if string_find(lowName, p, 1, true) then
                    match = true
                    break
                end
            end
        end

        if match then
            self:Process(name, rankText, lowName, mana, spellID)
        end
        i = i + 1
    end

    table_sort(self.Spells, function(a, b)
        if a.name ~= b.name then return a.name < b.name end
        return a.rank < b.rank
    end)
    self.Ready = (table_getn(self.Spells) > 0)
    self:DebugPrint("Scan complete. Found " .. table_getn(self.Spells) .. " spells.")
end

function HH:Process(name, rankText, lowName, mana, spellID)
    local _, _, rank = string_find(rankText or "", "(%d+)")
    rank = tonumber(rank) or 1

    -- ClassicAPI resolves description placeholders, so heal ranges are plain numbers.
    local minH, maxH
    local desc = spellID and C_Spell.GetSpellDescription(spellID)
    if desc then
        local _, _, h1, h2 = string_find(desc, "(%d+) to (%d+)")
        if h1 then minH, maxH = tonumber(h1), tonumber(h2) end
        if not minH then
            local _, _, h3 = string_find(desc, "Heals[ %a]+(%d+)")
            if h3 then minH, maxH = tonumber(h3), tonumber(h3) end
        end
    end

    local avg
    if minH and maxH then
        avg = (minH + maxH) / 2
    else
        avg = rank * 100
    end

    table_insert(self.Spells, {
        id = spellID,
        name = name,
        lowName = lowName,
        rank = rank,
        mana = mana or (rank * 30),
        avg = avg,
        isHoT = (string_find(lowName, "renew") or string_find(lowName, "rejuv") or string_find(lowName, "regrowth")) and true or false,
        isShield = string_find(lowName, "shield")
    })
end

-- Build lowercase aura-name sets for a unit using ClassicAPI's zero-allocation
-- positional aura accessor — no hidden tooltip and no SpellInfo dependency.
function HH:UnitAuras(unit)
    local buffs, debuffs = {}, {}
    local UnitAura = C_UnitAuras.UnitAura

    local i = 1
    while true do
        local name = UnitAura(unit, i, "HELPFUL")
        if not name then break end
        buffs[string_lower(name)] = true
        i = i + 1
    end

    i = 1
    while true do
        local name = UnitAura(unit, i, "HARMFUL")
        if not name then break end
        debuffs[string_lower(name)] = true
        i = i + 1
    end

    return buffs, debuffs
end

function HH:Heal()
    if not self.Ready then return end

    -- Hold-to-cast support
    if CastingBarFrame and CastingBarFrame:IsShown() then return end

    local bestUnit, lowestRatio = nil, 1.0
    local threshold = Config.Threshold / 100
    local pool = {}

    -- Fast GUID-based Cache and Pool building
    local function AddUnit(u)
        local guid = UnitGUID(u)
        if not guid or UnitIsDeadOrGhost(u) or not UnitIsFriend("player", u) then return end
        if pool[guid] then return end

        local cur, max = UnitHealth(u), UnitHealthMax(u)
        if not max or max == 0 then return end
        local ratio = cur / max
        if ratio >= threshold then return end

        -- Range/LOS via ClassicAPI. Skips empty slots, dead/ghost and out-of-zone units.
        if not UnitIsUnit(u, "player") then
            if Config.UseLOS and UnitInLineOfSight(u) == false then return end
            if not UnitInRange(u) then return end
        end

        pool[guid] = {
            unit = u,
            ratio = ratio,
            deficit = UnitHealthMissing(u),
            name = UnitName(u),
        }
        if ratio < lowestRatio then
            lowestRatio = ratio
            bestUnit = guid
        end
    end

    -- Priority order for healing
    AddUnit("target")
    AddUnit("player")

    local numR = GetNumRaidMembers()
    if numR > 0 then
        for i = 1, numR do AddUnit("raid"..i) end
    else
        for i = 1, GetNumPartyMembers() do AddUnit("party"..i) end
    end

    if not bestUnit then return end

    local target = pool[bestUnit]
    local spell = self:PickRank(target.unit, target.deficit, target.ratio)
    if not spell then return end

    -- ClassicAPI: exact per-spell range (nil = check doesn't apply, so allow).
    if C_Spell.IsSpellInRange(spell.id, target.unit) == false then return end

    self:DebugPrint("Heal: " .. target.name .. " (" .. math_floor(target.ratio*100) .. "%) via " .. spell.name .. " R" .. spell.rank)

    -- Shields require explicit targeting in Vanilla
    if spell.isShield then
        local hadTarget = UnitExists("target")
        if not UnitIsUnit(target.unit, "player") then
            TargetUnit(target.unit)
        end
        CastSpellByName(spell.name .. "(Rank " .. spell.rank .. ")")
        if hadTarget and not UnitIsUnit(target.unit, "player") then
            TargetLastTarget() -- restore previous target
        end
    else
        CastSpellByName(spell.name .. "(Rank " .. spell.rank .. ")", target.unit)
    end

    self:Msg(target.name, spell.name, spell.rank)
end

function HH:PickRank(unit, deficit, ratio)
    local curMana = UnitMana("player")
    local hots, directs = {}, {}
    local hotThreshold = Config.HoTThreshold / 100
    local buffs, debuffs = self:UnitAuras(unit)

    for _, s in ipairs(self.Spells) do
        if s.mana <= curMana then
            local valid = true

            -- Buff/Debuff/Cooldown checks (single aura pass, cached name sets)
            if (s.isHoT or s.isShield) and buffs[s.lowName] then valid = false end

            if valid and s.isShield then
                local cd = C_Spell.GetSpellCooldown(s.id)
                if cd and cd.duration and cd.duration > 1.5 then valid = false end
                if valid and debuffs["weakened soul"] then valid = false end
            end

            if valid then
                if s.isHoT or s.isShield then
                    table_insert(hots, s)
                else
                    table_insert(directs, s)
                end
            end
        end
    end

    -- Logic:
    -- 1. Rescue (< Threshold): Directs ONLY
    -- 2. Maintenance (>= Threshold): HoTs First -> Fallback to Directs

    local candidates = directs
    if ratio >= hotThreshold then
        if table_getn(hots) > 0 then
            candidates = hots
        end
    end

    local n = table_getn(candidates)
    if n == 0 then return end

    if Config.HealMode == "efficient" then
        local best, maxScore = nil, -1
        for _, s in ipairs(candidates) do
            local score = math_min(s.avg, deficit) / s.mana
            if score > maxScore then maxScore = score best = s end
        end
        return best
    else -- smart
        -- Sort ascending by heal size so "smallest rank that covers deficit"
        -- is truly the smallest heal that gets the job done (best mana economy).
        table_sort(candidates, function(a, b)
            if a.avg ~= b.avg then return a.avg < b.avg end
            return a.rank < b.rank
        end)
        for _, s in ipairs(candidates) do
            if s.avg >= deficit then return s end
        end
        -- Fallback to biggest affordable
        return candidates[n]
    end
end

function HH:Msg(target, spell, rank)
    if Config.MsgMode == 0 then return end

    -- "Non-spammable": Only announce if it's a different target/spell or if 2 seconds have passed
    local m = "|cff00ffcc[HH]|r Healing " .. target .. " with " .. spell .. " (Rank " .. rank .. ")"
    local now = GetTime()

    if m == self.LastAnnounce and (now - (self.LastMsgTime or 0)) < 2 then
        return
    end

    self.LastAnnounce = m
    self.LastMsgTime = now
    _G.DEFAULT_CHAT_FRAME:AddMessage(m)
end

function HH:Dump()
    if not self.Ready then
        self:DebugPrint("No spells scanned yet.")
        return
    end
    _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH] Scanned Spells:|r")
    for i, s in ipairs(self.Spells) do
        _G.DEFAULT_CHAT_FRAME:AddMessage(string_format("%d: %s R%d (Mana: %d, Avg: %d)", i, s.name, s.rank, s.mana, s.avg))
    end
end

-- [[ Interface ]]
_G.SLASH_HH1 = "/hh"
_G.SlashCmdList["HH"] = function(msg)
    local _, _, cmd, val = string_find(string_lower(msg or ""), "(%w+)%s*(%w*)")
    if not cmd or cmd == "" then
        HH:Heal()
    elseif cmd == "debug" then
        HH.Debug = not HH.Debug
        HH:DebugPrint("Debug mode: " .. (HH.Debug and "ON" or "OFF"))
        if not HH.Debug then
            _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH]|r Debug Mode DISABLED.")
        end
    elseif cmd == "dump" then
        HH:Dump()
    elseif cmd == "status" then
        _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH] Status:|r")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  Mode: " .. Config.HealMode)
        _G.DEFAULT_CHAT_FRAME:AddMessage("  Heal Threshold: " .. Config.Threshold .. "%")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  HoT Threshold: " .. Config.HoTThreshold .. "%")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  Messages: " .. ((Config.MsgMode == 1) and "ENABLED" or "DISABLED"))
        _G.DEFAULT_CHAT_FRAME:AddMessage("  Debug: " .. (HH.Debug and "ON" or "OFF"))
    elseif cmd == "set" then
        if val == "hot" then
            local _, _, hval = string_find(msg, "hot%s+(%d+)")
            if hval then
                Config.HoTThreshold = tonumber(hval)
                _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH]|r HoT Threshold: " .. hval .. "%")
            end
        elseif val == "smart" or val == "efficient" then
            Config.HealMode = val
            _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH]|r Mode: " .. val)
        elseif tonumber(val) then
            Config.Threshold = tonumber(val)
            _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH]|r Threshold: " .. val .. "%")
        else
            _G.DEFAULT_CHAT_FRAME:AddMessage("/hh set [smart|efficient|hot <0-100>|50-100]")
        end
    elseif cmd == "msg" then
        Config.MsgMode = (Config.MsgMode == 0) and 1 or 0
        local status = (Config.MsgMode == 1) and "ENABLED" or "DISABLED"
        _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH]|r Healing messages: " .. status)
    elseif cmd == "scan" then
        HH:Scan()
        _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HH]|r Spells rescanned.")
    else
        _G.DEFAULT_CHAT_FRAME:AddMessage("|cff00ffcc[HealHelper v2.4]|r Commands:")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh|r - Cast heal on lowest health target")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh status|r - Show current settings")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh scan|r - Rescan available healing spells")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh dump|r - Display all scanned spells")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh debug|r - Toggle debug mode")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh msg|r - Toggle healing messages")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh set smart|r - Smart mode (smallest spell that covers deficit)")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh set efficient|r - Efficient mode (best mana/healing ratio)")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh set <50-100>|r - Set healing threshold (%)")
        _G.DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/hh set hot <0-100>|r - Set HoT/Shield threshold (%)")
    end
end
