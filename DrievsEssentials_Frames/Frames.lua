-- Frames module: engine. Loads only alongside core (## Dependencies), so the
-- shared namespace always exists.
local addon = _G.DrievEssentials
if not addon then return end

local Font = addon.Font

-- Blizzard's own PlayerFrame and TargetFrame are restyled IN PLACE rather than
-- replaced. They are secure unit buttons carrying the click-targeting, the
-- right-click menu, the target's auras, cast bar, combo points and target-of-
-- target, and rebuilding all of that to change how the bars look would be a
-- second unit frame addon. Everything touched here is a texture, a font string or
-- a status bar hanging off those buttons — none of it protected — so it is all
-- safe to change mid-combat.
--
-- Two rules keep it taint-free:
--   • Blizzard's code is only ever POST-hooked (hooksecurefunc), never replaced,
--     and nothing of ours is called from inside its execution.
--   • No field is ever written onto a Blizzard frame. Everything we need to
--     remember lives in this file's own tables, keyed by the frame.

local MEDIA      = "Interface\\AddOns\\DrievsEssentials_Frames\\Textures\\"
local BLIZZ_BAR  = "Interface\\TargetingFrame\\UI-StatusBar"
local BLIZZ_GLOW = "Interface\\CharacterFrame\\UI-Player-Status"

-- ── Settings ─────────────────────────────────────────────────────────────────
-- One font default per piece of text, shared by both frames' blocks and by the
-- settings panel's "reset" view of them.
local NAME_FONT   = Font.New({ size = 10 })
local HEALTH_FONT = Font.New({ size = 10 })
local POWER_FONT  = Font.New({ size = 9 })

-- Both frames carry the same block; `extra` adds the player-only keys.
local function frameDefaults(extra)
    local t = {
        enabled     = true,
        -- The name box merged into the health box, so the bar is roughly twice
        -- as tall and the name sits inside it.
        fat         = true,
        hidePower   = false,
        healthColor = "class",       -- "class" | "reaction" | "blizzard" | "custom"
        customColor = { 0.10, 0.80, 0.10 },
        -- Name: anchored at one of the nine points of the name area (the health
        -- bar itself when fat, the name box above it otherwise). The font
        -- block's own X/Y offsets nudge it from there.
        showName    = true,
        namePoint   = "TOP",
        nameColor   = "white",       -- "white" | "class" | "reaction" | "gold"
        nameFont    = Font.New({ size = 10 }),
        -- Cut the name off after nameMaxChars characters.
        nameTruncate = false,
        nameMaxChars = 12,
        -- Up to three strings per bar, each showing any one format.
        healthLeft   = "percent",
        healthCenter = "none",
        healthRight  = "current",
        -- "auto" drops them below the name when it's at the top of a fat bar.
        healthPlace  = "auto",       -- "auto" | "top" | "middle" | "bottom"
        healthFont   = Font.New({ size = 10 }),
        powerLeft    = "none",
        powerCenter  = "none",
        powerRight   = "current",
        powerFont    = Font.New({ size = 9 }),
        -- A Current or Max slot reads Current / Max while the character panel
        -- is open.
        healthCharMax = false,
        powerCharMax  = false,
        textInset    = 4,            -- px in from the bar's ends for left/right text
    }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end

local DEFAULTS = {
    -- Off until asked for, like every module: with it off nothing of
    -- Blizzard's is touched at all.
    enabled       = false,
    healthTexture = "Blizzard",
    powerTexture  = "Blizzard",
    numberStyle   = "full",          -- "full" 8419 | "short" 8.4k | "grouped" 8,419
    statusText    = true,            -- Dead / Ghost / Offline in place of the numbers
    -- Work out the real health of units the client only gives as a percentage
    -- (Health.lua).
    estimateHealth = true,
    player = frameDefaults({
        -- A dragon around your own portrait, purely cosmetic.
        elite     = "none",          -- "none" | "elite" | "rare" | "rareelite"
        hideLevel = false,           -- drop the level circle once you're max level
    }),
    target = frameDefaults(),
    darkMode = {
        enabled    = false,
        brightness = 30,             -- % of normal the darkened art is drawn at
        unitFrames = true,
        minimap    = true,
        castBars   = true,
        actionBars = true,
        -- Dark Mode greys the gold out of an elite dragon along with the rest
        -- of the frame. These paint a coloured copy of the dragon back over it.
        colorTargetDragon = true,
        colorPlayerDragon = false,
    },
    -- Absorb shields drawn on the health bars (Absorbs.lua).
    absorbs = {
        enabled    = true,
        raidFrames = true,
        unitFrames = true,           -- player and target
        overflow   = true,           -- a shield bigger than the missing health
                                     -- carries on over the end of the health
        glow       = true,           -- where that excess begins
    },
}

addon.RegisterDefaults("frames", DEFAULTS)

if addon.RegisterProfileSection then
    addon.RegisterProfileSection({ key = "frames", label = "Frames", order = 62,
        settings = { "frames" } })
end

local function settings()
    return addon.db and addon.db.settings and addon.db.settings.frames
end

local function moduleOn()
    local s = settings()
    return (s and s.enabled) and true or false
end

-- The live block for one frame, or its defaults before the profile is loaded.
local function cfg(key)
    local s = settings()
    return (s and s[key]) or DEFAULTS[key]
end

local function styledOn(key)
    local s = settings()
    return (s and s.enabled and s[key] and s[key].enabled) and true or false
end

-- The brightness (0..1) a Dark Mode group is painted at, or nil while that
-- group isn't being darkened — so a caller's `if v then` is "is it on".
local function darkValue(group)
    local s = settings()
    local d = s and s.enabled and s.darkMode
    if not (d and d.enabled and d[group] ~= false) then return nil end
    local v = (tonumber(d.brightness) or 30) / 100
    return math.max(0, math.min(1, v))
end

-- ── Art ──────────────────────────────────────────────────────────────────────
-- Every frame sheet is the same 256x128 layout, whichever family it comes from,
-- so the geometry below holds for any classification. The families differ only
-- in where the dividers are drawn:
--   classic    — Blizzard's: name box, health box, power box
--   classicNP  — name box over a taller health box, no power box
--   fat        — the name box merged into the health box, power box below
--   fatNP      — one box
local FAMILY = { fat = "Fat", fatNP = "FatNoPower", classicNP = "NoPower" }
local ART    = { normal = "Normal", elite = "Elite", rare = "Rare",
                 rareelite = "RareElite", minus = "Minus", nolevel = "NoLevel" }
local STOCK  = {
    normal  = "Interface\\TargetingFrame\\UI-TargetingFrame",
    elite   = "Interface\\TargetingFrame\\UI-TargetingFrame-Elite",
    rare    = "Interface\\TargetingFrame\\UI-TargetingFrame-Rare",
    minus   = "Interface\\TargetingFrame\\UI-TargetingFrame-Minus",
    -- The client ships no three-box sheet without the level circle.
    nolevel = MEDIA .. "Classic\\NoLevel",
}

-- Returns the sheet and whether it must be desaturated to read as intended:
-- the stock family has no silver winged dragon of its own, so the gold one is
-- greyed instead.
local function artPath(layout, variant)
    local fam = FAMILY[layout]
    if fam then return MEDIA .. fam .. "\\" .. (ART[variant] or "Normal"), false end
    if variant == "rareelite" then return STOCK.elite, true end
    return STOCK[variant] or STOCK.normal, false
end

-- Bar placement per layout: the y of each bar's top edge below the frame's top,
-- and its height. Measured off the sheets — a bar runs a pixel or so under the
-- borders either side of its box, which the art then covers.
local GEOMETRY = {
    classic   = { hy = -45, hh = 12, py = -56 },
    classicNP = { hy = -45, hh = 22 },
    fat       = { hy = -27, hh = 27, py = -55 },
    fatNP     = { hy = -27, hh = 40 },
}
local BAR_X, BAR_W, POWER_H = 90, 119, 12

-- The rest / combat glow, redrawn around the fat health box.
local GLOW = { fat = MEDIA .. "PlayerStatus", fatNP = MEDIA .. "PlayerStatusNoPower" }

-- Classic Era draws a rare elite with the gold elite dragon (Blizzard's own
-- Vanilla override), so the target does too.
local function targetVariant()
    local c = UnitExists("target") and UnitClassification("target")
    if c == "worldboss" or c == "elite" or c == "rareelite" then return "elite" end
    if c == "rare"  then return "rare" end
    if c == "minus" then return "minus" end
    return "normal"
end

local function atMaxLevel()
    local cap = (GetMaxPlayerLevel and GetMaxPlayerLevel()) or MAX_PLAYER_LEVEL or 60
    return (UnitLevel("player") or 0) >= cap
end

local function playerVariant(c)
    local e = c.elite
    if e == "elite" or e == "rare" or e == "rareelite" then return e end
    if c.hideLevel and atMaxLevel() then return "nolevel" end
    return "normal"
end

-- ── Colours ──────────────────────────────────────────────────────────────────
-- Indexed like Blizzard's FACTION_BAR_COLORS (1 hated … 8 exalted), but
-- saturated: the stock shades read muddy on a flat bar texture.
local REACTION = {
    { 1.00, 0.15, 0.15 }, { 1.00, 0.15, 0.15 }, { 1.00, 0.45, 0.05 },
    { 1.00, 0.85, 0.10 }, { 0.15, 0.90, 0.25 }, { 0.15, 0.90, 0.25 },
    { 0.15, 0.90, 0.25 }, { 0.15, 0.90, 0.25 },
}

local function classColor(unit)
    local _, class = UnitClass(unit)
    local list = CUSTOM_CLASS_COLORS or RAID_CLASS_COLORS
    local c = class and list and list[class]
    if c then return c.r, c.g, c.b end
end

local function reactionColor(unit)
    -- Tagged by someone else: grey, the way Blizzard greys the name box.
    if not UnitPlayerControlled(unit) and UnitIsTapDenied and UnitIsTapDenied(unit) then
        return 0.5, 0.5, 0.5
    end
    local c = REACTION[UnitReaction(unit, "player") or 5] or REACTION[5]
    return c[1], c[2], c[3]
end

-- nil for "blizzard": the bar is left to Blizzard's own green.
local function healthColor(unit, c)
    local mode = c.healthColor
    if mode == "blizzard" then return nil end
    if not UnitIsConnected(unit) then return 0.5, 0.5, 0.5 end
    if mode == "custom" then
        local cc = c.customColor or DEFAULTS.player.customColor
        return cc[1] or 0, cc[2] or 1, cc[3] or 0
    end
    if mode == "class" and UnitIsPlayer(unit) then
        local r, g, b = classColor(unit)
        if r then return r, g, b end
    end
    return reactionColor(unit)
end

local function nameColor(unit, mode)
    if mode == "gold" then return 1, 0.82, 0 end
    if mode == "class" then
        if UnitIsPlayer(unit) then
            local r, g, b = classColor(unit)
            if r then return r, g, b end
        end
        return reactionColor(unit)
    end
    if mode == "reaction" then return reactionColor(unit) end
    return 1, 1, 1
end

-- ── Numbers ──────────────────────────────────────────────────────────────────
local function groupDigits(n)
    local s = tostring(n)
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

local function number(n)
    n = math.floor((n or 0) + 0.5)
    local style = (settings() or DEFAULTS).numberStyle
    if style == "short" then
        if n >= 1e6 then return ("%.1fm"):format(n / 1e6) end
        if n >= 1e5 then return ("%dk"):format(math.floor(n / 1e3)) end
        if n >= 1e3 then return ("%.1fk"):format(n / 1e3) end
        return tostring(n)
    elseif style == "grouped" then
        return groupDigits(n)
    end
    return tostring(n)
end

-- Floored, so a bar a sliver off full never reads 100%; anything alive reads
-- at least 1%. Multiplied before dividing: 57 / 100 * 100 is 56.999... and
-- would floor to 56.
local function percent(cur, max)
    if not max or max <= 0 then return 0 end
    if cur >= max then return 100 end
    local p = math.floor(cur * 100 / max)
    if p < 1 and cur > 0 then p = 1 end
    return p
end

-- The formats a text slot can show. Kept as a list for the settings dropdowns.
local FORMATS = {
    { value = "none",           label = "Nothing"               },
    { value = "current",        label = "Current (8419)"        },
    { value = "currentMax",     label = "Current / Max"         },
    { value = "percent",        label = "Percent (100%)"        },
    { value = "currentPercent", label = "Current (Percent)"     },
    { value = "deficit",        label = "Missing (-120)"        },
    { value = "max",            label = "Max"                   },
    { value = "absorb",         label = "Absorb (+942)"         },
    { value = "currentAbsorb",  label = "Current (+Absorb)"     },
}

local PERCENT_FORMATS = { percent = true, currentPercent = true }

-- `pctOnly` is a unit whose real health the client won't reveal (an enemy
-- player outside your group): the bar runs 0-100 and every number would be a
-- percentage dressed up as a value. Then only the slots that already asked for
-- a percentage show one — or, when none did, every value slot does, so the bar
-- is never left blank.
-- `absorb` is the shield on the unit (Absorbs.lua), shown only by the two absorb
-- formats and blank without one.
local function formatValue(kind, cur, max, pctOnly, percentShown, absorb)
    if not kind or kind == "none" then return "" end
    local p = percent(cur, max)
    if pctOnly then
        if PERCENT_FORMATS[kind] then return p .. "%" end
        -- A shield in real health means nothing beside a 0-100 bar.
        if kind == "absorb" or percentShown then return "" end
        if kind == "deficit" then return p < 100 and ("-" .. (100 - p) .. "%") or "" end
        return p .. "%"
    end
    absorb = absorb or 0
    if kind == "absorb" then return absorb > 0 and ("+" .. number(absorb)) or "" end
    if kind == "currentAbsorb" then
        return number(cur) .. (absorb > 0 and (" (+" .. number(absorb) .. ")") or "")
    end
    if kind == "current" then return number(cur) end
    if kind == "max" then return number(max) end
    if kind == "currentMax" then return number(cur) .. " / " .. number(max) end
    if kind == "percent" then return p .. "%" end
    if kind == "currentPercent" then return number(cur) .. " (" .. p .. "%)" end
    if kind == "deficit" then
        local miss = max - cur
        return miss > 0 and ("-" .. number(miss)) or ""
    end
    return ""
