-- Frames module: absorb shields on the raid, player and target frames. Loads
-- after Frames.lua, whose settings and health text it feeds.
local addon = _G.DrievEssentials
if not (addon and addon.Frames) then return end

local Frames = addon.Frames

-- Classic Era has the API for this — UnitGetTotalAbsorbs, and Blizzard's raid
-- frames already wired to draw whatever it returns — but the server never fills
-- it in for vanilla shields, so it reads 0 and nothing is drawn. The amount is
-- therefore worked out here:
--
--   • which shields a unit has, their rank and who cast them: its buff list;
--   • how big each one started: the spell's own numbers for that rank (plus your
--     +healing when it's yours), or — once one of that caster's shields has been
--     seen to break — exactly what the last one soaked up;
--   • how much is left: the combat log's SPELL_ABSORBED, which names the shield
--     and the amount every hit took off it.
--
-- UnitGetTotalAbsorbs is still asked first, so a client that starts answering
-- wins over the estimate without anything here changing.

local FILL    = "Interface\\RaidFrame\\Shield-Fill"
local OVERLAY = "Interface\\RaidFrame\\Shield-Overlay"
local GLOW    = "Interface\\RaidFrame\\Shield-Overshield"
local OVERLAY_TILE = 32   -- px per repeat of the striped overlay
local GLOW_W       = 16   -- and the glow's width and overhang, as Blizzard draws them
local GLOW_INSET   = 7

-- ── Shield data ──────────────────────────────────────────────────────────────
-- Per rank: { spellID, amount at its own level, gained per level, first level,
-- last level that still adds }. The amounts are the spell data's base points
-- plus its one-point die, i.e. what the tooltip says at that level. `school` is
-- the damage the shield takes (127 = all); `coef` is the share of the caster's
-- +healing it adds, which only PW:S has in Classic Era.
local SHIELD_SETS = {
    { school = 127, coef = 0.1, talent = "pws", ranks = {   -- Power Word: Shield
        { 17, 44, 0.8, 6, 11 }, { 592, 88, 1.2, 12, 17 }, { 600, 158, 1.6, 18, 23 },
        { 3747, 234, 2, 24, 29 }, { 6065, 301, 2.3, 30, 35 }, { 6066, 381, 2.6, 36, 41 },
        { 10898, 484, 3, 42, 47 }, { 10899, 605, 3.4, 48, 53 }, { 10900, 763, 3.9, 54, 59 },
        { 10901, 942, 4.3, 60, 65 },
    } },
    { school = 127, ranks = {                               -- Ice Barrier
        { 11426, 438, 2.8, 40, 46 }, { 13031, 549, 3.2, 46, 52 },
        { 13032, 678, 3.6, 52, 58 }, { 13033, 818, 4, 58, 64 },
    } },
    { school = 127, ranks = {                               -- Mana Shield
        { 1463, 120, 0, 20, 27 }, { 8494, 210, 0, 28, 35 }, { 8495, 300, 0, 36, 43 },
        { 10191, 390, 0, 44, 51 }, { 10192, 480, 0, 52, 59 }, { 10193, 570, 0, 60, 67 },
    } },
    { school = 4, ranks = {                                  -- Fire Ward
        { 543, 165, 0, 20, 29 }, { 8457, 290, 0, 30, 39 }, { 8458, 470, 0, 40, 49 },
        { 10223, 675, 0, 50, 59 }, { 10225, 875, 0, 60, 68 },
    } },
    { school = 16, ranks = {                                 -- Frost Ward
        { 6143, 165, 0, 22, 31 }, { 8461, 290, 0, 32, 41 }, { 8462, 470, 0, 42, 51 },
        { 10177, 675, 0, 52, 59 }, { 28609, 875, 0, 60, 69 },
    } },
    { school = 32, ranks = {                                 -- Shadow Ward
        { 6229, 290, 0, 32, 41 }, { 11739, 470, 0, 42, 51 },
        { 11740, 675, 0, 52, 59 }, { 28610, 875, 0, 60, 69 },
    } },
    { school = 127, ranks = {                               -- Sacrifice (Voidwalker)
        { 7812, 305, 2.3, 16, 22 }, { 19438, 510, 3.1, 24, 30 }, { 19440, 770, 3.9, 32, 38 },
        { 19441, 1095, 4.7, 40, 46 }, { 19442, 1470, 5.5, 48, 54 }, { 19443, 1905, 6.4, 56, 62 },
    } },
    -- Protection potions, by school.
    { school = 2,  flat = { [7245] = 300, [16892] = 300, [7246] = 525, [7247] = 675,
                            [7248] = 975, [7249] = 1350, [17545] = 1950 } },
    { school = 4,  flat = { [7230] = 300, [12561] = 300, [7231] = 525, [7232] = 675,
                            [7233] = 975, [16894] = 975, [7234] = 1350, [17543] = 1950,
                            [4057] = 500 } },
    { school = 8,  flat = { [7250] = 300, [7251] = 525, [7252] = 675, [7253] = 975,
                            [7254] = 1350, [16893] = 1350, [17546] = 1950 } },
    { school = 16, flat = { [7240] = 300, [7236] = 525, [7238] = 675, [7237] = 975,
                            [7239] = 1350, [16895] = 1350, [17544] = 1950, [4077] = 600 } },
    { school = 32, flat = { [7235] = 300, [7241] = 525, [7242] = 675, [16891] = 675,
                            [7243] = 975, [7244] = 1350, [17548] = 1950 } },
    { school = 64, flat = { [17549] = 1950 } },
    -- Items and the physical-only trinket shields.
    { school = 1,  flat = { [7423] = 10, [7447] = 25, [7848] = 50, [3288] = 20,
                            [11657] = 55, [21956] = 350, [25750] = 248, [25747] = 310,
                            [25746] = 392, [23991] = 495 } },
    { school = 126, flat = { [10618] = 600 } },             -- Elemental Protection
    { school = 127, flat = { [20620] = 30000, [17252] = 500, [13234] = 500 } },
    -- Shields NPCs cast on themselves, for the target frame.
    { school = 127, flat = { [11835] = 116, [11974] = 137, [22187] = 206, [17139] = 274,
                            [11647] = 781, [20697] = 5000, [12040] = 200, [22417] = 400,
                            [11445] = 278, [16431] = 1388 } },
}

