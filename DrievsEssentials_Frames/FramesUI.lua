-- Frames module: settings UI. Loads only alongside core (## Dependencies), so the
-- shared namespace and its widget toolkit always exist.
local addon = _G.DrievEssentials
if not (addon and addon.Frames) then return end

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

local Frames = addon.Frames

-- Re-read live, never captured at build time, so a profile switch (which
-- repoints addon.db) is picked up on the next OnShow.
local function data()
    addon.db.settings.frames = addon.db.settings.frames or {}
    return addon.db.settings.frames
end

local function frameData(key)
    local d = data()
    d[key] = d[key] or {}
    return d[key]
end

local function darkData()
    local d = data()
    d.darkMode = d.darkMode or {}
    return d.darkMode
end

local function absorbData()
    local d = data()
    d.absorbs = d.absorbs or {}
    return d.absorbs
end

-- Every change goes back through the engine's one re-derive entry point.
local function apply()
    Frames.applyAll()
end

-- ── Option lists ─────────────────────────────────────────────────────────────
local NAME_POINTS = {
    { value = "TOPLEFT",     label = "Top left"     },
    { value = "TOP",         label = "Top"          },
    { value = "TOPRIGHT",    label = "Top right"    },
    { value = "LEFT",        label = "Left"         },
    { value = "CENTER",      label = "Center"       },
    { value = "RIGHT",       label = "Right"        },
    { value = "BOTTOMLEFT",  label = "Bottom left"  },
    { value = "BOTTOM",      label = "Bottom"       },
    { value = "BOTTOMRIGHT", label = "Bottom right" },
}

local NAME_COLORS = {
    { value = "white",    label = "White"          },
    { value = "class",    label = "Class color"    },
    { value = "reaction", label = "Reaction color" },
    { value = "gold",     label = "Blizzard gold"  },
}

local HEALTH_COLORS = {
    { value = "class",    label = "Class color"    },
    { value = "reaction", label = "Reaction color" },
    { value = "blizzard", label = "Blizzard green" },
    { value = "custom",   label = "Custom color"   },
}

local PLACEMENTS = {
    { value = "auto",   label = "Automatic" },
    { value = "top",    label = "Top"       },
    { value = "middle", label = "Middle"    },
    { value = "bottom", label = "Bottom"    },
}

local NUMBER_STYLES = {
    { value = "full",    label = "Full (8419)"     },
    { value = "short",   label = "Short (8.4k)"    },
    { value = "grouped", label = "Grouped (8,419)" },
}

local ELITE_STYLES = {
    { value = "none",      label = "None"                    },
    { value = "elite",     label = "Elite (gold dragon)"     },
    { value = "rare",      label = "Rare (silver dragon)"    },
    { value = "rareelite", label = "Rare elite (silver, winged)" },
}

-- ── Builder ──────────────────────────────────────────────────────────────────
-- Every panel here is one column of rows, each anchored under the last. A
-- builder carries the row to anchor to and the panel's refresh list, so each
-- control is a single call and the OnShow refresh is just "run the list" —
-- which also keeps the closures well under Lua 5.1's upvalue limit.
local LABEL_W   = 130
local CONTROL_W = 190

local function newBuilder(panel, title)
    local hdr = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    hdr:SetPoint("TOPLEFT", 14, -14)
    hdr:SetText(title)
    UI.tint(hdr, C.red)
    return { panel = panel, last = hdr, gap = -12, refresh = {} }
end

local function place(b, widget, dy)
    widget:SetPoint("TOPLEFT", b.last, "BOTTOMLEFT", 0, dy or b.gap)
    b.last, b.gap = widget, -8
end

local function section(b, text)
    local fs = b.panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    fs:SetPoint("TOPLEFT", b.last, "BOTTOMLEFT", 0, -22)
    fs:SetText(text)
    UI.tint(fs, C.red)
    b.last, b.gap = fs, -12
end

local function labelledRow(b, text)
    local row = CreateFrame("Frame", nil, b.panel)
    row:SetSize(LABEL_W + CONTROL_W + 20, 22)
    place(b, row)
    local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    lbl:SetPoint("LEFT", 0, 0)
    lbl:SetWidth(LABEL_W)
    lbl:SetJustifyH("LEFT")
    lbl:SetText(text)
    UI.tint(lbl, C.textWhite)
    row.lbl = lbl
    return row
end

local function checkbox(b, label, desc, get, set)
    local cb = createCheckbox(b.panel, label, 320, desc)
    place(b, cb)
    cb.OnChange = function(_, checked)
        set(checked)
        apply()
    end
    b.refresh[#b.refresh + 1] = function() cb:SetChecked(get() and true or false) end
    return cb
end

local function dropdown(b, label, options, get, set, desc)
    local row = labelledRow(b, label)
    local dd = createDropdown(row, CONTROL_W, options, get, set, apply,
        (label:gsub(":$", "")), desc)
    dd:SetPoint("LEFT", row.lbl, "RIGHT", 10, 0)
    b.refresh[#b.refresh + 1] = dd.Refresh
    return dd
end

local function stepper(b, label, opts, desc)
    local row = labelledRow(b, label)
    opts.onChange   = apply
    opts.valueWidth = opts.valueWidth or 34
    local st = buildStepper(row, opts)
    st:SetPoint("LEFT", row.lbl, "RIGHT", 10, 0)
    if opts.suffix then
        local suf = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        suf:SetPoint("LEFT", st.plus, "RIGHT", 6, 0)
        suf:SetText(opts.suffix)
        UI.tint(suf, C.textDim)
    end
    local title = label:gsub(":$", "")
    attachTooltip(st, title, desc)
    attachTooltip(st.plus, title, desc)
    b.refresh[#b.refresh + 1] = st.Refresh
    return st
end

local function swatch(b, label, get, set, desc)
    local row = labelledRow(b, label)
    local sw = createColorSwatch(row, get, set, apply, { hover = true })
    sw:SetPoint("LEFT", row.lbl, "RIGHT", 10, 0)
    attachTooltip(sw, label:gsub(":$", ""), desc)
    b.refresh[#b.refresh + 1] = sw.Refresh
    return sw
end

local function textureDropdown(b, label, key, desc)
    local row = labelledRow(b, label)
    local dd = createScrollDropdown(row, CONTROL_W,
        function() return addon.MediaList("statusbar", { fallback = "Blizzard" }) end,
        function(name)
            data()[key] = name
            apply()
        end,
        { preview = "statusbar", tipTitle = label:gsub(":$", ""), tipBody = desc })
    dd:SetPoint("LEFT", row.lbl, "RIGHT", 10, 0)
    b.refresh[#b.refresh + 1] = function() dd:setValue(data()[key] or "Blizzard") end
    return dd
end

-- The shared font block (core's Font.lua): face, size, outline, colour, X/Y
-- nudge and shadow, laid out the same as every other font in the addon.
local function fontBlock(b, title, frameKey, blockKey, def)
    local box = buildFontOptions(b.panel, {
        title      = title,
        defaults   = def,
        get        = function() return addon.Font.Block(frameData(frameKey), blockKey) end,
        onChange   = apply,
        labelWidth = LABEL_W,
        controlWidth = CONTROL_W,
        sizeMax    = 30,
    })
    -- The block draws its header above its own top edge, so the gap is
    -- measured to that rather than to the first row.
    place(b, box, -34)
    b.refresh[#b.refresh + 1] = function() box:Refresh() end
    return box
end

local function finish(b, shell)
    shell:SetScript("OnShow", function()
        for _, fn in ipairs(b.refresh) do fn() end
    end)
    return shell
end

-- Shorthands for a frame block's plain keys.
local function getter(key, field, fallback)
    return function()
        local v = frameData(key)[field]
        if v == nil then return fallback end
        return v
    end
end

local function setter(key, field)
    return function(v) frameData(key)[field] = v end
end

-- ── General ──────────────────────────────────────────────────────────────────
local function buildGeneralPanel(parent)
    local shell, panel = makeScrollPanel(parent)
    local b = newBuilder(panel, "Frames")

    checkbox(b, "Enable Frames",
        { "Restyles Blizzard's player and target frames: a fat health bar with the name inside, custom health and power text, bar textures and Dark Mode.",
          "They stay Blizzard's frames: targeting, menus, auras, cast bar and target of target work as before, and you move them in Blizzard's Edit Mode." },
        function() return data().enabled end,
        function(v)
            data().enabled = v
            UI.RefreshTabDots()
        end)

    section(b, "Bar textures")
    textureDropdown(b, "Health bar:", "healthTexture",
        "Player and target health bars. Any texture registered with LibSharedMedia.")
    textureDropdown(b, "Power bar:", "powerTexture",
        "Mana, rage and energy bars. The bar keeps its power type's colour.")

    section(b, "Numbers")
    dropdown(b, "Number style:", NUMBER_STYLES,
        function() return data().numberStyle or "full" end,
        function(v) data().numberStyle = v end,
        "How health and power values are written on both frames. Percentages are whole numbers.")
    checkbox(b, "Show Dead / Ghost / Offline",
        "Shows Dead, Ghost or Offline on the health bar instead of numbers.",
        function() return data().statusText ~= false end,
        function(v) data().statusText = v end)
    checkbox(b, "Estimate hidden health",
        { "Classic Era only shows a percentage for players outside your group (and their pets). This estimates their real health from the combat log by comparing damage and healing to how their bar moves.",
          "Needs to see a few hits first and gets more accurate over time. Until then it shows a percentage." },
        function() return data().estimateHealth ~= false end,
        function(v) data().estimateHealth = v end)

    return finish(b, shell)
end

-- ── Frame (Player / Target) ──────────────────────────────────────────────────
local function buildFramePanel(parent, key)
    local shell, panel = makeScrollPanel(parent)
    local isPlayer = key == "player"
    local noun = isPlayer and "player" or "target"
    local b = newBuilder(panel, isPlayer and "Player Frame" or "Target Frame")

    checkbox(b, "Style the " .. noun .. " frame",
        "Off returns this frame to Blizzard's style. Dark Mode still applies.",
        getter(key, "enabled", true), setter(key, "enabled"))

    section(b, "Layout")
    checkbox(b, "Fat health bar",
        "Merges the name box into the health bar, making it about twice as tall with the name inside.",
        getter(key, "fat", true), setter(key, "fat"))
    checkbox(b, "Hide power bar",
        "Hides the mana/rage/energy bar and lets the health bar fill its space.",
        getter(key, "hidePower", false), setter(key, "hidePower"))
    if isPlayer then
        dropdown(b, "Elite dragon:", ELITE_STYLES,
            getter(key, "elite", "none"), setter(key, "elite"),
            "Adds a target-style dragon around your portrait. Cosmetic only.")
        checkbox(b, "Hide level at max level",
            "Hides the level circle once you're max level. Ignored while an elite dragon is selected.",
            getter(key, "hideLevel", false), setter(key, "hideLevel"))
    end

    section(b, "Health bar")
    dropdown(b, "Health color:", HEALTH_COLORS,
        getter(key, "healthColor", "class"), setter(key, "healthColor"),
        { "Class colour: players by class, everything else by reaction (hostile red, neutral yellow, friendly green, grey if tapped).",
          "Reaction colour: everyone by reaction. Blizzard green: the default bar. Custom colour: the swatch below." })
    swatch(b, "Custom color:",
        function()
            local c = frameData(key).customColor or { 0.10, 0.80, 0.10 }
            return c[1], c[2], c[3]
        end,
        function(r, g, bl) frameData(key).customColor = { r, g, bl } end,
        "Health bar colour when Health color is set to Custom color.")

    return finish(b, shell)
end

-- ── Frame texts ──────────────────────────────────────────────────────────────
local function slotDropdowns(b, key, prefix, defaults)
    local formats = Frames.formats
    for i, slot in ipairs({ "Left", "Center", "Right" }) do
        dropdown(b, slot .. " text:", formats,
            getter(key, prefix .. slot, defaults[i]), setter(key, prefix .. slot),
            { "What this end of the bar shows. Missing is blank at full health. Hidden health (players outside your group) shows a percentage until Estimate hidden health has worked it out.",
              "Absorb shows the unit's shield and is blank without one. Needs Absorbs turned on in its tab." })
    end
end

local function charMaxCheckbox(b, key, prefix)
    checkbox(b, "Current / Max with character panel open",
        "While your character panel is open, Current or Max shows Current / Max instead, for comparing gear.",
        getter(key, prefix .. "CharMax", false), setter(key, prefix .. "CharMax"))
end

local function buildTextPanel(parent, key)
    local shell, panel = makeScrollPanel(parent)
    local fonts = Frames.fontDefaults
    local b = newBuilder(panel, key == "player" and "Player Text" or "Target Text")

    section(b, "Name")
    checkbox(b, "Show name", nil, getter(key, "showName", true), setter(key, "showName"))
    checkbox(b, "Truncate name",
        "Cuts the name off after the number of characters below and adds \"...\".",
        getter(key, "nameTruncate", false), setter(key, "nameTruncate"))
    stepper(b, "Max characters:", {
        min = 1, max = 40, step = 1,
        get = function() return tonumber(frameData(key).nameMaxChars) or 12 end,
        set = function(v) frameData(key).nameMaxChars = v end,
    }, "Characters kept while Truncate name is on, not counting the \"...\". Spaces count.")
    dropdown(b, "Position:", NAME_POINTS,
        getter(key, "namePoint", "TOP"), setter(key, "namePoint"),
        { "Where the name sits: inside the health bar when it's fat, otherwise in the name box above it.",
          "The font's X and Y offsets below nudge it from there." })
    dropdown(b, "Color:", NAME_COLORS,
        getter(key, "nameColor", "white"), setter(key, "nameColor"),
        "Non-players use reaction colour. The font's Custom color below overrides this.")
    fontBlock(b, "Name font", key, "nameFont", fonts.name)

    section(b, "Health text")
    slotDropdowns(b, key, "health", { "percent", "none", "current" })
    charMaxCheckbox(b, key, "health")
    dropdown(b, "Placement:", PLACEMENTS,
        getter(key, "healthPlace", "auto"), setter(key, "healthPlace"),
        "Automatic moves the numbers below the name when the name is at the top of a fat bar (above it when it's at the bottom), and centres them otherwise.")
    stepper(b, "Edge inset:", {
        min = 0, max = 30, step = 1, suffix = "px",
        get = function() return tonumber(frameData(key).textInset) or 4 end,
        set = function(v) frameData(key).textInset = v end,
    }, "Inset of the left and right texts (and a side-placed name) from the bar's ends.")
    fontBlock(b, "Health font", key, "healthFont", fonts.health)

    section(b, "Power text")
    slotDropdowns(b, key, "power", { "none", "none", "current" })
    charMaxCheckbox(b, key, "power")
    fontBlock(b, "Power font", key, "powerFont", fonts.power)

    return finish(b, shell)
end

-- ── Dark Mode ────────────────────────────────────────────────────────────────
local function darkGetter(field, fallback)
    return function()
        local v = darkData()[field]
        if v == nil then return fallback end
        return v
    end
end

local function darkSetter(field)
    return function(v) darkData()[field] = v end
end

local function buildDarkPanel(parent)
    local shell, panel = makeScrollPanel(parent)
    local b = newBuilder(panel, "Dark Mode")

    checkbox(b, "Enable Dark Mode",
        { "Greys out and darkens Blizzard's frame art: unit frame borders, minimap ring and buttons, cast bar borders and the action bar.",
          "Needs Frames enabled on the General tab. Works whether or not the frames are restyled." },
        darkGetter("enabled", false), darkSetter("enabled"))
    stepper(b, "Brightness:", {
        min = 0, max = 100, step = 5, suffix = "%",
        get = function() return tonumber(darkData().brightness) or 30 end,
        set = function(v) darkData().brightness = v end,
    }, "Brightness of the darkened art: 0 is black, 100 is only greyed.")

    section(b, "Darken")
    checkbox(b, "Unit frames",
        "Player, target, target of target, pet and party frame borders.",
        darkGetter("unitFrames", true), darkSetter("unitFrames"))
    checkbox(b, "Minimap",
        "The minimap ring, zone bar, zoom buttons, clock and every minimap button's ring, including other addons'.",
        darkGetter("minimap", true), darkSetter("minimap"))
    checkbox(b, "Cast bars",
        "Cast bar borders for you, your pet and your target.",
        darkGetter("castBars", true), darkSetter("castBars"))
    checkbox(b, "Action bars",
        "Blizzard's action bar art, gryphons and button borders.",
        darkGetter("actionBars", true), darkSetter("actionBars"))

    section(b, "Elite dragons")
    checkbox(b, "Keep target dragons in color",
        "Keeps an elite target's dragon gold over the darkened frame. Rare (silver) dragons stay grey.",
        darkGetter("colorTargetDragon", true), darkSetter("colorTargetDragon"))
    checkbox(b, "Keep your own dragon in color",
        "The same for the dragon chosen under Player > Elite dragon.",
        darkGetter("colorPlayerDragon", false), darkSetter("colorPlayerDragon"))

    return finish(b, shell)
end

-- ── Absorbs ──────────────────────────────────────────────────────────────────
local function absorbGetter(field, fallback)
    return function()
        local v = absorbData()[field]
        if v == nil then return fallback end
        return v
    end
end

local function absorbSetter(field)
    return function(v) absorbData()[field] = v end
end

local function buildAbsorbPanel(parent)
    local shell, panel = makeScrollPanel(parent)
    local b = newBuilder(panel, "Absorbs")

    checkbox(b, "Show absorb shields",
        { "Shows Power Word: Shield, Ice Barrier, Mana Shield, wards, Sacrifice and protection potions on health bars, shrinking as they absorb damage.",
          "Classic Era doesn't report shield sizes, so they're estimated from the spell (and your +healing for your own), then learned exactly once a caster's shield is seen to break.",
          "Needs Frames enabled on the General tab." },
        absorbGetter("enabled", true), absorbSetter("enabled"))

    section(b, "Show on")
    checkbox(b, "Raid frames",
        "Blizzard's raid frames, and its raid-style party frames.",
        absorbGetter("raidFrames", true), absorbSetter("raidFrames"))
    checkbox(b, "Player and target frames",
        "Drawn on the health bar, restyled or not. Use the Absorb text format under Player Text and Target Text for the number.",
        absorbGetter("unitFrames", true), absorbSetter("unitFrames"))

    section(b, "Look")
    checkbox(b, "Carry on over the health bar",
        "A shield larger than the missing health wraps back over the health so its full size shows. Off: it stops at the end of the bar.",
        absorbGetter("overflow", true), absorbSetter("overflow"))
    checkbox(b, "Glow where it overflows",
        "A bright edge where an overflowing shield begins.",
        absorbGetter("glow", true), absorbSetter("glow"))

    local secs = Frames.absorbPreviewSeconds or 15
    local preview = flatButton(panel, "Preview (" .. secs .. "s)", 120, 22)
    place(b, preview, -14)
    preview:SetScript("OnClick", function()
        if Frames.previewAbsorbs then Frames.previewAbsorbs() end
    end)
    attachTooltip(preview, "Preview",
        "Shows a test shield (a third of each unit's health) on every frame for"
            .. secs .. "seconds. Frames and Absorbs must both be on.")

    return finish(b, shell)
end

-- ── Tab ──────────────────────────────────────────────────────────────────────
-- Seven sub-tabs, sized to fit the window at its narrowest.
local function buildFramesShell(parent)
    local panel, _, _, addSubTab = makeSubTabPanel(parent, { hidden = true })

    addSubTab("general",    "General",     70, buildGeneralPanel)
    addSubTab("player",     "Player",      60, function(content) return buildFramePanel(content, "player") end)
    addSubTab("playerText", "Player Text", 90, function(content) return buildTextPanel(content, "player") end)
    addSubTab("target",     "Target",      60, function(content) return buildFramePanel(content, "target") end)
    addSubTab("targetText", "Target Text", 90, function(content) return buildTextPanel(content, "target") end)
    addSubTab("dark",       "Dark Mode",   85, buildDarkPanel)
    addSubTab("absorbs",    "Absorbs",     70, buildAbsorbPanel)

    selectSubTab(panel, "general")
    return panel
end

UI.RegisterTab({ key = "frames", label = "Frames", order = 62, group = "interface",
    desc = "Player and target frames, texts, absorbs and dark mode",
    build = buildFramesShell,
    status = function()
        local d = addon.db and addon.db.settings and addon.db.settings.frames
        return d and d.enabled or false
    end })
