-- GCD module: settings UI. Loads only alongside core (## Dependencies), so the
-- shared namespace and its widget toolkit always exist.
local addon = _G.DrievEssentials
if not addon then return end

local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

local applyBackdrop     = W.applyBackdrop
local attachTooltip     = W.attachTooltip
local buildStepper      = W.buildStepper
local createCheckbox    = W.createCheckbox
local createColorSwatch = W.createColorSwatch
local createDropdown    = W.createDropdown
local flatButton        = W.flatButton
local makeScrollPanel   = W.makeScrollPanel
local makeSubTabPanel   = W.makeSubTabPanel
local selectSubTab      = W.selectSubTab

-- Re-read live, never captured at build time, so a profile switch (which
-- repoints addon.db) is picked up on the next OnShow.
local function gcdData()
    addon.db.settings.gcd = addon.db.settings.gcd or {}
    return addon.db.settings.gcd
end

local function blockList()
    local d = gcdData()
    d.blocklist = d.blocklist or {}
    return d.blocklist
end

-- Every change goes back through the engine's one re-derive entry point.
local function apply()
    if addon.GCD then addon.GCD.applyLayout() end
end

local function applyAll()
    if addon.GCD then addon.GCD.applyAll() end
end

-- ── Row helpers ──────────────────────────────────────────────────────────────
-- The panels are a stack of [label][control] rows, so the three shapes they use
-- are built once here rather than spelled out a dozen times.
local LABEL_W = 140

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

local function colorRow(parent, above, dy, text, get, set, tipBody)
    local row = makeRow(parent, above, dy)
    local lbl = rowLabel(row, text)
    local sw  = createColorSwatch(row, get, set, apply, { hover = true })
    sw:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
    attachTooltip(sw, text, tipBody)
    row.swatch = sw
    return row
end

local function stepperRow(parent, above, dy, text, opts)
    local row = makeRow(parent, above, dy)
    local lbl = rowLabel(row, text)
    opts.onChange   = opts.onChange or apply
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

local function sectionHeader(panel, above, dy, text)
    local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    fs:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, dy)
    fs:SetText(text)
    UI.tint(fs, C.red)
    return fs
end