-- spellID -> { base, perLevel, lvl, max, school, coef, talent }
local DEFS = {}
for _, set in ipairs(SHIELD_SETS) do
    for _, r in ipairs(set.ranks or {}) do
        DEFS[r[1]] = { base = r[2], perLevel = r[3], lvl = r[4], max = r[5],
                       school = set.school, coef = set.coef or 0, talent = set.talent }
    end
    for id, amount in pairs(set.flat or {}) do
        DEFS[id] = { base = amount, perLevel = 0, lvl = 1, max = 1,
                     school = set.school, coef = 0 }
    end
end

-- The combat log names a shield but, on some builds, gives no usable spell ID,
-- so a shield is recognised — and its record filed — by its localized name.
-- Filled at login, when the client can answer for every ID.
local SHIELD_NAMES = {}

local function spellName(id)
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(id)
        return info and info.name
    end
    return GetSpellInfo and (GetSpellInfo(id))
end

local function buildNames()
    for id in pairs(DEFS) do
        local name = spellName(id)
        if name then SHIELD_NAMES[name] = true end
    end
end

-- Improved Power Word: Shield, ranks 1-3. Only readable for your own shields;
-- everyone else's PW:S is assumed to carry all three, so an unknown shield reads
-- a little big rather than running out while it still holds.
local PWS_TALENT = { { 14769, 1.15 }, { 14768, 1.10 }, { 14748, 1.05 } }
local ASSUMED_PWS_TALENT = 1.15

local function ownTalent(def)
    if def.talent ~= "pws" or not IsPlayerSpell then return 1 end
    for _, t in ipairs(PWS_TALENT) do
        if IsPlayerSpell(t[1]) then return t[2] end
    end
    return 1
end

-- ── Tracking ─────────────────────────────────────────────────────────────────
-- shields[guid][name] = { caster, absorbed, cap, capID, lastHit }
local shields = {}
-- learned[casterGUID .. name] = what that caster's last shield actually held.
local learned = {}
-- The units worth tracking — the player, the group and the target — by GUID,
-- with a token to read them through. The combat log reports the whole zone, and
-- a stranger's shields are nobody's business here.
local watched = {}
-- guid -> remaining total, until something marks it dirty.
local cache = {}
local playerGUID

local function settings()
    local s = addon.db and addon.db.settings and addon.db.settings.frames
    return s
end

local function opts()
    local s = settings()
    return (s and s.absorbs) or Frames.defaults.absorbs
end

