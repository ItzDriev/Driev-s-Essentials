-- Item Rack module: the bank set picker. Opening the bank docks a panel beside
-- it listing every set; tick the ones to carry and "Swap Sets" pulls their gear
-- out of the bank and puts the gear only the other sets use into it. Loadouts
-- (ItemRackLoadouts.lua) sit above the sets: picking one ticks its sets and
-- adds its single items to the swap.
--
-- Only gear some set or loadout names ever moves, and never anything worn: this
-- sorts set gear between bags and bank, it isn't a general bag tidier.
local addon = _G.DrievEssentials
if not addon then return end

local IR = addon.ItemRack
if not IR then return end

local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

local applyBackdrop = W.applyBackdrop
local flatButton    = W.flatButton
local boxedClose    = W.boxedClose

local GetContainerNumSlots = C_Container.GetContainerNumSlots
local GetContainerItemLink = C_Container.GetContainerItemLink
local GetContainerItemInfo = IR.GetContainerItemInfo

local DB             = IR.DB
local getData        = IR.GetData
local GetID          = IR.GetID
local SameID         = IR.SameID
local UpdateIRString = IR.UpdateIRString
local GetIRString    = IR.GetIRString
local ValidBag       = IR.ValidBag

-- ── Layout ───────────────────────────────────────────────────────────────────
local PANEL_W  = 230
local PAD      = 8
local HEADER_H = 28
local INTRO_H  = 28   -- the two-line instruction under the title
local ROW_H    = 22
local LABEL_H  = 16   -- "Loadouts" / "Sets" captions, shown once a loadout exists
local MAX_ROWS = 12
local FOOTER_H = 196   -- grows 20px per extra row of ignore boxes

-- ── Swap pacing ──────────────────────────────────────────────────────────────
-- A swap runs in passes: hand the client a batch of moves, wait for every lock
-- to settle, re-read the bags and go again until nothing is left to move. Each
-- pass plans from scratch, so a move the client dropped is simply retried.
local TICK           = 0.15  -- how often a running swap checks in
local SETTLE         = 0.3   -- minimum gap after a batch before the next one
local MOVES_PER_PASS = 12
local LOCK_PATIENCE  = 3     -- a lock older than this stops holding a pass up
local MAX_PASSES     = 40
local EQUIP_TIMEOUT  = 8     -- give up waiting on the equip after this long

local BLUE  = "ff4c80ff"
local RED   = "ffff3333"
local GREEN = "ff4cd94c"

-- ── Selection (per character, like the sets themselves) ──────────────────────
local function selection()
    local db = DB()
    db.bankSets = db.bankSets or {}
    return db.bankSets
end

-- ── What the ticked sets need ────────────────────────────────────────────────

-- Slots the panel can be told to leave alone. An ignored slot's items are
-- neither pulled from the bank nor put into it, worn or not — they stay wherever
-- they are. Order is the panel's grid order.
-- A loadout's single items aren't set gear: they move whatever is ticked here.
local LOADOUT_NOTE = " A loadout's own items still move."
local IGNORE_OPTIONS = {
    { key = "bankIgnoreWeapons", label = "Weapons", slots = { 16, 17 },
      desc = "Leave main and off hand weapons where they are." .. LOADOUT_NOTE },
    { key = "bankIgnoreRanged",  label = "Ranged",  slots = { 18 },
      desc = "Never move ranged slot items (bows, guns, wands, relics)." .. LOADOUT_NOTE },
    { key = "bankIgnoreTrinkets", label = "Trinkets", slots = { 13, 14 },
      desc = "Leave both trinkets where they are." .. LOADOUT_NOTE },
    { key = "bankIgnoreShirt",   label = "Shirt",   slots = { 4 },
      desc = "Leave shirts where they are." .. LOADOUT_NOTE },
    { key = "bankIgnoreTabard",  label = "Tabard",  slots = { 19 },
      desc = "Leave tabards where they are." .. LOADOUT_NOTE },
}

-- [slot] = true for every slot currently ticked to be ignored.
local function ignoredSlots()
    local d, skip = getData(), {}
    for _, opt in ipairs(IGNORE_OPTIONS) do
        if d[opt.key] then
            for _, slot in ipairs(opt.slots) do skip[slot] = true end
        end
    end
    return skip
end

-- Merges one equip list's item counts into `into`, keeping the larger count per
-- item: two sets each wearing the same ring need one copy, a set wearing two
-- copies of it needs both. Slots in `skip` don't count.
local function tally(equip, into, skip)
    local counts = {}
    for slot, id in pairs(equip) do
        if id and id ~= 0 and not skip[slot] then
            id = UpdateIRString(id)
            counts[id] = (counts[id] or 0) + 1
        end
    end
    for id, n in pairs(counts) do
        if n > (into[id] or 0) then into[id] = n end
    end
end

-- Every item a set can call for: its own list, and that list as each of its
-- conditionals rewrites it — a set that swaps weapons for a sharpening stone
-- needs both pairs in the bags to be able to.
local function setNeeds(set, into, skip)
    local equip = set.equip or {}
    tally(equip, into, skip)
    if type(set.conditionals) == "table" then
        for _, overrides in pairs(set.conditionals) do
            if type(overrides) == "table" and next(overrides) then
                local merged = {}
                for slot, id in pairs(equip) do merged[slot] = id end
                for slot, id in pairs(overrides) do merged[slot] = id end
                tally(merged, into, skip)
            end
        end
    end
    return into
end

