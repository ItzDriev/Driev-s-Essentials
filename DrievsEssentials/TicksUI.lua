local addonName, addon = ...

-- Settings for Ticks.lua's two bars, shown as Extras > Ticks. The two bars share
-- one shape, so one builder draws either page and the sub-tab picks which.
local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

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

local LABEL_W = 130

-- Re-read live, never captured at build time, so a profile switch (which
-- repoints addon.db) is picked up on the next OnShow.
local function barData(key)
    local s = addon.db.settings
    s.ticks = s.ticks or {}
    s.ticks[key] = s.ticks[key] or {}
    return s.ticks[key]
end

-- ── Form ─────────────────────────────────────────────────────────────────────
-- A page is one column of rows, each anchored under the last. Every control
-- files its own refresh into the form's list rather than the page keeping a
-- local per widget: one refresh closure over thirty widgets would run into Lua
-- 5.1's cap of 60 upvalues per function.
local function newForm(panel, key)
    local DEF  = addon.Ticks.defaults[key]
    local form = { refreshers = {} }
    local last

    local function d() return barData(key) end
    local function apply()
        if addon.Ticks then addon.Ticks.applyLayout(key) end
    end
    local function value(field)
        local v = d()[field]
        if v == nil then v = DEF[field] end
        return v
    end
    local function onRefresh(fn) form.refreshers[#form.refreshers + 1] = fn end

    local function place(widget, dy)
        widget:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, dy)
        last = widget
        return widget
    end

    local function row(labelText, dy)
        local r = CreateFrame("Frame", nil, panel)
        r:SetSize(340, 22)
        place(r, dy or -6)
        local lbl = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        lbl:SetPoint("LEFT", 0, 0)
        lbl:SetWidth(LABEL_W)
        lbl:SetJustifyH("LEFT")
        lbl:SetText(labelText)
        UI.tint(lbl, C.textWhite)
        r.lbl = lbl
        return r
    end

    form.d, form.apply, form.value, form.onRefresh = d, apply, value, onRefresh

    function form.start(anchor) last = anchor end
    function form.last() return last end

    function form.header(text)
        local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        fs:SetText(text)
        UI.tint(fs, C.red)
        return place(fs, -22)
    end

    -- `onChange` replaces the default re-layout, for the few toggles that need
    -- more than a repaint.
    function form.check(label, field, desc, onChange)
        local cb = createCheckbox(panel, label, 320, desc)
        place(cb, -8)
        cb.OnChange = function(_, checked)
            d()[field] = checked
            if onChange then onChange(checked) else apply() end
        end
        onRefresh(function() cb:SetChecked(value(field) and true or false) end)
        return cb
    end

    function form.stepper(label, field, min, max, step, desc, suffix)
        local r = row(label)
        local st = buildStepper(r, {
            min = min, max = max, step = step, valueWidth = 34,
            get = function() return tonumber(value(field)) or min end,
            set = function(v) d()[field] = v end,
            onChange = apply,
        })
        st:SetPoint("LEFT", r.lbl, "RIGHT", 10, 0)
        if suffix then
            local suf = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            suf:SetPoint("LEFT", st.plus, "RIGHT", 6, 0)
            suf:SetText(suffix)
            UI.tint(suf, C.textDim)
        end
        if desc then
            attachTooltip(st,      label, desc)
            attachTooltip(st.plus, label, desc)
        end
        onRefresh(st.Refresh)
        return r
    end

    function form.color(label, field, desc)
        local r = row(label)
        local sw = createColorSwatch(r,
            function()
                local c = value(field) or { 1, 1, 1 }
                return c[1], c[2], c[3]
            end,
            function(cr, cg, cb) d()[field] = { cr, cg, cb } end,
            apply, { hover = true })
        sw:SetPoint("LEFT", r.lbl, "RIGHT", 10, 0)
        attachTooltip(sw, label, desc)
        onRefresh(sw.Refresh)
        return r
    end

    function form.dropdown(label, field, options, tipBody)
        local r = row(label)
        local dd = createDropdown(r, 170, options,
            function() return value(field) end,
            function(v) d()[field] = v end,
            apply, label, tipBody)
        dd:SetPoint("LEFT", r.lbl, "RIGHT", 10, 0)
        onRefresh(dd.Refresh)
        return r
    end

    function form.texture(label, field)
        local r = row(label)
        local dd = createScrollDropdown(r, 170,
            function() return addon.MediaList("statusbar", { fallback = "Blizzard" }) end,
            function(name) d()[field] = name; apply() end,
            { preview = "statusbar", tipTitle = "Bar texture",
              tipBody = "Any bar texture registered with LibSharedMedia by this or another addon." })
        dd:SetPoint("LEFT", r.lbl, "RIGHT", 10, 0)
        onRefresh(function() dd:setValue(value(field) or "Blizzard") end)
        return r
    end

    -- The shared font block. Its header sits above its own top edge, so the gap
    -- is measured to that rather than to the first row.
    function form.font(title, field)
        local box = buildFontOptions(panel, {
            title      = title,
            defaults   = DEF[field],
            get        = function() return addon.Font.Block(d(), field) end,
            onChange   = apply,
            labelWidth = LABEL_W,
            sizeMax    = 40,
        })
        place(box, -34)
        onRefresh(function() box:Refresh() end)
        return box
    end

    function form.refresh()
        for _, fn in ipairs(form.refreshers) do fn() end
    end

    return form