local function active()
    local s = settings()
    return (s and s.enabled and opts().enabled) and true or false
end

local function rebuildWatch()
    for k in pairs(watched) do watched[k] = nil end
    local function watch(unit)
        local guid = UnitGUID(unit)
        if guid and not watched[guid] then watched[guid] = unit end
    end
    watch("player")
    watch("pet")
    if IsInRaid and IsInRaid() then
        for i = 1, 40 do watch("raid" .. i) end
    else
        for i = 1, 4 do watch("party" .. i) end
    end
    -- Last, so a group member keeps their stable token when you target them.
    watch("target")
    -- Records for anyone who has left the list go with them.
    for guid in pairs(shields) do
        if not watched[guid] then shields[guid] = nil end
    end
    for k in pairs(cache) do cache[k] = nil end
end

-- What a fresh shield holds. Learned beats computed: it already contains the
-- caster's talents and +healing, neither of which can be read for anyone else.
local function capacity(def, name, sourceUnit, casterGUID)
    local key = casterGUID and (casterGUID .. name)
    if key and learned[key] then return learned[key] end
    -- A caster outside the group has no unit to ask; they're most likely your
    -- own level, and the rank's range caps it either way.
    local level = (sourceUnit and UnitLevel(sourceUnit)) or 0
    if level <= 0 then level = UnitLevel("player") or 60 end
    local amount = def.base + def.perLevel * math.max(0, math.min(level, def.max) - def.lvl)
    if casterGUID and casterGUID == playerGUID then
        local bonus = GetSpellBonusHealing and GetSpellBonusHealing() or 0
        -- Spells learned below level 20 get a cut of the bonus.
        local penalty = def.lvl < 20 and (1 - (20 - def.lvl) * 0.0375) or 1
        amount = amount * ownTalent(def) + def.coef * bonus * penalty
    elseif def.talent == "pws" then
        amount = amount * ASSUMED_PWS_TALENT
    end
    return math.floor(amount + 0.5)
end

-- name, source unit, spellID of a buff — through whichever API this build has.
local function buffAt(unit, i)
    if UnitBuff then
        local name, _, _, _, _, _, source, _, _, spellID = UnitBuff(unit, i)
        return name, source, spellID
    end
    local aura = C_UnitAuras and C_UnitAuras.GetAuraDataByIndex(unit, i, "HELPFUL")
    if aura then return aura.name, aura.sourceUnit, aura.spellId end
end

local seen = {}

-- Reads the unit's shields off its buff list, creating a record for any the
-- combat log didn't announce (cast before login, or before you grouped) and
-- dropping records whose buff is gone.
local function scan(unit, guid)
    local recs = shields[guid]
    for k in pairs(seen) do seen[k] = nil end
    local total = 0
    for i = 1, 40 do
        local name, source, spellID = buffAt(unit, i)
        if not name then break end
        local def = DEFS[spellID]
        if def then
            if not recs then recs = {}; shields[guid] = recs end
            local rec = recs[name]
            if not rec then
                rec = { absorbed = 0 }
                recs[name] = rec
            end
            rec.caster = rec.caster or (source and UnitGUID(source))
            if not rec.cap or rec.capID ~= spellID then
                rec.cap, rec.capID = capacity(def, name, source, rec.caster), spellID
            end
            seen[name] = true
            total = total + math.max(0, rec.cap - rec.absorbed)
        end
    end
    if recs then
        for name in pairs(recs) do
            if not seen[name] then recs[name] = nil end
        end
        if next(recs) == nil then shields[guid] = nil end
    end
    return total
end

-- Preview: every frame reads a third of its health as shield for a while, so
-- the look can be judged without finding a priest.
local PREVIEW_SECONDS = 15
local previewUntil = 0

local function previewing() return GetTime() < previewUntil end

-- The remaining shield on a unit, 0 for none or when switched off.
local function absorbOf(unit)
    if not (unit and active()) then return 0 end
    if previewing() then
        local _, maxHP = Frames.healthOf(unit)
        return math.floor(maxHP / 3)
    end
    local guid = UnitGUID(unit)
    if not guid then return 0 end
    local v = cache[guid]
    if v then return v end
    v = UnitGetTotalAbsorbs and UnitGetTotalAbsorbs(unit) or 0
    if not (v and v > 0) then v = scan(unit, guid) end
    cache[guid] = v
    return v
end

