-- Nameplates module: settings UI. Loads only alongside core (## Dependencies),
-- so the shared namespace always exists.
local addon = _G.DrievEssentials
if not addon then return end

local Data = addon.NameplatesData
if not Data then return end

local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

local applyBackdrop        = W.applyBackdrop
local createCheckbox       = W.createCheckbox
local createDropdown       = W.createDropdown
local createScrollDropdown = W.createScrollDropdown
local createTab            = W.createTab
local selectSubTab         = W.selectSubTab
local makeSubTabPanel      = W.makeSubTabPanel
local makeScrollPanel      = W.makeScrollPanel
local attachScrollTrack    = W.attachScrollTrack
local buildStepper         = W.buildStepper
local flatButton           = W.flatButton
local attachTooltip        = W.attachTooltip

-- Every accessor re-reads addon.db live, never captured at build time, so a
-- profile switch (which repoints addon.db) is reflected on the next OnShow
-- rather than writing to the old table.
local function npData()
    addon.db.settings.nameplates = addon.db.settings.nameplates or {}
    return addon.db.settings.nameplates
end

local function gen()
    local t = npData()
    t.general = t.general or {}
    return t.general
end

local function grp(key)
    local t = npData()
    t[key] = t[key] or {}
    return t[key]
end

local function threatData()
    local t = npData()
    t.threat = t.threat or {}
    t.threat.colors   = t.threat.colors or {}
    t.threat.reaction = t.threat.reaction or {}
    return t.threat
end

-- Same shape as threatData: the two sub-tables the page writes into are ensured
-- here so no accessor below has to.
local function armorData()
    local t = npData()
    t.armor = t.armor or {}
    t.armor.colors    = t.armor.colors or {}
    t.armor.baseArmor = t.armor.baseArmor or {}
    return t.armor
end

local function targetData()
    local t = npData()
    t.target = t.target or {}
    return t.target
end

local function indicatorData()
    local t = npData()
    t.threatIndicator = t.threatIndicator or {}
    return t.threatIndicator
end

local function iconData(key)
    local t = npData()
    t.icons = t.icons or {}
    t.icons[key] = t.icons[key] or {}
    return t.icons[key]
end

-- Any change goes back through the engine's single re-derive entry point, so
-- plates update as you click rather than at the next pull.
local function apply()
    if addon.Nameplates then addon.Nameplates.refresh() end
end

-- Fake icons on every plate of one unit type while that tab is open. Guarded,
-- since the settings UI can outlive an engine that failed to load.
local function setAuraPreview(unitKey)
    local NP = addon.Nameplates
    if NP and NP.SetAuraPreview then NP.SetAuraPreview(unitKey) end
end

-- Same again for the boss mod strip, which previews on every plate rather than
-- on one unit type's — so it takes a flag rather than a key.
local function setBossPreview(on)
    local NP = addon.Nameplates
    if NP and NP.SetBossPreview then NP.SetBossPreview(on) end
end

-- And the raid marker / quest icon pair, which preview on every plate on screen
-- for the same reason the boss strip does: neither is fed by a unit type.
local function setIconPreview(on)
    local NP = addon.Nameplates
    if NP and NP.SetIconPreview then NP.SetIconPreview(on) end
end

-- And the threat indicators, played through on every plate on screen.
local function setThreatPreview(on)
    local NP = addon.Nameplates
    if NP and NP.SetThreatPreview then NP.SetThreatPreview(on) end
end

local function mediaList(kind, fallback)
    return addon.MediaList(kind, { fallback = fallback })
end

-- The shared swatch, with this module's per-call square size (its NPC and aura
-- rows use smaller ones than the general panel) as a positional argument.
local function colorSwatch(parent, getRGB, setRGB, onChange, size)
    return W.createColorSwatch(parent, getRGB, setRGB, onChange, { size = size })
end

-- Themed single-line text input, matching the numeric boxes elsewhere in the
-- addon (bordered wrapper + borderless EditBox inside).
local function textBox(parent, w, h, onCommit, maxLetters)
    local wrap = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    wrap:SetSize(w, h or 20)
    applyBackdrop(wrap, 1, C.panelDark, C.tabBorder)

    local box = CreateFrame("EditBox", nil, wrap)
    box:SetPoint("TOPLEFT", 4, 0)
    box:SetPoint("BOTTOMRIGHT", -4, 0)
    box:SetAutoFocus(false)
    box:SetFontObject("GameFontNormalSmall")
    UI.tint(box, C.textWhite)
    box:SetMaxLetters(maxLetters or 40)

    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEditFocusLost", function(self)
        if onCommit then onCommit(self:GetText()) end
    end)
    wrap:SetScript("OnEnter", function(self) UI.tintBorder(self, C.red) end)
    wrap:SetScript("OnLeave", function(self) UI.tintBorder(self, C.tabBorder) end)

    wrap.box = box
    return wrap
end

-- Grey prompt inside an empty box: a Classic Era EditBox has no placeholder, and
-- a label beside it costs panel width. Hidden on focus as well as on text —
-- prompt text under a live cursor reads as content.
local function setPlaceholder(wrap, text)
    local box  = wrap.box
    local hint = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hint:SetPoint("LEFT", 0, 0)
    hint:SetPoint("RIGHT", 0, 0)
    hint:SetJustifyH("LEFT")
    hint:SetWordWrap(false)
    hint:SetText(text)
    UI.tint(hint, C.textDim)

    local function update()
        hint:SetShown(not box:HasFocus() and (box:GetText() or "") == "")
    end
    -- Hooked, not set: every one of these already has a handler of its own on
    -- at least one of the three.
    box:HookScript("OnTextChanged", update)
    box:HookScript("OnEditFocusGained", update)
    box:HookScript("OnEditFocusLost", update)
    update()

    wrap.hint = hint
    return wrap
end

-- ── Form builder ─────────────────────────────────────────────────────────────
-- The five settings panels are the same shape: a vertical run of labelled
-- controls, each reading and writing one key then re-applying. The builder keeps
-- them declarative and collects every refresh function so OnShow re-syncs all.
local LABEL_W = 200
local ROW_W   = 620

