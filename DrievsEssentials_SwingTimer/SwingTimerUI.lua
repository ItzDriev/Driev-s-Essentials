-- Swing timer module: settings UI. Loads only alongside core (## Dependencies),
-- so the shared namespace and its widget toolkit always exist.
local addon = _G.DrievEssentials
if not addon then return end

local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

local applyBackdrop        = W.applyBackdrop
local attachTooltip        = W.attachTooltip
local buildFontOptions     = W.buildFontOptions
local buildStepper         = W.buildStepper
local createCheckbox       = W.createCheckbox
local createColorSwatch    = W.createColorSwatch
local createDropdown       = W.createDropdown
local createScrollDropdown = W.createScrollDropdown
local flatButton           = W.flatButton
local makeScrollPanel      = W.makeScrollPanel
local makeSubTabPanel      = W.makeSubTabPanel
local selectSubTab         = W.selectSubTab

-- Re-read live, never captured at build time, so a profile switch (which
-- repoints addon.db) is picked up on the next OnShow.
local function stData()
    addon.db.settings.swingTimer = addon.db.settings.swingTimer or {}
    return addon.db.settings.swingTimer
end

local function resetList()
    local d = stData()
    d.resetSpells = d.resetSpells or {}
    return d.resetSpells
end

-- Every change goes back through the engine's one re-derive entry point.
local function apply()
    if addon.SwingTimer then addon.SwingTimer.applyLayout() end
end

-- The Ranged tab's bar is a separate engine with a settings block of its own.
local function rtData()
    addon.db.settings.rangedTimer = addon.db.settings.rangedTimer or {}
    return addon.db.settings.rangedTimer
end

local function applyRanged()
    if addon.RangedTimer then addon.RangedTimer.applyLayout() end
end

-- ── Row helpers ──────────────────────────────────────────────────────────────
-- The general panel is a stack of [label][control] rows, so the two shapes it
-- uses are built once here rather than spelled out a dozen times.
local LABEL_W = 130

local function makeRow(parent, above, dy)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(340, 22)
    row:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, dy)
    return row
end

local function rowLabel(row, text)
    local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    lbl:SetPoint("LEFT", 0, 0)
    lbl:SetWidth(LABEL_W)
    lbl:SetJustifyH("LEFT")
    lbl:SetText(text)
    UI.tint(lbl, C.textWhite)
    return lbl
end

-- `onChange` defaults to the melee bars; the Ranged tab passes its own.
local function colorRow(parent, above, dy, text, get, set, tipBody, onChange)
    local row = makeRow(parent, above, dy)
    local lbl = rowLabel(row, text)
    local sw  = createColorSwatch(row, get, set, onChange or apply, { hover = true })
    sw:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
    attachTooltip(sw, text, tipBody)
    row.swatch = sw
    return row
end

local function stepperRow(parent, above, dy, text, opts)
    local row = makeRow(parent, above, dy)
    local lbl = rowLabel(row, text)
    opts.onChange  = opts.onChange or apply
    opts.valueWidth = opts.valueWidth or 34
    local stepper = buildStepper(row, opts)
    stepper:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
    if opts.suffix then
        local suf = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        suf:SetPoint("LEFT", stepper.plus, "RIGHT", 6, 0)
        suf:SetText(opts.suffix)
        UI.tint(suf, C.textDim)
    end
    row.stepper = stepper
    return row
end

-- ── Font sections ────────────────────────────────────────────────────────────
-- The timer and the hand labels are configured identically — and identically to
-- every other font in the addon, so both are the shared block from
-- UI.widgets.buildFontOptions rather than a set of controls of their own.
local FONT_DEFAULT = addon.Font.New({ size = 9 })

-- Renames the pre-block `name` key to `font` the first time each is read; see
-- addon.Font.Adopt.
local function fontData(key)
    return addon.Font.Adopt(stData(), key, { font = "name" })
end

local function sectionHeader(panel, above, dy, text, desc)
    local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    fs:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, dy)
    fs:SetText(text)
    UI.tint(fs, C.red)
    if desc then UI.infoIcon(fs, desc) end
    return fs
end

-- Returns the block (to anchor whatever follows) and a refresh function the
-- panel's own refresh calls. `get` and `onChange` default to the melee bars'
-- block under `key`.
local function fontSection(panel, above, title, key, get, onChange)
    local box = buildFontOptions(panel, {
        title      = title,
        defaults   = FONT_DEFAULT,
        get        = get or function() return fontData(key) end,
        onChange   = onChange or apply,
        labelWidth = LABEL_W,
        sizeMax    = 40,
    })
    -- The header the block draws sits above its own top edge, so the gap here is
    -- measured to that rather than to the first row.
    box:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, -34)
    return box, function() box:Refresh() end
