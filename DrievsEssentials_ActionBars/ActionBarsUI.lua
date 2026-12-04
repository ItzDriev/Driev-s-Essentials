-- Action Bars module: settings UI. A left sidebar lists Action Bar 1-10; the
-- selected bar's panel has its own General / Visibility / Position tabs. A
-- global Keybind Mode toggle sits above the sidebar. Built on core's widgets.
local addon = _G.DrievEssentials
if not addon then return end

local UI = addon.UI
local C  = UI.colors
local W  = UI.widgets

local applyBackdrop       = W.applyBackdrop
local buildFontOptions    = W.buildFontOptions
local createCheckbox      = W.createCheckbox
local createDropdown      = W.createDropdown
local createScrollDropdown= W.createScrollDropdown
local createTab           = W.createTab
local createSideTab       = W.createSideTab
local activateTab         = W.activateTab
local buildStepper        = W.buildStepper
local flatButton          = W.flatButton
local makeScrollPanel     = W.makeScrollPanel
local attachTooltip       = W.attachTooltip

local AB = function() return addon.ActionBars end

-- Keybind text, as core's shared font block. The defaults match the engine's
-- (ActionBars.lua) so the panel shows what a bar actually draws.
local KEYBIND_FONT_DEFAULT = addon.Font.New({
    font = "Arial Narrow", size = 13, x = -2, y = -4,
    color = { 0.75, 0.75, 0.75 },
})
-- The block's own height, needed up front by F.customRow — nine rows of 22 with
-- a 6px gap between them.
local FONT_BLOCK_H = 9 * 22 + 8 * 6

-- Set by buildActionBarsTab; the per-bar "Enabled" checkboxes call it so the
-- green/gray status dot on each sidebar tab updates the moment a bar is toggled.
-- Forward-declared here because those checkbox panels are built above it.
local refreshBarDots

-- Re-apply everything for one bar after a settings change. applyBar is combat-
-- guarded internally, so callers never have to check.
local function apply(key)
    if AB() then AB().applyBar(key) end
end

