-- Item Rack module: the swap engine.
--
-- Equipping a set isn't atomic: the client moves one item per Pickup* pair,
-- refuses to move anything "locked" mid-swap, and can't touch equipment in
-- combat. So a swap is a loop doing as much as it legally can, waiting for
-- ITEM_LOCK_CHANGED to settle and running again — with anything still impossible
-- parked on the combat queue.
local addon = _G.DrievEssentials
if not addon then return end

local IR = addon.ItemRack
if not IR then return end

local PickupContainerItem      = C_Container.PickupContainerItem
local GetContainerItemInfo     = IR.GetContainerItemInfo

local DB       = IR.DB
local getData  = IR.GetData
local GetID    = IR.GetID
local SameID   = IR.SameID
local FindItem = IR.FindItem

IR.SwapList     = {}   -- [slot] = id still wanting to move in on this pass
IR.SetsWaiting  = {}   -- {{setname, equipFn}, ...} deferred until locks clear
IR.AbortSwap    = nil
IR.AbortReasons = {
    "Not enough room.",
    "Something is on the cursor.",
    "In spell targeting mode.",
}

-- Monotonic count of moves handed to the client, only ever compared against
-- itself to answer "did that pass do anything at all?" — see the watchdog.
local moveCount = 0

-- ── When gear may move ───────────────────────────────────────────────────────
-- The game has a bug no addon can undo: a swap request it refuses or loses
-- leaves both items locked, undraggable even by hand, until a relog. What makes
-- that happen is timing — a swap sent hard on the heels of another one (spamming
-- set keys), or still in flight as combat starts. Nothing can stop a pull landing
-- mid-swap, but everything below exists so this engine never volunteers a swap
-- at a moment like that. Each guard is a switch and (where it has one) a time
-- in General > Stuck Protection, read live, so ruling one out is a click.

-- Seconds the inventory has to sit quiet (no lock traffic, nothing handed over)
-- before another SET swap starts; 0 with the guard off. Passes within one swap
-- don't wait on it.
local function swapSpacing()
    local d = getData()
    if not d.swapSpacingOn then return 0 end
    return d.swapSpacing or 0.5
end

-- Equipment can't change: in combat, dead, or within IR.CombatGrace() of leaving
-- either (ItemRack.lua, beside the handler that starts it).
function IR.CombatBlocksSwaps()
    if UnitAffectingCombat("player") or InCombatLockdown() or IR.IsPlayerReallyDead() then
        return true
    end
    return IR.combatEndedAt ~= nil and GetTime() - IR.combatEndedAt < IR.CombatGrace()
end

-- Whether a set swap has to queue rather than start now. In combat nothing is
-- moved anyway — EquipSet only writes the combat queue — so the spacing rule
-- doesn't hold that up.
local function mustWait()
    if IR.IsCasting() or IR.setSwapping or IR.AnythingLocked() then return true end
    if IR.CombatBlocksSwaps() then return false end
    return IR.lastItemActivity ~= nil and GetTime() - IR.lastItemActivity < swapSpacing()
end

function IR.ReadyForNextSwap() return not mustWait() end

-- ── Deferred sets ────────────────────────────────────────────────────────────

-- The user's own pick of one of their sets, as opposed to an event's or an
-- internal staging set's.
local function isManualPick(entry)
    return not entry[3] and not string.match(entry[1], "^~")
end

local function requestSlots(entry)
    local set = DB().sets[entry[1]]
    if not set then return {} end
    if entry[2] == IR.UnequipSet then return set.old or {} end
    return IR.ResolveConditionals(set) or {}
end

-- A newer request makes an older one pointless when it's the same set (equip or
-- unequip, the last word wins) or it writes every slot the older one would.
local function supersedes(newer, older)
    if newer[1] == older[1] then return true end
    local mine = requestSlots(newer)
    for slot in pairs(requestSlots(older)) do
        if mine[slot] == nil then return false end
    end
    return true
end

-- `arg` is passed back to fn as its second argument when the deferred call
-- finally runs, so a queued equip still knows it came from an event rather than
-- from the user (see IR.EquipSet).
function IR.AddSetToSetsWaiting(setname, fn, arg)
    local entry = { setname, fn, arg }
    if getData().latestPickWins and isManualPick(entry) then
        -- Spamming between sets queues a pick per press, but by the time the
        -- engine is free only the last is still wanted — and running every one
        -- in turn is a burst of back-to-back swaps, the very timing that gets
        -- items stuck. So a newer pick drops each older one it covers. Events and
        -- staging sets aren't the user changing their mind, and still run in turn.
        for i = #IR.SetsWaiting, 1, -1 do
            local queued = IR.SetsWaiting[i]
            if isManualPick(queued) and supersedes(entry, queued) then
                table.remove(IR.SetsWaiting, i)
            end
        end
    else
        for _, queued in ipairs(IR.SetsWaiting) do
            if queued[1] == setname and queued[2] == fn then return end
        end
    end
    table.insert(IR.SetsWaiting, entry)
    IR.WatchSwapEngine()
end

function IR.ProcessSetsWaiting()
    local entry = table.remove(IR.SetsWaiting, 1)
    if entry then entry[2](entry[1], entry[3]) end
end

-- ── Stall watchdog ───────────────────────────────────────────────────────────
-- Everything this engine defers is woken by ITEM_LOCK_CHANGED, which fires
-- because an item moved — so a pass that moved NOTHING has nothing coming to
-- wake it. Full bags, something on the cursor, an unreleased lock, a missing
-- cast-stop event: any of those parks IR.setSwapping permanently, and since
-- EquipSet queues behind exactly those states, every later swap is swallowed
-- silently. Only /deir unstick or a relog got out of it.
--
-- So deferring anything arms this too: it re-runs the lock handler's wake-ups
-- and eventually gives up loudly rather than blocking every later swap.
local WATCHDOG_TICK = 0.5

-- Retries that moved nothing before the swap is written off, from Stuck
-- Protection's seconds. A pass that manages even one move resets it, so this
-- only counts genuinely stuck attempts — and ticks spent waiting on locks, a
-- cast or combat don't count at all.
local function giveUpTicks()
    return math.max(1, math.ceil((getData().giveUpAfter or 3) / WATCHDOG_TICK - 1e-6))
end

local watchTimer, idleTicks = nil, 0

local function stopWatch()
    if watchTimer then watchTimer:Cancel() end
    watchTimer = nil
end

-- Drops the in-flight swap and says why, leaving the engine free for the next
-- request instead of blocked behind one that can't finish.
local function giveUpOnSwap()
    local setname = IR.setSwapping
    IR.setSwapping = nil
    wipe(IR.SwapList)
    IR.ClearPendingEquip()
    -- An item the game has held locked this long isn't settling, and no amount
    -- of retrying moves it — that one gets named, with the only real fix.
    local after = IR.StuckLockAfter()
    local stuck = after and IR.LockedItems(after) or {}
    if #stuck > 0 then
        IR.Print("Gave up on \"" .. tostring(setname) .. "\": the game has "
            .. table.concat(stuck, ", ") .. " locked and won't let go. That's the "
            .. "client, not Item Rack — only a relog frees it. Everything else still swaps.")
    else
        IR.Print("Gave up on \"" .. tostring(setname) .. "\". "
            .. (IR.AbortReasons[IR.AbortSwap] or "Nothing would move.")
            .. " Sets can be equipped again once that's sorted.")
    end
    IR.AbortSwap, IR.abortReported = nil, nil
    if IR.UpdateCurrentSet then IR.UpdateCurrentSet() end
end