end

local function statusWord(unit)
    if not UnitIsConnected(unit) then return PLAYER_OFFLINE or "Offline" end
    if UnitIsGhost(unit) then return GHOST or "Ghost" end
    if UnitIsDead(unit) and not (UnitIsFeignDeath and UnitIsFeignDeath(unit)) then
        return DEAD or "Dead"
    end
end

-- ── Frame descriptors ────────────────────────────────────────────────────────
-- Filled at PLAYER_LOGIN. `mirrored` is the player frame: its art is the target
-- sheet flipped, and its bars hang off the left of the frame instead of the right.
local F = {}
local owner = {}      -- [Blizzard health/power bar] = descriptor
local ready = false

local function collect(...)
    local list = {}
    for i = 1, select("#", ...) do
        local r = select(i, ...)
        if r then list[#list + 1] = r end
    end
    return list
end

local function describe()
    local tf = TargetFrame
    local tex = tf and tf.textureFrame
    F.player = {
        key = "player", unit = "player", mirrored = true,
        frame      = PlayerFrame,
        border     = PlayerFrameTexture,
        health     = PlayerFrameHealthBar,
        power      = PlayerFrameManaBar,
        background = PlayerFrameBackground,
        glow       = PlayerStatusTexture,
        level      = PlayerLevelText,
        textLayer  = PlayerFrame.rightFrame and PlayerFrame.rightFrame.textFrame,
        -- Blizzard's own strings, faded out while ours stand in for them.
        replaced   = collect(PlayerName,
            PlayerFrameHealthBarText, PlayerFrameHealthBarTextLeft, PlayerFrameHealthBarTextRight,
            PlayerFrameManaBarText, PlayerFrameManaBarTextLeft, PlayerFrameManaBarTextRight),
    }
    F.target = {
        key = "target", unit = "target",
        frame          = tf,
        border         = (tf and tf.borderTexture) or TargetFrameTextureFrameTexture,
        health         = (tf and tf.HealthBar) or TargetFrameHealthBar,
        power          = (tf and tf.PowerBar) or TargetFrameManaBar,
        background     = (tf and tf.Background) or TargetFrameBackground,
        nameBackground = (tf and tf.nameBackground) or TargetFrameNameBackground,
        textLayer      = tex,
        replaced       = collect(tex and tex.Name or TargetFrameTextureFrameName,
            tex and tex.HealthBarText, tex and tex.HealthBarTextLeft, tex and tex.HealthBarTextRight,
            tex and tex.ManaBarText, tex and tex.ManaBarTextLeft, tex and tex.ManaBarTextRight,
            TargetFrameTextureFrameDeadText, TargetFrameTextureFrameUnconsciousText),
    }
    for _, d in pairs(F) do
        if d.health then owner[d.health] = d end
        if d.power  then owner[d.power]  = d end
    end
end

-- ── Text overlay ─────────────────────────────────────────────────────────────
-- A frame of our own over the art, holding every string we draw. It sits above
-- the layer Blizzard draws the frame border on, so the text is never under the
-- art, and it never takes the mouse — clicks still land on the unit button.
local SLOTS = { "Left", "Center", "Right" }

local function newString(parent)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    -- A string must have a font before SetText; the block replaces this on the
    -- first layout pass.
    fs:SetFontObject("GameFontHighlightSmall")
    fs:SetWordWrap(false)
    return fs
end

local function ensureOverlay(d)
    if d.overlay then return d.overlay end
    local o = CreateFrame("Frame", nil, d.frame)
    o:SetAllPoints(d.frame)
    local base = (d.textLayer and d.textLayer:GetFrameLevel()) or d.frame:GetFrameLevel()
    o:SetFrameLevel(base + 2)
    -- The area the name is placed in. Re-anchored per layout.
    o.nameBox = CreateFrame("Frame", nil, o)
    o.name = newString(o)
    o.health, o.power = {}, {}
    for _, slot in ipairs(SLOTS) do
        o.health[slot] = newString(o)
        o.power[slot]  = newString(o)
    end
    d.overlay = o
    return o
end

-- ── Elite dragon (Dark Mode) ─────────────────────────────────────────────────
-- Dark Mode desaturates the whole frame sheet, dragon included. This is just the
-- dragon, drawn over the darkened sheet in its own colour.
local DRAGON_GOLD = { 1, 0.816, 0.251 }

local function updateDragon(d, dv)
    local tex = d.border
    if not tex then return end
    local dm = (settings() or DEFAULTS).darkMode or DEFAULTS.darkMode
    local want = dv and ((d.key == "target" and dm.colorTargetDragon)
        or (d.key == "player" and dm.colorPlayerDragon))
    -- Only the winged dragons: the overlay is cut to their outline, and the rare
    -- one is silver to begin with.
    local winged = d.variant == "elite" or d.variant == "rareelite"
    if not (want and winged) then
        if d.dragon then d.dragon:Hide() end
        return
    end
    if not d.dragon then
        local dragon = tex:GetParent():CreateTexture(nil, "OVERLAY")
        dragon:SetTexture(MEDIA .. "EliteOverlay")
        d.dragon = dragon
    end
    local dragon = d.dragon
    local layer, sub = tex:GetDrawLayer()
    dragon:SetDrawLayer(layer, math.min((sub or 0) + 1, 7))
    dragon:ClearAllPoints()
    dragon:SetAllPoints(tex)
    dragon:SetTexCoord(tex:GetTexCoord())
    if d.variant == "rareelite" then
        dragon:SetDesaturated(true)
        dragon:SetVertexColor(1, 1, 1)
    else
        dragon:SetDesaturated(false)
        dragon:SetVertexColor(DRAGON_GOLD[1], DRAGON_GOLD[2], DRAGON_GOLD[3])
    end
    dragon:Show()
end

-- Desaturation and tint of the frame sheet itself: Dark Mode's, or none. Runs
-- whether or not the frame is styled, since Dark Mode works on Blizzard's own
-- art too. `d.tinted` remembers we've touched it, so turning everything off
-- puts it back exactly once instead of fighting anyone else who tints it.
local function paintBorder(d)
    local tex = d.border
    if not tex then return end
    local dv = moduleOn() and darkValue("unitFrames") or nil
    if not (dv or d.artDesat or d.tinted) then return end
    tex:SetDesaturated((dv ~= nil) or d.artDesat == true)
    local v = dv or 1
    tex:SetVertexColor(v, v, v)
    d.tinted = (dv ~= nil) or d.artDesat == true
    updateDragon(d, dv)
end

-- ── Health colour ────────────────────────────────────────────────────────────
-- Blizzard repaints the health bar green on every value change, so our colour is
-- re-asserted after each of its SetStatusBarColor calls. `painting` stops our
-- own call from re-entering the hook.
local painting = false

local function paintHealth(d)
    local bar = d.health
    if not (bar and d.active) then return end
    local r, g, b = healthColor(d.unit, cfg(d.key))
    if not r then return end
    painting = true
    bar:SetStatusBarColor(r, g, b)
    painting = false
end

-- ── Texts ────────────────────────────────────────────────────────────────────
-- The first `n` characters of a name, then "..." if anything was cut. Counted in
-- UTF-8 so an accented letter is never cut in half.
local function shorten(name, n)
    local count = 0
    for pos in name:gmatch("()[^\128-\191]") do
        count = count + 1
        if count > n then return name:sub(1, pos - 1):gsub("%s+$", "") .. "..." end
    end
    return name
end

local function updateName(d)
    local o = d.overlay
    if not o then return end
    local c = cfg(d.key)
    if not (d.active and c.showName and UnitExists(d.unit)) then
        o.name:SetText("")
        return
    end
    local name = UnitName(d.unit) or ""
    if c.nameTruncate then name = shorten(name, math.max(1, tonumber(c.nameMaxChars) or 12)) end
    o.name:SetText(name)
    local r, g, b = nameColor(d.unit, c.nameColor)
    Font.ApplyColor(o.name, c.nameFont, NAME_FONT, r, g, b)
end

local function charPanelOpen()
    return CharacterFrame and CharacterFrame:IsShown() and true or false
end

-- Current and Max widen to Current / Max while the character panel is open.
local CHAR_MAX = { current = true, max = true }

local function setSlots(strings, c, prefix, cur, max, pctOnly, absorb)
    local percentShown = false
    if pctOnly then
        for _, slot in ipairs(SLOTS) do
            if PERCENT_FORMATS[c[prefix .. slot]] then percentShown = true end
        end
    end
    local widen = c[prefix .. "CharMax"] and charPanelOpen()
    for _, slot in ipairs(SLOTS) do
        local kind = c[prefix .. slot]
        if widen and CHAR_MAX[kind] then kind = "currentMax" end
        strings[slot]:SetText(formatValue(kind, cur, max, pctOnly, percentShown, absorb))
    end
end

local function clearSlots(strings)
    for _, slot in ipairs(SLOTS) do strings[slot]:SetText("") end
end

local function updateHealth(d)
    local o = d.overlay
    if not o then return end
    if not (d.active and UnitExists(d.unit)) then clearSlots(o.health); return end
    local c, unit = cfg(d.key), d.unit
    local word = (settings() or DEFAULTS).statusText and statusWord(unit)
    if word then
        clearSlots(o.health)
        o.health.Center:SetText(word)
        return
    end
    local cur, max, pctOnly = addon.Frames.healthOf(unit)
    local absorb = addon.Frames.absorbOf and addon.Frames.absorbOf(unit) or 0
    setSlots(o.health, c, "health", cur, max, pctOnly, absorb)
end

local function updatePower(d)
    local o = d.overlay
    if not o then return end
    local unit = d.unit
    local max = UnitExists(unit) and UnitPowerMax(unit) or 0
    if not (d.active and not d.noPower and max > 0) or UnitIsDeadOrGhost(unit) then
        clearSlots(o.power)
        return
    end
    setSlots(o.power, cfg(d.key), "power", UnitPower(unit) or 0, max, false)
end

local function updateTexts(d)
    updateName(d)
    updateHealth(d)
    updatePower(d)
end

-- ── Text placement ───────────────────────────────────────────────────────────
local JUSTIFY = {
    TOPLEFT = "LEFT", LEFT = "LEFT", BOTTOMLEFT = "LEFT",
    TOP = "CENTER", CENTER = "CENTER", BOTTOM = "CENTER",
    TOPRIGHT = "RIGHT", RIGHT = "RIGHT", BOTTOMRIGHT = "RIGHT",
}
local NAME_PAD_Y = 3     -- the name's distance from a top or bottom edge
local TEXT_PAD_Y = 4     -- a bar text's, when placed at the top or bottom
local NAME_BOX_H = 17    -- the stock name box, above the health bar

-- Builds a point name from its two halves: "TOP" .. "LEFT" is "TOPLEFT", and
-- the middle of both is "CENTER".
local V_PART = { top = "TOP", middle = "", bottom = "BOTTOM" }
local H_PART = { Left = "LEFT", Center = "", Right = "RIGHT" }

local function healthPlacement(c)
    local place = c.healthPlace or "auto"
    if place ~= "auto" then return place end
    -- Out of the name's way when it shares the bar.
    if c.fat and c.showName then
        local p = c.namePoint or "TOP"
        if p:find("^TOP") then return "bottom" end
        if p:find("^BOTTOM") then return "top" end
    end
    return "middle"
end

local function placeSlots(strings, bar, block, def, inset, vert)
    for _, slot in ipairs(SLOTS) do
        local point = V_PART[vert] .. H_PART[slot]
        if point == "" then point = "CENTER" end
        local x = (slot == "Left" and inset) or (slot == "Right" and -inset) or 0
        local y = (vert == "top" and -TEXT_PAD_Y) or (vert == "bottom" and TEXT_PAD_Y) or 0
        Font.ApplyAt(strings[slot], block, def, {
            point = point, relativeTo = bar, relativePoint = point,
            x = x, y = y, justifyH = JUSTIFY[point],
        })
        Font.ApplyColor(strings[slot], block, def, 1, 1, 1)
    end
end

local function placeTexts(d, c, fat)
    local o = ensureOverlay(d)
    local inset = tonumber(c.textInset) or 4

    -- The name area: the bar itself when fat, else the name box sitting on it.
    local box = o.nameBox
    box:ClearAllPoints()
    if fat then
        box:SetAllPoints(d.health)
    else
        box:SetPoint("BOTTOMLEFT",  d.health, "TOPLEFT",  0, 1)
        box:SetPoint("BOTTOMRIGHT", d.health, "TOPRIGHT", 0, 1)
        box:SetHeight(NAME_BOX_H)
    end
    local p = JUSTIFY[c.namePoint] and c.namePoint or "TOP"
    local x = (p:find("LEFT") and inset) or (p:find("RIGHT") and -inset) or 0
    local y = (p:find("^TOP") and -NAME_PAD_Y) or (p:find("^BOTTOM") and NAME_PAD_Y) or 0
    Font.ApplyAt(o.name, c.nameFont, NAME_FONT, {
        point = p, relativeTo = box, relativePoint = p, x = x, y = y, justifyH = JUSTIFY[p],
    })
    -- A fixed width is what truncates a long name instead of letting it run
    -- out over the portrait.
    o.name:SetWidth(BAR_W - inset * 2)

    placeSlots(o.health, d.health, c.healthFont, HEALTH_FONT, inset, healthPlacement(c))
    placeSlots(o.power,  d.power,  c.powerFont,  POWER_FONT,  inset, "middle")
end

-- ── Layout ───────────────────────────────────────────────────────────────────
local function placeBar(d, bar, y, h)
    bar:ClearAllPoints()
    if d.mirrored then
        bar:SetPoint("TOPLEFT", d.frame, "TOPLEFT", BAR_X, y)
    else
        bar:SetPoint("TOPRIGHT", d.frame, "TOPRIGHT", -BAR_X, y)
    end
    bar:SetSize(BAR_W, h)
end

local function barTexture(kind)
    local s = settings() or DEFAULTS
    return addon.FetchMedia("statusbar", s[kind]) or BLIZZ_BAR
end

local function setAlpha(list, a)
    for _, r in ipairs(list) do r:SetAlpha(a) end
end

-- The player's sheet is drawn at the size of the elite one, whatever it shows:
-- a dragon reaches past the plain frame's crop. Every sheet shares the layout,
-- so a dragonless one renders exactly as Blizzard's own crop would.
local function placePlayerBorder(tex, styled)
    tex:ClearAllPoints()
    if styled then
        tex:SetSize(232, 100)
        tex:SetPoint("CENTER", PlayerFrame, "CENTER", -17.5, -3.5)
        tex:SetTexCoord(1, 0.09375, 0, 0.78125)
    else
        tex:SetSize(193, 77)
        tex:SetPoint("CENTER", tex:GetParent(), "CENTER", 0, 0)
        tex:SetTexCoord(0.85546875, 0.1015625, 0.0625, 0.6640625)
    end
end

-- Blizzard's own layout, for a frame that's being handed back.
local function restoreFrame(d)
    if not d.restyled then return end
    d.restyled = false
    d.artDesat = false
    setAlpha(d.replaced, 1)
    if d.nameBackground then d.nameBackground:SetAlpha(1) end
    if d.power then d.power:SetAlpha(1) end
    if d.level then d.level:SetAlpha(1) end
    placeBar(d, d.health, -45, 12)
    placeBar(d, d.power, -56, POWER_H)
    d.health:SetStatusBarTexture(BLIZZ_BAR)
    d.power:SetStatusBarTexture(BLIZZ_BAR)
    -- Blizzard's own colours; it repaints the bar itself from the next change.
    if UnitIsConnected(d.unit) then
        d.health:SetStatusBarColor(0, 1, 0)
    else
        d.health:SetStatusBarColor(0.5, 0.5, 0.5)
    end
    if d.key == "player" then
        placePlayerBorder(d.border, false)
        d.border:SetTexture(STOCK.normal)
        d.variant = "normal"
        if d.glow then
            d.glow:SetTexture(BLIZZ_GLOW)
            d.glow:SetHeight(66)
        end
    else
        local c = UnitExists("target") and UnitClassification("target")
        local list = TARGET_FRAME_TEXTURES or STOCK
        local key = (c == "worldboss" and "elite") or (list[c] and c) or "normal"
        d.border:SetTexture(list[key] or STOCK.normal)
        -- Blizzard's own two backgrounds: a minus mob has no name box.
        d.background:ClearAllPoints()
        if c == "minus" then
            d.background:SetSize(119, 12)
            d.background:SetPoint("TOPRIGHT", d.frame, "TOPRIGHT", -89.5, -44)
        else
            d.background:SetSize(119, 25)
            d.background:SetPoint("TOPRIGHT", d.frame, "TOPRIGHT", -89.5, -26)
        end
    end
    if d.overlay then d.overlay:Hide() end
end

-- Everything that depends on the layout. Safe to run any number of times, and
-- re-run from the hooks below whenever Blizzard re-lays the frame itself.
local function layoutFrame(d)
    if not (d and d.frame) then return end
    d.active = styledOn(d.key)
    if d.key == "target" then d.variant = targetVariant() end
    if not d.active then
        restoreFrame(d)
        if d.key == "player" then d.variant = "normal" end
        paintBorder(d)
        return
    end
    d.restyled = true

    local c = cfg(d.key)
    if d.key == "player" then d.variant = playerVariant(c) end
    local noPower = c.hidePower or d.variant == "minus"
    local layout = (c.fat and "fat" or "classic") .. (noPower and "NP" or "")
    local g = GEOMETRY[layout]
    d.noPower = noPower

    -- Art
    local path, desat = artPath(layout, d.variant)
    d.artDesat = desat
    if d.key == "player" then placePlayerBorder(d.border, true) end
    d.border:SetTexture(path)
    if d.glow then
        d.glow:SetTexture(GLOW[layout] or BLIZZ_GLOW)
        d.glow:SetHeight(GLOW[layout] and 69 or 66)
    end
    if d.level then d.level:SetAlpha(d.variant == "nolevel" and 0 or 1) end

    -- Bars
    placeBar(d, d.health, g.hy, g.hh)
    placeBar(d, d.power, g.py or -56, POWER_H)
    d.power:SetAlpha(noPower and 0 or 1)
    d.health:SetStatusBarTexture(barTexture("healthTexture"))
    d.power:SetStatusBarTexture(barTexture("powerTexture"))
    if d.background and d.key == "target" then
        -- One dark backing behind every box, so the empty part of each bar
        -- reads the same.
        d.background:ClearAllPoints()
        d.background:SetSize(119, 41)
        d.background:SetPoint("TOPRIGHT", d.frame, "TOPRIGHT", -89.5, -26)
    end
    -- The reaction-coloured strip behind the name is part of the stock name
    -- box; a fat bar has no name box for it to fill.
    if d.nameBackground then d.nameBackground:SetAlpha(c.fat and 0 or 1) end

    -- Texts
    setAlpha(d.replaced, 0)
    placeTexts(d, c, c.fat)
    d.overlay:Show()

    paintBorder(d)
    paintHealth(d)
    updateTexts(d)
end

-- ── Hooks ────────────────────────────────────────────────────────────────────
local function installHooks()
    -- Blizzard re-lays the player frame's bars, name and background from scratch
    -- here (entering the world, leaving a vehicle).
    if PlayerFrame_ToPlayerArt then
        hooksecurefunc("PlayerFrame_ToPlayerArt", function()
            if moduleOn() then layoutFrame(F.player) end
        end)
    end

    -- Sets the target's sheet for its classification and re-sizes its background
    -- and power bar — run on every target change.
    local function onClassification()
        if moduleOn() or (F.target and F.target.restyled) then layoutFrame(F.target) end
    end
    if TargetFrame_CheckClassification then
        hooksecurefunc("TargetFrame_CheckClassification", onClassification)
    elseif TargetFrame and TargetFrame.CheckClassification then
        hooksecurefunc(TargetFrame, "CheckClassification", onClassification)
    end

    -- The power bar's texture is reset to Blizzard's every time its power type is
    -- re-read (a druid's form, a target change).
    if UnitFrameManaBar_UpdateType then
        hooksecurefunc("UnitFrameManaBar_UpdateType", function(bar)
            local d = bar and owner[bar]
            if d and d.active then bar:SetStatusBarTexture(barTexture("powerTexture")) end
        end)
    end

    for _, d in pairs(F) do
        if d.health then
            hooksecurefunc(d.health, "SetStatusBarColor", function()
                if not painting and d.active then paintHealth(d) end
            end)
        end
    end

    -- Opening or closing the character panel flips Current / Max on and off.
    if CharacterFrame then
        local function onCharPanel()
            for _, d in pairs(F) do
                if d.active then
                    updateHealth(d)
                    updatePower(d)
                end
            end
        end
        CharacterFrame:HookScript("OnShow", onCharPanel)
        CharacterFrame:HookScript("OnHide", onCharPanel)
    end
end

-- ── Events ───────────────────────────────────────────────────────────────────
local UNIT_EVENTS = {
    "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_POWER_UPDATE", "UNIT_POWER_FREQUENT",
    "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER", "UNIT_CONNECTION", "UNIT_NAME_UPDATE",
    "UNIT_FACTION", "UNIT_LEVEL",
}

local events = CreateFrame("Frame")

local function onUnitEvent(event, unit)
    local d = (unit == "player" and F.player) or (unit == "target" and F.target)
    if not (d and d.active) then return end
    if event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" or event == "UNIT_CONNECTION" then
        updateHealth(d)
        if event == "UNIT_CONNECTION" then paintHealth(d); updatePower(d) end
    elseif event == "UNIT_NAME_UPDATE" then
        updateName(d)
    elseif event == "UNIT_FACTION" then
        -- Tapped, flagged, made hostile: all recolour.
        paintHealth(d)
        updateName(d)
    elseif event == "UNIT_LEVEL" then
        -- Reaching max level swaps in the level-less sheet.
        if d.key == "player" and cfg("player").hideLevel then layoutFrame(d) end
    else
        updatePower(d)
    end
end

local function listen(on)
    if on then
        for _, e in ipairs(UNIT_EVENTS) do
            -- pcall: an event this client doesn't know is an error, not a no-op.
            pcall(events.RegisterUnitEvent, events, e, "player", "target")
        end
        events:RegisterEvent("PLAYER_TARGET_CHANGED")
        events:RegisterEvent("PLAYER_ENTERING_WORLD")
        events:RegisterEvent("PLAYER_DEAD")
        events:RegisterEvent("PLAYER_ALIVE")
        events:RegisterEvent("PLAYER_UNGHOST")
    else
        events:UnregisterAllEvents()
    end
end

events:SetScript("OnEvent", function(_, event, unit)
    if event == "PLAYER_TARGET_CHANGED" then
        -- The sheet and bars were already re-laid by the classification hook;
        -- the texts are ours to refresh.
        if F.target and F.target.active then
            paintHealth(F.target)
            updateTexts(F.target)
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        for _, d in pairs(F) do if d.active then updateTexts(d) end end
    elseif event == "PLAYER_DEAD" or event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        if F.player and F.player.active then updateTexts(F.player) end
    else
        onUnitEvent(event, unit)
    end
end)

-- ── Apply ────────────────────────────────────────────────────────────────────
-- The one re-derive entry point: every setting change and a profile switch come
-- back through here, and it hands back anything a disabled frame had changed.
local function applyAll()
    if not ready then return end
    layoutFrame(F.player)
    layoutFrame(F.target)
    listen(moduleOn())
    if addon.Frames.applyDark then addon.Frames.applyDark() end
    if addon.Frames.applyHealth then addon.Frames.applyHealth() end
    if addon.Frames.applyAbsorbs then addon.Frames.applyAbsorbs() end
end

-- The health strings of one frame, for a change that isn't a health event of its
-- own — a shield landing or being hit.
local function refreshHealth(unit)
    local d = F[unit]
    if d and d.active then updateHealth(d) end
end

local function paintBorders()
    for _, d in pairs(F) do paintBorder(d) end
end

local boot = CreateFrame("Frame")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function(self)
    self:UnregisterAllEvents()
    if not (PlayerFrame and TargetFrame) then return end
    describe()
    installHooks()
    ready = true
    applyAll()
end)

addon.Frames = {
    applyAll     = applyAll,
    paintBorders = paintBorders,
    refreshHealth = refreshHealth,
    darkValue    = darkValue,
    isEnabled    = moduleOn,
    formats      = FORMATS,
    fontDefaults = { name = NAME_FONT, health = HEALTH_FONT, power = POWER_FONT },
    defaults     = DEFAULTS,
    -- Filled in by DarkMode.lua, Health.lua and Absorbs.lua.
    applyDark    = nil,
    applyHealth  = nil,
    healthOf     = nil,
    applyAbsorbs = nil,
    absorbOf     = nil,
}