-- Free container slots and occupied ones, read fresh. Bags that can't hold gear
-- (quivers, soul bags, herb bags) are skipped on both sides.
local function scanContainer(bag, where, locs, free)
    if not ValidBag(bag) then return end
    for slot = 1, (GetContainerNumSlots(bag) or 0) do
        if GetContainerItemLink(bag, slot) then
            locs[#locs + 1] = { bag = bag, slot = slot, id = GetID(bag, slot), where = where }
        else
            free[#free + 1] = { bag = bag, slot = slot }
        end
    end
end

-- The whole job as it stands right now: which bank items go to the bags
-- (withdraw), which bag items go to the bank (deposit), where there's room on
-- each side, and how many wanted items aren't anywhere at all.
local function buildPlan()
    local db   = DB()
    local sel  = selection()
    -- An item only an ignored slot uses is then nobody's set gear, so it's
    -- neither wanted nor put away.
    local skip = ignoredSlots()

    local need = {}
    for name in pairs(sel) do
        local set = db.sets[name]
        if set then setNeeds(set, need, skip) end
    end
    -- The picked loadout's single items, by base item ("19019"): any copy will
    -- do, and one a ticked set already names needs no second copy. Ignored
    -- slots don't apply; picking an item is asking for it.
    local loadout = IR.ActiveBankLoadout and IR.ActiveBankLoadout()
    if loadout then
        for _, itemID in ipairs(IR.LoadoutItemIDs(loadout)) do
            local base, covered = tostring(itemID), false
            for id in pairs(need) do
                if GetIRString(id, true) == base then covered = true; break end
            end
            if not covered then need[base] = 1 end
        end
    end

    -- What's allowed to be put away: anything any set names, by exact copy or by
    -- base item (a spare copy of a set's weapon is set gear too).
    local anyExact, anyBase = {}, {}
    for name, set in pairs(db.sets) do
        if not string.match(name, "^~") then
            for id in pairs(setNeeds(set, {}, skip)) do
                anyExact[id] = true
                anyBase[GetIRString(id, true)] = true
            end
        end
    end
    -- Every loadout's items count too, so picking one banks the others'.
    if IR.GetLoadoutNames then
        for _, name in ipairs(IR.GetLoadoutNames()) do
            for _, itemID in ipairs(IR.LoadoutItemIDs(IR.GetLoadout(name))) do
                anyBase[tostring(itemID)] = true
            end
        end
    end

    -- Worn first, then bags, then bank: claims below run in this order, so a
    -- copy already on you always wins over one sitting in the bank.
    local locs, freeBags, freeBank = {}, {}, {}
    for inv = 0, 19 do
        local id = GetID(inv)
        if id ~= 0 then locs[#locs + 1] = { inv = inv, id = id, where = "worn" } end
    end
    for bag = 0, 4 do scanContainer(bag, "bags", locs, freeBags) end
    for _, bag in ipairs(IR.BankSlots) do scanContainer(bag, "bank", locs, freeBank) end

    -- Exact copies first across everything, then base-item matches for whatever
    -- is still short — the same preference the swap engine's FindItem has, and
    -- it keeps a loose match from taking an exact copy another item needs.
    local left = {}
    for id, n in pairs(need) do left[id] = n end
    for _, loc in ipairs(locs) do
        local n = left[loc.id]
        if n and n > 0 then
            loc.claimed = true
            left[loc.id] = n - 1
        end
    end
    local missing = 0
    for id, n in pairs(left) do
        for _, loc in ipairs(locs) do
            if n <= 0 then break end
            if not loc.claimed and SameID(loc.id, id) then
                loc.claimed = true
                n = n - 1
            end
        end
        left[id] = n
        missing = missing + n
    end

    -- Worn gear only moves with the panel's "equipped gear too" box ticked, and
    -- never in combat, where the game won't take most of it off. The ammo slot
    -- (0) is a stack, not gear, so it always stays.
    local bankWorn = getData().bankWornGear and not UnitAffectingCombat("player")

    local withdraw, deposit, depositWorn = {}, {}, {}
    for _, loc in ipairs(locs) do
        local setGear = anyExact[loc.id] or anyBase[GetIRString(loc.id, true)]
        if loc.where == "bank" and loc.claimed then
            withdraw[#withdraw + 1] = loc
        elseif loc.where == "bags" and not loc.claimed and setGear then
            deposit[#deposit + 1] = loc
        elseif loc.where == "worn" and bankWorn and not loc.claimed and setGear
            and loc.inv ~= 0 and not skip[loc.inv] then
            depositWorn[#depositWorn + 1] = loc
        end
    end

    return {
        withdraw = withdraw, deposit = deposit, depositWorn = depositWorn,
        freeBags = freeBags, freeBank = freeBank,
        missing  = missing,
    }
end

-- Whether a set counts as worn for the equip step. With slots ignored, those
-- slots don't count: a set whose weapons were left in the bank on purpose is
-- still "on" once everything else is. Rings may sit on either finger.
-- `extraSkip` ([slot] = anything) leaves out more: the slots a loadout puts its
-- own items in, or the set would never read as worn once they're on.
local function setWorn(name, extraSkip)
    local skip = ignoredSlots()
    for slot in pairs(extraSkip or {}) do skip[slot] = true end
    if not next(skip) then return IR.IsSetEquipped(name) end
    local set = DB().sets[name]
    if not set then return false end
    for slot, id in pairs(IR.ResolveConditionals(set) or set.equip or {}) do
        if not skip[slot] then
            local other = (slot == 11 and 12) or (slot == 12 and 11)
            if not (SameID(GetID(slot), id) or (other and SameID(GetID(other), id))) then
                return false
            end
        end
    end
    return true
end

-- The set a swap finishes by equipping: the first ticked one, top to bottom in
-- the list's own order. Nil when nothing is ticked.
local function topTickedSet()
    local sel = selection()
    for _, name in ipairs(IR.GetOrderedSetNames()) do
        if sel[name] then return name end
    end
end

-- The picked loadout's slotted items as an equip list ({ [13] = "19019" }), or
-- nil when it has none to put on.
local function loadoutEquip()
    local lo = IR.ActiveBankLoadout and IR.ActiveBankLoadout()
    if not lo then return nil end
    local equip
    for slot, itemID in pairs(IR.LoadoutEquipSlots(lo)) do
        equip = equip or {}
        equip[slot] = tostring(itemID)
    end
    return equip
end

-- Whether they're on. A ring may sit on either finger: the engine keeps one
-- already worn on the other rather than swapping it across.
local function loadoutWorn(equip)
    for slot, id in pairs(equip) do
        local other = (slot == 11 and 12) or (slot == 12 and 11)
        if not (SameID(GetID(slot), id) or (other and SameID(GetID(other), id))) then
            return false
        end
    end
    return true
end

-- Hands the items to the set swap engine through an internal staging set, the
-- way ~Unequip works: it finds them, swaps them in, and once done puts the set
-- button back on whichever set was current.
local LOADOUT_SET = "~Loadout"
local function equipLoadout(equip)
    local db = DB()
    local staging = db.sets[LOADOUT_SET] or {}
    db.sets[LOADOUT_SET] = staging
    staging.equip  = equip
    staging.oldset = db.currentSet
    IR.EquipSet(LOADOUT_SET)
end

-- ── Running a swap ───────────────────────────────────────────────────────────

local panel        -- built on first open
local refresh      -- forward: redraws the panel
local runner       -- the swap in progress, or nil
local ticker

local function anyLocked()
    for bag = 0, 4 do
        for slot = 1, (GetContainerNumSlots(bag) or 0) do
            if select(3, GetContainerItemInfo(bag, slot)) then return true end
        end
    end
    for _, bag in ipairs(IR.BankSlots) do
        for slot = 1, (GetContainerNumSlots(bag) or 0) do
            if select(3, GetContainerItemInfo(bag, slot)) then return true end
        end
    end
    for inv = 1, 19 do
        if IsInventoryItemLocked(inv) then return true end
    end
    return false
end

local function stopRun(msg)
    if ticker then ticker:Cancel(); ticker = nil end
    runner = nil
    if msg then IR.Print(msg) end
    if refresh then refresh() end
end

-- One batch of moves. A bank item dropped onto a bag item makes the two trade
-- places in a single move, so pairs go first; whatever's left over needs a free
-- slot on the far side. Worn gear always goes to an EMPTY bank slot: dropped on
-- a bank item that fits the same slot, the game would equip that item instead.
-- Returns how many went to the bags and to the bank.
local function issueMoves(plan)
    local w, d, worn = plan.withdraw, plan.deposit, plan.depositWorn
    local toBags, toBank, moves = 0, 0, 0
    while moves < MOVES_PER_PASS do
        -- A refused drop can leave something held; MoveItem would then flag the
        -- swap engine's abort, which isn't ours to touch.
        if CursorHasItem() or SpellIsTargeting() then break end
        local from, to, kind
        if #w > 0 and #d > 0 then
            from, to, kind = table.remove(w, 1), table.remove(d, 1), "pair"
        elseif #d > 0 and #plan.freeBank > 0 then
            from, to, kind = table.remove(d, 1), table.remove(plan.freeBank, 1), "bank"
        elseif #w > 0 and #plan.freeBags > 0 then
            from, to, kind = table.remove(w, 1), table.remove(plan.freeBags, 1), "bags"
        elseif #worn > 0 and #plan.freeBank > 0 then
            from, to, kind = table.remove(worn, 1), table.remove(plan.freeBank, 1), "bank"
        else
            break
        end
        moves = moves + 1
        -- A worn item is an equipment slot: MoveItem takes that as bag = slot,
        -- with no container slot.
        if IR.MoveItem(from.inv or from.bag, from.slot, to.bag, to.slot) then
            if kind == "pair" then
                toBags, toBank = toBags + 1, toBank + 1
            elseif kind == "bank" then
                toBank = toBank + 1
            else
                toBags = toBags + 1
            end
        end
    end
    -- Never leave anything we picked up on the cursor: putting it down here
    -- returns it to the slot it came from.
    if CursorHasItem() then ClearCursor() end
    return toBags, toBank
end

local function plural(n, word)
    return n .. " " .. word .. (n == 1 and "" or "s")
end

local function finishMessage()
    local msg = "Bank swap done: " .. plural(runner.toBags, "item") .. " to your bags, "
        .. runner.toBank .. " to the bank."
    if runner.equipped and runner.itemsEquipped then
        msg = msg .. " Equipped |cffffffff" .. runner.equipped .. "|r and the loadout's items."
    elseif runner.equipped then
        msg = msg .. " Equipped |cffffffff" .. runner.equipped .. "|r."
    elseif runner.itemsEquipped then
        msg = msg .. " Equipped the loadout's items."
    end
    if runner.missing > 0 then
        msg = msg .. " |c" .. RED .. plural(runner.missing, "item") .. " couldn't be found.|r"
    end
    return msg
end

local function tick()
    if not runner then return end
    if not IR.BankOpen then
        stopRun("The bank closed before the swap finished.")
        return
    end
    local now = GetTime()

    -- Equip phase: the set swap engine is doing the work; wait for it to settle,
    -- then fall through to one more round of moves, which banks whatever the
    -- equip displaced into the bags.
    if runner.equipStart then
        local engineBusy = IR.setSwapping or #IR.SetsWaiting > 0 or not IR.ReadyForNextSwap()
        local done = runner.equipDone() and not engineBusy
        if not done and now - runner.equipStart < EQUIP_TIMEOUT then return end
        runner.equipStart = nil
        runner.lastBatch = now
        return
    end

    if now - runner.lastBatch < SETTLE then return end
    if anyLocked() and now - runner.lastBatch < LOCK_PATIENCE then return end
    if CursorHasItem() or SpellIsTargeting() then
        -- The player is holding something; wait for them rather than fight it.
        if now - runner.lastBatch > 10 then
            stopRun("Swap stopped: something is on the cursor.")
        end
        return
    end

    local plan = buildPlan()
    runner.missing = plan.missing
    local wanted, unwanted, worn = #plan.withdraw, #plan.deposit, #plan.depositWorn
    if wanted == 0 and unwanted == 0 and worn == 0 then
        -- Everything's where it belongs: put the top ticked set on, once...
        if not runner.setDone then
            runner.setDone = true
            local top = topTickedSet()
            local covered = loadoutEquip()
            if top and not setWorn(top, covered) then
                runner.equipped    = top
                runner.equipLabel  = top
                runner.equipDone   = function() return setWorn(top, covered) end
                runner.equipStart  = now
                IR.EquipSet(top)
                if refresh then refresh() end
                return
            end
        end
        -- ...then the loadout's slotted items, once, over whatever the set wore
        -- there. Each phase ends in another round of moves, which banks what it
        -- displaced.
        if not runner.itemsDone then
            runner.itemsDone = true
            local equip = loadoutEquip()
            if equip and not loadoutWorn(equip) then
                runner.itemsEquipped = true
                runner.equipLabel = "the loadout's items"
                runner.equipDone  = function() return loadoutWorn(equip) end
                runner.equipStart = now
                equipLoadout(equip)
                if refresh then refresh() end
                return
            end
        end
        stopRun(finishMessage())
        return
    end

    runner.passes = runner.passes + 1
    if runner.passes > MAX_PASSES then
        stopRun("Swap stopped: items kept refusing to move. Try again in a moment.")
        return
    end

    local roomInBags, roomInBank = #plan.freeBags, #plan.freeBank
    local toBags, toBank = issueMoves(plan)
    runner.toBags = runner.toBags + toBags
    runner.toBank = runner.toBank + toBank
    runner.lastBatch = GetTime()

    if toBags + toBank == 0 then
        if wanted > unwanted and roomInBags == 0 then
            stopRun("Not enough room in your bags: " .. plural(wanted - unwanted, "item")
                .. " left in the bank.")
        elseif (unwanted > wanted or worn > 0) and roomInBank == 0 then
            stopRun("Not enough room in the bank: "
                .. plural(math.max(0, unwanted - wanted) + worn, "item") .. " not banked.")
        else
            stopRun("Swap stopped: some items are locked. Try again in a moment.")
        end
    end
end

function IR.SwapBankSets()
    if runner or not IR.BankOpen then return end
    if CursorHasItem() or SpellIsTargeting() then
        IR.Print("Put down what's on the cursor first.")
        return
    end
    runner = { passes = 0, toBags = 0, toBank = 0, missing = 0, lastBatch = 0 }
    ticker = C_Timer.NewTicker(TICK, tick)
    tick()
    if refresh then refresh() end
end

-- ── Docking beside the bank ──────────────────────────────────────────────────
-- Every bag addon draws its own bank window, and none of them agree on a name:
-- Baganator's is "Baganator_SingleViewBankViewFrame<skin>" (or CategoryView),
-- Bagnon and Combuctor build theirs from a "Bank" class ("BagnonBank1"), ElvUI
-- has "ElvUI_BankContainerFrame", and the default UI "BankFrame". What they do
-- share is the word "bank" in a global name, so every named frame with "bank"
-- in it is a candidate, and the biggest one on screen is the bank window — the
-- item grids and bag bars inside it carry the same word but are smaller.
-- ArkInventory is the odd one out and is listed by hand.
local EXTRA_BANK_FRAMES = { "ARKINV_Frame3" }
local BANK_PATTERN      = "[Bb][Aa][Nn][Kk]"
local MIN_BANK_SIZE     = 150   -- px; anything smaller is a button or a bar
local DOCK_GAP          = 4
local WATCH_EVERY       = 0.25  -- how often an open panel checks its anchor

local candidates        -- cached frames, from one scan of _G
local scansThisVisit = 0

-- Forbidden frames error on any other method call, so they're ruled out first.
local function isWidget(f)
    return type(f) == "table" and type(rawget(f, 0)) == "userdata"
        and type(f.IsObjectType) == "function"
        and not (f.IsForbidden and f:IsForbidden())
        and f:IsObjectType("Frame")
end

-- One pass over the global table. A few milliseconds, so it runs at most twice
-- per bank visit, and only when nothing already known is on screen.
local function scanGlobals()
    local found = {}
    for name, f in pairs(_G) do
        if type(name) == "string" and string.find(name, BANK_PATTERN)
            and name ~= "DrievItemRackBankFrame" and isWidget(f) then
            found[#found + 1] = f
        end
    end
    for _, name in ipairs(EXTRA_BANK_FRAMES) do
        if isWidget(_G[name]) then found[#found + 1] = _G[name] end
    end
    candidates = found
end

-- On-screen size in real pixels, or nil if the frame isn't usable as an anchor.
local function measure(f)
    if f == panel or not f:IsVisible() or f:GetEffectiveAlpha() < 0.05 then return end
    local w, h = f:GetWidth(), f:GetHeight()
    if not (w and h and f:GetLeft() and f:GetTop()) then return end
    local scale = f:GetEffectiveScale()
    w, h = w * scale, h * scale
    local screenW = UIParent:GetWidth() * UIParent:GetEffectiveScale()
    if w < MIN_BANK_SIZE or h < MIN_BANK_SIZE or w > screenW * 0.9 then return end
    return w * h
end

-- A frame anchored into a restricted region refuses geometry queries with an
-- error; such a frame is simply never a candidate.
local function shownArea(f)
    local ok, area = pcall(measure, f)
    return ok and area or nil
end

local function bestCandidate()
    local best, bestArea
    for _, f in ipairs(candidates or {}) do
        local area = shownArea(f)
        if area and (not bestArea or area > bestArea) then best, bestArea = f, area end
    end
    return best
end

local function findBankFrame(allowScan)
    local f = bestCandidate()
    if f or not allowScan or scansThisVisit >= 2 then return f end
    scansThisVisit = scansThisVisit + 1
    scanGlobals()
    return bestCandidate()
end

local dockedTo, dockedSide   -- what the panel is anchored to right now

-- Right of the bank window, or left of it when there's no room on the right.
local function sideFor(bank)
    local right   = bank:GetRight() * bank:GetEffectiveScale()
    local screenR = UIParent:GetRight() * UIParent:GetEffectiveScale()
    local need    = (PANEL_W + DOCK_GAP) * panel:GetEffectiveScale()
    return (right + need > screenR) and "LEFT" or "RIGHT"
end

-- Returns true once the panel sits somewhere deliberate: where the player
-- dragged it, or against a bank window.
local function place(allowScan)
    local pos = getData().bankPanelPos
    if type(pos) == "table" and pos[1] and pos[2] then
        panel:ClearAllPoints()
        panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2])
        dockedTo, dockedSide = nil, nil
        return true
    end
    local bank = findBankFrame(allowScan)
    if bank then
        local side = sideFor(bank)
        if bank ~= dockedTo or side ~= dockedSide then
            panel:ClearAllPoints()
            if side == "RIGHT" then
                panel:SetPoint("TOPLEFT", bank, "TOPRIGHT", DOCK_GAP, 0)
            else
                panel:SetPoint("TOPRIGHT", bank, "TOPLEFT", -DOCK_GAP, 0)
            end
            dockedTo, dockedSide = bank, side
        end
        return true
    end
    if dockedTo ~= false then
        panel:ClearAllPoints()
        panel:SetPoint("TOPLEFT", UIParent, "CENTER", 40, 200)
        dockedTo, dockedSide = false, nil
    end
    return false
end

-- While the panel is up it keeps checking its anchor: a bag addon's bank window
-- can turn up a moment after the bank opens, Baganator swaps between two frames
-- when its view type changes, and a window dragged to the screen's edge needs
-- the panel on its other side. A cheap look over the cached candidates; the
-- full _G scan only happens when none of them is on screen.
local watchTicker
local function stopWatching()
    if watchTicker then watchTicker:Cancel(); watchTicker = nil end
end

local function startWatching()
    stopWatching()
    scansThisVisit = 0
    dockedTo, dockedSide = nil, nil
    local started = GetTime()
    place(true)
    watchTicker = C_Timer.NewTicker(WATCH_EVERY, function()
        if not (panel and panel:IsShown()) then stopWatching(); return end
        if panel.dragging then return end
        -- The second scan is held back a second, for bag addons that build
        -- their bank window lazily on first open.
        place(GetTime() - started > 1)
    end)
end

-- ── Panel ────────────────────────────────────────────────────────────────────
local rows, loRows = {}, {}
local scroll, child, track, thumb, summary, swapBtn, emptyText, wornCheck
local loLabel, setsLabel
local ignoreChecks = {}

local function paintRowBorder(row)
    UI.tintBorder(row.box, (row.selected or row.hovered) and C.red or C.checkBorder)
    UI.tintBorder(row, row.hovered and C.red or { 0, 0, 0, 0 })
end

-- Short readout of where a list of items is right now.
local function itemsStatus(ids)
    local banked, missing = 0, 0
    for _, id in ipairs(ids) do
        if id ~= 0 and IR.GetCountByID(id) == 0 then
            if IR.FindInBank(id) then banked = banked + 1 else missing = missing + 1 end
        end
    end
    if missing > 0 then return "|c" .. RED .. missing .. " missing|r" end
    if banked > 0 then return "|c" .. BLUE .. banked .. " in bank|r" end
    return "|c" .. GREEN .. "on you|r"
end

local function setStatus(set)
    local ids = {}
    for _, id in pairs(set.equip or {}) do ids[#ids + 1] = id end
    return itemsStatus(ids)
end

-- A loadout's sets' gear plus its single items, each item counted once.
local function loadoutStatus(lo)
    local ids, seen = {}, {}
    local function add(id)
        if id ~= 0 and not seen[id] then seen[id] = true; ids[#ids + 1] = id end
    end
    for _, name in ipairs(IR.LoadoutSetNames(lo)) do
        for _, id in pairs(DB().sets[name].equip or {}) do add(id) end
    end
    for _, itemID in ipairs(IR.LoadoutItemIDs(lo)) do add(tostring(itemID)) end
    return itemsStatus(ids)
end

-- One list row's frame: tick box, icon, name and status. Set rows and loadout
-- rows share it and add their own click and hover behaviour.
local function makeRowFrame(parent)
    local row = CreateFrame("Button", nil, parent, "BackdropTemplate")
    row:SetHeight(ROW_H - 2)
    applyBackdrop(row, 1, C.panelDeep, { 0, 0, 0, 0 })

    local box = CreateFrame("Frame", nil, row, "BackdropTemplate")
    box:SetSize(14, 14)
    box:SetPoint("LEFT", 4, 0)
    applyBackdrop(box, 1, C.checkBg, C.checkBorder)
    local fill = box:CreateTexture(nil, "ARTWORK")
    fill:SetTexture(UI.WHITE)
    fill:SetPoint("TOPLEFT", 2, -2)
    fill:SetPoint("BOTTOMRIGHT", -2, 2)
    UI.tintTexture(fill, C.red)
    row.box, row.fill = box, fill

    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(ROW_H - 6, ROW_H - 6)
    icon:SetPoint("LEFT", box, "RIGHT", 6, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon = icon

    local status = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    status:SetPoint("RIGHT", -4, 0)
    status:SetJustifyH("RIGHT")
    row.status = status

    local label = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    label:SetPoint("RIGHT", status, "LEFT", -4, 0)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)
    row.label = label

    row:RegisterForClicks("LeftButtonUp")
    row:SetScript("OnLeave", function(self)
        self.hovered = false
        paintRowBorder(self)
        GameTooltip:Hide()
    end)
    return row
end

local function createRow(index)
    local row = makeRowFrame(child)
    row:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -(index - 1) * ROW_H)
    row:SetPoint("TOPRIGHT", child, "TOPRIGHT", 0, -(index - 1) * ROW_H)
    row:SetScript("OnClick", function(self)
        if runner or not self.setName then return end
        local sel = selection()
        sel[self.setName] = (not sel[self.setName]) or nil
        refresh()
    end)
    row:SetScript("OnEnter", function(self)
        self.hovered = true
        paintRowBorder(self)
        if self.setName and getData().showTooltips then IR.SetTooltip(self, self.setName) end
    end)
    -- The list scrolls under the wheel even with the pointer over a row.
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", function(_, delta)
        local onWheel = scroll:GetScript("OnMouseWheel")
        if onWheel then onWheel(scroll, delta) end
    end)

    rows[index] = row
    return row
end

-- A loadout row: same look as a set row, but picking one is a choice of one.
-- Parented to the panel itself; the loadouts sit above the scrolling set list.
local function createLoadoutRow(index)
    local row = makeRowFrame(panel)
    row:SetScript("OnClick", function(self)
        if runner or not self.loadoutName then return end
        if DB().bankLoadout == self.loadoutName then
            IR.ClearBankLoadout()
        else
            IR.SelectBankLoadout(self.loadoutName)
        end
        refresh()
    end)
    row:SetScript("OnEnter", function(self)
        self.hovered = true
        paintRowBorder(self)
        local lo = self.loadoutName and IR.GetLoadout(self.loadoutName)
        if not lo then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self.loadoutName, 1, 1, 1)
        local sets = IR.LoadoutSetNames(lo)
        GameTooltip:AddLine("Sets: " .. (#sets > 0 and table.concat(sets, ", ") or "none"),
            0.75, 0.75, 0.75, true)
        local names = {}
        for _, itemID in ipairs(IR.LoadoutItemIDs(lo)) do
            names[#names + 1] = GetItemInfo(itemID) or ("Item " .. itemID)
        end
        GameTooltip:AddLine("Items: " .. (#names > 0 and table.concat(names, ", ") or "none"),
            0.75, 0.75, 0.75, true)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Click to pick it, again to clear it. Edit loadouts in /driev > Loadouts.",
            0.5, 0.5, 0.55, true)
        GameTooltip:Show()
    end)

    loRows[index] = row
    return row
end

local function updateThumb()
    local maxScroll = scroll:GetVerticalScrollRange()
    if maxScroll <= 0 then track:Hide(); return end
    track:Show()
    local viewH = scroll:GetHeight()
    local thumbH = math.max(16, viewH * viewH / (viewH + maxScroll))
    thumb:SetHeight(thumbH)
    thumb:ClearAllPoints()
    thumb:SetPoint("TOP", track, "TOP", 0, -(viewH - thumbH) * (scroll:GetVerticalScroll() / maxScroll))
end

local function selectAll(on)
    if runner then return end
    local sel = selection()
    wipe(sel)
    -- "None" clears a picked loadout too; "All" keeps it and its items.
    if not on then DB().bankLoadout = nil end
    if on then
        for _, name in ipairs(IR.GetOrderedSetNames()) do sel[name] = true end
    end
    refresh()
end

local function buildPanel()
    local p = CreateFrame("Frame", "DrievItemRackBankFrame", UIParent, "BackdropTemplate")
    p:SetWidth(PANEL_W)
    p:SetFrameStrata("HIGH")
    p:SetToplevel(true)
    p:SetClampedToScreen(true)
    p:SetMovable(true)
    p:EnableMouse(true)
    applyBackdrop(p, 1, C.panelBG, C.tabBorder)
    p:Hide()
    p:SetScript("OnHide", function() stopWatching() end)
    panel = p

    -- ── Header: the drag handle ──────────────────────────────────────────────
    local header = CreateFrame("Frame", nil, p)
    header:SetPoint("TOPLEFT")
    header:SetPoint("TOPRIGHT")
    header:SetHeight(HEADER_H)
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header:SetScript("OnDragStart", function()
        p.dragging = true
        p:StartMoving()
    end)
    header:SetScript("OnDragStop", function()
        p:StopMovingOrSizing()
        p.dragging = nil
        getData().bankPanelPos = { p:GetLeft(), p:GetTop() }
        place()
    end)
    header:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then
            getData().bankPanelPos = nil
            dockedTo, dockedSide = nil, nil
            place(true)
        end
    end)
    header:SetScript("OnEnter", function(self)
        IR.OnTooltip(self, "Bank Sets",
            "Pick a loadout or tick sets, then press Swap Sets. Their gear comes out of the bank; gear only other sets or loadouts use goes in. Worn items are never moved.\n\nDrag to move. Right-click to dock it beside the bank.")
    end)
    header:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", PAD, 0)
    title:SetText("|cfffb2c36Bank|r |cffffffffSets|r")

    -- Children of the header, so they sit above the drag handle and take clicks.
    local close = boxedClose(header, 18)
    close:SetPoint("TOPRIGHT", -5, -5)
    close:SetScript("OnClick", function() p:Hide() end)

    local none = flatButton(header, "None", 38, 18, "GameFontNormalSmall")
    none:SetPoint("RIGHT", close, "LEFT", -4, 0)
    none:SetScript("OnClick", function() selectAll(false) end)

    local all = flatButton(header, "All", 30, 18, "GameFontNormalSmall")
    all:SetPoint("RIGHT", none, "LEFT", -3, 0)
    all:SetScript("OnClick", function() selectAll(true) end)

    local intro = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    intro:SetPoint("TOPLEFT", PAD, -HEADER_H)
    intro:SetPoint("TOPRIGHT", -PAD, -HEADER_H)
    intro:SetHeight(INTRO_H - 4)
    intro:SetJustifyH("LEFT")
    intro:SetJustifyV("TOP")
    intro:SetText("Pick a loadout or the sets to keep in bags, everything else goes in the bank")
    UI.tint(intro, C.textGrey)

    -- ── Loadouts and set list captions (only while a loadout exists) ────────
    loLabel = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    loLabel:SetText("Loadouts")
    UI.tint(loLabel, C.textDim)
    setsLabel = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    setsLabel:SetText("Sets")
    UI.tint(setsLabel, C.textDim)

    -- ── Set list ─────────────────────────────────────────────────────────────
    -- Anchored in refresh, below however many loadout rows there are.
    scroll = CreateFrame("ScrollFrame", nil, p)
    child = CreateFrame("Frame", nil, scroll)
    child:SetSize(PANEL_W - PAD * 2, ROW_H)
    scroll:SetScrollChild(child)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = self:GetVerticalScrollRange()
        local v = math.max(0, math.min(maxScroll, self:GetVerticalScroll() - delta * ROW_H * 2))
        self:SetVerticalScroll(v)
        updateThumb()
    end)

    track = CreateFrame("Frame", nil, p, "BackdropTemplate")
    track:SetWidth(4)
    track:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", 0, 0)
    track:SetPoint("BOTTOMRIGHT", scroll, "BOTTOMRIGHT", 0, 0)
    applyBackdrop(track, 1, C.panelDeep, { 0, 0, 0, 0 })
    thumb = track:CreateTexture(nil, "OVERLAY")
    thumb:SetTexture(UI.WHITE)
    thumb:SetWidth(4)
    UI.tintTexture(thumb, C.tabBorder)
    track:Hide()

    emptyText = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOPLEFT", scroll, "TOPLEFT", 4, -4)
    emptyText:SetText("No sets saved yet.")
    UI.tint(emptyText, C.textDim)

    -- ── Footer: what a swap would do, and the button ─────────────────────────
    swapBtn = flatButton(p, "Swap Sets", PANEL_W - PAD * 2, 24)
    swapBtn:SetPoint("BOTTOMLEFT", PAD, PAD)
    swapBtn:SetScript("OnClick", function() IR.SwapBankSets() end)
    swapBtn:HookScript("OnEnter", function(self)
        IR.OnTooltip(self, "Swap Sets",
            "Withdraw the ticked sets' gear and bank gear only other sets use, then equip the top ticked set.")
    end)
    swapBtn:HookScript("OnLeave", function() GameTooltip:Hide() end)

    wornCheck = W.createCheckbox(p, "Also bank equipped gear", PANEL_W - PAD * 2,
        "Also bank worn set gear the ticked sets don't use.\n\nOnly set gear, never ammo, never in combat. Needs free bank slots.")
    wornCheck.OnChange = function(_, checked)
        getData().bankWornGear = checked
        refresh()
    end

    -- Ignore grid: two per row, bottom row sitting on the swap button.
    local colW = math.floor((PANEL_W - PAD * 2) / 2)
    local rowsOf = math.ceil(#IGNORE_OPTIONS / 2)
    for i, opt in ipairs(IGNORE_OPTIONS) do
        local cb = W.createCheckbox(p, opt.label, colW, opt.desc)
        local row = math.floor((i - 1) / 2)          -- 0 = top row
        local col = (i - 1) % 2
        cb:SetPoint("BOTTOMLEFT", swapBtn, "TOPLEFT", col * colW, 6 + (rowsOf - 1 - row) * 20)
        cb.OnChange = function(_, checked)
            getData()[opt.key] = checked
            refresh()
        end
        cb.settingKey = opt.key
        ignoreChecks[i] = cb
    end

    local ignoreLabel = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ignoreLabel:SetPoint("BOTTOMLEFT", swapBtn, "TOPLEFT", 0, 6 + rowsOf * 20 + 2)
    ignoreLabel:SetText("Ignore slots")
    UI.tint(ignoreLabel, C.textDim)

    wornCheck:SetPoint("BOTTOMLEFT", ignoreLabel, "TOPLEFT", 0, 6)

    summary = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    summary:SetPoint("BOTTOMLEFT", wornCheck, "TOPLEFT", 2, 6)
    summary:SetWidth(PANEL_W - PAD * 2 - 4)
    summary:SetJustifyH("LEFT")
    summary:SetSpacing(2)
end

refresh = function()
    if not panel or not panel:IsShown() then return end
    local db  = DB()
    local sel = selection()
    -- Drop ticks for sets that have since been deleted or renamed.
    for name in pairs(sel) do
        if not db.sets[name] then sel[name] = nil end
    end

    -- Loadouts, above the sets.
    local activeLoadout = IR.ActiveBankLoadout and IR.ActiveBankLoadout()
    local loNames = IR.GetLoadoutNames and IR.GetLoadoutNames() or {}
    local top = HEADER_H + INTRO_H
    if #loNames > 0 then
        loLabel:ClearAllPoints()
        loLabel:SetPoint("TOPLEFT", PAD + 2, -top)
        loLabel:Show()
        top = top + LABEL_H
        for i, name in ipairs(loNames) do
            local row = loRows[i] or createLoadoutRow(i)
            local lo = IR.GetLoadout(name)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", PAD, -top)
            row:SetPoint("TOPRIGHT", -PAD, -top)
            row.loadoutName = name
            row.selected = db.bankLoadout == name
            row.fill:SetShown(row.selected)
            row.icon:SetTexture(IR.LoadoutIcon(lo))
            row.label:SetText(name)
            UI.tint(row.label, row.selected and C.textWhite or C.textGrey)
            row.status:SetText(loadoutStatus(lo))
            paintRowBorder(row)
            row:Show()
            top = top + ROW_H
        end
        top = top + 6
        setsLabel:ClearAllPoints()
        setsLabel:SetPoint("TOPLEFT", PAD + 2, -top)
        setsLabel:Show()
        top = top + LABEL_H
    else
        loLabel:Hide()
        setsLabel:Hide()
    end
    for i = #loNames + 1, #loRows do
        loRows[i].loadoutName = nil
        loRows[i]:Hide()
    end
    scroll:ClearAllPoints()
    scroll:SetPoint("TOPLEFT", PAD, -top)
    scroll:SetPoint("TOPRIGHT", -PAD, -top)

    local names = IR.GetOrderedSetNames()
    for i, name in ipairs(names) do
        local row = rows[i] or createRow(i)
        local set = db.sets[name]
        row.setName  = name
        row.selected = sel[name] and true or false
        row.fill:SetShown(row.selected)
        row.icon:SetTexture(set.icon or IR.DEFAULT_SET_ICON)
        row.label:SetText(name)
        UI.tint(row.label, row.selected and C.textWhite or C.textGrey)
        row.status:SetText(setStatus(set))
        paintRowBorder(row)
        row:Show()
    end
    for i = #names + 1, #rows do
        rows[i].setName = nil
        rows[i]:Hide()
    end
    emptyText:SetShown(#names == 0)

    local listH = math.max(1, math.min(#names, MAX_ROWS)) * ROW_H
    scroll:SetHeight(listH)
    child:SetHeight(math.max(1, #names * ROW_H))
    -- Rows give up the scrollbar's width only while there is one.
    local overflow = #names > MAX_ROWS
    child:SetWidth(PANEL_W - PAD * 2 - (overflow and 8 or 0))
    if not overflow then scroll:SetVerticalScroll(0) end
    panel:SetHeight(top + listH + PAD + FOOTER_H)
    updateThumb()

    wornCheck:SetChecked(getData().bankWornGear)
    for _, cb in ipairs(ignoreChecks) do cb:SetChecked(getData()[cb.settingKey]) end

    -- Preview of the swap, from the same plan the swap itself would run.
    if runner then
        if runner.equipStart then
            summary:SetText("|cffffffffEquipping " .. (runner.equipLabel or "") .. "...|r")
        else
            summary:SetText("|cffffffffSwapping...|r  " .. runner.toBags .. " to bags, "
                .. runner.toBank .. " to bank so far.")
        end
        swapBtn.label:SetText("Swapping...")
        swapBtn:Disable()
        swapBtn:SetAlpha(0.6)
        return
    end
    swapBtn.label:SetText("Swap Sets")

    local plan = buildPlan()
    local toBags, fromBags, worn = #plan.withdraw, #plan.deposit, #plan.depositWorn
    local toBank = fromBags + worn
    local top = topTickedSet()
    local itemEquip = loadoutEquip()
    local equipTop = top and not setWorn(top, itemEquip)
    local equipItems = itemEquip and not loadoutWorn(itemEquip)
    local lines
    if toBags + toBank == 0 then
        lines = "|c" .. GREEN .. "Your bags already match the ticked sets.|r"
    else
        lines = "|cffffffff" .. toBags .. "|r to your bags,  |cffffffff" .. toBank .. "|r to the bank"
        if worn > 0 then lines = lines .. " (" .. worn .. " worn)" end
        -- Pairs trade places, so only the difference needs free room; worn
        -- gear always needs an empty bank slot of its own.
        local bagsNeed = toBags - fromBags
        local bankNeed = math.max(0, fromBags - toBags) + worn
        if bagsNeed > #plan.freeBags then
            lines = lines .. "\n|c" .. RED .. "Bags are " .. plural(bagsNeed - #plan.freeBags, "slot")
                .. " short.|r"
        elseif bankNeed > #plan.freeBank then
            lines = lines .. "\n|c" .. RED .. "Bank is " .. plural(bankNeed - #plan.freeBank, "slot")
                .. " short.|r"
        end
    end
    if equipTop and equipItems then
        lines = lines .. "\nThen equips |cffffffff" .. top .. "|r and the loadout's items"
    elseif equipTop then
        lines = lines .. "\nThen equips |cffffffff" .. top .. "|r"
    elseif equipItems then
        lines = lines .. "\nThen equips the loadout's items"
    end
    if plan.missing > 0 then
        lines = lines .. "\n|c" .. RED .. plural(plan.missing, "item") .. " not found anywhere.|r"
    end
    if not next(sel) and not activeLoadout and #names > 0 then
        lines = "|c" .. BLUE .. "Nothing ticked: a swap banks all set gear.|r\n" .. lines
    end
    summary:SetText(lines)

    local canSwap = (toBags + toBank > 0 or equipTop or equipItems) and true or false
    swapBtn:SetEnabled(canSwap)
    swapBtn:SetAlpha(canSwap and 1 or 0.5)
end

local refreshQueued
local function queueRefresh()
    if refreshQueued then return end
    refreshQueued = true
    C_Timer.After(0.2, function()
        refreshQueued = nil
        if IR.BankOpen and IR.NoteGear then IR.NoteGear() end
        refresh()
    end)
end

-- For the Loadouts tab: redraws the panel if it's up.
function IR.RefreshBankPanel()
    refresh()
end

function IR.ShowBankPanel()
    if not (IR.IsEnabled() and getData().bankPanel and IR.BankOpen) then return end
    if not panel then buildPanel() end
    panel:Show()
    startWatching()
    if IR.NoteGear then IR.NoteGear() end
    refresh()
end

function IR.HideBankPanel()
    if panel then panel:Hide() end
end

-- The settings toggle: takes effect at once while standing at the bank.
function IR.ReflectBankPanel()
    if IR.IsEnabled() and getData().bankPanel and IR.BankOpen then
        IR.ShowBankPanel()
    else
        IR.HideBankPanel()
    end
end

-- ── Events ───────────────────────────────────────────────────────────────────
local events = CreateFrame("Frame")
events:RegisterEvent("BANKFRAME_OPENED")
events:RegisterEvent("BANKFRAME_CLOSED")
events:RegisterEvent("BAG_UPDATE")
events:RegisterEvent("PLAYERBANKSLOTS_CHANGED")
events:RegisterEvent("UNIT_INVENTORY_CHANGED")
events:SetScript("OnEvent", function(_, event, arg1)
    if not IR.loggedIn then return end
    if event == "BANKFRAME_OPENED" then
        -- Next frame, so the core's own handler has marked the bank open and any
        -- bag addon has had its chance to show its bank window.
        C_Timer.After(0, IR.ShowBankPanel)
    elseif event == "BANKFRAME_CLOSED" then
        if runner then stopRun("The bank closed before the swap finished.") end
        IR.HideBankPanel()
    elseif event == "UNIT_INVENTORY_CHANGED" and arg1 ~= "player" then
        return
    elseif panel and panel:IsShown() then
        queueRefresh()
    end
end)
