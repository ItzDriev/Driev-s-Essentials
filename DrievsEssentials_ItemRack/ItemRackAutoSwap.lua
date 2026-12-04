-- Item Rack module: auto re-equip.
--
-- Some armour is worn to be used and taken straight back off — rocket boots for
-- a sprint, a rocket helmet for a charge. Using it puts it on cooldown, so what
-- the slot held before it is what you want back the moment the effect is spent.
--
-- Nothing here hooks UseInventoryItem. An item can be fired from a macro, an
-- action bar, the character sheet or one of this module's own buttons, and only
-- some of those pass through a hook we could see. What every one of them leaves
-- behind is a cooldown on the worn item, so that is what this watches: a slot
-- whose item hasn't changed going from ready to on cooldown was used.
--
-- The cost of reading it that way is shared cooldowns: an item used out of the
-- bags puts every item in its category on cooldown, worn ones included, and
-- from here that is indistinguishable from the worn one firing. Which is why
-- every box below starts off and is ticked per slot — it's opt-in for the one
-- or two slots someone actually swaps gadgets through.
local addon = _G.DrievEssentials
if not addon then return end

local IR = addon.ItemRack
if not IR then return end

local DB      = IR.DB
local GetID   = IR.GetID
local SameID  = IR.SameID

-- ── Tuning ───────────────────────────────────────────────────────────────────

local TICK = 0.5

-- Under this, a "cooldown" on a worn item is the global one or a shared 1.5s
-- lockout rather than an item effect actually firing.
local MIN_COOLDOWN = 3

-- How long a restore will wait on the effect it's following. Anything else
-- landing in the same half second is indistinguishable from the item's own buff
-- (see armRestore), so a long unrelated aura could otherwise hold the swap open
-- for its full duration.
local MAX_WAIT = 60

-- Ticks a due restore will sit through while the cursor is busy before giving
-- up. The swap engine ignores a request made with something on the cursor and
-- doesn't say so, so the alternative is losing the swap silently.
local MAX_HOLD = 120

-- ── What can be watched ──────────────────────────────────────────────────────

-- The slots offered a checkbox, in character-sheet order. Weapons, ammo, shirt
-- and tabard are left out — nothing that goes in them has a use effect worth
-- swapping away from.
IR.AutoSwapSlots = { 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 12, 13, 14 }

-- The two named gadgets: the same mechanism pinned to one item, so the slot's
-- general checkbox can stay off and everything else in that slot is left alone.
--
-- `ids` are the vanilla item ids; `match` is a fallback on the item's own name,
-- in the same spirit as the set conditionals' tooltip matching — English
-- clients only, but it costs nothing and covers a variant this list has never
-- heard of.
IR.AutoSwapGadgets = {
    {
        key   = "rocketBoots",
        slot  = 8,
        label = "Goblin Rocket Boots",
        ids   = { [7189] = true },
        match = "rocket boots",
        desc  = "Put your last pair of boots back on once the rocket boots have "
             .. "gone on cooldown and their burst of speed has run out.",
    },
    {
        key   = "rocketHelmet",
        slot  = 1,
        label = "Goblin Rocket Helmet",
        ids   = { [10725] = true },
        match = "rocket helmet",
        desc  = "Put your last helm back on after the rocket helmet's charge. "
             .. "There's no effect to wait out, so the swap goes in straight away.",
    },
}

-- ── Saved state ──────────────────────────────────────────────────────────────
-- Per-character, next to the sets: what this restores is gear, and the item it
-- remembers per slot is one particular character's.
function IR.AutoSwapData()
    local db = DB()
    db.autoSwap = db.autoSwap or {}
    local a = db.autoSwap
    a.slots  = a.slots  or {}   -- [slot] = true, the general per-slot checkboxes
    a.gadget = a.gadget or {}   -- [gadget key] = true
    a.last   = a.last   or {}   -- [slot] = IR string of what the slot held before
    return a
end
local AutoSwapData = IR.AutoSwapData

function IR.AutoSwapSlotEnabled(slot)
    return AutoSwapData().slots[slot] and true or false
end

function IR.SetAutoSwapSlot(slot, on)
    AutoSwapData().slots[slot] = on and true or nil
end

function IR.AutoSwapGadgetEnabled(key)
    return AutoSwapData().gadget[key] and true or false
end

function IR.SetAutoSwapGadget(key, on)
    AutoSwapData().gadget[key] = on and true or nil
end

-- ── Runtime state ────────────────────────────────────────────────────────────

local worn    = {}   -- [slot] = IR string currently in it
local watch   = {}   -- [slot] = { id, cd } as of the last tick
local pending = {}   -- [slot] = an armed restore, see armRestore

-- Player buffs by name, this tick and last. Kept rolling rather than sampled on
-- demand because a use is only noticed after the fact — by then the item's own
-- buff is already up, and the frame before it is the only thing that says so.
local prevBuffs, curBuffs = {}, {}

-- True while the ticker has been asleep, so the pass that wakes it rebuilds its
-- picture of the world without acting on it. Everything it holds went stale the
-- moment it stopped looking, and a cooldown that started meanwhile is not a use
-- it saw happen.
local idle = true

-- One reader for both aura APIs, as elsewhere in the addon: C_UnitAuras on
-- current builds, UnitBuff on Classic Era.
local function readBuff(index)
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        local a = C_UnitAuras.GetAuraDataByIndex("player", index, "HELPFUL")
        if not a then return nil end
        return a.name, a.expirationTime
    end
    if not UnitBuff then return nil end
    local name, _, _, _, _, expires = UnitBuff("player", index)
    return name, expires