end

-- ── One bar's page ───────────────────────────────────────────────────────────
local DIRECTIONS = {
    { value = "fill",  label = "Fill up" },
    { value = "drain", label = "Drain" },
}
local ALIGNS = {
    { value = "LEFT",   label = "Left" },
    { value = "CENTER", label = "Center" },
    { value = "RIGHT",  label = "Right" },
}
local SPARK_STYLES = {
    { value = "cast",  label = "Cast bar glow" },
    { value = "glow",  label = "Soft glow" },
    { value = "solid", label = "Solid line" },
}

local function buildBarPanel(parent, spec)
    local key = spec.key
    local shell, panel = makeScrollPanel(parent)
    local form = newForm(panel, key)

    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", 14, -14)
    header:SetText(spec.title)
    UI.tint(header, C.red)

    local desc = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    desc:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -4)
    desc:SetWidth(420)
    desc:SetJustifyH("LEFT")
    desc:SetText(spec.desc)
    UI.tint(desc, C.textGrey)

    -- A live readout some pages carry under the description. Re-read once a
    -- second while the page is open, so it can be watched settling.
    local above = desc
    if spec.status then
        local status = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        status:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -4)
        status:SetText(spec.status())
        UI.tint(status, C.textDim)
        local elapsed = 0
        form.onRefresh(function() elapsed = 0; status:SetText(spec.status()) end)
        shell:SetScript("OnUpdate", function(_, dt)
            elapsed = elapsed + dt
            if elapsed < 1 then return end
            elapsed = 0
            status:SetText(spec.status())
        end)
        above = status
    end

    -- Only ever filled in on a warrior or rogue, where nothing here can show.
    local noMana = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    noMana:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, -4)
    noMana:SetText("")
    UI.tint(noMana, C.red)

    form.start(noMana)
    form.check("Enable " .. spec.title, "enabled", spec.enableDesc, function()
        addon.Ticks.applyAll()
        UI.RefreshTabDots()
    end)

    local moveBtn = flatButton(panel, "Move", 80, 22)
    moveBtn:SetPoint("TOPLEFT", form.last(), "BOTTOMLEFT", 0, -10)
    moveBtn:SetScript("OnClick", function()
        UI.EnterMoveMode({ addon.Ticks.movable(key) })
    end)
    attachTooltip(moveBtn, "Move",
        "Drag the bar into place, or click it for exact X/Y. In the full Edit Mode, "
            .. "dragging one bar onto the other snaps them exactly on top of each other.")

    local secs = addon.Ticks.previewSeconds
    local previewBtn = flatButton(panel, "Preview (" .. secs .. "s)", 110, 22)
    previewBtn:SetPoint("LEFT", moveBtn, "RIGHT", 8, 0)
    previewBtn:SetScript("OnClick", function() addon.Ticks.preview() end)
    attachTooltip(previewBtn, "Preview",
        { ("Runs every enabled bar on a pretend loop for %d seconds, at its in-combat "
            .. "opacity, so the look can be judged without casting anything."):format(secs),
          "A bar has to be enabled to show up. Clicking again restarts the timer." })
    form.start(moveBtn)

    form.header("Visibility")
    spec.visibility(form)

    form.header("Size")
    form.stepper("Width:",  "width",  20, 800, 1)
    form.stepper("Height:", "height", 2,  80,  1)

    form.header("Bar")
    form.texture("Texture:", "texture")
    form.color("Bar color:", "color")
    form.stepper("Bar opacity:", "barOpacity", 0, 100, 5, nil, "%")
    form.dropdown("Direction:", "direction", DIRECTIONS,
        { "Fill up: the bar starts empty and is full when the period ends.",
          "Drain: it starts full and empties as the period runs out." })
    form.check("Fill from the right", "reverse",
        "Grows from the right-hand edge instead of the left.")

    form.header("Background")
    form.color("Color:", "bgColor",
        "Behind the fill, showing through its empty part. Set the opacity to 0 to "
            .. "lay the bar over a mana bar.")
    form.stepper("Opacity:", "bgOpacity", 0, 100, 5, nil, "%")

    form.header("Border")
    form.check("Show border", "border", "A solid border around the bar.")
    form.color("Color:", "borderColor")
    form.stepper("Thickness:", "borderSize", 1, 10, 1)

    form.header("Spark")
    form.check("Show spark", "spark", "A marker riding the moving edge of the fill.")
    form.dropdown("Style:", "sparkStyle", SPARK_STYLES,
        { "Cast bar glow: the cast bar's own spark, added onto the bar as light.",
          "Soft glow: the swing timer's gentler gradient, also added as light. "
            .. "Bright, but it blends into the fill rather than marking a line.",
          "Solid line: a flat opaque block in the color below, for a hard edge." })
    form.stepper("Width:",  "sparkWidth",  1, 64,  1)
    form.stepper("Height:", "sparkHeight", 1, 100, 1, "Can be taller than the bar, "
        .. "so the spark sticks out above and below it.")
    form.color("Color:", "sparkColor",
        "Tints the spark. The glow style is added onto the bar, so dark colors barely show.")

    form.header("Text")
    form.check("Show time left", "showText", "Seconds until the current period ends.")
    form.dropdown("Alignment:", "textAlign", ALIGNS)
    form.font("Text font", "font")

    form.header("Opacity")
    form.stepper("In combat:", "opacity", 0, 100, 5, nil, "%")
    form.stepper("Out of combat:", "opacityOOC", 0, 100, 5,
        "Lets the bar fade back when you're not fighting. Edit Mode always shows it "
            .. "at full opacity.", "%")

    shell:SetScript("OnShow", function()
        noMana:SetText(addon.Ticks.classHasMana() and ""
            or "This character has no mana, so the bar never shows on it.")
        form.refresh()
    end)

    return shell