local function watchdogTick()
    watchTimer = nil

    -- Locks still settling means the client really is mid-move — the healthy
    -- case, driven by ITEM_LOCK_CHANGED (a lock that never settles stops counting,
    -- see IR.AnythingLocked). Casting, combat and death each end on their own and
    -- have their own handler, so none of them is a stall.
    if IR.AnythingLocked() or IR.IsCasting() or IR.CombatBlocksSwaps() then
        IR.WatchSwapEngine()
        return
    end

    if IR.setSwapping then
        local before = moveCount
        IR.LockChangedDuringSetSwap()
        if moveCount > before then
            idleTicks = 0
        else
            idleTicks = idleTicks + 1
            if idleTicks >= giveUpTicks() and IR.setSwapping then giveUpOnSwap() end
        end
    elseif #IR.SetsWaiting > 0 and IR.ReadyForNextSwap() then
        -- One per tick, matching the lock handler: each of these is a full
        -- EquipSet that may well hand the client more moves to settle.
        IR.ProcessSetsWaiting()
    end

    if IR.setSwapping or #IR.SetsWaiting > 0 then IR.WatchSwapEngine() end
end

-- Cheap to call from anywhere that defers work; it does nothing if a tick is
-- already pending, and stops rearming itself as soon as there's nothing parked.
function IR.WatchSwapEngine()
    if watchTimer then return end
    watchTimer = C_Timer.NewTimer(WATCHDOG_TICK, watchdogTick)
end

-- Parks a swap for another pass. The lock handler runs it when the client is
-- genuinely mid-move; the watchdog runs it when nothing is coming.
local function parkSwap(setname, fresh)
    IR.setSwapping = setname
    if fresh then idleTicks = 0 end
    IR.WatchSwapEngine()
end

-- ── Moving items ─────────────────────────────────────────────────────────────

-- Whether the client holds a lock on a location; a nil slot means `bag` is an
-- equipment slot.
local function isLocked(bag, slot)
    if slot then return select(3, GetContainerItemInfo(bag, slot)) and true or false end
    return IsInventoryItemLocked(bag) and true or false
end

-- fromBag/toBag with a nil slot means an equipment slot rather than a container.
-- Returns true once the move is handed to the client. The cursor and targeting
-- block every move, so they stop the whole pass through IR.AbortSwap; a locked
-- item only blocks its own move, so that just returns false and the rest of
-- the set still goes in. Every reason is transient, so the caller retries after
-- the next lock settle rather than reporting a hard failure.
function IR.MoveItem(fromBag, fromSlot, toBag, toSlot)
    if CursorHasItem() then
        IR.AbortSwap = 2
        return false
    elseif SpellIsTargeting() then
        IR.AbortSwap = 3
        return false
    elseif isLocked(fromBag, fromSlot) or isLocked(toBag, toSlot) then
        return false
    end

    if fromSlot then
        PickupContainerItem(fromBag, fromSlot)
    else
        PickupInventoryItem(fromBag)
    end
    if toSlot then
        PickupContainerItem(toBag, toSlot)
    else
        -- Dropping onto the ammo slot only works through the ranged slot on
        -- Classic; the client routes it from there.
        if toBag == INVSLOT_AMMO then toBag = INVSLOT_RANGED end
        PickupInventoryItem(toBag)
    end
    IR.lastItemActivity = GetTime()

    -- A drop the client refused leaves the source item in hand, its slot locked;
    -- one that went through but displaced the old item onto the cursor leaves
    -- THAT there. Either way it goes straight back into the source slot — which
    -- undoes the first and completes the second — and is never left held. Which
    -- one happened can't be told yet, so the slot stays listed and the next pass
    -- sees for itself; nor does it count as a move, or a slot the client keeps
    -- refusing would look like progress to the watchdog forever. Switched off in
    -- Stuck Protection, the item is left in hand as it always used to be.
    if getData().returnRefused and CursorHasItem() then
        if fromSlot then
            PickupContainerItem(fromBag, fromSlot)
        else
            PickupInventoryItem(fromBag)
        end
        if CursorHasItem() then ClearCursor() end
        return false
    end
    moveCount = moveCount + 1
    return true
end
local MoveItem = IR.MoveItem

-- ── Set state ────────────────────────────────────────────────────────────────

-- Slot pairs whose halves are genuinely interchangeable: what matters is both
-- rings end up worn, not which finger. Trinkets are deliberately NOT here (/use
-- 13 and /use 14 make position meaningful), nor weapons, where main/off hand is
-- a distinction the client enforces.
local INTERCHANGEABLE = { { 11, 12 } }

-- Transposes an interchangeable pair when that leaves more of the set already in
-- place, turning a two-ring shuffle into a single swap. Returns a copy; the
-- saved set is never rewritten.
local function resolveInterchangeable(equip)
    local resolved = {}
    for slot, id in pairs(equip) do resolved[slot] = id end

    for _, pair in ipairs(INTERCHANGEABLE) do
        local a, b = pair[1], pair[2]
        local wantA, wantB = resolved[a], resolved[b]
        -- Needs both halves pinned to have anything to trade against, and two
        -- different items or the orientation makes no difference anyway.
        if wantA and wantB and not SameID(wantA, wantB) then
            local wornA, wornB = GetID(a), GetID(b)
            local straight = (SameID(wantA, wornA) and 1 or 0) + (SameID(wantB, wornB) and 1 or 0)
            local crossed  = (SameID(wantA, wornB) and 1 or 0) + (SameID(wantB, wornA) and 1 or 0)
            if crossed > straight then
                resolved[a], resolved[b] = wantB, wantA
            end
        end
    end
    return resolved
end
IR.ResolveInterchangeable = resolveInterchangeable

-- ── Set conditionals ─────────────────────────────────────────────────────────
-- A conditional is a named test against the world; a set pins its own items into
-- chosen slots for when that test holds, so one set equips differently depending
-- on the situation. The tests themselves are code, not saved data — the list
-- below is both what the editor offers and what the equip pass evaluates. Only
-- the per-slot overrides live in the DB, under set.conditionals[key].

local WEAPON_SLOTS = { 16, 17 }

-- What a temporary enchant calls itself on the weapon is neither the item that
-- applied it nor the spell behind it: a Dense Sharpening Stone is the spell
-- "Sharpen Blade V" (16138) and the item "Dense Sharpening Stone", and the
-- tooltip says "Sharpened +8 (46 min)". Only that last string is readable at
-- runtime, so a conditional matches against it directly — which is also enough to
-- tell the stones apart, since the number is the stone's own damage bonus and a
-- weightstone reads "Weighted" instead.

-- The temporary enchant on a weapon, or nil for none. It's the tooltip line
-- carrying a duration — "Sharpened +8 (46 min)" — which is what separates it from
-- a permanent enchant, the other green line on the same tooltip.
-- GetWeaponEnchantInfo is no use here: it answers "is there one" and hands back
-- an id it won't translate.
function IR.WeaponEnchantName(slot)
    local tip = IR.scanTooltip
    if not (tip and GetInventoryItemLink("player", slot)) then return nil end
    -- Re-owned rather than trusted to still be owned: SetOwner clears the
    -- tooltip, and a stale one would answer with the last item scanned.
    tip:SetOwner(WorldFrame, "ANCHOR_NONE")
    tip:SetInventoryItem("player", slot)
    -- From 2: line 1 is the item's own name, which never carries a duration
    -- anyway, but there's nothing below it worth reading either.
    for line = 2, tip:NumLines() do
        local region = _G["DrievItemRackScanTooltipTextLeft" .. line]
        local text   = region and region:GetText()
        -- "(48 min)" — a number and a unit. An item set's "(2/8)" has no unit and
        -- a proc's "for 10 sec" has no brackets, so neither is mistaken for one.
        local name   = text and string.match(text, "^(.-)%s*%(%s*%d+%s*%a+%.?%s*%)%s*$")
        if name and name ~= "" then return name end
    end
end

-- Any one of `matches` is enough, compared case-blind and as a substring: the
-- tooltip wording is the one thing here nobody can look up, so a conditional
-- lists every spelling it might reasonably arrive as rather than betting on one.
local function weaponEnchantedWith(def)
    for _, slot in ipairs(WEAPON_SLOTS) do
        local found = IR.WeaponEnchantName(slot)
        if found then
            found = string.lower(found)
            for _, want in ipairs(def.matches) do
                if string.find(found, string.lower(want), 1, true) then return true end
            end
        end
    end
    return false
