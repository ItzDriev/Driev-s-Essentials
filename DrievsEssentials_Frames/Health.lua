-- Frames module: real health for the units the client only reports as a
-- percentage. Loads after the engine (.toc order), so addon.Frames exists.
local addon = _G.DrievEssentials
local Frames = addon and addon.Frames
if not Frames then return end

-- Classic Era hands out real health for NPCs, yourself, your pet and your group.
-- Anyone else a player controls — a player outside your group, another player's
-- pet — comes back as a 0-100 bar. Their max is worked out the way
-- MiniHealthNumbers does it: the combat log says how much health they lost or
-- gained, the bar says what fraction of them that was, and one over the other is
-- their max. Each new reading is blended into the last, harder the further off
-- it is, so one bad reading can't throw it far.
--
-- Blizzard's own test (ShouldKnowUnitHealth) is deliberately NOT used: it answers
-- "would vanilla have shown this number", which is false for every mob, even
-- though the client now gives mobs' real health.

local STALE    = 60 * 60   -- forget a unit unseen this long
local SWEEP    = 60        -- how often the forgetting runs
local WINDOW   = 30        -- longest a reading may take to complete
local MIN_MOVE = 0.03      -- the bar moves in whole percents, so a 1% move can
                           -- be nearly 2% or nearly 0%: wait for a few
local FRESH    = 1         -- seconds a bar reading counts as current

-- [guid] = { max, seen, unit, pct, pctAt, pending = { net, at, start } }
local units = {}
local playerGUID
local sweeper

local events = CreateFrame("Frame")

local function settings()
    return addon.db and addon.db.settings and addon.db.settings.frames
end

local function estimating()
    local s = settings()
    return (s and s.enabled and s.estimateHealth ~= false) and true or false
end

local function grouped(unit)
    return UnitIsUnit(unit, "player") or UnitIsUnit(unit, "pet")
        or UnitInParty(unit) or UnitInRaid(unit)
end

-- The client's own tell: a 0-100 bar on something a player controls. A mob that
-- really has 100 health isn't player controlled, so it isn't caught.
local function hidden(unit, max)
    if max ~= 100 or not UnitPlayerControlled(unit) then return false end
    return not grouped(unit)
end

-- Players and pets are tracked from their first hit; anything else a player
-- controls (a totem, a mind-controlled mob) once its bar has been seen.
local function trackable(guid)
    return guid:sub(1, 7) == "Player-" or guid:sub(1, 4) == "Pet-"
end

local function fraction(unit)
    local max = UnitHealthMax(unit)
    if not max or max <= 0 then return nil end
    local cur = UnitHealth(unit)
    if not cur or cur < 0 then return nil end
    return cur / max
end

local function touch(guid, unit)
    local s = units[guid]
    if not s then
        s = {}
        units[guid] = s
    end
    s.seen = GetTime()
    if unit then s.unit = unit end
    return s
end

-- A unit token still pointing at this GUID, or nil. A remembered one goes stale
-- the moment a nameplate is recycled or the target changes.
local function tokenFor(guid, s)
    local u = s.unit
    if u and UnitGUID(u) == guid then return u end
    u = UnitTokenFromGUID and UnitTokenFromGUID(guid) or nil
    s.unit = u
    return u
end

local function observe(guid, s)
    local unit = tokenFor(guid, s)
    local p = unit and fraction(unit)
    if p then s.pct, s.pctAt = p, GetTime() end
end

-- Readings close to the current max nudge it 15% of the way; ones 50% or more
-- off move it 85% of the way.
local function blend(s, reading)
    if not (reading and reading > 0) then return end
    local old = s.max
    if not (old and old > 0) then
        s.max = reading
        return
    end
    local off = math.min(math.abs(reading - old) / old / 0.5, 1)
    s.max = old + (reading - old) * (0.15 + 0.70 * off)
end

-- Ends the open reading if the bar has moved far enough since it began. True
-- when that changed the max.
local function close(s)
    local w = s.pending
    if not (w and w.start and s.pct) then return false end
    if GetTime() - w.at > WINDOW then
        s.pending = nil
        return false
    end
    local moved = s.pct - w.start
    if math.abs(moved) < MIN_MOVE then return false end
    s.pending = nil
    -- The bar moved with nothing logged against it, or the wrong way for what
    -- was (unseen healing, regen): nothing to learn from this one.
    if w.net == 0 or (moved > 0) ~= (w.net > 0) then return false end
    blend(s, math.abs(w.net) / math.abs(moved))
    return true
end

local function add(guid, s, net)
    local now = GetTime()
    local w = s.pending
    if w and now - w.at <= WINDOW then
        w.net = w.net + net
        return
    end
    -- A reading begins at the bar as it stood before this hit. One that's gone
    -- stale (regen, or the unit was out of sight) is re-read first; a fresh one
    -- may already include the hit, which the next reading then evens out.
    if not (s.pctAt and now - s.pctAt <= FRESH) then observe(guid, s) end
    s.pending = { net = net, at = now, start = s.pct }