end

local function snapshotBuffs(into)
    wipe(into)
    for i = 1, 40 do
        local name, expires = readBuff(i)
        if not name then break end
        into[name] = expires or 0
    end
end

-- What each watched slot holds, and what it held before that. A slot only files
-- a previous item away when it actually changes hands, so putting the rocket
-- boots on is what remembers your real boots — and taking them off again
-- remembers the rocket boots, which is right for the next time round.
--
-- Driven off UNIT_INVENTORY_CHANGED as well as the ticker, so a swap and a use
-- inside the same half second still has the old item recorded.
function IR.NoteAutoSwapInventory()
    local last = AutoSwapData().last
    for _, slot in ipairs(IR.AutoSwapSlots) do
        local id = GetID(slot)
        if id == 0 then id = nil end
        local was = worn[slot]
        if was ~= id then
            if was then last[slot] = was end
            worn[slot] = id
        end
    end
end
local noteInventory = IR.NoteAutoSwapInventory

-- ── Matching ─────────────────────────────────────────────────────────────────

function IR.AutoSwapGadgetMatches(def, id)
    if not id then return false end
    local base = tonumber(IR.GetIRString(id, true))
    if base and def.ids[base] then return true end
    local name = IR.GetInfoByID(id)
    return (name and string.find(string.lower(name), def.match, 1, true)) and true or false
end
local gadgetMatches = IR.AutoSwapGadgetMatches

-- Whether a use of `id` in `slot` is one the user asked to be swapped back out
-- of: either that slot's own checkbox, or a gadget pinned to that very item.
local function wants(slot, id)
    local data = AutoSwapData()
    if data.slots[slot] then return true end
    for _, def in ipairs(IR.AutoSwapGadgets) do
        if def.slot == slot and data.gadget[def.key] and gadgetMatches(def, id) then
            return true
        end
    end
    return false
end

-- Cheap enough at 2Hz, and it keeps the ticker asleep — and the aura scan with
-- it — on a character that has never ticked any of these boxes.
local function anythingOn()
    local data = AutoSwapData()
    if next(data.slots) then return true end
    for _, def in ipairs(IR.AutoSwapGadgets) do
        if data.gadget[def.key] then return true end
    end
    return false
end

-- ── Restoring ────────────────────────────────────────────────────────────────

-- The item's own effect is whatever buff appeared alongside the cooldown, which
-- is why the buff snapshot is kept rolling. So rocket boots carry you the full
-- twenty seconds, while a use that buffs nothing — the rocket helmet's charge —
-- restores on this same pass.
local function armRestore(slot, usedID)
    local back = AutoSwapData().last[slot]
    if not back or SameID(back, usedID) then return end

    local now = GetTime()
    local names, readyAt = nil, now
    for name, expires in pairs(curBuffs) do
        if prevBuffs[name] == nil then
            names = names or {}
            names[name] = true
            if expires > readyAt then readyAt = expires end
        end
    end

    pending[slot] = {
        used  = usedID,
        id    = back,
        auras = names,
        at    = math.min(readyAt, now + MAX_WAIT),
        held  = 0,
    }
end

local function anyAuraUp(names)
    if not names then return false end
    for name in pairs(names) do
        if curBuffs[name] then return true end
    end
    return false
end

local function runPending()
    local now = GetTime()
    for slot, p in pairs(pending) do
        -- Either every buff that arrived with the use has gone, or the wait has
        -- run its course. The auras are checked as well as timed because one can
        -- be cancelled early, and the swap should follow the effect, not a clock.
        if now >= p.at or not anyAuraUp(p.auras) then
            if not SameID(worn[slot] or 0, p.used) then
                -- Something else is in the slot now: a set equipped since the
                -- use, or the user's own choice. Either outranks this.
                pending[slot] = nil
            elseif GetCursorInfo() or SpellIsTargeting() then
                p.held = p.held + 1
                if p.held > MAX_HOLD then pending[slot] = nil end
            else
                -- Cleared first: in combat this hands the item to the combat
                -- queue, where asking twice for the same slot cancels it again.
                pending[slot] = nil
                IR.EquipItemByID(p.id, slot)
            end
        end
    end
end

-- ── The watch ────────────────────────────────────────────────────────────────

local function tick()
    if not (IR.IsEnabled() and anythingOn()) then
        idle = true
        return
    end

    noteInventory()
    prevBuffs, curBuffs = curBuffs, prevBuffs
    snapshotBuffs(curBuffs)

    local settling = idle
    idle = false

    for _, slot in ipairs(IR.AutoSwapSlots) do
        local id = worn[slot]
        local start, duration = GetInventoryItemCooldown("player", slot)
        local cd = id and (start or 0) > 0 and (duration or 0) >= MIN_COOLDOWN

        local w = watch[slot]
        if not settling and id and w and w.id == id and not w.cd and cd
           and not pending[slot] and wants(slot, id) then
            armRestore(slot, id)
        end

        if w then
            w.id, w.cd = id, cd
        else
            watch[slot] = { id = id, cd = cd }
        end
    end

    runPending()
end

function IR.InitAutoSwap()
    noteInventory()
    snapshotBuffs(curBuffs)
    C_Timer.NewTicker(TICK, tick)
end