-- ── General ──────────────────────────────────────────────────────────────────
local function buildGeneralPanel(parent)
    local shell, panel = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("GCD Tracker")
    UI.tint(header, C.red)

    local enableCB = createCheckbox(panel, "Enable GCD tracker", 300,
        "Puts an icon on a moving track for every spell you cast, newest first, "
            .. "so you can read back what you just did.")
    enableCB:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)
    enableCB.OnChange = function(_, checked)
        gcdData().enabled = checked
        applyAll()
        UI.RefreshTabDots()
    end

    local moveBtn = flatButton(panel, "Move", 80, 22)
    moveBtn:SetPoint("TOPLEFT", enableCB, "BOTTOMLEFT", 0, -10)
    moveBtn:SetScript("OnClick", function() UI.EnterMoveMode({ addon.GCD }) end)

    local testBtn = flatButton(panel, "Test", 80, 22)
    testBtn:SetPoint("LEFT", moveBtn, "RIGHT", 8, 0)
    testBtn:SetScript("OnClick", function()
        if addon.GCD then addon.GCD.preview() end
    end)
    attachTooltip(testBtn, "Test",
        { "Sends a run of icons across the track, spaced exactly as a rotation "
            .. "cast on every global would space them.",
          "The art is borrowed from your action bars, so it looks like the real "
            .. "thing. The tracker has to be enabled for there to be anything to "
            .. "send them to." })

    -- ── Track ───────────────────────────────────────────────────────────────
    local trackHeader = sectionHeader(panel, moveBtn, -22, "Track")

    local dirRow = makeRow(panel, trackHeader, -12)
    local dirLbl = rowLabel(dirRow, "Direction:")
    local dirDD = createDropdown(dirRow, 170, {
            { value = "left",  label = "Right to left" },
            { value = "right", label = "Left to right" },
            { value = "up",    label = "Bottom to top" },
            { value = "down",  label = "Top to bottom" },
        },
        function() return gcdData().direction or "left" end,
        function(v) gcdData().direction = v end,
        apply,
        "Direction",
        { "The way icons travel. A new cast always appears at the end they set "
            .. "off from, so right to left puts the newest icon on the right.",
          "The up and down options turn the track on its side; the frame "
            .. "re-sizes itself to match." })
    dirDD:SetPoint("LEFT", dirLbl, "RIGHT", 10, 0)

    local sizeRow = stepperRow(panel, dirRow, -6, "Icon size:", {
        min = 8, max = 96, step = 1,
        get = function() return gcdData().iconSize or 32 end,
        set = function(v) gcdData().iconSize = v end,
    })

    local countRow = stepperRow(panel, sizeRow, -6, "Icons shown:", {
        min = 1, max = 20, step = 1,
        get = function() return gcdData().iconCount or 5 end,
        set = function(v) gcdData().iconCount = v end,
    })
    attachTooltip(countRow.stepper, "Icons shown",
        "How many icons long the track is. An icon fades out as it leaves the "
            .. "last slot, so this is also how far back the history reaches.")

    local spacingRow = stepperRow(panel, countRow, -6, "Spacing:", {
        min = 0, max = 30, step = 1, suffix = "px",
        get = function() return gcdData().spacing or 2 end,
        set = function(v) gcdData().spacing = v end,
    })
    attachTooltip(spacingRow.stepper, "Spacing",
        "Gap between icons. It counts towards the distance each icon travels, so "
            .. "widening it does not make them arrive any closer together.")

    local speedRow = stepperRow(panel, spacingRow, -6, "Seconds per icon:", {
        min = 0.2, max = 6, step = 0.1, valueWidth = 40, suffix = "sec",
        format = function(v) return string.format("%.1f", v) end,
        get = function() return gcdData().travel or 1.5 end,
        set = function(v) gcdData().travel = v end,
    })
    attachTooltip(speedRow.stepper, "Seconds per icon",
        { "How long an icon takes to move one slot along. At 1.5 — the Classic "
            .. "global cooldown — a rotation cast on every global drops each icon "
            .. "exactly one slot behind the last, with no gaps and no overlap.",
          "Lower values scroll faster and spread your casts further apart; higher "
            .. "values keep each icon on screen longer.",
          "Cast quicker than this and the push below takes over, so this is the "
            .. "speed the track settles back to rather than a speed limit." })

    local pushCB = createCheckbox(panel, "Push the track along for a new cast", 320,
        "Casting quicker than the track scrolls shoves the whole thing along to "
            .. "make room, and the new icon slides straight in — so pressing a "
            .. "button always shows up immediately. Off: the new icon waits at "
            .. "the edge until the track has scrolled far enough on its own.")
    pushCB:SetPoint("TOPLEFT", speedRow, "BOTTOMLEFT", 0, -10)
    pushCB.OnChange = function(_, checked)
        gcdData().push = checked
        apply()
    end

    local pushTimeRow = stepperRow(panel, pushCB, -10, "Push time:", {
        min = 0.02, max = 0.6, step = 0.02, valueWidth = 40, suffix = "sec",
        format = function(v) return string.format("%.2f", v) end,
        get = function() return gcdData().pushTime or 0.12 end,
        set = function(v) gcdData().pushTime = v end,
    })
    attachTooltip(pushTimeRow.stepper, "Push time",
        { "How long the shove takes. It eases off rather than stopping dead, so "
            .. "the track never changes speed abruptly.",
          "Short feels snappier and is closer to an instant jump; longer reads "
            .. "as a smoother slide. Every icon keeps its exact spacing either "
            .. "way — the whole track moves as one piece." })

    -- ── Visibility ──────────────────────────────────────────────────────────
    local visHeader = sectionHeader(panel, pushTimeRow, -22, "Visibility")

    local opRow = stepperRow(panel, visHeader, -12, "Opacity in combat:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return gcdData().opacity or 100 end,
        set = function(v) gcdData().opacity = v end,
    })

    local oocRow = stepperRow(panel, opRow, -6, "Opacity out of combat:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return gcdData().opacityOOC or 60 end,
        set = function(v) gcdData().opacityOOC = v end,
    })
    attachTooltip(oocRow.stepper, "Opacity out of combat",
        "Lets the track fade back when you are not fighting instead of being "
            .. "turned off. Edit Mode always shows it at full opacity so it stays "
            .. "draggable.")

    local hideOOCCB = createCheckbox(panel, "Hide entirely out of combat", 300,
        "Stronger than the opacity above: the track is not drawn at all until "
            .. "you enter combat. Anything on it when combat ends disappears with it.")
    hideOOCCB:SetPoint("TOPLEFT", oocRow, "BOTTOMLEFT", 0, -10)
    hideOOCCB.OnChange = function(_, checked)
        gcdData().hideOOC = checked
        applyAll()
    end

    -- ── Behaviour ───────────────────────────────────────────────────────────
    local behaveHeader = sectionHeader(panel, hideOOCCB, -22, "Behaviour")

    local cancelCB = createCheckbox(panel, "Cross out cancelled casts", 320,
        "A cast you interrupt, move out of, or have kicked keeps its icon and "
            .. "gets a red cross over it, so a clipped cast is still visible in "
            .. "the history.")
    cancelCB:SetPoint("TOPLEFT", behaveHeader, "BOTTOMLEFT", 0, -12)
    cancelCB.OnChange = function(_, checked)
        gcdData().showCancel = checked
        apply()
    end

    local tooltipCB = createCheckbox(panel, "Show a tooltip on hover", 320,
        "Hovering an icon shows the spell's tooltip. Test icons have no spell "
            .. "behind them, so they never show one.")
    tooltipCB:SetPoint("TOPLEFT", cancelCB, "BOTTOMLEFT", 0, -8)
    tooltipCB.OnChange = function(_, checked)
        gcdData().tooltips = checked
        apply()
    end

    local pauseCB = createCheckbox(panel, "Pause the track while hovering", 320,
        "Holds everything still while the mouse is on an icon, then carries on "
            .. "from where it stopped rather than jumping ahead to catch up.")
    pauseCB:SetPoint("TOPLEFT", tooltipCB, "BOTTOMLEFT", 0, -8)
    pauseCB.OnChange = function(_, checked)
        gcdData().pauseOnHover = checked
        apply()
    end

    local clickCB = createCheckbox(panel, "Ctrl+Alt click an icon to block it", 320,
        "Adds that spell to the blocklist on the spot, which is quicker than "
            .. "looking its ID up.")
    clickCB:SetPoint("TOPLEFT", pauseCB, "BOTTOMLEFT", 0, -8)
    clickCB.OnChange = function(_, checked)
        gcdData().clickBlock = checked
        apply()
    end

    local mouseNote = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    mouseNote:SetPoint("TOPLEFT", clickCB, "BOTTOMLEFT", 0, -8)
    mouseNote:SetWidth(330)
    mouseNote:SetJustifyH("LEFT")
    mouseNote:SetText("With all three of these off the icons stop taking the mouse, "
        .. "so clicks pass straight through to whatever is behind them.")
    UI.tint(mouseNote, C.textDim)

    local function refreshPanel()
        local d = gcdData()
        enableCB:SetChecked(d.enabled or false)
        pushCB:SetChecked(d.push ~= false)
        hideOOCCB:SetChecked(d.hideOOC or false)
        cancelCB:SetChecked(d.showCancel ~= false)
        tooltipCB:SetChecked(d.tooltips ~= false)
        pauseCB:SetChecked(d.pauseOnHover ~= false)
        clickCB:SetChecked(d.clickBlock ~= false)
        sizeRow.stepper.Refresh()
        countRow.stepper.Refresh()
        spacingRow.stepper.Refresh()
        speedRow.stepper.Refresh()
        pushTimeRow.stepper.Refresh()
        opRow.stepper.Refresh()
        oocRow.stepper.Refresh()
        dirDD.Refresh()
    end

    shell:SetScript("OnShow", refreshPanel)
    return shell