end

local function refreshIfTarget(guid)
    if guid == UnitGUID("target") and Frames.refreshHealth then
        Frames.refreshHealth("target")
    end
end

-- ── Events ───────────────────────────────────────────────────────────────────
local function onUnitHealth(unit)
    if not (unit and hidden(unit, UnitHealthMax(unit))) then return end
    local guid = UnitGUID(unit)
    if not guid then return end
    local s = touch(guid, unit)
    local old = s.pct
    local p = fraction(unit)
    if not p then return end
    s.pct, s.pctAt = p, GetTime()
    -- The same change arrives once per token showing the unit.
    if p == old then return end
    local w = s.pending
    if w and not w.start then
        -- Opened before the bar had ever been read: this is where it starts, and
        -- what it added up so far came before it.
        w.start, w.net = p, 0
        return
    end
    if close(s) then refreshIfTarget(guid) end
end

-- What a hit actually took off the bar. `amount` is already net of what was
-- resisted, blocked or absorbed (those are reported beside it); only the
-- overkill, the part past zero, never came off the bar.
local function damage(amount, overkill)
    amount = tonumber(amount) or 0
    overkill = tonumber(overkill) or 0
    if overkill > 0 then amount = amount - overkill end
    return math.max(0, amount)
end

local function healing(amount, overheal, absorbed)
    amount = tonumber(amount) or 0
    overheal = tonumber(overheal) or 0
    absorbed = tonumber(absorbed) or 0
    return math.max(0, amount - math.max(0, overheal) - math.max(0, absorbed))
end

-- Spell-shaped damage: amount and overkill at 15 and 16.
local SPELL_DAMAGE = {
    SPELL_DAMAGE = true, SPELL_PERIODIC_DAMAGE = true, RANGE_DAMAGE = true,
    DAMAGE_SHIELD = true, DAMAGE_SPLIT = true,
}

local function onCombatLog(...)
    local _, sub, _, _, _, _, _, dst = ...
    if not dst then return end
    local net
    if sub == "SWING_DAMAGE" then
        net = -damage(select(12, ...))
    elseif SPELL_DAMAGE[sub] then
        net = -damage(select(15, ...))
    elseif sub == "ENVIRONMENTAL_DAMAGE" then
        net = -damage(select(13, ...))
    elseif sub == "SPELL_HEAL" or sub == "SPELL_PERIODIC_HEAL" then
        net = healing(select(15, ...))
    elseif sub == "UNIT_DIED" or sub == "UNIT_DESTROYED" then
        local s = units[dst]
        if s then s.pct, s.pctAt, s.pending = 0, GetTime(), nil end
        return
    else
        return
    end
    if net == 0 or dst == playerGUID then return end

    local s = units[dst]
    if not s then
        if not trackable(dst) then return end
        s = touch(dst)
    end
    local unit = tokenFor(dst, s)
    if not unit then
        -- No bar to read it against, so nothing open can be finished either.
        s.pending = nil
        return
    end
    if not hidden(unit, UnitHealthMax(unit)) then return end
    s.seen = GetTime()
    add(dst, s, net)
end

events:SetScript("OnEvent", function(_, event, unit)
    if event == "COMBAT_LOG_EVENT_UNFILTERED" then
        onCombatLog(CombatLogGetCurrentEventInfo())
    elseif event == "UNIT_HEALTH" then
        onUnitHealth(unit)
    end
end)

local function sweep()
    local cutoff = GetTime() - STALE
    for guid, s in pairs(units) do
        if (s.seen or 0) < cutoff then units[guid] = nil end
    end
end

-- ── API ──────────────────────────────────────────────────────────────────────
-- The health to show for a unit: current, max, and whether those are only a
-- percentage (the client hides it and nothing has been worked out yet).
local function healthOf(unit)
    local cur, max = UnitHealth(unit) or 0, UnitHealthMax(unit) or 0
    if not hidden(unit, max) then return cur, max, false end
    local guid = estimating() and UnitGUID(unit)
    local s = guid and units[guid]
    if not (s and s.max) then return cur, max, true end
    s.seen = GetTime()
    local est = math.floor(s.max + 0.5)
    local estCur = math.floor(est * cur / max + 0.5)
    if estCur < 1 and cur > 0 then estCur = 1 end
    return estCur, est, false
end

local function applyHealth()
    playerGUID = UnitGUID("player")
    events:UnregisterAllEvents()
    if estimating() then
        events:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
        events:RegisterEvent("UNIT_HEALTH")
        if not sweeper then sweeper = C_Timer.NewTicker(SWEEP, sweep) end
    else
        units = {}
    end
end

Frames.healthOf    = healthOf
Frames.applyHealth = applyHealth