-- ── Drawing ──────────────────────────────────────────────────────────────────
-- Three textures per health bar, made on the bar itself one sub-level above its
-- own fill: the shield over the missing health, the striped overlay on top of
-- it (and over the end of the health, for a shield bigger than what's missing),
-- and a glow where that excess begins. Same art Blizzard's raid frames use.
local parts = setmetatable({}, { __mode = "k" })   -- [bar] = { fill, overlay, glow }

local function partsFor(bar)
    local p = parts[bar]
    if p then return p end
    local fillTex = bar.GetStatusBarTexture and bar:GetStatusBarTexture()
    local layer, sub = "ARTWORK", 0
    if fillTex then layer, sub = fillTex:GetDrawLayer() end
    sub = sub or 0
    p = {}
    p.fill = bar:CreateTexture(nil, layer, nil, math.min(sub + 1, 7))
    p.fill:SetTexture(FILL)
    p.overlay = bar:CreateTexture(nil, layer, nil, math.min(sub + 2, 7))
    p.overlay:SetTexture(OVERLAY, "REPEAT", "REPEAT")
    p.glow = bar:CreateTexture(nil, layer, nil, math.min(sub + 3, 7))
    p.glow:SetTexture(GLOW)
    p.glow:SetBlendMode("ADD")
    p.glow:SetAlpha(0.8)
    parts[bar] = p
    return p
end

local function hideParts(bar)
    local p = parts[bar]
    if p then p.fill:Hide(); p.overlay:Hide(); p.glow:Hide() end
end

local function span(tex, bar, x, w)
    tex:ClearAllPoints()
    tex:SetPoint("TOPLEFT", bar, "TOPLEFT", x, 0)
    tex:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", x, 0)
    tex:SetWidth(w)
    tex:Show()
end

-- `incoming` is heals already drawn after the health, which the shield follows.
local function render(bar, health, maxHP, incoming, absorb)
    local w = bar:GetWidth()
    if not (absorb and absorb > 0 and maxHP and maxHP > 0 and w and w > 0) then
        hideParts(bar)
        return
    end
    local o = opts()
    local p = partsFor(bar)
    health   = math.max(0, math.min(health or 0, maxHP))
    incoming = math.max(0, math.min(incoming or 0, maxHP - health))
    local start  = health + incoming
    local inside = math.min(absorb, maxHP - start)   -- what fits in the missing part
    local excess = absorb - inside
    local px     = w / maxHP
    local x      = start * px
    local fillW  = inside * px

    if fillW >= 0.5 then span(p.fill, bar, x, fillW) else p.fill:Hide() end

    local left = x
    if excess > 0 and o.overflow ~= false then left = math.max(0, x - excess * px) end
    local overW = (x + fillW) - left
    if overW >= 0.5 then
        span(p.overlay, bar, left, overW)
        p.overlay:SetTexCoord(0, overW / OVERLAY_TILE, 0, (bar:GetHeight() or OVERLAY_TILE) / OVERLAY_TILE)
    else
        p.overlay:Hide()
    end

    if excess > 0 and o.glow ~= false then
        -- At the start of the excess when it's drawn over the health, else at
        -- the end of the bar the shield ran out of room at.
        local edge = (o.overflow ~= false) and left or w
        span(p.glow, bar, edge - GLOW_INSET, GLOW_W)
    else
        p.glow:Hide()
    end
end

local function incomingHeals(unit)
    return UnitGetIncomingHeals and UnitGetIncomingHeals(unit) or 0
end

-- Player and target. Blizzard's own bars, styled or not.
local UNIT_BARS = {}

local function unitBar(unit)
    if not UNIT_BARS[unit] then
        if unit == "player" then UNIT_BARS.player = PlayerFrameHealthBar
        elseif unit == "target" then
            UNIT_BARS.target = (TargetFrame and TargetFrame.HealthBar) or TargetFrameHealthBar
        end
    end
    return UNIT_BARS[unit]
end

local function renderUnit(unit)
    local bar = unitBar(unit)
    if not bar then return end
    local on = active() and opts().unitFrames ~= false and UnitExists(unit)
    -- A bar running 0-100 (a player outside the group) can only take a shield
    -- measured in real health once Health.lua has worked their max out.
    local _, maxHP, pctOnly = Frames.healthOf(unit)
    if not on or pctOnly then
        hideParts(bar)
        return
    end
    -- The bar itself still runs on the client's numbers, so amounts in real
    -- health are scaled onto it (1:1 unless that max was estimated).
    local barMax = UnitHealthMax(unit)
    local scale = maxHP > 0 and barMax / maxHP or 1
    local inc = 0
    if GetCVarBool and GetCVarBool("unitFramesDisplayIncomingHeals") then inc = incomingHeals(unit) end
    render(bar, UnitHealth(unit), barMax, inc * scale, absorbOf(unit) * scale)
end

-- Raid frames: every CompactUnitFrame Blizzard hands a unit, bar its nameplates.
local cufs = setmetatable({}, { __mode = "k" })   -- [frame] = guid last drawn for

local function cufUnit(frame)
    local unit = frame.displayedUnit or frame.unit
    if not unit or unit:find("nameplate", 1, true) then return nil end
    return unit
end

local function renderCUF(frame)
    if not frame.healthBar or (frame.IsForbidden and frame:IsForbidden()) then return end
    local unit = cufUnit(frame)
    if not unit then return end
    cufs[frame] = UnitGUID(unit) or false
    if not (active() and opts().raidFrames ~= false and UnitExists(unit)) then
        hideParts(frame.healthBar)
        return
    end
    local _, maxHP = frame.healthBar:GetMinMaxValues()
    local inc = 0
    if frame.optionTable and frame.optionTable.displayHealPrediction then inc = incomingHeals(unit) end
    render(frame.healthBar, frame.healthBar:GetValue(), maxHP, inc, absorbOf(unit))
end

-- ── Refresh ──────────────────────────────────────────────────────────────────
-- Changes are batched: a hit marks the unit dirty and the redraw happens once,
-- on the next frame, however many log lines arrived for it in between.
local dirty = {}
local updater = CreateFrame("Frame")
updater:Hide()

local function refreshGUID(guid)
    cache[guid] = nil
    for _, unit in ipairs({ "player", "target" }) do
        if UnitGUID(unit) == guid then
            renderUnit(unit)
            if Frames.refreshHealth then Frames.refreshHealth(unit) end
        end
    end
    for frame, fguid in pairs(cufs) do
        if fguid == guid then renderCUF(frame) end
    end
end

updater:SetScript("OnUpdate", function(self)
    self:Hide()
    for guid in pairs(dirty) do
        dirty[guid] = nil
        refreshGUID(guid)
    end
end)

local function touch(guid)
    if not guid then return end
    dirty[guid] = true
    updater:Show()
end

-- Raid frames that exist but haven't had a health change since the hooks went in
-- (a full-health group out of combat) would otherwise never be drawn on.
local function discover()
    local function try(frame)
        if frame and cufs[frame] == nil and frame.healthBar then cufs[frame] = false end
    end
    for i = 1, 80 do try(_G["CompactRaidFrame" .. i]) end
    for i = 1, 5 do try(_G["CompactPartyFrameMember" .. i]) end
    for g = 1, 8 do
        for m = 1, 5 do try(_G["CompactRaidGroup" .. g .. "Member" .. m]) end
    end
end

local function refreshAll()
    for k in pairs(cache) do cache[k] = nil end
    discover()
    renderUnit("player")
    renderUnit("target")
    for frame in pairs(cufs) do renderCUF(frame) end
    if Frames.refreshHealth then
        Frames.refreshHealth("player")
        Frames.refreshHealth("target")
    end
end

-- ── Combat log ───────────────────────────────────────────────────────────────
local function startShield(guid, caster, name)
    local recs = shields[guid]
    if not recs then recs = {}; shields[guid] = recs end
    -- A new or recast shield starts full; its size is worked out on the next
    -- read of the buff list, which knows the rank.
    recs[name] = { absorbed = 0, caster = caster }
    touch(guid)
end

local function endShield(guid, name)
    local recs = shields[guid]
    local rec = recs and recs[name]
    if not rec then return end
    -- Gone in the same instant a hit landed on it: it broke, and what it soaked
    -- up is exactly how big that caster's shield is. Anything else (it ran out
    -- of time, was dispelled) says nothing about its size.
    if rec.caster and rec.lastHit and GetTime() - rec.lastHit < 0.3
        and rec.absorbed > 0 and rec.absorbed >= (rec.cap or 0) * 0.5 then
        learned[rec.caster .. name] = math.floor(rec.absorbed + 0.5)
    end
    recs[name] = nil
    if next(recs) == nil then shields[guid] = nil end
    touch(guid)