-- ── Form helper ──────────────────────────────────────────────────────────────
-- Stacks controls top-to-bottom and tracks refreshers so the panel can re-read
-- stored values on show. Each adder anchors under the previous control.
local function makeForm(panel)
    local prev
    local refreshers = {}

    local function place(w)
        if prev then
            w:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, -14)
        else
            w:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, -14)
        end
    end

    local F = { refreshers = refreshers }

    -- `desc` on the adders below is hover help: what a setting does lives in its
    -- tooltip rather than as a paragraph of grey text under it, so the panel
    -- stays a scannable list of settings.
    function F.check(text, getf, setf, desc)
        local cb = createCheckbox(panel, text, 240, desc)
        place(cb)
        cb.OnChange = function(_, checked) setf(checked) end
        refreshers[#refreshers + 1] = function() cb:SetChecked(getf()) end
        prev = cb
        return cb
    end

    function F.stepper(text, opts)
        local lbl = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        place(lbl)
        lbl:SetText(text); UI.tint(lbl, C.textWhite)
        lbl:SetWidth(120); lbl:SetJustifyH("LEFT")
        local st = buildStepper(panel, opts)
        st:SetPoint("LEFT", lbl, "RIGHT", 6, 0)
        refreshers[#refreshers + 1] = function() st.Refresh() end
        prev = lbl
        return st, lbl   -- lbl returned so callers can relabel it (e.g. Rows↔Columns)
    end

    -- A blank full-width row placed in the stacking flow; builder(rowFrame) fills
    -- it with custom widgets. Used for the horizontal/vertical build toggle.
    function F.customRow(height, builder)
        local r = CreateFrame("Frame", nil, panel)
        r:SetHeight(height or 22)
        place(r)
        r:SetPoint("RIGHT", panel, "RIGHT", -14, 0)
        prev = r
        if builder then builder(r) end
        return r
    end

    -- Like F.stepper, but the value is an editable number box with [-]/[+] adjusting
    -- by opts.step. opts.suffix is drawn as a static label after it.
    function F.editStepper(text, opts)
        local step = opts.step or 1
        local minv, maxv = opts.min or 0, opts.max or 100

        local lbl = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        place(lbl)
        lbl:SetText(text); UI.tint(lbl, C.textWhite)
        lbl:SetWidth(120); lbl:SetJustifyH("LEFT")

        local minus = CreateFrame("Button", nil, panel, "BackdropTemplate")
        minus:SetSize(22, 22); minus:SetPoint("LEFT", lbl, "RIGHT", 6, 0)
        applyBackdrop(minus, 1, C.panelDark, C.tabBorder)
        local ml = minus:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        ml:SetPoint("CENTER"); ml:SetText("-"); UI.tint(ml, C.textWhite)

        local wrap = CreateFrame("Frame", nil, panel, "BackdropTemplate")
        wrap:SetSize(46, 22); wrap:SetPoint("LEFT", minus, "RIGHT", 6, 0)
        applyBackdrop(wrap, 1, C.panelDark, C.tabBorder)
        local box = CreateFrame("EditBox", nil, wrap)
        box:SetSize(38, 18); box:SetPoint("CENTER")
        -- Not SetNumeric(true): that flag allows only digits 0-9 and silently strips the
        -- "-" from negative values (even ones set via SetText), breaking any stepper
        -- whose range dips below 0. commitBox's tonumber() already rejects non-numbers.
        box:SetAutoFocus(false); box:SetMaxLetters(5)
        box:SetJustifyH("CENTER"); box:SetFontObject("GameFontNormal")
        UI.tint(box, C.textWhite)

        local suffix = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        suffix:SetPoint("LEFT", wrap, "RIGHT", 3, 0)
        suffix:SetText(opts.suffix or ""); UI.tint(suffix, C.textGrey)

        local plus = CreateFrame("Button", nil, panel, "BackdropTemplate")
        plus:SetSize(22, 22); plus:SetPoint("LEFT", suffix, "RIGHT", 6, 0)
        applyBackdrop(plus, 1, C.panelDark, C.tabBorder)
        local pl = plus:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        pl:SetPoint("CENTER"); pl:SetText("+"); UI.tint(pl, C.textWhite)

        local function display()
            if not box:HasFocus() then box:SetText(tostring(opts.get())) end
        end
        local function commit(v)
            v = math.max(minv, math.min(maxv, math.floor(v + 0.5)))
            opts.set(v)
            display()
            if opts.onChange then opts.onChange(v) end
        end
        local function commitBox(self)
            local n = tonumber(self:GetText())
            if n then commit(n) else display() end
        end

        minus:SetScript("OnClick", function() commit(opts.get() - step) end)
        plus:SetScript("OnClick",  function() commit(opts.get() + step) end)
        minus:SetScript("OnEnter", function() UI.tintBorder(minus, C.red) end)
        minus:SetScript("OnLeave", function() UI.tintBorder(minus, C.tabBorder) end)
        plus:SetScript("OnEnter",  function() UI.tintBorder(plus, C.red) end)
        plus:SetScript("OnLeave",  function() UI.tintBorder(plus, C.tabBorder) end)
        box:SetScript("OnEnterPressed",    function(self) commitBox(self); self:ClearFocus() end)
        box:SetScript("OnEditFocusLost",   function(self) commitBox(self); UI.tintBorder(wrap, C.tabBorder) end)
        box:SetScript("OnEditFocusGained", function() UI.tintBorder(wrap, C.red) end)
        box:SetScript("OnEscapePressed",   function(self) display(); self:ClearFocus() end)

        refreshers[#refreshers + 1] = display
        prev = lbl
        display()
        return box
    end

    function F.dropdown(text, options, getf, setf, onChange, desc)
        local lbl = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        place(lbl)
        lbl:SetText(text); UI.tint(lbl, C.textWhite)
        lbl:SetWidth(120); lbl:SetJustifyH("LEFT")
        local dd = createDropdown(panel, 130, options, getf, setf, onChange, text, desc)
        dd:SetPoint("LEFT", lbl, "RIGHT", 6, 0)
        refreshers[#refreshers + 1] = function() dd.Refresh() end
        prev = lbl
        return dd
    end

    function F.button(text, width, onClick)
        local b = flatButton(panel, text, width or 100, 22)
        place(b)
        b:SetScript("OnClick", onClick)
        prev = b
        return b
    end

    function F.text(str, color)
        local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        place(fs)
        fs:SetWidth(320); fs:SetJustifyH("LEFT")
        fs:SetText(str)
        fs:SetTextColor(unpack(color or C.textGrey))
        prev = fs
        return fs
    end

    function F.refresh()
        for _, r in ipairs(refreshers) do r() end
    end

    return F
end

-- Attaches the form's refresh to the scroll shell's OnShow so values are current
-- every time the panel is displayed.
local function onShowRefresh(shell, form)
    shell:SetScript("OnShow", form.refresh)
end

-- ── General tab: layout / appearance knobs ───────────────────────────────────
-- Action bars get the full set; the special bars (stance/micro/bag) drop what
-- doesn't apply — fixed button count, and action-button-only icon size/flyout.
local function buildGeneralPanel(parent, def)
    local shell, panel = makeScrollPanel(parent)
    local key = def.key
    local isAction = (def.kind == "action")
    -- Status bars are a single reparented frame, so the grid knobs (orientation,
    -- rows, padding, growth) don't apply — they only get Enabled + Scale.
    local isGrid = (def.kind ~= "status")
    local function data() return AB().getData(key) end
    local F = makeForm(panel)

    F.check("Enabled", function() return data().enabled ~= false end, function(c)
        data().enabled = c
        if AB() then AB().applyVisibility(key) end
        if refreshBarDots then refreshBarDots() end
    end)

    if isAction then
        F.stepper("Buttons", {
            min = 1, max = 12,
            get = function() return data().buttons or 12 end,
            set = function(v) data().buttons = v end,
            onChange = function() apply(key) end,
        })
    end

    -- Build orientation. Horizontal fills left→right then wraps into rows;
    -- vertical fills top→bottom then wraps into columns. The two buttons toggle
    -- it directly, and the count stepper below relabels Rows↔Columns to match.
    local hBtn, vBtn, rowsLabel
    local function refreshOrientation()
        if not hBtn then return end   -- status bars have no orientation controls
        local vert = (data().orientation == "VERTICAL")
        hBtn.label:SetTextColor(unpack(vert and C.textWhite or C.red))
        vBtn.label:SetTextColor(unpack(vert and C.red or C.textWhite))
        if rowsLabel then rowsLabel:SetText(vert and "Columns" or "Rows") end
    end
    local function setOrientation(o)
        data().orientation = o
        refreshOrientation()
        if AB() then AB().applyBar(key) end
    end
    if isGrid then
        F.customRow(22, function(r)
            local lbl = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            lbl:SetPoint("LEFT", 0, 0)
            lbl:SetWidth(48); lbl:SetJustifyH("LEFT")
            lbl:SetText("Build:"); UI.tint(lbl, C.textWhite)

            hBtn = flatButton(r, "Horizontal", 84, 20)
            hBtn:SetPoint("LEFT", lbl, "RIGHT", 6, 0)
            hBtn:SetScript("OnClick", function() setOrientation("HORIZONTAL") end)

            vBtn = flatButton(r, "Vertical", 84, 20)
            vBtn:SetPoint("LEFT", hBtn, "RIGHT", 6, 0)
            vBtn:SetScript("OnClick", function() setOrientation("VERTICAL") end)
        end)

        local _, rlbl = F.stepper("Rows", {
            min = 1, max = 12,
            get = function() return data().rows or 1 end,
            set = function(v) data().rows = v end,
            onChange = function() apply(key) end,
        })
        rowsLabel = rlbl
    end

    if isAction then
        F.stepper("Icon Size", {
            min = 20, max = 64,
            get = function() return data().buttonSize or 36 end,
            set = function(v) data().buttonSize = v end,
            onChange = function() apply(key) end,
        })
    end
    if isGrid then
        F.stepper("Padding", {
            min = 0, max = 20,
            get = function() return data().padding or 4 end,
            set = function(v) data().padding = v end,
            onChange = function() apply(key) end,
        })
    end
    F.editStepper("Scale", {
        min = 50, max = 200, step = 1, suffix = "%",
        get = function() return math.floor((data().scale or 1) * 100 + 0.5) end,
        set = function(v) data().scale = v / 100 end,
        onChange = function() if AB() then AB().applyScale(key) end end,
    })

    -- Grow direction (moved here from the Position tab), just above Flyout.
    if isGrid then
        F.dropdown("Grow Horizontal",
            { { value = "RIGHT", label = "Right" }, { value = "LEFT", label = "Left" } },
            function() return data().growthH end,
            function(v) data().growthH = v end,
            function() apply(key) end)
        F.dropdown("Grow Vertical",
            { { value = "DOWN", label = "Down" }, { value = "UP", label = "Up" } },
            function() return data().growthV end,
            function(v) data().growthV = v end,
            function() apply(key) end)
    end

    if isAction then
        F.dropdown("Flyout Direction",
            { { value = "UP", label = "Up" }, { value = "DOWN", label = "Down" },
              { value = "LEFT", label = "Left" }, { value = "RIGHT", label = "Right" } },
            function() return data().flyout end,
            function(v) data().flyout = v end,
            function() if AB() then AB().applyButtonCfg(key) end end)

        -- Per-bar keybind text, above the styling opt-in below: with this ticked
        -- there is no text for those settings to style.
        F.check("Hide keybind text",
            function() return data().hideKeybind == true end,
            function(c)
                data().hideKeybind = c
                if AB() then AB().applyButtonCfg(key) end
            end,
            "Hides the keybind label on this bar's buttons. The keys themselves "
            .. "keep working — only the text is hidden.")

        -- Opt this bar into the keybind-text styling configured on the General tab.
        F.check("Use General settings (keybind text)",
            function() return data().useGeneral ~= false end,
            function(c)
                data().useGeneral = c
                if AB() then AB().applyButtonCfg(key) end
            end)
    end

    refreshOrientation()   -- initial button highlight + Rows/Columns label
    shell:SetScript("OnShow", function()
        F.refresh()
        refreshOrientation()
    end)
    return shell
end

-- ── Visibility tab: alpha / click-through ────────────────────────────────────
local function buildVisibilityPanel(parent, def)
    local shell, panel = makeScrollPanel(parent)
    local key = def.key
    local function data() return AB().getData(key) end
    local F = makeForm(panel)

    F.check("Enabled", function() return data().enabled ~= false end, function(c)
        data().enabled = c
        if AB() then AB().applyVisibility(key) end
        if refreshBarDots then refreshBarDots() end
    end)

    F.stepper("Alpha", {
        min = 0, max = 100, step = 5, format = function(v) return v .. "%" end, valueWidth = 40,
        get = function() return math.floor((data().alpha or 1) * 100 + 0.5) end,
        set = function(v) data().alpha = v / 100 end,
        onChange = function() if AB() then AB().applyAlpha(key) end end,
    })

    F.check("Click-through (ignore mouse)",
        function() return data().clickThrough and true or false end,
        function(c)
            data().clickThrough = c
            if AB() then AB().applyClickThru(key) end
        end)

    F.check("Show on mouseover only",
        function() return data().mouseover and true or false end,
        function(c)
            data().mouseover = c
            if AB() then AB().applyMouseover(key) end
        end)

    F.check("Smooth fade on mouseover",
        function() return data().mouseoverFade and true or false end,
        function(c)
            data().mouseoverFade = c
            if AB() then AB().applyMouseover(key) end
        end)

    onShowRefresh(shell, F)
    return shell
end

-- ── Position tab: move / growth / X-Y ────────────────────────────────────────
local function buildPositionPanel(parent, def)
    local shell, panel = makeScrollPanel(parent)
    local key = def.key
    local function data() return AB().getData(key) end
    local F = makeForm(panel)

    F.button("Move / Drag", 120, function()
        local m = AB() and AB().getMover(key)
        if m then UI.EnterMoveMode({ m }) end
    end)

    F.stepper("X", {
        min = -2000, max = 4000, step = 5, valueWidth = 52,
        get = function() return math.floor((data().px or 0) + 0.5) end,
        set = function(v) data().px = v end,
        onChange = function() if AB() then AB().applyPosition(key) end end,
    })
    F.stepper("Y", {
        min = -2000, max = 4000, step = 5, valueWidth = 52,
        get = function() return math.floor((data().py or 0) + 0.5) end,
        set = function(v) data().py = v end,
        onChange = function() if AB() then AB().applyPosition(key) end end,
    })

    onShowRefresh(shell, F)
    return shell
end

-- ── Paging tab (action bars only): per-stance action-page switching ──────────
-- Warriors are hardcoded to their three stances so all three show before
-- Defensive/Berserker are learned; other classes are read live from the API.
local function getStanceList()
    local _, class = UnitClass("player")
    if class == "WARRIOR" then
        return {
            { index = 1, name = "Battle Stance" },
            { index = 2, name = "Defensive Stance" },
            { index = 3, name = "Berserker Stance" },
        }
    end
    local list = {}
    for i = 1, (GetNumShapeshiftForms() or 0) do
        local _, _, _, spellID = GetShapeshiftFormInfo(i)
        local name = (spellID and GetSpellInfo(spellID)) or ("Form " .. i)
        list[#list + 1] = { index = i, name = name }
    end
    return list
end

local function buildPagingPanel(parent, def)
    local shell, panel = makeScrollPanel(parent)
    local key = def.key
    local function data()
        local d = AB().getData(key)
        d.paging = d.paging or {}
        return d
    end
    local F = makeForm(panel)

    -- The Main bar pages with the game's own stance bars out of the box, so its
    -- checkbox overrides that; every other bar has no built-in paging, so its
    -- checkbox switches the per-stance choices on.
    local isMain = def.paged and true or false

    local PAGING_DESC = isMain and
        ("Replace this bar's built-in stance paging with the choices below. " ..
         "Left off, a stance or form pages the bar to Bar 6, 7 or 8 — the pages " ..
         "the game itself puts your stance / form / stealth actions on. Ticked, " ..
         "only the choices below apply, so leaving them all on \"No paging\" " ..
         "stops the bar paging entirely.")
        or ("While in a stance/form, switch this bar to another bar's page. " ..
            "\"No paging\" keeps this bar's own page in that stance.")

    local STANCE_DESC = isMain and
        ("While in this stance/form, switch this bar to another bar's page. " ..
         "Only used while \"Override stance paging\" is ticked.")
        or PAGING_DESC

    -- "Page N" means "switch to Action Bar N's page". Our bars don't own pages in
    -- numeric order (see BAR_PAGE in ActionBars.lua — Bar 2 owns page 6), so each
    -- label maps to the real page Bar N shows, otherwise "Page 2" would page to the
    -- wrong bar. The stored value stays a raw action page, which the driver wants.
    local pageOptions = {}
    for i = 1, 10 do
        local bdef = AB().bars[i]
        if bdef and bdef.kind == "action" then
            pageOptions[#pageOptions + 1] = { value = bdef.page, label = "Page " .. i }
        end
    end
    -- A stance can also be set back to the bar's own page; the swap target below
    -- can't, so only the stance dropdowns get that entry.
    local stanceOptions = { { value = false, label = "No paging" } }
    for _, o in ipairs(pageOptions) do stanceOptions[#stanceOptions + 1] = o end

    -- Blizzard's own page keys. Only offered on the Main bar — that's the bar those
    -- keys page in Blizzard's UI, and the two keys can only drive one.
    if def.paged then
        F.check("Next / Previous Action Bar keybinds",
            function() return data().pageSwap and true or false end,
            function(c)
                data().pageSwap = c
                if AB() then AB().applyPaging(key) end
            end,
            "Lets the \"Next Action Bar\" and \"Previous Action Bar\" keys " ..
            "(Escape → Key Bindings → Action Bar) swap this bar between the page " ..
            "it is showing and the swap page below, then back again. Either key " ..
            "does the same swap. It stays swapped until you press again — " ..
            "changing stance while swapped changes the page you come back to, " ..
            "not the page you are on. A vehicle bar still takes over while it " ..
            "is up.")

        F.dropdown("Swap to", pageOptions,
            function()
                local v = data().swapPage
                if type(v) ~= "number" then
                    local b9 = AB() and AB().bars[9]
                    v = b9 and b9.page or nil
                end
                return v
            end,
            function(v) data().swapPage = v end,
            function() if AB() then AB().applyPaging(key) end end,
            "The page the two keys above swap this bar to. Bar 9 by default — its " ..
            "page is one of the two no Blizzard keybind owns, so nothing else " ..
            "claims those slots.")
    end

    -- Main bar: overrides the built-in paging with the per-stance choices below.
    -- Every other bar: switches those choices on at all (off by default, in which
    -- case the bar always shows its own page).
    F.check(isMain and "Override stance paging" or "Enable stance paging",
        function()
            if isMain then return data().pagingOverride and true or false end
            return data().pagingEnabled and true or false
        end,
        function(c)
            if isMain then data().pagingOverride = c else data().pagingEnabled = c end
            if AB() then AB().applyPaging(key) end
        end,
        PAGING_DESC)

    local stances = getStanceList()
    if #stances == 0 then
        F.text("This character has no stances or forms.", C.textDim)
        onShowRefresh(shell, F)
        return shell
    end

    for _, st in ipairs(stances) do
        F.dropdown(st.name, stanceOptions,
            -- false / nil both display (and behave) as "No paging" = own page.
            function() return data().paging[st.index] or false end,
            -- Store "No paging" as an explicit false (not nil) so it survives the
            -- default-merge, and so a table of nothing but "No paging" is still a
            -- table — which is how the Main bar's override says "never page".
            function(v) data().paging[st.index] = v end,
            function() if AB() then AB().applyPaging(key) end end,
            STANCE_DESC)
    end

    onShowRefresh(shell, F)
    return shell
end

-- ── One bar's panel (General / Visibility / Position [/ Paging] top tabs) ─────
local function buildBarPanel(parent, def)
    local frame = CreateFrame("Frame", nil, parent)
    frame:SetAllPoints()
    frame:Hide()

    local tabBar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    tabBar:SetHeight(24)
    tabBar:SetPoint("TOPLEFT", 2, -2)
    tabBar:SetPoint("TOPRIGHT", -2, -2)
    applyBackdrop(tabBar, 1, C.panelDark)

    local subContent = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    subContent:SetPoint("TOPLEFT", tabBar, "BOTTOMLEFT", 0, -2)
    subContent:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    applyBackdrop(subContent, 1, C.panelDeep)

    local tabs, panels = {}, {}
    local function select(key) activateTab(tabs, panels, key) end

    local defs = {
        { key = "general",    label = "General",    build = buildGeneralPanel },
        { key = "visibility", label = "Visibility", build = buildVisibilityPanel },
        { key = "position",   label = "Position",   build = buildPositionPanel },
    }
    -- Paging (per-stance action-page switching) only makes sense for action bars.
    if def.kind == "action" then
        defs[#defs + 1] = { key = "paging", label = "Paging", build = buildPagingPanel }
    end
    local prevTab
    for _, t in ipairs(defs) do
        local tab = createTab(tabBar, t.label, 80)
        tab:SetHeight(20)
        if prevTab then
            tab:SetPoint("LEFT", prevTab, "RIGHT", 4, 0)
        else
            tab:SetPoint("LEFT", 4, 0)
        end
        tab:SetScript("OnClick", function() select(t.key) end)
        tabs[t.key]   = tab
        panels[t.key] = function() return t.build(subContent, def) end
        prevTab = tab
    end

    select("general")
    return frame
end

-- ── Top-level "General" tab: addon-wide keybind-text settings ────────────────
-- These apply to any action bar whose per-bar "Use General settings" box is on.
local function buildGlobalPanel(parent)
    local shell, panel = makeScrollPanel(parent)
    local function g(k)      return AB() and AB().getGeneral(k) end
    local function setg(k, v) if AB() then AB().setGeneral(k, v) end end
    local F = makeForm(panel)

    -- Blizzard keybind link — the one setting here that isn't hotkey-text styling,
    -- so it sits at the top with its own explanation.
    F.check("Use Blizzard's action bar keybinds",
        function() return AB() and AB().getBlizzBindings() end,
        function(c) if AB() then AB().setBlizzBindings(c) end end,
        "Bars 1-5 match Blizzard's Action Bars 1-5 (same abilities and keys), so " ..
        "the keybinds you set in Escape → Key Bindings → Action Bar drive them " ..
        "directly — no re-binding when switching over. Every bar can also be bound " ..
        "individually under \"Driev's ActionBars\" in that same panel, or with " ..
        "Keybind Mode above.")

    F.text("Keybind (hotkey) text styling. Turn it on per bar with each bar's " ..
           "\"Use General settings\" checkbox (in that bar's General tab).")

    -- The shared font block: face, size, outline, colour, offsets from the
    -- button's top-right corner, and drop shadow — the same nine controls, in the
    -- same order, as every other configurable text in the addon.
    local fontBox
    F.customRow(FONT_BLOCK_H, function(r)
        fontBox = buildFontOptions(r, {
            defaults   = KEYBIND_FONT_DEFAULT,
            get        = function() return AB() and AB().getKeybindFont() or {} end,
            onChange   = function() if AB() then AB().applyKeybindFont() end end,
            labelWidth = 110,
            sizeMax    = 30,
        })
        fontBox:SetPoint("TOPLEFT", 0, 0)
    end)

    F.check("Out of range: tint keybind text only",
        function() return g("outOfRangeHotkey") and true or false end,
        function(c) setg("outOfRangeHotkey", c) end)

    shell:SetScript("OnShow", function()
        F.refresh()
        if fontBox then fontBox:Refresh() end
    end)
    if fontBox then fontBox:Refresh() end
    return shell
end

-- ── Blizzard Art tab: toggle the stock button art ───────────────────────────
local function buildBlizzardArtPanel(parent)
    local shell, panel = makeScrollPanel(parent)
    local F = makeForm(panel)

    F.check("Show Blizzard button art",
        function() return AB() and AB().getBlizzardArt() end,
        function(c) if AB() then AB().setBlizzardArt(c) end end,
        "Restores Blizzard's decorative border / slot art on the Stance and Pet " ..
        "buttons. Off by default for a clean look.")

    shell:SetScript("OnShow", F.refresh)
    return shell
end

-- ── Top-level Action Bars tab (sidebar: General + each bar) ──────────────────
local function buildActionBarsTab(parent)
    local panel = CreateFrame("Frame", nil, parent)
    panel:SetAllPoints()
    panel:Hide()

    local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 8, -8)
    title:SetText("Action Bars")
    UI.tint(title, C.red)

    local enableCB = createCheckbox(panel, "Enable Action Bars", 260,
        "Replaces Blizzard's bars with this addon's own. Enabling is instant; disabling needs a /reload.")
    enableCB:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    enableCB.OnChange = function(_, checked)
        if AB() then AB().setEnabled(checked) end
        UI.RefreshTabDots()
    end

    local keybindBtn = flatButton(panel, "Keybind Mode: OFF", 170, 22)
    keybindBtn:SetPoint("TOPRIGHT", -8, -6)
    local function refreshKeybindBtn()
        local on = AB() and AB().isKeybindActive()
        keybindBtn.label:SetText(on and "Keybind Mode: ON" or "Keybind Mode: OFF")
        keybindBtn.label:SetTextColor(unpack(on and C.red or C.textWhite))
    end
    keybindBtn:SetScript("OnClick", function()
        if AB() then AB().toggleKeybindMode() end
        refreshKeybindBtn()
    end)
    -- Keep the label in sync when keybind mode is ended outside this button —
    -- e.g. LibKeyBound's own "Okay" dialog, or combat auto-disabling it.
    if AB() and AB().setKeybindChangedCallback then
        AB().setKeybindChangedCallback(refreshKeybindBtn)
    end

    attachTooltip(keybindBtn, "Keybind Mode",
        "Hover a button, press a key to bind.")

    -- Drag-to-move modifier: hold this to drag an ability off a button without
    -- the on-keydown press casting it.
    local dragLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    dragLabel:SetPoint("TOPLEFT", enableCB, "BOTTOMLEFT", 0, -14)
    dragLabel:SetText("Drag modifier:")
    UI.tint(dragLabel, C.textWhite)

    local dragDD = createDropdown(panel, 110,
        { { value = "SHIFT", label = "Shift" },
          { value = "CTRL",  label = "Ctrl"  },
          { value = "ALT",   label = "Alt"   } },
        function() return AB() and AB().getDragModifier() or "SHIFT" end,
        function(v) if AB() then AB().setDragModifier(v) end end,
        nil,
        "Drag modifier",
        "Hold to drag an ability without activating it.")
    dragDD:SetPoint("LEFT", dragLabel, "RIGHT", 8, 0)

    -- Sidebar: "General" first, then each bar. Fourteen entries easily runs taller
    -- than the box, so it's scrollable and re-fit whenever the panel is shown or the
    -- window resizes.
    local sidebarHost = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    sidebarHost:SetWidth(132)
    sidebarHost:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, -118)
    sidebarHost:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 4, 4)
    applyBackdrop(sidebarHost, 1, C.panelDark)

    -- makeScrollPanel's shell starts hidden (every other caller hands it to a
    -- tab-switcher that explicitly shows it) — this sidebar isn't a switched
    -- tab, it's a permanent fixture, so show it once here.
    local sidebarShell, sidebar, refreshSidebarScroll = makeScrollPanel(sidebarHost)
    sidebarShell:Show()

    local content = CreateFrame("Frame", nil, panel)
    content:SetPoint("TOPLEFT", sidebarHost, "TOPRIGHT", 4, 0)
    content:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -4, 4)

    panel.barTabs   = {}
    panel.barPanels = {}
    local function selectBar(key)
        panel.activeBar = key
        activateTab(panel.barTabs, panel.barPanels, key)
    end

    -- Nav entries: the General panel, the Blizzard Art panel, then every bar def.
    local nav = {
        { key = "general",  label = "General",      general  = true },
        { key = "blizzart", label = "Blizzard Art", blizzart = true },
    }
    for _, def in ipairs(AB().bars) do nav[#nav + 1] = def end

    local prevNav
    for _, ndef in ipairs(nav) do
        local tab = createSideTab(sidebar, ndef.label, 24)
        -- Smaller than createSideTab's default (GameFontNormalLarge) — this
        -- list runs to 15 entries in a narrow, now-scrollable column, and
        -- names like "Action Bar 10" crowd the space at the larger size.
        tab.text:SetFontObject("GameFontNormalSmall")
        if prevNav then
            tab:SetPoint("TOPLEFT",  prevNav, "BOTTOMLEFT",  0, -2)
            tab:SetPoint("TOPRIGHT", prevNav, "BOTTOMRIGHT", 0, -2)
        else
            tab:SetPoint("TOPLEFT",  sidebar, "TOPLEFT",   3, -6)
            tab:SetPoint("TOPRIGHT", sidebar, "TOPRIGHT", -3, -6)
        end
        tab:SetScript("OnClick", function() selectBar(ndef.key) end)
        -- Status dot: green when this bar is enabled, gray when not. The General
        -- and Blizzard Art entries aren't bars, so they get no dot.
        if not ndef.general and not ndef.blizzart then
            local dot = tab:CreateTexture(nil, "OVERLAY")
            dot:SetSize(8, 8)
            dot:SetPoint("RIGHT", tab, "RIGHT", -8, 0)
            tab.dot = dot
        end
        panel.barTabs[ndef.key] = tab
        -- Each entry's panel is built the first time it's selected. Fifteen nav entries,
        -- each with its own sub-panels, is far too much to do in the frame that opens
        -- the settings window.
        if ndef.general then
            panel.barPanels[ndef.key] = function() return buildGlobalPanel(content) end
        elseif ndef.blizzart then
            panel.barPanels[ndef.key] = function() return buildBlizzardArtPanel(content) end
        else
            panel.barPanels[ndef.key] = function() return buildBarPanel(content, ndef) end
        end
        prevNav = tab
    end

    -- Recolour every bar's status dot from its saved enabled state. Assigned to
    -- the file-scoped upvalue so the per-bar "Enabled" checkboxes can call it.
    refreshBarDots = function()
        for key, tab in pairs(panel.barTabs) do
            if tab.dot then
                local on = AB() and AB().getData(key).enabled ~= false
                if on then tab.dot:SetColorTexture(0.15, 0.85, 0.25, 1)   -- green
                else       tab.dot:SetColorTexture(0.45, 0.45, 0.45, 1) end -- gray
            end
        end
    end
    refreshBarDots()

    refreshSidebarScroll()

    selectBar("general")
    panel:SetScript("OnShow", function()
        enableCB:SetChecked(AB() and AB().getEnabled())
        refreshKeybindBtn()
        dragDD.Refresh()   -- re-read the saved modifier (e.g. after a profile switch)
        refreshBarDots()   -- re-read enabled state (e.g. after a profile switch)
        refreshSidebarScroll()
    end)

    return panel
end

UI.RegisterTab({ key = "actionbars", label = "Action Bars", order = 60, group = "interface",
    desc = "Bars, layout, paging and buttons", build = buildActionBarsTab,
    status = function()
        local d = addon.db and addon.db.settings and addon.db.settings.actionBars
        return d and d.enabled or false
    end })
