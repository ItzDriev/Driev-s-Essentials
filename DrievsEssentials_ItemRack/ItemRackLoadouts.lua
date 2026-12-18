-- Item Rack module: loadouts. A loadout is a named bundle of Item Rack sets and
-- single items ("PvP": the PvP set plus Insignia, Carrot on a Stick and a PvP
-- weapon). The bank panel (ItemRackBank.lua) offers them: picking one ticks its
-- sets and adds its items to the swap, so its gear comes out of the bank and the
-- gear only other loadouts or sets use goes in. Each item can be given a slot to
-- go on in once the swap is done.
--
-- Per character, like the sets a loadout names.
local addon = _G.DrievEssentials
if not addon then return end

local IR = addon.ItemRack
if not IR then return end

local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

local applyBackdrop    = W.applyBackdrop
local attachScrollTrack = W.attachScrollTrack
local attachTooltip    = W.attachTooltip
local createCheckbox   = W.createCheckbox
local createScrollDropdown = W.createScrollDropdown
local flatButton       = W.flatButton
local makeScrollPanel  = W.makeScrollPanel
local showConfirmPopup = W.showConfirmPopup

local GetContainerNumSlots = C_Container.GetContainerNumSlots
local GetContainerItemID   = C_Container.GetContainerItemID or function(bag, slot)
    local link = C_Container.GetContainerItemLink(bag, slot)
    return link and tonumber(link:match("item:(%d+)"))
end
local GetItemInfoInstant = GetItemInfoInstant or (C_Item and C_Item.GetItemInfoInstant)

local DB = IR.DB

local MAX_NAME = 32

-- ── Data ─────────────────────────────────────────────────────────────────────
-- db.loadouts[name] = { sets = { [setName] = true }, items = { [itemID] = true },
--                       equipSlots = { [invSlot] = itemID } }
--                     items: single pieces of gear, any slot, by base item.
--                     equipSlots: which ticked items go on after a bank swap,
--                     and where. (Before 2.1.5 `items` was `trinkets`.)
-- db.gearSeen[id]   = true for every piece of gear this character has been seen
--                     with, bank included, so the editor can offer banked gear
--                     while the bank is closed. (Was `trinketsSeen`.)
-- db.bankLoadout    = the loadout picked in the bank panel, or nil.

-- Which editor tab an item is listed under, by its equip location. Bags, ammo
-- and quivers aren't gear here.
local CATEGORY_OF = {
    INVTYPE_WEAPON = "weapons", INVTYPE_2HWEAPON = "weapons",
    INVTYPE_WEAPONMAINHAND = "weapons", INVTYPE_WEAPONOFFHAND = "weapons",
    INVTYPE_SHIELD = "weapons", INVTYPE_HOLDABLE = "weapons",
    INVTYPE_RANGED = "weapons", INVTYPE_RANGEDRIGHT = "weapons",
    INVTYPE_THROWN = "weapons", INVTYPE_RELIC = "weapons",
    INVTYPE_HEAD = "armor", INVTYPE_SHOULDER = "armor", INVTYPE_CHEST = "armor",
    INVTYPE_ROBE = "armor", INVTYPE_WAIST = "armor", INVTYPE_LEGS = "armor",
    INVTYPE_FEET = "armor", INVTYPE_WRIST = "armor", INVTYPE_HAND = "armor",
    INVTYPE_CLOAK = "armor",
    INVTYPE_NECK = "jewelry", INVTYPE_FINGER = "jewelry",
    INVTYPE_TRINKET = "trinkets",
    INVTYPE_BODY = "other", INVTYPE_TABARD = "other",
}

local function equipLoc(itemID)
    if not (itemID and GetItemInfoInstant) then return nil end
    local _, _, _, loc = GetItemInfoInstant(itemID)
    return loc
end

function IR.ItemCategory(itemID)
    return CATEGORY_OF[equipLoc(itemID) or ""]
end

local function isGear(itemID) return IR.ItemCategory(itemID) ~= nil end
IR.IsGearItem = isGear

local function isTwoHand(itemID) return equipLoc(itemID) == "INVTYPE_2HWEAPON" end