end

local function absorbed(guid, caster, absorbID, absorbName, amount)
    local name = absorbName or (absorbID and absorbID ~= 0 and spellName(absorbID))
    if not (name and SHIELD_NAMES[name]) then return end
    local recs = shields[guid]
    if not recs then recs = {}; shields[guid] = recs end
    local rec = recs[name]
    if not rec then
        rec = { absorbed = 0, caster = caster }
        recs[name] = rec
    end
    rec.absorbed = rec.absorbed + (tonumber(amount) or 0)
    rec.lastHit = GetTime()
    touch(guid)
end

local CLEU = CombatLogGetCurrentEventInfo

local function onCombatLog()
    local _, sub, _, srcGUID, _, _, _, dstGUID, _, _, _,
        a12, a13, _, a15, a16, a17, _, a19, a20, _, a22 = CLEU()
    if not watched[dstGUID] then return end
    if sub == "SPELL_ABSORBED" then
        -- Two shapes: a spell that was absorbed carries its own ID, name and
        -- school first; a melee swing doesn't, and starts with the shield's
        -- caster.
        if type(a12) == "number" then
            absorbed(dstGUID, a15, a19, a20, a22)
        else
            absorbed(dstGUID, a12, a16, a17, a19)
        end
    elseif sub == "SPELL_AURA_APPLIED" or sub == "SPELL_AURA_REFRESH" then
        if SHIELD_NAMES[a13] then startShield(dstGUID, srcGUID, a13) end
    elseif sub == "SPELL_AURA_REMOVED" then
        if SHIELD_NAMES[a13] then endShield(dstGUID, a13) end
    end