end

-- ── General ──────────────────────────────────────────────────────────────────
local function buildGeneralPanel(parent)
    local shell, panel = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("Swing Timer")
    UI.tint(header, C.red)

    local enableCB = createCheckbox(panel, "Enable swing timer", 280,
        "One bar per weapon hand, filling until your next swing. The offhand bar only shows with an offhand equipped.")
    enableCB:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)
    enableCB.OnChange = function(_, checked)
        stData().enabled = checked
        -- applyAll, not just applyVisibility: while the module is off it isn't
        -- listening for UNIT_ATTACK_SPEED, so a weapon swapped in the meantime
        -- would leave the offhand bar missing until the next one.
        if addon.SwingTimer then addon.SwingTimer.applyAll() end
        UI.RefreshTabDots()
    end

    local moveBtn = flatButton(panel, "Move", 80, 22)
    moveBtn:SetPoint("TOPLEFT", enableCB, "BOTTOMLEFT", 0, -10)
    moveBtn:SetScript("OnClick", function() UI.EnterMoveMode({ addon.SwingTimer }) end)

    -- ── Classes ─────────────────────────────────────────────────────────────
    -- A 3x3 grid filled column by column. The grid frame only exists to give the
    -- Size header below a bottom edge to anchor to.
    local CLASS_COL_W, CLASS_ROW_H, CLASS_PER_COL = 110, 24, 3
    local classGrid = CreateFrame("Frame", nil, panel)
    classGrid:SetSize(CLASS_COL_W * 3, CLASS_ROW_H * CLASS_PER_COL - 4)
    classGrid:SetPoint("TOPLEFT", moveBtn, "BOTTOMLEFT", 0, -12)

    local classCBs = {}
    for i, class in ipairs(addon.CLASSES or {}) do
        local token = class.token
        local cb = createCheckbox(panel, class.label, CLASS_COL_W - 10,
            ("Show the swing timer on %s characters. Untick every other class to "
                .. "have it on this one alone."):format(class.label))
        cb:SetPoint("TOPLEFT", classGrid, "TOPLEFT",
            math.floor((i - 1) / CLASS_PER_COL) * CLASS_COL_W,
            -((i - 1) % CLASS_PER_COL) * CLASS_ROW_H)
        local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[token]
        if cc then cb.text:SetTextColor(cc.r, cc.g, cc.b) end
        cb.OnChange = function(_, checked)
            local d = stData()
            d.classes = d.classes or {}
            -- false, not nil: every class is ticked by default, and applyDefaults
            -- would tick a cleared one straight back at the next login.
            d.classes[token] = checked
            if addon.SwingTimer then addon.SwingTimer.applyAll() end
        end
        classCBs[token] = cb
    end

    -- ── Size ────────────────────────────────────────────────────────────────
    local sizeHeader = sectionHeader(panel, classGrid, -22, "Size")

    local widthRow = stepperRow(panel, sizeHeader, -12, "Width:", {
        min = 60, max = 600, step = 10,
        get = function() return stData().width or 255 end,
        set = function(v) stData().width = v end,
    })

    local heightRow = stepperRow(panel, widthRow, -6, "Height:", {
        min = 6, max = 60, step = 1,
        get = function() return stData().height or 15 end,
        set = function(v) stData().height = v end,
    })

    local padRow = stepperRow(panel, heightRow, -6, "Padding:", {
        min = 0, max = 40, step = 1,
        get = function() return stData().spacing or 0 end,
        set = function(v) stData().spacing = v end,
    })
    attachTooltip(padRow.stepper, "Padding",
        "Gap between the mainhand and offhand bars.")

    -- ── Appearance ──────────────────────────────────────────────────────────
    local lookHeader = sectionHeader(panel, padRow, -22, "Appearance")

    local barColorRow = colorRow(panel, lookHeader, -12, "Bar color:",
        function()
            local c = stData().color or { 0, 0.118, 1 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().color = { r, g, b } end,
        "Bar color while nothing is queued. Also used by the offhand unless it has its own color.")

    local offColorCB = createCheckbox(panel, "Separate offhand color", 300,
        "Give the offhand bar its own color.")
    offColorCB:SetPoint("TOPLEFT", barColorRow, "BOTTOMLEFT", 0, -8)
    offColorCB.OnChange = function(_, checked)
        stData().offhandColorEnabled = checked
        apply()
    end

    local offColorRow = colorRow(panel, offColorCB, -8, "Offhand color:",
        function()
            local c = stData().offhandColor or { 0, 0.118, 1 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().offhandColor = { r, g, b } end,
        "Offhand bar color while nothing is queued.")

    local texRow = makeRow(panel, offColorRow, -6)
    local texLbl = rowLabel(texRow, "Texture:")
    local texDropdown = createScrollDropdown(texRow, 170,
        function() return addon.MediaList("statusbar", { fallback = "Blizzard" }) end,
        function(name)
            stData().texture = name
            apply()
        end,
        { preview = "statusbar", tipTitle = "Bar texture",
          tipBody = "Bar texture (from LibSharedMedia)." })
    texDropdown:SetPoint("LEFT", texLbl, "RIGHT", 10, 0)

    local backdropColorRow = colorRow(panel, texRow, -8, "Backdrop color:",
        function()
            local c = stData().backdropColor or { 0.04, 0.04, 0.06 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().backdropColor = { r, g, b } end,
        "Fill behind both bars, visible in their empty parts and the gap between them.")

    local backdropOpRow = stepperRow(panel, backdropColorRow, -6, "Backdrop opacity:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return stData().backdropOpacity or 85 end,
        set = function(v) stData().backdropOpacity = v end,
    })
    attachTooltip(backdropOpRow.stepper, "Backdrop opacity",
        "Stacks with the combat opacity settings below.")

    local outlineCB = createCheckbox(panel, "Show outline", 300,
        "A 1px border around the pair or each bar (see below).")
    outlineCB:SetPoint("TOPLEFT", backdropOpRow, "BOTTOMLEFT", 0, -10)
    outlineCB.OnChange = function(_, checked)
        stData().outline = checked
        apply()
    end

    local outlineModeRow = makeRow(panel, outlineCB, -8)
    local outlineModeLbl = rowLabel(outlineModeRow, "Outline around:")
    local outlineModeDD = createDropdown(outlineModeRow, 170, {
            { value = "around", label = "Both bars together" },
            { value = "each",   label = "Each bar separately" },
        },
        function() return stData().outlineMode or "around" end,
        function(v) stData().outlineMode = v end,
        apply,
        "Outline around",
        "Together: one border around both bars.\n\nSeparately: a border around each bar.")
    outlineModeDD:SetPoint("LEFT", outlineModeLbl, "RIGHT", 10, 0)

    local outlineColorRow = colorRow(panel, outlineModeRow, -6, "Outline color:",
        function()
            local c = stData().outlineColor or { 0, 0, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().outlineColor = { r, g, b } end)

    local sparkCB = createCheckbox(panel, "Show spark", 300,
        "A glow on the leading edge of the fill.")
    sparkCB:SetPoint("TOPLEFT", outlineColorRow, "BOTTOMLEFT", 0, -10)
    sparkCB.OnChange = function(_, checked)
        stData().spark = checked
        apply()
    end

    local sparkStyleRow = makeRow(panel, sparkCB, -8)
    local sparkStyleLbl = rowLabel(sparkStyleRow, "Spark style:")
    local sparkStyleDD = createDropdown(sparkStyleRow, 170, {
            { value = "glow",  label = "Soft glow" },
            { value = "solid", label = "Solid flat block" },
        },
        function() return stData().sparkStyle or "glow" end,
        function(v) stData().sparkStyle = v end,
        apply,
        "Spark style",
        { "Soft glow: a bright gradient blended into the fill.",
          "Solid flat block: an opaque block in the color below, giving a hard edge. Needs a few pixels of width." })
    sparkStyleDD:SetPoint("LEFT", sparkStyleLbl, "RIGHT", 10, 0)

    local sparkRow = stepperRow(panel, sparkStyleRow, -6, "Spark width:", {
        min = 1, max = 64, step = 1,
        get = function() return stData().sparkWidth or 2 end,
        set = function(v) stData().sparkWidth = v end,
    })

    local sparkColorRow = colorRow(panel, sparkRow, -6, "Spark color:",
        function()
            local c = stData().sparkColor or { 1, 1, 1 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().sparkColor = { r, g, b } end,
        "Drawn additively, so dark colors barely show.")

    -- ── Opacity ─────────────────────────────────────────────────────────────
    local opacityHeader = sectionHeader(panel, sparkColorRow, -22, "Opacity")

    local combatOpRow = stepperRow(panel, opacityHeader, -12, "In combat:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return stData().opacity or 100 end,
        set = function(v) stData().opacity = v end,
    })

    local oocOpRow = stepperRow(panel, combatOpRow, -6, "Out of combat:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return stData().opacityOOC or 50 end,
        set = function(v) stData().opacityOOC = v end,
    })
    attachTooltip(oocOpRow.stepper, "Out of combat opacity",
        "Fade the bars out of combat instead of hiding them. Edit Mode shows them at full opacity.")

    -- ── Queue coloring ──────────────────────────────────────────────────────
    local queueHeader = sectionHeader(panel, oocOpRow, -22, "Queue coloring")

    local queueCB = createCheckbox(panel, "Recolor while an ability is queued", 340,
        "Color the bar while Heroic Strike or Cleave is queued on your next swing.")
    queueCB:SetPoint("TOPLEFT", queueHeader, "BOTTOMLEFT", 0, -12)
    queueCB.OnChange = function(_, checked)
        stData().queueColors = checked
        apply()
    end

    local queueTargetRow = makeRow(panel, queueCB, -10)
    local queueTargetLbl = rowLabel(queueTargetRow, "Recolor:")
    local queueTargetDD = createDropdown(queueTargetRow, 170, {
            { value = "both", label = "Both bars" },
            { value = "main", label = "Mainhand only" },
            { value = "off",  label = "Offhand only" },
        },
        function() return stData().queueTarget or "both" end,
        function(v) stData().queueTarget = v end,
        apply,
        "Recolor",
        { "Which bars take the queued color. Both: the pair changes together.",
          "Mainhand only: just the bar the ability is spent on. Offhand only: just the offhand bar." })
    queueTargetDD:SetPoint("LEFT", queueTargetLbl, "RIGHT", 10, 0)

    local hsRow = colorRow(panel, queueTargetRow, -8, "Heroic Strike:",
        function()
            local c = stData().heroicStrikeColor or { 1, 0.863, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().heroicStrikeColor = { r, g, b } end)

    local cleaveRow = colorRow(panel, hsRow, -6, "Cleave:",
        function()
            local c = stData().cleaveColor or { 0, 1, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) stData().cleaveColor = { r, g, b } end)

    local function refreshPanel()
        local d = stData()
        enableCB:SetChecked(d.enabled or false)
        for token, cb in pairs(classCBs) do
            cb:SetChecked(not (d.classes and d.classes[token] == false))
        end
        outlineCB:SetChecked(d.outline ~= false)
        sparkCB:SetChecked(d.spark ~= false)
        offColorCB:SetChecked(d.offhandColorEnabled or false)
        queueCB:SetChecked(d.queueColors ~= false)
        widthRow.stepper.Refresh()
        heightRow.stepper.Refresh()
        padRow.stepper.Refresh()
        sparkRow.stepper.Refresh()
        combatOpRow.stepper.Refresh()
        oocOpRow.stepper.Refresh()
        backdropOpRow.stepper.Refresh()
        barColorRow.swatch.Refresh()
        offColorRow.swatch.Refresh()
        backdropColorRow.swatch.Refresh()
        outlineColorRow.swatch.Refresh()
        sparkColorRow.swatch.Refresh()
        hsRow.swatch.Refresh()
        cleaveRow.swatch.Refresh()
        outlineModeDD.Refresh()
        sparkStyleDD.Refresh()
        queueTargetDD.Refresh()
        texDropdown:setValue(d.texture or "Blizzard")
    end

    shell:SetScript("OnShow", refreshPanel)

    return shell
end

-- ── Texts ────────────────────────────────────────────────────────────────────
local function buildTextsPanel(parent)
    local shell, panel = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("Texts")
    UI.tint(header, C.red)

    local timerCB = createCheckbox(panel, "Show time until next attack", 300,
        "Seconds remaining, on the right of each bar.")
    timerCB:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)
    timerCB.OnChange = function(_, checked)
        stData().showTimer = checked
        apply()
    end

    local timerCombatCB = createCheckbox(panel, "Only show the timer in combat", 300,
        "Hide the countdown out of combat. Edit Mode always shows it.")
    timerCombatCB:SetPoint("TOPLEFT", timerCB, "BOTTOMLEFT", 0, -8)
    timerCombatCB.OnChange = function(_, checked)
        stData().timerCombatOnly = checked
        apply()
    end

    local timerZeroCB = createCheckbox(panel, "Hide the timer at zero", 300,
        "Hide the countdown at 0.0 while the swing is ready.")
    timerZeroCB:SetPoint("TOPLEFT", timerCombatCB, "BOTTOMLEFT", 0, -8)
    timerZeroCB.OnChange = function(_, checked)
        stData().timerHideZero = checked
        apply()
    end

    local labelCB = createCheckbox(panel, "Show Mainhand / Offhand labels", 300,
        "Which hand each bar belongs to, on the left of the bar.")
    labelCB:SetPoint("TOPLEFT", timerZeroCB, "BOTTOMLEFT", 0, -8)
    labelCB.OnChange = function(_, checked)
        stData().showLabel = checked
        apply()
    end

    -- Label reads the engine's constant so the two can't drift apart.
    local previewSecs = (addon.SwingTimer and addon.SwingTimer.previewSeconds) or 20
    local previewBtn = flatButton(panel, "Preview text (" .. previewSecs .. "s)", 150, 22)
    previewBtn:SetPoint("TOPLEFT", labelCB, "BOTTOMLEFT", 0, -12)
    previewBtn:SetScript("OnClick", function()
        if addon.SwingTimer then addon.SwingTimer.previewText() end
    end)
    attachTooltip(previewBtn, "Preview text",
        { "Show both texts and combat visuals for 20 seconds to preview font and offset settings.",
          "Overrides the toggles above and out-of-combat opacity. Click again to restart. Needs the swing timer enabled." })

    local timerFontEnd, refreshTimerFont =
        fontSection(panel, previewBtn, "Timer text", "timerFont")
    local _, refreshLabelFont =
        fontSection(panel, timerFontEnd, "Mainhand / Offhand text", "labelFont")

    shell:SetScript("OnShow", function()
        local d = stData()
        timerCB:SetChecked(d.showTimer ~= false)
        timerCombatCB:SetChecked(d.timerCombatOnly or false)
        timerZeroCB:SetChecked(d.timerHideZero or false)
        labelCB:SetChecked(d.showLabel ~= false)
        refreshTimerFont()
        refreshLabelFont()
    end)

    return shell
end

-- ── Reset spells ─────────────────────────────────────────────────────────────
-- C_Spell.GetSpellInfo is the 1.15 form; the global is still there on older
-- builds. Either can come back empty for an ID this client doesn't know.
local function spellName(id)
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(id)
        return info and info.name
    end
    if GetSpellInfo then return (GetSpellInfo(id)) end
    return nil
end

local RESET_LIST_DESC = {
    "Casting one of these restarts your swing timer.",
    "Cast-time spells reset it already; list instants and item uses here.",
}

local function buildResetSpellsPanel(parent)
    local shell, panel, refreshScroll = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("Swing reset spells")
    UI.tint(header, C.red)

    UI.infoIcon(header, RESET_LIST_DESC)

    local addWrap = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    addWrap:SetSize(80, 22)
    addWrap:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)
    applyBackdrop(addWrap, 1, C.panelDark, C.tabBorder)
    addWrap:EnableMouse(true)

    local addBox = CreateFrame("EditBox", nil, addWrap)
    addBox:SetPoint("TOPLEFT", 5, 0)
    addBox:SetPoint("BOTTOMRIGHT", -5, 0)
    addBox:SetAutoFocus(false)
    addBox:SetFontObject("GameFontNormal")
    addBox:SetMaxLetters(8)
    UI.tint(addBox, C.textWhite)
    addWrap:SetScript("OnEnter", function() UI.tintBorder(addWrap, C.red) end)
    addWrap:SetScript("OnLeave", function() UI.tintBorder(addWrap, C.tabBorder) end)
    attachTooltip(addWrap, "Spell ID", "The spell or item effect ID, as shown on Wowhead.")

    local addBtn      = flatButton(panel, "Add", 60, 22)
    local defaultsBtn = flatButton(panel, "Restore defaults", 130, 22)
    addBtn:SetPoint("LEFT", addWrap, "RIGHT", 6, 0)
    defaultsBtn:SetPoint("LEFT", addBtn, "RIGHT", 10, 0)

    local errorText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    errorText:SetPoint("TOPLEFT", addWrap, "BOTTOMLEFT", 0, -6)
    errorText:SetText("")
    UI.tint(errorText, C.red)

    -- Rows are pooled: the list is rebuilt on every add/remove, and creating
    -- frames per rebuild would leak them for the session.
    local rows, rebuildList = {}, nil

    local function makeSpellRow()
        local row = CreateFrame("Frame", nil, panel)
        row:SetSize(340, 20)

        local id = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        id:SetPoint("LEFT", 2, 0); id:SetWidth(56); id:SetJustifyH("LEFT")
        UI.tint(id, C.textGrey)

        local name = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        name:SetPoint("LEFT", id, "RIGHT", 6, 0); name:SetWidth(220); name:SetJustifyH("LEFT")
        UI.tint(name, C.textWhite)

        local remove = flatButton(row, "X", 20, 18)
        remove:SetPoint("LEFT", name, "RIGHT", 6, 0)
        UI.tint(remove.label, C.red)
        remove:SetScript("OnClick", function()
            local list = resetList()
            -- A removed default is stored as false, not cleared: applyDefaults()
            -- refills nil keys at login, which would bring it straight back.
            if addon.SwingTimer and addon.SwingTimer.defaultResetSpells[row.spellID] then
                list[row.spellID] = false
            else
                list[row.spellID] = nil
            end
            rebuildList()
        end)

        row.id, row.name = id, name
        return row
    end

    function rebuildList()
        local ids = {}
        for id, on in pairs(resetList()) do
            if on and type(id) == "number" then ids[#ids + 1] = id end
        end
        table.sort(ids)

        while #rows < #ids do rows[#rows + 1] = makeSpellRow() end

        local prevRow
        for i, id in ipairs(ids) do
            local row = rows[i]
            row:ClearAllPoints()
            if prevRow then
                row:SetPoint("TOPLEFT", prevRow, "BOTTOMLEFT", 0, -2)
            else
                row:SetPoint("TOPLEFT", errorText, "BOTTOMLEFT", 0, -8)
            end
            row.spellID = id
            row.id:SetText(tostring(id))
            row.name:SetText(spellName(id) or "|cff888888(unknown to this client)|r")
            row:Show()
            prevRow = row
        end
        -- Unanchored as well as hidden: a hidden frame keeps its position, and
        -- findLowestBottom() would size the scroll area around the leftovers.
        for i = #ids + 1, #rows do
            rows[i]:Hide()
            rows[i]:ClearAllPoints()
        end
        refreshScroll()
    end

    local function addSpell()
        local id = tonumber(addBox:GetText())
        if not id or id <= 0 or id ~= math.floor(id) then
            errorText:SetText("Enter a numeric spell ID.")
            return
        end
        errorText:SetText("")
        resetList()[id] = true
        addBox:SetText("")
        addBox:ClearFocus()
        rebuildList()
    end

    addBtn:SetScript("OnClick", addSpell)
    addBox:SetScript("OnEnterPressed", addSpell)
    addBox:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)

    defaultsBtn:SetScript("OnClick", function()
        local list = resetList()
        for id in pairs(list) do list[id] = nil end
        for id, on in pairs(addon.SwingTimer and addon.SwingTimer.defaultResetSpells or {}) do
            list[id] = on
        end
        errorText:SetText("")
        rebuildList()
    end)

    shell:SetScript("OnShow", function()
        errorText:SetText("")
        rebuildList()
    end)

    return shell
end

-- ── Ranged ───────────────────────────────────────────────────────────────────
local RANGED_DESC = {
    "Shrinking: Auto Shot is on cooldown. Move and cast freely.",
    "Growing: Auto Shot is winding up. Stand still and don't cast.",
    "Middle zone: Multi-Shot here clips the next Auto Shot.",
}

local function buildRangedPanel(parent)
    local shell, panel = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("Ranged")
    UI.tint(header, C.red)

    UI.infoIcon(header, RANGED_DESC)

    local enableCB = createCheckbox(panel, "Enable Auto Shot timer", 280,
        { "Show an Auto Shot bar for timing Multi-Shot.", "Hunters only." })
    enableCB:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)
    enableCB.OnChange = function(_, checked)
        rtData().enabled = checked
        if addon.RangedTimer then addon.RangedTimer.applyAll() end
        UI.RefreshTabDots()
    end

    local moveBtn = flatButton(panel, "Move", 80, 22)
    moveBtn:SetPoint("TOPLEFT", enableCB, "BOTTOMLEFT", 0, -10)
    moveBtn:SetScript("OnClick", function() UI.EnterMoveMode({ addon.RangedTimer }) end)

    -- ── Size ────────────────────────────────────────────────────────────────
    local sizeHeader = sectionHeader(panel, moveBtn, -22, "Size")

    local widthRow = stepperRow(panel, sizeHeader, -12, "Width:", {
        min = 60, max = 600, step = 10, onChange = applyRanged,
        get = function() return rtData().width or 255 end,
        set = function(v) rtData().width = v end,
    })

    local heightRow = stepperRow(panel, widthRow, -6, "Height:", {
        min = 6, max = 60, step = 1, onChange = applyRanged,
        get = function() return rtData().height or 13 end,
        set = function(v) rtData().height = v end,
    })

    -- ── Appearance ──────────────────────────────────────────────────────────
    local lookHeader = sectionHeader(panel, heightRow, -22, "Appearance")

    local cooldownColorRow = colorRow(panel, lookHeader, -12, "Cooldown color:",
        function()
            local c = rtData().cooldownColor or { 0.95, 0.95, 0.95 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) rtData().cooldownColor = { r, g, b } end,
        "Bar color while shrinking: Auto Shot on cooldown, you can move and cast.",
        applyRanged)

    local windupColorRow = colorRow(panel, cooldownColorRow, -6, "Wind-up color:",
        function()
            local c = rtData().windupColor or { 0.8, 0, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) rtData().windupColor = { r, g, b } end,
        "Bar color while growing: Auto Shot winding up, stand still. A sliver in the centre means it's waiting for you to stop moving or casting.",
        applyRanged)

    local texRow = makeRow(panel, windupColorRow, -6)
    local texLbl = rowLabel(texRow, "Texture:")
    local texDropdown = createScrollDropdown(texRow, 170,
        function() return addon.MediaList("statusbar", { fallback = "Blizzard" }) end,
        function(name)
            rtData().texture = name
            applyRanged()
        end,
        { preview = "statusbar", tipTitle = "Bar texture",
          tipBody = "Bar texture (from LibSharedMedia)." })
    texDropdown:SetPoint("LEFT", texLbl, "RIGHT", 10, 0)

    local backdropColorRow = colorRow(panel, texRow, -8, "Backdrop color:",
        function()
            local c = rtData().backdropColor or { 0.04, 0.04, 0.06 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) rtData().backdropColor = { r, g, b } end,
        "Fill behind the bar, visible as it narrows.",
        applyRanged)

    local backdropOpRow = stepperRow(panel, backdropColorRow, -6, "Backdrop opacity:", {
        min = 0, max = 100, step = 5, suffix = "%", onChange = applyRanged,
        get = function() return rtData().backdropOpacity or 85 end,
        set = function(v) rtData().backdropOpacity = v end,
    })
    attachTooltip(backdropOpRow.stepper, "Backdrop opacity",
        "Stacks with the opacity settings below.")

    local outlineCB = createCheckbox(panel, "Show outline", 300,
        "A one-pixel border around the bar.")
    outlineCB:SetPoint("TOPLEFT", backdropOpRow, "BOTTOMLEFT", 0, -10)
    outlineCB.OnChange = function(_, checked)
        rtData().outline = checked
        applyRanged()
    end

    local outlineColorRow = colorRow(panel, outlineCB, -8, "Outline color:",
        function()
            local c = rtData().outlineColor or { 0, 0, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) rtData().outlineColor = { r, g, b } end,
        nil, applyRanged)

    -- ── Multi-Shot ──────────────────────────────────────────────────────────
    local multiHeader = sectionHeader(panel, outlineColorRow, -22, "Multi-Shot")

    local clipCB = createCheckbox(panel, "Show Multi-Shot clip zone", 300,
        { "Marks where a Multi-Shot cast would push back the next Auto Shot. Fire before the shrinking bar enters the zone.",
          "Scales with attack speed, plus a small latency margin." })
    clipCB:SetPoint("TOPLEFT", multiHeader, "BOTTOMLEFT", 0, -12)
    clipCB.OnChange = function(_, checked)
        rtData().clipZone = checked
        applyRanged()
    end

    local clipColorRow = colorRow(panel, clipCB, -8, "Clip zone color:",
        function()
            local c = rtData().clipColor or { 1, 0, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) rtData().clipColor = { r, g, b } end,
        nil, applyRanged)

    local clipOpRow = stepperRow(panel, clipColorRow, -6, "Clip zone opacity:", {
        min = 0, max = 100, step = 5, suffix = "%", onChange = applyRanged,
        get = function() return rtData().clipOpacity or 70 end,
        set = function(v) rtData().clipOpacity = v end,
    })
    attachTooltip(clipOpRow.stepper, "Clip zone opacity",
        "Below 100% the bar shows through the zone.")

    local multiTintCB = createCheckbox(panel, "Recolor after Multi-Shot", 300,
        "Recolor the cooldown bar for 1 second after a Multi-Shot, to confirm it went out in time.")
    multiTintCB:SetPoint("TOPLEFT", clipOpRow, "BOTTOMLEFT", 0, -10)
    multiTintCB.OnChange = function(_, checked)
        rtData().multiShotTint = checked
        applyRanged()
    end

    local multiColorRow = colorRow(panel, multiTintCB, -8, "Multi-Shot color:",
        function()
            local c = rtData().multiShotColor or { 0.8, 0.64, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) rtData().multiShotColor = { r, g, b } end,
        nil, applyRanged)

    local retryCB = createCheckbox(panel, "Show Auto Shot retry delay", 300,
        "When Auto Shot can't fire (out of range, facing away) the game retries after 0.5s. On: show that wait as a short cooldown.")
    retryCB:SetPoint("TOPLEFT", multiColorRow, "BOTTOMLEFT", 0, -10)
    retryCB.OnChange = function(_, checked)
        rtData().retryDelay = checked
        applyRanged()
    end

    -- ── Opacity ─────────────────────────────────────────────────────────────
    local opacityHeader = sectionHeader(panel, retryCB, -22, "Opacity")

    local combatOpRow = stepperRow(panel, opacityHeader, -12, "In combat:", {
        min = 0, max = 100, step = 5, suffix = "%", onChange = applyRanged,
        get = function() return rtData().opacity or 100 end,
        set = function(v) rtData().opacity = v end,
    })
    attachTooltip(combatOpRow.stepper, "In combat opacity",
        "Also used while Auto Shot is on.")

    local oocOpRow = stepperRow(panel, combatOpRow, -6, "Out of combat:", {
        min = 0, max = 100, step = 5, suffix = "%", onChange = applyRanged,
        get = function() return rtData().opacityOOC or 50 end,
        set = function(v) rtData().opacityOOC = v end,
    })
    attachTooltip(oocOpRow.stepper, "Out of combat opacity",
        "Fade the bar out of combat instead of hiding it. Edit Mode shows it at full opacity.")

    -- ── Text ────────────────────────────────────────────────────────────────
    local textHeader = sectionHeader(panel, oocOpRow, -22, "Text")

    local timerCB = createCheckbox(panel, "Show time until next shot", 300,
        "Seconds until Auto Shot fires, including the wind-up.")
    timerCB:SetPoint("TOPLEFT", textHeader, "BOTTOMLEFT", 0, -12)
    timerCB.OnChange = function(_, checked)
        rtData().showTimer = checked
        applyRanged()
    end

    local alignRow = makeRow(panel, timerCB, -10)
    local alignLbl = rowLabel(alignRow, "Timer position:")
    local alignDD = createDropdown(alignRow, 170, {
            { value = "LEFT",   label = "Left" },
            { value = "CENTER", label = "Center" },
            { value = "RIGHT",  label = "Right" },
        },
        function() return rtData().timerAlign or "RIGHT" end,
        function(v) rtData().timerAlign = v end,
        applyRanged,
        "Timer position",
        "Countdown position. Center sits over the Multi-Shot clip zone.")
    alignDD:SetPoint("LEFT", alignLbl, "RIGHT", 10, 0)

    local _, refreshTimerFont = fontSection(panel, alignRow, "Timer text", nil,
        function() return addon.Font.Block(rtData(), "timerFont") end, applyRanged)

    shell:SetScript("OnShow", function()
        local d = rtData()
        enableCB:SetChecked(d.enabled or false)
        outlineCB:SetChecked(d.outline == true)
        clipCB:SetChecked(d.clipZone ~= false)
        multiTintCB:SetChecked(d.multiShotTint ~= false)
        retryCB:SetChecked(d.retryDelay ~= false)
        timerCB:SetChecked(d.showTimer ~= false)
        widthRow.stepper.Refresh()
        heightRow.stepper.Refresh()
        backdropOpRow.stepper.Refresh()
        clipOpRow.stepper.Refresh()
        combatOpRow.stepper.Refresh()
        oocOpRow.stepper.Refresh()
        cooldownColorRow.swatch.Refresh()
        windupColorRow.swatch.Refresh()
        backdropColorRow.swatch.Refresh()
        outlineColorRow.swatch.Refresh()
        clipColorRow.swatch.Refresh()
        multiColorRow.swatch.Refresh()
        alignDD.Refresh()
        texDropdown:setValue(d.texture or "Blizzard")
        refreshTimerFont()
    end)

    return shell
end

-- ── Tab ──────────────────────────────────────────────────────────────────────
local function buildSwingTimerShell(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { hidden = true })

    addSubTab("general", "General",      80,  buildGeneralPanel)
    addSubTab("texts",   "Texts",        70,  buildTextsPanel)
    addSubTab("reset",   "Reset Spells", 110, buildResetSpellsPanel)
    addSubTab("ranged",  "Ranged",       70,  buildRangedPanel)

    selectSubTab(panel, "general")
    return panel
end

-- Lit by either bar, so a hunter running only the Ranged one still sees it on.
UI.RegisterTab({ key = "swingtimer", label = "Swingtimer", order = 15, group = "combat",
    desc = "Melee and ranged swing bars, texts and reset spells",
    build = buildSwingTimerShell,
    status = function()
        local s = addon.db and addon.db.settings
        if not s then return false end
        return (s.swingTimer and s.swingTimer.enabled)
            or (s.rangedTimer and s.rangedTimer.enabled) or false
    end })