end

local function weaponEnchantReadout()
    return "Weapon enchants: " .. (IR.WeaponEnchantName(16) or "none")
        .. "  |  " .. (IR.WeaponEnchantName(17) or "none")
end

-- ── World buffs ──────────────────────────────────────────────────────────────
-- Matched by spell id first, then by the name those ids carry on this client, so
-- a re-release that reissues a buff under a new id (Season of Discovery does) is
-- still recognised, on any locale. `short` is the checkbox label; the editor's
-- centre column has room for two columns of short names and not one of long ones.
IR.WorldBuffs = {
    { key = "dmf",         short = "Sayge's (DMF)", name = "Sayge's Dark Fortune (any)",
      ids = { 23735, 23736, 23737, 23738, 23766, 23767, 23768, 23769 } },
    { key = "warchief",    short = "Warchief's",    name = "Warchief's Blessing",              ids = { 16609 } },
    { key = "rallyingCry", short = "Rallying Cry",  name = "Rallying Cry of the Dragonslayer", ids = { 22888 } },
    { key = "zandalar",    short = "Zandalar",      name = "Spirit of Zandalar",               ids = { 24425 } },
    { key = "slipkik",     short = "Slip'kik's",    name = "Slip'kik's Savvy",                 ids = { 22820 } },
    { key = "fengus",      short = "Fengus'",       name = "Fengus' Ferocity",                 ids = { 22817 } },
    { key = "moldar",      short = "Mol'dar's",     name = "Mol'dar's Moxie",                  ids = { 22818 } },
    { key = "songflower",  short = "Songflower",    name = "Songflower Serenade",              ids = { 15366 } },
}

local worldBuffByID = {}
for _, buff in ipairs(IR.WorldBuffs) do
    for _, id in ipairs(buff.ids) do worldBuffByID[id] = buff.key end
end

local function spellName(id)
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(id)
        return info and info.name
    end
    return GetSpellInfo and (GetSpellInfo(id))
end

-- Built on first use and rebuilt until every id has answered: spell data can
-- still be arriving at login.
local worldBuffByName
local function worldBuffNames()
    if worldBuffByName then return worldBuffByName end
    local names, complete = {}, true
    for id, key in pairs(worldBuffByID) do
        local name = spellName(id)
        if name then names[name] = key else complete = false end
    end
    if complete then worldBuffByName = names end
    return names
end

-- Same two aura APIs as elsewhere: C_UnitAuras where it exists, UnitBuff else.
local function readBuff(index)
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        local a = C_UnitAuras.GetAuraDataByIndex("player", index, "HELPFUL")
        if not a then return nil end
        return a.name, a.spellId
    end
    if not UnitBuff then return nil end
    local name, _, _, _, _, _, _, _, _, spellId = UnitBuff("player", index)
    return name, spellId
end

-- [buff key] = true for every world buff on the player. Memoised like the
-- conditional answers below (and for the same redraw storms), since this check's
-- answer depends on per-set ticks and can't be cached itself.
local BUFF_TTL = 0.25
local buffsUp, buffsUpAt = {}, -BUFF_TTL
function IR.WorldBuffsUp()
    local now = GetTime()
    if now - buffsUpAt <= BUFF_TTL then return buffsUp end
    buffsUpAt = now
    wipe(buffsUp)
    local byName = worldBuffNames()
    for i = 1, 40 do
        local name, spellId = readBuff(i)
        if not name then break end
        local key = (spellId and worldBuffByID[spellId]) or byName[name]
        if key then buffsUp[key] = true end
    end
    return buffsUp
end

-- Holds once every ticked buff is gone. Nothing ticked never holds: "all of
-- nothing is missing" would otherwise swap the set on every equip.
local function worldBuffsMissing(def, opts)
    if not opts then return false end
    local up, any = IR.WorldBuffsUp(), false
    for _, buff in ipairs(def.options) do
        if opts[buff.key] then
            if up[buff.key] then return false end
            any = true
        end
    end
    return any
end

local function worldBuffReadout()
    local up, n = IR.WorldBuffsUp(), 0
    for _ in pairs(up) do n = n + 1 end
    return "World buffs on you: " .. n .. " of " .. #IR.WorldBuffs .. " (green above)"
end

-- Order matters twice over: it's the order the editor's dropdown lists them, and
-- the order they're applied in, so a slot two live conditionals both claim ends
-- up with the later one's item.
--
-- A conditional with `options` takes per-set ticks from that list, saved under
-- set.condOptions[key] and handed to check() as its second argument.
IR.Conditionals = {
    {
        key     = "denseSharpening",
        label   = "Test with Dense Sharpen",
        -- "+8" is what makes this the DENSE stone: the lesser sharpening stones
        -- read the same with a smaller number.
        matches = { "Sharpened +8", "Sharpen Blade V" },
        desc    = "Holds while either weapon shows |cffffffffSharpened +8|r — what a Dense "
               .. "Sharpening Stone applies.",
        check   = function(self) return weaponEnchantedWith(self) end,
        readout = weaponEnchantReadout,
    },
    {
        key     = "consecratedSharpening",
        label   = "Consecrated Sharpening Stones",
        -- This one states its effect outright — "+100 Attack Power vs Undead" —
        -- and the number is left out of the match so it stands whatever the
        -- amount turns out to be.
        matches = { "Attack Power vs Undead" },
        desc    = "Holds while either weapon shows |cffffffff+100 Attack Power vs Undead|r "
               .. "— what a Consecrated Sharpening Stone applies.",
        check   = function(self) return weaponEnchantedWith(self) end,
        readout = weaponEnchantReadout,
    },
    {
        key     = "elementalSharpening",
        label   = "Elemental Sharpening Stones",
        matches = { "Critical +2%" },
        desc    = "Holds while either weapon shows |cffffffffCritical +2%|r — what an "
               .. "Elemental Sharpening Stone applies.",
        check   = function(self) return weaponEnchantedWith(self) end,
        readout = weaponEnchantReadout,
    },
    {
        key     = "lostWorldBuffs",
        label   = "Lost World Buffs",
        options = IR.WorldBuffs,
        desc    = "Holds while |cffffffffevery|r world buff ticked below is missing.",
        check   = worldBuffsMissing,
        readout = worldBuffReadout,
        optionUp = function(_, key) return IR.WorldBuffsUp()[key] end,
    },
}

function IR.GetConditional(key)
    for _, def in ipairs(IR.Conditionals) do
        if def.key == key then return def end
    end
end

-- A check reads tooltips, and the set buttons ask "is this set equipped" of every
-- set on every inventory event — so answers are memoised for a fraction of a
-- second. Long enough to collapse one redraw's worth of calls into a single
-- scan, short enough that a stone going on still shows up as it happens.
local CHECK_TTL = 0.25
local checkCache, checkCacheAt = {}, 0

local function conditionalHolds(def, opts)
    -- Per-set ticks mean per-set answers, which one cache slot per key can't hold.
    if def.options then return def.check(def, opts) and true or false end
    local now = GetTime()
    if now - checkCacheAt > CHECK_TTL then
        wipe(checkCache)
        checkCacheAt = now
    end
    local held = checkCache[def.key]
    if held == nil then
        held = def.check(def) and true or false
        checkCache[def.key] = held
    end
    return held
end