end

-- ── Appearance ───────────────────────────────────────────────────────────────
local function buildAppearancePanel(parent)
    local shell, panel = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("Icons")
    UI.tint(header, C.red)

    -- Only ever shown when a skin is actually attached: the two settings below
    -- it keep working with Masque installed but the group switched off, and
    -- saying otherwise would send people looking for a bug.
    local masqueNote = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    masqueNote:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -8)
    masqueNote:SetWidth(330)
    masqueNote:SetJustifyH("LEFT")
    masqueNote:SetText("Masque is skinning these icons, so it owns the zoom and the "
        .. "border below. Turn the \"GCD Tracker\" group off in Masque to get them back.")
    UI.tint(masqueNote, C.textDim)
    masqueNote:Hide()

    local zoomCB = createCheckbox(panel, "Zoom icons", 300,
        "Crops the border baked into the edge of every icon file, so the art "
            .. "fills the square instead of sitting inside a grey frame.")
    zoomCB:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -12)
    zoomCB.OnChange = function(_, checked)
        gcdData().zoom = checked
        apply()
    end

    local borderCB = createCheckbox(panel, "Border around each icon", 300,
        "A thin outline per icon. Pairs with zoom: the cropped art gets a clean "
            .. "edge of your own instead of the one from the file.")
    borderCB:SetPoint("TOPLEFT", zoomCB, "BOTTOMLEFT", 0, -8)
    borderCB.OnChange = function(_, checked)
        gcdData().border = checked
        apply()
    end

    local borderSizeRow = stepperRow(panel, borderCB, -10, "Border thickness:", {
        min = 1, max = 6, step = 1, suffix = "px",
        get = function() return gcdData().borderSize or 1 end,
        set = function(v) gcdData().borderSize = v end,
    })

    local borderColorRow = colorRow(panel, borderSizeRow, -6, "Border color:",
        function()
            local c = gcdData().borderColor or { 0, 0, 0 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) gcdData().borderColor = { r, g, b } end)

    -- ── Fading ──────────────────────────────────────────────────────────────
    local fadeHeader = sectionHeader(panel, borderColorRow, -22, "Fading")

    local fadeCB = createCheckbox(panel, "Fade out at the end of the track", 320,
        "An icon leaving the last slot fades as it goes, rather than vanishing "
            .. "the moment it passes the edge.")
    fadeCB:SetPoint("TOPLEFT", fadeHeader, "BOTTOMLEFT", 0, -12)
    fadeCB.OnChange = function(_, checked)
        gcdData().fade = checked
        apply()
    end

    local fadeInCB = createCheckbox(panel, "Fade in on arrival", 320,
        "A new icon takes a fraction of a second to reach full opacity instead "
            .. "of appearing outright.")
    fadeInCB:SetPoint("TOPLEFT", fadeCB, "BOTTOMLEFT", 0, -8)
    fadeInCB.OnChange = function(_, checked)
        gcdData().fadeIn = checked
        apply()
    end

    -- ── Background ──────────────────────────────────────────────────────────
    local bgHeader = sectionHeader(panel, fadeInCB, -22, "Background")

    local bgCB = createCheckbox(panel, "Show a background behind the track", 320,
        "Fills the whole track, including the slots nothing has reached yet. "
            .. "Useful for placing it; most setups leave it off.")
    bgCB:SetPoint("TOPLEFT", bgHeader, "BOTTOMLEFT", 0, -12)
    bgCB.OnChange = function(_, checked)
        gcdData().backdrop = checked
        apply()
    end

    local bgColorRow = colorRow(panel, bgCB, -10, "Background color:",
        function()
            local c = gcdData().backdropColor or { 0.04, 0.04, 0.06 }
            return c[1], c[2], c[3]
        end,
        function(r, g, b) gcdData().backdropColor = { r, g, b } end)

    local bgOpRow = stepperRow(panel, bgColorRow, -6, "Background opacity:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return gcdData().backdropOpacity or 60 end,
        set = function(v) gcdData().backdropOpacity = v end,
    })
    attachTooltip(bgOpRow.stepper, "Background opacity",
        "Stacks with the combat opacity settings on the General tab rather than "
            .. "replacing them.")

    local emptyCB = createCheckbox(panel, "Hide the background while empty", 320,
        "The background only exists while there is something on the track, so "
            .. "nothing is left sitting on your screen between pulls.")
    emptyCB:SetPoint("TOPLEFT", bgOpRow, "BOTTOMLEFT", 0, -10)
    emptyCB.OnChange = function(_, checked)
        gcdData().hideEmpty = checked
        apply()
    end

    local function refreshPanel()
        local d = gcdData()
        -- The note sits between the header and the first control, so whichever
        -- of the two the controls hang off has to be re-anchored with it.
        local skinned = addon.GCD and addon.GCD.masqueSkinned and addon.GCD.masqueSkinned()
        masqueNote:SetShown(skinned or false)
        zoomCB:ClearAllPoints()
        zoomCB:SetPoint("TOPLEFT", skinned and masqueNote or header, "BOTTOMLEFT", 0, -12)

        zoomCB:SetChecked(d.zoom ~= false)
        borderCB:SetChecked(d.border ~= false)
        fadeCB:SetChecked(d.fade ~= false)
        fadeInCB:SetChecked(d.fadeIn ~= false)
        bgCB:SetChecked(d.backdrop == true)
        emptyCB:SetChecked(d.hideEmpty ~= false)
        borderSizeRow.stepper.Refresh()
        bgOpRow.stepper.Refresh()
        borderColorRow.swatch.Refresh()
        bgColorRow.swatch.Refresh()
    end

    shell:SetScript("OnShow", refreshPanel)
    return shell