-- The slots an item can be worn in, in slot order: one for most gear, two for
-- rings, trinkets and one-handers (the off hand only for classes that can).
function IR.ItemEquipSlots(itemID)
    local out, loc = {}, equipLoc(itemID)
    if not (loc and CATEGORY_OF[loc]) then return out end
    for slot = 1, 19 do
        local info = IR.SlotInfo[slot]
        if info and info[loc]
            and not (slot == 17 and loc == "INVTYPE_WEAPON" and not IR.canWearOneHandOffHand) then
            out[#out + 1] = slot
        end
    end
    return out
end

local function sortedIDs(map)
    local out = {}
    for id, on in pairs(map) do
        id = tonumber(id)
        if on and id then out[#out + 1] = id end
    end
    table.sort(out)
    return out
end

function IR.Loadouts()
    local db = DB()
    db.loadouts = db.loadouts or {}
    return db.loadouts
end

function IR.GetLoadout(name)
    local lo = name and IR.Loadouts()[name]
    if type(lo) ~= "table" then return nil end
    lo.sets  = lo.sets or {}
    lo.items = lo.items or {}
    if type(lo.trinkets) == "table" then
        -- From before single items, when trinkets were all a loadout held. One
        -- older still had no Top / Bottom picks; its first two trinkets get them.
        if type(lo.equipSlots) ~= "table" then
            local ids = sortedIDs(lo.trinkets)
            lo.equipSlots = { [13] = ids[1], [14] = ids[2] }
        end
        for _, id in ipairs(sortedIDs(lo.trinkets)) do lo.items[id] = true end
        lo.trinkets = nil
    end
    if type(lo.equipSlots) ~= "table" then lo.equipSlots = {} end
    return lo
end

function IR.GetLoadoutNames()
    local names = {}
    for name, lo in pairs(IR.Loadouts()) do
        if type(lo) == "table" then names[#names + 1] = name end
    end
    table.sort(names, function(a, b)
        local la, lb = a:lower(), b:lower()
        if la ~= lb then return la < lb end
        return a < b
    end)
    return names
end

-- The loadout's sets in Item Rack's own set order, skipping any deleted since.
function IR.LoadoutSetNames(lo)
    local out, sets = {}, DB().sets
    for _, name in ipairs(IR.GetOrderedSetNames()) do
        if lo.sets[name] and sets[name] then out[#out + 1] = name end
    end
    return out
end

function IR.LoadoutItemIDs(lo)
    return sortedIDs(lo.items)
end

-- The items to equip after a bank swap, [invSlot] = itemID; only ever ticked ones.
function IR.LoadoutEquipSlots(lo)
    local slots = lo.equipSlots
    for slot, id in pairs(slots) do
        if not lo.items[id] then slots[slot] = nil end
    end
    return slots
end

-- Puts a ticked item in one of its slots, or with slot nil in none. A two-hander
-- and an off hand can't both be worn, so picking one drops the other.
function IR.SetLoadoutItemSlot(lo, itemID, slot)
    local slots = IR.LoadoutEquipSlots(lo)
    for s, id in pairs(slots) do
        if id == itemID then slots[s] = nil end
    end
    if not slot then return end
    slots[slot] = itemID
    if slot == 16 and isTwoHand(itemID) then
        slots[17] = nil
    elseif slot == 17 and slots[16] and isTwoHand(slots[16]) then
        slots[16] = nil
    end
end

-- A newly ticked item takes the first of its slots that's free, if one is.
function IR.AutoSlotLoadoutItem(lo, itemID)
    local slots = IR.LoadoutEquipSlots(lo)
    for _, id in pairs(slots) do
        if id == itemID then return end
    end
    for _, slot in ipairs(IR.ItemEquipSlots(itemID)) do
        local free = not slots[slot]
        if free and slot == 16 and isTwoHand(itemID) then free = not slots[17] end
        if free and slot == 17 and slots[16] and isTwoHand(slots[16]) then free = false end
        if free then
            slots[slot] = itemID
            return
        end
    end
end

-- First set's icon, else the first item's, else the default gear icon.
function IR.LoadoutIcon(lo)
    local first = IR.LoadoutSetNames(lo)[1]
    if first then return DB().sets[first].icon or IR.DEFAULT_SET_ICON end
    local id = IR.LoadoutItemIDs(lo)[1]
    local icon = id and GetItemInfoInstant and select(5, GetItemInfoInstant(id))
    return icon or IR.DEFAULT_SET_ICON
end

local function cleanName(text)
    text = strtrim(text or "")
    if text == "" then return nil, "Enter a name." end
    if #text > MAX_NAME then return nil, "Names can be at most " .. MAX_NAME .. " characters." end
    return text
end

function IR.CreateLoadout(text)
    local name, err = cleanName(text)
    if not name then return nil, err end
    local all = IR.Loadouts()
    if all[name] then return nil, "A loadout with that name already exists." end
    all[name] = { sets = {}, items = {}, equipSlots = {} }
    return name
end

function IR.RenameLoadout(old, text)
    local name, err = cleanName(text)
    if not name then return nil, err end
    if name == old then return name end
    local all = IR.Loadouts()
    if all[name] then return nil, "A loadout with that name already exists." end
    all[name], all[old] = all[old], nil
    local db = DB()
    if db.bankLoadout == old then db.bankLoadout = name end
    return name
end

function IR.DeleteLoadout(name)
    IR.Loadouts()[name] = nil
    local db = DB()
    if db.bankLoadout == name then db.bankLoadout = nil end
end

-- The loadout picked in the bank panel (and its name), or nil.
function IR.ActiveBankLoadout()
    local db = DB()
    local lo = IR.GetLoadout(db.bankLoadout)
    if not lo then
        db.bankLoadout = nil
        return nil
    end
    return lo, db.bankLoadout
end

-- Picks a loadout in the bank panel: its sets become exactly the ticked ones.
function IR.SelectBankLoadout(name)
    local lo = IR.GetLoadout(name)
    if not lo then return end
    local db = DB()
    db.bankLoadout = name
    db.bankSets = db.bankSets or {}
    wipe(db.bankSets)
    for _, set in ipairs(IR.LoadoutSetNames(lo)) do db.bankSets[set] = true end
end

-- Un-picks it again, unticking the sets it brought.
function IR.ClearBankLoadout()
    local db = DB()
    local lo = IR.GetLoadout(db.bankLoadout)
    if lo and db.bankSets then
        for _, set in ipairs(IR.LoadoutSetNames(lo)) do db.bankSets[set] = nil end
    end
    db.bankLoadout = nil
end

-- Records the gear worn, in the bags and (while it's open) in the bank. With
-- the bank open everything is readable, so the record is rebuilt and anything
-- sold or destroyed since drops off; otherwise it only grows.
function IR.NoteGear()
    local found = {}
    for inv = 1, 19 do
        local id = GetInventoryItemID("player", inv)
        if id and isGear(id) then found[id] = true end
    end
    local function scan(bag)
        for slot = 1, (GetContainerNumSlots(bag) or 0) do
            local id = GetContainerItemID(bag, slot)
            if id and isGear(id) then found[id] = true end
        end
    end
    for bag = 0, 4 do scan(bag) end
    local db = DB()
    db.gearSeen = db.gearSeen or {}
    if db.trinketsSeen then
        for id in pairs(db.trinketsSeen) do db.gearSeen[id] = true end
        db.trinketsSeen = nil
    end
    if IR.BankOpen then
        for _, bag in ipairs(IR.BankSlots) do scan(bag) end
        db.gearSeen = found
    else
        for id in pairs(found) do db.gearSeen[id] = true end
    end
end

-- ── Settings tab ─────────────────────────────────────────────────────────────
local LIST_W = 360
local TAB_W  = 68     -- five category tabs and their gaps fill LIST_W
local COL_GAP = 56    -- from the sets column's widgets to the items column
local ROW_PITCH = 22  -- an item row (20) and the gap under it
local MIN_LIST_ROWS = 5    -- a list never gets shorter; the page scrolls instead
local NARROW_SETS_ROWS = 8 -- stacked, the sets box shows this many before scrolling
local PAGE_PAD = 22        -- under the lists: the page counts 20px below its lowest widget
local LIST_SB = (W.scrollbarWidth or 10) + 5          -- a list's track and its gap
local BOX_ROW_W = LIST_W - 3 - LIST_SB - 4            -- a row inside a list box
-- Side by side only while the page is wide enough for both columns; narrower,
-- the items column drops below the sets.
local TWO_COL_W = 14 + LIST_W + COL_GAP + LIST_W + 4

local LOADOUTS_DESC = {
    "A loadout bundles Item Rack sets and single items under one name, e.g. PvP.",
    "Pick it in the Bank Sets panel at the bank: its gear comes out of the bank, and gear only other loadouts or sets use goes in.",
    "Saved per character. Needs Item Rack enabled with \"Set picker at the bank\" on.",
}
local SETS_DESC = "Sets this loadout pulls from the bank. After the swap, the topmost one (in Item Rack's set order) is equipped."
local ITEMS_DESC = {
    "Single pieces of gear this loadout pulls from the bank, in a set or not: a PvP weapon, a trinket, a fishing pole. They move even with their slot ignored in the bank panel.",
    "The slot buttons (Equip, Top / Bottom, Main / Off) put the item on after the swap, over whatever the set wore there. None is picked for you: a ticked item without one is only carried.",
    "Lists the gear this character has been seen with. Open the bank once to list banked gear, or drop an item on the slot.",
}

local CATEGORIES = {
    { key = "weapons",  label = "Weapons",  tip = "Weapons, shields, off hands and ranged.",
      empty = "No weapons seen yet." },
    { key = "armor",    label = "Armor",    tip = "Armor and cloaks.",
      empty = "No armor seen yet." },
    { key = "jewelry",  label = "Jewelry",  tip = "Necklaces and rings.",
      empty = "No necklaces or rings seen yet." },
    { key = "trinkets", label = "Trinkets", tip = "Trinkets.",
      empty = "No trinkets seen yet." },
    { key = "other",    label = "Other",    tip = "Shirts and tabards.",
      empty = "No shirts or tabards seen yet." },
}

-- A slot button's label and width. An item with one slot just says Equip.
local function slotButtonLabel(slotCount, slot)
    if slotCount == 1 then return "Equip", 44 end
    if slot == 16 then return "Main", 40 end
    if slot == 17 then return "Off", 32 end
    if slot == 11 or slot == 13 then return "Top", 36 end
    return "Bottom", 50
end

local function sectionHeader(parent, text, desc)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    fs:SetText(text)
    UI.tint(fs, C.red)
    UI.infoIcon(fs, desc)
    return fs
end

local function dimText(parent, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetJustifyH("LEFT")
    fs:SetText(text)
    UI.tint(fs, C.textDim)
    return fs
end

local function makeEditBox(parent, width, tipTitle, tipBody)
    local wrap = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    wrap:SetSize(width, 22)
    applyBackdrop(wrap, 1, C.panelDark, C.tabBorder)
    wrap:EnableMouse(true)

    local box = CreateFrame("EditBox", nil, wrap)
    box:SetPoint("TOPLEFT", 6, 0)
    box:SetPoint("BOTTOMRIGHT", -6, 0)
    box:SetAutoFocus(false)
    box:SetFontObject("GameFontNormal")
    box:SetMaxLetters(MAX_NAME)
    UI.tint(box, C.textWhite)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

    wrap:SetScript("OnEnter", function() UI.tintBorder(wrap, C.red) end)
    wrap:SetScript("OnLeave", function() UI.tintBorder(wrap, C.tabBorder) end)
    wrap:SetScript("OnMouseDown", function() box:SetFocus() end)
    attachTooltip(wrap, tipTitle, tipBody)
    wrap.box = box
    return wrap
end

local function iconText(icon, text)
    return "|T" .. (icon or IR.DEFAULT_SET_ICON) .. ":16:16:0:0:64:64:5:59:5:59|t  " .. text
end

local function place(obj, above, dy, x)
    obj:ClearAllPoints()
    obj:SetPoint("TOPLEFT", above, "BOTTOMLEFT", x or 0, dy)
    obj:Show()
end

local function unplace(obj)
    obj:Hide()
    obj:ClearAllPoints()
end

local function refreshBank()
    if IR.RefreshBankPanel then IR.RefreshBankPanel() end
end

-- Category tabs and slot buttons: filled red while on.
local function paintToggle(btn, on)
    UI.tintBg(btn, on and C.red or C.panelDark)
    UI.tint(btn.label, on and C.textWhite or C.textDim)
end

-- A framed list scrolling on its own: rows go on `content`, a track runs down
-- the right. Returns the box, scroll frame, content, the track's update, and a
-- wheel handler for the rows so the wheel scrolls the list over them too.
local function makeListBox(parent)
    local box = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    box:SetWidth(LIST_W)
    applyBackdrop(box, 1, C.panelDeep, C.tabBorder)

    local scroll = CreateFrame("ScrollFrame", nil, box)
    scroll:SetPoint("TOPLEFT", 3, -3)
    scroll:SetPoint("BOTTOMRIGHT", -LIST_SB, 3)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(BOX_ROW_W + 4, 1)
    scroll:SetScrollChild(content)

    local _, updateTrack = attachScrollTrack(scroll, box)
    local function wheel(_, delta)
        local onWheel = scroll:GetScript("OnMouseWheel")
        if onWheel then onWheel(scroll, delta) end
    end
    return box, scroll, content, updateTrack, wheel
end

-- Row `index` of a list box, on its scroll child.
local function placeListRow(row, content, index, wheel)
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -2 - (index - 1) * ROW_PITCH)
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", wheel)
end

local function buildLoadoutsPanel(parent)
    local shell, panel, refreshScroll = makeScrollPanel(parent)
    local selected          -- name of the loadout being edited
    local category          -- items tab on show; nil picks one on the next rebuild
    -- The items list sorts ticked first, then by name. Ticking re-sorts it in
    -- place (the scroll stays); a new loadout, tab, show or drop sorts it and
    -- goes back to the top. A slot pick doesn't re-sort.
    local itemOrder         -- item IDs as last sorted; nil sorts afresh, from the top
    local orderKey          -- the loadout and tab that order is for
    local resort            -- re-sort on the next rebuild, keeping the scroll
    local rebuild           -- forward

    local function selectLoadout(name)
        if name ~= selected then category = nil end
        selected = name
        rebuild()
    end

    -- ── Loadout list ─────────────────────────────────────────────────────────
    local header = sectionHeader(panel, "Loadouts", LOADOUTS_DESC)
    header:SetPoint("TOPLEFT", 14, -14)

    -- One row: the loadout being edited, picked from a dropdown, then a name box
    -- and Create for a new one.
    local picker = createScrollDropdown(panel, 200, IR.GetLoadoutNames,
        function(name) selectLoadout(name) end,
        { tipTitle = "Loadout", tipBody = "The loadout to edit." })
    picker:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)

    local emptyList = dimText(panel, "No loadouts yet.")
    emptyList:SetPoint("LEFT", picker, "LEFT", 0, 0)

    local newBox = makeEditBox(panel, 160, "New Loadout", "Type a name, then press Create or Enter.")
    newBox:SetPoint("LEFT", picker, "RIGHT", 6, 0)
    local createBtn = flatButton(panel, "Create", 70, 22)
    createBtn:SetPoint("LEFT", newBox, "RIGHT", 6, 0)

    local newError = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    newError:SetPoint("LEFT", createBtn, "RIGHT", 10, 0)
    UI.tint(newError, C.red)

    local function createLoadout()
        local name, err = IR.CreateLoadout(newBox.box:GetText())
        if not name then
            newError:SetText(err)
            return
        end
        newError:SetText("")
        newBox.box:SetText("")
        newBox.box:ClearFocus()
        selectLoadout(name)
        refreshBank()
    end
    createBtn:SetScript("OnClick", createLoadout)
    newBox.box:SetScript("OnEnterPressed", createLoadout)

    -- ── Editor (one loadout) ─────────────────────────────────────────────────
    -- Its own frame, so it can be hidden and unanchored as one piece while no
    -- loadout exists and the scroll area doesn't size around it. Fixed width:
    -- it's the left column, and its headings' rules end where it does.
    local editor = CreateFrame("Frame", nil, panel)
    editor:SetSize(LIST_W + COL_GAP, 1)

    local editHeader = sectionHeader(editor, "")
    editHeader:SetPoint("TOPLEFT", 0, 0)

    local nameBox = makeEditBox(editor, 200, "Name", "Edit, then press Rename or Enter.")
    nameBox:SetPoint("TOPLEFT", editHeader, "BOTTOMLEFT", 0, -12)
    local renameBtn = flatButton(editor, "Rename", 70, 22)
    renameBtn:SetPoint("LEFT", nameBox, "RIGHT", 6, 0)
    local deleteBtn = flatButton(editor, "Delete", 70, 22)
    deleteBtn:SetPoint("LEFT", renameBtn, "RIGHT", 6, 0)
    UI.tint(deleteBtn.label, C.red)

    local editError = editor:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    editError:SetPoint("TOPLEFT", nameBox, "BOTTOMLEFT", 0, -4)
    UI.tint(editError, C.red)

    local setsHeader = sectionHeader(editor, "Item Rack Sets", SETS_DESC)
    setsHeader:SetPoint("TOPLEFT", nameBox, "BOTTOMLEFT", 0, -24)
    local setsBox, _, setsContent, updateSetsTrack, wheelSets = makeListBox(editor)
    setsBox:SetPoint("TOPLEFT", setsHeader, "BOTTOMLEFT", 0, -10)
    local setsEmpty = dimText(setsBox, "No Item Rack sets saved on this character yet.")
    setsEmpty:SetPoint("TOP", 0, -20)

    -- ── Items column ─────────────────────────────────────────────────────────
    -- Beside the sets (or under them on a narrow page), with its own scrolling
    -- list. 16px wider than its widgets so the heading's rule ends with them.
    local itemsCol = CreateFrame("Frame", nil, panel)
    itemsCol:SetSize(LIST_W + 16, 1)

    local itemsHeader = sectionHeader(itemsCol, "Items", ITEMS_DESC)
    itemsHeader:SetPoint("TOPLEFT", 0, 0)

    -- Drop target: takes whatever item is on the cursor and puts it straight
    -- back, so the item itself never moves.
    local drop = CreateFrame("Button", nil, itemsCol, "BackdropTemplate")
    drop:SetSize(LIST_W, 26)
    drop:SetPoint("TOPLEFT", itemsHeader, "BOTTOMLEFT", 0, -10)
    applyBackdrop(drop, 1, C.panelDeep, C.tabBorder)
    drop:RegisterForClicks("LeftButtonUp")
    local dropText = drop:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    dropText:SetPoint("CENTER")
    dropText:SetText("Drop gear here to add it")
    UI.tint(dropText, C.textDim)

    local catTabs = {}
    for i, def in ipairs(CATEGORIES) do
        local tab = flatButton(itemsCol, def.label, TAB_W, 20, "GameFontNormalSmall")
        if i == 1 then
            tab:SetPoint("TOPLEFT", drop, "BOTTOMLEFT", 0, -8)
        else
            tab:SetPoint("LEFT", catTabs[i - 1], "RIGHT", 4, 0)
        end
        tab:SetScript("OnClick", function()
            category = def.key
            rebuild()
        end)
        attachTooltip(tab, def.label, def.tip)
        tab.def = def
        catTabs[i] = tab
    end

    local listBox, listScroll, listContent, updateListTrack, wheelList = makeListBox(itemsCol)
    listBox:SetPoint("TOPLEFT", catTabs[1], "BOTTOMLEFT", 0, -8)

    local itemsEmpty = dimText(listBox, "")
    itemsEmpty:SetPoint("TOP", 0, -20)

    local setRows, itemRows = {}, {}

    local function makeSetRow(index)
        local row = createCheckbox(setsContent, "", BOX_ROW_W)
        placeListRow(row, setsContent, index, wheelSets)
        row.OnChange = function(self, checked)
            local lo = IR.GetLoadout(selected)
            if not lo then return end
            lo.sets[self.setName] = checked or nil
            -- At the bank with this loadout picked, the ticks follow the edit.
            if DB().bankLoadout == selected then IR.SelectBankLoadout(selected) end
            rebuild()
            refreshBank()
        end
        row:HookScript("OnEnter", function(self)
            if self.setName then IR.SetTooltip(self, self.setName) end
        end)
        row:HookScript("OnLeave", function() GameTooltip:Hide() end)
        return row
    end

    local function makeItemRow(index)
        local row = createCheckbox(listContent, "", BOX_ROW_W)
        placeListRow(row, listContent, index, wheelList)
        local where = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        where:SetPoint("RIGHT", 0, 0)
        where:SetWidth(54)
        where:SetJustifyH("RIGHT")
        row.where = where
        row.OnChange = function(self, checked)
            local lo = IR.GetLoadout(selected)
            if not lo then return end
            lo.items[self.itemID] = checked or nil
            resort = true       -- ticked rows jump to the top, unticked ones drop back
            rebuild()
            refreshBank()
        end

        -- Up to two slot buttons, labelled and anchored per item in rebuild.
        row.slotButtons = {}
        for i = 1, 2 do
            local btn = flatButton(row, "", 40, 16, "GameFontNormalSmall")
            btn:EnableMouseWheel(true)
            btn:SetScript("OnMouseWheel", wheelList)
            btn:SetScript("OnClick", function(self)
                local lo = IR.GetLoadout(selected)
                if not (lo and row.itemID and self.slot) then return end
                local slots = IR.LoadoutEquipSlots(lo)
                IR.SetLoadoutItemSlot(lo, row.itemID, slots[self.slot] ~= row.itemID and self.slot or nil)
                rebuild()
                refreshBank()
            end)
            btn:HookScript("OnEnter", function(self)
                local info = self.slot and IR.SlotInfo[self.slot]
                if not info then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(info.real, 1, 1, 1)
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("Equip this item here after the bank swap. Click again to stop.",
                    0.75, 0.75, 0.75, true)
                GameTooltip:Show()
            end)
            btn:HookScript("OnLeave", function() GameTooltip:Hide() end)
            btn:Hide()
            row.slotButtons[i] = btn
        end
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        row:HookScript("OnEnter", function(self)
            if not self.itemID then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. self.itemID)
            GameTooltip:Show()
        end)
        row:HookScript("OnLeave", function() GameTooltip:Hide() end)
        return row
    end

    -- Slot buttons right to left, the item's second slot nearest the edge; a
    -- long name truncates short of them rather than running underneath.
    local function layoutSlotButtons(row, lo, id)
        local candidates = lo.items[id] and IR.ItemEquipSlots(id) or {}
        local n = math.min(#candidates, #row.slotButtons)
        local slots = IR.LoadoutEquipSlots(lo)
        local anchor = row.where
        for i = #row.slotButtons, 1, -1 do
            local btn = row.slotButtons[i]
            local slot = i <= n and candidates[i]
            btn.slot = slot or nil
            if slot then
                local label, width = slotButtonLabel(n, slot)
                btn.label:SetText(label)
                btn:SetWidth(width)
                btn:ClearAllPoints()
                btn:SetPoint("RIGHT", anchor, "LEFT", -4, 0)
                btn:Show()
                paintToggle(btn, slots[slot] == id)
                anchor = btn
            else
                btn:Hide()
            end
        end
        row.text:SetPoint("RIGHT", anchor, "LEFT", -6, 0)
    end

    local function addFromCursor()
        local kind, itemID = GetCursorInfo()
        if kind ~= "item" then return end
        ClearCursor()
        if not isGear(itemID) then
            editError:SetText("Only gear can be added here.")
            return
        end
        local lo = IR.GetLoadout(selected)
        if not lo then return end
        editError:SetText("")
        lo.items[itemID] = true
        local db = DB()
        db.gearSeen = db.gearSeen or {}
        db.gearSeen[itemID] = true
        category = IR.ItemCategory(itemID)
        itemOrder = nil     -- back to the top, where the new item sorts
        rebuild()
        refreshBank()
    end
    drop:SetScript("OnReceiveDrag", addFromCursor)
    drop:SetScript("OnClick", addFromCursor)
    drop:SetScript("OnEnter", function(self)
        UI.tintBorder(self, C.red)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Add Item", 1, 1, 1)
        GameTooltip:AddLine("Drag gear from your bags, bank or character sheet onto this slot. It stays where it is.",
            0.75, 0.75, 0.75, true)
        GameTooltip:Show()
    end)
    drop:SetScript("OnLeave", function(self)
        UI.tintBorder(self, C.tabBorder)
        GameTooltip:Hide()
    end)

    local function renameLoadout()
        if not selected then return end
        local name, err = IR.RenameLoadout(selected, nameBox.box:GetText())
        if not name then
            editError:SetText(err)
            return
        end
        editError:SetText("")
        nameBox.box:ClearFocus()
        selected = name
        rebuild()
        refreshBank()
    end
    renameBtn:SetScript("OnClick", renameLoadout)
    nameBox.box:SetScript("OnEnterPressed", renameLoadout)

    deleteBtn:SetScript("OnClick", function()
        local name = selected
        if not name then return end
        showConfirmPopup({
            title       = "Delete Loadout",
            message     = "Delete the loadout |cffffffff" .. name .. "|r?\n\nIts sets and items are not touched.",
            confirmText = "Delete",
            onConfirm   = function()
                IR.DeleteLoadout(name)
                if selected == name then selectLoadout(nil) else rebuild() end
                refreshBank()
            end,
        })
    end)

    -- One category's gear on offer: what this character has been seen with plus
    -- whatever this loadout names that has since gone missing. Ticked first,
    -- then by name.
    local function itemCandidates(lo, cat)
        local ids, have, names = {}, {}, {}
        local function add(id)
            id = tonumber(id)
            if id and not have[id] and IR.ItemCategory(id) == cat then
                have[id] = true
                ids[#ids + 1] = id
            end
        end
        for id in pairs(DB().gearSeen or {}) do add(id) end
        for id in pairs(lo.items) do add(id) end
        for _, id in ipairs(ids) do names[id] = (GetItemInfo(id) or ("Item " .. id)):lower() end
        table.sort(ids, function(a, b)
            local ta, tb = lo.items[a] and 1 or 0, lo.items[b] and 1 or 0
            if ta ~= tb then return ta > tb end
            if names[a] ~= names[b] then return names[a] < names[b] end
            return a < b
        end)
        return ids
    end

    -- Two columns while the page is wide enough, the items under the sets when not.
    local wideLayout
    local function isWide() return (panel:GetWidth() or 0) >= TWO_COL_W end

    local pendingNames
    local function fillItems(lo, emptyMsg)
        local key = selected .. "\001" .. category
        if not itemOrder or orderKey ~= key then
            listScroll:SetVerticalScroll(0)
            resort = true
        end
        if resort then
            itemOrder, orderKey, resort = itemCandidates(lo, category), key, false
        end

        pendingNames = nil
        for i, id in ipairs(itemOrder) do
            local row = itemRows[i] or makeItemRow(i)
            itemRows[i] = row
            row.itemID = id
            local name, _, quality = GetItemInfo(id)
            if not name then
                pendingNames = true
                if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
            end
            name = name or ("Item " .. id)
            local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
            local label = color and (color.hex .. name .. "|r") or name
            local icon = GetItemInfoInstant and select(5, GetItemInfoInstant(id))
            row.text:SetText(iconText(icon, label))
            row:SetChecked(lo.items[id])
            layoutSlotButtons(row, lo, id)
            -- Where it is, when that's knowable: carried, banked, or nowhere.
            local carried = (GetItemCount(id) or 0) > 0
            local banked  = not carried and (GetItemCount(id, true) or 0) > 0
            if carried then
                row.where:SetText("")
            elseif banked then
                row.where:SetText("|cff4c80ffin bank|r")
            else
                row.where:SetText("|cff808080not found|r")
            end
            row:Show()
        end
        for i = #itemOrder + 1, #itemRows do
            itemRows[i].itemID = nil
            itemRows[i]:Hide()
        end
        listContent:SetHeight(math.max(1, #itemOrder * ROW_PITCH + 2))
        itemsEmpty:SetText(emptyMsg or "")
        itemsEmpty:SetShown(#itemOrder == 0)
    end

    -- Both lists run down to the bottom of the page, so the page itself never
    -- needs to scroll; only a window too short for MIN_LIST_ROWS makes it.
    -- Stacked on a narrow page, the sets box keeps to its own rows (up to
    -- NARROW_SETS_ROWS) and the items fill what's left.
    local setCount = 0
    local function rowsHeight(n) return n * ROW_PITCH + 6 end
    local function fitLists()
        if not editor:IsShown() then return end
        local minH = rowsHeight(MIN_LIST_ROWS)
        local pageTop, visibleH = panel:GetTop(), shell:GetHeight()
        local function fill(box)
            local top, h = box:GetTop(), minH
            if pageTop and top and visibleH and visibleH > 0 then
                h = math.max(minH, math.floor(visibleH - (pageTop - top) - PAGE_PAD))
            end
            box:SetHeight(h)
        end
        if wideLayout then
            fill(setsBox)
        else
            setsBox:SetHeight(rowsHeight(math.min(math.max(setCount, 3), NARROW_SETS_ROWS)))
        end
        fill(listBox)
        refreshScroll()
        updateSetsTrack()
        updateListTrack()
    end

    function rebuild()
        local names = IR.GetLoadoutNames()
        if selected and not IR.GetLoadout(selected) then selected = nil end
        if not selected then
            selected = names[1]
            category = nil
        end

        -- Picker
        if #names > 0 then
            picker:Show()
            picker:setValue(selected)
            emptyList:Hide()
        else
            picker:Hide()
            emptyList:Show()
        end

        local lo = IR.GetLoadout(selected)
        if not lo then
            unplace(editor)
            unplace(itemsCol)
            refreshScroll()
            return
        end
        place(editor, header, -58)   -- under the picker row

        editHeader:SetText(selected)
        if not nameBox.box:HasFocus() then nameBox.box:SetText(selected) end

        -- Sets
        local setNames = IR.GetOrderedSetNames()
        local sets = DB().sets
        for i, name in ipairs(setNames) do
            local row = setRows[i] or makeSetRow(i)
            setRows[i] = row
            row.setName = name
            row.text:SetText(iconText(sets[name].icon, name))
            row:SetChecked(lo.sets[name])
            row:Show()
        end
        for i = #setNames + 1, #setRows do
            setRows[i].setName = nil
            setRows[i]:Hide()
        end
        setsContent:SetHeight(math.max(1, #setNames * ROW_PITCH + 2))
        setsEmpty:SetShown(#setNames == 0)
        setCount = #setNames

        -- Items column: a tab per category, each counting what's ticked in it.
        -- With none chosen yet, the first tab with something ticked opens.
        wideLayout = isWide()
        if wideLayout then
            itemsCol:ClearAllPoints()
            itemsCol:SetPoint("TOPLEFT", editor, "TOPRIGHT", 0, 0)
            itemsCol:Show()
        else
            place(itemsCol, setsBox, -24)
        end

        local counts = {}
        for _, id in ipairs(IR.LoadoutItemIDs(lo)) do
            local cat = IR.ItemCategory(id)
            if cat then counts[cat] = (counts[cat] or 0) + 1 end
        end
        if not category then
            for _, def in ipairs(CATEGORIES) do
                if counts[def.key] then category = def.key; break end
            end
            category = category or CATEGORIES[1].key
        end
        local emptyMsg
        for _, tab in ipairs(catTabs) do
            local n = counts[tab.def.key]
            tab.label:SetText(n and (tab.def.label .. " (" .. n .. ")") or tab.def.label)
            paintToggle(tab, tab.def.key == category)
            if tab.def.key == category then emptyMsg = tab.def.empty end
        end
        fillItems(lo, emptyMsg)

        -- Now, and again once a fresh layout has settled (positions read on the
        -- frame a page is first shown can be stale).
        fitLists()
        C_Timer.After(0, fitLists)
    end

    -- A resized window refits them.
    shell:HookScript("OnSizeChanged", function() fitLists() end)

    -- Resizing the window across the two-column width re-lays the page. Only a
    -- flip rebuilds, so the height refreshScroll sets can't loop back here.
    panel:HookScript("OnSizeChanged", function()
        if wideLayout ~= nil and isWide() ~= wideLayout and shell:IsVisible() then rebuild() end
    end)

    -- Item names arrive asynchronously on a cold cache; redraw (and re-sort by
    -- the real names) once they do.
    local nameWatch = CreateFrame("Frame", nil, shell)
    local redrawQueued
    nameWatch:SetScript("OnEvent", function()
        if not pendingNames or redrawQueued then return end
        redrawQueued = true
        C_Timer.After(0.3, function()
            redrawQueued = nil
            resort = true
            if shell:IsVisible() then rebuild() end
        end)
    end)

    -- Hooked, not set: makeScrollPanel hangs its own scroll refresh off OnShow.
    shell:HookScript("OnShow", function()
        newError:SetText("")
        editError:SetText("")
        IR.NoteGear()
        nameWatch:RegisterEvent("GET_ITEM_INFO_RECEIVED")
        itemOrder = nil
        rebuild()
    end)
    shell:HookScript("OnHide", function()
        nameWatch:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
    end)

    return shell
end

UI.RegisterTab({
    key   = "loadouts",
    label = "Loadouts",
    order = 55,
    group = "gear",
    desc  = "Named bundles of sets and items for the bank panel",
    build = buildLoadoutsPanel,
})