end

-- ── Events and hooks ─────────────────────────────────────────────────────────
local events = CreateFrame("Frame")

local function listen(on)
    events:UnregisterAllEvents()
    if not on then return end
    events:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
    events:RegisterEvent("UNIT_AURA")
    events:RegisterEvent("GROUP_ROSTER_UPDATE")
    events:RegisterEvent("PLAYER_TARGET_CHANGED")
    events:RegisterEvent("PLAYER_ENTERING_WORLD")
    events:RegisterEvent("UNIT_PET")
    for _, e in ipairs({ "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_HEAL_PREDICTION" }) do
        -- pcall: an event this client doesn't know is an error, not a no-op.
        pcall(events.RegisterUnitEvent, events, e, "player", "target")
    end
end

events:SetScript("OnEvent", function(_, event, unit)
    if event == "COMBAT_LOG_EVENT_UNFILTERED" then
        onCombatLog()
    elseif event == "UNIT_AURA" then
        local guid = unit and UnitGUID(unit)
        if guid and watched[guid] then touch(guid) end
    elseif event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" or event == "UNIT_HEAL_PREDICTION" then
        renderUnit(unit)
    else
        -- Roster, target and zoning: who is watched changes, and every
        -- cached total may now belong to someone else's token.
        rebuildWatch()
        refreshAll()
    end
end)

local hooked = false

local function installHooks()
    if hooked then return end
    hooked = true
    -- Blizzard redraws a raid frame's heal prediction on every health change and
    -- re-layout; the shield is redrawn straight after, on the same numbers.
    if CompactUnitFrame_UpdateHealPrediction then
        hooksecurefunc("CompactUnitFrame_UpdateHealPrediction", function(frame)
            if active() or cufs[frame] ~= nil then renderCUF(frame) end
        end)
    end
    -- A frame handed a new unit is caught here, before its first health update.
    if CompactUnitFrame_SetUnit then
        hooksecurefunc("CompactUnitFrame_SetUnit", function(frame)
            if active() then renderCUF(frame) end
        end)
    end
end

-- ── Apply ────────────────────────────────────────────────────────────────────
local function applyAbsorbs()
    playerGUID = UnitGUID("player")
    if next(SHIELD_NAMES) == nil then buildNames() end
    installHooks()
    local on = active()
    listen(on)
    if on then rebuildWatch() end
    -- Off draws nothing, so this is also what clears every bar.
    refreshAll()
end

local function previewAbsorbs()
    previewUntil = GetTime() + PREVIEW_SECONDS
    refreshAll()
    C_Timer.After(PREVIEW_SECONDS + 0.1, refreshAll)
end

Frames.absorbOf       = absorbOf
Frames.applyAbsorbs   = applyAbsorbs
Frames.previewAbsorbs = previewAbsorbs
Frames.absorbPreviewSeconds = PREVIEW_SECONDS