end

-- ── Blocklist ────────────────────────────────────────────────────────────────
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

local BLOCKLIST_DESC = {
    "Spells on this list never get an icon. It starts empty — everything you "
        .. "cast shows up until you say otherwise.",
    "Worth knowing: a few abilities fire a cast event per shot or per hit rather "
        .. "than once — ranged auto-attacks especially. If one of those is "
        .. "crowding the track out, this is where to silence it.",
}

-- Set by the panel builder so an icon ctrl+alt clicked in the world updates the
-- list if it happens to be open (see GCD.lua).
addon.GCDUI = addon.GCDUI or {}

local function buildBlocklistPanel(parent)
    local shell, panel, refreshScroll = makeScrollPanel(parent)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText("Blocklist")
    UI.tint(header, C.red)

    -- A FontString has no scripts to hook, so the header's hover help goes on an
    -- invisible frame laid over it.
    local hint = CreateFrame("Frame", nil, panel)
    hint:SetPoint("TOPLEFT",     header, "TOPLEFT",     0, 0)
    hint:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
    hint:EnableMouse(true)
    attachTooltip(hint, "Blocklist", BLOCKLIST_DESC)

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
    attachTooltip(addWrap, "Spell ID",
        "The numeric ID of the spell, as shown on Wowhead. Ctrl+Alt clicking an "
            .. "icon on the track adds it without the lookup, which is usually "
            .. "the easier way in.")

    local addBtn   = flatButton(panel, "Add", 60, 22)
    local clearBtn = flatButton(panel, "Clear list", 90, 22)
    addBtn:SetPoint("LEFT", addWrap, "RIGHT", 6, 0)
    clearBtn:SetPoint("LEFT", addBtn, "RIGHT", 10, 0)
    attachTooltip(clearBtn, "Clear list", "Empties the blocklist completely.")

    local errorText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    errorText:SetPoint("TOPLEFT", addWrap, "BOTTOMLEFT", 0, -6)
    errorText:SetText("")
    UI.tint(errorText, C.red)

    -- An empty list is the shipped state, so it needs to read as "nothing is
    -- being hidden from you" rather than as a panel that failed to load.
    local emptyText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOPLEFT", errorText, "BOTTOMLEFT", 0, -8)
    emptyText:SetWidth(330)
    emptyText:SetJustifyH("LEFT")
    emptyText:SetText("Nothing is blocked - every spell you cast gets an icon.")
    UI.tint(emptyText, C.textDim)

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
        -- Every entry is the user's own — nothing is seeded into a profile — so
        -- a removal is a plain clear rather than the stored `false` a shipped
        -- default would need to survive the next defaults merge.
        remove:SetScript("OnClick", function()
            blockList()[row.spellID] = nil
            rebuildList()
        end)

        row.id, row.name = id, name
        return row
    end

    function rebuildList()
        local ids = {}
        for id, on in pairs(blockList()) do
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
        emptyText:SetShown(#ids == 0)
        refreshScroll()
    end

    local function addSpell()
        local id = tonumber(addBox:GetText())
        if not id or id <= 0 or id ~= math.floor(id) then
            errorText:SetText("Enter a numeric spell ID.")
            return
        end
        errorText:SetText("")
        blockList()[id] = true
        addBox:SetText("")
        addBox:ClearFocus()
        rebuildList()
    end

    addBtn:SetScript("OnClick", addSpell)
    addBox:SetScript("OnEnterPressed", addSpell)
    addBox:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)

    clearBtn:SetScript("OnClick", function()
        local list = blockList()
        for id in pairs(list) do list[id] = nil end
        errorText:SetText("")
        rebuildList()
    end)

    -- Only refreshes a list that is actually on screen; a blocked spell added
    -- from the track while this panel is closed is picked up by the OnShow below.
    addon.GCDUI.refreshBlocklist = function()
        if shell:IsVisible() then rebuildList() end
    end

    shell:SetScript("OnShow", function()
        errorText:SetText("")
        rebuildList()
    end)

    return shell
end

-- ── Tab ──────────────────────────────────────────────────────────────────────
local function buildGCDShell(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { hidden = true })

    addSubTab("general",    "General",    80,  buildGeneralPanel)
    addSubTab("appearance", "Appearance", 110, buildAppearancePanel)
    addSubTab("blocklist",  "Blocklist",  100, buildBlocklistPanel)

    selectSubTab(panel, "general")
    return panel
end

UI.RegisterTab({ key = "gcd", label = "GCD", order = 16, group = "combat",
    desc = "Global cooldown clock and spell history",
    build = buildGCDShell,
    status = function()
        local d = addon.db and addon.db.settings and addon.db.settings.gcd
        return d and d.enabled or false
    end })