-- Whether a conditional holds right now. By key rather than definition, so an
-- unknown one (a set imported against a conditional this build doesn't have) is
-- simply false instead of an error. `opts` is the ticked options for a
-- conditional that has them — the editor passes its unsaved working copy.
function IR.ConditionalHolds(key, opts)
    local def = IR.GetConditional(key)
    return (def and conditionalHolds(def, opts)) or false
end

-- The set's equip list with the overrides of every conditional that currently
-- holds merged over it. The set's own table is returned untouched when nothing
-- applies, so the ordinary case allocates nothing — callers must treat the
-- result as read-only either way.
function IR.ResolveConditionals(set)
    local equip = set and set.equip
    if not equip or not set.conditionals then return equip end

    local merged
    for _, def in ipairs(IR.Conditionals) do
        local overrides = set.conditionals[def.key]
        local opts = set.condOptions and set.condOptions[def.key]
        if overrides and next(overrides) and conditionalHolds(def, opts) then
            if not merged then
                merged = {}
                for slot, id in pairs(equip) do merged[slot] = id end
            end
            for slot, id in pairs(overrides) do merged[slot] = id end
        end
    end
    return merged or equip
end

-- exact = require the identical enchanted copy, not merely the same base item.
function IR.IsSetEquipped(setname, exact)
    local set = setname and DB().sets[setname]
    set = set and IR.ResolveConditionals(set)
    if not set then return end
    -- Same resolution the equip pass uses, or a set worn with its rings swapped
    -- over would equip to a no-op and still read as "not equipped".
    for slot, wanted in pairs(resolveInterchangeable(set)) do
        local worn = GetID(slot)
        if (exact and wanted ~= worn) or (not exact and not SameID(wanted, worn)) then
            return false
        end
    end
    return true
end

-- Number of slots a set can't currently fill: returns 1 if everything missing is
-- merely sitting in the bank, 0 if something is gone entirely, nil if the whole
-- set is on hand.
function IR.MissingItems(setname)
    local set = setname and DB().sets[setname]
    if not set then return end
    local missing
    -- The conditional's items are what would actually be equipped right now, so
    -- they're what "can this set be worn" has to be asked about.
    for _, id in pairs(IR.ResolveConditionals(set) or set.equip) do
        if id ~= 0 and IR.GetCountByID(id) == 0 then
            missing = 0
            if IR.FindInBank(id) then return 1 end
        end
    end
    return missing
end

-- ── Pending equip ────────────────────────────────────────────────────────────
-- Pickup* only ASKS the client to move an item; until the server confirms, the
-- slot still reads as holding the old one. A straightforward swap finds
-- everything on the first pass, so EquipSet goes straight to EndSetSwap and none
-- of the engine's tracking is set by the time the set button redraws — even
-- though the gear is still in flight.
--
-- So the "issued, not yet landed" window is tracked explicitly: opened when
-- moves are handed over, closed when locks settle, with a timeout so a swap
-- whose lock events never arrive can't leave it stuck.
local EQUIP_SETTLE_TIMEOUT = 3

function IR.MarkEquipIssued(setname)
    IR.pendingEquip   = setname
    IR.pendingEquipAt = GetTime()
end

-- Returns whether there was anything to clear, so callers can skip a redraw.
function IR.ClearPendingEquip()
    if not IR.pendingEquip then return false end
    IR.pendingEquip, IR.pendingEquipAt = nil, nil
    return true
end

-- Whether the engine is still working towards SOME equip: moves issued but not
-- applied, a multi-pass swap awaiting its follow-up, or something queued behind
-- locks/casting/combat. Distinguishes "gear doesn't match because we haven't
-- finished" from "gear doesn't match because you swapped a piece out yourself".
function IR.SetSwapInProgress()
    if IR.setSwapping ~= nil    then return true end
    if #IR.SetsWaiting > 0      then return true end
    if next(IR.CombatQueue) ~= nil then return true end
    if IR.pendingEquip then
        if GetTime() - (IR.pendingEquipAt or 0) < EQUIP_SETTLE_TIMEOUT then return true end
        IR.ClearPendingEquip()   -- safety net expired; treat as settled
    end
    return false
end

-- ── Equipping ────────────────────────────────────────────────────────────────

-- One pass over the swap list. Each item it manages to move is removed from the
-- list; whatever is left needs another pass once the client releases its locks.
function IR.IterateSwapList(setname)
    local set  = DB().sets[setname]
    local swap = IR.SwapList

    IR.AbortSwap = nil
    IR.ClearLockList()

    -- A slot already holding what it wants is done, however it got there: a
    -- move an earlier pass couldn't confirm may well have landed.
    for slot, want in pairs(swap) do
        if GetID(slot) == want then swap[slot] = nil end
    end

    local skip
    for slot = 0, 19 do
        if skip or IR.AbortSwap then
            skip = nil
        elseif swap[slot] then
            if swap[slot] == 0 then
                -- Intentionally empty: move whatever is worn out to a bag.
                local bag, bagSlot = IR.FindSpace()
                if not bag then
                    IR.AbortSwap = 1
                    return
                end
                if set.old then set.old[slot] = GetID(slot) end
                -- Only a move actually handed over counts as done; one refused
                -- stays listed for the next pass instead of being forgotten.
                if MoveItem(slot, nil, bag, bagSlot) then swap[slot] = nil end
            else
                local inv, bag, bagSlot = FindItem(swap[slot], true)
                if bag then
                    local _, _, equipSlot = IR.GetInfoByID(swap[slot])
                    if equipSlot == "INVTYPE_2HWEAPON" and GetInventoryItemLink("player", 17) then
                        -- A two-hander needs the off hand cleared first, and both
                        -- slots recorded as "old" so unequipping restores them.
                        local freeBag, freeSlot = IR.FindSpace()
                        if not freeBag then
                            -- No room to park the off hand: leave swap[slot] for a later pass rather than
                            -- equipping the two-hander over an occupied off hand, which the client would
                            -- reject — wasting the swap and marking the slot "done" so it's never retried.
                            IR.AbortSwap = 1
                            skip = true
                        elseif isLocked(bag, bagSlot) or isLocked(16) or isLocked(17) then
                            -- Checked up front, not left to MoveItem: the off hand going
                            -- out with the two-hander then refused would leave both
                            -- hands half-swapped.
                            skip = true
                        else
                            if set.old then
                                set.old[slot]     = GetID(slot)
                                set.old[slot + 1] = GetID(slot + 1)
                            end
                            if MoveItem(17, nil, freeBag, freeSlot) and MoveItem(bag, bagSlot, 16, nil) then
                                swap[slot]     = nil
                                swap[slot + 1] = nil
                            end
                            skip = true
                        end
                    else
                        if set.old then set.old[slot] = GetID(slot) end
                        if MoveItem(bag, bagSlot, slot, nil) then swap[slot] = nil end
                    end
                elseif inv == (slot + 1) and SameID(swap[slot + 1], GetID(slot)) then
                    -- The two paired slots (rings, trinkets, weapons) want to
                    -- trade places — one move does both.
                    if set.old then
                        set.old[slot]     = GetID(slot)
                        set.old[slot + 1] = GetID(slot + 1)
                    end
                    if MoveItem(slot, nil, slot + 1, nil) then
                        swap[slot]     = nil
                        swap[slot + 1] = nil
                    end
                    skip = true
                end
            end
        end
    end

    -- Retried passes hit the same wall the first one did, so the reason is worth
    -- saying once per stall rather than every half second until it clears.
    if IR.AbortSwap and IR.AbortSwap ~= IR.abortReported then
        IR.abortReported = IR.AbortSwap
        IR.Print("Swap stopped. " .. (IR.AbortReasons[IR.AbortSwap] or ""))
    end
end

function IR.EndSetSwap(setname)
    IR.setSwapping = nil
    IR.abortReported = nil
    if not setname then return end
    local db = DB()
    if not string.match(setname, "^~") then
        db.currentSet = setname
        IR.UpdateCurrentSet()
    elseif db.sets[setname] and db.sets[setname].oldset then
        -- An internal staging set finishing restores whichever user set it was
        -- standing in for, so the set button doesn't read "~CombatQueue".
        db.currentSet = db.sets[setname].oldset
        db.sets[setname].oldset = nil
        IR.UpdateCurrentSet()
    end
    if IR.RefreshSetEditorInv then IR.RefreshSetEditorInv() end
end

function IR.LockChangedDuringSetSwap()
    if IR.AnythingLocked() then return end
    -- Follow-up passes never come back through EquipSet, so they need its gates
    -- of their own — the lock debounce runs this whenever locks settle, which can
    -- easily be just after a cast has started or a pull has landed. A move handed
    -- over then is refused (PickupInventoryItem is blocked in combat; a swap
    -- mid-cast is eaten), and a refused move is how an item ends up locked in
    -- its bag until a relog. Stay parked: the watchdog sits out the cast or the
    -- fight (and its grace window) and runs the pass once it's over.
    if IR.IsCasting() or IR.CombatBlocksSwaps() then return end
    local setname = IR.setSwapping
    IR.setSwapping = nil
    IR.IterateSwapList(setname)
    -- Two passes aren't always enough — a swap shuffling items through a bag can
    -- need three. Anything still listed is parked for another pass rather than
    -- dropped while EndSetSwap declares the set equipped with pieces still in bags.
    if next(IR.SwapList) then
        parkSwap(setname)
        return
    end
    IR.EndSetSwap(setname)
end

-- Manual escape hatch: forgets every in-flight and queued swap and rebuilds the
-- location cache. /reload can't do this — every value here is a plain Lua field
-- a reload already clears. What neither can touch is a lock the client itself
-- is holding with nothing in flight (an item that won't even drag by hand);
-- only a relog frees that, and all this can do is say so and name it.
function IR.UnstickSwap()
    -- Said out loud before any of it is cleared: if the engine ever wedges
    -- again, what it was wedged ON is the one thing worth knowing, and it's
    -- gone the moment this function does its job.
    local stuck = {}
    if IR.setSwapping      then table.insert(stuck, "mid-swap on \"" .. IR.setSwapping .. "\"") end
    if #IR.SetsWaiting > 0 then table.insert(stuck, #IR.SetsWaiting .. " set(s) queued") end
    if next(IR.CombatQueue) then table.insert(stuck, "items on the combat queue") end
    if IR.nowCasting       then table.insert(stuck, "thinks you're casting") end
    -- An item on the cursor holds its own slot locked, and is the one lock that
    -- can be let go of from here: ClearCursor puts it back where it came from.
    local held = CursorHasItem()
    if held then
        table.insert(stuck, "an item on the cursor (put back)")
        ClearCursor()
    end
    local locked = IR.LockedItems(0)
    if #locked > 0 then
        table.insert(stuck, "the game has " .. table.concat(locked, ", ") .. " locked")
    end
    IR.Print(#stuck > 0 and ("Was: " .. table.concat(stuck, ", ") .. ".") or "Nothing was stuck.")

    stopWatch()
    IR.setSwapping   = nil
    IR.AbortSwap     = nil
    IR.abortReported = nil
    -- Cleared alongside the rest: a cast whose stop event never arrived blocks
    -- every equip through IR.IsCasting, and unsticking is the user saying the
    -- engine's idea of the world is wrong.
    IR.nowCasting    = nil
    IR.ClearPendingEquip()
    wipe(IR.SwapList)
    wipe(IR.SetsWaiting)
    wipe(IR.CombatQueue)
    IR.combatSet = nil
    IR.ClearLockList()
    IR.PopulateKnownItems()
    if IR.UpdateCombatQueue     then IR.UpdateCombatQueue()     end
    if IR.UpdateButtonLocks     then IR.UpdateButtonLocks()     end
    if IR.RefreshSetEditorInv   then IR.RefreshSetEditorInv()   end
    if #locked > 0 and not held then
        local after = IR.StuckLockAfter()
        IR.Print("Cleared. " .. (after
            and ("Item Rack stops waiting on a lock that sits unmoved for " .. after
                .. " seconds, so other sets keep swapping. ")
            or  ("Stuck Protection is set to wait on every lock however old, so sets "
                .. "stay queued behind these. "))
            .. "If they still won't drag by hand, the client has lost track of them — "
            .. "only a relog frees them.")
    else
        IR.Print("Cleared.")
    end
end

-- fromEvent marks a swap the events engine asked for rather than the user. Only
-- the difference matters: a set the user picked outranks whatever an event is
-- holding (see IR.NoteManualEquip).
function IR.EquipSet(setname, fromEvent)
    -- The one funnel every swap goes through, so this is where a disabled module
    -- stops equipping. Silent for event-driven swaps, which aren't the user asking.
    if not IR.RequireEnabled(fromEvent) then return end
    local db = DB()
    if not setname or not db.sets[setname] then
        IR.Print("Set \"" .. tostring(setname) .. "\" doesn't exist.")
        return
    end
    if not fromEvent and IR.NoteManualEquip then IR.NoteManualEquip(setname) end
    -- IR.setSwapping means an EARLIER EquipSet is still waiting on its second pass:
    -- the item locks it watched can clear just before the debounced handler runs
    -- LockChangedDuringSetSwap, and AnythingLocked() goes false in that gap. A
    -- second EquipSet landing there (what spamming the set button produces) would
    -- wipe() the shared SwapList out from under the first call's retries and
    -- overwrite setSwapping with its own name. Queuing means one runs at a time.
    --
    -- mustWait also holds a fresh swap back until the last one has settled, so
    -- spamming set keys can't fire swaps back to back (see swapSpacing).
    if mustWait() then
        IR.AddSetToSetsWaiting(setname, IR.EquipSet, fromEvent)
        return
    end

    local set  = db.sets[setname]
    local swap = IR.SwapList
    wipe(swap)
    IR.abortReported = nil   -- a fresh request gets to report its own wall

    -- In combat (or dead) this equip becomes a promise for when that clears, and any
    -- earlier promise covering the same slots must give way — the old queue was
    -- worked out against gear worn when it was made, so a slot THIS set is happy
    -- with would otherwise keep the previous set's item waiting and swap it in
    -- alongside. Slots this set says nothing about keep what they have queued.
    --
    -- Cleared before the swap list is worked out: a set matching worn gear produces
    -- an empty list and returns early, and still has to release the slots it owns.
    if IR.CombatBlocksSwaps() and next(IR.CombatQueue) then
        local alreadyQueued = IR.combatSet == setname
        IR.ClearCombatQueueForSet(set)
        -- Asking for the set that's already waiting cancels it rather than
        -- queueing it again, the same way picking a queued item a second time
        -- in a slot menu takes it back off.
        if alreadyQueued then
            IR.combatSet = nil
            IR.UpdateCombatQueue()
            return
        end
        IR.UpdateCombatQueue()
    end

    local couldntFind
    for slot, wanted in pairs(resolveInterchangeable(IR.ResolveConditionals(set))) do
        if GetID(slot) ~= wanted then
            local inv, bag = FindItem(wanted)
            if not inv and not bag then
                couldntFind = (couldntFind or "Could not find: ")
                    .. "[" .. tostring(IR.GetInfoByID(wanted)) .. "] "
            elseif inv ~= slot then
                swap[slot] = wanted
            end
        end
    end
    IR.Print(couldntFind)

    if not next(swap) then
        IR.EndSetSwap(setname)
        return
    end

    if set.old then
        wipe(set.old)
        set.oldset = db.currentSet
    end

    -- Combat and death both block equipment changes outright, so everything is
    -- handed to the combat queue and re-attempted once that (and its grace
    -- window) clears.
    if IR.CombatBlocksSwaps() then
        for slot, id in pairs(swap) do
            IR.AddToCombatQueue(slot, id)
            swap[slot] = nil
            if set.old then set.old[slot] = GetID(slot) end
        end
        -- Name the set the queue now holds, then redraw. Each AddToCombatQueue above
        -- redrew already, but all of those ran before this was updated, so the set button
        -- would show nothing until something else refreshed it.
        if next(IR.CombatQueue) then
            IR.combatSet = (set.old and setname) or set.oldset or IR.combatSet
            IR.UpdateCombatQueue()
        end
    end
    if not next(swap) then return end

    if set.showHelm ~= nil then ShowHelm(set.showHelm == 1) end
    if set.showCloak ~= nil then ShowCloak(set.showCloak == 1) end

    -- Anything still in `swap` is about to be handed to the client, so gear is in
    -- flight from here until locks settle — including across EndSetSwap, which
    -- redraws the set button before the items have arrived.
    IR.MarkEquipIssued(setname)
    IR.IterateSwapList(setname)
    if not next(swap) then
        IR.EndSetSwap(setname)
        return
    end

    -- Leftovers need a second pass; setSwapping tells the debounced
    -- ITEM_LOCK_CHANGED handler to run it once locks settle, and the watchdog to run
    -- it anyway if this pass moved nothing — since then no such event is coming.
    parkSwap(setname, true)
end

-- Restores whatever was worn before `setname` was equipped, via the internal
-- "~Unequip" staging set. fromEvent, as for EquipSet, marks the events engine
-- asking rather than the user — it decides whether a later pick replaces this
-- one in the queue.
function IR.UnequipSet(setname, fromEvent)
    -- Silent: every user-facing route here (slash, ToggleSet, the set buttons,
    -- the editor) already says its piece, and the events engine unwinding its
    -- stack would otherwise print once per active event.
    if not IR.RequireEnabled(true) then return end
    local db  = DB()
    local set = setname and db.sets[setname]
    if not (set and set.old) then return end
    -- The same wait EquipSet makes, taken here instead: queued as an unequip,
    -- ~Unequip is only filled in once it runs, so a second unequip can't
    -- overwrite it while it's still waiting its turn.
    if mustWait() then
        IR.AddSetToSetsWaiting(setname, IR.UnequipSet, fromEvent)
        return
    end
    local unequip = db.sets["~Unequip"].equip
    wipe(unequip)
    for slot, id in pairs(set.old) do unequip[slot] = id end
    db.sets["~Unequip"].oldset = set.oldset
    IR.EquipSet("~Unequip")
end

function IR.ToggleSet(setname, exact)
    -- Guarded here too, not just in EquipSet: the un-equip half of the toggle
    -- reaches EquipSet only indirectly, and one message beats two.
    if not IR.RequireEnabled() then return end
    if IR.IsSetEquipped(setname, exact) then
        IR.UnequipSet(setname)
    else
        IR.EquipSet(setname)
    end
end

-- Equips one item into one slot, bypassing the set machinery. Used by the slot
-- menus, where the user picked exactly one thing.
function IR.EquipItemByID(id, slot)
    if not id then return end
    if IR.IsCasting() or IR.CombatBlocksSwaps() then
        IR.AddToCombatQueue(slot, id)
        return
    end
    if GetCursorInfo() or SpellIsTargeting() then return end

    if id == 0 then
        local bag, bagSlot = IR.FindSpace()
        if bag and not IsInventoryItemLocked(slot) then
            PickupInventoryItem(slot)
            PickupContainerItem(bag, bagSlot)
        else
            IR.Print("Not enough room to perform swap.")
        end
        return
    end

    local _, bag, bagSlot = FindItem(id)
    if not bag then return end
    if select(3, GetContainerItemInfo(bag, bagSlot)) or IsInventoryItemLocked(slot) then return end

    local _, _, equipSlot = IR.GetInfoByID(id)
    if equipSlot ~= "INVTYPE_2HWEAPON" or not GetInventoryItemLink("player", 17) then
        PickupContainerItem(bag, bagSlot)
        PickupInventoryItem(slot)
    else
        -- Two-hander going in with something in the off hand: park the off hand
        -- first, otherwise the client silently refuses the swap.
        local freeBag, freeSlot = IR.FindSpace()
        if freeBag then
            PickupInventoryItem(17)
            PickupContainerItem(freeBag, freeSlot)
            PickupInventoryItem(slot)
            PickupContainerItem(bag, bagSlot)
        else
            IR.Print("Not enough room to perform swap.")
        end
    end
end

-- ── Combat queue ─────────────────────────────────────────────────────────────

-- Feign Death reports as dead but can still swap, so it's excluded explicitly.
function IR.IsPlayerReallyDead()
    if UnitIsFeignDeath("player") then return false end
    return UnitIsDeadOrGhost("player")
end

-- Queueing the same item into the same slot twice is a cancel, matching how
-- ItemRack's Alt+click toggles a pending swap off again.
function IR.AddToCombatQueue(slot, id)
    if IR.CombatQueue[slot] == id then
        IR.CombatQueue[slot] = nil
    else
        IR.CombatQueue[slot] = id
    end
    -- IR.combatSet names the set the queued items came from, and is only
    -- meaningful while there's still something queued — cancelling the last
    -- item has to take it with it, or the set button would keep advertising a
    -- set that nothing is waiting to equip.
    if not next(IR.CombatQueue) then IR.combatSet = nil end
    IR.UpdateCombatQueue()
end

-- Drops whatever is queued for the slots `set` covers, leaving the rest of the
-- queue alone. resolveInterchangeable isn't needed — it only ever trades ids
-- between two slots the set already names — but the conditionals are, since a
-- live one can claim slots the set itself says nothing about.
function IR.ClearCombatQueueForSet(set)
    for slot in pairs(IR.ResolveConditionals(set) or {}) do
        IR.CombatQueue[slot] = nil
    end
    if not next(IR.CombatQueue) then IR.combatSet = nil end
end

function IR.ProcessCombatQueue()
    -- Inside the grace window too: leaving combat schedules this again for when
    -- that's over (see leftCombatOrDeath).
    if not IR.CombatBlocksSwaps() and next(IR.CombatQueue) then
        local db      = DB()
        local staging = db.sets["~CombatQueue"].equip
        wipe(staging)
        for slot, id in pairs(IR.CombatQueue) do
            staging[slot] = id
            IR.CombatQueue[slot] = nil
        end
        db.sets["~CombatQueue"].oldset = IR.combatSet
        -- Handed over to the staging set above, and the queue is empty now, so
        -- this stops standing for anything. Cleared before EquipSet runs, which
        -- sets it again itself if the swap ends up queued a second time.
        IR.combatSet = nil
        IR.UpdateCombatQueue()
        IR.EquipSet("~CombatQueue")
    end
end

-- ── Bank support ─────────────────────────────────────────────────────────────

function IR.GetBankedSet(setname)
    if IR.MissingItems(setname) ~= 1 or SpellIsTargeting() or GetCursorInfo() then return end
    IR.ClearLockList()
    for _, id in pairs(DB().sets[setname].equip) do
        local bag, slot = IR.FindInBank(id)
        if bag then
            local freeBag, freeSlot = IR.FindSpace()
            if not freeBag then
                IR.Print("Not enough room in bags to pull all items from '" .. setname .. "'.")
                return
            end
            PickupContainerItem(bag, slot)
            PickupContainerItem(freeBag, freeSlot)
        end
    end
end

function IR.PutBankedSet(setname)
    if SpellIsTargeting() or GetCursorInfo() then return end
    IR.ClearLockList()
    for _, id in pairs(DB().sets[setname].equip) do
        if id ~= 0 then
            local freeBag, freeSlot = IR.FindBankSpace()
            if not freeBag then
                IR.Print("Not enough room in bank to store all items from '" .. setname .. "'.")
                return
            end
            local inv, bag, slot = FindItem(id)
            if inv then
                PickupInventoryItem(inv)
            elseif bag then
                PickupContainerItem(bag, slot)
            end
            if CursorHasItem() then
                PickupContainerItem(freeBag, freeSlot)
            end
        end
    end
end

-- ── Set key bindings ─────────────────────────────────────────────────────────

-- Each bound set gets its own hidden secure button. The macro body also carries
-- explicit /equipslot lines for the weapon slots, which is the only way a set
-- can change weapons while already in combat.
local bindingRetries = 0

-- Frame names go into the binding as "CLICK <name>:LeftButton", and the client
-- splits that action string on whitespace — so a button named after a set like
-- "Tank Set" produces a binding that resolves to nothing at all. Numbering the
-- buttons instead keeps every name a single token.
local BIND_PREFIX = "DrievItemRackSetBind"

-- Slot buttons get a hidden twin rather than the binding pointing at the
-- on-screen button. A CLICK binding fires only the phase ActionButtonUseKeyDown
-- selects, so the visible button would have to follow that CVar to hear the key
-- — which would change what a MOUSE click does and make dragging a bar fire the
-- button. A hidden twin has no mouse behaviour to spoil.
local SLOT_BIND_PREFIX = "DrievItemRackSlotBind"

-- Keys handed to SetBindingClick last pass, so a set that loses its key (or is
-- deleted) can have its binding taken back off rather than left dangling.
local appliedKeys = {}

-- The binding buttons the last pass actually used, so the click phase can be
-- re-applied to exactly those.
local appliedButtons = {}

-- The phase those buttons are currently registered for, and whether a change to
-- it is still owed because combat got in the way. See ReflectBindingClickPhase.
local appliedPhase
local phasePending = false

-- Which click phase counts as the real keypress. A CLICK binding dispatches one
-- phase only — the one `ActionButtonUseKeyDown` selects, for keybinds as much as
-- mouse — so a button left on the default LeftButtonUp never hears the key when
-- that CVar is on, and the binding looks dead. Same CVar the action bars and
-- trinket buttons follow (General → Input).
local function bindingClickPhase()
    return GetCVarBool("ActionButtonUseKeyDown") and "LeftButtonDown" or "LeftButtonUp"
end

-- Called on every CVAR_UPDATE, so any addon's SetCVar lands here — bail unless
-- the phase actually moved. RegisterForClicks IS protected on these secure
-- buttons, so a CVar written mid-encounter (Particles does exactly that) would
-- otherwise blow up as ADDON_ACTION_BLOCKED. If it did flip during combat, owe
-- it until FlushBindingClickPhase runs on leaving.
function IR.ReflectBindingClickPhase()
    local phase = bindingClickPhase()
    if phase == appliedPhase then return end
    if InCombatLockdown() then
        phasePending = true
        return
    end
    phasePending = false
    appliedPhase = phase
    for _, button in ipairs(appliedButtons) do
        button:RegisterForClicks(phase)
    end
end

-- Combat-deferred half of the above, from PLAYER_REGEN_ENABLED.
function IR.FlushBindingClickPhase()
    if phasePending then IR.ReflectBindingClickPhase() end
end

local function anythingBound()
    for setname, set in pairs(DB().sets) do
        if set.key and not string.match(setname, "^~") then return true end
    end
    return next(IR.SlotKeys()) ~= nil
end

-- Is this binding action one of ours? Both kinds of hidden button count: a key
-- we applied and no longer want is only ours to take back if it still points at
-- something we own.
local function isOurBinding(action)
    return action ~= nil and action ~= ""
        and (string.find(action, BIND_PREFIX, 1, true) ~= nil
          or string.find(action, SLOT_BIND_PREFIX, 1, true) ~= nil)
end

-- The binding action a slot button's key hangs off. Public because the hotkey
-- text on the button itself reads back from it.
function IR.SlotBindingAction(id)
    return "CLICK " .. SLOT_BIND_PREFIX .. id .. ":LeftButton"
end

function IR.GetSlotBindingKey(id)
    return (GetBindingKey(IR.SlotBindingAction(id)))
end

-- Has this key been given to something that isn't ours? A binding is the
-- client's to hand out: rebind one of our keys in Blizzard's key bindings window
-- (or an action bar's binding mode) and the client drops our CLICK binding there
-- and then. Nothing tells us, so the key sits on in our saved data and the next
-- pass below takes it straight back — quietly mid-session, and unmissably on the
-- reload that re-applies everything.
--
-- Base bindings only, deliberately: GetBindingAction without checkOverride
-- ignores override bindings, which borrow a key for a vehicle or a possess bar
-- and give it back. Those are no reason to give up a claim.
local function keyTakenFromUs(key)
    local action = GetBindingAction(key)
    return action ~= nil and action ~= "" and not isOurBinding(action)
end

-- Drops our claim on every key that now answers to someone else, so the pass
-- below stops re-asserting it and the rebind survives a reload.
--
-- `claiming` is the key the user is binding on *this* call, and it is exempt:
-- it legitimately still points at whatever it's being taken from, because they
-- were asked and said yes.
local function releaseTakenKeys(claiming)
    local lost = {}

    for setname, set in pairs(DB().sets) do
        if set.key and set.key ~= claiming and not string.match(setname, "^~")
            and keyTakenFromUs(set.key) then
            lost[#lost + 1] = { key = set.key, what = "the set \"" .. setname .. "\"" }
            set.key = nil
        end
    end

    local slotKeys = IR.SlotKeys()
    for id, key in pairs(slotKeys) do
        if key ~= claiming and keyTakenFromUs(key) then
            lost[#lost + 1] = { key = key, what = IR.SlotButtonLabel(id) }
            slotKeys[id] = nil
        end
    end

    -- Said out loud, once: the binding disappearing is the user's own doing, but
    -- nothing else on screen would explain where it went.
    for _, item in ipairs(lost) do
        local _, desc = IR.DescribeBoundKey(item.key)
        IR.Print(GetBindingText(item.key, nil, false) .. " is bound to "
            .. (desc or "something else") .. " now, so " .. item.what
            .. " has given it up.")
    end

    return #lost > 0
end

-- Takes `key` off whatever else of ours already holds it, ahead of the caller
-- storing it on something new. Two owners for one key would have the apply pass
-- bind it twice and leave whichever ran last holding it — which set or button
-- that turns out to be is down to table order, so the losing one would keep
-- showing a hotkey it no longer answers to.
function IR.ReleaseKeyElsewhere(key)
    if not key then return end
    for setname, set in pairs(DB().sets) do
        if set.key == key and not string.match(setname, "^~") then set.key = nil end
    end
    local slotKeys = IR.SlotKeys()
    for id, held in pairs(slotKeys) do
        if held == key then slotKeys[id] = nil end
    end
end

-- Applies every key binding Item Rack owns — the sets and the slot buttons
-- alike. One pass for both because they share the stale-key bookkeeping below
-- and, more to the point, SaveBindings: two passes would rewrite the player's
-- binding file twice for one change.
function IR.SetSetBindings(claiming)
    if InCombatLockdown() then return end
    -- SaveBindings() rewrites the player's binding file, so don't touch it until the
    -- user has bound something (or we have a stale binding to clear). A disabled
    -- module wants nothing bound, so only the stale half applies — otherwise every
    -- call while off would rewrite the file to no effect.
    local enabled = IR.IsEnabled()
    if not next(appliedKeys) and not (enabled and anythingBound()) then return end

    local bindingSet = GetCurrentBindingSet()
    -- Classic doesn't ship Enum.BindingSet, so validate the value itself rather
    -- than looking it up in an enum that may not exist. A nil/0 result means the
    -- binding data isn't loaded yet and SetBindingClick would silently no-op.
    if type(bindingSet) ~= "number" or bindingSet < 1 then
        if bindingRetries > 3 then return end
        bindingRetries = bindingRetries + 1
        C_Timer.After(5, function() IR.SetSetBindings(claiming) end)
        return
    end

    -- Only past the check above, where the binding data is known to be loaded: an
    -- unloaded binding set answers "" for every key, which reads as free rather
    -- than taken, so at worst nothing is released — never the other way round.
    local released = releaseTakenKeys(claiming)

    local stale = appliedKeys
    appliedKeys = {}
    wipe(appliedButtons)
    -- This pass registers every set button for the current phase itself, so
    -- nothing is owed afterwards whatever a CVar flip left pending.
    appliedPhase = bindingClickPhase()
    phasePending = false

    -- A disabled module applies nothing, dropping every key it owned into `stale`
    -- and unbinding it — otherwise the slot bindings keep working (secure
    -- `type=item` clicks, so no Lua hook can refuse them) and the module isn't
    -- really off. Re-enabling runs IR.Refresh, which comes back here and rebinds.
    local sets     = enabled and DB().sets or {}
    local slotKeys = enabled and IR.SlotKeys() or {}

    local index = 0
    for setname, set in pairs(sets) do
        if set.key and not string.match(setname, "^~") then
            index = index + 1
            local buttonName = BIND_PREFIX .. index
            local button = _G[buttonName]
                or CreateFrame("Button", buttonName, nil, "SecureActionButtonTemplate")
            button:RegisterForClicks(appliedPhase)
            button:SetAttribute("type", "macro")

            -- /run rather than /deir equip so the binding honours the
            -- "toggle sets on equip" setting. %q escapes any quotes in the name.
            local macrotext = "/run DrievEssentials.ItemRack.RunSetBinding("
                .. string.format("%q", setname) .. ")\n"
            for slot = 16, 18 do
                if set.equip and set.equip[slot] then
                    local name = GetItemInfo(IR.IRStringToItemString(set.equip[slot]))
                    if name then
                        macrotext = macrotext .. "/equipslot [combat]" .. slot .. " " .. name .. "\n"
                    end
                end
            end
            button:SetAttribute("macrotext", macrotext)
            SetBindingClick(set.key, buttonName)
            appliedButtons[#appliedButtons + 1] = button
            appliedKeys[set.key] = true
            stale[set.key] = nil
        end
    end

    -- Slot buttons. Their twins are named after the slot rather than counted,
    -- since unlike sets a slot id never moves.
    for id, key in pairs(slotKeys) do
        local buttonName = SLOT_BIND_PREFIX .. id
        local button = _G[buttonName]
            or CreateFrame("Button", buttonName, nil, "SecureActionButtonTemplate")
        -- Both phases, the way LibActionButton registers its own. The binding then works
        -- whichever phase ActionButtonUseKeyDown sends (so twins never need
        -- re-registering when it flips), and where the client sends both, the release
        -- half tells the visible button the key was let go.
        button:RegisterForClicks("LeftButtonDown", "LeftButtonUp")
        -- The action itself must only ever happen once. A release click is
        -- looked up under `typerelease` rather than `type`, so pointing that at
        -- something the secure code doesn't recognise makes the release half
        -- inert — it exists purely for the visual above.
        button:SetAttribute("typerelease", "none")
        if id == IR.SET_BUTTON then
            -- Not a slot at all: the set button equips whatever set is current,
            -- and which one that is changes as you play.
            button:SetAttribute("type", "macro")
            button:SetAttribute("macrotext", "/run DrievEssentials.ItemRack.RunSetButtonBinding()")
        else
            button:SetAttribute("type", "item")
            button:SetAttribute("slot", id)
        end
        -- The visible button hears nothing about a key press landing on its
        -- twin, so tell it to show the same pushed state a mouse click gives.
        button:SetScript("PostClick", function(_, _, down)
            if IR.SlotButtonClicked then IR.SlotButtonClicked(id, down) end
        end)
        SetBindingClick(key, buttonName)
        -- Deliberately NOT added to appliedButtons: that list exists so the set
        -- binding buttons can follow ActionButtonUseKeyDown, and re-registering
        -- these for one phase is exactly what must not happen to them.
        appliedKeys[key] = true
        stale[key] = nil
    end

    -- Whatever we bound before and no longer want, but only if it's still
    -- pointing at one of our own buttons — the user may have rebound it since.
    for key in pairs(stale) do
        if isOurBinding(GetBindingAction(key)) then
            SetBinding(key, nil)
        end
    end

    SaveBindings(bindingSet)
    bindingRetries = 0

    -- A key let go of leaves hotkey text on a button naming a key that button no
    -- longer answers to. The set editor's key column is left alone on purpose —
    -- it re-reads on open, and refreshing it here would reload the working copy
    -- out from under whatever the user is part way through editing.
    if released and IR.UpdateHotKeys then IR.UpdateHotKeys() end
end

function IR.RunSetBinding(setname)
    if getData().equipToggle then
        IR.ToggleSet(setname)
    else
        IR.EquipSet(setname)
    end
end

-- What the set button's own key binding does: the same as left-clicking it.
function IR.RunSetButtonBinding()
    local setname = DB().currentSet
    if not setname or not DB().sets[setname] then
        IR.Print("No set is current, so there's nothing for that key to equip.")
        return
    end
    IR.RunSetBinding(setname)
end

-- Binds `key` to a slot button, or clears it with a nil key. Returns false (and
-- says why) rather than silently doing nothing when the client won't take it.
function IR.SetSlotBinding(id, key)
    if InCombatLockdown() then
        IR.Print("Key bindings can't be changed in combat.")
        return false
    end
    IR.ReleaseKeyElsewhere(key)
    IR.SlotKeys()[id] = key
    -- Named as the key being claimed, so the release pass doesn't read it as one
    -- the user has just given away — it still points at whatever they agreed to
    -- take it from until the apply below moves it.
    IR.SetSetBindings(key)
    if IR.UpdateHotKeys then IR.UpdateHotKeys() end
    return true
end

-- ── Keys ─────────────────────────────────────────────────────────────────────

-- Modifier keys arrive as key events of their own. Every place that reads a
-- keypress treats them as "still waiting", so Shift+F1 is captured as one chord
-- rather than as bare Shift.
local MODIFIER_KEYS = {
    LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true,
    LALT = true, RALT = true, UNKNOWN = true,
}

function IR.IsModifierKey(key)
    return MODIFIER_KEYS[key] and true or false
end

-- A raw key plus the modifiers currently held, in the order the client itself
-- writes them (ALT-CTRL-SHIFT-KEY). One definition, because the key that gets
-- stored when binding and the key that gets matched when pressed have to agree
-- exactly or a binding silently never lights its button up.
function IR.ChordFromKey(key)
    if IsShiftKeyDown()   then key = "SHIFT-" .. key end
    if IsControlKeyDown() then key = "CTRL-"  .. key end
    if IsAltKeyDown()     then key = "ALT-"   .. key end
    return key
end

-- ── Binding conflicts ────────────────────────────────────────────────────────

-- What `key` is currently bound to: the raw binding action, plus a description
-- fit to show someone. Ours are described in the addon's own terms — the
-- action string for a set is a numbered hidden button nobody would recognise —
-- and everything else falls back to the client's binding names.
function IR.DescribeBoundKey(key)
    if not key or key == "" then return nil end
    local action = GetBindingAction(key)
    if not action or action == "" then return nil end

    local id = tonumber(string.match(action, "^CLICK " .. SLOT_BIND_PREFIX .. "(%d+):"))
    if id then return action, IR.SlotButtonLabel(id) end

    if string.find(action, BIND_PREFIX, 1, true) then
        -- Which set owns it is answered by the key, not by the button index: the
        -- hidden set buttons are renumbered on every rebuild.
        for setname, set in pairs(DB().sets) do
            if set.key == key and not string.match(setname, "^~") then
                return action, "the set \"" .. setname .. "\""
            end
        end
        return action, "another Item Rack set"
    end

    return action, _G["BINDING_NAME_" .. action] or action
end

-- Applies a binding, asking first if the key already belongs to something else
-- and naming what that is. `what` describes the thing being bound and `own` is
-- the binding action that thing already answers to, so re-pressing the key it
-- already has isn't reported as a clash with itself.
function IR.ConfirmBinding(key, what, own, apply, cancel)
    local action, desc = IR.DescribeBoundKey(key)
    if not action or action == own then
        apply()
        return
    end

    local showConfirmPopup = addon.UI and addon.UI.widgets and addon.UI.widgets.showConfirmPopup
    if not showConfirmPopup then apply() return end

    showConfirmPopup({
        title       = "Key Already Bound",
        message     = GetBindingText(key, nil, false) .. " is bound to " .. desc
                    .. ".\n\nBind it to " .. what .. " instead?",
        confirmText = "Rebind",
        onConfirm   = apply,
        onCancel    = cancel,
    })
end