end

-- ── The two pages ────────────────────────────────────────────────────────────
local SPECS = {
    {
        key = "fsr", label = "5 Second Rule", width = 110,
        title = "5 Second Rule",
        desc = "Counts down the five seconds after you spend mana. Spirit "
            .. "regeneration is switched off until it runs out.",
        enableDesc = "Starts whenever a cast takes mana, and restarts on every "
            .. "cast after that.",
        visibility = function(form)
            form.check("Hide when not running", "hideIdle",
                "Off: the bar stays up, empty, between casts.")
        end,
    },
    {
        key = "tick", label = "Mana Tick", width = 90,
        title = "Mana Tick",
        desc = "Fills over the two seconds between server ticks, so you can see "
            .. "the next one coming. It locks on at the first mana regen it sees.",
        enableDesc = "Mana comes back in a lump every two seconds rather than "
            .. "continuously. This shows where in that cycle you are.",
        -- The interval isn't quite 2s, so it's measured from the ticks seen;
        -- showing it makes the measuring visible.
        status = function()
            local period, count = addon.Ticks.tickPeriod()
            if count == 0 then
                return "Measured tick interval: waiting for mana regen (using 2.000s)"
            end
            return ("Measured tick interval: %.3fs, from %d ticks"):format(period, count)
        end,
        visibility = function(form)
            form.check("Hide while mana is full", "hideFull",
                "Nothing more to gain, so nothing to wait for.")
            form.check("Hide during the 5 second rule", "hideDuringFSR",
                "Spirit regeneration is off while the rule runs, so the ticks "
                    .. "bring little mana until it ends.")
        end,
    },
}

function UI.buildTicksPanel(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { barHeight = 22, hidden = true })

    for _, spec in ipairs(SPECS) do
        local tab = addSubTab(spec.key, spec.label, spec.width, function(content)
            return buildBarPanel(content, spec)
        end)
        tab:SetHeight(18)
        tab.text:SetFontObject("GameFontNormalSmall")
    end

    selectSubTab(panel, SPECS[1].key)
    return panel
end