-- Where the first control lands inside the panel. Only passed by the Search tab,
-- which puts one control in a container of its own and needs it flush.
local function newForm(panel, insetX, insetY)
    local form = { panel = panel, controls = {}, last = nil,
                   insetX = insetX or 14, insetY = insetY or 14 }

    function form:place(obj, gap)
        if self.last then
            obj:SetPoint("TOPLEFT", self.last, "BOTTOMLEFT", 0, -(gap or 8))
        else
            obj:SetPoint("TOPLEFT", self.panel, "TOPLEFT", self.insetX, -self.insetY)
        end
        self.last = obj
        return obj
    end

    function form:header(text, desc)
        local h = self.panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        self:place(h, 20)
        h:SetText(text)
        UI.tint(h, C.red)
        -- The section's explanation goes in an (i) beside it, never under it.
        UI.infoIcon(h, desc)
        return h
    end

    -- A smaller heading inside a section, for a group of controls that belong
    -- under the header above it rather than beside it.
    function form:subheader(text, desc)
        local h = self.panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        self:place(h, 12)
        h:SetText(text)
        UI.infoIcon(h, desc)
        return h
    end

    function form:note(text)
        local n = self.panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        self:place(n, 6)
        n:SetWidth(ROW_W); n:SetJustifyH("LEFT")
        n:SetText(text)
        UI.tint(n, C.textDim)
        return n
    end

    -- `desc` is hover help: a setting's explanation lives in its tooltip rather than
    -- as grey text under the control, so a page stays scannable.
    function form:check(label, get, set, onChange, desc)
        local cb = createCheckbox(self.panel, label, 400, desc)
        self:place(cb, 10)
        cb.OnChange = function(_, checked)
            set(checked)
            if onChange then onChange(checked) else apply() end
        end
        self.controls[#self.controls + 1] = function() cb:SetChecked(get() and true or false) end
        return cb
    end

    -- An action rather than a setting: it writes nothing, so it registers no refresh
    -- callback and the Search recorder skips it — a button isn't findable by
    -- searching for what it changes, because it changes nothing.
    function form:button(text, onClick, desc, width)
        local btn = flatButton(self.panel, text, width or 170, 22, "GameFontNormalSmall")
        self:place(btn, 10)
        btn:SetScript("OnClick", onClick)
        attachTooltip(btn, text, desc)
        return btn
    end

    function form:row(label)
        local row = CreateFrame("Frame", nil, self.panel)
        row:SetSize(ROW_W, 22)
        self:place(row, 8)
        local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        lbl:SetPoint("LEFT", 0, 0)
        lbl:SetWidth(LABEL_W); lbl:SetJustifyH("LEFT")
        lbl:SetText(label)
        UI.tint(lbl, C.textGrey)
        row.lbl = lbl
        return row
    end

    function form:stepper(label, min, max, get, set, suffix, step, desc)
        local row = self:row(label)
        local st = buildStepper(row, {
            min = min, max = max, step = step or 1, valueWidth = 46,
            get = function() return tonumber(get()) or min end,
            set = function(v) set(v); apply() end,
        })
        st:SetPoint("LEFT", row.lbl, "RIGHT", 6, 0)
        if suffix then
            local s = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            s:SetPoint("LEFT", st.plus, "RIGHT", 6, 0)
            s:SetText(suffix)
            UI.tint(s, C.textDim)
        end
        -- Both halves of the stepper, so the tooltip is there wherever on the
        -- control the cursor happens to land.
        attachTooltip(st, label, desc)
        attachTooltip(st.plus, label, desc)
        self.controls[#self.controls + 1] = st.Refresh
        return row
    end

    function form:dropdown(label, options, get, set, width, desc)
        local row = self:row(label)
        local dd = createDropdown(row, width or 160, options, get, set, apply, label, desc)
        dd:SetPoint("LEFT", row.lbl, "RIGHT", 6, 0)
        self.controls[#self.controls + 1] = dd.Refresh
        return row
    end

    -- `kind` doubles as the preview mode, so each row shows the font it names /
    -- the bar texture it names rather than just spelling it out.
    function form:media(label, kind, fallback, get, set, width, desc)
        local row = self:row(label)
        local dd = createScrollDropdown(row, width or 200,
            function() return mediaList(kind, fallback) end,
            function(name) set(name); apply() end,
            { preview = kind, tipTitle = label, tipBody = desc })
        dd:SetPoint("LEFT", row.lbl, "RIGHT", 6, 0)
        self.controls[#self.controls + 1] = function() dd:setValue(get() or fallback) end
        return row
    end

    -- getTbl() must hand back the live {r, g, b} table to mutate in place, so
    -- the swatch always edits whichever profile is active right now.
    function form:color(label, getTbl, desc)
        local row = self:row(label)
        local sw = colorSwatch(row,
            function()
                local c = getTbl() or {}
                return c[1] or 1, c[2] or 1, c[3] or 1
            end,
            function(r, g, b)
                local c = getTbl()
                if c then c[1], c[2], c[3] = r, g, b end
            end,
            apply)
        sw:SetPoint("LEFT", row.lbl, "RIGHT", 6, 0)
        attachTooltip(sw, label, desc)
        self.controls[#self.controls + 1] = sw.Refresh
        return row
    end

    function form:refresh()
        for _, fn in ipairs(self.controls) do fn() end
    end

    return form
end

-- ── Font blocks ──────────────────────────────────────────────────────────────
-- Core's shared font block (Font.lua), laid out from this panel's own row
-- primitives rather than through UI.widgets.buildFontOptions: every setting on
-- these tabs has to be an individual `form:` call for the Search tab to index it
-- (see the recorder at the bottom of this file). Same settings, in the same
-- order, as every other font in the addon.
--
-- `get` returns the live block. `defaults` is what an unset field falls back to,
-- and takes a function for the per-element blocks — theirs is the general block,
-- so it changes as that one is edited.
local FONT_TIP =
    "Any font registered with LibSharedMedia."
local SHADOW_TIP =
    "Only visible once a shadow offset below is non-zero."

local function fontLabels(prefix)
    if not prefix then
        return { "Font", "Font size", "Font outline",
                 "Custom font color", "Font color",
                 "Font X offset", "Font Y offset",
                 "Font shadow color", "Font shadow X", "Font shadow Y" }
    end
    return { prefix .. " font",              prefix .. " font size",
             prefix .. " font outline",      prefix .. " custom font color",
             prefix .. " font color",        prefix .. " font X offset",
             prefix .. " font Y offset",     prefix .. " font shadow color",
             prefix .. " font shadow X",     prefix .. " font shadow Y" }
end

local function fontBlock(form, prefix, get, defaults, opts)
    opts = opts or {}
    local F = addon.Font
    local L = fontLabels(prefix)
    local function def()
        return (type(defaults) == "function" and defaults()) or defaults or F.DEFAULTS
    end

    form:media(L[1], "font", F.DEFAULT_NAME,
        function() return F.Name(get(), def()) end,
        function(v) get().font = v end, nil, opts.fontDesc or FONT_TIP)
    form:stepper(L[2], opts.sizeMin or F.SIZE_MIN, opts.sizeMax or 32,
        function() return F.Size(get(), def()) end,
        function(v) get().size = v end)
    form:dropdown(L[3], F.OUTLINES,
        function()
            local v = get().outline or def().outline
            return (v == nil or v == "") and "NONE" or v
        end,
        function(v) get().outline = v end, 140, opts.outlineDesc)
    -- The colour is an override, so it is a tick box and a swatch: unticked, the
    -- text keeps whatever colour it would have had. form:color hands the swatch a
    -- live table to edit in place, so an unset colour is seeded from whatever
    -- this block currently resolves to rather than from a literal — for a
    -- per-element block that is the general one's.
    if not opts.skipColor then
        local colorDesc = opts.colorDesc
            or "Paints the text this colour. Unticked, it keeps its existing colour."
        form:check(L[4],
            function() return F.ColorEnabled(get(), def()) end,
            function(v) get().colorEnabled = v end, nil, colorDesc)
        form:color(L[5], function()
            local block = get()
            if not block.color then
                local r, g, b = F.Color(nil, def())
                block.color = { r, g, b }
            end
            return block.color
        end, colorDesc)
    end
    form:stepper(L[6], -F.OFFSET_RANGE, F.OFFSET_RANGE,
        function() return (F.Offsets(get(), def())) end,
        function(v) get().x = v end, "px", nil, opts.offsetDesc)
    form:stepper(L[7], -F.OFFSET_RANGE, F.OFFSET_RANGE,
        function() return select(2, F.Offsets(get(), def())) end,
        function(v) get().y = v end, "px", nil, opts.offsetDesc)
    form:color(L[8], function()
        local block = get()
        if not block.shadowColor then
            local r, g, b = F.ShadowColor(nil, def())
            block.shadowColor = { r, g, b }
        end
        return block.shadowColor
    end, SHADOW_TIP)
    form:stepper(L[9], -F.SHADOW_RANGE, F.SHADOW_RANGE,
        function() return (F.ShadowOffsets(get(), def())) end,
        function(v) get().shadowX = v end, "px")
    form:stepper(L[10], -F.SHADOW_RANGE, F.SHADOW_RANGE,
        function() return select(2, F.ShadowOffsets(get(), def())) end,
        function(v) get().shadowY = v end, "px")
end

-- ── General ──────────────────────────────────────────────────────────────────
-- The general block, and the per-element ones that fall back to it. Adopt is
-- what upgrades a profile written before these were blocks; it is a no-op once
-- the login migration in NameplateData.lua has run.
local function genFont()
    return addon.Font.Adopt(gen(), "font", { size = "fontSize", outline = "fontOutline" })
end

local function elementFont(key, legacy)
    return addon.Font.Adopt(gen(), key, legacy)
end

-- One picker rather than a stack of switches: the three are alternatives, so as
-- checkboxes there was an order of precedence to learn and a combination that
-- quietly did nothing.
local TOT_COLOR_MODES = {
    { value = "class",  label = "Class of the target" },
    { value = "health", label = "How much health it has left" },
    { value = "drain",  label = "Health, draining across the name" },
    { value = "custom", label = "The colour below" },
}

-- The two unit tabs, plus everything. Named for the tabs rather than for
-- "players" and "NPCs" because that is the split every other per-unit-type
-- setting in here is filed under, friendlies included.
local TOT_UNIT_FILTERS = {
    { value = "all",    label = "Every nameplate"  },
    { value = "player", label = "Enemy Player only" },
    { value = "npc",    label = "Enemy NPC only"    },
}

-- Only the two bottom corners: the element sits below the plate by design, and
-- the name is pinned by whichever end is nearest so it grows inwards.
local TOT_ANCHORS = {
    { value = "bottomRight", label = "Bottom right, outside" },
    { value = "bottomLeft",  label = "Bottom left, outside"  },
}

-- Two options rather than the nine an icon gets: the bar belongs to that name
-- and lines its outer end up with it, so the only question is which side.
local TOT_BAR_PLACEMENTS = {
    { value = "below", label = "Below the name" },
    { value = "above", label = "Above the name" },
}

-- The keys this line's font used before it was a block, handed to Adopt wherever
-- the block is reached for. One copy, because the general block and each unit
-- type's own copy of it are the same shape and have to upgrade the same way.
local TOT_FONT_LEGACY = { size = "totSize", outline = "totOutline", x = "totX", y = "totY" }

-- One definition of the target-of-target controls, laid out on the General tab
-- and again on each unit tab. `ctx.blk()` hands back the table they read and
-- write — the general block on the General tab, that unit type's own copy of it
-- on a unit tab — so the two pages cannot drift into offering different settings.
--
-- Only the General tab gets the unit filter and the test button. The filter is
-- the general block's answer to "which unit types get this at all", which a type
-- holding its own block has already answered with its own enable switch; and one
-- test button, on the page that is always there, covers both.
local function totControls(form, ctx)
    local blk = ctx.blk

    -- The swatch mutates its table in place, so this hands back the live one — and
    -- materialises it on the block being edited rather than reaching for the general
    -- block's, which would edit that one through the override.
    local function swatch(key, cr, cg, cb)
        return function()
            local t = blk()
            if type(t[key]) ~= "table" then t[key] = { cr, cg, cb } end
            return t[key]
        end
    end

    form:check("Show each unit's current target",
        function() return blk().totEnabled end,
        function(v) blk().totEnabled = v end, nil,
        "Shows who each unit is attacking. Checked ten times a second per plate; costs nothing while off.")
    if ctx.general then
        form:dropdown("Show it on", TOT_UNIT_FILTERS,
            function() return blk().totUnits or "all" end,
            function(v) blk().totUnits = v end, 170,
            "Limits the line to one unit type. Friendly players count as Enemy Player and friendly NPCs as Enemy NPC.\nA unit type with its own settings on its tab ignores this. The test button ignores it too.")
    end
    form:check("Target of target uses its own font",
        function() return blk().totFontEnabled end,
        function(v) blk().totFontEnabled = v end, nil,
        "An unticked picker is ignored but keeps its value for next time.")
    -- The tick box above governs the face alone, so this block is passed no
    -- fallback of its own: everything but the typeface is this line's whether the
    -- box is on or off.
    fontBlock(form, "Target of target",
        function() return addon.Font.Adopt(blk(), "totFont", TOT_FONT_LEGACY) end,
        genFont, {
        sizeMin = 6, sizeMax = 32,
        -- No colour row: "Colour by" below is this line's colour setting, and a
        -- second one in the block would be two controls fighting over one string.
        skipColor = true,
        outlineDesc = "Separate from the general outline, since this text sits over the world rather than on a bar.",
        offsetDesc = "+X is right on both sides. Moves the corner the name hangs from, so it keeps growing the same way.",
    })
    form:stepper("Opacity", 10, 100,
        function() return blk().totAlpha end,
        function(v) blk().totAlpha = v end, "%", 5,
        "Fades the name only; the bar has its own opacity. Stacks with the plate's own opacity.")
    form:dropdown("Corner", TOT_ANCHORS,
        function() return blk().totAnchor or "bottomRight" end,
        function(v) blk().totAnchor = v end, 170,
        "The name grows inward from this corner, staying flush with it. It sits below the cast bar if there is one.")
    form:dropdown("Colour by", TOT_COLOR_MODES,
        function() return blk().totColorMode or "class" end,
        function(v) blk().totColorMode = v end, 170,
        "Class colour shows a player is being hit; health shows how hurt the target is. Anything without a class colour uses the custom colour.\n\"Draining across the name\" makes the name itself the bar: it greys out from the right as health is lost.")
    form:color("Custom colour", swatch("totColor", 0.80, 0.80, 0.80),
        "Used in Custom mode, and as the fallback in Class mode for non-players.")
    form:color("Health colour at full", swatch("totRampFull", 0.00, 1.00, 0.00),
        "The top of the ramp. All three health colours are shared by the name and the bar.")
    form:color("Health colour at half", swatch("totRampMid", 1.00, 1.00, 0.00),
        "The ramp's midpoint. Avoids the muddy olive a straight green-to-red fade gives halfway.")
    form:color("Health colour at empty", swatch("totRampEmpty", 1.00, 0.00, 0.00),
        "The bottom of the ramp.")
    form:color("Drained colour", swatch("totSpentColor", 0.35, 0.35, 0.35),
        "Colour of the drained part of the name in draining mode.")

    form:check("Show a health bar for it too",
        function() return blk().totBarEnabled end,
        function(v) blk().totBarEnabled = v end, nil,
        "How hurt whatever it's hitting is. A bar rather than a number, since health outside your group is only known as a percentage.")
    form:check("Colour the bar by how much health is left",
        function() return blk().totBarGradient ~= false end,
        function(v) blk().totBarGradient = v end, nil,
        "Green at full, yellow at half, red at empty. Unticked, the bar uses the name's colour.")
    form:media("Bar texture", "statusbar", "Blizzard",
        function() return blk().totBarTexture end,
        function(v) blk().totBarTexture = v end)
    form:stepper("Bar height", 1, 20,
        function() return blk().totBarHeight end,
        function(v) blk().totBarHeight = v end, "px")
    form:stepper("Bar width", 0, 400,
        function() return blk().totBarWidth end,
        function(v) blk().totBarWidth = v end, "px", 5,
        "0 matches the name's width. Any other value is a fixed width.")
    form:dropdown("Bar sits", TOT_BAR_PLACEMENTS,
        function() return blk().totBarPlacement or "below" end,
        function(v) blk().totBarPlacement = v end, 150,
        "Which side of the name the bar starts on, before any nudges.")
    form:stepper("Bar nudge X", -150, 150,
        function() return blk().totBarX end,
        function(v) blk().totBarX = v end, "px", nil,
        "Moves the bar on its own; the name's nudges don't move it.")
    form:stepper("Bar nudge Y", -150, 150,
        function() return blk().totBarY end,
        function(v) blk().totBarY = v end, "px", nil,
        "Moves the bar on its own; the name's nudges don't move it.")

    if ctx.general then
        form:button("Test it for 20 seconds", function()
            local NP = addon.Nameplates
            if NP and NP.TestTargetOfTarget then NP.TestTargetOfTarget() end
        end, "Shows the name and bar on every nameplate around you for 20 seconds, draining from full to empty. Ignores every switch above and keeps running with this window closed.")
    end
end

-- Wraps a content function — a run of `form:` calls and nothing else — in the
-- scrolling panel every tab uses. Splitting the two apart is what lets the
-- Search tab replay those same calls against a recorder to learn what settings
-- exist without building a frame: there is only one list of them.
local function formPanel(parent, fill)
    local shell, panel = makeScrollPanel(parent)
    local form = newForm(panel)
    fill(form)
    shell:HookScript("OnShow", function() form:refresh() end)
    return shell
end

-- ── General ──────────────────────────────────────────────────────────────────
-- Five pages of one tab, split by what a setting IS rather than by what it
-- touches. The fonts are ten rows apiece and were burying the handful of
-- settings either side of them; the icons were a tab of their own, on a module
-- bar that had no room left for one.
local function appearanceContent(form)
    form:header("Nameplates")

    form:check("Enable Nameplates",
        function() return npData().enabled end,
        function(v) npData().enabled = v end,
        function() apply(); UI.RefreshTabDots() end)

    form:header("Appearance")
    form:media("Health bar texture", "statusbar", "Blizzard",
        function() return gen().texture end,
        function(v) gen().texture = v end)
    form:media("Cast bar texture", "statusbar", "Blizzard",
        function() return gen().castTexture end,
        function(v) gen().castTexture = v end)
    form:color("Background color", function() gen().bgColor = gen().bgColor or { 0.08, 0.08, 0.10 }; return gen().bgColor end)
    form:stepper("Background opacity", 0, 100,
        function() return gen().bgAlpha end,
        function(v) gen().bgAlpha = v end, "%", 5)
    form:stepper("Global scale", 50, 200,
        function() return gen().scale end,
        function(v) gen().scale = v end, "%", 5)
    form:stepper("Nameplate opacity", 20, 100,
        function() return gen().alpha end,
        function(v) gen().alpha = v end, "%", 5)

    form:header("Border")
    form:stepper("Border thickness", 0, 5,
        function() return gen().borderSize end,
        function(v) gen().borderSize = v end, "px")
    form:color("Border color", function() gen().borderColor = gen().borderColor or { 0, 0, 0 }; return gen().borderColor end)

    form:header("Fade bystanders")
    form:check("Fade nameplates not in combat with me",
        function() return gen().dimInactive end,
        function(v) gen().dimInactive = v end, nil,
        "Counts as fighting you if you're on its threat table, or it's attacking you, your pet or your group.")
    form:stepper("Faded opacity", 5, 100,
        function() return gen().inactiveAlpha end,
        function(v) gen().inactiveAlpha = v end, "%", 5)

    form:header("Hover highlight")
    form:check("Highlight the nameplate under the mouse",
        function() return gen().hoverHighlight ~= false end,
        function(v) gen().hoverHighlight = v end)
    form:stepper("Highlight opacity", 0, 100,
        function() return gen().hoverAlpha end,
        function(v) gen().hoverAlpha = v end, "%", 5)
end

-- One header per kind of text, rather than the shared block and then a single
-- run of everything else: each block is ten rows, so the four of them read as
-- one undifferentiated wall unless the thing each is about is named above it.
local function fontsContent(form)
    form:header("All text",
        "The font for every text on a plate. Each text below can use its own font instead; anything left alone comes from this one.")
    local PLATE_COLOR_NOTE =
        "Paints the text this colour. Unticked, it keeps its existing colour. Class-coloured names keep their class colour either way."
    fontBlock(form, nil, genFont, nil, {
        sizeMin = 6, sizeMax = 24,
        colorDesc = PLATE_COLOR_NOTE,
        offsetDesc = "Moves every plate text that has no offset of its own. Each unit type's name and health-text nudges add on top.",
    })

    -- Checkbox plus block rather than a "same as general" entry in the font list:
    -- that list is LibSharedMedia's, every entry renders itself in the font it
    -- names, and a sentinel row would have nothing to render with.
    local PER_TEXT_FONT_NOTE =
        "An unticked block is ignored but keeps its values for next time."

    form:header("Name",
        "The unit's name.")
    form:check("Name uses its own font",
        function() return gen().nameFontEnabled end,
        function(v) gen().nameFontEnabled = v end, nil, PER_TEXT_FONT_NOTE)
    fontBlock(form, "Name", function() return elementFont("nameFont") end, genFont,
        { sizeMin = 6, sizeMax = 24, fontDesc = PER_TEXT_FONT_NOTE,
          colorDesc = PLATE_COLOR_NOTE })

    form:header("Health text",
        "The health number on the bar.")
    form:check("Health text uses its own font",
        function() return gen().healthFontEnabled end,
        function(v) gen().healthFontEnabled = v end, nil, PER_TEXT_FONT_NOTE)
    fontBlock(form, "Health text", function() return elementFont("healthFont") end, genFont,
        { sizeMin = 6, sizeMax = 24, fontDesc = PER_TEXT_FONT_NOTE,
          colorDesc = PLATE_COLOR_NOTE })

    form:header("Level",
        "The level beside the name, or \"+\" for units too high for the game to show.")
    form:check("Level text uses its own font",
        function() return gen().levelFontEnabled end,
        function(v) gen().levelFontEnabled = v end, nil, PER_TEXT_FONT_NOTE)
    fontBlock(form, "Level", function() return elementFont("levelFont") end, genFont,
        { sizeMin = 6, sizeMax = 24, fontDesc = PER_TEXT_FONT_NOTE,
          colorDesc = PLATE_COLOR_NOTE })

    form:header("Guild name",
        "The <Guild> line under an enemy player's name.")
    form:check("Guild name uses its own font",
        function() return gen().guildFontEnabled end,
        function(v) gen().guildFontEnabled = v end, nil, PER_TEXT_FONT_NOTE)
    fontBlock(form, "Guild name", function() return elementFont("guildFont") end, genFont,
        { sizeMin = 6, sizeMax = 24, fontDesc = PER_TEXT_FONT_NOTE,
          colorDesc = PLATE_COLOR_NOTE })

    form:header("Cast bar spell name",
        "The spell name on the cast bar. Unticked, it's sized to the bar and uses the font above; ticked, this block sets the size too.")
    form:check("Cast bar spell name uses its own font",
        function() return gen().castFontEnabled end,
        function(v) gen().castFontEnabled = v end, nil, PER_TEXT_FONT_NOTE)
    fontBlock(form, "Spell name", function() return elementFont("castFont") end, genFont,
        { sizeMin = 6, sizeMax = 24, fontDesc = PER_TEXT_FONT_NOTE,
          colorDesc = PLATE_COLOR_NOTE })

    form:header("Interrupt flash",
        "The word on a kicked cast's bar during the flash. Sized like the spell name. The flash colour is on each unit type's Cast Bar page.")
    form:check("Interrupt flash uses its own font",
        function() return gen().castInterruptFontEnabled end,
        function(v) gen().castInterruptFontEnabled = v end, nil, PER_TEXT_FONT_NOTE)
    fontBlock(form, "Interrupt flash", function() return elementFont("castInterruptFont") end, genFont,
        { sizeMin = 6, sizeMax = 24, fontDesc = PER_TEXT_FONT_NOTE,
          colorDesc = PLATE_COLOR_NOTE })
end

local function totContent(form)
    form:header("Target of target")
    totControls(form, { blk = gen, general = true })
end

local function engineContent(form)
    form:header("Engine", "These set Blizzard's nameplate CVars. Changes made in combat apply when combat ends.")
    form:check("Show enemy nameplates",
        function() return gen().showEnemies end,
        function(v) gen().showEnemies = v end)
    form:check("Show friendly player nameplates",
        function() return gen().showFriendlyPlayers end,
        function(v) gen().showFriendlyPlayers = v end, nil,
        "Drawn with the Enemy Player layout. Players you can't attack are name-only by default (see the Enemy Player tab).")
    form:check("Show friendly NPC nameplates",
        function() return gen().showFriendlyNPCs end,
        function(v) gen().showFriendlyNPCs = v end, nil,
        "Drawn with the Enemy NPC layout. NPCs you can't attack are name-only by default (see the Enemy NPC tab).")
    form:check("Click through friendly nameplates",
        function() return gen().friendlyClickThrough end,
        function(v) gen().friendlyClickThrough = v end, nil,
        { "Friendly nameplates ignore clicks, so a party member's plate can't steal a click meant for the mob behind it. Target friends by their character or raid frame.",
          "Covers every friendly plate, NPCs included. Changed in combat, it applies when combat ends." })
    form:check("Always show nameplates (not only in combat)",
        function() return gen().showAll end,
        function(v) gen().showAll = v end)
    form:stepper("View distance", 5, 41,
        function() return gen().maxDistance end,
        function(v) gen().maxDistance = v end, "yards")
    form:check("Stack nameplates instead of overlapping them",
        function() return gen().stacking end,
        function(v) gen().stacking = v end)
    form:stepper("Vertical spacing", 50, 250,
        function() return gen().overlapV end,
        function(v) gen().overlapV = v end, "%", 5)
    form:stepper("Click box padding X", -100, 100,
        function() return gen().clickPadX end,
        function(v) gen().clickPadX = v end, "px", 1,
        { "Extra click area on each side of the bar (the click box is the invisible targeting area). In screen pixels, so it ignores interface scale.",
          "Negative makes the box narrower than the bar, for plates packed side by side." })
    form:stepper("Click box padding Y", -100, 100,
        function() return gen().clickPadY end,
        function(v) gen().clickPadY = v end, "px", 1,
        { "Extra click area above and below the bar. Also sets how far apart stacked plates sit: lower it to stack tighter.",
          "Negative shrinks the box inside the bar, so plates stack closer than the bar is tall. The box never goes below 1px." })
    form:stepper("Click box offset Y", -50, 50,
        function() return gen().clickOffsetY end,
        function(v) gen().clickOffsetY = v end, "px", 1,
        { "Shifts the click box up, so more of Padding Y sits above the bar. Positive is up. Doesn't change stacking distance.",
          "Works by lowering the bar, cast bar and auras inside the box by this many pixels." })
    form:button("Show Clickpad Area for 10s", function()
        local NP = addon.Nameplates
        if NP and NP.ShowClickPadArea then NP.ShowClickPadArea() end
    end, "Shades the click padding on every nameplate for 10 seconds: cyan is the padding, the gap inside is the health bar. Keeps running with this window closed.", 200)
    form:check("Keep nameplates the same size at any distance",
        function() return gen().constantSize ~= false end,
        function(v) gen().constantSize = v end, nil,
        "Turns off the game's distance scaling, so only the Scale settings here size a plate. Unticking restores your previous values.")
    form:check("Keep nameplates at the same opacity at any distance",
        function() return gen().constantAlpha ~= false end,
        function(v) gen().constantAlpha = v end, nil,
        "Turns off the game's own fading (non-target plates at half opacity, distant ones fainter), so only the Fade settings here dim a plate. Unticking restores your previous values.")
end

-- ── Enemy NPC / Enemy Player ─────────────────────────────────────────────────
-- One set of pages for both: they differ only in heading text, the class-color
-- option and where the name-only switches live, so a second near-identical set
-- would just be somewhere to drift apart. Each page takes the unit type as a
-- context table rather than closing over one, so the two tabs and the Search
-- tab's recorder all drive the same five functions.
--
-- Formats and placements come off Data's lists, so the two pickers below can't
-- offer one the engine can't draw.
local function healthFormatOptions()
    local out = {}
    for _, e in ipairs(Data.HEALTH_FORMATS) do
        out[#out + 1] = { value = e.value, label = e.label }
    end
    return out
end

-- Same deal as the health formats: built off Data's list so the picker can't
-- offer a placement the engine has no anchor points for.
local function namePlacementOptions()
    local out = {}
    for _, e in ipairs(Data.NAME_PLACEMENTS) do
        out[#out + 1] = { value = e.value, label = e.label }
    end
    return out
end

-- `ctx.extras` is how a unit type adds a section to a page it is on its own in:
-- the class colours are a player's alone, and the name-only switches differ
-- enough between the two to be written out twice rather than parameterised.
local function unitAppearance(form, ctx)
    local key = ctx.key
    form:header(ctx.title, ctx.desc)
    form:check(ctx.enableLabel,
        function() return grp(key).enabled end,
        function(v) grp(key).enabled = v end, nil,
        "Off: these units keep Blizzard's nameplates.")
    form:check(ctx.friendlyLabel,
        function() return grp(key).styleFriendly ~= false end,
        function(v) grp(key).styleFriendly = v end, nil,
        { "Draws " .. ctx.friendlyNoun .. "with everything on this tab. Unticked, they keep Blizzard's nameplates.",
          "Not in dungeons or raids: the game locks friendly nameplates there." })

    form:header("Size")
    form:stepper("Bar width", 40, 300,
        function() return grp(key).width end,
        function(v) grp(key).width = v end, "px", 2)
    form:stepper("Bar height", 4, 40,
        function() return grp(key).height end,
        function(v) grp(key).height = v end, "px")
    form:stepper("Scale", 50, 200,
        function() return grp(key).scale end,
        function(v) grp(key).scale = v end, "%", 5)

    if ctx.extras.appearance then ctx.extras.appearance(form, key) end

    form:header("Execute range marker")
    form:check("Show a line at the execute threshold",
        function() return grp(key).executeMarker end,
        function(v) grp(key).executeMarker = v end, nil,
        "A line across the health bar at the percentage below, to show execute range.")
    form:dropdown("Draw it", Data.EXECUTE_MARKER_MODES,
        function() return grp(key).executeMarkerMode or "overlay" end,
        function(v) grp(key).executeMarkerMode = v end, 170,
        { "Over: the line is always visible on top of the health.",
          "Under: the health covers the line until the unit drops below the threshold." })
    form:check("Only show it once the unit is in range",
        function() return grp(key).executeMarkerInRangeOnly end,
        function(v) grp(key).executeMarkerInRangeOnly = v end, nil,
        "Hides the line until the unit's health reaches the threshold.")
    form:stepper("Threshold", 1, 99,
        function() return grp(key).executePercent end,
        function(v) grp(key).executePercent = v end, "% health", 1,
        "20% is warrior Execute. Measured from the empty end of the bar.")
    form:stepper("Line thickness", 1, 6,
        function() return grp(key).executeMarkerWidth end,
        function(v) grp(key).executeMarkerWidth = v end, "px", 1,
        "In screen pixels, so it stays this wide at any bar size or scale.")
    form:stepper("Line opacity", 5, 100,
        function() return grp(key).executeMarkerAlpha end,
        function(v) grp(key).executeMarkerAlpha = v end, "%", 5,
        "Dims the glow along with the line.")
    form:color("Line colour", function() return grp(key).executeMarkerColor end,
        "The glow takes this colour too.")
    form:check("Soft glow either side of the line",
        function() return grp(key).executeMarkerGlow end,
        function(v) grp(key).executeMarkerGlow = v end, nil,
        "A soft fade out from both sides of the line.")
    form:stepper("Glow width", 1, 12,
        function() return grp(key).executeMarkerGlowWidth end,
        function(v) grp(key).executeMarkerGlowWidth = v end, "px", 1,
        "How far the glow reaches on each side, in screen pixels.")
    form:stepper("Glow strength", 5, 100,
        function() return grp(key).executeMarkerGlowAlpha end,
        function(v) grp(key).executeMarkerGlowAlpha = v end, "%", 5,
        "Glow brightness at the line, as a share of the line's opacity. Fades to nothing at the edge.")
end

local function unitNameLevel(form, ctx)
    local key = ctx.key
    form:header("Name and level")
    form:check("Show name",
        function() return grp(key).showName end,
        function(v) grp(key).showName = v end)
    form:stepper("Name font size", 6, 24,
        function() return grp(key).nameSize end,
        function(v) grp(key).nameSize = v end)
    form:dropdown("Position", namePlacementOptions(),
        function() return grp(key).namePlacement or "aboveLeft" end,
        function(v) grp(key).namePlacement = v end, 170,
        "Inner puts the name on the bar. Below is where the cast bar goes, so nudge one clear if you use both.")
    form:stepper("Nudge X", -150, 150,
        function() return grp(key).nameX end,
        function(v) grp(key).nameX = v end, "px")
    form:stepper("Nudge Y", -100, 100,
        function() return grp(key).nameY end,
        function(v) grp(key).nameY = v end, "px")
    form:stepper("Truncate name after", 0, 40,
        function() return grp(key).truncateName end,
        function(v) grp(key).truncateName = v end, "characters (0 = never)")
    form:check("Show level",
        function() return grp(key).showLevel end,
        function(v) grp(key).showLevel = v end, nil,
        "Skull-level mobs show their minimum level with a \"+\".")
    form:stepper("Level font size", 6, 24,
        function() return grp(key).levelSize end,
        function(v) grp(key).levelSize = v end, nil, nil,
        "The level's own size. The rest of its font is on the General tab, under \"Level text uses its own font\".")
    form:dropdown("Level position", namePlacementOptions(),
        function() return grp(key).levelPlacement or "aboveRight" end,
        function(v) grp(key).levelPlacement = v end, 170,
        "Where the level sits, set separately from the name. Below is where the cast bar goes, so nudge one clear if you use both.")
    form:stepper("Level nudge X", -150, 150,
        function() return grp(key).levelX end,
        function(v) grp(key).levelX = v end, "px")
    form:stepper("Level nudge Y", -100, 100,
        function() return grp(key).levelY end,
        function(v) grp(key).levelY = v end, "px")

    -- Last on the page rather than first: both unit types' extra sections are
    -- about the name, and one of them sets a size that reads against the one
    -- above it.
    if ctx.extras.name then ctx.extras.name(form, key) end
end

local function unitHealthText(form, ctx)
    local key = ctx.key
    form:header("Health text")
    form:check("Show health text on the bar",
        function() return grp(key).showHealthText end,
        function(v) grp(key).showHealthText = v end)
    local HEALTH_NUDGE_NOTE =
        "Offset from the slot's edge of the bar."
    -- One format and one nudge pair per slot, left to right as they sit on the
    -- bar. Each slot's keys come off Data's list, so the page can't offer a slot
    -- the engine doesn't draw.
    for _, slot in ipairs(Data.HEALTH_TEXT_SLOTS) do
        form:dropdown(slot.label .. " text", healthFormatOptions(),
            function() return grp(key)[slot.format] or "none" end,
            function(v) grp(key)[slot.format] = v end, 140,
            { "What the " .. slot.label:lower() .. "of the bar shows. Hidden leaves it empty.",
              "The name sits on the left by default, so move it (Name and level > Position) before putting health text there." })
        form:stepper(slot.label .. " nudge X", -100, 100,
            function() return grp(key)[slot.x] end,
            function(v) grp(key)[slot.x] = v end, "px", nil, HEALTH_NUDGE_NOTE)
        form:stepper(slot.label .. " nudge Y", -50, 50,
            function() return grp(key)[slot.y] end,
            function(v) grp(key)[slot.y] = v end, "px", nil, HEALTH_NUDGE_NOTE)
    end
end

local function unitCastBar(form, ctx)
    local key = ctx.key
    form:header("Cast bar")
    form:check("Show cast bar",
        function() return grp(key).showCastBar end,
        function(v) grp(key).showCastBar = v end)
    form:stepper("Cast bar height", 4, 30,
        function() return grp(key).castHeight end,
        function(v) grp(key).castHeight = v end, "px")
    form:stepper("Gap below health bar", 0, 20,
        function() return grp(key).castOffset end,
        function(v) grp(key).castOffset = v end, "px")
    form:check("Show spell icon",
        function() return grp(key).castShowIcon end,
        function(v) grp(key).castShowIcon = v end)
    form:check("Show spell name",
        function() return grp(key).castShowName end,
        function(v) grp(key).castShowName = v end, nil,
        "Its font is on the General tab under Fonts, as \"Cast bar spell name\". Otherwise it uses the general font, sized to the bar.")
    form:check("Show remaining cast time",
        function() return grp(key).castShowTimer end,
        function(v) grp(key).castShowTimer = v end)
    form:check("Flash the bar when a cast is interrupted",
        function() return grp(key).castShowInterrupt end,
        function(v) grp(key).castShowInterrupt = v end, nil,
        { "Keeps the bar in the interrupted colour with the word across it, so you can tell a kicked cast from a finished one.",
          "The word is the game's own, in your language. Its font is on the General tab under Fonts, as \"Interrupt flash\"." })
    form:stepper("Interrupt flash lasts", 0.1, 5,
        function() return grp(key).castInterruptHold end,
        function(v) grp(key).castInterruptHold = v end, "seconds", 0.1,
        "How long the flash lasts, fade included. A new cast from the same unit clears it early.")
    form:color("Cast color", function()
        local g = grp(key); g.castColor = g.castColor or { 0.90, 0.70, 0.15 }; return g.castColor
    end)
    form:color("Channel color", function()
        local g = grp(key); g.castChannelColor = g.castChannelColor or { 0.35, 0.75, 0.95 }; return g.castChannelColor
    end)
    form:color("Interrupted color", function()
        local g = grp(key); g.castInterruptColor = g.castInterruptColor or { 0.85, 0.15, 0.15 }; return g.castInterruptColor
    end, "The bar's colour during the flash.")
end

local function unitTot(form, ctx)
    local key = ctx.key
    form:header("Target of target")
    form:check("Give " .. ctx.title .. " plates their own target of target settings",
        function() return grp(key).totOverride end,
        function(v) grp(key).totOverride = v end, nil,
        "Ignored until ticked; these plates use the General tab's settings.\nTicking copies the General tab's settings once. Later changes there aren't carried over. Unticking returns to the general settings and keeps this copy.")
    totControls(form, { blk = function() return Data.TotOverrideBlock(grp(key), gen()) end })
end

-- The five pages of a unit tab, in the order a plate is read: what it looks
-- like, what it says, then the two bars.
local UNIT_SECTIONS = {
    { key = "appearance", label = "Appearance",       width =  96, fill = unitAppearance },
    { key = "name",       label = "Name & Level",     width = 104, fill = unitNameLevel  },
    { key = "health",     label = "Health Text",      width =  96, fill = unitHealthText },
    { key = "cast",       label = "Cast Bar",         width =  80, fill = unitCastBar    },
    { key = "tot",        label = "Target of Target", width = 128, fill = unitTot        },
}

local ENEMY_NPC = {
    key         = "enemyNPC",
    title       = "Enemy NPC",
    enableLabel = "Use custom nameplates for enemy NPCs",
    friendlyLabel = "Use this look for friendly NPCs too",
    friendlyNoun  = "friendly NPCs",
    extras = {
        name = function(form, key)
            -- Two switches under one header rather than a section each: they are
            -- the same result reached over a different set of plates, and they
            -- share the font size underneath.
            form:header("Name only")
            form:check("Always, for every NPC",
                function() return grp(key).nameOnlyAlways end,
                function(v) grp(key).nameOnlyAlways = v end, nil,
                "Every NPC plate shows only its name. Threat colouring applies to the name.\nIf \"Hide them on players shown as a name only\" is ticked on the Auras page, NPC aura rows are hidden too.")
            form:check("For NPCs I can't attack",
                function() return grp(key).nameOnlyWhenSafe end,
                function(v) grp(key).nameOnlyWhenSafe = v end, nil,
                "Quest givers, vendors, guards, and anything owned by a player you can't attack (pets, totems, guardians). The full plate returns once it becomes attackable.")
            form:stepper("Name font size without the bar", 6, 32,
                function() return grp(key).nameOnlySize end,
                function(v) grp(key).nameOnlySize = v end, nil, nil,
                "Name size while the bar is hidden.")
        end,
    },
}

local ENEMY_PLAYER = {
    key         = "enemyPlayer",
    title       = "Enemy Player",
    enableLabel = "Use custom nameplates for enemy players",
    friendlyLabel = "Use this look for friendly players too",
    friendlyNoun  = "friendly players",
    extras = {
        appearance = function(form, key)
            local CLASS_COLOR_NOTE =
                "Threat colouring never applies to players, so these (or the hostile reaction colour) are what you see. Each works on its own."
            form:header("Color")
            form:check("Color the health bar by class",
                function() return grp(key).classColor end,
                function(v) grp(key).classColor = v end, nil, CLASS_COLOR_NOTE)
            form:check("Color the name by class",
                function() return grp(key).classColorName end,
                function(v) grp(key).classColorName = v end, nil, CLASS_COLOR_NOTE)
        end,
        name = function(form, key)
            form:header("Guild")
            form:check("Show guild name",
                function() return grp(key).showGuild end,
                function(v) grp(key).showGuild = v end, nil,
                "Works on anyone the game reports a guild for; no need to target or inspect them.")
            form:stepper("Guild font size", 6, 24,
                function() return grp(key).guildSize end,
                function(v) grp(key).guildSize = v end)
            form:dropdown("Guild position", namePlacementOptions(),
                function() return grp(key).guildPlacement or "belowCenter" end,
                function(v) grp(key).guildPlacement = v end, 170,
                "Placed against the health bar like the name, but set separately. Below is where the cast bar goes, so nudge one clear if you use both.")
            form:stepper("Guild nudge X", -150, 150,
                function() return grp(key).guildX end,
                function(v) grp(key).guildX = v end, "px")
            form:stepper("Guild nudge Y", -100, 100,
                function() return grp(key).guildY end,
                function(v) grp(key).guildY = v end, "px")

            form:header("Players you can't attack")
            form:check("Show only their name, with no bar",
                function() return grp(key).nameOnlyWhenSafe end,
                function(v) grp(key).nameOnlyWhenSafe = v end, nil,
                "Hides the bar, outline, level, health text, cast bar, target ornament and icons; the name stays centred. Flagging for PvP brings the full plate back.")
            form:stepper("Name font size without the bar", 6, 32,
                function() return grp(key).nameOnlySize end,
                function(v) grp(key).nameOnlySize = v end, nil, nil,
                "Name size while the bar is hidden.")
        end,
    },
}

local function buildUnitPanel(parent, ctx)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { barHeight = 22 })

    for _, sec in ipairs(UNIT_SECTIONS) do
        local tab = addSubTab(sec.key, sec.label, sec.width, function(content)
            return formPanel(content, function(form) sec.fill(form, ctx) end)
        end)
        tab:SetHeight(18)
        tab.text:SetFontObject("GameFontNormalSmall")
    end

    selectSubTab(panel, UNIT_SECTIONS[1].key)
    return panel
end

local function buildEnemyNPCPanel(parent)    return buildUnitPanel(parent, ENEMY_NPC)    end
local function buildEnemyPlayerPanel(parent) return buildUnitPanel(parent, ENEMY_PLAYER) end

-- ── Coloring ─────────────────────────────────────────────────────────────────
-- Two ways to color a plate, on two pages of one tab: by what your threat on
-- the mob is, and by how much of its armor has been stripped off it. One or the
-- other, never both — a bar has one color, and the two of them fighting over it
-- would come down to whichever the engine checked first. So each page's enable
-- switch turns the other page's off, here and again in the engine.
--
-- The third page, threat indicators, is light drawn round the plate rather than
-- a color for the bar, so it is outside that pair and runs alongside either.
local ONE_AT_A_TIME =
    "Threat colouring and debuff colouring can't both be on: a bar has one colour. Ticking this unticks the other."

local function threatContent(form)
    form:header("Threat coloring",
        "Colours enemy NPC health bars by your threat on them. Players use class or reaction colour instead.")
    form:check("Enable threat coloring",
        function() return threatData().enabled end,
        function(v)
            threatData().enabled = v
            if v then armorData().enabled = false end
        end, nil, ONE_AT_A_TIME)
    form:check("Tank mode — I'm the one meant to be holding threat",
        function() return threatData().tankMode end,
        function(v) threatData().tankMode = v end, nil,
        "Same switch as on the Indicators page.")
    form:check("Only color units that are fighting me or my group",
        function() return threatData().combatOnly end,
        function(v) threatData().combatOnly = v end, nil,
        "Mobs you're not involved with keep their reaction colour. Untick to threat-colour anything in combat with anyone.")

    form:header("Threat colors — DPS and healers")
    form:color("Not on me (good)", function()
        local c = threatData().colors; c.noThreat = c.noThreat or { 0.25, 0.80, 0.35 }; return c.noThreat
    end)
    form:color("Climbing the list", function()
        local c = threatData().colors; c.gaining = c.gaining or { 0.95, 0.80, 0.20 }; return c.gaining
    end)
    form:color("I have aggro (bad)", function()
        local c = threatData().colors; c.aggro = c.aggro or { 0.90, 0.15, 0.15 }; return c.aggro
    end)
    form:color("On the main tank", function()
        local c = threatData().colors; c.mainTank = c.mainTank or { 0.45, 0.58, 0.72 }; return c.mainTank
    end, "Needs a raid Main Tank assignment, so it never shows solo or in a party. Checked after your own threat.")

    form:header("Threat colors — tank mode", "The same three states with their meanings flipped: holding threat is good.")
    form:color("Holding threat (good)", function()
        local c = threatData().colors; c.tankSecure = c.tankSecure or { 0.25, 0.55, 0.95 }; return c.tankSecure
    end)
    form:color("Losing threat", function()
        local c = threatData().colors; c.tankLosing = c.tankLosing or { 0.95, 0.80, 0.20 }; return c.tankLosing
    end)
    form:color("Lost it entirely (bad)", function()
        local c = threatData().colors; c.tankLost = c.tankLost or { 0.90, 0.15, 0.15 }; return c.tankLost
    end)

    form:header("Priority against NPC colors",
        "An NPC tagged on the NPC List tab keeps its own colour regardless of threat. These decide when threat takes over.")
    local OVERRIDE_NOTE = {
        "With the first two ticked, a tagged NPC keeps its colour until it turns on you, then shows the aggro colour. The third flips it one step earlier. Untick the second to let threat colouring always win.",
        "In tank mode the two steps are losing threat and having lost it.",
    }
    form:check("Threat colors override custom NPC colors",
        function() return threatData().overrideNpcColors end,
        function(v) threatData().overrideNpcColors = v end, nil, OVERRIDE_NOTE)
    form:check("...only once I've actually pulled threat",
        function() return threatData().overrideOnlyOnAggro end,
        function(v) threatData().overrideOnlyOnAggro = v end, nil, OVERRIDE_NOTE)
    form:check("...counting climbing the threat list as pulled",
        function() return threatData().overrideOnGaining end,
        function(v) threatData().overrideOnGaining = v end, nil, OVERRIDE_NOTE)

    form:header("Reaction colors", "Used when neither threat nor debuff colouring applies: out of combat, not on the threat table, and friendly units.")
    form:color("Hostile", function()
        local r = threatData().reaction; r.hostile = r.hostile or { 0.85, 0.16, 0.16 }; return r.hostile
    end)
    form:color("Neutral", function()
        local r = threatData().reaction; r.neutral = r.neutral or { 0.92, 0.78, 0.20 }; return r.neutral
    end)
    form:color("Friendly", function()
        local r = threatData().reaction; r.friendly = r.friendly or { 0.20, 0.75, 0.25 }; return r.friendly
    end)
    form:color("Tapped by someone else", function()
        local r = threatData().reaction; r.tapped = r.tapped or { 0.50, 0.50, 0.50 }; return r.tapped
    end)
end

-- ── Coloring / armor debuffs ─────────────────────────────────────────────────
local function armorContent(form)
    form:header("Armor debuff coloring",
        "Colours enemy NPC health bars by how much armor has been stripped: the first colour at none, the last at all. Counts Sunder Armor, Expose Armor, Faerie Fire and Curse of Recklessness at every rank.")
    form:check("Enable debuff coloring",
        function() return armorData().enabled end,
        function(v)
            armorData().enabled = v
            if v then threatData().enabled = false end
        end, nil,
        { "Only enemy NPCs with a known armor value (see \"Armor to measure against\" below). Everything else keeps its normal colour.",
          ONE_AT_A_TIME })
    form:check("Debuff colors override custom NPC colors",
        function() return armorData().overrideNpcColor end,
        function(v) armorData().overrideNpcColor = v end, nil,
        "For a plate with both an NPC List colour and an armor state. Unticked, the NPC List colour wins.")

    form:header("Gradient",
        "The bar blends through these three as debuffs land, reaching the middle one at halfway.")
    form:color("None of it off", function()
        local c = armorData().colors; c.empty = c.empty or { 0.90, 0.15, 0.15 }; return c.empty
    end)
    form:color("Part way", function()
        local c = armorData().colors; c.mid = c.mid or { 0.95, 0.80, 0.20 }; return c.mid
    end)
    form:color("All of it off", function()
        local c = armorData().colors; c.full = c.full or { 0.25, 0.80, 0.35 }; return c.full
    end)

    form:header("What each debuff takes off",
        "In armor points. These are max-rank values; set them to the rank your raid actually casts.")
    form:stepper("Sunder Armor, per stack", 0, 2000,
        function() return armorData().sunderPerStack end,
        function(v) armorData().sunderPerStack = v end, nil, 25,
        "Multiplied by the mob's stack count, so five stacks of 450 is 2250 armor.")
    form:stepper("Expose Armor", 0, 10000,
        function() return armorData().exposeArmorFlat end,
        function(v) armorData().exposeArmorFlat = v end, nil, 50,
        "Counts instead of Sunder Armor, not on top: each clears the other in game, so the bigger one counts.")
    form:stepper("Faerie Fire", 0, 5000,
        function() return armorData().faerieFireFlat end,
        function(v) armorData().faerieFireFlat = v end, nil, 25,
        "Added on top of whichever of the two above counted. The feral version counts the same.")
    form:stepper("Curse of Recklessness", 0, 5000,
        function() return armorData().curseReckFlat end,
        function(v) armorData().curseReckFlat = v end, nil, 25,
        "Added on top of whichever of the two above counted.")

    form:header("Armor to measure against",
        "The mob's starting armor, which turns the total into a colour. Comes from a built-in list of key bosses (levels 53-63, skulls at their level 63 value).\nThe list has no editor. Edit it with the game closed in WTF\\Account\\<account>\\SavedVariables\\DrievsEssentials.lua, under ...settings.nameplates.armor.baseArmor (by class, then level; [-1] is a skull).")
    form:check("Use one figure for everything else",
        function() return armorData().useDefaultArmor end,
        function(v) armorData().useDefaultArmor = v end, nil,
        "Mobs not on the list get no gradient. Tick to measure them against the number below instead (approximate).")
    form:stepper("Armor for everything else", 0, 20000,
        function() return armorData().defaultArmor end,
        function(v) armorData().defaultArmor = v end, nil, 50,
        "Only used with the box above ticked.")

    form:header("Test mode",
        "Gives every mob in a level range the same armor value, so the gradient can be tested solo. Default range is the Stockades (levels 24-28). Overrides the list and the fallback above.")
    form:check("Treat a level range as fixed armor",
        function() return armorData().testMode end,
        function(v) armorData().testMode = v end, nil,
        { "Sunder a mob: five stacks of 450 against 3500 is about two thirds of the way from the first colour to the last.",
          "Needs debuff colouring switched on at the top of this page. /denp armortest toggles this from inside the dungeon." })
    form:stepper("Lowest level", 1, 63,
        function() return armorData().testMinLevel end,
        function(v) armorData().testMinLevel = v end, nil, 1,
        "Inclusive. Skull-level mobs are in no range.")
    form:stepper("Highest level", 1, 63,
        function() return armorData().testMaxLevel end,
        function(v) armorData().testMaxLevel = v end, nil, 1,
        "Inclusive. Set both to the same level to test exactly one.")
    form:stepper("Armor for that range", 0, 20000,
        function() return armorData().testArmor end,
        function(v) armorData().testArmor = v end, nil, 50,
        "The armor every mob in the range is measured against. 3500 is roughly a level 60 humanoid.")
end

-- ── Coloring / threat indicators ─────────────────────────────────────────────
local function indicatorContent(form)
    form:header("Threat indicators",
        "Glows around enemy nameplates: a meter for how close you are to pulling, an outline once you're close, and a red glow once the mob is on you. Or just one indicator that changes colour. Doesn't touch the health bar, so it works alongside threat or debuff colouring.")
    form:check("Enable threat indicators",
        function() return indicatorData().enabled end,
        function(v) indicatorData().enabled = v end, nil,
        "While this page is open, nearby nameplates play the indicators on a loop so you can judge them without a fight. They return to normal when you leave.")
    form:dropdown("Show", Data.THREAT_INDICATOR_MODES,
        function() return indicatorData().mode or "full" end,
        function(v) indicatorData().mode = v end, 220,
        { "All three: the meter, the warning outline, then the overaggro glow, each set up below.",
          "One: only the indicator picked under \"One indicator\", for the last two stages, its colour telling them apart." })
    form:check("Tank mode — I'm the one meant to be holding threat",
        function() return threatData().tankMode end,
        function(v) threatData().tankMode = v end, nil,
        { "Same switch as on the Threat page.",
          "Ticked, the meter shows the nearest challenger's share of your threat, the warning shows as they close in, and overaggro means you've lost the mob (unless the raid's main tank has it)." })
    form:check("Only in a party or raid",
        function() return indicatorData().groupOnly end,
        function(v) indicatorData().groupOnly = v end, nil,
        "Solo, every mob is on you, so overaggro would always be lit and the meter always full.")
    form:stepper("Warn at", 0, 100,
        function() return indicatorData().warnAt end,
        function(v) indicatorData().warnAt = v end, "%", 5,
        "How close to pulling threat (in tank mode: the nearest challenger) before the warning shows. It also shows when the game says you've passed the tank (tanking: your hold is slipping).")
    form:stepper("Pull in", -10, 10,
        function() return indicatorData().inset end,
        function(v) indicatorData().inset = v end, "px", 1,
        "Moves the indicators in towards the plate, or out with a negative number.")

    -- The on-a-tank stage: one switch and one pair of colours, for both modes.
    local function onTank()
        local t = indicatorData()
        t.onTank = t.onTank or {}
        return t.onTank
    end
    local function tankColor(field, def)
        return function()
            local o = onTank()
            o[field] = o[field] or { def[1], def[2], def[3] }
            return o[field]
        end
    end
    form:header("Mobs on a tank",
        "Lights the indicator in its own colour while a tank in your group holds the mob. With all three indicators it's the warning outline; with one, that one.")
    form:check("Show mobs a tank is holding",
        function() return onTank().enabled end,
        function(v) onTank().enabled = v end, nil,
        { "A tank is a group member with the Tank role, or the raid's assigned Main Tank.",
          "Your own threat comes first: once you're close to pulling, the warning takes over. In tank mode it marks a mob another tank took from you instead of showing it as lost." })
    form:color("On a tank — glow", tankColor("color", { 0.00, 0.50, 1.00 }),
        "The soft light around it while a tank has the mob.")
    form:color("On a tank — hot centre", tankColor("highlight", { 0.65, 0.88, 1.00 }),
        "The bright line through the glow while a tank has the mob.")

    -- "One" mode's settings. Its two stages are tables of their own, made on
    -- first use like the looks' are (look() below).
    local function one()
        local t = indicatorData()
        t.single = t.single or {}
        return t.single
    end
    local function stageColor(key, field, def)
        return function()
            local o = one()
            o[key] = o[key] or {}
            o[key][field] = o[key][field] or { def[1], def[2], def[3] }
            return o[key][field]
        end
    end
    form:header("One indicator",
        "Used when Show is set to One. Lights in the first colour pair as you near overaggro and the second once you have it (tank mode: someone closing in, then the mob lost). Also lights while a tank holds the mob, if that's ticked.")
    form:dropdown("Indicator", Data.THREAT_INDICATOR_LOOKS,
        function() return one().look or "warning" end,
        function(v) one().look = v end, 220,
        "Always drawn whole: the meter at full width, the outline still bending round your target's pins.")
    form:check("Connect the outline's sides",
        function() return one().joinSides end,
        function(v) one().joinSides = v end, nil,
        "Warning outline only: one unbroken line down each side instead of fading between the corners.")
    form:check("Disable the outline's glow",
        function() return one().noGlow end,
        function(v) one().noGlow = v end, nil,
        "Warning outline only: just the line and a thin rim, without the wide glow.")
    form:check("Ignore the target's pins",
        function() return one().ignorePins end,
        function(v) one().ignorePins = v end, nil,
        "Warning outline only: keeps square corners on your target instead of bending round the target pins. The pins will overlap its corners.")
    form:stepper("Outline thickness", 1, Data.THREAT_OUTLINE_THICKNESS,
        function() return one().thickness end,
        function(v) one().thickness = v end, nil, 1,
        "Warning outline only: line thickness. Grows outward, so it still clears your target's pins.")
    form:color("Close to overaggro — glow", stageColor("close", "color", { 1.00, 0.37, 0.00 }),
        "The soft light around it while you're close.")
    form:color("Close to overaggro — hot centre", stageColor("close", "highlight", { 1.00, 0.92, 0.45 }),
        "The bright line through the glow while you're close.")
    form:color("Overaggro — glow", stageColor("over", "color", { 1.00, 0.00, 0.00 }),
        "The soft light around it once you have overaggro.")
    form:color("Overaggro — hot centre", stageColor("over", "highlight", { 1.00, 0.45, 0.45 }),
        "The bright line through the glow once you have overaggro.")
    form:stepper("Size", 50, 200,
        function() return one().size end,
        function(v) one().size = v end, "%", 5,
        "Scales it on top of its automatic sizing with the health bar.")
    form:stepper("Brightness", 10, 100,
        function() return one().alpha end,
        function(v) one().alpha = v end, "%", 5)

    local function look(key)
        local t = indicatorData()
        t[key] = t[key] or {}
        return t[key]
    end
    local function lookGroup(key, title, desc, showLabel, glow, hot)
        form:header(title, desc)
        form:check(showLabel,
            function() return look(key).enabled ~= false end,
            function(v) look(key).enabled = v end)
        form:color("Glow", function()
            local l = look(key); l.color = l.color or { glow[1], glow[2], glow[3] }; return l.color
        end, "The soft light around it.")
        form:color("Hot centre", function()
            local l = look(key); l.highlight = l.highlight or { hot[1], hot[2], hot[3] }; return l.highlight
        end, "The bright line through the glow.")
        form:stepper("Size", 50, 200,
            function() return look(key).size end,
            function(v) look(key).size = v end, "%", 5,
            "Scales it on top of its automatic sizing with the health bar.")
        form:stepper("Brightness", 10, 100,
            function() return look(key).alpha end,
            function(v) look(key).alpha = v end, "%", 5)
    end

    lookGroup("meter", "Threat meter",
        "Used when Show is set to All three. An amber glow on the plate's top edge showing how close you are to pulling. Hidden during overaggro.",
        "Show the meter", { 1.00, 0.46, 0.00 }, { 1.00, 0.92, 0.62 })
    form:dropdown("Fill by", Data.THREAT_METER_FILLS,
        function() return look("meter").fill or "width" end,
        function(v) look("meter").fill = v end, 220,
        "How a part-full meter looks: narrower, lower, or dimmer.")
    lookGroup("warning", "Aggro warning",
        "Used when Show is set to All three. An orange outline once the meter passes \"Warn at\". On your target it bends round the target pins.",
        "Show the warning", { 1.00, 0.37, 0.00 }, { 1.00, 0.92, 0.45 })
    form:check("Connect the sides",
        function() return look("warning").joinSides end,
        function(v) look("warning").joinSides = v end, nil,
        "One unbroken line down each side instead of fading between the corners.")
    form:check("Disable glow",
        function() return look("warning").noGlow end,
        function(v) look("warning").noGlow = v end, nil,
        { "Just the line and a thin rim, without the wide glow.",
          "Mobs a tank is holding use this outline in their own colours." })
    form:check("Ignore the target's pins",
        function() return look("warning").ignorePins end,
        function(v) look("warning").ignorePins = v end, nil,
        "Keeps square corners on your target instead of bending round the target pins. The pins will overlap its corners.")
    form:stepper("Thickness", 1, Data.THREAT_OUTLINE_THICKNESS,
        function() return look("warning").thickness end,
        function(v) look("warning").thickness = v end, nil, 1,
        "Line thickness. Grows outward, so it still clears your target's pins.")
    lookGroup("overaggro", "Overaggro",
        "Used when Show is set to All three. A red glow on the plate's top and bottom edges once the mob is on you (tank mode: once it's off you).",
        "Show overaggro", { 1.00, 0.00, 0.00 }, { 1.00, 0.45, 0.45 })
end

-- The pages of the Coloring tab. A nested strip rather than more entries on the
-- module's own bar: that bar is full at the window's minimum width, and these
-- all answer what a plate should say about threat.
local COLOR_SECTIONS = {
    { key = "threat",     label = "Threat",     width = 76, fill = threatContent },
    { key = "armor",      label = "Debuffs",    width = 84, fill = armorContent  },
    -- A builder rather than a fill, like the General tab's Icons page: it plays
    -- the indicators on every plate while it is open. OnHide covers every way
    -- out, since it fires when an ancestor hides too.
    { key = "indicators", label = "Indicators", width = 92, build = function(content)
        local page = formPanel(content, indicatorContent)
        page:HookScript("OnShow", function() setThreatPreview(true)  end)
        page:HookScript("OnHide", function() setThreatPreview(false) end)
        return page
    end },
}

local function buildColoringPanel(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { barHeight = 22 })

    for _, sec in ipairs(COLOR_SECTIONS) do
        -- Passed as a builder and never built here, the rule every panel in this
        -- file follows: a page nobody opens costs nothing.
        local tab = addSubTab(sec.key, sec.label, sec.width,
            sec.build or function(content) return formPanel(content, sec.fill) end)
        -- Smaller than a module-level sub-tab, like the aura tab's nested strip:
        -- a second row of tabs at the same size reads as a repeat of the first.
        tab:SetHeight(18)
        tab.text:SetFontObject("GameFontNormalSmall")
    end

    selectSubTab(panel, COLOR_SECTIONS[1].key)
    return panel
end

-- ── Icons ────────────────────────────────────────────────────────────────────
-- The nine frame anchor points rather than every string a frame accepts, since
-- those nine are the ones that mean something against a health bar.
local ICON_ANCHORS = {
    { value = "LEFT",        label = "Left edge"     },
    { value = "RIGHT",       label = "Right edge"    },
    { value = "TOP",         label = "Top edge"      },
    { value = "BOTTOM",      label = "Bottom edge"   },
    { value = "CENTER",      label = "Centre"        },
    { value = "TOPLEFT",     label = "Top left"      },
    { value = "TOPRIGHT",    label = "Top right"     },
    { value = "BOTTOMLEFT",  label = "Bottom left"   },
    { value = "BOTTOMRIGHT", label = "Bottom right"  },
}

local function iconsContent(form)
    form:header("Icons",
        "Icons attached to the health bar. Each is centred on its anchor point, then nudged; resizing won't move it. Name-only plates show none.\nWhile this tab is open, every enabled icon shows on all nearby nameplates so you can judge placement.")


    -- One builder for all six: they differ only in heading and what turns them on.
    local function iconGroup(title, key, desc, showLabel, showDesc)
        form:header(title, desc)
        form:check(showLabel,
            function() return iconData(key).enabled ~= false end,
            function(v) iconData(key).enabled = v end, nil, showDesc)
        form:dropdown("Sit against", ICON_ANCHORS,
            function() return iconData(key).anchor or "LEFT" end,
            function(v) iconData(key).anchor = v end, 150)
        form:stepper("Nudge X", -150, 150,
            function() return iconData(key).x end,
            function(v) iconData(key).x = v end, "px")
        form:stepper("Nudge Y", -150, 150,
            function() return iconData(key).y end,
            function(v) iconData(key).y = v end, "px")
        form:stepper("Size", 4, 48,
            function() return iconData(key).size end,
            function(v) iconData(key).size = v end, "px")
    end

    iconGroup("Raid marker", "raidMarker",
        "Raid target markers (skull, cross, star...).",
        "Show the raid marker")

    iconGroup("Quest icon", "quest",
        "On mobs for a quest you're on: a sword if the mob is the objective, a bag if you need its drop.",
        "Show the quest icon",
        "Read from the mob's tooltip, so it can take a moment to appear on a new plate.")

    -- The last four are all "what the unit IS" rather than what it's doing, so
    -- they share one explanation.
    local UNIT_KIND_NOTE =
        "Faction, elite, rare and pet are checked once when a plate appears. All four are off by default."

    iconGroup("Faction icon", "faction",
        "The Alliance or Horde symbol, on enemy players and faction NPCs. Neutral mobs get none.",
        "Show the faction icon", UNIT_KIND_NOTE)

    iconGroup("Elite icon", "elite",
        "The gold dragon, on elites and world bosses.",
        "Show the elite icon", UNIT_KIND_NOTE)

    iconGroup("Rare icon", "rare",
        "The silver dragon on rares. A rare elite can show both.",
        "Show the rare icon", UNIT_KIND_NOTE)

    iconGroup("Pet icon", "pet",
        "On anything owned by a player: hunter pets, warlock minions and the like.",
        "Show the pet icon", UNIT_KIND_NOTE)
end

local function buildIconsPanel(parent)
    local page = formPanel(parent, iconsContent)
    -- Stand-in markers on every plate while this page is up, as the aura and boss
    -- mod tabs do. OnHide covers every way out — it fires when an ancestor goes too,
    -- so leaving the module's tab or closing the window switches them off as well.
    page:HookScript("OnShow", function() setIconPreview(true)  end)
    page:HookScript("OnHide", function() setIconPreview(false) end)
    return page
end

-- The five pages of the General tab. A nested strip, the same as the Coloring
-- tab's and for the same reason: the module's own bar is full at the window's
-- minimum width. Icons came off that bar to get here.
local GENERAL_SECTIONS = {
    { key = "appearance", label = "Appearance",       width =  96, fill  = appearanceContent },
    { key = "fonts",      label = "Fonts",            width =  62, fill  = fontsContent      },
    -- A builder rather than a fill: this page draws its icons on every plate
    -- around you while it is open, so it needs the show and hide hooks.
    { key = "icons",      label = "Icons",            width =  60, build = buildIconsPanel   },
    { key = "tot",        label = "Target of Target", width = 128, fill  = totContent        },
    { key = "engine",     label = "Engine",           width =  68, fill  = engineContent     },
}

local function buildGeneralPanel(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { barHeight = 22 })

    for _, sec in ipairs(GENERAL_SECTIONS) do
        local tab = addSubTab(sec.key, sec.label, sec.width,
            sec.build or function(content) return formPanel(content, sec.fill) end)
        tab:SetHeight(18)
        tab.text:SetFontObject("GameFontNormalSmall")
    end

    selectSubTab(panel, GENERAL_SECTIONS[1].key)
    return panel
end

-- ── Target ───────────────────────────────────────────────────────────────────
-- Built once from Data.TARGET_INDICATOR_ORDER: pairs() over the preset table has
-- no order, and a picker that reshuffles every login is unusable.
local INDICATOR_OPTIONS

local function indicatorOptions()
    if not INDICATOR_OPTIONS then
        INDICATOR_OPTIONS = {}
        for _, name in ipairs(Data.TARGET_INDICATOR_ORDER) do
            INDICATOR_OPTIONS[#INDICATOR_OPTIONS + 1] = { value = name, label = name }
        end
    end
    return INDICATOR_OPTIONS
end

local function targetContent(form)
    form:header("Target", "Makes your target's nameplate stand out.")
    form:check("Enable target styling",
        function() return targetData().enabled end,
        function(v) targetData().enabled = v end)

    form:header("Highlight")
    form:check("Outline the targeted nameplate",
        function() return targetData().highlight end,
        function(v) targetData().highlight = v end)
    form:color("Outline color", function()
        local t = targetData(); t.highlightColor = t.highlightColor or { 1, 1, 1 }; return t.highlightColor
    end)
    form:stepper("Outline thickness", 1, 6,
        function() return targetData().highlightSize end,
        function(v) targetData().highlightSize = v end, "px")

    form:header("Indicator")
    form:dropdown("Style", indicatorOptions(),
        function() return targetData().indicator or "None" end,
        function(v) targetData().indicator = v end, 160,
        "Ornaments around the target's health bar: corners (Pins, Gray Bold, Silver) or edges (Ornament, Epic, Double Arrows). They scale with the plate, and each has its own colour unless overridden below. \"None\" turns them off.")
    form:check("Override the indicator's color",
        function() return targetData().indicatorColorEnabled end,
        function(v) targetData().indicatorColorEnabled = v end)
    form:color("Indicator color", function()
        local t = targetData(); t.indicatorColor = t.indicatorColor or { 1, 1, 1 }; return t.indicatorColor
    end)

    form:header("Coloring")
    form:subheader("Highlight")
    form:check("Recolor the targeted health bar",
        function() return targetData().barHighlight end,
        function(v) targetData().barHighlight = v end, nil,
        "Paints your target's health bar this colour, over threat, armor, NPC List and Specific Unit colours.")
    form:color("Highlight color", function()
        local t = targetData(); t.barHighlightColor = t.barHighlightColor or { 1, 1, 1 }; return t.barHighlightColor
    end)
    form:stepper("Highlight strength", 5, 100,
        function() return targetData().barHighlightAlpha end,
        function(v) targetData().barHighlightAlpha = v end, "%", 5,
        "How far the bar's own colour is pulled towards the highlight colour. 100% replaces it outright.")

    form:header("Emphasis")
    form:stepper("Target scale", 50, 250,
        function() return targetData().scale end,
        function(v) targetData().scale = v end, "%", 5,
        { "How much bigger your target's plate is drawn. The click box grows with it.",
          "Bigger targets push stacked neighbours slightly apart. Changed in combat, it applies when combat ends." })
    form:stepper("Target opacity", 20, 100,
        function() return targetData().alpha end,
        function(v) targetData().alpha = v end, "%", 5)
    form:check("Draw the target's nameplate above the others",
        function() return targetData().raise end,
        function(v) targetData().raise = v end)

    form:header("Everything else")
    form:check("Fade the other nameplates while I have a target",
        function() return targetData().dimOthers end,
        function(v) targetData().dimOthers = v end)
    form:stepper("Faded opacity", 0, 100,
        function() return targetData().othersAlpha end,
        function(v) targetData().othersAlpha = v end, "%", 5)
end

local function buildTargetPanel(parent)
    return formPanel(parent, targetContent)
end

-- ── NPC Colors and Names ─────────────────────────────────────────────────────
-- A virtualised table: only enough rows to fill the visible area exist, re-bound
-- to a different slice as you scroll. The list runs to hundreds of entries after
-- a few raid nights, and a frame per row would stall the window open.
local ROW_H    = 24
local HEADER_H = 22
-- Rows sit 3px inside the list box's border; the column header has no such
-- inset of its own, so its labels carry the same shift to stay lined up.
local COL_INSET = 3

local COL = {
    enable = 8,
    id     = 40,
    name   = 100,
    rename = 262,
    zone   = 382,
    swatch = 524,
    color  = 548,
    remove = 656,
}
local LIST_W = 690

local COLOR_NAMES  -- built lazily from the palette; "custom" covers freehand picks

local function colorNameList()
    if not COLOR_NAMES then
        COLOR_NAMES = { "none" }
        for _, c in ipairs(Data.COLORS) do COLOR_NAMES[#COLOR_NAMES + 1] = c.name end
    end
    return COLOR_NAMES
end

local function buildNpcPanel(parent)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    local filter = ""
    local list   = {}
    local rows   = {}
    local rebuild, syncRows

    -- ── Toolbar ──────────────────────────────────────────────────────────────
    local heading = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    heading:SetPoint("TOPLEFT", 12, -12)
    heading:SetText("NPC List")
    UI.tint(heading, C.red)
    UI.infoIcon(heading, "Raid and dungeon NPCs are added the first time you see them. Tick one to give it a colour, and optionally a shorter name.")

    local exportBtn = flatButton(shell, "Export", 80, 22)
    exportBtn:SetPoint("TOPRIGHT", -12, -10)
    exportBtn:SetScript("OnClick", function()
        local str, err = Data.ExportNpcs()
        UI.showTextPopup({
            title      = "Export NPC List",
            hint       = "Copy this string (Ctrl+A, Ctrl+C) and share it with someone else.",
            text       = str or "",
            error      = str and "" or (err or "Could not export the NPC list."),
            actionText = "Close",
            selectAll  = true,
        })
    end)

    local importBtn = flatButton(shell, "Import", 80, 22)
    importBtn:SetPoint("RIGHT", exportBtn, "LEFT", -6, 0)
    importBtn:SetScript("OnClick", function()
        UI.showTextPopup({
            title      = "Import NPC List",
            hint       = "Paste an exported NPC list string. Existing entries are overwritten; the rest are left alone.",
            actionText = "Import",
            onAction   = function(_, text)
                local n, err = Data.ImportNpcs(text)
                if not n then return nil, err or "Import failed." end
                rebuild()
                apply()
                return true
            end,
        })
    end)

    local searchLbl = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    searchLbl:SetPoint("TOPLEFT", heading, "BOTTOMLEFT", 0, -12)
    searchLbl:SetText("Search:")
    UI.tint(searchLbl, C.textGrey)

    local searchBox = textBox(shell, 160, 20, nil, 60)
    searchBox:SetPoint("LEFT", searchLbl, "RIGHT", 6, 0)
    -- Filters as you type rather than on Enter: the list is short enough that
    -- re-sorting per keystroke is free.
    searchBox.box:SetScript("OnTextChanged", function(self)
        filter = self:GetText() or ""
        rebuild()
    end)

    local addLbl = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    addLbl:SetPoint("LEFT", searchBox, "RIGHT", 18, 0)
    addLbl:SetText("Add NPC ID:")
    UI.tint(addLbl, C.textGrey)

    local addBox = textBox(shell, 70, 20, nil, 8)
    addBox:SetPoint("LEFT", addLbl, "RIGHT", 6, 0)

    local addBtn = flatButton(shell, "Add", 50, 22)
    addBtn:SetPoint("LEFT", addBox, "RIGHT", 6, 0)
    addBtn:SetScript("OnClick", function()
        local id = tonumber(addBox.box:GetText())
        if not id then return end
        local d = npData()
        d.npcs = d.npcs or {}
        -- Nothing maps an ID to a name offline, so a hand-added entry starts as a
        -- placeholder and Data.Remember fills the name in when the mob is first seen.
        -- Typing an ID you already have is a request to turn it on, not a no-op.
        local e = d.npcs[id]
        if not e then
            e = { name = "NPC " .. id, zone = "" }
            d.npcs[id] = e
        end
        e.enabled = true
        e.color   = e.color or Data.ColorByName("magenta")
        e.auto    = nil
        addBox.box:SetText("")
        addBox.box:ClearFocus()
        rebuild()
        apply()
    end)

    local autoCB = createCheckbox(shell, "Remember new NPCs automatically", 260)
    autoCB:SetPoint("TOPLEFT", searchLbl, "BOTTOMLEFT", 0, -12)
    autoCB.OnChange = function(_, checked) npData().autoAdd = checked end

    local clearBtn = flatButton(shell, "Clear auto-detected", 150, 22)
    clearBtn:SetPoint("LEFT", autoCB, "RIGHT", 20, 0)
    clearBtn:SetScript("OnClick", function()
        UI.showConfirmPopup({
            title       = "Clear auto-detected NPCs",
            message     = "Remove every NPC that was auto-detected and never configured?\n\nAnything you enabled, renamed or colored is kept.",
            confirmText = "Clear",
            onConfirm   = function()
                Data.ClearAutoNpcs()
                rebuild()
            end,
        })
    end)

    local countText = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    countText:SetPoint("LEFT", clearBtn, "RIGHT", 16, 0)
    UI.tint(countText, C.textDim)

    -- ── Column header ────────────────────────────────────────────────────────
    -- Anchored under the toolbar rather than at a fixed offset: the description
    -- above wraps differently depending on window width, and a fixed offset would
    -- either overlap it or float away from it.
    local headerRow = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    headerRow:SetPoint("TOPLEFT", autoCB, "BOTTOMLEFT", -4, -12)
    headerRow:SetPoint("RIGHT", shell, "RIGHT", -8, 0)
    headerRow:SetHeight(HEADER_H)
    applyBackdrop(headerRow, 1, C.panelDark, C.tabBorder)

    local function headerLabel(text, x, width)
        local fs = headerRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("LEFT", x + COL_INSET, 0)
        fs:SetWidth(width); fs:SetJustifyH("LEFT")
        fs:SetText(text)
        UI.tint(fs, C.textWhite)
        return fs
    end
    headerLabel("On",       COL.enable, 30)
    headerLabel("NPC ID",   COL.id,     56)
    headerLabel("NPC Name", COL.name,   155)
    headerLabel("Rename To",COL.rename, 115)
    headerLabel("Zone",     COL.zone,   135)
    headerLabel("Color",   COL.swatch, 120)
    headerLabel("",         COL.remove, 30)

    -- ── Scrolling list ───────────────────────────────────────────────────────
    local listBox = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    listBox:SetPoint("TOPLEFT", headerRow, "BOTTOMLEFT", 0, -2)
    listBox:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -8, 8)
    applyBackdrop(listBox, 1, C.panelDeep, C.tabBorder)

    local scroll = CreateFrame("ScrollFrame", nil, listBox)
    scroll:SetPoint("TOPLEFT", 3, -3)
    scroll:SetPoint("BOTTOMRIGHT", -(W.scrollbarWidth + 5), 3)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(LIST_W, 1)
    scroll:SetScrollChild(content)

    local _, updateTrack = attachScrollTrack(scroll, listBox)

    local emptyText = listBox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    emptyText:SetPoint("TOP", 0, -30)
    UI.tint(emptyText, C.textDim)
    emptyText:Hide()

    local function createRow(index)
        local row = CreateFrame("Frame", nil, content)
        row:SetSize(LIST_W, ROW_H)
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)  -- re-anchored by syncRows

        -- Zebra striping, matching the header's tone so the columns stay
        -- readable across a long list.
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints(row)
        stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.stripe = stripe

        row.enable = createCheckbox(row, "", 16)
        row.enable:SetPoint("LEFT", COL.enable, 0)
        row.enable.OnChange = function(self, checked)
            if not row.entry then return end
            row.entry.enabled = checked
            -- An entry switched on with no color yet would look like a no-op,
            -- so give it the list's default rather than nothing at all.
            if checked and not row.entry.color then
                row.entry.color = Data.ColorByName("magenta")
                row.swatch.Refresh()
                row.colorDD:setValue("magenta")
            end
            row.entry.auto = nil   -- the user has touched it; no longer just noise
            apply()
        end

        row.idText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.idText:SetPoint("LEFT", COL.id, 0)
        row.idText:SetWidth(56); row.idText:SetJustifyH("LEFT")
        UI.tint(row.idText, C.textGrey)

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.nameText:SetPoint("LEFT", COL.name, 0)
        row.nameText:SetWidth(155); row.nameText:SetJustifyH("LEFT")
        UI.tint(row.nameText, C.textWhite)

        row.renameBox = textBox(row, 112, 18, function(text)
            if not row.entry then return end
            text = text and text:match("^%s*(.-)%s*$") or ""
            row.entry.rename = text ~= "" and text or nil
            if text ~= "" then row.entry.auto = nil end
            apply()
        end, 30)
        row.renameBox:SetPoint("LEFT", COL.rename, 0)

        row.zoneText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.zoneText:SetPoint("LEFT", COL.zone, 0)
        row.zoneText:SetWidth(135); row.zoneText:SetJustifyH("LEFT")
        UI.tint(row.zoneText, C.textGrey)

        row.swatch = colorSwatch(row,
            function()
                local c = row.entry and row.entry.color
                return c and c[1] or 0.4, c and c[2] or 0.4, c and c[3] or 0.42
            end,
            function(r, g, b)
                if not row.entry then return end
                row.entry.color = { r, g, b }
                row.entry.auto  = nil
                row.colorDD:setValue(Data.ColorName(row.entry.color) or "custom")
            end,
            apply, 18)
        row.swatch:SetPoint("LEFT", COL.swatch, 0)

        row.colorDD = createScrollDropdown(row, 100, colorNameList, function(name)
            if not row.entry then return end
            if name == "none" then
                row.entry.color = nil
            else
                row.entry.color = Data.ColorByName(name)
                row.entry.auto  = nil
            end
            row.swatch.Refresh()
            apply()
        end)
        row.colorDD:SetPoint("LEFT", COL.color, 0)
        row.colorDD:SetHeight(18)

        row.remove = flatButton(row, "X", 20, 18, "GameFontNormalSmall")
        row.remove:SetPoint("LEFT", COL.remove, 0)
        UI.tint(row.remove.label, C.red)
        row.remove:SetScript("OnClick", function()
            if not row.id then return end
            Data.RemoveNpc(row.id)
            rebuild()
            apply()
        end)

        rows[index] = row
        return row
    end

    local function bindRow(row, item, dataIndex)
        -- Scrolling recycles rows under the cursor. Dropping focus BEFORE the row is
        -- repointed lets the rename box commit to the NPC it was typed into rather than
        -- whichever has just scrolled into its place.
        if row.id ~= item.id and row.renameBox.box:HasFocus() then
            row.renameBox.box:ClearFocus()
        end
        row.id    = item.id
        row.entry = item.entry
        row.stripe:SetVertexColor(0.14, 0.15, 0.23, (dataIndex % 2 == 0) and 0.55 or 0.20)
        row.enable:SetChecked(item.entry.enabled and true or false)
        row.idText:SetText(tostring(item.id))
        row.nameText:SetText(item.entry.name or ("NPC " .. item.id))
        if not row.renameBox.box:HasFocus() then
            row.renameBox.box:SetText(item.entry.rename or "")
        end
        row.zoneText:SetText(item.entry.zone or "")
        row.swatch.Refresh()
        row.colorDD:setValue(item.entry.color
            and (Data.ColorName(item.entry.color) or "custom") or "none")
    end

    -- Re-binds the pooled rows to whichever slice of `list` the scroll offset
    -- now lands on. Called on every scroll as well as after a rebuild.
    syncRows = function()
        local offset = scroll:GetVerticalScroll() or 0
        local first  = math.floor(offset / ROW_H)
        local visible = math.ceil((scroll:GetHeight() or 0) / ROW_H) + 2

        for i = 1, visible do
            local row = rows[i] or createRow(i)
            local dataIndex = first + i
            local item = list[dataIndex]
            if item then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((dataIndex - 1) * ROW_H))
                bindRow(row, item, dataIndex)
                row:Show()
            else
                row.id, row.entry = nil, nil
                row:Hide()
            end
        end
        for i = visible + 1, #rows do
            rows[i].id, rows[i].entry = nil, nil
            rows[i]:Hide()
        end
    end

    rebuild = function()
        list = Data.SortedNpcs(filter)
        content:SetHeight(math.max(#list * ROW_H, 1))
        local total = 0
        local d = npData()
        for _ in pairs(d.npcs or {}) do total = total + 1 end
        countText:SetText(#list == total
            and (total .. " NPCs")
            or (#list .. " of " .. total .. " NPCs"))
        emptyText:SetText(total == 0
            and "No NPCs yet — they appear here as you run into them."
            or "Nothing matches that search.")
        emptyText:SetShown(#list == 0)
        syncRows()
        updateTrack()
    end

    scroll:HookScript("OnVerticalScroll", syncRows)
    scroll:HookScript("OnSizeChanged", function() syncRows(); updateTrack() end)

    shell:HookScript("OnShow", function()
        Data.EnsureSeeded()
        autoCB:SetChecked(npData().autoAdd ~= false)
        rebuild()
        -- The list's geometry (and so how many rows fit) isn't final on the frame it's
        -- first shown, so take a second pass once the layout has settled.
        C_Timer.After(0, rebuild)
    end)

    -- Throttled: pulling a big trash pack fires this a dozen times a second, and
    -- each rebuild re-sorts the whole list.
    local pending = false
    if addon.Nameplates then
        addon.Nameplates.onNpcAdded = function()
            if pending or not shell:IsShown() then return end
            pending = true
            C_Timer.After(1, function()
                pending = false
                if shell:IsShown() then rebuild() end
            end)
        end
    end

    return shell
end

-- ── Specific Unit ────────────────────────────────────────────────────────────
-- Look overrides for single units. The list down the left is the NPC List — every
-- NPC on it, customised or not — plus any player or other unit added by name.
-- Picking one shows it on the right, where a tick switches its overrides on.
-- Switched-on units are marked in the list and always sorted to the top.
--
-- The overrides are an ordinary form, so each is a `form:` call with its
-- explanation in the tooltip, like every other page here. Each is a tick plus a
-- value, and unticking keeps the value, so ticking it again gets it back. The
-- same goes for the main switch: turning a unit off keeps everything set on it.
--
-- The list is virtualised like the NPC List's own, for the same reason: that
-- list runs to hundreds of NPCs after a few raid nights.
local SU = { LIST_W = 250, ROW_H = 22 }

local function buildSpecificUnitPanel(parent)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    local filter = ""
    local list, rows = {}, {}
    local selected            -- key of the unit the editor shows: an NPC ID or a name key
    local selCache            -- its list item, kept while a search hides it from the list
    local rebuild, syncRows, selectKey, refreshEditor

    -- The selected unit's entry, re-read live every time so a profile switch
    -- (which repoints addon.db) can never leave the editor writing to the old table.
    local function sel()
        local s = Data.SpecificUnits()
        local e = s and selected ~= nil and s.units[selected]
        return type(e) == "table" and e or nil
    end

    -- The list item for the selection, for the name and zone the editor shows. A
    -- linear search, but only on a click or a rebuild, never per frame. Falls back
    -- to the last one found, so searching for the next unit doesn't empty the
    -- editor on the one you are still looking at.
    local function selItem()
        if selected == nil then return nil end
        for _, item in ipairs(list) do
            if item.key == selected then selCache = item; return item end
        end
        if selCache and selCache.key == selected then return selCache end
        return nil
    end

    -- ── Toolbar ──────────────────────────────────────────────────────────────
    local masterCB = createCheckbox(shell, "Enable Specific Unit overrides", 320,
        { "Customise specific units: any NPC on the NPC List, or a player or unit added by name. Each can override its bar colour, size, scale, name and opacity.",
          "Off, nothing here applies. Only affects plates this module draws." })
    masterCB:SetPoint("TOPLEFT", 12, -10)
    masterCB.OnChange = function(_, checked)
        local s = Data.SpecificUnits()
        if s then s.enabled = checked and true or false end
        apply()
    end

    local addLbl = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    addLbl:SetPoint("TOPLEFT", masterCB, "BOTTOMLEFT", 0, -14)
    addLbl:SetText("Add by name:")
    UI.tint(addLbl, C.textGrey)

    local addBox = textBox(shell, 150, 20, nil, 60)
    addBox:SetPoint("LEFT", addLbl, "RIGHT", 6, 0)
    setPlaceholder(addBox, "Player or unit name")

    -- Adding switches the unit on and selects it, so the editor is open on it.
    local function addByName(name)
        local key = Data.AddSpecificUnit(name)
        if key == nil then return end
        filter = ""
        selected = key
        rebuild()
        apply()
    end

    local addBtn = flatButton(shell, "Add", 50, 22)
    addBtn:SetPoint("LEFT", addBox, "RIGHT", 6, 0)
    attachTooltip(addBtn, "Add",
        { "For units not on the NPC List, mainly players. Matches the exact name (case ignored), so you can add someone before seeing them.",
          "A name on the NPC List switches that NPC on instead of adding it twice." })
    local function addTyped()
        local text = addBox.box:GetText()
        addBox.box:SetText("")
        addBox.box:ClearFocus()
        addByName(text)
    end
    addBtn:SetScript("OnClick", addTyped)
    addBox.box:SetScript("OnEnterPressed", addTyped)

    local targetBtn = flatButton(shell, "Add target", 90, 22)
    targetBtn:SetPoint("LEFT", addBtn, "RIGHT", 6, 0)
    attachTooltip(targetBtn, "Add target",
        "Adds your target: an NPC by its ID, a player by name.")
    targetBtn:SetScript("OnClick", function()
        if not UnitExists("target") then return end
        local name = UnitName("target")
        local id = not UnitIsPlayer("target") and Data.NpcIDFromGUID(UnitGUID("target")) or nil
        if id then
            -- Onto the NPC List as well when it isn't there yet, so it is listed
            -- the same way as every other NPC.
            local d = npData()
            d.npcs = d.npcs or {}
            if type(d.npcs[id]) ~= "table" then
                d.npcs[id] = { name = name, zone = GetRealZoneText and GetRealZoneText() or "", enabled = false }
            end
            Data.EnableSpecificUnit(id, name)
            filter = ""
            selected = id
            rebuild()
            apply()
        else
            addByName(name)
        end
    end)

    local countText = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    countText:SetPoint("LEFT", targetBtn, "RIGHT", 14, 0)
    UI.tint(countText, C.textDim)

    -- ── Unit list ────────────────────────────────────────────────────────────
    local searchBox = textBox(shell, SU.LIST_W, 20, nil, 60)
    searchBox:SetPoint("TOPLEFT", addLbl, "BOTTOMLEFT", -4, -14)
    setPlaceholder(searchBox, "Search")
    -- Filters as you type, like the NPC List: re-sorting per keystroke is free.
    searchBox.box:SetScript("OnTextChanged", function(self)
        filter = self:GetText() or ""
        rebuild()
    end)

    local listBox = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    listBox:SetPoint("TOPLEFT", searchBox, "BOTTOMLEFT", 0, -6)
    listBox:SetPoint("BOTTOM", shell, "BOTTOM", 0, 8)
    listBox:SetWidth(SU.LIST_W)
    applyBackdrop(listBox, 1, C.panelDeep, C.tabBorder)

    local scroll = CreateFrame("ScrollFrame", nil, listBox)
    scroll:SetPoint("TOPLEFT", 3, -3)
    scroll:SetPoint("BOTTOMRIGHT", -(W.scrollbarWidth + 5), 3)

    local rowW = SU.LIST_W - W.scrollbarWidth - 8
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(rowW, 1)
    scroll:SetScrollChild(content)

    local _, updateTrack = attachScrollTrack(scroll, listBox)

    local emptyText = listBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOP", 0, -24)
    emptyText:SetWidth(SU.LIST_W - 20)
    UI.tint(emptyText, C.textDim)

    local function createRow(i)
        local row = CreateFrame("Button", nil, content)
        row:SetSize(rowW, SU.ROW_H)

        row.stripe = row:CreateTexture(nil, "BACKGROUND")
        row.stripe:SetAllPoints(row)
        row.stripe:SetTexture("Interface\\Buttons\\WHITE8x8")

        -- The "this one is customised" mark: an accent bar down the left edge.
        row.accent = row:CreateTexture(nil, "ARTWORK")
        row.accent:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.accent:SetPoint("TOPLEFT", 0, 0)
        row.accent:SetPoint("BOTTOMLEFT", 0, 0)
        row.accent:SetWidth(3)
        UI.tintTexture(row.accent, C.red)

        -- And the bar colour it is getting, where it has one.
        row.chip = row:CreateTexture(nil, "ARTWORK")
        row.chip:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.chip:SetSize(10, 10)
        row.chip:SetPoint("RIGHT", -28, 0)

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.nameText:SetPoint("LEFT", 9, 0)
        row.nameText:SetPoint("RIGHT", row.chip, "LEFT", -6, 0)
        row.nameText:SetJustifyH("LEFT")
        row.nameText:SetWordWrap(false)

        -- Only on units added by name (or NPCs since dropped from the NPC List):
        -- an NPC List NPC is switched off with the tick, and stays listed.
        row.remove = flatButton(row, "X", 20, 18, "GameFontNormalSmall")
        row.remove:SetPoint("RIGHT", -3, 0)
        UI.tint(row.remove.label, C.red)
        attachTooltip(row.remove, "Remove",
            "Removes this unit and its overrides.")
        row.remove:SetScript("OnClick", function()
            if row.key == nil then return end
            Data.RemoveSpecificUnit(row.key)
            if selected == row.key then selected = nil end
            rebuild()
            apply()
        end)

        row:SetScript("OnClick", function() if row.key ~= nil then selectKey(row.key) end end)
        rows[i] = row
        return row
    end

    local function bindRow(row, item, dataIndex)
        row.key = item.key
        local e  = item.entry
        local on = e and e.enabled and true or false

        if item.key == selected then
            row.stripe:SetVertexColor(0.55, 0.10, 0.14, 0.55)
        else
            row.stripe:SetVertexColor(0.14, 0.15, 0.23, (dataIndex % 2 == 0) and 0.55 or 0.20)
        end
        row.accent:SetShown(on)
        UI.tint(row.nameText, on and C.textWhite or C.textGrey)
        row.nameText:SetText(item.name or tostring(item.key))

        if on and e.useColor and type(e.color) == "table" then
            row.chip:SetVertexColor(e.color[1] or 1, e.color[2] or 1, e.color[3] or 1)
            row.chip:Show()
        else
            row.chip:Hide()
        end
        row.remove:SetShown(not item.npc)
    end

    -- Re-binds the pooled rows to whichever slice of `list` the scroll offset now
    -- lands on. Called on every scroll as well as after a rebuild.
    syncRows = function()
        local offset  = scroll:GetVerticalScroll() or 0
        local first   = math.floor(offset / SU.ROW_H)
        local visible = math.ceil((scroll:GetHeight() or 0) / SU.ROW_H) + 2

        for i = 1, visible do
            local row = rows[i] or createRow(i)
            local dataIndex = first + i
            local item = list[dataIndex]
            if item then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((dataIndex - 1) * SU.ROW_H))
                bindRow(row, item, dataIndex)
                row:Show()
            else
                row.key = nil
                row:Hide()
            end
        end
        for i = visible + 1, #rows do
            rows[i].key = nil
            rows[i]:Hide()
        end
    end

    -- ── Editor ───────────────────────────────────────────────────────────────
    local editorBox = CreateFrame("Frame", nil, shell)
    editorBox:SetPoint("TOPLEFT", searchBox, "TOPRIGHT", 12, 0)
    editorBox:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -8, 8)

    local editorEmpty = editorBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    editorEmpty:SetPoint("TOPLEFT", 6, -4)
    editorEmpty:SetText("Pick a unit from the list.")
    UI.tint(editorEmpty, C.textDim)

    local titleText = editorBox:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleText:SetPoint("TOPLEFT", 6, -2)
    titleText:SetPoint("RIGHT", editorBox, "RIGHT", -6, 0)
    titleText:SetJustifyH("LEFT")
    titleText:SetWordWrap(false)
    UI.tint(titleText, C.red)

    -- Which unit this is: NPC ID and zone, or "matched by name".
    local subText = editorBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    subText:SetPoint("TOPLEFT", titleText, "BOTTOMLEFT", 0, -4)
    UI.tint(subText, C.textDim)

    local enableCB = createCheckbox(editorBox, "Customise this unit's nameplate", 320,
        "Turns on the overrides below. Unticking keeps your settings. Active units are marked and listed first.")
    enableCB:SetPoint("TOPLEFT", subText, "BOTTOMLEFT", 0, -10)
    enableCB.OnChange = function(_, checked)
        if selected == nil then return end
        if checked then
            local item = selItem()
            Data.EnableSpecificUnit(selected, item and item.name)
        else
            local e = sel()
            if e then e.enabled = false end
        end
        rebuild()
        apply()
    end

    local formHolder = CreateFrame("Frame", nil, editorBox)
    formHolder:SetPoint("TOPLEFT", enableCB, "BOTTOMLEFT", -6, -4)
    formHolder:SetPoint("BOTTOMRIGHT", editorBox, "BOTTOMRIGHT", 0, 0)

    local editShell, editInner = makeScrollPanel(formHolder)
    local form = newForm(editInner, 6, 0)

    -- Getter / setter pairs onto one field of the selected entry. The form is only
    -- shown while the entry is switched on, so the fallbacks only stop a stray
    -- refresh from erroring.
    local function field(k, fallback)
        return function()
                   local e = sel()
                   local v = e and e[k]
                   if v == nil then return fallback end
                   return v
               end,
               function(v)
                   local e = sel()
                   if e then e[k] = v end
               end
    end
    -- `after` runs on the next frame: the swatch reads this table and only then
    -- writes into it, so a re-sync straight away would still see the old colour.
    local function colorField(k, after)
        return function()
            local e = sel()
            if not e then return nil end
            if type(e[k]) ~= "table" then e[k] = { 1, 1, 1 } end
            if after then C_Timer.After(0, after) end
            return e[k]
        end
    end

    -- A text field isn't one of the form's kinds, so it's a form row with the
    -- panel's own text box on it, registering its own refresh.
    local renameRow = form:row("Show this name instead")
    local renameBox = textBox(renameRow, 160, 20, function(text)
        local e = sel()
        if not e then return end
        text = text and text:match("^%s*(.-)%s*$") or ""
        e.rename = text ~= "" and text or nil
        apply()
    end, 40)
    renameBox:SetPoint("LEFT", renameRow.lbl, "RIGHT", 6, 0)
    setPlaceholder(renameBox, "Real name")
    attachTooltip(renameBox, "Show this name instead",
        "Shown instead of the unit's name. Leave empty to keep the real name. Overrides an NPC List rename.")
    form.controls[#form.controls + 1] = function()
        local e = sel()
        if not renameBox.box:HasFocus() then renameBox.box:SetText(e and e.rename or "") end
    end

    -- Re-binds the list too, so the colour chip on the selected row follows.
    local function applyAndSync() apply(); syncRows() end

    local getUse, setUse
    form:header("Health bar")
    getUse, setUse = field("useColor", false)
    form:check("Override the health bar colour", getUse, setUse, applyAndSync,
        "Colours the bar this colour instead of reaction, class, NPC List or armor colours. Threat colouring only overrides it when \"Threat colors override custom NPC colors\" is ticked on the Coloring tab.")
    -- Re-binds the list after a pick, so the selected row's colour chip follows.
    form:color("Health bar colour", colorField("color", function() syncRows() end))

    getUse, setUse = field("useWidth", false)
    form:check("Override the bar width", getUse, setUse, nil,
        "Replaces the width from this unit's own tab. The click area doesn't change.")
    local getV, setV = field("width", 180)
    form:stepper("Bar width", 40, 300, getV, setV, "px", 2)

    getUse, setUse = field("useHeight", false)
    form:check("Override the bar height", getUse, setUse, nil,
        "Replaces the height set on this unit's own tab.")
    getV, setV = field("height", 22)
    form:stepper("Bar height", 4, 40, getV, setV, "px")

    form:header("Name")
    getUse, setUse = field("useNameColor", false)
    form:check("Override the name colour", getUse, setUse, nil,
        "Colours the name, ahead of class colour and the font's colour.")
    form:color("Name colour", colorField("nameColor"))

    form:header("Plate")
    getUse, setUse = field("useScale", false)
    form:check("Override the scale", getUse, setUse, nil,
        "Replaces the scale from this unit's own tab. The General tab's scale still applies on top.")
    getV, setV = field("scale", 120)
    form:stepper("Scale", 50, 200, getV, setV, "%", 5)

    getUse, setUse = field("useAlpha", false)
    form:check("Override the opacity", getUse, setUse, nil,
        "Replaces the General tab's opacity for this unit. Target dimming and the not-fighting fade still apply on top.")
    getV, setV = field("alpha", 100)
    form:stepper("Opacity", 0, 100, getV, setV, "%", 5)

    refreshEditor = function()
        local item = selItem()
        local e = sel()
        local on = e and e.enabled and true or false

        editorEmpty:SetShown(item == nil)
        titleText:SetShown(item ~= nil)
        subText:SetShown(item ~= nil)
        enableCB:SetShown(item ~= nil)
        editShell:SetShown(on)
        if not item then return end

        titleText:SetText(item.name or tostring(item.key))
        if type(item.key) == "number" then
            local zone = item.zone and item.zone ~= "" and ("  ·  " .. item.zone) or ""
            subText:SetText("NPC ID " .. item.key .. zone)
        else
            subText:SetText("Matched by name")
        end
        enableCB:SetChecked(on)
        if on then form:refresh() end
    end

    -- Drops focus BEFORE the selection moves, so a half-typed rename commits to
    -- the unit it was typed for rather than the one just picked.
    selectKey = function(key)
        if renameBox.box:HasFocus() then renameBox.box:ClearFocus() end
        selected = key
        syncRows()
        refreshEditor()
    end

    rebuild = function()
        list = Data.SpecificUnitList(filter)
        -- A selection filtered out of view stays selected (see selItem); one whose
        -- unit is gone altogether doesn't.
        if selected ~= nil and not selItem() then selected = nil end

        content:SetHeight(math.max(#list * SU.ROW_H, 1))
        local s = Data.SpecificUnits()
        local d = npData()
        local hasAny = (d.npcs and next(d.npcs) ~= nil) or (s and next(s.units) ~= nil)
        emptyText:SetText(hasAny and "Nothing matches that search."
            or "No units yet. NPCs appear as the NPC List fills up; players can be added by name.")
        emptyText:SetShown(#list == 0)
        local n = Data.SpecificUnitCount()
        countText:SetText(n == 1 and "1 customised" or (n .. " customised"))
        syncRows()
        updateTrack()
        refreshEditor()
    end

    scroll:HookScript("OnVerticalScroll", syncRows)
    scroll:HookScript("OnSizeChanged", function() syncRows(); updateTrack() end)

    shell:HookScript("OnShow", function()
        -- The NPC List's starting set, which this list is built from.
        Data.EnsureSeeded()
        local s = Data.SpecificUnits()
        masterCB:SetChecked(s and s.enabled and true or false)
        rebuild()
        -- Same second pass the NPC List takes: the list's geometry (and so how many
        -- rows fit) isn't final on the frame it's first shown.
        C_Timer.After(0, function() if shell:IsShown() then rebuild() end end)
    end)

    return shell
end

-- ── Aura whitelists ──────────────────────────────────────────────────────────
-- Four of these, one per unit type per row, each a complete editor with its own
-- look settings and whitelist. Two sit side by side under each unit tab, so a
-- column is half the panel wide — and half of a resizable window isn't a fixed
-- number, so everything below is measured off the column's live width.
local AURA_ROW_H = 22

-- Only the spell name flexes; the rest of the columns are as wide as what goes
-- in them, and squeezing those would just overlap the text.
local AURA_ICON_W   = 18
local AURA_MATCH_W  = 54
local AURA_TIMER_W  = 38
local AURA_REMOVE_W = 20
local AURA_NAME_MIN = 60

-- The row of "put this on a special frame" boxes each whitelist entry carries
-- under it. One line of them is shorter than the entry's own row: they are a
-- footnote to it, and reading as one is what keeps a list of ten auras with
-- three frames from reading as a list of forty things.
local BAR_CHECK_H   = 17
local BAR_CHECK_BOX = 14   -- createCheckbox's own square, which it doesn't expose
local BAR_CHECK_GAP = 10

-- A group heading inside a whitelist, and the gap above it that separates one
-- section from the last. The gap is part of the heading's height rather than
-- padding on the row before it, so the list stays a run of items whose heights
-- add up — which is what the virtualised list walks.
local GROUP_ROW_H = 20
local GROUP_GAP   = 6

local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"

-- ── Dragging an aura onto a group ────────────────────────────────────────────
-- One ghost for the whole addon, not one per column: only one drag can be in
-- flight, and it is what makes a drag legible — without something under the
-- cursor, dragging is indistinguishable from a click that did nothing.
--
-- Built on first use. Most sessions never drag anything.
local dragGhost
local function auraDragGhost()
    if dragGhost then return dragGhost end

    local g = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    g:SetSize(200, 22)
    -- Over the settings window, which is DIALOG: a ghost the window covers is
    -- worse than no ghost.
    g:SetFrameStrata("TOOLTIP")
    applyBackdrop(g, 1, C.panelDark, C.red)
    g:Hide()

    g.icon = g:CreateTexture(nil, "ARTWORK")
    g.icon:SetSize(16, 16)
    g.icon:SetPoint("LEFT", 4, 0)
    g.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    g.text = g:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    g.text:SetPoint("LEFT", g.icon, "RIGHT", 5, 0)
    g.text:SetPoint("RIGHT", -6, 0)
    g.text:SetJustifyH("LEFT")
    g.text:SetWordWrap(false)
    UI.tint(g.text, C.textWhite)

    -- Follows the cursor here rather than in the column that owns the drag, so
    -- the column has one job: say what a drop would mean. `tick` is set while a
    -- drag is in flight and is what hit-tests and finishes it.
    g:SetScript("OnUpdate", function(self)
        local scale = UIParent:GetEffectiveScale()
        local x, y = GetCursorPosition()
        self:ClearAllPoints()
        -- Below and right of the cursor, so the pointer stays on the row it is
        -- over rather than on the thing it is carrying.
        self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale + 14, y / scale - 4)
        if self.tick then self.tick() end
    end)

    dragGhost = g
    return g
end

-- Short forms of the growth labels. The full ones spell out what each does,
-- which is right on a full-width row and impossible in a half-column dropdown.
local AURA_GROWTH_OPTIONS = {}
for _, e in ipairs(Data.AURA_GROWTHS) do
    AURA_GROWTH_OPTIONS[#AURA_GROWTH_OPTIONS + 1] = { value = e.value, label = e.short or e.label }
end

local function auraRoot()
    local t = npData()
    t.auras = t.auras or {}
    t.auras.units = t.auras.units or {}
    return t.auras
end

local function auraUnit(unitKey)
    local a = auraRoot()
    a.units[unitKey] = a.units[unitKey] or {}
    return a.units[unitKey]
end

local function auraOpts(unitKey, which)
    local u = auraUnit(unitKey)
    u[which] = u[which] or {}
    u[which].list = u[which].list or {}
    return u[which]
end

-- Where each column starts for a given usable width. Right-hand columns are
-- placed from the right edge inwards, so the flexible name column absorbs every
-- pixel the window gains or loses.
local function auraLayout(w)
    local c = {}
    c.enable = 4
    c.icon   = c.enable + 20
    c.name   = c.icon + AURA_ICON_W + 6
    c.remove = w - AURA_REMOVE_W - 4
    c.timer  = c.remove - AURA_TIMER_W - 10
    c.match  = c.timer - AURA_MATCH_W - 8
    c.nameW  = math.max(AURA_NAME_MIN, c.match - c.name - 8)
    c.width  = w
    return c
end

-- Every column built so far, so the engine's "an entry just learned an ID"
-- callback can reach all of them. Columns are never destroyed, so this only ever
-- grows to four.
local auraColumns = {}

if addon.Nameplates then
    addon.Nameplates.onAuraLearned = function()
        for _, notify in ipairs(auraColumns) do notify() end
    end
end

-- A column's heading and the refresh closures its controls register, so one
-- Refresh() re-syncs the lot. Shared by both pages rather than written twice,
-- which is what keeps the Buffs and Debuffs columns from drifting apart.
local function newAuraColumn(parent, label)
    local col = { shell = CreateFrame("Frame", nil, parent), refresh = {} }

    local head = col.shell:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    head:SetPoint("TOPLEFT", 2, -2)
    head:SetText(label)
    UI.tint(head, C.red)
    col.head = head

    return col
end

-- ── Number grid ──────────────────────────────────────────────────────────────
-- Two steppers to a line at fixed x positions rather than packed left to right:
-- the labels are different lengths, so packing would land the second stepper
-- somewhere different on every line.
--
-- Shared by the appearance columns and the special frame editor, which lay out
-- the same run of numbers in the same half-width space — and, being the same
-- settings, would be a bug if they ever stopped looking alike.
local STEP_COL2 = 134
local STEP_LBL  = 42

local function numberGrid(shell, refresh)
    local g = {}

    function g.line(above, gap)
        local line = CreateFrame("Frame", nil, shell)
        line:SetHeight(22)
        line:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, -(gap or 5))
        line:SetPoint("RIGHT", shell, "RIGHT", 0, 0)
        return line
    end

    function g.label(line, x, text)
        local fs = line:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("LEFT", x, 0)
        fs:SetWidth(STEP_LBL); fs:SetJustifyH("LEFT")
        fs:SetText(text)
        UI.tint(fs, C.textGrey)
        return fs
    end

    function g.stepper(line, x, text, min, max, get, set)
        local fs = g.label(line, x, text)
        local st = buildStepper(line, {
            min = min, max = max, step = 1, valueWidth = 32, gap = 4,
            get = function() return tonumber(get()) or min end,
            set = function(v) set(v); apply() end,
        })
        st:SetPoint("LEFT", fs, "RIGHT", 2, 0)
        refresh[#refresh + 1] = st.Refresh
        return st
    end

    return g
end

-- ── Appearance column ────────────────────────────────────────────────────────
-- What the row looks like and where it sits. Nothing here decides what shows up
-- — that's the tracking page — which is why they're separate pages: this is a
-- wall of numbers you set once, that one is a list you come back to.
local function buildAuraLookColumn(parent, unitKey, which, label)
    local col     = newAuraColumn(parent, label)
    local shell   = col.shell
    local refresh = col.refresh

    local function o() return auraOpts(unitKey, which) end

    -- ── Toggles ──────────────────────────────────────────────────────────────
    local function toggle(text, width, get, set, desc)
        local cb = createCheckbox(shell, text, width, desc)
        cb.OnChange = function(_, checked) set(checked); apply() end
        refresh[#refresh + 1] = function() cb:SetChecked(get() and true or false) end
        return cb
    end

    local showCB = toggle("Show these above the health bar", 210,
        function() return o().enabled ~= false end,
        function(v) o().enabled = v end)
    showCB:SetPoint("TOPLEFT", col.head, "BOTTOMLEFT", 0, -6)

    -- Clipped labels rather than full sentences: three switches on one line beats
    -- three lines of prose in a half-width column.
    local mineCB = toggle("Only mine", 86,
        function() return o().onlyMine end,
        function(v) o().onlyMine = v end)
    mineCB:SetPoint("TOPLEFT", showCB, "BOTTOMLEFT", 0, -2)

    local timerCB = toggle("Timer", 64,
        function() return o().showTimer ~= false end,
        function(v) o().showTimer = v end)
    timerCB:SetPoint("LEFT", mineCB, "RIGHT", 4, 0)

    local stackCB = toggle("Stacks", 70,
        function() return o().showStacks ~= false end,
        function(v) o().showStacks = v end)
    stackCB:SetPoint("LEFT", timerCB, "RIGHT", 4, 0)

    -- A line of its own rather than squeezed onto the row above: the three there
    -- already run the column's width, and this is a longer label than any of them.
    local reverseCB = toggle("Reverse swipe", 210,
        function() return o().reverseSwipe end,
        function(v) o().reverseSwipe = v end, {
        "Flips the cooldown swipe: the icon starts clear and darkens as time runs out.",
        "Only the swipe changes; timer and stack text count the same way.",
    })
    reverseCB:SetPoint("TOPLEFT", mineCB, "BOTTOMLEFT", 0, -2)

    -- ── Numbers ──────────────────────────────────────────────────────────────
    local grid = numberGrid(shell, refresh)
    local newLine, addLabel, addStepper = grid.line, grid.label, grid.stepper

    local sizeLine = newLine(reverseCB, 8)
    addStepper(sizeLine, 0, "Size", 4, 64,
        function() return o().size end, function(v) o().size = v end)
    addStepper(sizeLine, STEP_COL2, "Gap", 0, 30,
        function() return o().spacing end, function(v) o().spacing = v end)

    local maxLine = newLine(sizeLine)
    addStepper(maxLine, 0, "Max", 1, 20,
        function() return o().max end, function(v) o().max = v end)
    addStepper(maxLine, STEP_COL2, "Text", 6, 24,
        function() return o().timerSize end, function(v) o().timerSize = v end)

    local nudgeLine = newLine(maxLine)
    addStepper(nudgeLine, 0, "Nudge X", -400, 400,
        function() return o().x end, function(v) o().x = v end)
    addStepper(nudgeLine, STEP_COL2, "Nudge Y", -400, 400,
        function() return o().y end, function(v) o().y = v end)

    local borderLine = newLine(nudgeLine)
    addStepper(borderLine, 0, "Border", 0, 4,
        function() return o().borderSize end, function(v) o().borderSize = v end)
    local swatchLbl = addLabel(borderLine, STEP_COL2, "Color")
    local borderSwatch = colorSwatch(borderLine,
        function()
            local c = o().borderColor or {}
            return c[1] or 0, c[2] or 0, c[3] or 0
        end,
        function(r, g, b)
            local t = o()
            t.borderColor = t.borderColor or {}
            t.borderColor[1], t.borderColor[2], t.borderColor[3] = r, g, b
        end,
        apply, 18)
    borderSwatch:SetPoint("LEFT", swatchLbl, "RIGHT", 2, 0)
    refresh[#refresh + 1] = borderSwatch.Refresh

    -- ── Magic border ─────────────────────────────────────────────────────────
    -- Buffs only. A buff that is Magic is the one thing on a hostile plate that
    -- is a decision — it means purgeable — and repainting its border is how you
    -- pick it out of a queue of identical squares without adding a second row.
    -- A debuff's own school is somebody else's problem, on somebody else's frame,
    -- so the debuffs column doesn't carry this at all.
    local lastLine = borderLine
    if which == "buffs" then
        local magicLine = newLine(borderLine)
        local magicCB = createCheckbox(magicLine, "Magic border", 120)
        magicCB:SetPoint("LEFT", 0, 0)
        magicCB.OnChange = function(_, checked) o().magicBorder = checked; apply() end
        refresh[#refresh + 1] = function()
            magicCB:SetChecked(o().magicBorder and true or false)
        end
        attachTooltip(magicCB, "Magic border", {
            "Marks purgeable buffs with the border colour and thickness beside this.",
            "Works even on rows with no border.",
            "Uses the game's spell school info for your target, mouseover and group; elsewhere (e.g. enemy players' buffs) the addon's own 1.12 spell table.",
            "Spells unknown to both draw with the plain border.",
        })

        local magicLbl = addLabel(magicLine, STEP_COL2, "Color")
        local magicSwatch = colorSwatch(magicLine,
            function()
                local c = o().magicBorderColor or {}
                return c[1] or 0.25, c[2] or 0.45, c[3] or 1
            end,
            function(r, g, b)
                local t = o()
                t.magicBorderColor = t.magicBorderColor or {}
                t.magicBorderColor[1], t.magicBorderColor[2], t.magicBorderColor[3] = r, g, b
            end,
            apply, 18)
        magicSwatch:SetPoint("LEFT", magicLbl, "RIGHT", 2, 0)
        refresh[#refresh + 1] = magicSwatch.Refresh

        -- A line of its own rather than squeezed in beside the swatch: a labelled
        -- stepper runs to STEP_COL2 on its own, which is exactly where the color
        -- above it starts.
        --
        -- Thicker than the row's border by default, and separate from it, because
        -- this is a mark meant to be caught in peripheral vision mid-fight and the
        -- same weight in another color is not one. 0 is allowed and means no mark,
        -- which is why the floor is not 1.
        local magicSizeLine = newLine(magicLine)
        addStepper(magicSizeLine, 0, "Thick", 0, 6,
            function() return o().magicBorderSize or 2 end,
            function(v) o().magicBorderSize = v end)

        lastLine = magicSizeLine
    end

    local growLine = newLine(lastLine)
    addLabel(growLine, 0, "Grow")
    local growDD = createDropdown(growLine, 150, AURA_GROWTH_OPTIONS,
        function() return Data.AuraGrowth(o().growth) end,
        function(v) o().growth = v end, apply)
    growDD:SetPoint("LEFT", growLine, "LEFT", STEP_LBL + 2, 0)
    refresh[#refresh + 1] = growDD.Refresh

    shell.Refresh = function()
        for _, fn in ipairs(refresh) do fn() end
    end
    return shell
end

-- ── Special buff frames ──────────────────────────────────────────────────────
-- Extra strips of icons off the side of the plate, each holding whichever
-- whitelist entries have been ticked onto it over on the tracking page. This is
-- where the frames themselves are made and placed; what goes ON them is decided
-- next to the auras, because that is where you are when you decide it.
--
-- Same two-column split as the other pages, but the halves are a list and an
-- editor rather than buffs and debuffs: there are at most five frames and they
-- carry a screenful of settings each, so a column apiece is the shape that fits.
local SPECIAL_ANCHOR_OPTIONS = {}
for _, e in ipairs(Data.SPECIAL_ANCHORS) do
    SPECIAL_ANCHOR_OPTIONS[#SPECIAL_ANCHOR_OPTIONS + 1] = { value = e.value, label = e.short or e.label }
end

local SPECIAL_GROWTH_OPTIONS = {}
for _, e in ipairs(Data.SPECIAL_GROWTHS) do
    SPECIAL_GROWTH_OPTIONS[#SPECIAL_GROWTH_OPTIONS + 1] = { value = e.value, label = e.short or e.label }
end

local SPECIAL_ROW_H = 22

local SPECIAL_INTRO = {
    "A separate icon strip on whichever side you choose. Move whitelisted auras onto it with the tick boxes under each aura on Aura Tracking.",
    "Use it for the auras a pull is really about, shown larger and apart from the row above the bar.",
    "An aura moved onto a frame shows there instead of above the health bar.",
}

-- The list half. Rows are built once for the whole cap and bound on refresh:
-- five is few enough that a scrolling, recycling list would be more machinery
-- than the thing it lists.
local function buildSpecialList(shell, unitKey, opts)
    local col  = newAuraColumn(shell, "Frames")
    local list = col.shell
    local rows = {}

    local info = list:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    info:SetPoint("TOPLEFT", col.head, "BOTTOMLEFT", 2, -6)
    info:SetPoint("RIGHT", list, "RIGHT", -2, 0)
    info:SetJustifyH("LEFT")
    info:SetWordWrap(false)

    UI.infoIcon(col.head, SPECIAL_INTRO)

    -- Same toolbar as the whitelist's, and for the same reason: the count above
    -- doubles as the line a rejected add explains itself on.
    local toolRow = CreateFrame("Frame", nil, list)
    toolRow:SetHeight(20)
    toolRow:SetPoint("TOPLEFT", info, "BOTTOMLEFT", -2, -4)
    toolRow:SetPoint("RIGHT", list, "RIGHT", 0, 0)

    local addBtn = flatButton(toolRow, "Add", 42, 20, "GameFontNormalSmall")
    addBtn:SetPoint("RIGHT", 0, 0)

    local addBox = textBox(toolRow, 100, 20, nil, Data.SPECIAL_NAME_MAX)
    addBox:SetPoint("LEFT", 0, 0)
    addBox:SetPoint("RIGHT", addBtn, "LEFT", -4, 0)
    setPlaceholder(addBox, "name")

    local function doAdd()
        local bar, err = Data.AddSpecialBar(unitKey, addBox.box:GetText())
        if not bar then
            info:SetText(err or "")
            UI.tint(info, C.red)
            return
        end
        addBox.box:SetText("")
        addBox.box:ClearFocus()
        -- Straight onto the new one: you made it to set it up.
        opts.select(bar.id)
        apply()
    end
    addBtn:SetScript("OnClick", doAdd)
    addBox.box:SetScript("OnEnterPressed", doAdd)

    local listBox = CreateFrame("Frame", nil, list, "BackdropTemplate")
    listBox:SetPoint("TOPLEFT", toolRow, "BOTTOMLEFT", 0, -8)
    listBox:SetPoint("RIGHT", list, "RIGHT", 0, 0)
    listBox:SetHeight(Data.SPECIAL_BAR_CAP * SPECIAL_ROW_H + 6)
    applyBackdrop(listBox, 1, C.panelDeep, C.tabBorder)

    local function createRow(index)
        local row = CreateFrame("Button", nil, listBox)
        row:SetHeight(SPECIAL_ROW_H)
        row:SetPoint("TOPLEFT", listBox, "TOPLEFT", 3, -3 - (index - 1) * SPECIAL_ROW_H)
        row:SetPoint("RIGHT", listBox, "RIGHT", -3, 0)
        row:Hide()

        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints(row)
        stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.stripe = stripe

        -- Switches the frame off without taking it apart: the entries ticked onto
        -- it stay where they are and simply stop being drawn, so a frame you keep
        -- for one fight can be parked rather than rebuilt.
        row.enable = createCheckbox(row, "", 16,
            "Draws this frame. Unticked, its auras show nowhere.")
        row.enable:SetPoint("LEFT", 4, 0)
        row.enable.OnChange = function(_, checked)
            local bar = Data.SpecialBar(unitKey, row.id)
            if not bar then return end
            bar.enabled = checked
            apply()
        end

        row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.name:SetPoint("LEFT", 26, 0)
        row.name:SetJustifyH("LEFT")
        row.name:SetWordWrap(false)

        row.count = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.count:SetJustifyH("RIGHT")
        UI.tint(row.count, C.textDim)

        row.remove = flatButton(row, "X", AURA_REMOVE_W, 16, "GameFontNormalSmall")
        row.remove:SetPoint("RIGHT", -4, 0)
        UI.tint(row.remove.label, C.red)
        row.remove:SetScript("OnClick", function()
            if not row.id then return end
            Data.RemoveSpecialBar(unitKey, row.id)
            -- Falls onto whatever is left rather than onto nothing: deleting the
            -- third of three frames is not a decision to stop editing.
            local first = Data.SpecialBars(unitKey)[1]
            opts.select(first and first.id or nil)
            apply()
        end)

        -- The count sits between the two, and the name truncates against it: a
        -- long name is still recognisable clipped, and "how many are on it" is
        -- one word that has to be readable in full.
        row.count:SetPoint("RIGHT", row.remove, "LEFT", -6, 0)
        row.name:SetPoint("RIGHT", row.count, "LEFT", -6, 0)

        row:SetScript("OnClick", function() opts.select(row.id) end)

        rows[index] = row
        return row
    end

    -- One line, and only because this page cannot answer the question it raises:
    -- everything here makes a frame and places it, and nothing here puts anything
    -- ON one. Without a pointer, a frame reading "empty" has no next step.
    local hint = list:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hint:SetPoint("TOPLEFT", listBox, "BOTTOMLEFT", 2, -10)
    hint:SetPoint("RIGHT", list, "RIGHT", -2, 0)
    hint:SetJustifyH("LEFT")
    hint:SetText("Move auras onto a frame from the Aura Tracking page: each entry has a box per frame.")
    UI.tint(hint, C.textDim)

    -- How many whitelist entries a frame is holding, across both lists. The one
    -- number that says whether a frame is doing anything, and the reason a frame
    -- drawing nothing on your plates is easy to explain.
    local function boundCount(id)
        local n = 0
        for _, which in ipairs({ "buffs", "debuffs" }) do
            for _, entry in pairs(Data.AuraList(unitKey, which) or {}) do
                if entry.bar == id and entry.enabled ~= false then n = n + 1 end
            end
        end
        return n
    end

    list.Refresh = function()
        local bars = Data.SpecialBars(unitKey)
        for i = 1, Data.SPECIAL_BAR_CAP do
            local bar = bars[i]
            local row = rows[i] or createRow(i)
            if bar then
                row.id = bar.id
                row.enable:SetChecked(bar.enabled ~= false)
                row.name:SetText(bar.name or "")
                UI.tint(row.name, bar.enabled == false and C.textDim or C.textWhite)

                local n = boundCount(bar.id)
                row.count:SetText(n > 0 and tostring(n) or "empty")
                -- The selected row is the one the editor beside this is editing,
                -- so it is lit rather than merely striped.
                local on = (bar.id == opts.selected())
                row.stripe:SetVertexColor(0.14, 0.15, 0.23, on and 0.85 or ((i % 2 == 0) and 0.5 or 0.18))
                row:Show()
            else
                row.id = nil
                row:Hide()
            end
        end

        info:SetText(#bars .. " of " .. Data.SPECIAL_BAR_CAP)
        UI.tint(info, C.textDim)
        addBox:SetShown(#bars < Data.SPECIAL_BAR_CAP)
        addBtn:SetShown(#bars < Data.SPECIAL_BAR_CAP)
    end

    return list
end

-- The editor half: everything about the frame the list has selected. Same run of
-- numbers as an appearance column, plus the two settings only a frame with a side
-- of its own needs — where it hangs, and which way it runs from there.
local function buildSpecialEditor(shell, unitKey, opts)
    local col     = newAuraColumn(shell, "Frame settings")
    local editor  = col.shell
    local refresh = {}

    -- Stands in for "nothing selected" so every accessor below can be written as
    -- though there always is one. Written to only while the controls are hidden,
    -- and thrown away unread.
    local ORPHAN = { borderColor = {} }
    local function b() return Data.SpecialBar(unitKey, opts.selected()) or ORPHAN end

    local empty = editor:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    empty:SetPoint("TOPLEFT", col.head, "BOTTOMLEFT", 2, -8)
    empty:SetPoint("RIGHT", editor, "RIGHT", -2, 0)
    empty:SetJustifyH("LEFT")
    empty:SetText("Pick a frame on the left, or add one.")
    UI.tint(empty, C.textDim)

    -- Everything that only means something with a frame selected, hidden as one
    -- rather than a dozen times over.
    local body = CreateFrame("Frame", nil, editor)
    body:SetPoint("TOPLEFT", col.head, "BOTTOMLEFT", 0, -4)
    body:SetPoint("BOTTOMRIGHT", editor, "BOTTOMRIGHT", 0, 0)

    local nameLbl = body:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    nameLbl:SetPoint("TOPLEFT", 2, -4)
    nameLbl:SetText("Name")
    UI.tint(nameLbl, C.textGrey)

    -- The name is what labels this frame's checkbox on every whitelist row, so
    -- it is worth keeping short and worth keeping meaningful.
    --
    -- Committed against the frame the box was FILLED for rather than whatever is
    -- selected when it commits: dropping focus is what commits an edit, and
    -- switching frames is one of the things that drops it — so those two are the
    -- same moment, and reading the selection here would write the name you typed
    -- for one frame onto the next one.
    -- Declared before it is built, because the commit handler below is part of
    -- the call that builds it: written as `local nameBox = textBox(...)` the
    -- closure captures the global, and the first rename indexes nil.
    local nameBox
    nameBox = textBox(body, 150, 20, function(text)
        local id = nameBox.editingID
        if not id then return end
        -- Put back to what was actually stored: blank, over-long and already-taken
        -- names are all refused, and a box still showing a refused name reads as
        -- though it took.
        nameBox.box:SetText(Data.RenameSpecialBar(unitKey, id, text) or "")
        opts.renamed()
        apply()
    end, Data.SPECIAL_NAME_MAX)
    nameBox:SetPoint("LEFT", nameLbl, "RIGHT", 8, 0)

    local function toggle(text, width, get, set, desc)
        local cb = createCheckbox(body, text, width, desc)
        cb.OnChange = function(_, checked) set(checked); apply() end
        refresh[#refresh + 1] = function() cb:SetChecked(get() and true or false) end
        return cb
    end

    local mineCB = toggle("Only mine", 86,
        function() return b().onlyMine end,
        function(v) b().onlyMine = v end,
        "Only auras you applied yourself.")
    mineCB:SetPoint("TOPLEFT", nameLbl, "BOTTOMLEFT", 0, -8)

    local timerCB = toggle("Timer", 64,
        function() return b().showTimer ~= false end,
        function(v) b().showTimer = v end)
    timerCB:SetPoint("LEFT", mineCB, "RIGHT", 4, 0)

    local stackCB = toggle("Stacks", 70,
        function() return b().showStacks ~= false end,
        function(v) b().showStacks = v end)
    stackCB:SetPoint("LEFT", timerCB, "RIGHT", 4, 0)

    local grid = numberGrid(body, refresh)

    -- Placement first, since it's the pair that makes this a special frame
    -- rather than a third row above the bar.
    local anchorLine = grid.line(mineCB, 8)
    grid.label(anchorLine, 0, "Side")
    local anchorDD = createDropdown(anchorLine, 150, SPECIAL_ANCHOR_OPTIONS,
        function() return Data.SpecialAnchor(b().anchor) end,
        function(v) b().anchor = v end, apply, "Side",
        "The point on the health bar the frame hangs from. Corners stay clear of the aura rows and cast bar.")
    anchorDD:SetPoint("LEFT", anchorLine, "LEFT", STEP_LBL + 2, 0)
    refresh[#refresh + 1] = anchorDD.Refresh

    local growLine = grid.line(anchorLine)
    grid.label(growLine, 0, "Grow")
    local growDD = createDropdown(growLine, 150, SPECIAL_GROWTH_OPTIONS,
        function() return Data.SpecialGrowth(b().growth) end,
        function(v) b().growth = v end, apply, "Grow",
        "Which way icons run from that point: a row or a column. Frames off the left or right usually fit best as a column.")
    growDD:SetPoint("LEFT", growLine, "LEFT", STEP_LBL + 2, 0)
    refresh[#refresh + 1] = growDD.Refresh

    local sizeLine = grid.line(growLine)
    grid.stepper(sizeLine, 0, "Size", 4, 80,
        function() return b().size end, function(v) b().size = v end)
    grid.stepper(sizeLine, STEP_COL2, "Gap", 0, 30,
        function() return b().spacing end, function(v) b().spacing = v end)

    local maxLine = grid.line(sizeLine)
    grid.stepper(maxLine, 0, "Max", 1, 20,
        function() return b().max end, function(v) b().max = v end)
    grid.stepper(maxLine, STEP_COL2, "Text", 6, 24,
        function() return b().timerSize end, function(v) b().timerSize = v end)

    local nudgeLine = grid.line(maxLine)
    grid.stepper(nudgeLine, 0, "Nudge X", -400, 400,
        function() return b().x end, function(v) b().x = v end)
    grid.stepper(nudgeLine, STEP_COL2, "Nudge Y", -400, 400,
        function() return b().y end, function(v) b().y = v end)

    local borderLine = grid.line(nudgeLine)
    grid.stepper(borderLine, 0, "Border", 0, 4,
        function() return b().borderSize end, function(v) b().borderSize = v end)
    local swatchLbl = grid.label(borderLine, STEP_COL2, "Color")
    local borderSwatch = colorSwatch(borderLine,
        function()
            local c = b().borderColor or {}
            return c[1] or 0, c[2] or 0, c[3] or 0
        end,
        function(r, g, b2)
            local t = b()
            t.borderColor = t.borderColor or {}
            t.borderColor[1], t.borderColor[2], t.borderColor[3] = r, g, b2
        end,
        apply, 18)
    borderSwatch:SetPoint("LEFT", swatchLbl, "RIGHT", 2, 0)
    refresh[#refresh + 1] = borderSwatch.Refresh

    -- A commit re-enters this through opts.renamed(), and the pass already
    -- running is about to sync everything anyway.
    local syncing = false

    editor.Refresh = function()
        if syncing then return end
        syncing = true

        -- First, so a half-typed name lands on the frame it was typed for while
        -- editingID still names it — see the box itself.
        nameBox.box:ClearFocus()

        local bar = Data.SpecialBar(unitKey, opts.selected())
        col.head:SetText(bar and (bar.name or "Frame settings") or "Frame settings")
        empty:SetShown(not bar)
        body:SetShown(bar and true or false)

        nameBox.editingID = bar and bar.id or nil
        nameBox.box:SetText(bar and (bar.name or "") or "")
        for _, fn in ipairs(refresh) do fn() end

        syncing = false
    end

    return editor
end

local function buildSpecialPage(parent, def)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    -- Which frame the editor is showing. Per unit type, since the two tabs have
    -- their own frames — a remembered id from the other one names nothing here.
    local selected

    local listCol, editorCol
    local function refreshBoth()
        if listCol then listCol.Refresh() end
        if editorCol then editorCol.Refresh() end
    end

    local opts = {
        selected = function() return selected end,
        select = function(id)
            selected = id
            refreshBoth()
        end,
        -- A rename changes the list's labels and this page's heading, but nothing
        -- about what is selected.
        renamed = refreshBoth,
    }

    listCol   = buildSpecialList(shell, def.key, opts)
    editorCol = buildSpecialEditor(shell, def.key, opts)

    listCol:SetPoint("TOPLEFT", shell, "TOPLEFT", 10, -8)
    listCol:SetPoint("BOTTOMRIGHT", shell, "BOTTOM", -7, 8)
    editorCol:SetPoint("TOPLEFT", listCol, "TOPRIGHT", 14, 0)
    editorCol:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -10, 8)

    local divider = shell:CreateTexture(nil, "ARTWORK")
    divider:SetTexture("Interface\\Buttons\\WHITE8x8")
    UI.tintTexture(divider, C.tabBorder)
    divider:SetPoint("TOPLEFT", listCol, "TOPRIGHT", 6, 0)
    divider:SetPoint("BOTTOMRIGHT", listCol, "BOTTOMRIGHT", 7, 0)

    shell:HookScript("OnShow", function()
        -- Falls onto the first frame rather than nothing: there is one to start
        -- with, and a page that opens on an empty editor looks broken.
        if not Data.SpecialBar(def.key, selected) then
            local first = Data.SpecialBars(def.key)[1]
            selected = first and first.id or nil
        end
        refreshBoth()
    end)

    return shell
end

-- ── Tracking column ──────────────────────────────────────────────────────────
-- The whitelist itself: what to add, what is on it, and what each entry matches.
-- With the look settings on their own page this gets the whole column height
-- below its two-line toolbar, which is the difference between a list you can
-- read and one you scroll three rows at a time.
local function buildAuraTrackColumn(parent, unitKey, which, label)
    local col     = newAuraColumn(parent, label)
    local shell   = col.shell

    local filter  = ""
    local list    = {}
    local rows    = {}
    -- The group headings, pooled separately from the aura rows: the two are
    -- different shapes, and one pool of rows that could be either would be a row
    -- carrying both sets of widgets with half of them hidden.
    local heads   = {}
    local cols    = auraLayout(280)
    -- Forward-declared: the toolbar is built before the list it acts on, so its
    -- buttons close over these names before there is anything to bind them to.
    local rebuild, syncRows, scrollToGroup
    -- The group whose name box should take focus on the next bind — set when one
    -- is made, since which row it lands on isn't known until the list is rebuilt.
    local focusGroup

    -- ── Special frame checkboxes ─────────────────────────────────────────────
    -- One box per special buff frame, under each entry: tick it and that aura is
    -- drawn on that frame instead of in this row. One at a time, so ticking a
    -- second box moves the aura rather than copying it — an aura is somewhere,
    -- and "instead" is what the frames are for.
    --
    -- The boxes are laid out once per rebuild rather than once per row: every row
    -- carries the same set, so the positions are worked out on a plan the rows
    -- then apply. That plan is also what makes the list's fixed row height still
    -- true — every row is the same amount taller, so the virtualised list can go
    -- on multiplying an index by a constant.
    local barPlan = {}
    local rowH    = AURA_ROW_H
    -- Bumped whenever the plan changes, so a recycled row knows to re-anchor its
    -- boxes rather than trusting the ones it was left with.
    local planStamp = 0

    -- Names are the user's, so their width is measured rather than guessed.
    local ruler = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ruler:Hide()

    -- Filled in place and compared as it goes, so a rebuild that finds the frames
    -- exactly as it left them doesn't bump the stamp — and the rows on screen
    -- don't re-anchor a set of boxes that hasn't moved. Every rebuild comes
    -- through here (see the call site for why), so this is the common case.
    local function planBarChecks()
        local bars = Data.SpecialBars(unitKey)
        -- Indented to the spell name, not to the row's edge: the boxes belong to
        -- the aura above them, and lining them up under its name says so.
        local left    = cols.name
        local avail   = math.max(80, cols.width - left - 4)
        local changed = false

        local n, x, line = 0, 0, 0
        for _, bar in ipairs(bars) do
            local name = bar.name or ""
            ruler:SetText(name)
            local w = BAR_CHECK_BOX + 6 + math.ceil(ruler:GetStringWidth() or 0) + 2
            -- Wrapped rather than clipped: five frames with names of any length
            -- won't fit on one line of a half-width column, and a box whose label
            -- is cut off names nothing.
            if x > 0 and x + w > avail then
                line = line + 1
                x = 0
            end

            n = n + 1
            local p = barPlan[n]
            if not p then
                p = {}
                barPlan[n] = p
            end
            if p.id ~= bar.id or p.name ~= name or p.x ~= left + x
               or p.line ~= line or p.w ~= w then
                p.id, p.name, p.x, p.line, p.w = bar.id, name, left + x, line, w
                changed = true
            end

            x = x + w + BAR_CHECK_GAP
        end

        for i = #barPlan, n + 1, -1 do
            barPlan[i] = nil
            changed = true
        end

        rowH = AURA_ROW_H + ((n > 0) and (line + 1) or 0) * BAR_CHECK_H
        if changed then planStamp = planStamp + 1 end
    end

    -- ── Whitelist toolbar ────────────────────────────────────────────────────
    -- The count on its own line above the boxes is what leaves room for search and
    -- add to share the row below: search on the left because it acts on the list
    -- underneath, add on the right because it puts things there.
    --
    -- One line doing two jobs: a failed add has something to say and the column has
    -- no spare row, so the message takes over the count until the next rebuild.
    local info = shell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    info:SetPoint("TOPLEFT", col.head, "BOTTOMLEFT", 2, -6)
    info:SetPoint("RIGHT", shell, "RIGHT", -2, 0)
    info:SetJustifyH("LEFT")
    -- Truncate rather than wrap: a second line would push the boxes below it
    -- down onto the table header.
    info:SetWordWrap(false)

    local toolRow = CreateFrame("Frame", nil, shell)
    toolRow:SetHeight(20)
    toolRow:SetPoint("TOPLEFT", info, "BOTTOMLEFT", -2, -4)
    toolRow:SetPoint("RIGHT", shell, "RIGHT", 0, 0)

    local searchBox = textBox(toolRow, 112, 20, nil, 40)
    searchBox:SetPoint("LEFT", 0, 0)
    setPlaceholder(searchBox, "search")
    searchBox.box:SetScript("OnTextChanged", function(self)
        filter = self:GetText() or ""
        rebuild()
    end)

    -- Makes an empty heading and opens its name for typing, the way a new folder
    -- works everywhere else. Deliberately NOT fed from the box beside it: that box
    -- is where spells go, and a button next to it that sometimes takes what is in
    -- it and sometimes doesn't is worse than one that never does.
    local groupBtn = flatButton(toolRow, "Group", 50, 20, "GameFontNormalSmall")
    groupBtn:SetPoint("RIGHT", 0, 0)
    attachTooltip(groupBtn, "New group", {
        "A heading to drag auras under, like \"Stuns\" or \"CC\".",
        "Headings only organise the list; they don't change what is drawn.",
        "Except the box on a heading, which keeps only one aura for the whole group (the longest or shortest remaining).",
        "Drag an aura onto a heading to add it, or onto Ungrouped to take it out.",
    })

    local addBtn = flatButton(toolRow, "Add", 42, 20, "GameFontNormalSmall")
    addBtn:SetPoint("RIGHT", groupBtn, "LEFT", -4, 0)

    -- The flexible one of the three, so the width a wider window gives the
    -- column lands here: a spell name is longer than the search term that finds
    -- it, and this is the box that has to hold a whole one.
    local addBox = textBox(toolRow, 100, 20, nil, 60)
    addBox:SetPoint("LEFT", searchBox, "RIGHT", 8, 0)
    addBox:SetPoint("RIGHT", addBtn, "LEFT", -4, 0)
    setPlaceholder(addBox, "name or ID")
    addBox.box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)

    local function doAdd()
        local text = addBox.box:GetText()
        local entry, err = Data.AddAura(unitKey, which, text)
        if not entry then
            info:SetText(err or "")
            UI.tint(info, C.red)
            return
        end
        addBox.box:SetText("")
        addBox.box:ClearFocus()
        rebuild()
        apply()
    end
    addBtn:SetScript("OnClick", doAdd)
    -- Enter in the box does the same thing: typing a spell ID and reaching for
    -- the mouse is the slower way round when you're adding several.
    addBox.box:SetScript("OnEnterPressed", doAdd)

    groupBtn:SetScript("OnClick", function()
        local group, err = Data.AddAuraGroup(unitKey, which)
        if not group then
            info:SetText(err or "")
            UI.tint(info, C.red)
            return
        end
        -- A search would hide the new one the moment it appeared: it holds
        -- nothing, and an empty group is what a search drops.
        filter = ""
        searchBox.box:SetText("")
        rebuild()
        -- A new group joins the END of the list, which on a long one is past the
        -- bottom of the view — so its heading is never bound and the box nobody
        -- can see is the one about to be told to take the typing.
        scrollToGroup(group.id)

        -- Asked for LAST, and this is the whole reason it is a flag rather than a
        -- call: binding a heading drops focus (it is what commits a rename), and
        -- the scroll above re-binds every row it moves. Anything that syncs the
        -- rows after this point takes the focus away again.
        focusGroup = group.id
        syncRows()
    end)

    -- ── Column header ────────────────────────────────────────────────────────
    local headerRow = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    headerRow:SetPoint("TOPLEFT", toolRow, "BOTTOMLEFT", 0, -8)
    headerRow:SetPoint("RIGHT", shell, "RIGHT", 0, 0)
    headerRow:SetHeight(HEADER_H)
    applyBackdrop(headerRow, 1, C.panelDark, C.tabBorder)

    local function headerLabel(text)
        local fs = headerRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetJustifyH("LEFT")
        fs:SetText(text)
        UI.tint(fs, C.textWhite)
        return fs
    end
    local hOn    = headerLabel("On")
    local hSpell = headerLabel("Spell")
    -- "Matched on" rather than a Spell ID column: which of the two an entry
    -- matches on is the whole difference between it catching every rank of a
    -- spell and only the one you pasted, and at this width there is room for
    -- the answer or the ID but not both. The ID IS the answer when there is one.
    local hMatch = headerLabel("Matched on")
    -- "Override" rather than "Timer" since the duration engine started filling
    -- these in: a blank box is no longer a missing countdown, it is the normal
    -- state. A number here is what you type when the worked-out one is wrong.
    local hTimer = headerLabel("Override")

    -- ── Scrolling list ───────────────────────────────────────────────────────
    local listBox = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    listBox:SetPoint("TOPLEFT", headerRow, "BOTTOMLEFT", 0, -2)
    listBox:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", 0, 0)
    applyBackdrop(listBox, 1, C.panelDeep, C.tabBorder)

    local scroll = CreateFrame("ScrollFrame", nil, listBox)
    scroll:SetPoint("TOPLEFT", 3, -3)
    scroll:SetPoint("BOTTOMRIGHT", -(W.scrollbarWidth + 5), 3)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(280, 1)
    scroll:SetScrollChild(content)

    local _, updateTrack = attachScrollTrack(scroll, listBox)

    local emptyText = listBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOPLEFT", 8, -10)
    emptyText:SetPoint("RIGHT", listBox, "RIGHT", -8, 0)
    emptyText:SetJustifyH("LEFT")
    UI.tint(emptyText, C.textDim)
    emptyText:Hide()

    -- Applied to the header and to every row, whenever the usable width has
    -- actually moved. Re-anchoring costs six SetPoints a row, so it is not done
    -- on a rebuild that changed nothing about the geometry.
    local function layoutHeader()
        for _, fs in ipairs({ hOn, hSpell, hMatch, hTimer }) do fs:ClearAllPoints() end
        hOn:SetPoint("LEFT", cols.enable + COL_INSET, 0)
        hSpell:SetPoint("LEFT", cols.name + COL_INSET, 0); hSpell:SetWidth(cols.nameW)
        hMatch:SetPoint("LEFT", cols.match + COL_INSET, 0); hMatch:SetWidth(AURA_MATCH_W + 8)
        hTimer:SetPoint("LEFT", cols.timer + COL_INSET, 0); hTimer:SetWidth(AURA_TIMER_W + 12)
    end

    -- ── Dragging into a group ────────────────────────────────────────────────
    -- Per column, because a drag can only ever end in the list it started in:
    -- the two columns are separate whitelists, and an entry has no meaning in
    -- the other one.
    --
    -- Hit-tested per frame against the rows actually on screen rather than
    -- resolved from cursor coordinates: the list scrolls, and its rows move
    -- under the cursor while the drag is in flight. There are at most a couple
    -- of dozen of them.
    --
    -- `dragKey` is the whitelist key being carried, `dropOn` the group it would
    -- land in — an id, `false` for the ungrouped pile, or nil for nowhere.
    local dragKey, dropOn

    -- Every frame that answers for a group: the headings, and the aura rows
    -- under them (dropping onto a row means the group that row is in, which is
    -- what makes a whole section a target rather than one line of it).
    local function dropTargetAt()
        -- Inside the list first: a row that is only half scrolled into view still
        -- has a full-height rect, and without this the top one would answer for
        -- the cursor sitting on the table header above it.
        if not scroll:IsMouseOver() then return nil end

        for _, head in ipairs(heads) do
            -- The Disabled band is skipped rather than treated as a target: it
            -- carries no group id, so without this a drop on it would read as
            -- `false` and quietly un-group the aura.
            if head:IsShown() and not head.isDivider and head:IsMouseOver() then
                return head.groupID or false
            end
        end
        for _, row in ipairs(rows) do
            if row:IsShown() and row:IsMouseOver() then
                return row.groupID or false
            end
        end
        return nil
    end

    -- The highlight is on the target, not on the cursor: what matters is which
    -- section a drop lands in, and the section is what has to say so.
    local function paintTargets()
        for _, head in ipairs(heads) do
            head.hit:SetShown(dragKey ~= nil and dropOn ~= nil
                and not head.isDivider
                and (head.groupID or false) == dropOn)
        end
        for _, row in ipairs(rows) do
            row.hit:SetShown(dragKey ~= nil and dropOn ~= nil
                and (row.groupID or false) == dropOn)
        end
    end

    local function endDrag(commit)
        if not dragKey then return end
        local key, target = dragKey, dropOn
        dragKey, dropOn = nil, nil

        local ghost = auraDragGhost()
        ghost.tick, ghost.release = nil, nil
        ghost:Hide()
        paintTargets()

        -- A drop on nothing puts it back where it was rather than un-grouping
        -- it: letting go over the toolbar is how a drag is cancelled everywhere
        -- else, and Ungrouped is a target you can aim at.
        if not (commit and target ~= nil) then return end
        Data.SetAuraGroup(unitKey, which, key, target or nil)
        rebuild()
    end

    local function beginDrag(row)
        if not row.key then return end
        GameTooltip:Hide()

        local ghost = auraDragGhost()
        -- The ghost is shared by all four whitelists, so taking it means telling
        -- whoever had it that their drag is over. Nothing should be able to get
        -- here with another one in flight — a drag ends when the button comes up
        -- and a new one needs it pressed again — but the columns cannot see each
        -- other, and this is the one place the invariant can be stated.
        if ghost.release then ghost.release() end
        ghost.release = function() endDrag(false) end

        dragKey = row.key
        dropOn  = nil

        ghost.icon:SetTexture(row.icon:GetTexture() or QUESTION_MARK)
        ghost.text:SetText(row.nameText:GetText() or row.key)
        ghost.tick = function()
            -- The safety net, and the reason a lost OnDragStop can't strand the
            -- ghost on screen: a drag is over when the button is up, whatever
            -- the frame it started on has had happen to it since (recycled by a
            -- scroll, hidden by a rebuild).
            if not IsMouseButtonDown("LeftButton") then
                endDrag(true)
                return
            end
            local target = dropTargetAt()
            if target ~= dropOn then
                dropOn = target
                paintTargets()
            end
        end
        ghost:Show()
        paintTargets()
    end

    -- Both scripts, because either can be the one that fires: OnDragStop is the
    -- normal end, and the ghost's own tick covers the case where the row it
    -- started on was recycled out from under the drag.
    local function makeDraggable(frame, row)
        frame:RegisterForDrag("LeftButton")
        frame:SetScript("OnDragStart", function() beginDrag(row) end)
        frame:SetScript("OnDragStop", function() endDrag(true) end)
    end

    -- ── Group headings ───────────────────────────────────────────────────────
    -- A band across the list with a name you can type into, a count, a twisty
    -- and a delete. The ungrouped pile gets the same band with a plain label
    -- instead of the box and no delete — it isn't a group, it's what is left.
    local function createHead(index)
        local head = CreateFrame("Button", nil, content, "BackdropTemplate")
        head:SetHeight(GROUP_ROW_H)
        head:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)  -- re-anchored by syncRows
        applyBackdrop(head, 1, C.panelDark, C.tabBorder)
        head:Hide()

        -- Over the backdrop and under the widgets: it says "this section" and
        -- must not swallow the name box.
        head.hit = head:CreateTexture(nil, "BORDER")
        head.hit:SetAllPoints(head)
        head.hit:SetTexture("Interface\\Buttons\\WHITE8x8")
        head.hit:SetVertexColor(0.95, 0.15, 0.15, 0.30)
        head.hit:Hide()

        head.twisty = flatButton(head, "-", 16, 16, "GameFontNormalSmall")
        head.twisty:SetPoint("LEFT", 3, 0)
        head.twisty:SetScript("OnClick", function()
            if head.isDivider then return end
            Data.ToggleAuraGroup(unitKey, which, head.groupID)
            rebuild()
        end)

        -- What the ungrouped pile gets instead of the box: it has no name to
        -- change, and a box you can type into that throws the typing away is
        -- worse than a label.
        head.label = head:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        head.label:SetPoint("LEFT", head.twisty, "RIGHT", 6, 0)
        head.label:SetJustifyH("LEFT")
        head.label:SetWordWrap(false)
        UI.tint(head.label, C.textGrey)

        -- Committed against the group the box was FILLED for: rows are recycled,
        -- and dropping focus is both what commits an edit and what a rebind does.
        head.nameBox = textBox(head, 120, 16, function(text)
            local id = head.editingID
            if not id then return end
            head.nameBox.box:SetText(Data.RenameAuraGroup(unitKey, which, id, text) or "")
        end, Data.AURA_GROUP_NAME_MAX)
        head.nameBox:SetPoint("LEFT", head.twisty, "RIGHT", 4, 0)
        head.nameBox.box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)

        head.count = head:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        head.count:SetJustifyH("RIGHT")
        UI.tint(head.count, C.textDim)

        head.remove = flatButton(head, "X", AURA_REMOVE_W, 14, "GameFontNormalSmall")
        head.remove:SetPoint("RIGHT", -3, 0)
        UI.tint(head.remove.label, C.red)
        -- Asked about, unlike deleting one aura: a heading is minutes of sorting
        -- rather than one row, and there is no undo. The entries under it are NOT
        -- deleted with it — they go back to Ungrouped — and saying so is most of
        -- what the question is for.
        head.remove:SetScript("OnClick", function()
            local id = head.groupID
            if not id then return end
            head.nameBox.box:ClearFocus()
            local name = head.nameBox.box:GetText() or ""
            UI.showConfirmPopup({
                title       = "Delete group",
                message     = "Delete the heading " .. (name ~= "" and ("\"" .. name .. "\"") or "this group")
                    .. "?\n\nThe auras under it are kept — they go back to Ungrouped.",
                confirmText = "Delete",
                onConfirm   = function()
                    Data.RemoveAuraGroup(unitKey, which, id)
                    rebuild()
                    -- A limited group deleted is icons appearing on the plates
                    -- again, so this reaches further than the list in front of it.
                    apply()
                end,
            })
        end)

        -- ── One icon for the whole group ─────────────────────────────────────
        -- The only thing on this band that reaches a nameplate. Two controls
        -- rather than one because it is two questions: whether the group is
        -- limited at all, and which end of the durations it keeps — and the
        -- second is meaningless until the first is answered, so it only appears
        -- once the box is ticked.
        head.limitMode = flatButton(head, "Longest", 58, 14, "GameFontNormalSmall")
        head.limitMode:SetScript("OnClick", function()
            if not head.groupID then return end
            local now = Data.AuraGroupLimit(head.limitValue)
            Data.SetAuraGroupLimit(unitKey, which, head.groupID,
                now == "shortest" and "longest" or "shortest")
            rebuild()
            apply()
        end)

        -- ── Tracking the group at all ────────────────────────────────────────
        -- Reads its own state rather than saying what it will do: a heading is
        -- either being watched for or it isn't, and a band of buttons all
        -- labelled "Disable" tells you nothing about which of them are.
        head.power = flatButton(head, "On", 32, 14, "GameFontNormalSmall")
        head.power:SetScript("OnClick", function()
            if not head.groupID then return end
            Data.SetAuraGroupEnabled(unitKey, which, head.groupID, head.groupOff and true or false)
            rebuild()
            -- Reaches the plates, not just the list: this is the whole point of
            -- the button.
            apply()
        end)
        attachTooltip(head.power, "Track this group", {
            "Turns the whole group off: its auras aren't drawn or recorded from the combat log.",
            "Nothing is lost; turn it back on any time.",
            })

        head.limitCB = createCheckbox(head, "", 16)
        head.limitCB.OnChange = function(_, checked)
            if not head.groupID then return end
            -- "Longest" on the way on: a group of CC is watched to know when the
            -- target is free again, and the one ending last is what answers that.
            Data.SetAuraGroupLimit(unitKey, which, head.groupID, checked and "longest" or nil)
            rebuild()
            apply()
        end
        attachTooltip(head.limitCB, "Only one from this group", {
            "Draws one icon for the whole group instead of one per aura: whichever has the longest (or shortest) time left.",
            "For groups that ask one question several ways, like a dozen hard CCs where you only need to see one.",
            "Auras with no known duration only win when nothing timed is competing.",
            })

        -- Right to left across the band, so a long group name is what gives way:
        -- the name is the user's and can be truncated back to something readable,
        -- and every control to its right has a fixed size it needs.
        head.count:SetPoint("RIGHT", head.remove, "LEFT", -6, 0)
        head.limitMode:SetPoint("RIGHT", head.count, "LEFT", -8, 0)
        head.limitCB:SetPoint("RIGHT", head.limitMode, "LEFT", -4, 0)
        head.power:SetPoint("RIGHT", head.limitCB, "LEFT", -6, 0)
        head.nameBox:SetPoint("RIGHT", head.power, "LEFT", -6, 0)
        head.label:SetPoint("RIGHT", head.count, "LEFT", -6, 0)

        -- The whole band toggles, not just the twisty: it is a heading, and
        -- collapsing is the only thing a heading does. The Disabled band is not a
        -- heading and has nothing to fold, hence the guard here and on the twisty.
        head:SetScript("OnClick", function()
            if head.isDivider then return end
            Data.ToggleAuraGroup(unitKey, which, head.groupID)
            rebuild()
        end)

        -- The only place the drag is explained to someone who has found the
        -- headings but not worked out how to fill them.
        head:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if self.isDivider then
                GameTooltip:AddLine("Disabled", 1, 1, 1)
                GameTooltip:AddLine("Groups below this line are off: not drawn and not recorded. Press On to bring one back.",
                    0.75, 0.75, 0.75, true)
                GameTooltip:Show()
                return
            end
            GameTooltip:AddLine(self.groupID and "Group" or "Ungrouped", 1, 1, 1)
            GameTooltip:AddLine("Drag an aura's row onto this band to put it here.",
                0.75, 0.75, 0.75, true)
            GameTooltip:AddLine("Click the band to fold it. Headings only organise the list, unless you tick the box on one (keep only one aura) or switch it off with On.",
                0.75, 0.75, 0.75, true)
            if not self.groupID then
                GameTooltip:AddLine("Everything not in a group. Drag an aura here to take it out of one.",
                    0.75, 0.75, 0.75, true)
            end
            GameTooltip:Show()
        end)
        head:SetScript("OnLeave", function() GameTooltip:Hide() end)

        heads[index] = head
        return head
    end

    local function bindHead(head, item)
        -- Before groupID moves, for the same reason bindRow drops the timer box
        -- first: dropping focus commits, and that edit belongs to the group the
        -- row is still holding.
        head.nameBox.box:ClearFocus()

        head.groupID   = item.id
        head.editingID = item.id
        head.limitValue = item.limit
        head.isDivider = item.divider and true or false
        head.groupOff  = item.disabled and true or false

        local real = item.id ~= nil
        head.nameBox:SetShown(real)
        head.remove:SetShown(real)
        head.label:SetShown(not real)
        -- Ungrouped is not a group: it is what is left over, it cannot be
        -- deleted, and there is nothing to limit to one of.
        head.limitCB:SetShown(real)
        head.limitCB:SetChecked(item.limit and true or false)
        -- The mode only exists while the limit does, so an unticked group shows
        -- one control rather than one control and a dead word beside it.
        head.limitMode:SetShown(real and item.limit and true or false)
        head.limitMode.label:SetText(item.limit == "shortest" and "Shortest" or "Longest")

        head.power:SetShown(real)
        head.power.label:SetText(head.groupOff and "Off" or "On")
        UI.tint(head.power.label, head.groupOff and C.red or C.textWhite)

        -- The Disabled band: furniture, not a heading. Everything that acts on a
        -- group goes, including the twisty and the count — there is nothing here
        -- to fold and nothing to count, and a control that does nothing is worse
        -- than no control.
        head.twisty:SetShown(not head.isDivider)
        head.count:SetShown(not head.isDivider)

        if real then
            head.nameBox.box:SetText(item.name or "")
        else
            head.label:SetText(item.name or "Ungrouped")
            -- Red, so the one band that is a statement about everything under it
            -- doesn't read as just another section.
            UI.tint(head.label, head.isDivider and C.red or C.textGrey)
        end
        -- No re-anchoring for the divider: the label is pinned to the twisty,
        -- and a hidden frame keeps its geometry — so "Disabled" lines up with the
        -- group names rather than sliding left into the gap it left.

        head.twisty.label:SetText(item.collapsed and "+" or "-")
        head.count:SetText(item.count > 0 and tostring(item.count) or "empty")

        -- Typing straight into a group you have just made, without going to find
        -- the row it landed on.
        if real and focusGroup == item.id then
            focusGroup = nil
            head.nameBox.box:SetFocus()
        end
    end

    -- One of the boxes under an entry. Built here rather than in createRow
    -- because how many there are is a setting, not a fact about the row.
    local function newBarCheck(row, index)
        local cb = createCheckbox(row, "", 16)
        -- A footnote to the entry above it, and sized like one.
        cb.text:SetFontObject("GameFontNormalSmall")

        cb.OnChange = function(self, checked)
            if not row.key then
                self:SetChecked(false)
                return
            end
            Data.SetAuraBar(unitKey, which, row.key, checked and self.barID or nil)
            -- Ticking one unticks the rest: the aura is drawn in exactly one
            -- place, so these are boxes behaving as a set of alternatives rather
            -- than a set of flags. Untick the ticked one to bring it back to the
            -- row above the health bar.
            if checked then
                for _, other in ipairs(row.barChecks) do
                    if other ~= self then other:SetChecked(false) end
                end
            end
            apply()
        end

        -- Written on hover rather than baked in: the label is the frame's name and
        -- the user can rewrite it whenever they like.
        cb:HookScript("OnEnter", function(self)
            if not self.barName then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(self.barName, 1, 1, 1)
            GameTooltip:AddLine("Draws this aura on the " .. self.barName
                .. " frame instead of in the row above the health bar.",
                0.75, 0.75, 0.75, true)
            GameTooltip:Show()
        end)
        cb:HookScript("OnLeave", function() GameTooltip:Hide() end)

        row.barChecks[index] = cb
        return cb
    end

    local function layoutRow(row)
        if row.laidOutFor == cols.width and row.planStamp == planStamp then return end
        row.laidOutFor = cols.width
        row.planStamp  = planStamp
        row:SetSize(cols.width, rowH)
        for _, part in ipairs({ row.enable, row.icon, row.iconHit, row.nameText,
                                row.matchText, row.timerBox, row.remove }) do
            part:ClearAllPoints()
        end
        -- Against the entry's own band rather than the row, which is taller than
        -- it whenever there are frames to tick — centring on the whole thing
        -- would drop the entry into the middle of its own footnotes.
        row.enable:SetPoint("LEFT", row.main, "LEFT", cols.enable, 0)
        row.icon:SetPoint("LEFT", row.main, "LEFT", cols.icon, 0)
        row.iconHit:SetPoint("LEFT", row.main, "LEFT", cols.icon, 0)
        row.nameText:SetPoint("LEFT", row.main, "LEFT", cols.name, 0)
        row.nameText:SetWidth(cols.nameW)
        row.matchText:SetPoint("LEFT", row.main, "LEFT", cols.match, 0)
        row.timerBox:SetPoint("LEFT", row.main, "LEFT", cols.timer, 0)
        row.remove:SetPoint("LEFT", row.main, "LEFT", cols.remove, 0)

        for i, p in ipairs(barPlan) do
            local cb = row.barChecks[i] or newBarCheck(row, i)
            cb.barID   = p.id
            cb.barName = p.name
            cb.text:SetText(p.name)
            cb:SetSize(p.w, BAR_CHECK_H - 1)
            cb:ClearAllPoints()
            cb:SetPoint("TOPLEFT", row, "TOPLEFT", p.x, -(AURA_ROW_H + p.line * BAR_CHECK_H))
            cb:Show()
        end
        for i = #barPlan + 1, #row.barChecks do
            row.barChecks[i]:Hide()
            row.barChecks[i].barID, row.barChecks[i].barName = nil, nil
        end
    end

    local function createRow(index)
        local row = CreateFrame("Frame", nil, content)
        row:SetSize(cols.width, rowH)
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)  -- re-anchored by syncRows

        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints(row)
        stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.stripe = stripe

        -- What says a row belongs to the heading above it. A bar down the left
        -- edge rather than an indent: every column position on this row is
        -- measured off the panel's live width, and shifting them all sideways to
        -- say one thing about the row is a lot of arithmetic for a hint.
        row.groupBar = row:CreateTexture(nil, "BACKGROUND", nil, 1)
        row.groupBar:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
        row.groupBar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
        row.groupBar:SetWidth(2)
        row.groupBar:SetTexture("Interface\\Buttons\\WHITE8x8")
        UI.tintTexture(row.groupBar, C.red)
        row.groupBar:Hide()

        -- The drop highlight, over the stripe and under everything else.
        row.hit = row:CreateTexture(nil, "BORDER")
        row.hit:SetAllPoints(row)
        row.hit:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.hit:SetVertexColor(0.95, 0.15, 0.15, 0.20)
        row.hit:Hide()

        -- Mouse-enabled so the row can be picked up; its widgets are children and
        -- still get the clicks that land on them.
        row:EnableMouse(true)
        makeDraggable(row, row)

        -- The entry's own band, which is one AURA_ROW_H tall whatever the row
        -- underneath it grows to. Everything about the entry hangs off this;
        -- the special frame boxes hang off the row below it.
        row.main = CreateFrame("Frame", nil, row)
        row.main:SetHeight(AURA_ROW_H)
        row.main:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
        row.main:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)

        row.barChecks = {}

        row.enable = createCheckbox(row, "", 16)
        row.enable.OnChange = function(_, checked)
            if not row.entry then return end
            row.entry.enabled = checked
            apply()
        end

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(AURA_ICON_W, AURA_ICON_W)
        row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        -- A texture can't take the mouse, so the hover target is a frame sitting
        -- over it. What it has to say belongs on the icon rather than the name:
        -- the icon is the part that has nothing to show until the entry has
        -- worked out what it matches, so it is the part you go to when you want
        -- to know why.
        row.iconHit = CreateFrame("Frame", nil, row)
        row.iconHit:SetSize(AURA_ICON_W, AURA_ICON_W)
        row.iconHit:EnableMouse(true)
        -- The icon is the obvious thing to grab, and it is the one part of the
        -- row that has a frame of its own over it — without this, a drag started
        -- on the picture is a drag that doesn't happen.
        makeDraggable(row.iconHit, row)
        row.iconHit:SetScript("OnEnter", function(self)
            local entry = row.entry
            if not entry then return end

            local name = Data.AuraDisplay(entry)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(name ~= "" and name or row.key, 1, 1, 1)

            if entry.id then
                GameTooltip:AddLine("Matched on spell ID " .. entry.id
                    .. " — that rank and no other.", 0.75, 0.75, 0.75, true)
                GameTooltip:Show()
                return
            end

            GameTooltip:AddLine("Matched by name — every rank that shares it.",
                0.75, 0.75, 0.75, true)

            local ids = Data.AuraSeenIDs(entry)
            GameTooltip:AddLine(" ")
            if #ids > 0 then
                GameTooltip:AddLine("Seen so far:", 1, 1, 1)
                for _, id in ipairs(ids) do
                    local spell = Data.SpellInfo(id)
                    GameTooltip:AddLine(spell and (id .. "  " .. spell) or tostring(id),
                        0.75, 0.75, 0.75)
                end
            else
                GameTooltip:AddLine("Nothing seen yet.", 1, 1, 1)
                GameTooltip:AddLine("The game only looks up spells in your own spellbook, so effects like triggered stuns have no icon until the addon sees one.",
                    0.75, 0.75, 0.75, true)
            end
            GameTooltip:Show()
        end)
        row.iconHit:SetScript("OnLeave", function() GameTooltip:Hide() end)

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.nameText:SetJustifyH("LEFT")
        UI.tint(row.nameText, C.textWhite)

        row.matchText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.matchText:SetWidth(AURA_MATCH_W); row.matchText:SetJustifyH("LEFT")
        UI.tint(row.matchText, C.textGrey)

        -- An override, and empty for almost every entry: the duration engine
        -- works a countdown out for anything in its 1.12 tables, and a real
        -- aura off the unit carries its own. This is the way to force a number
        -- onto the handful neither of them can answer for.
        row.timerBox = textBox(row, AURA_TIMER_W, 18, function(text)
            if not row.key then return end
            local secs = Data.SetAuraDuration(unitKey, which, row.key, text)
            row.timerBox.box:SetText(secs and tostring(secs) or "")
            apply()
        end, 4)
        row.timerBox.box:SetNumeric(true)

        row.remove = flatButton(row, "X", AURA_REMOVE_W, 16, "GameFontNormalSmall")
        UI.tint(row.remove.label, C.red)
        row.remove:SetScript("OnClick", function()
            if not row.key then return end
            Data.RemoveAura(unitKey, which, row.key)
            rebuild()
            apply()
        end)

        rows[index] = row
        return row
    end

    local function bindRow(row, item, stripeIndex)
        -- Before row.key moves, not after. Rows are recycled as you scroll, and
        -- dropping focus is what commits the timer box — so this has to land on
        -- the entry that was being edited, not on the one taking its place.
        row.timerBox.box:ClearFocus()
        layoutRow(row)

        row.key   = item.key
        row.entry = item.entry
        -- What a drop on this row would mean: the group it is already in. Kept on
        -- the row so the hit test is one field read per frame, and so a row that
        -- has scrolled out of the data still answers for what it last showed.
        row.groupID = item.group
        row.groupBar:SetShown(item.group ~= nil)
        row.stripe:SetVertexColor(0.14, 0.15, 0.23, (stripeIndex % 2 == 0) and 0.55 or 0.20)
        row.enable:SetChecked(item.entry.enabled ~= false)

        local name, icon = Data.AuraDisplay(item.entry)
        row.icon:SetTexture(icon or QUESTION_MARK)
        row.nameText:SetText(name ~= "" and name or item.key)
        row.matchText:SetText(item.entry.id and tostring(item.entry.id) or "Name")
        row.timerBox.box:SetText(item.entry.duration and tostring(item.entry.duration) or "")

        -- After layoutRow, which is what has built and labelled these.
        for i, p in ipairs(barPlan) do
            local cb = row.barChecks[i]
            if cb then cb:SetChecked(item.entry.bar == p.id) end
        end
    end

    -- Brings a heading into view, for the one case that needs it: a group just
    -- made, which joins the end of a list that may be longer than the window.
    scrollToGroup = function(id)
        for _, item in ipairs(list) do
            if item.kind == "group" and item.id == id then
                scroll:SetVerticalScroll(math.max(0,
                    math.min(item.y, scroll:GetVerticalScrollRange() or 0)))
                return
            end
        end
    end

    -- The first item whose bottom edge is past the top of the view. Binary
    -- search rather than a division, because the items are no longer all one
    -- height: a heading is shorter than an entry, and an entry is as tall as the
    -- special frame boxes under it make it.
    local function firstVisible(offset)
        local lo, hi, found = 1, #list, #list + 1
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            local item = list[mid]
            if item.y + item.h > offset then
                found = mid
                hi = mid - 1
            else
                lo = mid + 1
            end
        end
        return found
    end

    syncRows = function()
        local offset = scroll:GetVerticalScroll() or 0
        -- One row of slack past the bottom edge, so a partly-scrolled row is
        -- bound rather than blank.
        local last   = offset + (scroll:GetHeight() or 0) + 1

        local nRows, nHeads = 0, 0
        local i = firstVisible(offset)
        while i <= #list do
            local item = list[i]
            if item.y >= last then break end

            if item.kind == "group" then
                nHeads = nHeads + 1
                local head = heads[nHeads] or createHead(nHeads)
                bindHead(head, item)
                head:ClearAllPoints()
                -- The gap belongs to the heading's own height, so the band is
                -- drawn below it and the section above keeps its breathing room.
                head:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(item.y + GROUP_GAP))
                head:SetPoint("RIGHT", content, "RIGHT", 0, 0)
                head:Show()
            else
                nRows = nRows + 1
                local row = rows[nRows] or createRow(nRows)
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -item.y)
                -- The stripe is the item's own, not the pooled row's: banding by
                -- which recycled frame happens to be showing it would repaint
                -- every row as the list scrolls.
                bindRow(row, item, item.stripe or 1)
                row:Show()
            end
            i = i + 1
        end

        for j = nRows + 1, #rows do
            -- Hidden before it's unbound, for the same reason bindRow drops focus
            -- first: hiding the row commits whatever was being typed into its
            -- timer box, and that edit belongs to the entry the row is still
            -- holding.
            rows[j]:Hide()
            rows[j].key, rows[j].entry, rows[j].groupID = nil, nil, nil
        end
        for j = nHeads + 1, #heads do
            heads[j]:Hide()
            heads[j].groupID, heads[j].editingID = nil, nil
            heads[j].isDivider = nil
        end

        -- A drag in flight has just had the rows move under it.
        if dragKey then paintTargets() end
    end

    rebuild = function()
        local usable = (scroll:GetWidth() or 0)
        if usable > 20 and math.abs(usable - cols.width) > 0.5 then
            cols = auraLayout(usable)
            layoutHeader()
            content:SetWidth(usable)
        end

        -- Re-planned on every rebuild, not only on a width change: frames are
        -- added, renamed and deleted on a page of their own, and coming back
        -- here is how you find out. It costs one text measurement per frame.
        planBarChecks()

        list = Data.GroupedAuras(unitKey, which, filter)

        -- Where each item sits and how tall it is, worked out once here so
        -- scrolling is a lookup rather than a sum. Entries alone means no
        -- headings at all, and the list is exactly what it was before groups.
        local y, drawn, headings, held = 0, 0, 0, 0
        for _, item in ipairs(list) do
            item.y = y
            item.h = (item.kind == "group") and (GROUP_ROW_H + GROUP_GAP) or rowH
            if item.kind == "group" then
                headings = headings + 1
                held = held + item.count
            else
                drawn = drawn + 1
                item.stripe = drawn
            end
            y = y + item.h
        end
        content:SetHeight(math.max(y, 1))

        -- What the count line is about is how much of the list you are looking at,
        -- which is a question about the SEARCH and not about which sections happen
        -- to be folded away. So a collapsed group's rows still count — they are
        -- matches, they are just not on screen — and with headings present that
        -- number is the headings' own counts rather than the rows drawn.
        local matched = (headings > 0) and held or drawn

        local total = 0
        for _ in pairs(Data.AuraList(unitKey, which) or {}) do total = total + 1 end
        info:SetText(matched == total
            and (total .. " tracked")
            or (matched .. " of " .. total))
        UI.tint(info, C.textDim)

        emptyText:SetText(total == 0
            and "Nothing tracked yet."
            or "Nothing matches that.")
        -- On the list being empty outright: with headings there is always
        -- something drawn, and each says for itself that it holds nothing.
        emptyText:SetShown(#list == 0)
        syncRows()
        updateTrack()
    end

    scroll:HookScript("OnVerticalScroll", syncRows)
    scroll:HookScript("OnSizeChanged", function() rebuild() end)

    layoutHeader()

    -- The engine calls this when a by-name entry has just worked out an ID it
    -- matches, so a question mark turns into the real icon while you're looking
    -- at it. Throttled and gated on being visible for the same reason the NPC
    -- list's hook is: one pull can teach several entries at once, and each
    -- rebuild re-sorts the whole list.
    local pending = false
    auraColumns[#auraColumns + 1] = function()
        if pending or not shell:IsShown() then return end
        pending = true
        C_Timer.After(1, function()
            pending = false
            if shell:IsShown() then rebuild() end
        end)
    end

    shell.Refresh = rebuild
    return shell
end

-- ── Library ──────────────────────────────────────────────────────────────────
-- Everything the duration library knows about, browsable, with the same two Add
-- buttons the Seen page carries. The difference between the two pages is where
-- the rows come from: this one is the 1.12 spell tables, so it is complete from
-- the first login and does not need you to have met anything.
--
-- Duration is the column the Seen page cannot offer at all, and it is usually
-- the reason to come here — knowing a debuff runs 18s is what tells you whether
-- it is worth a slot on a nameplate.
local LIB_ROW_H  = 22
local LIB_ICON_W = 18
local LIB_BTN_W  = 118
local LIB_DUR_W  = 54
local LIB_ID_W   = 60
local LIB_TYPE_W = 92
local LIB_GAP    = 10

local function buildLibraryPanel(parent)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    local kind    = "debuffs"
    local filter  = ""
    local list, total = {}, 0
    local rows    = {}
    local cols    = {}
    local rebuild, syncRows

    -- ── Kind selector ────────────────────────────────────────────────────────
    local bar = CreateFrame("Frame", nil, shell)
    bar:SetHeight(22)
    bar:SetPoint("TOPLEFT", 10, -8)
    bar:SetPoint("RIGHT", shell, "RIGHT", -10, 0)

    local kindTabs = {}

    local function selectKind(key)
        kind = key
        for k, tab in pairs(kindTabs) do
            W.styleTab(tab, k == key)
        end
        rebuild()
    end

    local prev
    for _, def in ipairs(Data.LIBRARY_KINDS) do
        local tab = createTab(bar, def.label, 76)
        tab:SetHeight(20)
        tab.text:SetFontObject("GameFontNormalSmall")
        if prev then tab:SetPoint("LEFT", prev, "RIGHT", 4, 0) else tab:SetPoint("LEFT", 0, 0) end
        tab:SetScript("OnClick", function() selectKind(def.key) end)
        kindTabs[def.key] = tab
        prev = tab
    end

    local searchBox = textBox(bar, 150, 20, nil, 40)
    searchBox:SetPoint("LEFT", prev, "RIGHT", 14, 0)
    setPlaceholder(searchBox, "name, ID or type")
    attachTooltip(searchBox, "Search", {
        "Matches the spell's name, ID, or a tag in the Type column: \"cc\" lists all hard crowd control, \"stun\" just stuns.",
        "CC covers Stun, Root, Fear, Incap, Sleep, Charm, Banish and Horror. Silence, Disarm and Slow have their own tags.",
        "Dispel schools too: Magic, Curse, Poison and Disease.",
        "Creature abilities carry fewer tags.",
    })
    searchBox.box:SetScript("OnTextChanged", function(self)
        filter = self:GetText() or ""
        rebuild()
    end)

    local countText = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    countText:SetPoint("LEFT", searchBox, "RIGHT", 12, 0)
    countText:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
    countText:SetJustifyH("LEFT")
    countText:SetWordWrap(false)
    UI.tint(countText, C.textDim)

    -- ── Column header ────────────────────────────────────────────────────────
    local headerRow = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    headerRow:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", -4, -8)
    headerRow:SetPoint("RIGHT", shell, "RIGHT", -6, 0)
    headerRow:SetHeight(HEADER_H)
    applyBackdrop(headerRow, 1, C.panelDark, C.tabBorder)

    local function headerLabel(text)
        local fs = headerRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetJustifyH("LEFT")
        fs:SetText(text)
        UI.tint(fs, C.textWhite)
        return fs
    end
    local hSpell = headerLabel("Spell")
    local hType  = headerLabel("Type")
    local hID    = headerLabel("ID")
    local hDur   = headerLabel("Duration")

    -- ── Scrolling list ───────────────────────────────────────────────────────
    local listBox = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    listBox:SetPoint("TOPLEFT", headerRow, "BOTTOMLEFT", 0, -2)
    listBox:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -6, 8)
    applyBackdrop(listBox, 1, C.panelDeep, C.tabBorder)

    local scroll = CreateFrame("ScrollFrame", nil, listBox)
    scroll:SetPoint("TOPLEFT", 3, -3)
    scroll:SetPoint("BOTTOMRIGHT", -(W.scrollbarWidth + 5), 3)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(600, 1)
    scroll:SetScrollChild(content)

    local _, updateTrack = attachScrollTrack(scroll, listBox)

    local emptyText = listBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOPLEFT", 10, -12)
    emptyText:SetPoint("RIGHT", listBox, "RIGHT", -10, 0)
    emptyText:SetJustifyH("LEFT")
    UI.tint(emptyText, C.textDim)
    emptyText:Hide()

    -- ID and Duration are fixed: both hold a short token, and a share of a wide
    -- window would only pad them. The name takes everything left over.
    local function layout(w)
        cols.icon   = 6
        cols.name   = cols.icon + LIB_ICON_W + 8
        cols.player = w - LIB_BTN_W - 6
        cols.npc    = cols.player - LIB_BTN_W - 6
        cols.dur    = cols.npc - LIB_GAP - LIB_DUR_W
        cols.durW   = LIB_DUR_W
        cols.id     = cols.dur - LIB_GAP - LIB_ID_W
        cols.idW    = LIB_ID_W
        cols.type   = cols.id - LIB_GAP - LIB_TYPE_W
        cols.typeW  = LIB_TYPE_W
        cols.nameW  = math.max(70, cols.type - LIB_GAP - cols.name)
        cols.width  = w
    end
    layout(600)

    local function layoutHeader()
        for _, fs in ipairs({ hSpell, hType, hID, hDur }) do fs:ClearAllPoints() end
        hSpell:SetPoint("LEFT", cols.name + COL_INSET, 0); hSpell:SetWidth(cols.nameW)
        hType:SetPoint("LEFT", cols.type + COL_INSET, 0);  hType:SetWidth(cols.typeW)
        hID:SetPoint("LEFT", cols.id + COL_INSET, 0);      hID:SetWidth(cols.idW)
        hDur:SetPoint("LEFT", cols.dur + COL_INSET, 0);    hDur:SetWidth(cols.durW)
    end

    local function layoutRow(row)
        if row.laidOutFor == cols.width then return end
        row.laidOutFor = cols.width
        row:SetWidth(cols.width)
        for _, part in ipairs({ row.icon, row.iconHit, row.nameText, row.typeText,
                                row.idText, row.durText, row.npcBtn, row.playerBtn }) do
            part:ClearAllPoints()
        end
        row.icon:SetPoint("LEFT", cols.icon, 0)
        row.iconHit:SetPoint("LEFT", cols.icon, 0)
        row.nameText:SetPoint("LEFT", cols.name, 0); row.nameText:SetWidth(cols.nameW)
        row.typeText:SetPoint("LEFT", cols.type, 0); row.typeText:SetWidth(cols.typeW)
        row.idText:SetPoint("LEFT", cols.id, 0);     row.idText:SetWidth(cols.idW)
        row.durText:SetPoint("LEFT", cols.dur, 0);   row.durText:SetWidth(cols.durW)
        row.npcBtn:SetPoint("LEFT", cols.npc, 0)
        row.playerBtn:SetPoint("LEFT", cols.player, 0)
    end

    -- The name normally; the id when something else answers to the same name.
    -- The Library has this collision the other way round from the Seen page: it
    -- lists only the spell the 1.12 tables know, so adding "Shadow Protection"
    -- by name from here would quietly also catch the potion's.
    local function addTokenFor(item)
        local token, byID = Data.AuraAddToken(item.name, nil, item.id)
        return token, (Data.AuraKeyFor(token)), byID
    end

    local function refreshAddButton(btn, unitKey, item, addKey)
        local which = Data.LibraryWhichFor(kind, item.key)
        local l  = Data.AuraList(unitKey, which)
        local on = l and l[addKey] ~= nil
        btn.label:SetText(on and "On list" or btn.addLabel)
        btn.label:SetTextColor(unpack(on and C.textDim or C.textWhite))
        if on then btn:Disable() else btn:Enable() end
    end

    local function createRow(index)
        local row = CreateFrame("Frame", nil, content)
        row:SetSize(cols.width, LIB_ROW_H)
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)  -- re-anchored by syncRows

        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints(row)
        stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.stripe = stripe

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(LIB_ICON_W, LIB_ICON_W)
        row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        row.iconHit = CreateFrame("Frame", nil, row)
        row.iconHit:SetSize(LIB_ICON_W, LIB_ICON_W)
        row.iconHit:EnableMouse(true)
        row.iconHit:SetScript("OnEnter", function(self)
            local item = row.item
            if not item then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(item.name, 1, 1, 1)
            GameTooltip:AddLine("Spell ID " .. item.id, 0.75, 0.75, 0.75)
            if item.labelText ~= "" then
                GameTooltip:AddLine(item.labelText, 0.55, 0.75, 1)
            end

            local seconds, varies, permanent = addon.Durations
                and addon.Durations.DescribeDuration(item.id)
            GameTooltip:AddLine(" ")
            if permanent then
                GameTooltip:AddLine("Lasts until it is removed — no countdown is drawn for it.",
                    0.75, 0.75, 0.75, true)
            elseif not seconds then
                GameTooltip:AddLine("No known duration: the icon shows without a countdown unless you set an Override on the whitelist.",
                    0.75, 0.75, 0.75, true)
            elseif varies then
                GameTooltip:AddLine(("About %gs. Varies with rank, talents or combo points; the addon works out the exact value from the combat log."):format(seconds),
                    0.75, 0.75, 0.75, true)
            else
                GameTooltip:AddLine(("Lasts %gs."):format(seconds), 0.75, 0.75, 0.75, true)
            end

            local which = Data.LibraryWhichFor(kind, item.key)
            GameTooltip:AddLine(" ")
            if row.addByID then
                GameTooltip:AddLine(("Adds to the %s list as ID %d, not by name, since another spell shares this name."):format(
                    which == "buffs" and "buff" or "debuff", item.id), 1, 0.82, 0, true)
            else
                GameTooltip:AddLine(("Adds to the %s list, by NAME — so it catches every rank."):format(
                    which == "buffs" and "buff" or "debuff"), 0.75, 0.75, 0.75, true)
            end
            GameTooltip:Show()
        end)
        row.iconHit:SetScript("OnLeave", function() GameTooltip:Hide() end)

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.nameText:SetJustifyH("LEFT")
        row.nameText:SetWordWrap(false)
        UI.tint(row.nameText, C.textWhite)

        -- Tinted like a heading rather than like the grey data columns: the tags
        -- are how you find a row, so they should catch the eye while scanning a
        -- filtered list for the one you meant.
        row.typeText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.typeText:SetJustifyH("LEFT")
        row.typeText:SetWordWrap(false)
        UI.tint(row.typeText, C.textWhite)

        row.idText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.idText:SetJustifyH("LEFT")
        row.idText:SetWordWrap(false)
        UI.tint(row.idText, C.textGrey)

        row.durText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.durText:SetJustifyH("LEFT")
        row.durText:SetWordWrap(false)
        UI.tint(row.durText, C.textGrey)

        local function addButton(unitKey, label)
            local btn = flatButton(row, label, LIB_BTN_W, 16, "GameFontNormalSmall")
            btn.addLabel = label
            btn:SetScript("OnClick", function(self)
                local item = row.item
                if not item then return end
                Data.AddAura(unitKey, Data.LibraryWhichFor(kind, item.key),
                    row.addToken or item.name)
                refreshAddButton(self, unitKey, item, row.addKey)
                apply()
            end)
            return btn
        end

        row.npcBtn    = addButton("enemyNPC",    "Add to Enemy NPC")
        row.playerBtn = addButton("enemyPlayer", "Add to Enemy Player")

        rows[index] = row
        return row
    end

    local function bindRow(row, item, dataIndex)
        layoutRow(row)
        row.item = item
        row.stripe:SetVertexColor(0.14, 0.15, 0.23, (dataIndex % 2 == 0) and 0.55 or 0.20)

        row.icon:SetTexture(item.icon or QUESTION_MARK)
        row.nameText:SetText(item.name)
        row.typeText:SetText(item.labelText ~= "" and item.labelText or "—")
        row.idText:SetText(tostring(item.id))
        row.durText:SetText(item.durText or "—")

        row.addToken, row.addKey, row.addByID = addTokenFor(item)
        refreshAddButton(row.npcBtn,    "enemyNPC",    item, row.addKey)
        refreshAddButton(row.playerBtn, "enemyPlayer", item, row.addKey)
    end

    syncRows = function()
        local offset  = scroll:GetVerticalScroll() or 0
        local first   = math.floor(offset / LIB_ROW_H)
        local visible = math.ceil((scroll:GetHeight() or 0) / LIB_ROW_H) + 2

        for i = 1, visible do
            local row = rows[i] or createRow(i)
            local dataIndex = first + i
            local item = list[dataIndex]
            if item then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((dataIndex - 1) * LIB_ROW_H))
                bindRow(row, item, dataIndex)
                row:Show()
            else
                row.item = nil
                row:Hide()
            end
        end
        for i = visible + 1, #rows do
            rows[i].item = nil
            rows[i]:Hide()
        end
    end

    rebuild = function()
        local usable = scroll:GetWidth() or 0
        if usable > 20 and math.abs(usable - cols.width) > 0.5 then
            layout(usable)
            layoutHeader()
            content:SetWidth(usable)
        end

        list, total = Data.LibraryRows(kind, filter)
        content:SetHeight(math.max(#list * LIB_ROW_H, 1))

        countText:SetText(#list == total
            and (total .. " spells")
            or (#list .. " of " .. total .. " spells"))

        emptyText:SetText(total == 0
            and "The duration library did not load, so there is nothing to list here."
            or "Nothing matches that.")
        emptyText:SetShown(#list == 0)
        syncRows()
        updateTrack()
    end

    scroll:HookScript("OnVerticalScroll", syncRows)
    scroll:HookScript("OnSizeChanged", function() rebuild() end)

    layoutHeader()

    shell:HookScript("OnShow", function()
        selectKind(kind)
        C_Timer.After(0, rebuild)
    end)

    return shell
end

-- ── Learned ──────────────────────────────────────────────────────────────────
-- The catalogue, and the way into the four whitelists from it. Everything else
-- here asks you to already know what you want to track; this is the page for
-- when you don't, because the thing you're after has a name you can't spell and
-- an ID you can't look up.
--
-- Full panel width rather than split like the unit tabs: one list, not two, and
-- the four Add buttons a row carries need the room.
local LEARN_ROW_H  = 22
local LEARN_ICON_W = 18
-- Wide enough for the buttons to name their own destination. They cost more of
-- the row than a bare "NPC" would, but a button that says where it sends things
-- needs no column heading explaining that it does.
local LEARN_BTN_W  = 118

local function buildLearnedPanel(parent)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    local which   = "debuffs"
    local filter  = ""
    local list    = {}
    local rows    = {}
    local cols    = {}
    local rebuild, syncRows

    -- ── Recording ────────────────────────────────────────────────────────────
    local recordCB = createCheckbox(shell, "Record every aura I see on a nameplate", 320)
    recordCB:SetPoint("TOPLEFT", 10, -8)
    recordCB.OnChange = function(_, checked) auraRoot().learn = checked end
    attachTooltip(recordCB, "Record every aura I see on a nameplate", {
        "Scans nameplate auras every few seconds and records what it finds. This fills the list below.",
        "One row per spell name, ranks combined. Hover an icon to see every ID and unit it was seen on.",
        "Players are recorded as \"Player\"; NPCs by name, up to" .. Data.LEARNED_SOURCE_CAP .. " of them per spell.",
        "Capped at " .. Data.LEARNED_CAP .. "names per list.",
    })

    local clearBtn = flatButton(shell, "Clear list", 80, 20, "GameFontNormalSmall")
    clearBtn:SetPoint("TOPRIGHT", -10, -8)
    clearBtn:SetScript("OnClick", function()
        Data.ClearLearned(which)
        rebuild()
    end)

    -- ── Kind selector ────────────────────────────────────────────────────────
    local bar = CreateFrame("Frame", nil, shell)
    bar:SetHeight(22)
    bar:SetPoint("TOPLEFT", recordCB, "BOTTOMLEFT", 0, -8)
    bar:SetPoint("RIGHT", shell, "RIGHT", -10, 0)

    local kindTabs = {}

    local function selectKind(key)
        which = key
        for k, tab in pairs(kindTabs) do
            W.styleTab(tab, k == key)
        end
        rebuild()
    end

    -- Debuffs first, matching the unit tabs' left-hand column.
    local prev
    for _, def in ipairs({ { key = "debuffs", label = "Debuffs" },
                           { key = "buffs",   label = "Buffs"   } }) do
        local tab = createTab(bar, def.label, 72)
        tab:SetHeight(20)
        tab.text:SetFontObject("GameFontNormalSmall")
        if prev then tab:SetPoint("LEFT", prev, "RIGHT", 4, 0) else tab:SetPoint("LEFT", 0, 0) end
        tab:SetScript("OnClick", function() selectKind(def.key) end)
        kindTabs[def.key] = tab
        prev = tab
    end

    local searchBox = textBox(bar, 150, 20, nil, 40)
    searchBox:SetPoint("LEFT", prev, "RIGHT", 14, 0)
    setPlaceholder(searchBox, "search name, ID or source")
    searchBox.box:SetScript("OnTextChanged", function(self)
        filter = self:GetText() or ""
        rebuild()
    end)

    local countText = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    countText:SetPoint("LEFT", searchBox, "RIGHT", 12, 0)
    countText:SetPoint("RIGHT", clearBtn, "LEFT", -10, 0)
    countText:SetJustifyH("LEFT")
    countText:SetWordWrap(false)
    UI.tint(countText, C.textDim)

    -- ── Column header ────────────────────────────────────────────────────────
    local headerRow = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    headerRow:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", -4, -8)
    headerRow:SetPoint("RIGHT", shell, "RIGHT", -6, 0)
    headerRow:SetHeight(HEADER_H)
    applyBackdrop(headerRow, 1, C.panelDark, C.tabBorder)

    local function headerLabel(text)
        local fs = headerRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetJustifyH("LEFT")
        fs:SetText(text)
        UI.tint(fs, C.textWhite)
        return fs
    end
    local hSpell = headerLabel("Spell")
    local hFrom  = headerLabel("Learned from")
    local hIDs   = headerLabel("Seen as")

    -- ── Scrolling list ───────────────────────────────────────────────────────
    local listBox = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    listBox:SetPoint("TOPLEFT", headerRow, "BOTTOMLEFT", 0, -2)
    listBox:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -6, 8)
    applyBackdrop(listBox, 1, C.panelDeep, C.tabBorder)

    local scroll = CreateFrame("ScrollFrame", nil, listBox)
    scroll:SetPoint("TOPLEFT", 3, -3)
    scroll:SetPoint("BOTTOMRIGHT", -(W.scrollbarWidth + 5), 3)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(600, 1)
    scroll:SetScrollChild(content)

    local _, updateTrack = attachScrollTrack(scroll, listBox)

    local emptyText = listBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOPLEFT", 10, -12)
    emptyText:SetPoint("RIGHT", listBox, "RIGHT", -10, 0)
    emptyText:SetJustifyH("LEFT")
    UI.tint(emptyText, C.textDim)
    emptyText:Hide()

    -- Measured off the live width, same as the whitelist columns. "Seen as" is the
    -- only fixed one: it holds an ID and maybe a "+2", so a share of a wide window
    -- would only pad a short number. Spell and Learned from split what's left evenly
    -- — either can be the long one.
    local LEARN_IDS_W = 72
    local LEARN_GAP   = 10

    local function layout(w)
        cols.icon   = 6
        cols.name   = cols.icon + LEARN_ICON_W + 8
        cols.player = w - LEARN_BTN_W - 6
        cols.npc    = cols.player - LEARN_BTN_W - 6
        cols.ids    = cols.npc - LEARN_GAP - LEARN_IDS_W
        cols.idsW   = LEARN_IDS_W

        local text  = cols.ids - LEARN_GAP - cols.name
        cols.nameW  = math.max(70, math.floor((text - LEARN_GAP) / 2))
        cols.from   = cols.name + cols.nameW + LEARN_GAP
        cols.fromW  = math.max(60, cols.ids - LEARN_GAP - cols.from)
        cols.width  = w
    end
    layout(600)

    local function layoutHeader()
        for _, fs in ipairs({ hSpell, hFrom, hIDs }) do fs:ClearAllPoints() end
        hSpell:SetPoint("LEFT", cols.name + COL_INSET, 0); hSpell:SetWidth(cols.nameW)
        hFrom:SetPoint("LEFT", cols.from + COL_INSET, 0);  hFrom:SetWidth(cols.fromW)
        hIDs:SetPoint("LEFT", cols.ids + COL_INSET, 0);    hIDs:SetWidth(cols.idsW)
    end

    local function layoutRow(row)
        if row.laidOutFor == cols.width then return end
        row.laidOutFor = cols.width
        row:SetWidth(cols.width)
        for _, part in ipairs({ row.icon, row.iconHit, row.nameText, row.fromText,
                                row.idText, row.npcBtn, row.playerBtn }) do
            part:ClearAllPoints()
        end
        row.icon:SetPoint("LEFT", cols.icon, 0)
        row.iconHit:SetPoint("LEFT", cols.icon, 0)
        row.nameText:SetPoint("LEFT", cols.name, 0); row.nameText:SetWidth(cols.nameW)
        row.fromText:SetPoint("LEFT", cols.from, 0); row.fromText:SetWidth(cols.fromW)
        row.idText:SetPoint("LEFT", cols.ids, 0);    row.idText:SetWidth(cols.idsW)
        row.npcBtn:SetPoint("LEFT", cols.npc, 0)
        row.playerBtn:SetPoint("LEFT", cols.player, 0)
    end

    -- Whether this spell is already on that unit type's list for the kind being
    -- shown. Keyed on the lowercased name, which is exactly the key a by-name
    -- whitelist entry uses — so adding from here and typing the name by hand
    -- land on the same row rather than making two.
    local function alreadyOn(unitKey, key)
        local l = Data.AuraList(unitKey, which)
        return l and l[key] ~= nil
    end

    -- What this row would add, and under what key. Normally the name, so the
    -- entry catches every rank; the id instead when the name turns out to be
    -- shared by two different spells — see Data.AuraAddToken.
    local function addTokenFor(rec, fallbackKey)
        if not rec then return fallbackKey, fallbackKey, false end
        local ids = Data.LearnedIDs(rec)
        local token, byID = Data.AuraAddToken(rec.name or fallbackKey, rec.ids, ids[1])
        return token, (Data.AuraKeyFor(token)), byID
    end

    local function refreshAddButton(btn, unitKey, key)
        local on = alreadyOn(unitKey, key)
        btn.label:SetText(on and "On list" or btn.addLabel)
        btn.label:SetTextColor(unpack(on and C.textDim or C.textWhite))
        -- Enable/Disable rather than SetEnabled: the older pair has been on
        -- Button for every version of this client and reads the same.
        if on then btn:Disable() else btn:Enable() end
    end

    local function createRow(index)
        local row = CreateFrame("Frame", nil, content)
        row:SetSize(cols.width, LEARN_ROW_H)
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)  -- re-anchored by syncRows

        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints(row)
        stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
        row.stripe = stripe

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(LEARN_ICON_W, LEARN_ICON_W)
        row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        row.iconHit = CreateFrame("Frame", nil, row)
        row.iconHit:SetSize(LEARN_ICON_W, LEARN_ICON_W)
        row.iconHit:EnableMouse(true)
        row.iconHit:SetScript("OnEnter", function(self)
            local rec = row.rec
            if not rec then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(rec.name or row.key, 1, 1, 1)
            local from = Data.LearnedSources(rec)
            if #from > 0 then
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("Seen on:", 1, 1, 1)
                for _, source in ipairs(from) do
                    GameTooltip:AddLine(source, 0.75, 0.75, 0.75)
                end
                if (rec.npcN or 0) >= Data.LEARNED_SOURCE_CAP then
                    GameTooltip:AddLine("(stopped naming NPCs after " .. Data.LEARNED_SOURCE_CAP .. ")",
                        0.5, 0.5, 0.5, true)
                end
            end

            local ids = Data.LearnedIDs(rec)
            if #ids > 0 then
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("Seen as:", 1, 1, 1)
                for _, id in ipairs(ids) do
                    GameTooltip:AddLine(tostring(id), 0.75, 0.75, 0.75)
                end
            end
            GameTooltip:AddLine(" ")
            if row.addByID then
                GameTooltip:AddLine(("Several spells share this name, so this adds ID %s instead of the name."):format(tostring(row.addToken)),
                    1, 0.82, 0, true)
            else
                GameTooltip:AddLine("Adds by name, so it catches every rank above. Type a single ID into the list by hand to match only that one.",
                    0.75, 0.75, 0.75, true)
            end
            GameTooltip:Show()
        end)
        row.iconHit:SetScript("OnLeave", function() GameTooltip:Hide() end)

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.nameText:SetJustifyH("LEFT")
        UI.tint(row.nameText, C.textWhite)

        row.fromText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.fromText:SetJustifyH("LEFT")
        row.fromText:SetWordWrap(false)
        UI.tint(row.fromText, C.textGrey)

        row.idText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.idText:SetJustifyH("LEFT")
        row.idText:SetWordWrap(false)
        UI.tint(row.idText, C.textGrey)

        local function addButton(unitKey, label)
            local btn = flatButton(row, label, LEARN_BTN_W, 16, "GameFontNormalSmall")
            btn.addLabel = label
            btn:SetScript("OnClick", function(self)
                if not row.key then return end
                -- By name, so the entry catches every rank under it — which is
                -- what picking this row means. The exception is a name two
                -- different spells answer to, where the name cannot say which
                -- you meant and the id goes on instead.
                Data.AddAura(unitKey, which, row.addToken or row.key)
                refreshAddButton(self, unitKey, row.addKey or row.key)
                apply()
            end)
            return btn
        end

        row.npcBtn    = addButton("enemyNPC",    "Add to Enemy NPC")
        row.playerBtn = addButton("enemyPlayer", "Add to Enemy Player")

        rows[index] = row
        return row
    end

    local function bindRow(row, item, dataIndex)
        layoutRow(row)
        row.key = item.key
        row.rec = item.rec
        row.stripe:SetVertexColor(0.14, 0.15, 0.23, (dataIndex % 2 == 0) and 0.55 or 0.20)

        row.icon:SetTexture(item.rec.icon or QUESTION_MARK)
        row.nameText:SetText(item.rec.name or item.key)

        local ids = Data.LearnedIDs(item.rec)
        if #ids == 0 then
            row.idText:SetText("—")
        elseif #ids == 1 then
            row.idText:SetText(tostring(ids[1]))
        else
            row.idText:SetText(ids[1] .. "  +" .. (#ids - 1))
        end

        -- First plus a count, not the whole list: the column is one line and the
        -- rest are a hover away on the icon.
        local from = Data.LearnedSources(item.rec)
        if #from == 0 then
            row.fromText:SetText("—")
        elseif #from == 1 then
            row.fromText:SetText(from[1])
        else
            row.fromText:SetText(from[1] .. "  +" .. (#from - 1))
        end

        row.addToken, row.addKey, row.addByID = addTokenFor(item.rec, item.key)
        refreshAddButton(row.npcBtn,    "enemyNPC",    row.addKey)
        refreshAddButton(row.playerBtn, "enemyPlayer", row.addKey)
    end

    syncRows = function()
        local offset  = scroll:GetVerticalScroll() or 0
        local first   = math.floor(offset / LEARN_ROW_H)
        local visible = math.ceil((scroll:GetHeight() or 0) / LEARN_ROW_H) + 2

        for i = 1, visible do
            local row = rows[i] or createRow(i)
            local dataIndex = first + i
            local item = list[dataIndex]
            if item then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -((dataIndex - 1) * LEARN_ROW_H))
                bindRow(row, item, dataIndex)
                row:Show()
            else
                row.key, row.rec = nil, nil
                row:Hide()
            end
        end
        for i = visible + 1, #rows do
            rows[i].key, rows[i].rec = nil, nil
            rows[i]:Hide()
        end
    end

    rebuild = function()
        local usable = scroll:GetWidth() or 0
        if usable > 20 and math.abs(usable - cols.width) > 0.5 then
            layout(usable)
            layoutHeader()
            content:SetWidth(usable)
        end

        list = Data.SortedLearned(which, filter)
        content:SetHeight(math.max(#list * LEARN_ROW_H, 1))

        local bucket = Data.LearnedBucket(which)
        local total  = bucket and bucket.n or 0
        countText:SetText(#list == total
            and (total .. " seen")
            or (#list .. " of " .. total .. " seen"))

        emptyText:SetText(total == 0
            and "Nothing recorded yet. Auras are recorded as you meet them."
            or "Nothing matches that.")
        emptyText:SetShown(#list == 0)
        syncRows()
        updateTrack()
    end

    scroll:HookScript("OnVerticalScroll", syncRows)
    scroll:HookScript("OnSizeChanged", function() rebuild() end)

    layoutHeader()

    -- Same hook the whitelist columns register: the engine calls it when it has
    -- written something down, which for this list is most of what it does.
    local pending = false
    auraColumns[#auraColumns + 1] = function()
        if pending or not shell:IsShown() then return end
        pending = true
        C_Timer.After(1, function()
            pending = false
            if shell:IsShown() then rebuild() end
        end)
    end

    shell:HookScript("OnShow", function()
        recordCB:SetChecked(auraRoot().learn ~= false)
        selectKind(which)
        -- The list's geometry isn't final on the frame it's first shown, so take
        -- a second pass once the layout has settled.
        C_Timer.After(0, rebuild)
    end)

    return shell
end

-- ── Spells ───────────────────────────────────────────────────────────────────
-- The two ways of finding out what there is to track, under one tab.
--
-- Library is the duration library's own roster: complete from the first login,
-- and the only one of the two that can tell you how long anything lasts. Seen
-- is what this install has actually watched land — the only one that knows who
-- wears what, and the only one that reaches spells the 1.12 tables never had.
--
-- Both end in the same two Add buttons, so which page you found something on
-- makes no difference to where it goes.
local function buildSpellsPanel(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { barHeight = 22, hidden = true })
    addSubTab("library", "Library", 90, buildLibraryPanel)
    addSubTab("seen",    "Seen",    76, buildLearnedPanel)
    selectSubTab(panel, "library")
    return panel
end

-- What the events switch is for. The one-liner sits under the checkbox because
-- that setting is off by default on NPCs and on by default on players, and a
-- switch whose default flips between tabs has to say why somewhere you can't
-- miss. The rest is a hover away: it's the reasoning, and reasoning costs rows
-- that the two lists below need more.
local AURA_EVENTS_TITLE = "Work missing auras out from events"

local AURA_EVENTS_HELP = {
    enemyPlayer = {
        tip = {
            "Classic Era never reports a hostile player's buffs. Without this they can't show at all.",
            "With this on, the addon reads them from the combat log instead.",
            "It can miss an aura applied before the plate came into view, or one that expired out of range. A real aura always wins.",
            "Durations come from the addon's 1.12 table. Set an Override on a spell it doesn't know.",
        },
    },
    enemyNPC = {
        tip = {
            "Rarely needed: NPC debuffs are read from the unit correctly.",
            "Useful for buffs NPCs give themselves, which the game doesn't report.",
            "Durations come from the addon's 1.12 table, creature abilities included. Set an Override on a spell it doesn't know.",
        },
    },
}

-- ── One unit type ────────────────────────────────────────────────────────────
-- Two pages of two columns. Debuffs on the left of both because that's the row
-- nearest the health bar by default, so the page reads bottom-up the way the
-- plate does.
--
-- Split into pages because the halves are used at completely different times:
-- the look settings are a wall of numbers you set once, the whitelist is a list
-- you return to whenever you meet something new. Sharing one column meant the
-- list — the part that needs the height — got whatever ten rows of steppers left.
local function splitAuraColumns(shell, def, buildColumn, below)
    local left  = buildColumn(shell, def.key, "debuffs", "Debuffs")
    local right = buildColumn(shell, def.key, "buffs",   "Buffs")

    if below then
        left:SetPoint("TOPLEFT", below, "BOTTOMLEFT", 0, -10)
    else
        left:SetPoint("TOPLEFT", shell, "TOPLEFT", 10, -8)
    end
    left:SetPoint("BOTTOMRIGHT", shell, "BOTTOM", -7, 8)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 14, 0)
    right:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -10, 8)

    local divider = shell:CreateTexture(nil, "ARTWORK")
    divider:SetTexture("Interface\\Buttons\\WHITE8x8")
    UI.tintTexture(divider, C.tabBorder)
    divider:SetPoint("TOPLEFT", left, "TOPRIGHT", 6, 0)
    divider:SetPoint("BOTTOMRIGHT", left, "BOTTOMRIGHT", 7, 0)

    return left, right
end

-- The events switch heads this page rather than the other one because it is a
-- tracking setting: it decides what gets FOUND, not what the icons look like.
local function buildAuraTrackingPage(parent, def)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    local function u() return auraUnit(def.key) end
    local help = AURA_EVENTS_HELP[def.key] or AURA_EVENTS_HELP.enemyNPC

    local eventsCB = createCheckbox(shell, "Work missing auras out from cast and combat log events", 400)
    eventsCB:SetPoint("TOPLEFT", 10, -8)
    eventsCB.OnChange = function(_, checked) u().fromEvents = checked; apply() end
    -- The one-line "is this worth turning on here" verdict leads the tooltip, so
    -- the answer is the first thing read rather than the last.
    attachTooltip(eventsCB, AURA_EVENTS_TITLE, help.tip)

    local left, right = splitAuraColumns(shell, def, buildAuraTrackColumn, eventsCB)

    -- ── Clear ────────────────────────────────────────────────────────────────
    -- Right-aligned on the events row, as far from the Add buttons under them as
    -- the page allows. Both lists ship filled — see NameplateSeed.lua — so the
    -- one thing somebody who wants to build their own from nothing needs is a way
    -- out of sixty entries that isn't sixty clicks on X.
    --
    -- Each button is over the column it empties: Buffs on the right, Debuffs on
    -- its left, matching the columns underneath.
    local function clearButton(label, which, column)
        local btn = flatButton(shell, label, 112, 20, "GameFontNormalSmall")
        btn:SetScript("OnClick", function()
            local total = 0
            for _ in pairs(Data.AuraList(def.key, which) or {}) do total = total + 1 end
            UI.showConfirmPopup({
                title       = label,
                message     = "Remove all " .. total .. " tracked "
                    .. which .. " for " .. (def.label or "this unit type")
                    .. ", and the groups they're sorted into?\n\nSpecial buff frames are kept.\n\nThis cannot be undone.",
                confirmText = "Clear",
                onConfirm   = function()
                    Data.ClearAuraList(def.key, which)
                    column.Refresh()
                    apply()
                end,
            })
        end)
        return btn
    end

    local clearBuffs   = clearButton("Clear All Buffs",   "buffs",   right)
    local clearDebuffs = clearButton("Clear All Debuffs", "debuffs", left)

    -- ── Restore ──────────────────────────────────────────────────────────────
    -- The way back from the two beside it, and from any amount of drift. One
    -- button for both lists rather than one each: the shipped headings and frame
    -- assignments span the pair — the CC frame takes debuffs and Stance takes
    -- buffs — so half a restore would be a setup that never shipped. It also
    -- keeps the row to three buttons, which is what fits at the minimum width.
    local restoreBtn = flatButton(shell, "Restore Defaults", 112, 20, "GameFontNormalSmall")
    restoreBtn:SetScript("OnClick", function()
        UI.showConfirmPopup({
            title       = "Restore default auras",
            message     = "Put the buff and debuff lists for "
                .. (def.label or "this unit type")
                .. "back to the defaults?\n\nThis replaces both lists and their groups; anything you added or moved is lost. Special buff frames stay, and deleted ones the defaults need come back.\n\nThis cannot be undone.",
            confirmText = "Restore",
            onConfirm   = function()
                Data.RestoreAuraDefaults(def.key)
                left.Refresh()
                right.Refresh()
                apply()
            end,
        })
    end)

    -- Left of the pair, not among them: the two Clears read as a set and this is
    -- the opposite of what they do.
    --
    -- All three off the shell rather than off the checkbox beside them: the label
    -- below is anchored to these, and anchoring these back to it would be a
    -- circle for the layout engine to complain about.
    clearBuffs:SetPoint("TOPRIGHT", shell, "TOPRIGHT", -10, -8)
    clearDebuffs:SetPoint("RIGHT", clearBuffs, "LEFT", -6, 0)
    restoreBtn:SetPoint("RIGHT", clearDebuffs, "LEFT", -6, 0)

    -- The label stops where the buttons start rather than running under them at
    -- the minimum window width: it is a whole sentence and these three take 350px
    -- off the row. Truncated rather than wrapped, since a second line would push
    -- into the lists below.
    eventsCB.text:SetPoint("RIGHT", restoreBtn, "LEFT", -10, 0)
    eventsCB.text:SetJustifyH("LEFT")
    eventsCB.text:SetWordWrap(false)

    shell:HookScript("OnShow", function()
        eventsCB:SetChecked(u().fromEvents and true or false)
        left.Refresh()
        right.Refresh()
        -- Neither column's geometry is final on the frame it is first shown, so
        -- the lists don't yet know how tall they are. Same deferred re-fit the
        -- NPC list and makeScrollPanel both use.
        C_Timer.After(0, function()
            left.Refresh()
            right.Refresh()
        end)
    end)

    return shell
end

local function buildAuraLookPage(parent, def)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    -- Heads this page rather than the tracking one because it changes where the
    -- icons GO, not what gets found — and it spans the pair, so it belongs above
    -- both columns rather than inside either.
    local function u() return auraUnit(def.key) end

    local combineCB = createCheckbox(shell, "Put buffs and debuffs on one row", 400)
    combineCB:SetPoint("TOPLEFT", 10, -8)
    combineCB.OnChange = function(_, checked) u().combine = checked; apply() end
    attachTooltip(combineCB, "Put buffs and debuffs on one row", {
        "One row above the health bar instead of two. Debuffs come first, so when the cap cuts the row off, a buff is dropped.",
        "The row uses the Debuffs column's look settings; the Buffs column's look settings are ignored.",
        "Each column still decides what it tracks (\"Show these above the health bar\", \"Only mine\").",
        "The Magic border still comes from Buffs and only marks buffs.",
        "Special buff frames are unaffected.",
    })

    local left, right = splitAuraColumns(shell, def, buildAuraLookColumn, combineCB)

    shell:HookScript("OnShow", function()
        combineCB:SetChecked(u().combine and true or false)
        left.Refresh()
        right.Refresh()
    end)

    return shell
end

-- Which of the two pages was last open, remembered across the unit types rather
-- than per tab: switching from Enemy NPCs to Enemy Players is almost always to
-- compare the same thing, and landing back on page one every time would undo
-- the comparison you were making.
local auraSection = "tracking"

local AURA_SECTIONS = {
    { key = "tracking",   label = "Aura Tracking", width = 106, build = buildAuraTrackingPage },
    { key = "appearance", label = "Appearance",    width =  96, build = buildAuraLookPage     },
    -- Last: it is about where a handful of the entries on the first page go, so
    -- it reads as a refinement of that page rather than a third way in.
    { key = "special",    label = "Special Buffs", width = 104, build = buildSpecialPage      },
}

local function buildAuraUnitPanel(parent, def)
    local shell = CreateFrame("Frame", nil, parent)
    shell:SetAllPoints()
    shell:Hide()

    local bar = CreateFrame("Frame", nil, shell, "BackdropTemplate")
    bar:SetHeight(22)
    bar:SetPoint("TOPLEFT", 4, -4)
    bar:SetPoint("RIGHT", shell, "RIGHT", -4, 0)
    applyBackdrop(bar, 1, C.panelDark)

    local content = CreateFrame("Frame", nil, shell)
    content:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -2)
    content:SetPoint("BOTTOMRIGHT", shell, "BOTTOMRIGHT", -4, 2)

    shell.subTabs, shell.subPanels = {}, {}

    local prev
    for _, sec in ipairs(AURA_SECTIONS) do
        local tab = createTab(bar, sec.label, sec.width)
        tab:SetHeight(18)
        tab.text:SetFontObject("GameFontNormalSmall")
        if prev then
            tab:SetPoint("LEFT", prev, "RIGHT", 4, 0)
        else
            tab:SetPoint("LEFT", 4, 0)
        end
        tab:SetScript("OnClick", function()
            auraSection = sec.key
            selectSubTab(shell, sec.key)
        end)
        shell.subTabs[sec.key]   = tab
        shell.subPanels[sec.key] = function() return sec.build(content, def) end
        prev = tab
    end

    shell:HookScript("OnShow", function()
        setAuraPreview(def.key)
        -- Follow whatever the other unit type was last showing. Guarded, or
        -- every show would re-resolve (and therefore build) the page.
        if shell.activeSubTab ~= auraSection then selectSubTab(shell, auraSection) end
    end)

    -- Covers every way out, not just the sub-tab buttons: OnHide also fires when
    -- an ancestor goes — leaving the module's tab, or closing the window — and
    -- those must switch the preview off too. Switching sub-tabs hides the old
    -- panel before showing the new one, so the nil never lands on top of the
    -- other type's preview.
    shell:HookScript("OnHide", function() setAuraPreview(nil) end)

    selectSubTab(shell, auraSection)
    return shell
end

-- ── Boss mods ────────────────────────────────────────────────────────────────
-- The fifth icon strip, and the only one this addon doesn't feed itself. DBM and
-- BigWigs both run a countdown for the mechanic you're waiting on and can say
-- which unit it's about; where they do, the bar becomes an icon on that plate.
--
-- Form-built rather than hand-laid like the aura pages, because it's a run of
-- switches and numbers rather than a list you add to.
local function bossData()
    local t = npData()
    t.bossMods = t.bossMods or {}
    return t.bossMods
end

local function auraGrowthOptions()
    local out = {}
    for _, e in ipairs(Data.AURA_GROWTHS) do
        out[#out + 1] = { value = e.value, label = e.label }
    end
    return out
end

local function bossModsContent(form)
    local function b() return bossData() end

    form:header("Boss mod timers", "A strip off the health bar's top left corner, showing your boss mod's timers on the nameplate of the unit they belong to (e.g. each Horseman's Shield Wall on that Horseman).")
    form:check("Show boss mod timers on nameplates",
        function() return b().enabled ~= false end,
        function(v) b().enabled = v end, nil,
        "Only draws what your boss mod announces; empty without DBM or BigWigs.")

    form:header("DBM options", "Newer DBM builds name the unit a timer belongs to. Only those timers can go on a nameplate.")
    form:check("Turn DBM timer bars into nameplate icons",
        function() return b().dbm ~= false end,
        function(v) b().dbm = v end)

    form:header("BigWigs options", "BigWigs' nameplate bars carry their unit.")
    form:check("Turn BigWigs nameplate bars into icons",
        function() return b().bigwigs ~= false end,
        function(v) b().bigwigs = v end, nil,
        "Ordinary BigWigs bars have no unit, so they aren't shown. Older BigWigs builds may lack nameplate bars.")

    form:header("Icons", "Size and placement of the strip. It's pinned to the bar's top left, so growing left runs into empty space.")
    form:stepper("Icon size", 8, 64,
        function() return b().size end,
        function(v) b().size = v end, "px", 1)
    form:stepper("Spacing", 0, 20,
        function() return b().spacing end,
        function(v) b().spacing = v end, "px", 1)
    form:stepper("Most icons at once", 1, 10,
        function() return b().max end,
        function(v) b().max = v end, nil, 1)
    form:dropdown("Growth", auraGrowthOptions(),
        function() return Data.AuraGrowth(b().growth) end,
        function(v) b().growth = v end, 220)
    form:stepper("Nudge X", -200, 200,
        function() return b().x end,
        function(v) b().x = v end, "px", 1)
    form:stepper("Nudge Y", -100, 100,
        function() return b().y end,
        function(v) b().y = v end, "px", 1)

    form:header("Countdown")
    form:check("Show the time remaining",
        function() return b().showTimer ~= false end,
        function(v) b().showTimer = v end)
    form:stepper("Countdown size", 6, 24,
        function() return b().timerSize end,
        function(v) b().timerSize = v end, "px", 1)
    form:stepper("Border thickness", 0, 4,
        function() return b().borderSize end,
        function(v) b().borderSize = v end, "px", 1)
    form:color("Border color", function()
        local t = b()
        t.borderColor = t.borderColor or { 0, 0, 0 }
        return t.borderColor
    end)
end

local function buildAurasPanel(parent)
    local panel = CreateFrame("Frame", nil, parent)
    panel:SetAllPoints()

    local master = createCheckbox(panel, "Enable aura tracking on nameplates", 320)
    master:SetPoint("TOPLEFT", 12, -6)
    master.OnChange = function(_, checked) auraRoot().enabled = checked; apply() end

    -- Sits with the master rather than on either unit tab: the plates it is about
    -- are friendly players, and those borrow the Enemy Players lists rather than
    -- having a tab of their own — a switch about them filed under "Enemy Players"
    -- would read as a mistake.
    local nameOnly = createCheckbox(panel, "Hide them on players shown as a name only", 320,
        { "Hides aura icons on players shown as a name only (see \"Show only their name, with no bar\" on the Enemy Player tab).",
          "Auras are still tracked, so they reappear at once if the full plate comes back." })
    nameOnly:SetPoint("TOPLEFT", master, "BOTTOMLEFT", 0, -2)
    nameOnly.OnChange = function(_, checked) auraRoot().hideNameOnly = checked; apply() end

    -- Synced both here and on OnShow: this panel is built already visible (it's
    -- resolved on the way into being shown), so the OnShow that re-syncs it on
    -- every later visit never fires for the first one.
    local function syncMaster()
        master:SetChecked(auraRoot().enabled ~= false)
        nameOnly:SetChecked(auraRoot().hideNameOnly ~= false)
    end

    local bar = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    bar:SetHeight(24)
    bar:SetPoint("TOPLEFT", nameOnly, "BOTTOMLEFT", -6, -6)
    bar:SetPoint("RIGHT", panel, "RIGHT", -6, 0)
    applyBackdrop(bar, 1, C.panelDark)

    local content = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    content:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -2)
    content:SetPoint("BOTTOMRIGHT", -6, 6)
    applyBackdrop(content, 1, C.panelDeep)

    -- A second, nested tab strip rather than three more entries on the module's
    -- own sub-bar: that bar is full at the window's minimum width, and the first
    -- two of these are one page shown twice over anyway.
    panel.subTabs, panel.subPanels = {}, {}

    local defs = {}
    for _, def in ipairs(Data.AURA_UNITS) do
        defs[#defs + 1] = {
            key   = def.key,
            label = def.label,
            width = 110,
            build = function() return buildAuraUnitPanel(content, def) end,
        }
    end
    -- Last, and set apart by being last: the two before it are where you say
    -- what to show, and this is where you find out what there is to ask for.
    defs[#defs + 1] = {
        key   = "spells",
        label = "Spells",
        width = 90,
        build = function() return buildSpellsPanel(content) end,
    }
    -- And then the one strip on the plate that isn't fed from these lists at
    -- all. It lives here because it is icons on a nameplate and this is the tab
    -- for those; its own enable switch is on the page, not the master above,
    -- since that one says "aura tracking" and means it.
    defs[#defs + 1] = {
        key   = "bossmods",
        label = "Boss mods",
        width = 96,
        build = function()
            local page = formPanel(content, bossModsContent)
            -- Stand-in timers on every plate while this page is open, the same
            -- as each aura tab does for its own rows. OnHide covers every way
            -- out, not just the tab buttons: it fires when an ancestor goes too,
            -- so leaving the module's tab or closing the window switches the
            -- fake icons off as well.
            page:HookScript("OnShow", function() setBossPreview(true)  end)
            page:HookScript("OnHide", function() setBossPreview(false) end)
            return page
        end,
    }

    local prev
    for _, def in ipairs(defs) do
        local tab = createTab(bar, def.label, def.width)
        tab:SetHeight(20)
        tab.text:SetFontObject("GameFontNormalSmall")
        if prev then
            tab:SetPoint("LEFT", prev, "RIGHT", 4, 0)
        else
            tab:SetPoint("LEFT", 4, 0)
        end
        tab:SetScript("OnClick", function() selectSubTab(panel, def.key) end)
        panel.subTabs[def.key]   = tab
        panel.subPanels[def.key] = def.build
        prev = tab
    end

    panel:HookScript("OnShow", syncMaster)
    syncMaster()

    selectSubTab(panel, Data.AURA_UNITS[1].key)
    return panel
end

-- ── Search ───────────────────────────────────────────────────────────────────
-- The module has grown past finding a setting by opening tabs until you spot it.
-- Every form-built tab is a run of `form:` calls and nothing else, so the index
-- is built by replaying those calls against a recorder that creates no frames
-- and just writes down what it was asked for. The list of settings and the
-- panels showing them are therefore the same list and can't drift apart.
--
-- The aura whitelists and NPC list are deliberately outside it: both are
-- hand-built editors for things you add, not runs of labelled settings. Boss
-- mods is in, despite sharing a tab with the aura lists, because it IS a run of
-- labelled settings — and it's the page nobody would look for behind "Auras".
local SEARCH_SOURCES = {
    -- The five pages of the General tab, all under its name: the section
    -- captions come from their own headers and already say which page.
    { tab = "General",      fill = appearanceContent  },
    { tab = "General",      fill = fontsContent       },
    { tab = "General",      fill = iconsContent       },
    { tab = "General",      fill = totContent         },
    { tab = "General",      fill = engineContent      },
    -- And the five of each unit tab. Written out rather than looped so each
    -- line names the page it indexes, the same as the General block above.
    { tab = "Enemy NPC",    fill = function(form) unitAppearance(form, ENEMY_NPC) end },
    { tab = "Enemy NPC",    fill = function(form) unitNameLevel(form, ENEMY_NPC)  end },
    { tab = "Enemy NPC",    fill = function(form) unitHealthText(form, ENEMY_NPC) end },
    { tab = "Enemy NPC",    fill = function(form) unitCastBar(form, ENEMY_NPC)    end },
    { tab = "Enemy NPC",    fill = function(form) unitTot(form, ENEMY_NPC)        end },
    { tab = "Enemy Player", fill = function(form) unitAppearance(form, ENEMY_PLAYER) end },
    { tab = "Enemy Player", fill = function(form) unitNameLevel(form, ENEMY_PLAYER)  end },
    { tab = "Enemy Player", fill = function(form) unitHealthText(form, ENEMY_PLAYER) end },
    { tab = "Enemy Player", fill = function(form) unitCastBar(form, ENEMY_PLAYER)    end },
    { tab = "Enemy Player", fill = function(form) unitTot(form, ENEMY_PLAYER)        end },
    -- The Coloring tab's pages under the one name: the section caption comes
    -- from their own headers, which already say which page it is.
    { tab = "Coloring",     fill = threatContent      },
    { tab = "Coloring",     fill = armorContent       },
    { tab = "Coloring",     fill = indicatorContent   },
    { tab = "Target",       fill = targetContent      },
    { tab = "Boss mods",    fill = bossModsContent    },
}

-- Re-syncs the results on screen, set by the search panel to its own rebuild.
-- Declared here rather than there because the replayed controls below close
-- over it: one setting can switch another off — the two coloring switches do —
-- and in here, unlike on the pages themselves, both can be on screen at once.
local refreshResults = function() end

-- Rebuilding a recorded entry is the same call the panel made, so each kind
-- keeps its arguments by name rather than as a positional list — several of
-- them are optional and a table with holes in it can't be unpacked safely.
local REPLAY = {
    check    = function(form, e)
        form:check(e.label, e.a.get, e.a.set, function(v)
            if e.a.onChange then e.a.onChange(v) else apply() end
            refreshResults()
        end, e.a.desc)
    end,
    stepper  = function(form, e) form:stepper(e.label, e.a.min, e.a.max, e.a.get, e.a.set, e.a.suffix, e.a.step, e.a.desc) end,
    dropdown = function(form, e) form:dropdown(e.label, e.a.options, e.a.get, e.a.set, e.a.width, e.a.desc) end,
    media    = function(form, e) form:media(e.label, e.a.kind, e.a.fallback, e.a.get, e.a.set, e.a.width, e.a.desc) end,
    color    = function(form, e) form:color(e.label, e.a.getTbl, e.a.desc) end,
}

-- What one replayed control occupies, so a result row can be sized before the
-- control inside it has been laid out. These match createCheckbox's row height
-- and form:row's, which is the only thing either kind ever produces.
local ENTRY_H = { check = 20, stepper = 22, dropdown = 22, media = 22, color = 22 }

-- Space above each control for the "which tab, which section" caption.
local CAPTION_H = 15

local function newRecorder(tab, out)
    local rec = {}

    local function add(kind, label, a)
        out[#out + 1] = { kind = kind, label = label, a = a, tab = tab, section = rec.section }
    end

    -- Headers aren't results in their own right; they're what tells you where a
    -- result you got lives, so the last one seen is carried onto every entry
    -- after it. Notes are prose about a setting rather than a setting.
    function rec:header(text) self.top = text; self.section = text end
    function rec:subheader(text)
        self.section = self.top and (self.top .. " > " .. text) or text
    end
    function rec:note() end
    function rec:refresh() end
    -- Buttons do something rather than store something, so there is nothing for
    -- a search result to show or set — same reason notes are skipped.
    function rec:button() end

    function rec:check(label, get, set, onChange, desc)
        add("check", label, { get = get, set = set, onChange = onChange, desc = desc })
    end
    function rec:stepper(label, min, max, get, set, suffix, step, desc)
        add("stepper", label, { min = min, max = max, get = get, set = set, suffix = suffix, step = step, desc = desc })
    end
    function rec:dropdown(label, options, get, set, width, desc)
        add("dropdown", label, { options = options, get = get, set = set, width = width, desc = desc })
    end
    function rec:media(label, kind, fallback, get, set, width, desc)
        add("media", label, { kind = kind, fallback = fallback, get = get, set = set, width = width, desc = desc })
    end
    function rec:color(label, getTbl, desc)
        add("color", label, { getTbl = getTbl, desc = desc })
    end

    return rec
end

-- Built on the first search rather than at load: it costs a full pass over every
-- panel's declarations, and most sessions never open this tab.
local ENTRIES

local function collectEntries()
    if ENTRIES then return ENTRIES end
    ENTRIES = {}
    for _, src in ipairs(SEARCH_SOURCES) do
        src.fill(newRecorder(src.tab, ENTRIES))
    end
    for _, e in ipairs(ENTRIES) do
        -- One lowercased string per entry, matched with a plain (non-pattern)
        -- find: typing "color (" or "%" shouldn't blow up as a Lua pattern.
        e.haystack = (e.tab .. " " .. (e.section or "") .. " " .. e.label):lower()
    end
    return ENTRIES
end

-- Enough to be worth scrolling, few enough that a one-letter search can't build
-- a hundred controls in a single frame (the "script ran too long" trap the lazy
-- tab building elsewhere exists to avoid).
local RESULT_CAP = 40

local function buildSearchPanel(parent)
    local panel = CreateFrame("Frame", nil, parent)
    panel:SetAllPoints()

    local searchLbl = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    searchLbl:SetPoint("TOPLEFT", 14, -14)
    searchLbl:SetText("Search settings:")
    UI.tint(searchLbl, C.textGrey)

    local countText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.tint(countText, C.textDim)

    local rebuild

    local searchBox = textBox(panel, 240, 22, nil, 40)
    searchBox:SetPoint("LEFT", searchLbl, "RIGHT", 8, 0)
    -- Filters as you type, like the NPC list's own search: the index is a few
    -- hundred short strings, so a pass over it per keystroke is free, and only
    -- the handful of matches ever become frames.
    searchBox.box:SetScript("OnTextChanged", function() rebuild() end)

    countText:SetPoint("LEFT", searchBox, "RIGHT", 12, 0)

    local box = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    box:SetPoint("TOPLEFT", searchLbl, "BOTTOMLEFT", -6, -12)
    box:SetPoint("BOTTOMRIGHT", -8, 8)
    applyBackdrop(box, 1, C.panelDeep)

    local shell, content, refit = makeScrollPanel(box)
    shell:Show()

    local emptyText = content:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    emptyText:SetPoint("TOPLEFT", 14, -14)
    emptyText:SetWidth(ROW_W); emptyText:SetJustifyH("LEFT")
    UI.tint(emptyText, C.textDim)

    -- One control per entry for the life of the window, created the first time
    -- that entry matches something. Typing narrows and widens constantly, so
    -- rebuilding the matches from scratch each keystroke would leak a control
    -- per keystroke — frames can't be destroyed once made.
    local function ensureRow(e)
        if e.row then return e.row end

        local row = CreateFrame("Frame", nil, content)
        row:SetSize(ROW_W, CAPTION_H + (ENTRY_H[e.kind] or 22))

        local caption = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        caption:SetPoint("TOPLEFT", 0, 0)
        caption:SetText(e.section and (e.tab .. "  ›  " .. e.section) or e.tab)
        UI.tint(caption, C.red)

        -- Flush inside its own container rather than indented like a page, and
        -- clear of the caption above it.
        local form = newForm(row, 0, CAPTION_H)
        REPLAY[e.kind](form, e)

        e.row, e.form = row, form
        return row
    end

    rebuild = function()
        local query = (searchBox.box:GetText() or ""):lower():match("^%s*(.-)%s*$")
        local entries = collectEntries()

        local matched = {}
        if query ~= "" then
            for _, e in ipairs(entries) do
                if e.haystack:find(query, 1, true) then matched[#matched + 1] = e end
            end
        end

        local shown = math.min(#matched, RESULT_CAP)
        local live, prev = {}, nil
        for i = 1, shown do
            local e = matched[i]
            local row = ensureRow(e)
            live[e] = true
            row:ClearAllPoints()
            if prev then
                row:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, -12)
            else
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 14, -14)
            end
            row:Show()
            e.form:refresh()
            prev = row
        end

        -- Unanchored as well as hidden: the scroll panel measures its content by
        -- the lowest child edge, and a hidden row left anchored still has one.
        for _, e in ipairs(entries) do
            if e.row and not live[e] then
                e.row:Hide()
                e.row:ClearAllPoints()
            end
        end

        if query == "" then
            countText:SetText("")
            emptyText:SetText("Type part of a setting's name, like \"font\", \"cast\", \"threat\" or \"opacity\". Matches from every tab show here and can be changed directly.")
        elseif #matched == 0 then
            countText:SetText("")
            emptyText:SetText("Nothing matches. Aura whitelists, the NPC List and Specific Unit aren't searchable.")
        elseif #matched > shown then
            countText:SetText(("first %d of %d"):format(shown, #matched))
            emptyText:SetText("")
        else
            countText:SetText(#matched == 1 and "1 setting" or (#matched .. " settings"))
            emptyText:SetText("")
        end
        emptyText:SetShown(emptyText:GetText() ~= "")

        refit()
    end
    refreshResults = rebuild

    -- Re-syncs whatever is on screen against the current profile, the same as
    -- every other tab's OnShow — a result left showing from last time would
    -- otherwise still be displaying the values of a profile you've since left.
    panel:HookScript("OnShow", function()
        rebuild()
        -- Same reason the other lists defer a second pass: the scroll panel's
        -- geometry isn't final on the frame it's first shown.
        C_Timer.After(0, refit)
    end)

    rebuild()
    return panel
end

-- ── Top-level Nameplates tab ─────────────────────────────────────────────────
local SUB_TAB_H   = 22
local SUB_ROW_PAD = 3
-- Padding above and below the single row.
local SUB_BAR_H   = SUB_TAB_H + SUB_ROW_PAD * 2
-- Inset at each end of the bar, and between neighbouring tabs.
local SUB_TAB_INSET = 4
local SUB_TAB_GAP   = 3
-- Extra breathing room before Search, which is the one entry on the bar that
-- isn't a settings page. It used to say so by being anchored off on its own with
-- everything else packed left; now that the row fills the bar there is no "off
-- on its own" left, so the gap has to carry that on its own.
local SUB_SEARCH_GAP = 12

local function buildNameplatesShell(parent)
    -- Shared shell, but this tab lays its own tabs out (see layoutTabs below),
    -- so addSubTab's left-to-right chaining is deliberately not used here — only
    -- the taller bar the two-line-free single row needs.
    local panel, subBar, subContent = W.makeSubTabPanel(parent, { barHeight = SUB_BAR_H })

    -- One row filling the bar end to end. The numbers are WEIGHTS, not widths: the
    -- bar's live width is divided in these proportions, so tabs grow with the window
    -- instead of leaving an ever-widening strip of empty backdrop.
    --
    -- The proportions are the label lengths, so a long name gets the room it needs.
    -- They also come out very close to the fixed widths this replaced, so the
    -- tightest case — the window at its 760px minimum — lands on sizes already known
    -- to fit.
    --
    -- "Coloring" and "NPC List" are still shorter than the pages they open: at
    -- minimum width the full names would be the difference between fitting and not.
    --
    -- Registered as builder functions, never built eagerly: the NPC list alone is a
    -- few hundred frames, and building every sub-tab on first open is what trips
    -- Blizzard's "script ran too long" watchdog.
    local defs = {
        { key = "general", label = "General",      weight = 60, build = buildGeneralPanel     },
        { key = "npc",     label = "Enemy NPC",    weight = 76, build = buildEnemyNPCPanel    },
        { key = "player",  label = "Enemy Player", weight = 88, build = buildEnemyPlayerPanel },
        { key = "units",   label = "Specific Unit", weight = 90, build = buildSpecificUnitPanel },
        { key = "colors",  label = "Coloring",     weight = 68, build = buildColoringPanel    },
        { key = "target",  label = "Target",       weight = 56, build = buildTargetPanel      },
        { key = "auras",   label = "Auras",        weight = 52, build = buildAurasPanel       },
        { key = "npclist", label = "NPC List",     weight = 68, build = buildNpcPanel         },
        -- Last, and the only one that isn't a settings page: it's the way into
        -- all of them. SUB_SEARCH_GAP is what still says so.
        { key = "search",  label = "Search",       weight = 54, build = buildSearchPanel, apart = true },
    }

    local tabs = {}
    for _, def in ipairs(defs) do
        local tab = createTab(subBar, def.label, def.weight)
        tab:SetHeight(SUB_TAB_H)
        tab.text:SetFontObject("GameFontNormalSmall")
        tab:SetScript("OnClick", function() selectSubTab(panel, def.key) end)
        panel.subTabs[def.key]   = tab
        panel.subPanels[def.key] = function() return def.build(subContent) end
        tabs[#tabs + 1] = { tab = tab, weight = def.weight, apart = def.apart }
    end

    -- Re-run whenever the bar is resized, which covers both the window being
    -- dragged and the frame simply not having a width yet on the pass that
    -- built it.
    local function layoutTabs()
        local barW = subBar:GetWidth() or 0
        if barW <= 0 then return end

        local gaps, total = 0, 0
        for i, t in ipairs(tabs) do
            if i > 1 then gaps = gaps + (t.apart and SUB_SEARCH_GAP or SUB_TAB_GAP) end
            total = total + t.weight
        end

        local avail = barW - SUB_TAB_INSET * 2 - gaps
        if avail <= 0 or total <= 0 then return end

        local x, used = SUB_TAB_INSET, 0
        for i, t in ipairs(tabs) do
            -- The last tab takes whatever is left rather than its own share, so
            -- nine roundings-down can't add up to a row that stops a few pixels
            -- short of the right edge.
            local w = (i == #tabs) and (avail - used) or math.floor(avail * t.weight / total)
            used = used + w

            if i > 1 then x = x + (t.apart and SUB_SEARCH_GAP or SUB_TAB_GAP) end
            t.tab:SetWidth(math.max(1, w))
            t.tab:ClearAllPoints()
            t.tab:SetPoint("TOPLEFT", subBar, "TOPLEFT", x, -SUB_ROW_PAD)
            x = x + w
        end
    end

    subBar:SetScript("OnSizeChanged", layoutTabs)
    -- OnSizeChanged covers the window being dragged, but this panel is built
    -- lazily on the way into being shown and its anchors aren't resolved yet on
    -- that pass — so lay out now for the case where they are, again next frame
    -- for the case where they aren't, and on every show in case the window was
    -- resized while this tab was hidden.
    layoutTabs()
    C_Timer.After(0, layoutTabs)
    panel:HookScript("OnShow", layoutTabs)

    selectSubTab(panel, "general")
    return panel
end

-- Adds the Nameplates entry to core's settings sidebar. Because this lives in
-- the module, disabling the addon removes the tab entirely.
UI.RegisterTab({ key = "nameplates", label = "Nameplates", order = 65, group = "interface",
    desc = "Plate styling, threat colours, auras and boss-mod timers", build = buildNameplatesShell,
    status = function()
        local d = addon.db and addon.db.settings and addon.db.settings.nameplates
        return d and d.enabled or false
    end })
