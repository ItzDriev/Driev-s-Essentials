-- Nameplates module: the engine. Blizzard's plate frame is hidden and ours is
-- parented to the same base plate, so the base keeps doing the secure job of
-- positioning and click-targeting while everything drawn on it is ours.
local addon = _G.DrievEssentials
if not addon then return end

local Data = addon.NameplatesData
if not Data then return end

local NP = {}
addon.Nameplates = NP

local LSM   = LibStub and LibStub("LibSharedMedia-3.0", true)
local WHITE = "Interface\\Buttons\\WHITE8x8"

-- Aura duration reconstruction (core addon). Absent on a client that reports
-- real durations, so every use of it is guarded.
local Durations = addon.Durations

local function cfg()
    return addon.db and addon.db.settings and addon.db.settings.nameplates
end

local function isEnabled()
    local d = cfg()
    return (d and d.enabled == true) and true or false
end

-- ── Shared media ─────────────────────────────────────────────────────────────
-- Fetch's noDefault returns nil for uninstalled media rather than substituting
-- something unrelated, hence the explicit Blizzard fallbacks.
local function barTexture(name)
    return (LSM and name and LSM:Fetch("statusbar", name, true))
        or "Interface\\TargetingFrame\\UI-StatusBar"
end

-- ── Fonts ────────────────────────────────────────────────────────────────────
-- Every string on a plate is styled from core's shared font block (Font.lua):
-- face, size, outline, offset and drop shadow. The general block is the baseline
-- for all of them; a per-element block sits IN FRONT of it and only overrides
-- what it actually sets, which is why an element that was only ever given a
-- typeface still follows the general size and outline.
local FONT_DEFAULT = addon.Font.New({ font = "Expressway", size = 9 })

-- The keys each block used before it was a block. General kept a bare face name
-- beside fontSize/fontOutline; the per-element ones were the face alone, which
-- Adopt handles without a map.
local GENERAL_LEGACY = { size = "fontSize", outline = "fontOutline" }
local TOT_LEGACY     = { size = "totSize", outline = "totOutline", x = "totX", y = "totY" }

local function generalFont(g)
    return addon.Font.Adopt(g, "font", GENERAL_LEGACY)
end

-- The FLAG decides, not whether a font is picked, so unticking returns to the
-- general font instead of keeping whatever the picker was last left on. nil means
-- "nothing of its own", which is what Font.Apply reads as "use the fallback".
local function elementFont(g, key, legacy)
    if not g[key .. "Enabled"] then return nil end
    return addon.Font.Adopt(g, key, legacy)
end

-- Target of target is the exception: its size, outline, offset and shadow are its
-- own whether or not its tick box is on — that box has only ever governed the
-- face. Handed back through one reused scratch table, since this runs per plate.
local totScratch = {}

local function totFont(g)
    local blk = addon.Font.Adopt(g, "totFont", TOT_LEGACY)
    wipe(totScratch)
    for k, v in pairs(blk) do totScratch[k] = v end
    -- nil, not the stored face: Font.Apply then falls through to the general
    -- block, which is what "doesn't use its own font" means.
    if not g.totFontEnabled then totScratch.font = nil end
    return totScratch
end

-- The target-of-target settings a plate actually runs on: its unit type's own
-- block where that type has taken the element over, the general one otherwise.
-- The group holds a full copy rather than a sparse overlay (see
-- Data.TotOverrideBlock), so this is one lookup on a path that runs per plate at
-- 10Hz instead of a per-field merge.
--
-- The FLAG decides, not whether a block exists: unticking hands the general
-- settings back and keeps the copy for next time, the same way elementFont's
-- tick box works. The second return says which of the two answered, which is
-- what the general block's unit filter has to know — a type holding its own
-- block has already answered that question with its own enable switch.
local function totSettings(f, g)
    local grp = f.group
    if grp and grp.totOverride and type(grp.tot) == "table" then
        return grp.tot, true
    end
    return g, false
end

-- ── Small helpers ────────────────────────────────────────────────────────────
local function pct(v, fallback)
    return (tonumber(v) or fallback or 100) / 100
end

-- The interface scale. Everything a plate draws is sized against this rather
-- than WorldFrame's fixed scale of 1 — see the note in updateStyle.
local function uiScale()
    local s = UIParent and UIParent:GetEffectiveScale()
    return (s and s > 0) and s or 1
end

local function rgb(t, r, g, b)
    if type(t) == "table" then return t[1] or r or 1, t[2] or g or 1, t[3] or b or 1 end
    return r or 1, g or 1, b or 1
end

local function shortNum(v)
    v = v or 0
    if v >= 1000000 then return string.format("%.1fm", v / 1000000) end
    if v >= 1000    then return string.format("%.1fk", v / 1000) end
    return tostring(math.floor(v))
end

-- GUIDs look like "Creature-0-3777-533-15170-16142-000136DF91"; the sixth field
-- is the NPC (creature template) ID. Players have no such ID, hence the nil.
local function npcIDFromGUID(guid)
    if not guid then return nil end
    local kind, _, _, _, _, id = strsplit("-", guid)
    if kind == "Creature" or kind == "Vehicle" or kind == "Pet" then
        return tonumber(id)
    end
    return nil
end

-- Friendly units reuse the matching enemy group's layout.
local function unitKind(unit)
    local player = UnitIsPlayer(unit)
    local hostile = UnitCanAttack("player", unit)
    if player then return hostile and "enemyPlayer" or "friendlyPlayer" end
    return hostile and "enemyNPC" or "friendlyNPC"
end

local function groupFor(d, kind)
    if kind == "enemyPlayer" or kind == "friendlyPlayer" then return d.enemyPlayer end
    return d.enemyNPC
end

-- ── Blizzard's own plate ─────────────────────────────────────────────────────
-- Blizzard re-shows plate.UnitFrame whenever it reassigns a unit, so a one-off
-- Hide() doesn't hold. The OnShow hook is installed once per plate and gated on
-- a flag, which is what lets the module be switched off without a /reload.
local function setBlizzardShown(base, show)
    local uf = base and base.UnitFrame
    if not uf then return end
    uf.drievForceHide = not show
    if not uf.drievHooked then
        uf.drievHooked = true
        uf:HookScript("OnShow", function(self)
            if self.drievForceHide then self:Hide() end
        end)
    end
    if show then uf:Show() else uf:Hide() end
end

-- ── Pixel-snapped borders ────────────────────────────────────────────────────
-- A backdrop's edgeFile is one tiled art file whose sides and corners each round
-- to physical pixels independently. Plates are scaled (camera + our own
-- settings), so that rounding differs per side and the ring wobbles in
-- thickness. Four flat textures each snapped to whole pixels can't. PixelUtil is
-- absent on older clients, hence the passthrough fallbacks.
local pxSetPoint = (PixelUtil and PixelUtil.SetPoint)
    or function(region, ...) region:SetPoint(...) end
local pxSetWidth = (PixelUtil and PixelUtil.SetWidth)
    or function(region, w) region:SetWidth(w) end
local pxSetHeight = (PixelUtil and PixelUtil.SetHeight)
    or function(region, h) region:SetHeight(h) end

local BORDER_SIDES = { "top", "bottom", "left", "right" }

local function createBorder(parent, subLayer)
    local border = {}
    for _, side in ipairs(BORDER_SIDES) do
        local tex = parent:CreateTexture(nil, "OVERLAY", nil, subLayer)
        tex:SetTexture(WHITE)
        border[side] = tex
    end
    return border
end

local function setBorderShown(border, shown)
    for _, side in ipairs(BORDER_SIDES) do
        border[side]:SetShown(shown and true or false)
    end
end

local function paintBorder(border, r, g, b, a)
    for _, side in ipairs(BORDER_SIDES) do
        border[side]:SetVertexColor(r, g, b, a or 1)
    end
end

-- Edges sit OUTSIDE `target`, pushed a further `inset` out so rings can stack
-- without either knowing the other's thickness. All four snap with the same size
-- against the same effective scale, so they round to the same pixel count.
-- `size` doubles as the minimum-pixel floor, so a scaled-down plate can't round
-- its border away to nothing.
--
-- CORNERS: only the side strips measure against `target`; top and bottom span
-- between the sides' outer edges, so corners close by construction. Arithmetic
-- fails here — Round(size + inset) ~= Round(inset) + Round(size).
local function layoutBorder(border, target, size, inset)
    inset = inset or 0

    border.left:ClearAllPoints()
    pxSetPoint(border.left, "TOPRIGHT",    target, "TOPLEFT",    -inset,  inset)
    pxSetPoint(border.left, "BOTTOMRIGHT", target, "BOTTOMLEFT", -inset, -inset)
    pxSetWidth(border.left, size, size)

    border.right:ClearAllPoints()
    pxSetPoint(border.right, "TOPLEFT",    target, "TOPRIGHT",    inset,  inset)
    pxSetPoint(border.right, "BOTTOMLEFT", target, "BOTTOMRIGHT", inset, -inset)
    pxSetWidth(border.right, size, size)

    -- Plain SetPoint, not the snapping one: these offsets are zero, so there is
    -- nothing here to round and nothing that can drift off the sides.
    border.top:ClearAllPoints()
    border.top:SetPoint("BOTTOMLEFT",  border.left,  "TOPLEFT",  0, 0)
    border.top:SetPoint("BOTTOMRIGHT", border.right, "TOPRIGHT", 0, 0)
    pxSetHeight(border.top, size, size)

    border.bottom:ClearAllPoints()
    border.bottom:SetPoint("TOPLEFT",  border.left,  "BOTTOMLEFT",  0, 0)
    border.bottom:SetPoint("TOPRIGHT", border.right, "BOTTOMRIGHT", 0, 0)
    pxSetHeight(border.bottom, size, size)
end

-- ── Plate construction ───────────────────────────────────────────────────────
local plates = {}   -- [blizzard base plate] = our frame
local active = {}   -- [unit token]          = our frame
-- [unit GUID] = our frame. The combat log identifies units by GUID only, so an
-- aura event has no way back to a plate without this.
local byGUID = {}

-- The threat indicators — the light drawn round a plate from the
-- threatIndicator block. Declared up here because buildPlate builds their
-- textures; filled in after the colouring section, next to the threat helpers
-- it reads. One table rather than a local apiece, for the reason Cast and
-- Icons are tables: this chunk is one local short of Lua's 200.
local Aggro = {}

-- ── Aura rows ────────────────────────────────────────────────────────────────
-- One row per aura kind, sized to fit however many icons show; the growth
-- setting picks which edge pins to the bar.
local function createAuraRow(f)
    local row = CreateFrame("Frame", nil, f)
    row:SetSize(1, 1)
    row.icons = {}
    row.shown = 0
    row:Hide()
    return row
end

-- Icons are built on demand and pooled on the row, so a mob wearing eight
-- tracked debuffs costs eight frames once, not once per pull.
local function auraIcon(row, index)
    local b = row.icons[index]
    if b then return b end

    b = CreateFrame("Frame", nil, row)
    b:Hide()

    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints(b)
    -- The standard icon-art crop, same as the cast and quest icons: 64x64 files
    -- with a border baked in that everything else trims off the same way.
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    -- Four flat, pixel-snapped textures rather than a backdrop edge, for exactly
    -- the reason spelled out above createBorder: these sit on a scaled frame.
    b.border = createBorder(b, 5)

    b.cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
    b.cd:SetAllPoints(b)
    b.cd:SetDrawEdge(false)
    -- The swipe is the point, its numbers aren't: this module draws the timer itself
    -- so it follows the font settings, and so OmniCC doesn't stack a second one.
    if b.cd.SetHideCountdownNumbers then b.cd:SetHideCountdownNumbers(true) end

    -- Text on its own frame above the cooldown, so a nearly-expired aura's swipe
    -- doesn't darken its own numbers into nothing.
    local text = CreateFrame("Frame", nil, b)
    text:SetAllPoints(b)
    b.textLayer = text

    b.count = text:CreateFontString(nil, "OVERLAY")
    b.count:SetPoint("TOPRIGHT", b, "TOPRIGHT", 1, 1)
    b.count:SetJustifyH("RIGHT")

    -- Inside the icon rather than under it: the two rows stack, and a timer
    -- hanging below the debuff row would land on the health bar.
    b.timer = text:CreateFontString(nil, "OVERLAY")
    b.timer:SetPoint("BOTTOM", b, "BOTTOM", 0, 0)
    b.timer:SetJustifyH("CENTER")

    local lvl = row:GetFrameLevel() or 0
    b:SetFrameLevel(lvl + 1)
    b.cd:SetFrameLevel(lvl + 2)
    text:SetFrameLevel(lvl + 3)

    row.icons[index] = b
    return b
end

-- Every piece carries an EXPLICIT frame level, so raising the target's plate
-- must move the whole stack — bumping only `f` leaves its health bar at the old
-- absolute level, under the frames we were clearing.
local function setPlateLevel(f, level)
    f:SetFrameLevel(level)
    f.health:SetFrameLevel(level + 1)
    f.deco:SetFrameLevel(level + 2)
    f.overlay:SetFrameLevel(level + 3)
    f.cast:SetFrameLevel(level + 1)
    f.castOverlay:SetFrameLevel(level + 3)
    -- With the cast bar: both are bars drawn outside the plate's own rect.
    if f.totBar then f.totBar:SetFrameLevel(level + 1) end
    -- One above the overlay it sits on, so the coloured copy of the name lands
    -- over the spent one rather than under it.
    if f.totClip then f.totClip:SetFrameLevel(level + 4) end
    -- Child frame levels are absolute, not inherited, so re-levelling must walk the
    -- pooled aura icons too.
    if f.iconRows then
        for _, row in ipairs(f.iconRows) do
            row:SetFrameLevel(level + 4)
            for _, b in ipairs(row.icons) do
                b:SetFrameLevel(level + 5)
                b.cd:SetFrameLevel(level + 6)
                b.textLayer:SetFrameLevel(level + 7)
            end
        end
    end
    -- Above every one of them: see buildPlate. This is the top of the plate.
    if f.indLayer then f.indLayer:SetFrameLevel(level + 8) end
    -- And the bottom: the threat glow shares `f`'s own level, under the bar and
    -- its outlines, so whatever of it falls inside the plate is hidden by them.
    if f.aggroLayer then f.aggroLayer:SetFrameLevel(level) end
end

local function buildPlate(base)
    local f = CreateFrame("Frame", nil, base)
    f:SetPoint("CENTER", base, "CENTER", 0, 0)
    f:SetSize(124, 12)
    f:Hide()

    local lvl = (base:GetFrameLevel() or 0) + 1

    local health = CreateFrame("StatusBar", nil, f)
    health:SetAllPoints(f)
    health:SetMinMaxValues(0, 1)
    health:SetValue(1)
    f.health = health

    local hbg = health:CreateTexture(nil, "BACKGROUND")
    hbg:SetAllPoints(health)
    hbg:SetTexture(WHITE)
    f.healthBG = hbg

    -- ARTWORK sub-layer 3 sits over the bar's fill but under the overlay's text. ADD
    -- blend lightens whatever colour the bar is rather than washing it grey.
    local hover = health:CreateTexture(nil, "ARTWORK", nil, 3)
    hover:SetAllPoints(health)
    hover:SetTexture(WHITE)
    hover:SetBlendMode("ADD")
    hover:SetVertexColor(1, 1, 1)
    hover:Hide()
    f.hover = hover

    -- The execute range marker. On the bar itself rather than a frame above it,
    -- since "under" has to sit between two of the bar's own textures. Its layer,
    -- place and colour are all set in updateStyle; whether it shows, in
    -- updateHealth.
    local exec = health:CreateTexture(nil, "OVERLAY")
    exec:SetTexture(WHITE)
    exec:Hide()
    f.execMarker = exec

    -- Its glow, one ramp each side with the opaque edge against the line: the
    -- right one as the texture comes, the left one mirrored. ADD, so it reads as
    -- light on whatever is under it rather than a grey smear. Texture first and
    -- never again: SetTexture resets the vertex colour updateStyle tints it with.
    local glowL = health:CreateTexture(nil, "OVERLAY")
    glowL:SetTexture(Data.EXECUTE_GLOW_TEXTURE)
    glowL:SetTexCoord(1, 0, 0, 1)
    glowL:SetBlendMode("ADD")
    glowL:SetPoint("TOPRIGHT",    exec, "TOPLEFT")
    glowL:SetPoint("BOTTOMRIGHT", exec, "BOTTOMLEFT")
    glowL:Hide()
    f.execGlowL = glowL

    local glowR = health:CreateTexture(nil, "OVERLAY")
    glowR:SetTexture(Data.EXECUTE_GLOW_TEXTURE)
    glowR:SetBlendMode("ADD")
    glowR:SetPoint("TOPLEFT",    exec, "TOPRIGHT")
    glowR:SetPoint("BOTTOMLEFT", exec, "BOTTOMRIGHT")
    glowR:Hide()
    f.execGlowR = glowR

    -- Borders live here, not on `f`: `f` gets scaled, so a border parented to it
    -- would fatten when the plate is targeted. This frame counter-scales to undo
    -- `f`'s scale, pinning its effective scale to the base plate's. Children anchor
    -- to the bars, which resolves in screen space across the difference.
    local deco = CreateFrame("Frame", nil, f)
    deco:SetPoint("CENTER", f, "CENTER", 0, 0)
    deco:SetSize(1, 1)
    f.deco = deco

    -- Health outline (sub-layer 5) and the target ring just outside it (6).
    f.border = createBorder(deco, 5)

    -- Text on its own frame above the bar: FontStrings drawn directly on `f` would
    -- sit UNDER the health bar's textures, since the bar is a child at a higher level.
    local overlay = CreateFrame("Frame", nil, f)
    overlay:SetAllPoints(f)
    f.overlay = overlay

    f.name = overlay:CreateFontString(nil, "OVERLAY")
    f.name:SetPoint("BOTTOMLEFT", f, "TOPLEFT", 0, 3)
    f.name:SetJustifyH("LEFT")

    f.level = overlay:CreateFontString(nil, "OVERLAY")
    f.level:SetPoint("BOTTOMRIGHT", f, "TOPRIGHT", 0, 3)
    f.level:SetJustifyH("RIGHT")

    -- The guild tag. Word wrap OFF because it is given a width: guild names run to
    -- 24 characters and a wrapped one would silently become two lines, pushing
    -- whatever is under the plate out of place. Anchored in updateStyle.
    f.guild = overlay:CreateFontString(nil, "OVERLAY")
    f.guild:SetJustifyH("CENTER")
    f.guild:SetWordWrap(false)
    f.guild:Hide()

    -- One per slot in Data.HEALTH_TEXT_SLOTS, keyed by the slot's `key`. Anchored
    -- and shown in updateStyle, filled in updateHealth.
    f.healthTexts = {}
    for _, slot in ipairs(Data.HEALTH_TEXT_SLOTS) do
        local fs = overlay:CreateFontString(nil, "OVERLAY")
        fs:SetPoint(slot.point, health, slot.point, slot.edge, 0)
        fs:SetJustifyH(slot.point)
        f.healthTexts[slot.key] = fs
    end

    -- Deliberately given NO width: a FontString without one is exactly as wide as
    -- its text, so pinning its right edge makes a longer name grow leftwards.
    -- Anchored in updateStyle, which knows whether a cast bar is below.
    f.totText = overlay:CreateFontString(nil, "OVERLAY")
    f.totText:SetJustifyH("RIGHT")
    f.totText:Hide()

    -- Draining-name mode draws the name TWICE: this one underneath in the spent
    -- colour, and a coloured copy inside a frame cut to the health fraction. A
    -- FontString has no SetTexCoord, so clipping the frame is the only way to end
    -- the colour mid-letter. SetClipsChildren is checked, not assumed — without it
    -- the copy draws whole and the mode silently does nothing.
    local totClip = CreateFrame("Frame", nil, overlay)
    if totClip.SetClipsChildren then
        totClip:SetClipsChildren(true)
        f.totCanClip = true
    end
    totClip:Hide()
    f.totClip = totClip

    -- No width and anchored by its LEFT: the string runs off the clip's right
    -- edge and gets cut there, which is what makes the spend read right to left.
    f.totFill = totClip:CreateFontString(nil, "OVERLAY")
    f.totFill:SetJustifyH("LEFT")
    f.totFill:SetPoint("TOPLEFT", totClip, "TOPLEFT", 0, 0)

    -- A child of `f` rather than the overlay, so setPlateLevel owns its depth.
    -- Fractional min/max, set once: the bar's width is the NAME's width, which
    -- changes per unit, so the value must be a fraction of a fixed range.
    local totBar = CreateFrame("StatusBar", nil, f)
    totBar:SetMinMaxValues(0, 1)
    totBar:SetValue(1)
    totBar:Hide()
    f.totBar = totBar

    f.totBarBG = totBar:CreateTexture(nil, "BACKGROUND")
    f.totBarBG:SetAllPoints(totBar)
    f.totBarBG:SetTexture(WHITE)

    -- Target highlight: a second ring immediately outside the health bar's own
    -- outline, so it reads as an outline rather than tinting the bar itself.
    f.glow = createBorder(deco, 6)
    setBorderShown(f.glow, false)

    -- Sub-layer 6 puts these over the name and health text. Built here and hidden
    -- when unused — the frame is pooled, so picking up a marked mob must never have
    -- to create anything.
    f.raidIcon = overlay:CreateTexture(nil, "OVERLAY", nil, 6)
    f.raidIcon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcons")
    f.raidIcon:Hide()

    f.questIcon = overlay:CreateTexture(nil, "OVERLAY", nil, 6)
    -- Standard icon-art crop: these are 64x64 icons with a border baked in that
    -- everything else in the game trims off the same way.
    f.questIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f.questIcon:Hide()

    -- These four don't change while the plate is on the unit, so they're worked out
    -- on handover rather than on the tick. Each keeps its own crop: faction art and
    -- classification atlases crop differently from a spell icon.
    f.factionIcon = overlay:CreateTexture(nil, "OVERLAY", nil, 6)
    f.factionIcon:Hide()

    f.eliteIcon = overlay:CreateTexture(nil, "OVERLAY", nil, 6)
    f.eliteIcon:Hide()

    f.rareIcon = overlay:CreateTexture(nil, "OVERLAY", nil, 6)
    f.rareIcon:Hide()

    f.petIcon = overlay:CreateTexture(nil, "OVERLAY", nil, 6)
    f.petIcon:Hide()

    -- Its own frame rather than `overlay`: this is the one thing drawn OUTSIDE the
    -- health bar, so it overlaps the aura rows and edge icons, which sit at higher
    -- levels than the overlay. Anchored to `f`, covering the same rect.
    local indLayer = CreateFrame("Frame", nil, f)
    indLayer:SetAllPoints(f)
    f.indLayer = indLayer

    -- Six textures built either way: a preset draws EITHER four corners OR two
    -- sides, and the unused set is hidden — switching preset never rebuilds frames.
    f.indCorners, f.indSides = {}, {}
    for i = 1, 4 do
        local t = indLayer:CreateTexture(nil, "OVERLAY", nil, 7)
        t:Hide()
        f.indCorners[i] = t
    end
    for i = 1, 2 do
        local t = indLayer:CreateTexture(nil, "OVERLAY", nil, 7)
        t:Hide()
        f.indSides[i] = t
    end

    -- ── Cast bar ─────────────────────────────────────────────────────────────
    local cast = CreateFrame("StatusBar", nil, f)
    cast:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 0, -3)
    cast:SetPoint("TOPRIGHT", f, "BOTTOMRIGHT", 0, -3)
    cast:SetHeight(10)
    cast:SetMinMaxValues(0, 1)
    cast:Hide()
    f.cast = cast

    local cbg = cast:CreateTexture(nil, "BACKGROUND")
    cbg:SetAllPoints(cast)
    cbg:SetTexture(WHITE)
    f.castBG = cbg

    local castOverlay = CreateFrame("Frame", nil, cast)
    castOverlay:SetAllPoints(cast)
    f.castOverlay = castOverlay

    -- On `deco`, not castOverlay, for the same reason as the health outline: the
    -- cast bar is inside the scaled plate and its border must not scale with it.
    f.castBorder = createBorder(deco, 5)

    f.castIcon = castOverlay:CreateTexture(nil, "ARTWORK")
    f.castIcon:SetPoint("RIGHT", cast, "LEFT", -3, 0)
    f.castIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    f.castName = castOverlay:CreateFontString(nil, "OVERLAY")
    f.castName:SetPoint("LEFT", cast, "LEFT", 3, 0)
    f.castName:SetJustifyH("LEFT")

    f.castTime = castOverlay:CreateFontString(nil, "OVERLAY")
    f.castTime:SetPoint("RIGHT", cast, "RIGHT", -3, 0)
    f.castTime:SetJustifyH("RIGHT")

    -- Its own string rather than borrowing the spell name's: that one is pinned to
    -- the bar's left edge and this has to sit in the middle, and re-anchoring a
    -- shared string would leave the two fighting over it every time updateStyle ran.
    f.castInterrupt = castOverlay:CreateFontString(nil, "OVERLAY")
    f.castInterrupt:SetPoint("CENTER", cast, "CENTER", 0, 0)
    f.castInterrupt:SetJustifyH("CENTER")
    f.castInterrupt:Hide()

    -- ── Aura rows ────────────────────────────────────────────────────────────
    -- Built empty and anchored per-update, since both the anchor point and the
    -- strip's width depend on how many auras are showing.
    f.auraRows = {
        buffs   = createAuraRow(f),
        debuffs = createAuraRow(f),
    }

    -- Same kind of row, different feed and a corner of its own: boss mod timers
    -- go off the health bar's top left, clear of the two above.
    f.bossRow = createAuraRow(f)

    -- The special buff frames, keyed by frame id and built on demand — there are
    -- none until something is ticked onto one, and a plate that never meets a
    -- tracked aura never pays for them.
    f.specialRows = {}

    -- Every icon row, for passes that don't care which feed a row is on (frame
    -- levels, clearing on handover, ticking countdowns). Keyed rows above for those
    -- that do. Special frames append themselves as they're built.
    f.iconRows = { f.auraRows.buffs, f.auraRows.debuffs, f.bossRow }

    -- The threat glow's textures, on a frame of their own under the bar.
    Aggro.build(f)

    f.baseLevel = lvl
    setPlateLevel(f, lvl)
    return f
end

local function getPlate(base)
    local f = plates[base]
    if not f then
        f = buildPlate(base)
        plates[base] = f
    end
    return f
end

-- Split out of updateStyle because layoutBorder's pixel snapping resolves
-- against the plate's effective scale AT CALL TIME, so a rescale makes the
-- snapped sizes stale. `f.borderScale` records what they last snapped against.
local function layoutPlateBorders(f)
    local d = cfg()
    if not d then return end
    local g   = d.general
    local tgt = d.target or {}

    local pr, pg, pb = rgb(g.borderColor, 0, 0, 0)
    local bs = math.max(0, math.floor((tonumber(g.borderSize) or 1) + 0.5))

    -- Name-only plates have no bar to outline, and a ring drawn round the empty
    -- space where one would have been is worse than no ring at all.
    f.borderOn = bs > 0 and not f.nameOnly
    if f.borderOn then
        layoutBorder(f.border, f.health, bs, 0)
        paintBorder(f.border, pr, pg, pb, 1)
        setBorderShown(f.border, true)
        layoutBorder(f.castBorder, f.cast, bs, 0)
        paintBorder(f.castBorder, pr, pg, pb, 1)
    else
        setBorderShown(f.border, false)
    end
    -- The cast outline follows the cast BAR's visibility, not just the setting:
    -- it lives on `deco` now, which is always shown, so nothing hides it for us.
    setBorderShown(f.castBorder, f.borderOn and f.cast:IsShown())

    -- The target ring is pushed out by the health outline's thickness, so the two
    -- sit flush as inner black / outer white rather than smearing into one band.
    local hs = math.max(1, math.floor((tonumber(tgt.highlightSize) or 2) + 0.5))
    local hr, hg, hb = rgb(tgt.highlightColor, 1, 1, 1)
    layoutBorder(f.glow, f.health, hs, bs)
    paintBorder(f.glow, hr, hg, hb, 1)

    -- Tracked on `deco`, the frame the snapping resolved against. Reading it off `f`
    -- would see the target-scale animation and re-snap every frame of it.
    f.borderScale = f.deco:GetEffectiveScale()
end

-- Hiding the cast bar must take its outline with it: those textures are on
-- `deco`, which is always shown, so without this the outline was left floating
-- between casts.
local function showCast(f, shown)
    shown = shown and true or false
    f.cast:SetShown(shown)
    setBorderShown(f.castBorder, shown and f.borderOn)
end

-- Counter-scales the border frame so outlines keep the same on-screen thickness.
-- `f.decoScale` is where the borders should end up, so the counter-scale lands
-- there instead of on 1.
local function setPlateScale(f, scale)
    if not (scale and scale > 0) then scale = 1 end
    f.curScale = scale
    f:SetScale(scale)
    f.deco:SetScale((f.decoScale or 1) / scale)
    -- The click box offset rides along with every scale change: it is in base
    -- plate units like the pad it shares out, but an anchor offset is in `f`'s own
    -- scaled units, so the scale has to be divided back out. Positive lifts the box
    -- over the bar, which can only mean dropping the bar inside it — the client
    -- places the rect. Same CENTER point as buildPlate's, so this replaces it.
    f:SetPoint("CENTER", f:GetParent(), "CENTER", 0, -(f.clickOffsetY or 0) / scale)
end

-- Anchored by the icon's CENTRE to a point on the bar, so "LEFT, x = -10" means
-- "ten out from the left edge" whatever the icon's size. Up here because
-- updateStyle places them and runs long before that section.
local function layoutIcon(tex, anchorTo, opt)
    opt = opt or {}
    local size = math.max(4, tonumber(opt.size) or 14)
    tex:SetSize(size, size)
    tex:ClearAllPoints()
    tex:SetPoint("CENTER", anchorTo, opt.anchor or "LEFT",
        tonumber(opt.x) or 0, tonumber(opt.y) or 0)
end

local function iconOpts(d, key)
    local ic = d and d.icons
    return ic and ic[key] or nil
end

-- Not always the placement that was picked: a name-only plate has no bar, so an
-- edge placement would hang the name off a rect nobody can see. Those centre.
-- Shared by updateStyle and updateName so the two can't disagree.
local function namePlacementFor(f, grp)
    if f.nameOnly then return Data.NamePlacement("innerCenter") end
    return Data.NamePlacement(grp.namePlacement)
end

-- ── Styling (geometry, media, fonts) ─────────────────────────────────────────
-- Re-derived wholesale from settings rather than patched incrementally, so a
-- settings change and a fresh plate take the same path.
local function updateStyle(f)
    local d = cfg()
    if not (d and f.unit) then return end
    local g   = d.general
    local tgt = d.target or {}
    local grp = f.group

    -- Recomputed here rather than cached at attach: flagging for PvP changes the
    -- answer mid-session.
    --
    -- Deliberately NOT gated on UnitIsPlayer. Which family of unit this is has
    -- already been decided — `grp` is the enemyPlayer block for player plates and
    -- the enemyNPC block for everything else — so asking again here only excluded
    -- the units that fall between the two: an unflagged enemy's PET, their totems,
    -- their guardians. Those are not players, so they took the NPC block and kept a
    -- health bar you cannot touch, standing beside an owner who had already gone
    -- down to a name.
    --
    -- `nameOnlyAlways` is the same end state reached without asking the question at
    -- all — every plate of this kind, attackable or not. Read off `grp` like the
    -- rest, so it is per unit type; only the NPC block ships the key and only the
    -- NPC tab offers it, which is where wanting it is imaginable.
    local nameOnly = (grp.nameOnlyAlways
            or (grp.nameOnlyWhenSafe and not UnitCanAttack("player", f.unit)))
        and true or false
    f.nameOnly = nameOnly
    -- The general block is the fallback behind every per-element one below, so a
    -- setting an element doesn't carry comes from here.
    local base = generalFont(g)

    -- A Specific Unit override replaces the unit type's own size where ticked.
    local ov = f.override
    local w = (tonumber(ov and ov.useWidth  and ov.width)  or tonumber(grp.width)  or 124)
    local h = (tonumber(ov and ov.useHeight and ov.height) or tonumber(grp.height) or 12)
    f:SetSize(w, h)
    -- Kept for the threat glow, which is sized off the bar: `f` hangs off a
    -- restricted base plate, so asking it for its size isn't allowed.
    f.barW, f.barH = w, h

    -- Plate bases hang off WorldFrame, not UIParent, so nothing on them is touched
    -- by the interface scale. Folding UIParent's effective scale in puts plates in
    -- the same space as the rest of the UI, so one border unit is one physical
    -- pixel. Without it, at WorldFrame's scale of 1 one UI unit is ~1.9 physical
    -- pixels at 1440p and borders could only snap to 2px, 4px, 6px.
    local ui = uiScale()
    local scale = ui * pct(g.scale, 100)
        * pct(ov and ov.useScale and ov.scale or grp.scale, 100)
    if scale <= 0 then scale = 1 end
    f.decoScale = ui
    -- No target multiplier here: the engine grows the target's BASE plate by
    -- nameplateSelectedScale (pinPlateScales), which is what makes its click box
    -- grow too, and this frame inherits it. What it can't inherit is a 1px
    -- border, so the counter-scale takes the engine's growth back out — the same
    -- expression pinPlateScales writes to the CVar.
    if f.isTarget and tgt.enabled then f.decoScale = ui / pct(tgt.scale, 115) end

    -- Only the goal is set; the driver eases towards it (SCALE_RATE). `curScale` is
    -- nil for a plate that just picked up a unit, and that case DOES snap — a plate
    -- should appear at its size, not animate in from the last occupant's.
    -- Floored at the read, like clickPad: read by setPlateScale on every scale step.
    f.clickOffsetY = math.floor(tonumber(g.clickOffsetY) or 0)
    f.targetScale = scale
    if not f.curScale then
        setPlateScale(f, scale)
    else
        -- A target flip no longer moves the goal, so the ease has nothing to do
        -- and won't touch the borders or the click offset; both have to land
        -- here, at the scale the plate is already at.
        setPlateScale(f, f.curScale)
    end

    f.health:SetStatusBarTexture(barTexture(g.texture))
    local br, bg_, bb = rgb(g.bgColor, 0.08, 0.08, 0.10)
    f.healthBG:SetVertexColor(br, bg_, bb, pct(g.bgAlpha, 80))

    f.hover:SetAlpha(pct(g.hoverAlpha, 25))
    if g.hoverHighlight == false then
        f.hover:Hide()
    end
    -- Cleared, not set: the OnUpdate hover check owns this, and a stale answer from
    -- the previous occupant would stop it noticing the change.
    f.hovered = nil

    -- The group's own size still wins where it is set: it is a per-unit-type
    -- answer, and the font block is the shared one behind it.
    local nameCfg  = elementFont(g, "nameFont")
    local levelCfg = elementFont(g, "levelFont")
    local healthCfg = elementFont(g, "healthFont")
    local nameSize = tonumber(grp.nameSize) or addon.Font.Size(nameCfg, base)
    -- A name-only plate gets its own size: the one above was picked to share a bar
    -- with the level and health text, neither of which is on screen here.
    if nameOnly then nameSize = tonumber(grp.nameOnlySize) or nameSize end
    local nameDX, nameDY = addon.Font.Apply(f.name, nameCfg, base, nameSize)
    f.name:SetShown(grp.showName ~= false)

    -- Re-anchored from scratch, since the placements use different anchor points.
    -- Against the health bar rather than `f`, so inner placements land on the bar —
    -- the two share a rect today, but only the bar is guaranteed to.
    local place = namePlacementFor(f, grp)
    f.name:ClearAllPoints()
    f.name:SetPoint(place.point, f.health, place.rel,
        place.dx + (tonumber(grp.nameX) or 0) + nameDX,
        place.dy + (tonumber(grp.nameY) or 0) + nameDY)
    f.name:SetJustifyH(place.justify)
    -- The guild tag gets its own placement rather than following the name's: the
    -- name sits ON the bar by default and this is the line under it, so tying the
    -- two together would make the pair impossible to arrange. Anchored against the
    -- health bar like the name, so it holds its place on a name-only plate too —
    -- the bar keeps its geometry while hidden.
    local guildCfg  = elementFont(g, "guildFont")
    local guildSize = tonumber(grp.guildSize) or addon.Font.Size(guildCfg, base)
    local guildDX, guildDY = addon.Font.Apply(f.guild, guildCfg, base, guildSize)
    local gplace = Data.NamePlacement(grp.guildPlacement or "belowCenter")
    f.guild:ClearAllPoints()
    f.guild:SetPoint(gplace.point, f.health, gplace.rel,
        gplace.dx + (tonumber(grp.guildX) or 0) + guildDX,
        gplace.dy + (tonumber(grp.guildY) or 0) + guildDY)
    f.guild:SetJustifyH(gplace.justify)
    -- Bounded by the plate so a long guild name doesn't run off both sides of it.
    f.guild:SetWidth(math.max(10, f:GetWidth() or 0))
    -- Nothing recolours this as the fight goes on — no class colour, no threat —
    -- so its block colour is applied here with the styling rather than per update.
    addon.Font.ApplyColor(f.guild, guildCfg, base, 0.75, 0.75, 0.75)

    -- Re-anchored rather than left on its creation point, so the level's own font
    -- offsets aren't a pair of controls that quietly do nothing. Placed on the same
    -- nine-way anchor as the name and the guild, and set independently of both —
    -- its default puts it back on the corner it has always occupied. Anchored
    -- against the health bar for the same reason the name is: the bar keeps its
    -- geometry while hidden, and it is the thing the placements describe.
    local levelSize = tonumber(grp.levelSize) or nameSize
    local levelDX, levelDY = addon.Font.Apply(f.level, levelCfg, base, levelSize)
    local lplace = Data.NamePlacement(grp.levelPlacement or "aboveRight")
    f.level:ClearAllPoints()
    f.level:SetPoint(lplace.point, f.health, lplace.rel,
        lplace.dx + (tonumber(grp.levelX) or 0) + levelDX,
        lplace.dy + (tonumber(grp.levelY) or 0) + levelDY)
    f.level:SetJustifyH(lplace.justify)
    f.level:SetShown(not nameOnly and grp.showLevel ~= false)

    -- The bar carries its background, fill and hover highlight as children, so one
    -- call takes the lot. It keeps its geometry while hidden, which is what lets the
    -- name stay anchored to it.
    f.health:SetShown(not nameOnly)

    -- The three health texts share one font block. They, and the two cast strings
    -- below, are the plate's text that nothing recolours as the fight goes on, so
    -- their block colour is applied here with the rest of the styling. The name
    -- and the level are done in updateName instead, where a class or difficulty
    -- colour may claim them.
    --
    -- Re-anchored from scratch, since the font's own offsets and the nudge both
    -- move the point. A slot set to "none" is hidden here as well as emptied in
    -- updateHealth, so it can't hold a stale number from before it was switched off.
    local showHealth = not nameOnly and grp.showHealthText ~= false
    for _, slot in ipairs(Data.HEALTH_TEXT_SLOTS) do
        local fs = f.healthTexts[slot.key]
        local dx, dy = addon.Font.Apply(fs, healthCfg, base)
        addon.Font.ApplyColor(fs, healthCfg, base, 1, 1, 1)
        fs:SetShown(showHealth and (grp[slot.format] or "none") ~= "none")
        fs:ClearAllPoints()
        fs:SetPoint(slot.point, f.health, slot.point,
            slot.edge + (tonumber(grp[slot.x]) or 0) + dx,
            (tonumber(grp[slot.y]) or 0) + dy)
        fs:SetJustifyH(slot.point)
    end

    -- Execute range marker: a vertical line `executePercent` of the way along the
    -- bar, which fills left to right. Placed from the bar's width setting rather
    -- than measured, since nothing on a plate may be measured (restricted region).
    -- Hiding the bar for name-only takes the marker with it.
    --
    -- Only the look is set here. Whether it shows is updateHealth's, because "only
    -- once in range" turns on the health: clearing `execShown` makes the next
    -- health update re-apply it. fullUpdate runs that straight after this, and a
    -- marker that was already up is left up, so a target flip can't blink it.
    local exec, glowL, glowR = f.execMarker, f.execGlowL, f.execGlowR
    f.execShown = nil
    if grp.executeMarker then
        local mode = Data.EXECUTE_MARKER_MODE_BY_VALUE[grp.executeMarkerMode]
            or Data.EXECUTE_MARKER_MODES[1]
        -- "under" only works while the fill is above BACKGROUND. It is ARTWORK by
        -- default; pinned so a client that changes that can't quietly bury the
        -- fill under the line.
        local fill = f.health:GetStatusBarTexture()
        if fill then fill:SetDrawLayer("ARTWORK", 0) end
        exec:SetDrawLayer(mode.layer, mode.sub)
        glowL:SetDrawLayer(mode.layer, mode.glowSub)
        glowR:SetDrawLayer(mode.layer, mode.glowSub)

        local threshold = math.max(1, math.min(99, tonumber(grp.executePercent) or 20))
        local x = w * threshold / 100
        exec:ClearAllPoints()
        exec:SetPoint("TOP",    f.health, "TOPLEFT",    x, 0)
        exec:SetPoint("BOTTOM", f.health, "BOTTOMLEFT", x, 0)
        -- Widths in whole SCREEN pixels, set by updateHealth rather than here: see
        -- the snap there. Clearing `execScale` is what makes it re-run. The glow
        -- hangs off the line's edges, so only its width needs setting.
        f.execPx     = math.max(1, math.floor((tonumber(grp.executeMarkerWidth) or 2) + 0.5))
        f.execGlowPx = math.max(1, math.floor((tonumber(grp.executeMarkerGlowWidth) or 4) + 0.5))
        f.execScale  = nil

        local er, eg, eb = rgb(grp.executeMarkerColor, 1, 1, 1)
        local ea = math.max(0, math.min(1, pct(grp.executeMarkerAlpha, 100)))
        local ga = ea * math.max(0, math.min(1, pct(grp.executeMarkerGlowAlpha, 40)))
        exec:SetVertexColor(er, eg, eb, ea)
        glowL:SetVertexColor(er, eg, eb, ga)
        glowR:SetVertexColor(er, eg, eb, ga)

        f.execOn = true
        f.execGlowOn = grp.executeMarkerGlow and true or false
        f.execGate = grp.executeMarkerInRangeOnly and threshold or nil
    else
        f.execOn = false
        exec:Hide()
        glowL:Hide()
        glowR:Hide()
    end

    layoutIcon(f.raidIcon,    f.health, iconOpts(d, "raidMarker"))
    layoutIcon(f.questIcon,   f.health, iconOpts(d, "quest"))
    layoutIcon(f.factionIcon, f.health, iconOpts(d, "faction"))
    layoutIcon(f.eliteIcon,   f.health, iconOpts(d, "elite"))
    layoutIcon(f.rareIcon,    f.health, iconOpts(d, "rare"))
    layoutIcon(f.petIcon,     f.health, iconOpts(d, "pet"))

    -- Cast bar
    local ch = math.max(1, tonumber(grp.castHeight) or 10)
    local co = tonumber(grp.castOffset) or 3
    f.cast:ClearAllPoints()
    f.cast:SetPoint("TOPLEFT",  f, "BOTTOMLEFT",  0, -co)
    f.cast:SetPoint("TOPRIGHT", f, "BOTTOMRIGHT", 0, -co)
    f.cast:SetHeight(ch)
    f.cast:SetStatusBarTexture(barTexture(g.castTexture))
    f.castBG:SetVertexColor(br, bg_, bb, pct(g.bgAlpha, 80))
    f.castIcon:SetSize(ch, ch)
    f.castIcon:SetShown(grp.castShowIcon ~= false)
    -- The size the bar itself asks for: this text has to fit a bar whose height
    -- is its own setting, so it is what all three strings use until one is given
    -- a block of its own. A block takes over the size too — the settings page
    -- shows the number that will be used, and a block that quietly kept the
    -- bar's size would be showing something else.
    --
    -- Offsets come back from each Apply rather than being read once: all three
    -- are anchored at creation, so each block's nudge is folded into its anchor.
    local barSize = math.max(6, ch - 2)

    local castCfg  = elementFont(g, "castFont")
    local castSize = castCfg and addon.Font.Size(castCfg, base) or barSize
    local castDX, castDY = addon.Font.Apply(f.castName, castCfg, base, castSize)
    addon.Font.ApplyColor(f.castName, castCfg, base, 1, 1, 1)
    f.castName:ClearAllPoints()
    f.castName:SetPoint("LEFT", f.cast, "LEFT", 3 + castDX, castDY)

    -- The countdown keeps the general font and the bar's own size: it shares the
    -- bar with the name, and a number sized apart from the bar is a number that
    -- stops fitting on it.
    local timeDX, timeDY = addon.Font.Apply(f.castTime, nil, base, barSize)
    addon.Font.ApplyColor(f.castTime, nil, base, 1, 1, 1)
    f.castTime:ClearAllPoints()
    f.castTime:SetPoint("RIGHT", f.cast, "RIGHT", -3 + timeDX, timeDY)

    local kickCfg  = elementFont(g, "castInterruptFont")
    local kickSize = kickCfg and addon.Font.Size(kickCfg, base) or barSize
    local kickDX, kickDY = addon.Font.Apply(f.castInterrupt, kickCfg, base, kickSize)
    addon.Font.ApplyColor(f.castInterrupt, kickCfg, base, 1, 1, 1)
    f.castInterrupt:ClearAllPoints()
    f.castInterrupt:SetPoint("CENTER", f.cast, "CENTER", kickDX, kickDY)
    -- A kick flash owns the bar's text while it is up, so the two normal strings
    -- stay down even through a settings change; Cast.endInterrupt hands them back.
    local held = f.castHeld and true or false
    f.castName:SetShown(not held and grp.castShowName ~= false)
    f.castTime:SetShown(not held and grp.castShowTimer ~= false)
    f.castInterrupt:SetShown(held)

    -- Its own size, outline, offset and shadow rather than the shared ones: this
    -- line is over the world, not on a bar, so what it takes to stay readable is a
    -- different question. Its tick box governs the FACE alone, which is all it has
    -- ever meant — the rest was never inherited.
    -- This unit type's own block where it has one; see totSettings.
    local totSet  = totSettings(f, g)
    local totCfg  = totFont(totSet)
    local totSize = math.max(6, addon.Font.Size(totCfg, base))
    local totDX, totDY = addon.Font.Apply(f.totText, totCfg, base, totSize)

    -- The end NEAREST the corner is anchored, so the name runs inwards and the
    -- corner never moves however long it is. Hung off the cast bar rather than the
    -- health bar: the cast bar's rect is reserved whether casting or not, so
    -- anchoring above it would mean text a cast slides out from under. Both bars
    -- keep their geometry while hidden. The block's offsets move that corner
    -- rather than the text, so it keeps growing the same way wherever you put it.
    local totRight = (totSet.totAnchor or "bottomRight") ~= "bottomLeft"
    f.totText:ClearAllPoints()
    f.totText:SetPoint(totRight and "TOPRIGHT" or "TOPLEFT",
        (grp.showCastBar ~= false) and f.cast or f.health,
        totRight and "BOTTOMRIGHT" or "BOTTOMLEFT",
        totDX, -2 + totDY)
    -- Nothing rides on this while the FontString has no width, but it's what the
    -- field means — something later giving it one shouldn't right-align a left-hung
    -- name.
    f.totText:SetJustifyH(totRight and "RIGHT" or "LEFT")
    -- Opacity is relative to the plate's, so a faded plate fades this too.
    f.totText:SetAlpha(pct(totSet.totAlpha, 100))
    -- The coloured copy must be the same text, font and size, or the two wouldn't
    -- line up letter for letter. The alpha goes on the clip frame, since the copy is
    -- its region.
    addon.Font.Apply(f.totFill, totCfg, base, totSize)
    f.totClip:SetAlpha(pct(totSet.totAlpha, 100))

    -- Height and art only. Its width and its anchor both depend on how wide the
    -- NAME came out, which is a different answer for every unit it reports, so
    -- those are done in updateTargetOfTarget where the name is known.
    f.totBar:SetHeight(math.max(1, tonumber(totSet.totBarHeight) or 4))
    f.totBar:SetStatusBarTexture(barTexture(totSet.totBarTexture))
    f.totBarBG:SetVertexColor(br, bg_, bb, pct(g.bgAlpha, 80))

    -- Last: the rings anchor to the health and cast bars, and their pixel
    -- snapping resolves against the scale set above, so both have to be final.
    layoutPlateBorders(f)
end

-- ── Coloring ────────────────────────────────────────────────────────────────
-- Whether the mob is currently swinging at a raid member flagged Main Tank.
--
-- Read off the mob's own target rather than by walking the raid and comparing
-- threat: the client won't give a DPS everyone else's threat numbers, but who
-- the mob is hitting is right there. Assignments only exist in a raid, so this
-- is false throughout solo and party play.
local function mainTankHasAggro(unit)
    if not GetPartyAssignment then return false end
    local target = unit .. "target"
    if not UnitExists(target) then return false end
    -- Your own aggro is the caller's business and has already been handled;
    -- being the main tank yourself must not paint your own pulls as safe.
    if UnitIsUnit(target, "player") then return false end
    return GetPartyAssignment("MAINTANK", target) and true or false
end

-- "Fighting me" rather than "in combat": a mob brawling with another player
-- across the room is in combat, and it is neither yours to hold threat on nor
-- worth a plate in the foreground. Used by both the threat colouring below and
-- the bystander dim.
--
-- UnitThreatSituation answers directly where live, but Classic Era returns nil
-- for anything the player isn't on the threat table of — indistinguishable from
-- "no threat API". Hence the fallback: who is it actually swinging at.
local function engagedWithPlayer(unit)
    if not UnitAffectingCombat(unit) then return false end

    if UnitThreatSituation and UnitThreatSituation("player", unit) ~= nil then
        return true
    end

    local target = unit .. "target"
    if not UnitExists(target) then return false end
    if UnitIsUnit(target, "player") or UnitIsUnit(target, "pet") then return true end
    -- Group members count: in a dungeon the pack on the tank is the fight,
    -- whoever it happens to be hitting this second.
    if UnitPlayerOrPetInParty and UnitPlayerOrPetInParty(target) then return true end
    if UnitPlayerOrPetInRaid  and UnitPlayerOrPetInRaid(target)  then return true end
    return false
end

-- Returns (color, alarm, warning). A nil color means threat colouring doesn't
-- apply to this unit at all. The two flags are threat sorted into the tiers the
-- NPC colour overrides key off:
--
--   alarm   — DPS/healer with aggro on you, or a tank who has lost it entirely.
--   warning — DPS/healer climbing the list, or a tank losing grip on it.
--
-- Both modes map onto the same tiers deliberately. They used to be reported for
-- DPS/healer mode only, which meant that in tank mode threat could never take
-- over a custom NPC colour at all.
local function threatColor(d, unit)
    local t = d.threat
    if not (t and t.enabled) then return nil, false, false end
    if not UnitCanAttack("player", unit) then return nil, false, false end
    -- Players have no threat table, and the "is it hitting me?" fallback below
    -- would paint every enemy player permanently red. They keep their class or
    -- reaction color instead.
    if UnitIsPlayer(unit) then return nil, false, false end
    -- Engaged with YOU, not merely in combat. A mob fighting somebody else has a
    -- threat table you are not on, so every tier below would report the bottom of
    -- it — which is how a hostile mob brawling across the room came out wearing
    -- the reassuring "not on me" green instead of saying what it is. Nil here
    -- hands it back to the reaction colour: red for hostile, yellow for neutral.
    if t.combatOnly and not engagedWithPlayer(unit) then return nil, false, false end

    local status = UnitThreatSituation and UnitThreatSituation("player", unit)
    if status == nil then
        -- Classic Era hands back nil for anything the player isn't on the threat
        -- table of, and on builds without the threat API at all. "Is it hitting
        -- me?" is the one thing still answerable either way.
        status = UnitIsUnit(unit .. "target", "player") and 3 or 0
    end

    local c = t.colors
    if t.tankMode then
        -- "Losing threat" is tank mode's warning tier: the same place in the
        -- ladder as a DPS climbing it, so the override that keys off `gaining`
        -- treats it the same way.
        if status >= 3 then return c.tankSecure, false, false end
        if status >= 1 then return c.tankLosing, false, true end
        return c.tankLost, true, false
    end
    if status >= 2 then return c.aggro, true, false end
    if status == 1 then return c.gaining, false, true end

    -- Off you, and parked on the person whose job it is — a different kind of fine
    -- from "off you and nobody knows where it went". Checked last, so nothing about
    -- your own threat is ever hidden by someone else's.
    if mainTankHasAggro(unit) then return c.mainTank, false, false end
    return c.noThreat, false, false
end

-- ── Threat indicators ────────────────────────────────────────────────────────
-- The threatIndicator block: light drawn round the plate, never on the bar, so
-- it runs on top of whichever of threat or armor colouring has the bar. Each
-- look is a halo texture with a core texture over it, both drawn additively
-- (see Data.THREAT_INDICATOR_ART):
--
--   meter     – one strip standing on the plate's top edge
--   warning   – an outline round the plate, its corners bending out round
--               the target indicator's pins when there are any; joinSides
--               swaps in art whose sides run on from pin to pin, and each
--               thickness past 1 has art of its own too
--   overaggro – a nine-slice of the red art
--
-- That is mode "full", each look at its own stage. In mode "single" one look
-- stands for both of the last two stages, drawn whole and recoloured for each.
--
-- The outline's sixteen textures are shared by the two looks — a plate is
-- never warning and overaggro at once — so changing look is a texture swap.
-- All of it is pinned to the corners of the outermost ring drawn round the bar
-- (the target highlight while it shows, else the border, else the bar) and
-- never measured: these plates are restricted regions. Sizes come from the
-- settings that drew things instead.

-- Which cell of an atlas each outline piece shows, as indices into
-- { 0, u1, u2, 1 } across and { 0, v1, v2, 1 } down: the corners TL TR BL BR,
-- then the top and bottom bands, then the left and right sides.
Aggro.CELLS = {
    { 1, 2, 1, 2 }, { 3, 4, 1, 2 }, { 1, 2, 3, 4 }, { 3, 4, 3, 4 },
    { 2, 3, 1, 2 }, { 2, 3, 3, 4 }, { 1, 2, 2, 3 }, { 3, 4, 2, 3 },
}
-- Seconds a tank-mode plate keeps its scan of the group before redoing it.
Aggro.SCAN_EVERY = 0.5
-- The settings page's demo: seconds of the meter climbing, then of overaggro.
-- With one look picked there is no climb to watch: DEMO_GAP seconds of nothing,
-- then DEMO_HOLD of each stage.
Aggro.DEMO_CLIMB, Aggro.DEMO_HOLD, Aggro.DEMO_GAP = 4, 2, 1

-- Called once per plate from buildPlate. The layer shares `f`'s frame level
-- (setPlateLevel), under the bar and its outlines.
function Aggro.build(f)
    local layer = CreateFrame("Frame", nil, f)
    layer:SetAllPoints(f)
    f.aggroLayer = layer

    local function piece(sub)
        local t = layer:CreateTexture(nil, "ARTWORK", nil, sub)
        t:SetBlendMode("ADD")
        t:Hide()
        return t
    end

    -- [1-8] the halo, [9-16] its core, cell for cell over it.
    local ring = {}
    for i = 1, 16 do ring[i] = piece(i > 8 and 2 or 1) end
    for i = 9, 16 do ring[i]:SetAllPoints(ring[i - 8]) end
    -- The bands and sides span between the corners, so the corners are the
    -- only pieces ever pinned to the plate or sized (Aggro.paintRing).
    local tl, tr, bl, br = ring[1], ring[2], ring[3], ring[4]
    ring[5]:SetPoint("TOPLEFT", tl, "TOPRIGHT")
    ring[5]:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT")
    ring[6]:SetPoint("TOPLEFT", bl, "TOPRIGHT")
    ring[6]:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT")
    ring[7]:SetPoint("TOPLEFT", tl, "BOTTOMLEFT")
    ring[7]:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT")
    ring[8]:SetPoint("TOPLEFT", tr, "BOTTOMLEFT")
    ring[8]:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT")
    f.aggroRing = ring

    f.aggroMeter = piece(1)
    f.aggroMeterCore = piece(2)
    f.aggroMeterCore:SetAllPoints(f.aggroMeter)
end

-- The ring the art hugs, as the two regions whose outer corners are its own:
-- the top one's TOPLEFT and TOPRIGHT, the bottom one's BOTTOMLEFT and RIGHT.
-- (Each border's top and bottom strips run the full width, corners included.)
function Aggro.rect(f)
    if f.glow.top:IsShown() then return f.glow.top, f.glow.bottom end
    if f.borderOn then return f.border.top, f.border.bottom end
    return f.health, f.health
end

-- How big the art is drawn: the height of the bar it was drawn for, scaled to
-- this plate's bar, times the look's own size setting.
function Aggro.scale(f, look)
    return (f.barH or 12) / Data.THREAT_INDICATOR_REF_BAR * pct(look.size, 100)
end

-- One screen pixel in the art's units (PixelUtil's own sum, as the execute
-- marker does it). Without PixelUtil, one unit.
function Aggro.pixel(f)
    local es = f.aggroLayer:GetEffectiveScale()
    local factor = PixelUtil and PixelUtil.GetPixelToUIUnitFactor
        and PixelUtil.GetPixelToUIUnitFactor()
    if factor and factor > 0 and es and es > 0 then return factor / es end
    return 1
end

-- Puts a piece of the art on the pixel grid with its texture coordinates left
-- exactly as given, so the whole-pixel sizes above hold and the lines stay
-- where wrapCoords set them. After SetTexture and the rest, which can reset it.
function Aggro.snap(t)
    if t.SetSnapToPixelGrid then
        t:SetSnapToPixelGrid(true)
        t:SetTexelSnappingBias(0)
    end
end

-- How far the ring the art hugs stands out from the bar, in plate pixels, from
-- the settings layoutPlateBorders drew it with. Its strips are on `deco`,
-- which counter-scales against the plate.
function Aggro.ringWidth(f, top)
    if top == f.health then return 0 end
    local d = cfg()
    local tgt = d.target or {}
    local w = math.max(0, math.floor((tonumber(d.general.borderSize) or 1) + 0.5))
    if top == f.glow.top then
        w = w + math.max(1, math.floor((tonumber(tgt.highlightSize) or 2) + 0.5))
    end
    return w * (f.decoScale or 1) / (f.curScale or 1)
end

-- How far the target indicator's pins poke out past the outline's frame, in
-- the art's reference pixels, and the head the art is drawn round (the
-- preset's wrap.head, "" for Silver's); nil when there are none to go round.
-- Read off updateIndicator's own cache (which preset is up, and the bar height
-- it was scaled for), so it agrees with what is on screen. A preset's wrap.r
-- is how far its pin's head reaches out from the bar's corner along each axis.
function Aggro.pinReach(f, s, ring, n)
    local st, pins = f.indState, f.indCorners
    if not (st and pins and pins[1]:IsShown()) then return nil end
    local preset = Data.TARGET_INDICATORS[st.style or "None"]
    local wrap = preset and preset.wrap
    if not wrap then return nil end
    local scale = (not preset.autoScale and preset.scale)
        or ((st.height or 0) / (preset.autoScale and preset.height or 10))
    return (wrap.r * scale - ring + n) / s, wrap.head or ""
end

-- The warning outline's shape on this plate: the art keys for the pin head it
-- goes round (a Data.THREAT_OUTLINE_KEYS entry), the variant (0 = the plain
-- corner, else the one drawn for the nearest pin reach), and how far its
-- corners reach in past the frame, in reference pixels — all the art has,
-- unless the plate is too small (or the art too big) for two to fit. A look
-- set to ignore the pins keeps the plain corner, as if there were none.
function Aggro.wrapShape(f, look)
    local s, n = Aggro.scale(f, look), f.aggroInset or 0
    local ring = Aggro.ringWidth(f, f.aggroTop)
    local q, head
    if not look.ignorePins then q, head = Aggro.pinReach(f, s, ring, n) end
    local keys = Data.THREAT_OUTLINE_KEYS[head or ""] or Data.THREAT_OUTLINE_KEYS[""]
    local art = Data.THREAT_INDICATOR_ART[keys.plain[1]]
    local v, miss = 0, math.huge
    for i = 1, q and #art.pinQ or 0 do
        local m = math.abs(q - art.pinQ[i])
        if m <= miss then v, miss = i - 1, m end
    end
    local room = math.min(f.barH or 12, f.barW or 124) + 2 * (ring - n)
    return keys, v, math.max(0, math.min(art.E, room / (2 * s)))
end

-- Texture coordinates, { left, right, top, bottom } per outline piece in
-- Aggro.CELLS order, for a nine-slice atlas.
function Aggro.nineCoords(art)
    local u1, v1 = art.cw / art.W, art.ch / art.H
    local us, vs = { 0, u1, 1 - u1, 1 }, { 0, v1, 1 - v1, 1 }
    local tc = {}
    for i = 1, 8 do
        local c = Aggro.CELLS[i]
        tc[i] = { us[c[1]], us[c[2]], vs[c[3]], vs[c[4]] }
    end
    return tc
end

-- The same for the warning atlas: variant `v`, its corners cut `e` reference
-- pixels in past the frame (THREAT_INDICATOR_ART explains the layout), each
-- corner `k` screen pixels square and pinned `o` in from the ring. The right
-- corners are the left ones mirrored; a band is one column of the inner
-- gutter stretched along the edge, a side one row of it.
--
-- Each edge's hot line is then slid onto the pixel grid, as a border strip
-- sits on it by being whole pixels. Left where the art put it, one edge's
-- line landed on a row of pixels and the next straddled two, softer and
-- wider, so the outline looked uneven. Where it goes is worked from the exact
-- scale (`sp` screen pixels to a reference pixel, `np` the frame's inset in
-- screen pixels), not from `k` and `o`: those are rounded on their own, and
-- with a line placed off them it hopped a pixel out and back in again as the
-- target grew, the two roundings taking turns.
function Aggro.wrapCoords(art, v, e, k, o, sp, np)
    local S, P, W = art.cell, art.pad, art.size
    local reach = (art.C + e) / (art.C + art.E) * (S - 2 * P)
    local x, yt = (v % 4) * S, math.floor(v / 4) * S
    local yb = yt + 2 * S
    -- `d`: where the art puts the line's middle, in pixels in from the
    -- corner's outer edge (a thicker line grows outwards, so its middle is
    -- half that further out). `want`: where it goes instead, `wide` whole
    -- pixels across with one edge on the pixel seam nearest where the exact
    -- scale puts that edge: the inner one (facing the ring) when it clears
    -- the ring, else the outer one. That edge's distance from the ring's edge
    -- only grows with the plate, and a line a pixel wider spreads away from
    -- it, so the line never steps back mid-growth, as rounding its middle
    -- did when its width changed. The slide that gets it there stays inside
    -- the cell.
    local per, lines, lw = reach / W / k, art.lines, art.lineW or 0
    local core = lines.core or 0
    local width = (lw + core) * sp
    local wide = math.max(1, math.floor(width + 0.5))
    local lo, hi = -(S - P - reach) / W, P / W
    local function slide(line)
        local d = (art.C - line - lw / 2) * k / (art.C + e)
        local inner = (line - core / 2) * sp - np
        if inner >= 0 then
            inner = math.floor(inner + 0.5)
        else
            inner = math.floor(inner + width + 0.5) - wide
        end
        local want = k - o - inner - wide / 2
        return math.max(lo, math.min(hi, (want - d) * per))
    end
    local t, b, sd = slide(lines.top), slide(lines.bottom), slide(lines.side)
    -- Moving a line in is moving the window out: the top's v and both sides'
    -- u run inwards, the bottom's (stored upside down) run outwards.
    local uo, uc, us = (x + P) / W - sd, (x + P + reach) / W - sd, (x + S - P / 2) / W
    local vo, vc, vs = (yt + P) / W - t, (yt + P + reach) / W - t, (yt + S - P / 2) / W
    local bo, bc = (yb + S - P) / W + b, (yb + S - P - reach) / W + b
    return {
        { uo, uc, vo, vc }, { uc, uo, vo, vc }, { uo, uc, bc, bo }, { uc, uo, bc, bo },
        { us, us, vo, vc }, { us, us, bc, bo }, { uo, uc, vs, vs }, { uc, uo, vs, vs },
    }
end

-- Loads one look's art into the outline and lays it out: `key` names the art,
-- `look` holds its size and brightness and `col` its two colours. Runs when
-- any of those or its shape changes and on a settings change; a tick where
-- nothing changed never gets here.
function Aggro.paintRing(f, key, look, col)
    local art, ring = Data.THREAT_INDICATOR_ART[key], f.aggroRing
    local s, e = Aggro.scale(f, look), art.cell and (f.aggroReach or 0) or 0
    -- In whole screen pixels, as the borders are (layoutBorder): a piece sized
    -- or pinned in fractions of one rounds to the grid on its own, so the line
    -- came out thicker on one side than another and wobbled as the plate
    -- moved. `k` is a corner's size and `o` how far in from the ring it's
    -- pinned, both in pixels, `o` keeping the art's frame `inset` in.
    local px = Aggro.pixel(f)
    local n = (f.aggroInset or 0) / px
    local k = math.max(1, math.floor((art.C + e) * s / px + 0.5))
    local o = math.floor(e * k / (art.C + e) + n + 0.5)
    local tc = art.cell and Aggro.wrapCoords(art, f.aggroVariant or 0, e, k, o, s / px, n)
        or Aggro.nineCoords(art)
    local cr, cg, cb = rgb(col.color, 1, 1, 1)
    local hr, hg, hb = rgb(col.highlight, 1, 1, 1)
    local a = pct(look.alpha, 100)
    -- With its glow turned off, the outline's halo is the art's thin rim
    -- (only the warning's art has one).
    local haloArt = look.noGlow and art.noGlow or art.halo
    for i = 1, 8 do
        local c, halo, core = tc[i], ring[i], ring[i + 8]
        -- Texture first, then everything it can reset. Trilinear, since the
        -- art is drawn larger than it ever shows and has to shrink smoothly.
        halo:SetTexture(haloArt, "CLAMP", "CLAMP", "TRILINEAR")
        core:SetTexture(art.core, "CLAMP", "CLAMP", "TRILINEAR")
        halo:SetTexCoord(c[1], c[2], c[3], c[4])
        core:SetTexCoord(c[1], c[2], c[3], c[4])
        halo:SetBlendMode("ADD")
        core:SetBlendMode("ADD")
        halo:SetVertexColor(cr, cg, cb, a)
        core:SetVertexColor(hr, hg, hb, a)
        Aggro.snap(halo)
        Aggro.snap(core)
        halo:Show()
        core:Show()
    end
    -- Only the corners are pinned to the ring, reaching C out and `e` in; the
    -- bands and sides span between them. Anchors follow what they're pinned
    -- to, so a border growing carries it all along without this re-running;
    -- the plate rescaling does re-run it (Aggro.update), the pixels being the
    -- old scale's.
    local top, bot, size = f.aggroTop, f.aggroBot, k * px
    o = o * px
    for i = 1, 4 do
        ring[i]:SetSize(size, size)
        ring[i]:ClearAllPoints()
    end
    ring[1]:SetPoint("BOTTOMRIGHT", top, "TOPLEFT",      o, -o)
    ring[2]:SetPoint("BOTTOMLEFT",  top, "TOPRIGHT",    -o, -o)
    ring[3]:SetPoint("TOPRIGHT",    bot, "BOTTOMLEFT",   o,  o)
    ring[4]:SetPoint("TOPLEFT",     bot, "BOTTOMRIGHT", -o,  o)
end

-- The meter at fill `p` (0-1), sized and filled by `m` and coloured by `col`.
-- Re-drawn only when the fill has moved by a whole percent or the colours have
-- changed, so a steady threat figure costs nothing per tick.
function Aggro.paintMeter(f, m, col, p, force)
    local at = math.floor(p * 100 + 0.5)
    if f.aggroMeterAt == at and f.aggroMeterCol == col and not force then return end
    local fresh = force or not f.aggroMeterAt
    f.aggroMeterAt, f.aggroMeterCol = at, col

    local art = Data.THREAT_INDICATOR_ART.meter
    local halo, core = f.aggroMeter, f.aggroMeterCore
    if fresh then
        halo:SetTexture(art.halo, "CLAMP", "CLAMP", "TRILINEAR")
        core:SetTexture(art.core, "CLAMP", "CLAMP", "TRILINEAR")
        halo:SetBlendMode("ADD")
        core:SetBlendMode("ADD")
    end

    local h, a, side = art.C * Aggro.scale(f, m), pct(m.alpha, 100), 0
    if m.fill == "alpha" then
        a = a * p
    elseif m.fill == "height" then
        h = h * p
    else
        -- Narrowed from both ends, so it grows out of the middle. Worked off
        -- the bar's width, not the ring's, which can't be measured; that only
        -- shifts the ends of a part-full meter by a pixel or so. Faded in over
        -- the first quarter, or its first sliver would be a bright needle.
        side = (1 - p) * (f.barW or 124) / 2
        a = a * math.min(1, p * 4)
    end
    -- Whole screen pixels, for the outline's reasons (Aggro.paintRing).
    local px = Aggro.pixel(f)
    local n = math.floor((f.aggroInset or 0) / px + 0.5) * px
    side = math.floor(side / px + 0.5) * px
    halo:ClearAllPoints()
    halo:SetPoint("BOTTOMLEFT",  f.aggroTop, "TOPLEFT",   side, -n)
    halo:SetPoint("BOTTOMRIGHT", f.aggroTop, "TOPRIGHT", -side, -n)
    halo:SetHeight(math.max(1, math.floor(h / px + 0.5)) * px)

    local cr, cg, cb = rgb(col.color, 1, 1, 1)
    local hr, hg, hb = rgb(col.highlight, 1, 1, 1)
    halo:SetVertexColor(cr, cg, cb, a)
    core:SetVertexColor(hr, hg, hb, a)
    Aggro.snap(halo)
    Aggro.snap(core)
    halo:Show()
    core:Show()
end

-- How far the plate's scale may drift from the one the art was painted at, as
-- a fraction of it, before a frame re-fits the art (Aggro.refit) rather than
-- leaving it to the slow tick: a twentieth of a pixel on a corner. The
-- engine eases a target's growth in at about 1% a frame, so every frame of
-- that re-fits; its distance scaling (Constant size off) creeps slower and is
-- mostly left to the tick, which takes up whatever is left either way.
Aggro.REFIT_DRIFT = 0.0025

-- Run every frame there's no slow tick. The art is whole screen pixels at the
-- scale it was painted at, so while the plate's scale is moving (the target's
-- growth, or this addon's own scale ease) waiting for the tick left it a few
-- frames behind the ring and the pins it hugs, each piece then stretched off
-- the pixel grid and snapping back to it on its own: the outline jumped
-- about until the plate settled. Nothing to do for a plate showing none of it.
function Aggro.refit(f)
    if not (f.aggroLook or f.aggroMeterAt) then return end
    local was = f.aggroScale or 0
    if math.abs(f.aggroLayer:GetEffectiveScale() - was) > was * Aggro.REFIT_DRIFT then
        Aggro.update(f)
    end
end

function Aggro.hide(f)
    local ring = f.aggroRing
    if not ring then return end
    if f.aggroLook then
        for i = 1, 16 do ring[i]:Hide() end
        f.aggroLook, f.aggroCol = nil, nil
    end
    if f.aggroMeterAt then
        f.aggroMeter:Hide()
        f.aggroMeterCore:Hide()
        f.aggroMeterAt, f.aggroMeterCol = nil, nil
    end
end

-- One unit's claim on `mob` folded into `best`: its share of the threat it
-- would take to pull the mob off you. You don't count against yourself.
function Aggro.claim(u, mob, best)
    if not UnitExists(u) or UnitIsUnit(u, "player") then return best end
    local _, _, scaled = UnitDetailedThreatSituation(u, mob)
    return (scaled and scaled > best) and scaled or best
end

-- The tank-mode meter: the highest claim anyone else in the group has on the
-- plate's mob, 0-100. Kept per plate for SCAN_EVERY seconds, since in a raid
-- it is eighty units' worth of calls.
function Aggro.challenger(f)
    local now = GetTime()
    if f.aggroScanAt and now - f.aggroScanAt < Aggro.SCAN_EVERY then
        return f.aggroTopClaim or 0
    end
    f.aggroScanAt = now
    local mob, best = f.unit, 0
    if UnitDetailedThreatSituation then
        best = Aggro.claim("pet", mob, best)
        if IsInRaid and IsInRaid() then
            for i = 1, GetNumGroupMembers() do
                best = Aggro.claim("raid" .. i, mob, best)
                best = Aggro.claim("raidpet" .. i, mob, best)
            end
        elseif GetNumSubgroupMembers then
            for i = 1, GetNumSubgroupMembers() do
                best = Aggro.claim("party" .. i, mob, best)
                best = Aggro.claim("partypet" .. i, mob, best)
            end
        end
    end
    f.aggroTopClaim = math.min(100, best)
    return f.aggroTopClaim
end

-- Whether the mob is attacking a tank who isn't you: a group member whose role
-- is Tank (the leader's Role Check, or the Group Finder), or the raid's
-- assigned main tank. Read off the mob's own target, like mainTankHasAggro and
-- for the same reason.
function Aggro.onTank(unit)
    local target = unit .. "target"
    if not UnitExists(target) or UnitIsUnit(target, "player") then return false end
    if UnitGroupRolesAssigned and UnitGroupRolesAssigned(target) == "TANK" then return true end
    return mainTankHasAggro(unit)
end

-- What the plate should show: the outline's stage ("warning", "overaggro",
-- "onTank" or nil) and the meter's fill, 0-1 (nil for no meter).
--
-- DPS/healer: the meter is your share of the threat it takes to pull, which
-- reaches 100 as the mob turns on you. The warning comes on at warnAt, or as
-- soon as you're over the tank's own figure (status 1); overaggro once the
-- mob is yours. Short of the warning, a mob a tank is holding is "onTank",
-- with that stage switched on.
-- Tank: the meter is the nearest challenger's share instead, and the warning
-- comes on as they reach warnAt or once your hold is insecure (status 2).
-- Overaggro means you've lost it — unless it went to another tank: "onTank"
-- with that stage on, else nothing for the raid's assigned main tank, which
-- the bar colouring's tank mode treats as fine too.
function Aggro.read(f, d, ti)
    local unit = f.unit
    -- Same gates as the bar colouring: players have no threat table, and a
    -- mob brawling with someone else isn't yours to have threat on.
    if not UnitCanAttack("player", unit) or UnitIsPlayer(unit) then return nil, nil end
    if ti.groupOnly and not (IsInGroup and IsInGroup()) then return nil, nil end
    if not engagedWithPlayer(unit) then return nil, nil end

    local status, scaled
    if UnitDetailedThreatSituation then
        status, scaled = select(2, UnitDetailedThreatSituation("player", unit))
    end
    if status == nil then
        -- Off the threat table, or no threat API: "is it hitting me?" is all
        -- that is left to go on (threatColor's fallback).
        status = UnitIsUnit(unit .. "target", "player") and 3 or 0
        scaled = status == 3 and 100 or 0
    end
    local warnAt = tonumber(ti.warnAt) or 80
    local tanks = type(ti.onTank) == "table" and ti.onTank.enabled

    if d.threat and d.threat.tankMode then
        if status < 2 then
            if tanks and Aggro.onTank(unit) then return "onTank", nil end
            if mainTankHasAggro(unit) then return nil, nil end
            return "overaggro", 1
        end
        local top = Aggro.challenger(f)
        return (status == 2 or top >= warnAt) and "warning" or nil, top / 100
    end

    scaled = math.min(100, math.max(0, tonumber(scaled) or 0))
    if status >= 2 then return "overaggro", 1 end
    if status == 1 or scaled >= warnAt then return "warning", scaled / 100 end
    return (tanks and Aggro.onTank(unit)) and "onTank" or nil, scaled / 100
end

-- The settings page's demo, the same on every plate: the meter climbing for
-- DEMO_CLIMB seconds (the warning coming on as it passes warnAt, the on-a-tank
-- stage before that if it's on), then DEMO_HOLD seconds of overaggro, round
-- and round. In "single" mode each stage gets as long as the others instead,
-- after a gap.
function Aggro.demoState(ti)
    local t = GetTime() - Aggro.demo
    local tank = type(ti.onTank) == "table" and ti.onTank.enabled and "onTank" or nil
    if ti.mode == "single" then
        t = t % (Aggro.DEMO_GAP + (tank and 3 or 2) * Aggro.DEMO_HOLD)
        if t < Aggro.DEMO_GAP then return nil, 0 end
        local i = math.floor((t - Aggro.DEMO_GAP) / Aggro.DEMO_HOLD)
        if tank and i == 0 then return tank, 1 end
        return i < (tank and 2 or 1) and "warning" or "overaggro", 1
    end
    t = t % (Aggro.DEMO_CLIMB + Aggro.DEMO_HOLD)
    if t >= Aggro.DEMO_CLIMB then return "overaggro", 1 end
    local p = t / Aggro.DEMO_CLIMB
    return (p * 100 >= (tonumber(ti.warnAt) or 80)) and "warning" or tank, p
end

-- Run every slow tick and whenever the ring round the bar can have changed.
-- `force` repaints everything from settings: a settings change, or a plate
-- that has just been handed a new unit.
function Aggro.update(f, force)
    if not f.aggroRing then return end
    local d = cfg()
    local ti = d and d.threatIndicator
    if not (ti and ti.enabled and f.unit and not f.nameOnly) then
        Aggro.hide(f)
        return
    end

    local state, p
    if Aggro.demo then
        state, p = Aggro.demoState(ti)
    else
        state, p = Aggro.read(f, d, ti)
    end

    -- What to draw: the outline's art, the settings it is sized by and its
    -- colours, then the meter's settings, colours and fill. All three looks:
    -- the state's own, with the meter beside it unless overaggro is lit, where
    -- it would only be saying "full"; on a tank, the warning's outline in the
    -- on-a-tank colours. One look: that one alone, drawn whole in the colours
    -- of the stage reached, and nothing before the warning stage (or the
    -- on-a-tank one).
    local art, look, col, meter, mcol, fill
    local one = ti.mode == "single" and ti.single
    if type(one) == "table" then
        local stage
        if state == "onTank" then
            stage = ti.onTank
        elseif state then
            stage = one[state == "overaggro" and "over" or "close"]
        end
        if type(stage) == "table" and one.look == "meter" then
            meter, mcol, fill = one, stage, 1
        elseif type(stage) == "table" then
            art, look, col = one.look == "overaggro" and "overaggro" or "warning", one, stage
        end
    else
        if state == "onTank" then
            art, col = "warning", ti.onTank
            look = type(ti.warning) == "table" and ti.warning or col
        else
            look = state and ti[state]
            if type(look) == "table" and look.enabled ~= false then
                art, col = state, look
            else
                look = nil
            end
        end
        local m = ti.meter
        if type(m) == "table" and m.enabled ~= false and art ~= "overaggro" then
            meter, mcol, fill = m, m, p
        end
    end

    -- The art is whole screen pixels at the scale it was drawn at, so the game
    -- rescaling the plate (growing the target's) means drawing it again.
    local top, bot = Aggro.rect(f)
    local inset = tonumber(ti.inset) or 0
    local es = f.aggroLayer:GetEffectiveScale()
    local moved = force or top ~= f.aggroTop or inset ~= f.aggroInset
        or math.abs(es - (f.aggroScale or 0)) > 0.0001
    f.aggroTop, f.aggroBot, f.aggroInset, f.aggroScale = top, bot, inset, es

    -- The warning outline's corners also follow the target indicator's pins,
    -- which come and go with the target and grow with the bar: each pin head
    -- has its own art, as do the outline with its sides joined and each
    -- thicker line, all laid out the same.
    local reshaped = false
    if art == "warning" then
        local keys, v, e = Aggro.wrapShape(f, look)
        keys = keys[look.joinSides and "joined" or "plain"]
        local n = math.floor(tonumber(look.thickness) or 1)
        art = keys[math.max(1, math.min(#keys, n))]
        reshaped = v ~= f.aggroVariant or e ~= f.aggroReach
        f.aggroVariant, f.aggroReach = v, e
    end

    -- Colours are compared as tables: every stage has its own, so a new one
    -- means the stage has moved on.
    if art ~= f.aggroLook or col ~= f.aggroCol or (art and (moved or reshaped)) then
        if art then
            Aggro.paintRing(f, art, look, col)
        else
            for i = 1, 16 do f.aggroRing[i]:Hide() end
        end
        f.aggroLook, f.aggroCol = art, col
    end

    if fill and fill > 0 then
        Aggro.paintMeter(f, meter, mcol, math.min(1, fill), moved)
    elseif f.aggroMeterAt then
        f.aggroMeter:Hide()
        f.aggroMeterCore:Hide()
        f.aggroMeterAt, f.aggroMeterCol = nil, nil
    end
end

-- Reused rather than allocated per call: this runs for every plate ten times a
-- second, and the result is consumed immediately by the caller.
local classScratch = { 1, 1, 1 }

-- nil for anything without a class — NPCs, and players the client hasn't
-- resolved yet. Callers fall back rather than painting them white.
local function classColorFor(unit)
    local _, class = UnitClass(unit)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if not c then return nil end
    classScratch[1], classScratch[2], classScratch[3] = c.r, c.g, c.b
    return classScratch
end

local function reactionColor(d, unit, kind)
    local t = d.threat
    if kind == "enemyPlayer" or kind == "friendlyPlayer" then
        if d.enemyPlayer.classColor then
            local cc = classColorFor(unit)
            if cc then return cc end
        end
    end
    if UnitIsTapDenied and UnitIsTapDenied(unit) then return t.reaction.tapped end
    local r = UnitReaction("player", unit) or 4
    if r <= 3 then return t.reaction.hostile end
    if r == 4 then return t.reaction.neutral end
    return t.reaction.friendly
end

-- ── Armor debuff colouring ───────────────────────────────────────────────────
-- The second thing that can decide a plate's colour, and the sibling of the
-- threat block above: how much of the mob's armor has been stripped off it,
-- drawn as a gradient from "none of it" to "all of it". Sunder Armor's stacks,
-- Expose Armor, Faerie Fire and Curse of Recklessness are the four debuffs that
-- do it; Data.ArmorDebuffKind says which of them a spell ID is.
--
-- No event of its own: updateColor already runs on the slow tick for threat's
-- sake, so a stack landing is picked up on the next one either way.
--
-- ONE file-scope local for the whole feature, like Icons, Boss and Special
-- further down: this chunk is close enough to Lua 5.1's cap of 200 locals that
-- a feature spending three of them on itself is one that stops the file
-- loading. It went in on the last one going spare.
local Armor = {
    -- Reused rather than allocated per call, like classScratch below: this runs
    -- for every plate ten times a second and the caller reads it immediately.
    scratch = { 1, 1, 1 },
}

-- `Armor.readAura` and `Armor.maxScan` are filled in from the aura section
-- further down, where the reader that answers for both aura APIs is declared: a
-- local can only be read after its own declaration, and handing those two back
-- up beats defining this scan three hundred lines away from the colour it feeds.

-- Total armor stripped off the unit right now.
--
-- Sunder and Expose don't stack — applying one clears the other, and while both
-- are briefly on the unit only the larger is doing anything — so the bigger of
-- the two counts. Faerie Fire and Curse of Recklessness are flat, and add on
-- top of whichever that was.
function Armor.reduction(a, unit)
    local sunder, expose, faerie, curse = 0, 0, 0, 0
    for i = 1, Armor.maxScan do
        local name, _, count, _, _, spellID = Armor.readAura(unit, i, "HARMFUL")
        if not name then break end
        local kind = Data.ArmorDebuffKind(spellID)
        -- Each source is set rather than added to: the mob wears one Sunder
        -- debuff however many warriors are feeding it, and the two Faerie Fires
        -- (caster and feral) are the same debuff under two spell IDs.
        if kind == "sunder" then
            sunder = (tonumber(count) or 1) * (a.sunderPerStack or 0)
        elseif kind == "expose" then
            expose = a.exposeArmorFlat or 0
        elseif kind == "faerie" then
            faerie = a.faerieFireFlat or 0
        elseif kind == "curse" then
            curse  = a.curseReckFlat or 0
        end
    end
    return math.max(sunder, expose) + faerie + curse
end

-- The armor figure that total is measured against, or nil for a mob there is no
-- figure for. Class and level are as close to identifying a creature as a plate
-- gets for free — Era answers UnitClass for most humanoid mobs — and the table
-- behind this is hand-filled, so "no figure" is the common answer rather than
-- the exceptional one.
function Armor.baseFor(a, unit)
    local level = UnitLevel(unit)

    -- The test band first: it exists to put the gradient on mobs that have no
    -- figure of their own, and letting a real one win inside the band would be
    -- the one case where switching it on changed nothing. A level of -1 is the
    -- skull rather than a number, so it is in no band whatever the two bounds
    -- say — the steppers won't go below 1, but a hand-edited profile could, and
    -- the band is a walk-in dungeon while -1 is a raid boss with a real figure
    -- of its own in the table below.
    if a.testMode and level and level > 0
        and level >= (tonumber(a.testMinLevel) or 0)
        and level <= (tonumber(a.testMaxLevel) or 0) then
        return tonumber(a.testArmor)
    end

    -- Straight lookup, and -1 is a key like any other: it is the level the
    -- client actually reports for a ?? mob, so the table's own [-1] row answers
    -- for it without anything here special-casing the skull.
    local _, class = UnitClass(unit)
    local byClass  = class and a.baseArmor and a.baseArmor[class]
    local base     = byClass and level and byClass[level]
    if base then return base end
    if a.useDefaultArmor then return tonumber(a.defaultArmor) end
    return nil
end

-- nil wherever the gradient has nothing to say — switched off, a unit it
-- doesn't apply to, or a mob with no armor figure — which is the caller's cue
-- to leave the plate whatever colour it would otherwise have been.
function Armor.gradientColor(d, unit)
    local a = d.armor
    if not (a and a.enabled) then return nil end
    -- One or the other, never both. The settings page keeps these two switches
    -- opposed as you click, and this is what makes the rule true of a profile
    -- that was edited outside it: threat wins, being the one that ships on.
    if d.threat and d.threat.enabled then return nil end
    -- The same two exclusions threat makes, for much the same reasons: nothing
    -- is being stripped off a unit you can't attack, and an enemy player's
    -- class colour is not worth losing to a debuff meant for the boss — the
    -- table below is keyed by class and level, and would match one.
    if not UnitCanAttack("player", unit) then return nil end
    if UnitIsPlayer(unit) then return nil end

    local base = Armor.baseFor(a, unit)
    if not base or base <= 0 then return nil end

    local frac = Armor.reduction(a, unit) / base
    if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end

    -- Two segments rather than one lerp between the ends, so the middle colour
    -- is actually reached at halfway instead of being an average of the other
    -- two that never appears on a plate.
    local c = a.colors or {}
    local from, to, t
    if frac < 0.5 then
        from, to, t = c.empty, c.mid, frac * 2
    else
        from, to, t = c.mid, c.full, (frac - 0.5) * 2
    end
    if not (from and to) then return nil end

    local s = Armor.scratch
    for i = 1, 3 do
        local lo, hi = from[i] or 1, to[i] or 1
        s[i] = lo + (hi - lo) * t
    end
    return s
end

local function updateColor(f)
    local d = cfg()
    if not (d and f.unit) then return end

    local npcColor   = Data.GetNpcColor(f.npcID)
    local armorColor = Armor.gradientColor(d, f.unit)

    -- The armor gradient stands exactly where a hand-tagged NPC colour would,
    -- and its own switch settles the one plate that has both. It can never meet
    -- a threat colour here — the two are mutually exclusive, see gradientColor —
    -- so the ladder below is only ever threat against a tag, as it always was.
    local base = npcColor
    if armorColor and (npcColor == nil or d.armor.overrideNpcColor) then
        base = armorColor
    end
    -- A Specific Unit colour is the most deliberate of the three, so it beats
    -- both. It stands where they do, so threat still takes it over only on the
    -- same terms as an NPC List colour.
    local ov = f.override
    if ov and ov.useColor and type(ov.color) == "table" then base = ov.color end

    local tc, alarm, warning = threatColor(d, f.unit)

    local chosen
    if tc and base then
        -- Both apply, which here means threat and a tagged NPC colour. The tag is
        -- the user's deliberate one, so it wins by default; threat only takes over
        -- when asked, and (with overrideOnlyOnAggro) only once the state is worth
        -- shouting about. overrideOnGaining widens that from "it has turned on me"
        -- to "it's about to".
        local t = d.threat
        local loud = alarm or (t.overrideOnGaining and warning)
        if t.overrideNpcColors and ((not t.overrideOnlyOnAggro) or loud) then
            chosen = tc
        else
            chosen = base
        end
    else
        chosen = tc or base or reactionColor(d, f.unit, f.kind)
    end

    local r, g, b = rgb(chosen, 0.85, 0.16, 0.16)
    -- The target highlight sits over every source above. Asked of the unit
    -- rather than f.isTarget: plate setup runs this before updateTarget.
    local t = d.target
    if t and t.enabled and t.barHighlight and UnitIsUnit(f.unit, "target") then
        local hr, hg, hb = rgb(t.barHighlightColor, 1, 1, 1)
        local k = math.max(0, math.min(1, pct(t.barHighlightAlpha, 100)))
        r, g, b = r + (hr - r) * k, g + (hg - g) * k, b + (hb - b) * k
    end
    f.health:SetStatusBarColor(r, g, b)
end

-- ── Per-plate updates ────────────────────────────────────────────────────────
local function updateHealth(f)
    local unit = f.unit
    if not unit then return end
    local max = UnitHealthMax(unit) or 0
    local cur = UnitHealth(unit) or 0
    if max <= 0 then max = 1 end
    f.health:SetMinMaxValues(0, max)
    f.health:SetValue(math.min(cur, max))

    -- The execute marker's visibility; its look is updateStyle's. Re-applied only
    -- when the answer changes (or updateStyle cleared it), since this runs at 10Hz
    -- on every plate. Above the health-text early-out, which has nothing to do
    -- with it. "In range" is the exact fraction, not the rounded percentage, and
    -- compared multiplied out so 20 of 100 is in range without a float rounding
    -- it either way.
    if f.execOn then
        -- The width snap, the same fault the target outline had: a line some
        -- fraction of a pixel wide rounds each edge on its own as the plate moves,
        -- and wobbles between one width and the next. Snapped once against the
        -- scale of the moment, it went fractional as soon as that scale moved —
        -- the engine growing the target's plate, the scale ease — and grew fatter
        -- on the target too. So the widths are whole screen pixels against the
        -- bar's CURRENT effective scale, re-done whenever that moves. This runs
        -- straight after updateStyle and on every slow tick, like the border check.
        local es = f.health:GetEffectiveScale()
        if es and es > 0 and not (f.execScale and math.abs(es - f.execScale) <= 0.0001) then
            f.execScale = es
            local factor = PixelUtil and PixelUtil.GetPixelToUIUnitFactor
                and PixelUtil.GetPixelToUIUnitFactor()
            -- One screen pixel in the bar's units; without PixelUtil, one bar unit.
            local px = (factor and factor > 0) and factor / es or 1
            f.execMarker:SetWidth(f.execPx * px)
            f.execGlowL:SetWidth(f.execGlowPx * px)
            f.execGlowR:SetWidth(f.execGlowPx * px)
        end

        local show = (not f.execGate) or cur * 100 <= max * f.execGate
        if show ~= f.execShown then
            f.execShown = show
            local glow = show and f.execGlowOn
            f.execMarker:SetShown(show)
            f.execGlowL:SetShown(glow)
            f.execGlowR:SetShown(glow)
        end
    end

    local grp = f.group
    local texts = f.healthTexts
    if grp.showHealthText == false then
        for _, fs in pairs(texts) do fs:SetText("") end
        return
    end
    local percent = math.floor(cur / max * 100 + 0.5)
    local scur, smax = shortNum(cur), shortNum(max)
    for _, slot in ipairs(Data.HEALTH_TEXT_SLOTS) do
        local value = grp[slot.format] or "none"
        if value == "none" then
            texts[slot.key]:SetText("")
        else
            -- Falls back rather than erroring on an unknown value: a profile imported
            -- from a build that had a format this one doesn't should show SOMETHING.
            local fmt = Data.HEALTH_FORMAT_BY_VALUE[value] or Data.HEALTH_FORMAT_BY_VALUE.percent
            texts[slot.key]:SetText(fmt.build(scur, percent, smax))
        end
    end
end

-- The client returns -1 for a unit whose level it won't state — the skull — once
-- the unit is more than this many levels above the player. So the lowest it can
-- actually be is the first level past the cut-off, shown with a "+" to say it's
-- a floor. The gap is the game's long-standing 10 and nothing exposes it.
local SKULL_LEVEL_GAP = 10

local function levelText(unit)
    local level = UnitLevel(unit)
    if level and level > 0 then return tostring(level) end

    local playerLevel = UnitLevel("player") or 0
    if playerLevel > 0 then
        return (playerLevel + SKULL_LEVEL_GAP + 1) .. "+"
    end
    -- Only reachable before the player's own level is known, which is a frame
    -- or two at login rather than a state worth inventing a number for.
    return "??"
end

-- <Guild Name>, or nothing at all. Its own function rather than a block inside
-- updateName because it is also re-read on the slow tick: the client will hand
-- out a player's NAME before it can answer for their guild, and no event fires
-- when the second one lands — so a plate that appeared a frame too early would
-- otherwise wear a blank line for as long as the unit was on screen.
--
-- Costs one table lookup on every plate that isn't a player's, since only the
-- enemyPlayer block carries showGuild at all.
local function updateGuild(f)
    local fs = f.guild
    if not fs then return end

    local grp = f.group
    if not (grp and grp.showGuild and f.unit and UnitIsPlayer(f.unit)) then
        fs:Hide()
        return
    end

    local guild = GetGuildInfo(f.unit)
    if guild and guild ~= "" then
        fs:SetText("<" .. guild .. ">")
        fs:Show()
    else
        -- Hidden rather than left empty: an empty string still reserves its line
        -- height, and anything placed under the plate would sit low for a
        -- guildless player and not for anyone else.
        fs:SetText("")
        fs:Hide()
    end
end

local function updateName(f)
    local unit = f.unit
    if not unit then return end
    local grp = f.group
    -- For the two colour fallbacks below. Nothing here needs it when the dynamic
    -- colour applies, so it's fetched once rather than per branch.
    local g = (cfg() or {}).general

    if grp.showName ~= false then
        local ov = f.override
        local name = (ov and ov.rename and ov.rename ~= "" and ov.rename)
            or Data.GetNpcName(f.npcID) or UnitName(unit) or ""
        local limit = tonumber(grp.truncateName) or 0
        if limit > 0 and #name > limit then name = name:sub(1, limit) .. ".." end
        f.name:SetText(name)

        -- How much room the name gets depends on where it is: sharing the strip above
        -- the bar means leaving room for the level text; on the bar it's bounded by the
        -- bar; below it has the whole width.
        --
        -- The level's own row is asked for rather than assumed: it is placed
        -- independently now, and a level moved off the strip the name is on has no
        -- claim on the name's width.
        local place = namePlacementFor(f, grp)
        local levelRow = Data.NamePlacement(grp.levelPlacement or "aboveRight").row
        local sharesWithLevel = grp.showLevel ~= false and levelRow == place.row
        local reserve = 0
        if place.row == "above" and sharesWithLevel then
            reserve = 28
        elseif place.row == "inner" then
            reserve = 6
        end
        f.name:SetWidth(math.max(10, (f:GetWidth() or 0) - reserve))

        -- Class colour wins where it applies; the font block's colour is what the
        -- name falls back to, which is where the white this used to force went.
        local cc = grp.classColorName and UnitIsPlayer(unit) and classColorFor(unit)
        -- A Specific Unit name colour beats the class colour: it was picked for
        -- this one unit.
        if ov and ov.useNameColor and type(ov.nameColor) == "table" then cc = ov.nameColor end
        if cc then
            f.name:SetTextColor(cc[1], cc[2], cc[3])
        elseif g then
            addon.Font.ApplyColor(f.name, elementFont(g, "nameFont"), generalFont(g), 1, 1, 1)
        end
    end

    updateGuild(f)

    if grp.showLevel ~= false then
        local level = UnitLevel(unit)
        f.level:SetText(levelText(unit))
        -- Same shape as the name: the level's own difficulty colour is the point of
        -- this text, so it wins, and the block's colour covers everything it can't
        -- answer for (a ?? mob has no difficulty colour).
        local c = (level and level > 0) and GetQuestDifficultyColor
            and GetQuestDifficultyColor(level) or nil
        if c then
            f.level:SetTextColor(c.r, c.g, c.b)
        elseif g then
            addon.Font.ApplyColor(f.level, elementFont(g, "levelFont"), generalFont(g), 0.9, 0.9, 0.9)
        end
    end
end

-- ── Target of target ─────────────────────────────────────────────────────────
-- Polled on the slow tick, not event-driven: there is no event for "the mob
-- changed target" (UNIT_TARGET doesn't fire for nameplate tokens). Two API calls
-- per plate at 10Hz, skipped entirely when off.
--
-- Test mode uses an expiry timestamp rather than a flag plus timer, so the poll
-- tick already running is all that's needed to end it.
local TOT_TEST_SECONDS = 20
local totTestUntil = 0

-- Two straight fades meeting at half, shared by the name and the bar. The MIDDLE
-- colour is its own setting rather than derived: a straight green-to-red blend
-- spends its centre in a muddy olive. Setting it to the halfway blend of the
-- ends gives the plain single fade back.
local function healthRamp(cfgT, frac)
    local r1, g1, b1, r2, g2, b2, t
    if frac >= 0.5 then
        r1, g1, b1 = rgb(cfgT.totRampMid,  1, 1, 0)
        r2, g2, b2 = rgb(cfgT.totRampFull, 0, 1, 0)
        t = (frac - 0.5) * 2
    else
        r1, g1, b1 = rgb(cfgT.totRampEmpty, 1, 0, 0)
        r2, g2, b2 = rgb(cfgT.totRampMid,   1, 1, 0)
        t = frac * 2
    end
    return r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t
end

-- The ways the line comes to nothing — switched off, filtered out by unit type,
-- or the unit isn't swinging at anybody — all leave the same three pieces to put
-- away. The clipped copy among them: it is a sibling of the name rather than a
-- child, so hiding the name does not take it with it.
local function hideTargetOfTarget(f)
    f.totText:Hide()
    f.totClip:Hide()
    f.totBar:Hide()
end

local function updateTargetOfTarget(f)
    local d = cfg()
    local g = d and d.general
    local now = GetTime()
    local testing = now < totTestUntil

    -- Name-only plates get nothing even under test: the corner it hangs off belongs
    -- to a bar that isn't on screen.
    if not (g and f.unit) or f.nameOnly then
        hideTargetOfTarget(f)
        return
    end

    -- Everything below reads `t`, not `g`: a unit type that has been given its own
    -- target-of-target block runs the whole element off that instead. `overridden`
    -- is only needed for the unit filter just below.
    local t, overridden = totSettings(f, g)

    -- Test mode does override the enable switch.
    if not (t.totEnabled or testing) then
        hideTargetOfTarget(f)
        return
    end

    -- Which plates get the line at all. The split is the one the two unit tabs are
    -- named for, so a friendly takes the same answer as its hostile counterpart.
    --
    -- Asked of `f.kind` rather than of the unit, which keeps this free in a function
    -- that runs per plate at 10Hz: whether something is a player is the one thing
    -- about it that cannot change while its plate is up, so the value cached at
    -- attach can't go stale here the way a hostility check would.
    --
    -- Skipped for a unit type running its own block, which has already answered this
    -- with its own enable switch — and by test mode along with the switch above, so
    -- styling can still be previewed against whatever plates are on screen.
    if not (testing or overridden) then
        local units = g.totUnits or "all"
        if units ~= "all" then
            local isPlayer = f.kind == "enemyPlayer" or f.kind == "friendlyPlayer"
            if isPlayer ~= (units == "player") then
                hideTargetOfTarget(f)
                return
            end
        end
    end

    -- The token is only built when there is something to build it for, so the
    -- whole feature costs one table lookup per plate per tick while it is off.
    local tot, name
    if testing then
        name = "testmode"
    else
        tot  = f.unit .. "target"
        name = UnitExists(tot) and UnitName(tot) or nil
    end
    if not name or name == "" then
        hideTargetOfTarget(f)
        return
    end

    f.totText:SetText(name)
    local lineH = f.totText:GetStringHeight() or 0

    -- Read once for both the name and the bar; skipped when nothing will use it.
    --
    -- Classic Era reports health for units outside your group on a 0-100 scale, not
    -- real hit points, so nothing here shows a number. Clamped, because a heal in
    -- the same frame as the read can put current above maximum.
    local mode = t.totColorMode or "class"
    -- Without the clipping API there is nothing to drain, so that mode becomes
    -- the plain health colour rather than a setting that does nothing.
    if mode == "drain" and not f.totCanClip then mode = "health" end

    local frac
    if mode == "health" or mode == "drain" or t.totBarEnabled or testing then
        if testing then
            frac = (totTestUntil - now) / TOT_TEST_SECONDS
        else
            local maxHP = UnitHealthMax(tot) or 0
            frac = maxHP > 0 and ((UnitHealth(tot) or 0) / maxHP) or 0
        end
        if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
    end

    -- One of them, never a blend. Class colour is only asked for in class mode and
    -- only a player has one, so anything else falls through to the custom colour.
    -- The bar takes what the name landed on unless it has a ramp of its own.
    --
    -- Drain mode reports the SPENT colour here, since that's what the name
    -- underneath wears.
    local cc = (mode == "class") and tot and UnitIsPlayer(tot) and classColorFor(tot)
    local cr, cg, cb
    if mode == "health" and frac then
        cr, cg, cb = healthRamp(t, frac)
    elseif mode == "drain" then
        -- Dim rather than invisible by default — the name still has to be readable.
        cr, cg, cb = rgb(t.totSpentColor, 0.35, 0.35, 0.35)
    elseif cc then
        cr, cg, cb = cc[1], cc[2], cc[3]
    else
        cr, cg, cb = rgb(t.totColor, 0.80, 0.80, 0.80)
    end
    f.totText:SetTextColor(cr, cg, cb)
    f.totText:Show()

    -- The coloured copy, cut to the health left. Pinned to the base name's own top
    -- left corner rather than the plate, so it lands on it whichever corner the name
    -- hangs from; the width says how much is still coloured.
    if mode == "drain" and frac then
        local clip = f.totClip
        f.totFill:SetText(name)
        f.totFill:SetTextColor(healthRamp(t, frac))
        clip:ClearAllPoints()
        clip:SetPoint("TOPLEFT", f.totText, "TOPLEFT", 0, 0)
        clip:SetSize(math.max(1, (f.totText:GetStringWidth() or 0) * frac),
            math.max(1, lineH))
        clip:Show()
    else
        f.totClip:Hide()
    end

    local bar = f.totBar
    if not (t.totBarEnabled or testing) then
        bar:Hide()
        return
    end

    -- Zero means "as wide as the name", so this is redone per tick rather than in
    -- updateStyle: GetStringWidth only answers once the text is set, and the name is
    -- a different width for every unit.
    local w = tonumber(t.totBarWidth) or 0
    if w <= 0 then w = f.totText:GetStringWidth() or 0 end
    bar:SetWidth(math.max(1, w))

    -- Anchored to the same plate corner the NAME is, not to the name itself: each
    -- has its own nudge pair, and hung off the text every move of the name dragged
    -- the bar along. Outer edge to outer edge, so a bar matching the name lines up
    -- and a fixed-width one still ends at the corner.
    local x = tonumber(t.totBarX) or 0
    local y = tonumber(t.totBarY) or 0
    local right = (t.totAnchor or "bottomRight") ~= "bottomLeft"
    local into  = (f.group and f.group.showCastBar ~= false) and f.cast or f.health
    bar:ClearAllPoints()
    if t.totBarPlacement == "above" then
        -- Bottom edge where the name's top is, i.e. between the plate and the
        -- name — the 2px the name is dropped by is the gap it leaves behind.
        bar:SetPoint(right and "BOTTOMRIGHT" or "BOTTOMLEFT", into,
            right and "BOTTOMRIGHT" or "BOTTOMLEFT", x, y)
    else
        -- Top edge 2px under the name's bottom: the name's own 2px drop, its
        -- height, and the gap again.
        bar:SetPoint(right and "TOPRIGHT" or "TOPLEFT", into,
            right and "BOTTOMRIGHT" or "BOTTOMLEFT", x, -(4 + lineH) + y)
    end

    -- Read above, where the name may already have wanted it.
    bar:SetValue(frac or 0)

    if t.totBarGradient ~= false and frac then
        bar:SetStatusBarColor(healthRamp(t, frac))
    else
        bar:SetStatusBarColor(cr, cg, cb)
    end
    bar:Show()
end

-- ── Icons ────────────────────────────────────────────────────────────────────
-- One table rather than a local apiece, for the same reason `Boss` below is:
-- this file is one Lua chunk, chunks get 200 locals, and it has been over.
local Icons = {}

-- All are placed against the health bar, so a name-only plate gets none — each
-- entry point checks `f.nameOnly`. `preview` is switched on by the settings UI
-- while the Icons tab is open; one flag for the lot, since they share the tab.
Icons.preview = false

-- The standard icon-art crop: 64x64 files with a border baked in that everything
-- else in the game trims off the same way.
Icons.CROP = { 0.08, 0.92, 0.08, 0.92 }

-- Something that differs per plate and holds still while the plate is up, so a
-- preview can vary itself without keeping state to reset on recycle. The unit
-- token is exactly that.
function Icons.seed(f)
    return tonumber(string.match(f.unit or "", "%d+")) or 1
end

-- The eight raid markers are one 4x2 sheet, indexed left to right, top row first
-- — the layout SetRaidTargetIconTexture walks.
function Icons.raidCoords(index)
    local i = index - 1
    local l = (i % 4) * 0.25
    local t = math.floor(i / 4) * 0.25
    return l, l + 0.25, t, t + 0.25
end

function Icons.updateRaid(f)
    local opt = iconOpts(cfg(), "raidMarker")
    if f.nameOnly or not (opt and opt.enabled ~= false and f.unit) then
        f.raidIcon:Hide()
        return
    end

    -- Behind the enable check, not ahead of it: unticking the box still has to mean
    -- the icon is gone. A different marker per plate, since the eight are one sheet.
    local index
    if Icons.preview then
        index = ((Icons.seed(f) - 1) % 8) + 1
    else
        index = GetRaidTargetIndex and GetRaidTargetIndex(f.unit) or nil
    end
    if not index then
        f.raidIcon:Hide()
        return
    end
    f.raidIcon:SetTexCoord(Icons.raidCoords(index))
    f.raidIcon:Show()
end

-- The classification icons are atlases the client draws its own nameplates with.
-- An atlas a build lacks draws nothing rather than failing, so each carries a
-- fallback file. The faction pair crops at 0.65625, where the art stops.
Icons.ART = {
    factionAlliance = { file = "Interface\\TargetingFrame\\UI-PVP-Alliance",
                        crop = { 0, 0.65625, 0, 0.65625 } },
    factionHorde    = { file = "Interface\\TargetingFrame\\UI-PVP-Horde",
                        crop = { 0, 0.65625, 0, 0.65625 } },
    elite           = { atlas = "nameplates-icon-elite-gold",
                        file  = "Interface\\Icons\\INV_Misc_Head_Dragon_01" },
    rare            = { atlas = "nameplates-icon-elite-silver",
                        file  = "Interface\\Icons\\INV_Misc_Head_Dragon_01",
                        desaturate = true },
    pet             = { file = "Interface\\Icons\\Ability_Hunter_BeastCall" },
}

function Icons.setArt(tex, art)
    -- Worked out on first use and kept: whether this build has the atlas is a fact
    -- about the client, and asking costs a table per call.
    if art.useAtlas == nil then
        art.useAtlas = (art.atlas and C_Texture and C_Texture.GetAtlasInfo
            and C_Texture.GetAtlasInfo(art.atlas)) and true or false
    end

    if art.useAtlas then
        -- false: an atlas carries its own size and this one must not use it —
        -- the size on screen is the Size setting, applied by layoutIcon.
        tex:SetAtlas(art.atlas, false)
        -- The atlas pair is already gold and silver; `desaturate` is only how
        -- one fallback file stands in for both.
        tex:SetDesaturated(false)
    else
        tex:SetTexture(art.file)
        tex:SetTexCoord(unpack(art.crop or Icons.CROP))
        tex:SetDesaturated(art.desaturate and true or false)
    end
end

function Icons.apply(tex, d, key, art)
    local opt = iconOpts(d, key)
    if not (opt and opt.enabled ~= false and art) then
        tex:Hide()
        return
    end
    Icons.setArt(tex, art)
    tex:Show()
end

-- The four markers that say what the unit IS. On handover rather than the tick,
-- since none of them changes while a plate is on a unit.
function Icons.updateUnit(f)
    local d    = cfg()
    local unit = f.unit
    if f.nameOnly or not (d and unit) then
        f.factionIcon:Hide()
        f.eliteIcon:Hide()
        f.rareIcon:Hide()
        f.petIcon:Hide()
        return
    end

    local art = Icons.ART
    local faction, elite, rare, pet
    if Icons.preview then
        -- Every marker on every plate: standing somewhere with an elite, a rare, a pet
        -- and both factions in view at once isn't something you can arrange.
        faction = (Icons.seed(f) % 2 == 0) and art.factionHorde or art.factionAlliance
        elite, rare, pet = art.elite, art.rare, art.pet
    else
        -- Nil for anything neutral or unaligned, which is most mobs.
        local group = UnitFactionGroup and UnitFactionGroup(unit)
        faction = (group == "Alliance" and art.factionAlliance)
            or (group == "Horde" and art.factionHorde)
            or nil

        -- A rare elite is both and wears both — two independent switches, so picking one
        -- would answer a question the settings didn't ask.
        local class = (UnitClassification and UnitClassification(unit)) or "normal"
        elite = (class == "elite" or class == "rareelite" or class == "worldboss")
            and art.elite or nil
        rare  = (class == "rare" or class == "rareelite")
            and art.rare or nil

        -- Player-controlled and not a player: that is what separates the
        -- hunter's boar from the boar stood next to it.
        pet = (UnitPlayerControlled and UnitPlayerControlled(unit)
            and not UnitIsPlayer(unit)) and art.pet or nil
    end

    Icons.apply(f.factionIcon, d, "faction", faction)
    Icons.apply(f.eliteIcon,   d, "elite",   elite)
    Icons.apply(f.rareIcon,    d, "rare",    rare)
    Icons.apply(f.petIcon,     d, "pet",     pet)
end

-- ── Aura tracking ────────────────────────────────────────────────────────────
-- Two whitelisted strips above the health bar. Driven by UNIT_AURA rather than
-- polled — a raid pull fires it dozens of times a second across every plate — so
-- it only marks the plate dirty and the poll tick scans at most once per 0.1s.
local AURA_FILTER   = { buffs = "HELPFUL", debuffs = "HARMFUL" }
local AURA_KINDS    = { "buffs", "debuffs" }
-- Classic Era's aura list is capped at 40; the loop breaks on the first empty
-- slot anyway, so this is only the guard against an API that never returns nil.
local MAX_AURA_SCAN = 40
-- What an aura the client can't hand out an icon for is drawn as.
local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"

-- One reader for both aura APIs: C_UnitAuras on current builds, UnitAura on
-- Classic Era. Same flat tuple either way, plus the caster where the client
-- names one — a DoT two people are running needs it to tell the timers apart.
--
-- The last field is the dispel school ("Magic", "Curse", "Disease", "Poison", or
-- "" / nil for none). Only ever asked about for a BUFF, where "Magic" is the one
-- thing on a hostile plate that is a decision: it means purgeable.
local function clientAura(unit, index, filter)
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        local a = C_UnitAuras.GetAuraDataByIndex(unit, index, filter)
        if not a then return nil end
        return a.name, a.icon, a.applications, a.duration, a.expirationTime, a.spellId,
               a.sourceUnit, a.dispelName
    end
    if not UnitAura then return nil end
    local name, icon, count, dispel, duration, expires, caster, _, _, spellID = UnitAura(unit, index, filter)
    if not name then return nil end
    return name, icon, count, duration, expires, spellID, caster, dispel
end

-- Handed up to the armor gradient, which runs several hundred lines above this
-- and needs exactly these two: it is one plate colour among several and belongs
-- with the others, but the reader it scans debuffs with is this one.
Armor.readAura, Armor.maxScan = clientAura, MAX_AURA_SCAN

-- Classic Era fills duration and expirationTime in only for auras the PLAYER
-- applied. Everything else — the rest of the raid's debuffs on the boss, a
-- mob's own buffs — arrives zeroed, which drawAuraIcon correctly renders as an
-- icon with no swipe and no countdown.
--
-- addon.Durations reconstructs those from the combat log, so ask it for the
-- ones the client left blank and never for the ones it answered: a real
-- duration from the API is the truth and this is a reconstruction.
local function readAura(unit, index, filter)
    local name, icon, count, duration, expires, spellID, caster, dispel =
        clientAura(unit, index, filter)
    if not name then return nil end

    if Durations and spellID and ((tonumber(duration) or 0) <= 0 or (tonumber(expires) or 0) <= 0) then
        local d, e = Durations.GetDuration(unit, spellID, caster, name)
        if d then duration, expires = d, e end
    end

    return name, icon, count, duration, expires, spellID, Data.IsMagicAura(spellID, dispel)
end

-- Coarse at the top, precise at the bottom: "1.4" where "23m" would do is
-- unreadable at nameplate size.
local function auraTimeText(remaining)
    if remaining >= 3600 then return string.format("%dh", math.floor(remaining / 3600 + 0.5)) end
    if remaining >= 60   then return string.format("%dm", math.floor(remaining / 60   + 0.5)) end
    if remaining >= 10   then return string.format("%d",  math.floor(remaining)) end
    return string.format("%.1f", remaining)
end

local function hideAuraRow(row)
    row.shown = 0
    row:Hide()
    for _, b in ipairs(row.icons) do
        b.expires, b.duration = nil, nil
        b:Hide()
    end
end

-- Everything an icon is drawn from, resolved once per row rather than once per
-- icon. Reused rather than rebuilt each time: this runs per plate per tick.
local auraStyle = {}

-- `pin` names the point on the health bar the row hangs off, for rows with a
-- corner of their own. Passed rather than read off `o` because it's a fact about
-- which strip this is — and the style table is reused, so a value left behind
-- would move the next row.
--
-- `special` marks a special buff frame, which is the one caller whose growth can
-- run vertically and whose own attach point is worked out rather than derived
-- from the growth alone. Both fields are written on every call for the reason
-- above: a leftover rowPoint would re-anchor the next row through here.
local function readAuraStyle(o, g, pin, special)
    local st = auraStyle
    st.pin     = pin
    st.size    = math.max(4, tonumber(o.size) or 20)
    st.spacing = math.max(0, tonumber(o.spacing) or 2)
    st.max     = math.max(1, math.min(20, tonumber(o.max) or 8))
    if special then
        st.growth   = Data.SpecialGrowth(o.growth)
        st.vertical = Data.SPECIAL_VERTICAL[st.growth] and true or false
        st.rowPoint = Data.SpecialRowPoint(pin, st.growth)
    else
        st.growth   = Data.AuraGrowth(o.growth)
        st.vertical = false
        st.rowPoint = nil
    end
    st.step    = st.size + st.spacing

    -- Icon text takes the general font block, sized by the row's own timer size —
    -- these strings are centred on an icon, so the block's offsets are left out of
    -- it (they place the plate's own text, not what is drawn on an aura).
    st.font     = generalFont(g)
    st.textSize = math.max(6, tonumber(o.timerSize) or 9)
    st.showTime = o.showTimer ~= false
    st.showQty  = o.showStacks ~= false
    -- Undefined on anything that isn't a buffs/debuffs row (a special buff frame,
    -- Boss Mods) rather than false, so this reads as "false" for those the same way
    -- any other setting they never shipped would.
    st.reverseSwipe = o.reverseSwipe and true or false

    st.borderSize = math.max(0, math.floor((tonumber(o.borderSize) or 1) + 0.5))
    st.br, st.bg, st.bb = rgb(o.borderColor, 0, 0, 0)

    -- The Magic border, off the BUFFS row of the unit type — `o` is that row for
    -- the strip above the health bar, and for a special frame it is the frame,
    -- which has no such setting of its own, so Special.updateRow passes the row's
    -- in. nil here means the icons draw with the plain border, as they always did.
    --
    -- Its own thickness, and it stands on its own: a purgeable buff gets this
    -- border even where the row's plain one is switched off, which is what makes
    -- "no borders, except mark the ones I can dispel" expressible.
    if o.magicBorder then
        st.magicR, st.magicG, st.magicB = rgb(o.magicBorderColor, 0.25, 0.45, 1)
        st.magicSize = math.max(0, math.floor((tonumber(o.magicBorderSize) or 2) + 0.5))
    else
        st.magicR, st.magicG, st.magicB = nil, nil, nil
        st.magicSize = 0
    end

    st.x = tonumber(o.x) or 0
    st.y = tonumber(o.y) or 0
    return st
end

-- One icon, from a real aura or a made-up preview one. Shared deliberately: the
-- preview is only worth anything drawn by the same code as the real thing, since
-- a second copy would drift and start lying.
-- `magic` marks a purgeable buff, and is the one thing that can override the
-- border colour. Nothing else about the icon changes: it is a hint on something
-- you were already watching, not a second kind of icon.
local function drawAuraIcon(row, index, st, icon, count, duration, expires, now, magic)
    local b = auraIcon(row, index)

    b:SetSize(st.size, st.size)
    b:ClearAllPoints()
    -- The first icon pins to the growth edge and the rest queue behind it, so the
    -- one you look at first never moves. Centred is the exception by definition,
    -- and falls into the "from the near edge" branch of its axis — the ROW is
    -- what's centred, and finishAuraRow sizes it to exactly these icons.
    if st.vertical then
        if st.growth == "up" then
            b:SetPoint("BOTTOM", row, "BOTTOM", 0, (index - 1) * st.step)
        else
            b:SetPoint("TOP", row, "TOP", 0, -(index - 1) * st.step)
        end
    elseif st.growth == "left" then
        b:SetPoint("RIGHT", row, "RIGHT", -(index - 1) * st.step, 0)
    else
        b:SetPoint("LEFT", row, "LEFT", (index - 1) * st.step, 0)
    end

    b.icon:SetTexture(icon or QUESTION_MARK)

    -- A marked buff takes the Magic border's own weight and colour; everything
    -- else takes the row's. Checked before the row's own size rather than inside
    -- it, so the mark still lands on a row drawn with no border at all.
    local marked = magic and st.magicR and st.magicSize > 0
    local edge   = marked and st.magicSize or st.borderSize
    if edge > 0 then
        layoutBorder(b.border, b, edge, 0)
        if marked then
            paintBorder(b.border, st.magicR, st.magicG, st.magicB, 1)
        else
            paintBorder(b.border, st.br, st.bg, st.bb, 1)
        end
        setBorderShown(b.border, true)
    else
        setBorderShown(b.border, false)
    end

    -- Set on every icon regardless of whether it's showing a cooldown this pass:
    -- the frame is recycled, so a stale value from whatever this slot last drew
    -- would otherwise ride along into a permanent aura that later gets a timer.
    if b.cd.SetReverse then b.cd:SetReverse(st.reverseSwipe) end

    duration = tonumber(duration) or 0
    expires  = tonumber(expires)  or 0
    if duration > 0 and expires > 0 then
        b.cd:SetCooldown(expires - duration, duration)
        b.cd:Show()
        b.duration, b.expires = duration, expires
    else
        -- Permanent auras (and anything the client won't give a duration for)
        -- get no swipe and no timer rather than a full one that never moves.
        b.cd:SetCooldown(0, 0)
        b.cd:Hide()
        b.duration, b.expires = nil, nil
    end

    b.timerOn = st.showTime and b.expires and true or false
    addon.Font.Apply(b.timer, st.font, FONT_DEFAULT, st.textSize)
    addon.Font.ApplyColor(b.timer, st.font, FONT_DEFAULT, 1, 1, 1)
    b.timer:SetShown(b.timerOn)
    if b.timerOn then b.timer:SetText(auraTimeText(math.max(0, b.expires - now))) end

    count = tonumber(count) or 0
    addon.Font.Apply(b.count, st.font, FONT_DEFAULT, st.textSize)
    addon.Font.ApplyColor(b.count, st.font, FONT_DEFAULT, 1, 1, 1)
    b.count:SetShown(st.showQty and count > 1)
    if count > 1 then b.count:SetFormattedText("%d", count) end

    b:Show()
    return b
end

-- Sizes the row to exactly the icons on it and pins it to the growth edge — see
-- createAuraRow for why fitting it makes "centred" free.
local function finishAuraRow(f, row, shown, st)
    if shown == 0 then
        hideAuraRow(row)
        return
    end

    for i = shown + 1, #row.icons do
        local b = row.icons[i]
        b.expires, b.duration = nil, nil
        b:Hide()
    end

    row.shown = shown
    -- Sized to exactly its icons along whichever axis they run, which is what
    -- makes "centred" free: centring the row centres what is on it.
    local span = shown * st.size + (shown - 1) * st.spacing
    if st.vertical then
        row:SetSize(st.size, span)
    else
        row:SetSize(span, st.size)
    end
    row:ClearAllPoints()

    -- Anchored to the health bar, not `f`: on a name-only plate the bar is hidden
    -- but still positioned, so the strip lands where it always does.
    local mine, theirs
    if st.growth == "right" then
        mine, theirs = "BOTTOMLEFT", "TOPLEFT"
    elseif st.growth == "left" then
        mine, theirs = "BOTTOMRIGHT", "TOPRIGHT"
    else
        mine, theirs = "BOTTOM", "TOP"
    end

    -- A row pinned to a corner keeps that corner whichever way it grows. The boss
    -- mod strip is the one that does — growing leftwards would otherwise send "off
    -- the top left" to the far end of the plate.
    --
    -- A special buff frame brings both halves with it: it can hang off any of the
    -- eight points and run in any of six directions, so which of its own corners
    -- meets the bar is worked out from the pair rather than from the growth.
    row:SetPoint(st.rowPoint or mine, f.health, st.pin or theirs, st.x, st.y)
    row:Show()
end

-- A by-name entry has no ID or art of its own, so it learns from the auras it
-- matches. Only name entries: an ID entry already knows its only ID. Free in the
-- steady state (one table lookup after the first), which is what lets it sit in
-- the scan loop.
local function learnAura(entry, spellID, icon)
    if not (entry and spellID) or entry.id then return end
    if Data.NoteAuraSeen(entry, spellID, icon) and NP.onAuraLearned then
        NP.onAuraLearned()
    end
end

-- ── Learned catalogue ────────────────────────────────────────────────────────
-- Walks every aura a plate wears, not just whitelisted ones, so the settings
-- panel can offer a list of things actually met.
--
-- Deliberately NOT on the 0.1s tick: a full scan is forty reads per filter per
-- plate. Three seconds a plate turns twenty thousand reads a minute into a few
-- hundred, and misses nothing lasting longer than a global cooldown.
local LEARN_INTERVAL = 3

local function learnFromPlate(f, now)
    if not f.unit then return end
    if f.learnAt and now < f.learnAt then return end
    -- Staggered, not aligned: without the jitter every plate that appeared in
    -- the same pull would come due on the same frame for the rest of the fight.
    f.learnAt = now + LEARN_INTERVAL + math.random() * 0.5

    -- Resolved once for the plate rather than per aura: what is wearing them
    -- doesn't change between slot 1 and slot 40.
    local isPlayer = UnitIsPlayer(f.unit) and true or false
    local unitName = (not isPlayer) and UnitName(f.unit) or nil

    local touched = false
    for _, which in ipairs(AURA_KINDS) do
        local filter = AURA_FILTER[which]
        for i = 1, MAX_AURA_SCAN do
            local name, icon, _, _, _, spellID = readAura(f.unit, i, filter)
            if not name then break end
            if Data.NoteLearnedAura(which, spellID, name, icon, isPlayer, unitName) then
                touched = true
            end
        end
    end
    if touched and NP.onAuraLearned then NP.onAuraLearned() end
end

-- ── Inferred auras ───────────────────────────────────────────────────────────
-- Classic Era won't report a hostile player's buffs: the aura API answers for
-- your target, mouseover and group and nothing else, which is why a whitelisted
-- Battle Shout never shows on an enemy plate.
--
-- The events do carry it: UNIT_SPELLCAST_SUCCEEDED against their nameplate unit,
-- and SPELL_AURA_APPLIED/_REFRESH/_REMOVED by GUID in the combat log. Neither
-- has a duration and both go quiet out of range, so this is a record of what was
-- last seen and always loses to a real aura.
local AURA_SUBEVENTS = {
    SPELL_AURA_APPLIED      = "apply",
    SPELL_AURA_REFRESH      = "apply",
    SPELL_AURA_APPLIED_DOSE = "apply",
    SPELL_AURA_REMOVED_DOSE = "apply",
    SPELL_AURA_REMOVED      = "drop",
    SPELL_AURA_BROKEN       = "drop",
    SPELL_AURA_BROKEN_SPELL = "drop",
}

local AURA_TYPE_ROW = { BUFF = "buffs", DEBUFF = "debuffs" }

-- The store itself, as one table rather than six file locals: this file is at
-- Lua's 200-local ceiling for a chunk, and six of them for one subsystem is the
-- easiest six to give back.
--
--   bags    [destGUID] = { [lowercased spell name] = record }. Keyed on name,
--           not ID, so ranks collapse into one icon and a real and an inferred
--           Battle Shout don't both draw.
--   guids   how many GUIDs `bags` holds, so the idle case costs one compare.
--   TTL     with no duration to expire on, an inferred aura rides until the log
--           says it's gone — which needs the unit in range. Five minutes is the
--           backstop.
--   SWEEP   how often the store is walked for records nothing is looking at any
--           more, and `since` is the clock against it.
--   scratch the sort buffer collectInferred fills, reused per call.
local Infer = {
    bags    = {},
    guids   = 0,
    TTL     = 300,
    SWEEP   = 10,
    since   = 0,
    scratch = {},
}

-- The combat log deals only in GUIDs — no unit token, so no UnitIsPlayer — but
-- player GUIDs are the only ones beginning "Player". Hostility doesn't come into
-- it, since friendly units share the enemy block.
local function unitKeyForGUID(guid)
    if type(guid) ~= "string" then return nil end
    return guid:sub(1, 6) == "Player" and "enemyPlayer" or "enemyNPC"
end

-- The filter that keeps the store to a handful of records: almost everything the
-- combat log shouts about is rejected here.
-- `key` is the lowercased name, which the caller has already had to make.
local function trackedEntry(unitKey, which, spellID, key)
    local lookup = Data.AuraLookup(unitKey, which)
    if lookup.count == 0 then return nil end
    return (spellID and lookup.byID[spellID])
        or (key and lookup.byName[key])
        or nil
end

-- UNIT_AURA normally marks a plate stale, and for these units it never comes. So
-- every change to the store nudges the plate itself, or an enemy's buff would
-- appear (and linger) only on an unrelated rescan.
local function markInferredDirty(guid)
    local f = guid and byGUID[guid]
    if f then f.auraDirty = true end
end

local function forgetInferred(guid, name)
    local bag = guid and Infer.bags[guid]
    if not bag then return end
    if name then
        if bag[name:lower()] == nil then return end
        bag[name:lower()] = nil
        markInferredDirty(guid)
        if next(bag) ~= nil then return end
    else
        markInferredDirty(guid)
    end
    Infer.bags[guid] = nil
    Infer.guids = Infer.guids - 1
end

-- ── Linked auras ─────────────────────────────────────────────────────────────
-- Stances, forms, aspects and paladin auras replace one another: what a warrior
-- gains by pressing Berserker Stance is a Battle Stance he no longer has. The
-- combat log carries both halves of that — but only while it can see him.
--
-- Out of range there is no removal event, so a swap made out of combat is a
-- stance that arrives and never leaves: he walks back in, swaps again, and the
-- plate wears two of them until the TTL backstop. Applying any member of a set
-- therefore drops the rest of that set off the same GUID, which is the removal
-- the log never sent. Data.LinkedAuras holds the sets.
--
-- Called BEFORE the whitelist gate below, deliberately: the aura arriving does
-- not have to be tracked for the one it replaces to be gone, and a list holding
-- only Battle Stance still has to lose it when he presses Berserker.
local function forgetLinked(guid, key)
    local names = Data.LinkedAuras(key)
    local bag = names and Infer.bags[guid]
    if not bag then return end

    local dropped = false
    for _, other in ipairs(names) do
        if other ~= key and bag[other] ~= nil then
            bag[other] = nil
            dropped = true
        end
    end
    if not dropped then return end

    markInferredDirty(guid)
    if next(bag) == nil then
        Infer.bags[guid] = nil
        Infer.guids = Infer.guids - 1
    end
end

local function rememberInferred(guid, which, spellID, name, icon, count, srcGUID)
    if not (guid and name) then return end
    local unitKey = unitKeyForGUID(guid)
    if not unitKey then return end

    local key = name:lower()
    forgetLinked(guid, key)

    local entry = trackedEntry(unitKey, which, spellID, key)
    if not entry then return end

    local bag = Infer.bags[guid]
    if not bag then
        bag = {}
        Infer.bags[guid] = bag
        Infer.guids = Infer.guids + 1
    end

    local rec = bag[key]
    if not rec then
        rec = {}
        bag[key] = rec
    end

    rec.which   = which
    rec.spellID = spellID
    rec.name    = name
    -- The combat log carries no icon, so it's resolved once and kept on the record —
    -- the same aura re-applies constantly in a fight.
    if icon then
        rec.icon = icon
    elseif not rec.icon then
        rec.icon = select(2, Data.SpellInfo(spellID or name))
    end

    -- Reaches further than the scan: the combat log names a spell whether or not the
    -- client would resolve that name, and whether or not the unit is readable.
    learnAura(entry, spellID, rec.icon)

    count = tonumber(count) or 0
    rec.count = count > 1 and count or 1

    local dur = tonumber(entry.duration)
    -- A duration typed on the whitelist entry always wins — it is the override
    -- for anything the tables get wrong or never had. Failing that, ask the
    -- duration engine what this spell lasts: it is reading the same event we
    -- are, so "just applied" is exactly the case it answers best.
    if not (dur and dur > 0) and Durations then
        dur = Durations.GetAppliedDuration(spellID, name, srcGUID, guid,
                                           unitKey == "enemyPlayer")
    end
    rec.duration = (dur and dur > 0) and dur or nil
    rec.applied  = GetTime()
    rec.expires  = rec.applied + (rec.duration or Infer.TTL)
    -- A number from either source earns the swipe and countdown; with neither,
    -- the icon rides untimed rather than counting down from an invention.
    rec.timed    = rec.duration and true or false

    markInferredDirty(guid)
end

local function wipeInferred()
    if Infer.guids == 0 then return end
    for guid in pairs(Infer.bags) do markInferredDirty(guid) end
    wipe(Infer.bags)
    Infer.guids = 0
end

-- Records outlive the plate that showed them (the unit walks away and comes
-- back), so nothing else prunes them.
local function sweepInferred(elapsed)
    if Infer.guids == 0 then return end
    Infer.since = Infer.since + elapsed
    if Infer.since < Infer.SWEEP then return end
    Infer.since = 0

    local now = GetTime()
    for guid, bag in pairs(Infer.bags) do
        local live, pruned = false, false
        for key, rec in pairs(bag) do
            if now >= rec.expires then bag[key] = nil; pruned = true else live = true end
        end
        if pruned then markInferredDirty(guid) end
        if not live then
            Infer.bags[guid] = nil
            Infer.guids = Infer.guids - 1
        end
    end
end

local function onCombatLogAura()
    local _, sub, _, srcGUID, _, _, _, destGUID, destName, _, _, spellID, spellName, _, auraType, amount =
        CombatLogGetCurrentEventInfo()

    -- A corpse keeps none of its buffs, and the same GUID can be resurrected
    -- into a plate that would otherwise inherit them.
    if sub == "UNIT_DIED" or sub == "PARTY_KILL" then
        forgetInferred(destGUID)
        return
    end

    -- One hash lookup rejects everything that isn't an aura event, which in a
    -- raid pull is the overwhelming majority of what arrives here.
    local action = AURA_SUBEVENTS[sub]
    if not (action and spellName) then return end

    -- Removal doesn't consult auraType, and mustn't: SPELL_AURA_BROKEN_SPELL carries
    -- the breaking spell in the middle, pushing its auraType two slots past where
    -- the others keep it, and reading the wrong slot would leave the icon up. The
    -- name is in the same place in all of them.
    if action == "drop" then
        forgetInferred(destGUID, spellName)
        return
    end

    local which = AURA_TYPE_ROW[auraType]
    if not which then return end

    -- Free catalogue entries: this handler has already decoded the event, and it
    -- reaches auras the plate scan can't read at all.
    local d = cfg()
    if d and d.auras and d.auras.enabled ~= false and d.auras.learn ~= false then
        -- The GUID is the only thing here that says which kind of unit this was;
        -- destName is the NPC's name, and irrelevant for a player, who is
        -- recorded as the category rather than by name.
        local isPlayer = unitKeyForGUID(destGUID) == "enemyPlayer"
        if Data.NoteLearnedAura(which, spellID, spellName, nil,
                                isPlayer, (not isPlayer) and destName or nil)
           and NP.onAuraLearned then
            NP.onAuraLearned()
        end
    end

    rememberInferred(destGUID, which, spellID, spellName, nil, amount, srcGUID)
end

-- A cast that landed, on a unit the client will name. The aura is ASSUMED to be
-- the spell itself on its caster — true of exactly the self buffs this exists
-- for (Battle Shout, Bloodrage) and false of anything aimed elsewhere, which is
-- why the whitelist gates it.
--
-- Kept alongside the combat log rather than replaced by it because it reaches
-- further: the log needs the caster in range, this only needs their plate.
local function onCastSucceeded(unit, spellID)
    if not (unit and spellID) then return end
    if not UnitCanAttack("player", unit) then return end
    local guid = UnitGUID(unit)
    if not guid then return end
    local name, icon = Data.SpellInfo(spellID)
    if not name then return end
    -- The aura is assumed to be the spell on its own caster, so the caster GUID
    -- is the unit's — which is what makes talent-scaled durations resolvable
    -- when the cast happens to be ours.
    rememberInferred(guid, "buffs", spellID, name, icon, nil, guid)
end

-- Sorted before drawing so the strip doesn't reshuffle every scan — pairs() has
-- no order, and an icon swapping places twice a second is worse than no icon.
-- Oldest first, so a new aura joins the end rather than shoving the others along.
-- Infer.scratch is the buffer that sort runs over, reused rather than rebuilt.
--
-- `wantBar` is the special buff frame being filled, or nil for the row above the
-- health bar. The record itself doesn't carry one — the assignment lives on the
-- whitelist entry and can be changed while the record is still riding — so it's
-- resolved back through the lookup here. An entry that has since been removed
-- from the whitelist resolves to nothing and is dropped, which is right: the
-- record only exists because it was tracked.
local function collectInferred(f, which, seen, now, lookup, wantBar)
    local out = Infer.scratch
    wipe(out)
    local bag = f.guid and Infer.bags[f.guid]
    if not bag then return out end

    for key, rec in pairs(bag) do
        if now >= rec.expires then
            bag[key] = nil
        elseif rec.which == which and not seen[key] then
            local entry = (rec.spellID and lookup.byID[rec.spellID]) or lookup.byName[key]
            if entry and lookup.barFor[entry] == wantBar then
                out[#out + 1] = rec
            end
        end
    end
    table.sort(out, function(a, b) return a.applied < b.applied end)
    return out
end

-- ── Preview ──────────────────────────────────────────────────────────────────
-- Switched on by the settings UI while an aura tab is open, drawn on every plate
-- on screen. Sizing, spacing and nudges can't be judged from their numbers, and
-- without this you could only judge them by whitelisting something and finding a
-- mob wearing it — no help when the whitelist is empty, i.e. where everyone
-- starts.
--
-- Both rows at once, since they stack and seeing them together is the only way
-- to judge whether the Nudge Y values keep them clear. One unit type, because
-- that's the tab you're looking at.
local auraPreviewUnit = nil

-- Stand-in art for an empty whitelist. Two sets so a debuff row previews as
-- something that looks like a debuff.
local PREVIEW_ART = {
    buffs = {
        "Interface\\Icons\\Spell_Holy_PowerWordShield",
        "Interface\\Icons\\Spell_Holy_Renew",
        "Interface\\Icons\\Ability_Warrior_BattleShout",
        "Interface\\Icons\\Spell_Nature_Regeneration",
        "Interface\\Icons\\Spell_Magic_MageArmor",
    },
    debuffs = {
        "Interface\\Icons\\Spell_Shadow_ShadowWordPain",
        "Interface\\Icons\\Spell_Fire_Immolation",
        "Interface\\Icons\\Ability_Gouge",
        "Interface\\Icons\\Spell_Nature_Corrosivebreath",
        "Interface\\Icons\\Spell_Frost_FrostShock",
    },
}

-- Resolved off the whitelist once per refresh rather than per plate: it is the
-- same answer for every plate on screen, and resolving a spell ID to its icon
-- is a client lookup per entry.
local previewArtCache = {}

local function previewArt(unitKey, which)
    local byUnit = previewArtCache[unitKey]
    if not byUnit then
        byUnit = {}
        previewArtCache[unitKey] = byUnit
    end
    if byUnit[which] then return byUnit[which] end

    -- Filtered through the match maps rather than off the sorted list alone: an
    -- entry under a switched-off heading has already been dropped from those, and
    -- a preview that advertised art the row would never draw would be telling you
    -- about a list you had just turned off.
    local lookup = Data.AuraLookup(unitKey, which)
    local out = {}
    for _, item in ipairs(Data.SortedAuras(unitKey, which)) do
        local entry = item.entry
        local tracked = entry.id and lookup.byID[entry.id] or lookup.byName[item.key]
        if entry.enabled ~= false and tracked then
            local _, icon = Data.AuraDisplay(entry)
            out[#out + 1] = icon or QUESTION_MARK
        end
    end
    -- The user's own spells when they have any, stock art when they don't —
    -- previewing the real icons is worth more than previewing a stranger's, and
    -- an empty list still has to show something.
    if #out == 0 then out = PREVIEW_ART[which] or PREVIEW_ART.debuffs end

    byUnit[which] = out
    return out
end

-- Deliberately uneven, so the swipes don't sweep as one block.
local PREVIEW_DURATIONS = { 20, 30, 45, 12 }

-- Filled to the icon cap rather than to some smaller sample: the width of a
-- FULL row is the thing the numbers don't tell you, and it is what decides
-- whether the strip overhangs the plate.
local function drawAuraPreview(f, row, unitKey, which, st, now)
    local art = previewArt(unitKey, which)
    for i = 1, st.max do
        local icon     = art[((i - 1) % #art) + 1]
        local duration = PREVIEW_DURATIONS[((i - 1) % #PREVIEW_DURATIONS) + 1]
        -- Looped off the clock and offset per icon, so the swipes and the
        -- countdowns keep moving out of step with each other for as long as the
        -- tab is open instead of freezing at zero a few seconds in.
        local left     = duration - ((now + i * 7) % duration)
        local count    = (i % 3 == 0) and (i + 1) or 1
        -- Every third icon stands in as a purgeable buff, so the Magic border can
        -- be seen and its color picked from the page it is set on. Without this it
        -- would be invisible exactly while you were choosing it: the preview owns
        -- the plates for as long as an aura tab is open, so nothing real is drawn
        -- to carry the mark.
        drawAuraIcon(row, i, st, icon, count, duration, now + left, now, i % 3 == 1)
    end
    finishAuraRow(f, row, st.max, st)
end

-- ── Per-pass scan scratch ────────────────────────────────────────────────────
-- Everything one sweep of one row needs to hold on to while it works, on ONE
-- file-scope local — like Boss and Special below, and for the same hard reason:
-- Lua 5.1 caps a chunk at 200 locals and this file is at that ceiling, so a
-- feature spending two of them on itself is a feature that stops the file
-- loading. Every field is reused between passes rather than rebuilt, since this
-- runs per plate per tick and a fresh table each time is garbage times forty.
--
-- `seen` is which whitelist names have already made it onto the row this pass, so
-- the inferred pass can't draw a second copy of something the unit really is
-- wearing.
--
-- The rest is group limits. A whitelist group set to "longest" or "shortest"
-- draws ONE icon for everything under it, and that can't be decided as the scan
-- walks the unit because the aura that wins may be the last one read. So where a
-- row has any limited group at all, the scan queues into `queue` instead of
-- drawing, and Scan.draw puts the survivors on the row.
--
-- Only where it has one. With no limits — every profile that never touches the
-- setting — the scan draws straight down the unit's aura list exactly as it
-- always has and none of the queueing runs.
local Scan = {
    seen  = {},
    -- The order a COMBINED row reads its two kinds in, and so the order they take
    -- places on it. Debuffs first deliberately: where the cap cuts the strip off,
    -- what should survive is the CC and the DoTs rather than whatever buff the
    -- unit happens to be carrying. Its own table rather than AURA_KINDS reversed,
    -- because "the order a combined row draws in" is a decision and reading it
    -- backwards out of another list would hide that.
    bothKinds = { "debuffs", "buffs" },
    -- Ordered records awaiting Scan.draw.
    queue = {},
    n     = 0,
    -- [groupID] = index into queue of the entry currently winning it. A winner is
    -- replaced IN PLACE, so the row keeps the position the group's first-seen
    -- member took and icons don't hop about as the leader changes.
    best  = {},
}

-- The queue only. `seen` is wiped by its own callers, which clear it once per
-- aura KIND rather than once per row — a special frame draws from both lists and
-- a name seen as a buff says nothing about the debuff pass.
function Scan.reset()
    Scan.n = 0
    wipe(Scan.best)
end

-- Remaining seconds, or nil for an aura with no usable countdown. Permanent auras
-- and anything the client wouldn't give a duration for are NOT zero: zero would
-- win "shortest" every time and lose "longest" every time, and both would be a
-- lie about an icon that simply has no clock on it. They stand only while nothing
-- timed is competing.
function Scan.remaining(duration, expires, now)
    if (tonumber(duration) or 0) <= 0 then return nil end
    expires = tonumber(expires) or 0
    if expires <= 0 then return nil end
    return expires - now
end

function Scan.wins(mode, remaining, bestRemaining)
    -- A timed aura always beats an untimed one, whichever end is being asked for.
    if bestRemaining == nil then return remaining ~= nil end
    if remaining == nil then return false end
    if mode == "shortest" then return remaining < bestRemaining end
    return remaining > bestRemaining
end

-- The limited group an inferred record's whitelist entry sits in, or nil.
-- Resolved from the record the same way collectInferred resolves the entry rather
-- than carried on it: the store outlives the whitelist it was filtered by, and a
-- group id kept on a record would be the id the entry had when it was applied.
function Scan.inferredGroup(rec, lookup)
    local entry = (rec.spellID and lookup.byID[rec.spellID])
        or (rec.name and lookup.byName[rec.name:lower()])
    return entry and lookup.groupFor[entry] or nil
end

-- `group` is the limited group this aura is in, or nil for one competing with
-- nothing — which queues unconditionally and is the common case even on a row
-- that has a limited group somewhere in it.
function Scan.push(group, mode, icon, count, duration, expires, magic, now)
    local remaining = Scan.remaining(duration, expires, now)

    local at = group and Scan.best[group]
    if at then
        local rec = Scan.queue[at]
        if not Scan.wins(mode, remaining, rec.remaining) then return end
        rec.icon, rec.count, rec.duration, rec.expires = icon, count, duration, expires
        rec.magic, rec.remaining = magic, remaining
        return
    end

    local n = Scan.n + 1
    Scan.n = n
    local rec = Scan.queue[n]
    if not rec then
        rec = {}
        Scan.queue[n] = rec
    end
    rec.icon, rec.count, rec.duration, rec.expires = icon, count, duration, expires
    rec.magic, rec.remaining = magic, remaining
    if group then Scan.best[group] = n end
end

-- Draws what survived, in the order it was queued, and returns how many went on.
function Scan.draw(row, st, now)
    local shown = 0
    for i = 1, Scan.n do
        if shown >= st.max then break end
        local rec = Scan.queue[i]
        shown = shown + 1
        drawAuraIcon(row, shown, st, rec.icon, rec.count, rec.duration, rec.expires,
                     now, rec.magic)
    end
    return shown
end

local function updateAuraRow(f, which)
    local row = f.auraRows and f.auraRows[which]
    if not row then return end

    local d = cfg()
    local a = d and d.auras
    -- The row's settings are per unit type as well as per kind — four
    -- independent blocks — so which one applies is decided by the plate.
    local uKey = f.kind and Data.AURA_UNIT_FOR_KIND[f.kind]
    local u    = uKey and a and a.units and a.units[uKey]
    local o    = u and u[which]
    if not (f.unit and a and a.enabled ~= false and o) then
        hideAuraRow(row)
        return
    end

    -- ── Combined ─────────────────────────────────────────────────────────────
    -- One strip carrying both kinds instead of two stacked rows. The DEBUFFS row
    -- hosts it and the buffs row is put away: the debuff row is the one that sits
    -- directly above the health bar, where a single strip belongs, while the buff
    -- row is only placed a row higher to clear the debuffs beneath it — a gap with
    -- nothing left to clear.
    --
    -- The host block governs everything about the LOOK: size, spacing, growth,
    -- position, cap, borders, countdown. What stays per kind is what is TRACKED —
    -- each keeps its own "Show these above the health bar" and "Only mine", so
    -- combining two rows never quietly starts drawing a kind that was switched
    -- off, and never widens an "only mine" the other half never agreed to.
    local combined = u.combine and true or false
    if combined and which ~= "debuffs" then
        hideAuraRow(row)
        return
    end

    -- A combined row draws while EITHER kind on it is switched on; on its own it
    -- is the one question it has always been.
    local live = o.enabled ~= false
    if combined then
        live = false
        for _, kind in ipairs(Scan.bothKinds) do
            local ko = u[kind]
            if ko and ko.enabled ~= false then live = true; break end
        end
    end
    if not live then
        hideAuraRow(row)
        return
    end

    -- A name-only plate has no bar for the row to sit above, and the setting says
    -- not to float one there. Ahead of the preview below as well as the scan: the
    -- preview is for judging a row against real plates, and a plate this row will
    -- never draw on is not one of them.
    if f.nameOnly and a.hideNameOnly ~= false then
        hideAuraRow(row)
        return
    end

    local st  = readAuraStyle(o, d.general)
    -- The Magic border stays the buffs half's, whichever block is hosting the row:
    -- it is set on the buffs page and it means "purgeable", which is a question
    -- about a buff. Lifted across exactly as a special frame lifts it, since a
    -- combined row has the same problem — it draws from both lists and the setting
    -- lives on one of them.
    if combined then
        local b = u.buffs
        if b and b.magicBorder then
            st.magicR, st.magicG, st.magicB = rgb(b.magicBorderColor, 0.25, 0.45, 1)
            st.magicSize = math.max(0, math.floor((tonumber(b.magicBorderSize) or 2) + 0.5))
        end
    end
    local now = GetTime()

    -- Ahead of the whitelist check below, not behind it: the preview is showing
    -- what the settings WOULD draw rather than what this unit happens to be
    -- wearing, and an empty whitelist is exactly when that is worth seeing.
    if auraPreviewUnit == uKey then
        drawAuraPreview(f, row, uKey, which, st, now)
        return
    end

    -- Nothing whitelisted means nothing to draw, and the scan below would walk every
    -- aura on the unit to discover that. Checked first, so with every list empty
    -- (the shipped state) this costs one table lookup per plate per tick. Nothing
    -- can have been inferred either — the store is fed through the same whitelist.
    --
    -- `main` rather than `count`: an entry ticked onto a special buff frame is
    -- drawn there INSTEAD, so a list every one of whose entries has been moved
    -- leaves this row with nothing to do.
    local anyMain = false
    for k = 1, (combined and #Scan.bothKinds or 1) do
        local kind = combined and Scan.bothKinds[k] or which
        if Data.AuraLookup(uKey, kind).main > 0 then anyMain = true; break end
    end
    if not anyMain then
        hideAuraRow(row)
        return
    end

    -- Queued rather than drawn where ANY kind on this row has a limited group, for
    -- the reason a special frame queues: the aura that wins can be the last one
    -- read. One queue spanning both halves, so a combined row fed by a limited buff
    -- group and a plain debuff list still comes out in one order.
    --
    -- Nil on all but the rows somebody has actually set a limit on, and that nil is
    -- what keeps the loop below the loop it has always been.
    local limited = Data.AuraLookup(uKey, which).limits
    if combined then
        limited = Data.AuraLookup(uKey, "debuffs").limits
            or Data.AuraLookup(uKey, "buffs").limits
    end
    if limited then Scan.reset() end

    local shown = 0
    for k = 1, (combined and #Scan.bothKinds or 1) do
        local kind   = combined and Scan.bothKinds[k] or which
        -- Tracking settings come from the KIND being read, look settings from the
        -- host block resolved above. On an uncombined row they are the same block.
        local ko     = combined and u[kind] or o
        local lookup = Data.AuraLookup(uKey, kind)
        local limits = lookup.limits
        -- The Magic mark is a buff's, whichever half of the row is being read: a
        -- debuff has a school too, and it is not what the setting was ticked about.
        local marks  = (kind == "buffs")

        if ko and ko.enabled ~= false and lookup.main > 0 and (limited or shown < st.max) then
            -- "Only mine" is a filter flag rather than a check on the caster
            -- afterwards: the game does the matching, and a scan that discards most
            -- of what it reads would still have paid to read it.
            local filter = AURA_FILTER[kind]
            if ko.onlyMine then filter = filter .. "|PLAYER" end

            wipe(Scan.seen)
            for i = 1, MAX_AURA_SCAN do
                local name, icon, count, duration, expires, spellID, magic = readAura(f.unit, i, filter)
                if not name then break end
                magic = magic and marks

                local key = name:lower()
                local hit = (spellID and lookup.byID[spellID]) or lookup.byName[key]
                if hit then
                    -- The one moment a by-name entry can be told what it matches:
                    -- the name that found it and the ID and art that came with it
                    -- are all in hand right here, and nowhere else. Done for an
                    -- entry bound to a special frame too — it is the same entry,
                    -- and the frame's own pass has no better claim on teaching it.
                    learnAura(hit, spellID, icon)
                    if lookup.barFor[hit] == nil then
                        -- Marked seen only where it was drawn, so the inferred pass
                        -- for the frame it went to can still fill it in over there.
                        Scan.seen[key] = true
                        if limited then
                            -- No early break: the aura that wins a limited group
                            -- can be the last one on the unit, so the whole list
                            -- has to be read.
                            local group = limits and lookup.groupFor[hit]
                            Scan.push(group, group and limits[group], icon, count,
                                      duration, expires, magic, now)
                        else
                            shown = shown + 1
                            drawAuraIcon(row, shown, st, icon, count, duration, expires, now, magic)
                            if shown >= st.max then break end
                        end
                    end
                end
            end

            -- Then whatever the unit wouldn't own up to, filled in from the events.
            -- Strictly second: a real aura carries the true duration and stack count
            -- and an inferred one carries neither, so the real one wins.
            --
            -- Skipped entirely under "only ones I applied" — the events say who cast
            -- what, but the store doesn't keep it, and quietly showing someone else's
            -- aura under a filter that promises otherwise is worse than showing none.
            if (limited or shown < st.max) and u.fromEvents and not ko.onlyMine then
                for _, rec in ipairs(collectInferred(f, kind, Scan.seen, now, lookup, nil)) do
                    local duration = rec.timed and rec.duration or 0
                    local expires  = rec.timed and rec.expires  or 0
                    -- The combat log carries no dispel school, so this is the
                    -- duration library's table answering on its own. That is the
                    -- whole reason the fallback exists: an enemy player's buffs ALL
                    -- arrive down this path, so without it the Magic border would
                    -- never light up on the plates it is most use on.
                    local magic = marks and Data.IsMagicAura(rec.spellID)
                    if limited then
                        local group = limits and Scan.inferredGroup(rec, lookup)
                        Scan.push(group, group and limits[group], rec.icon, rec.count,
                                  duration, expires, magic, now)
                    else
                        shown = shown + 1
                        drawAuraIcon(row, shown, st, rec.icon, rec.count, duration, expires, now, magic)
                        if shown >= st.max then break end
                    end
                end
            end
        end
    end

    if limited then shown = Scan.draw(row, st, now) end

    finishAuraRow(f, row, shown, st)
end

-- ── Special buff frames ──────────────────────────────────────────────────────
-- The same icons, drawn somewhere else. A frame takes whichever entries of the
-- unit type's two whitelists have been ticked onto it, from both at once — an
-- aura that earned its own frame is one you stopped caring which list it came
-- off — and the rows above the health bar skip exactly those.
--
-- Built per plate on demand and never destroyed: the set of frames changes only
-- when the settings do, and a handful of empty rows costs a hidden frame each.
--
-- ONE file-scope local for the whole feature, like Boss and Icons above it: this
-- chunk is close enough to Lua 5.1's cap of 200 locals that a feature spending
-- six of them on itself is a feature that stops the file loading.
local Special = {
    -- Which sweep of Special.updateRows a row last drew on. See the sweep itself
    -- for why it's a stamp rather than a set of what drew.
    pass = 0,
}

-- Keyed by frame id alone, so the two unit types' frames of the same id share
-- one row on a recycled plate. Deliberate: a plate holds one unit type at a
-- time, and every draw re-anchors, re-sizes and re-fills the row from scratch,
-- so there is nothing of the previous occupant's frame left in it.
function Special.row(f, id)
    local row = f.specialRows[id]
    if row then return row end

    row = createAuraRow(f)
    f.specialRows[id] = row
    f.iconRows[#f.iconRows + 1] = row
    -- Frame levels are absolute and this row missed the pass that set them, so
    -- the plate re-derives the lot — which now includes this one.
    setPlateLevel(f, f:GetFrameLevel() or 0)
    return row
end

-- Preview art for a frame, off both whitelists at once rather than one. A frame
-- needs the preview more than the rows above the bar do: it is placed against a
-- plate's outline, and until something is drawn on it there is nothing to place.
--
-- Cached beside the two kinds, keyed by frame id: the ids are numbers and the
-- kinds are strings, so neither can collide with the other.
function Special.previewArt(unitKey, bar)
    local byUnit = previewArtCache[unitKey]
    if not byUnit then
        byUnit = {}
        previewArtCache[unitKey] = byUnit
    end
    if byUnit[bar.id] then return byUnit[bar.id] end

    local out = {}
    for _, which in ipairs(AURA_KINDS) do
        for _, item in ipairs(Data.SortedAuras(unitKey, which)) do
            if item.entry.enabled ~= false and item.entry.bar == bar.id then
                local _, icon = Data.AuraDisplay(item.entry)
                out[#out + 1] = icon or QUESTION_MARK
            end
        end
    end
    if #out == 0 then out = PREVIEW_ART.buffs end

    byUnit[bar.id] = out
    return out
end

function Special.drawPreview(f, row, unitKey, bar, st, now)
    local art = Special.previewArt(unitKey, bar)
    for i = 1, st.max do
        local icon     = art[((i - 1) % #art) + 1]
        local duration = PREVIEW_DURATIONS[((i - 1) % #PREVIEW_DURATIONS) + 1]
        local left     = duration - ((now + i * 5) % duration)
        -- Same stand-in as the rows above the bar: a frame takes the unit type's
        -- Magic border too, so it has to be able to show it.
        drawAuraIcon(row, i, st, icon, (i % 3 == 0) and (i + 1) or 1,
            duration, now + left, now, i % 3 == 1)
    end
    finishAuraRow(f, row, st.max, st)
end

function Special.updateRow(f, bar, uKey, u, d, now)
    local row = Special.row(f, bar.id)

    local st = readAuraStyle(bar, d.general, Data.SpecialAnchor(bar.anchor), true)
    -- A frame has no Magic border setting of its own — it draws from both
    -- whitelists, and the setting is about buffs. So it follows the unit type's
    -- BUFFS row, which is the page it was set on, and only the buffs half of this
    -- frame's contents can ever be marked by it.
    local buffs = u and u.buffs
    if buffs and buffs.magicBorder then
        st.magicR, st.magicG, st.magicB = rgb(buffs.magicBorderColor, 0.25, 0.45, 1)
        st.magicSize = math.max(0, math.floor((tonumber(buffs.magicBorderSize) or 2) + 0.5))
    end

    if auraPreviewUnit == uKey then
        Special.drawPreview(f, row, uKey, bar, st, now)
        return row
    end

    -- Queued rather than drawn where either whitelist has a limited group, for
    -- the reason updateAuraRow queues: the winner can be the last aura read. The
    -- queue spans both kinds, so a frame fed by a limited buff group and an
    -- unlimited debuff list still comes out in one order.
    local limited = Data.AuraLookup(uKey, "buffs").limits
        or Data.AuraLookup(uKey, "debuffs").limits
    if limited then Scan.reset() end

    local shown = 0
    for _, which in ipairs(AURA_KINDS) do
        local lookup = Data.AuraLookup(uKey, which)
        local limits = lookup.limits
        -- The Magic mark is a buff's, whichever list this half of the frame is
        -- reading. A debuff has a school too, and it is not what the setting on
        -- the buffs page was ticked about.
        local marks  = (which == "buffs")
        -- Nothing of this kind bound to this frame is the common case for at
        -- least one of the two, and it costs one lookup to skip a forty-slot scan.
        if (lookup.bars[bar.id] or 0) > 0 and (limited or shown < st.max) then
            local filter = AURA_FILTER[which]
            if bar.onlyMine then filter = filter .. "|PLAYER" end

            wipe(Scan.seen)
            for i = 1, MAX_AURA_SCAN do
                local name, icon, count, duration, expires, spellID, magic = readAura(f.unit, i, filter)
                if not name then break end
                magic = magic and marks

                local key = name:lower()
                local hit = (spellID and lookup.byID[spellID]) or lookup.byName[key]
                if hit and lookup.barFor[hit] == bar.id then
                    Scan.seen[key] = true
                    learnAura(hit, spellID, icon)
                    if limited then
                        local group = limits and lookup.groupFor[hit]
                        Scan.push(group, group and limits[group], icon, count,
                                  duration, expires, magic, now)
                    else
                        shown = shown + 1
                        drawAuraIcon(row, shown, st, icon, count, duration, expires, now, magic)
                        if shown >= st.max then break end
                    end
                end
            end

            -- Inferred auras land on the frame their entry was moved to, under
            -- the same two conditions the row above the bar applies them: the
            -- unit type has to be working them out at all, and "only mine" turns
            -- them off because the store doesn't keep who cast what.
            --
            -- Everything else about a frame is read off the FRAME, never off the
            -- row the entry came from. Whether events are consulted is the one
            -- exception, and it isn't a preference — it's whether this unit type
            -- has anything worked out from events to offer.
            if (limited or shown < st.max) and u.fromEvents and not bar.onlyMine then
                for _, rec in ipairs(collectInferred(f, which, Scan.seen, now, lookup, bar.id)) do
                    local duration = rec.timed and rec.duration or 0
                    local expires  = rec.timed and rec.expires  or 0
                    local magic    = marks and Data.IsMagicAura(rec.spellID)
                    if limited then
                        local group = limits and Scan.inferredGroup(rec, lookup)
                        Scan.push(group, group and limits[group], rec.icon, rec.count,
                                  duration, expires, magic, now)
                    else
                        shown = shown + 1
                        drawAuraIcon(row, shown, st, rec.icon, rec.count, duration, expires, now, magic)
                        if shown >= st.max then break end
                    end
                end
            end
        end
    end

    if limited then shown = Scan.draw(row, st, now) end

    finishAuraRow(f, row, shown, st)
    return row
end

function Special.updateRows(f)
    local rows = f.specialRows
    if not rows then return end

    local d = cfg()
    local a = d and d.auras
    local uKey = f.kind and Data.AURA_UNIT_FOR_KIND[f.kind]
    local u    = uKey and a and a.units and a.units[uKey]
    -- The side frames go with the rows above the bar on a name-only plate: they
    -- hang off that same hidden bar, and half of the strips staying up would be a
    -- stranger sight than all of them.
    local live = (f.unit and a and a.enabled ~= false and u
                  and not (f.nameOnly and a.hideNameOnly ~= false)) and true or false

    local now = live and GetTime() or 0
    -- Stamped rather than collected into a set of what drew: this runs per plate
    -- per tick, and a table built to be thrown away every time is the kind of
    -- garbage a raid pull multiplies by forty.
    Special.pass = Special.pass + 1
    if live then
        for _, bar in ipairs(Data.SpecialBars(uKey)) do
            if bar.enabled ~= false then
                Special.updateRow(f, bar, uKey, u, d, now).pass = Special.pass
            end
        end
    end

    -- Everything that didn't draw is put away: switched off, deleted, or built
    -- for the unit type this plate no longer holds. Plates are recycled, so the
    -- frames it filled for a player are still on it when an NPC takes it over.
    for _, row in pairs(rows) do
        if row.pass ~= Special.pass and (row.shown or 0) > 0 then hideAuraRow(row) end
    end
end

local function updateAuras(f)
    if not f.auraRows then return end
    f.auraDirty = nil
    for _, which in ipairs(AURA_KINDS) do updateAuraRow(f, which) end
    Special.updateRows(f)
end

-- Ticks the timer text on whatever is showing, without re-scanning. An expired
-- aura marks the plate for a rescan: UNIT_AURA normally covers that, but a unit
-- whose auras expire while the event is missed (out of range, or a plate that
-- appeared mid-fight) would wear a dead icon. Split out so the boss mod row gets
-- the same countdown free. Returns whether anything ran out, since which flag
-- that sets depends on the row's feed — a boss timer ending must not send the
-- aura scan round again.
local function tickRowTimers(row, now)
    local dead = false
    for i = 1, row.shown or 0 do
        local b = row.icons[i]
        local expires = b and b.expires
        if expires then
            local left = expires - now
            if left <= 0 then
                dead = true
            elseif b.timerOn then
                b.timer:SetText(auraTimeText(left))
            end
        end
    end
    return dead
end

local function advanceAuraTimers(f)
    if not f.auraRows then return end
    local now = GetTime()
    for _, row in pairs(f.auraRows) do
        if tickRowTimers(row, now) then f.auraDirty = true end
    end
    -- Special frames are fed by the same scan as the rows above the bar, so an
    -- icon running out on one means the same thing: rescan the plate.
    if f.specialRows then
        for _, row in pairs(f.specialRows) do
            if tickRowTimers(row, now) then f.auraDirty = true end
        end
    end
    if f.bossRow and tickRowTimers(f.bossRow, now) then f.bossDirty = true end
end

-- ── Boss mod timers ──────────────────────────────────────────────────────────
-- Nothing here is a boss mod. DBM and BigWigs work out what the fight is doing;
-- all this does is take the bars they announce and, where they name the unit a
-- bar is about, draw it as an icon on that unit's plate. Neither installed means
-- one `if` on login and nothing afterwards.
--
-- Both are supported because either can be the one running: DBM through its
-- timer callbacks, BigWigs through the nameplate-bar messages it fires for
-- exactly this purpose.

-- Everything below hangs off one table rather than a local apiece: Lua 5.1 caps
-- a chunk at 200 locals and this file sits close enough to that ceiling that one
-- feature's worth is the difference between loading and not.
local Boss = {
    -- [guid] = { [key] = record }, a record being what one bar needs to be drawn.
    bars     = {},
    -- [key] = guid. DBM's stop callback names the bar and nothing else, so
    -- without this there'd be no way back to the plate holding it.
    owner    = {},
    guids    = 0,

    -- Hooked once and left hooked. Unregistering would be tidier, but DBM's and
    -- BigWigs' unregister APIs have both moved between versions, and a handler that
    -- returns immediately on a switched-off setting costs nothing measurable.
    hooked   = { dbm = false, bigwigs = false },
    -- BigWigs registers messages against a table, AceEvent-style.
    listener = {},

    -- Soonest first: on a plate wearing two of these, the one about to land is
    -- what the first slot is worth spending on.
    scratch  = {},

    -- Switched on by the settings UI while the Boss mods tab is open. On every
    -- plate, not one unit type's: a boss mod timer belongs to whatever the encounter
    -- says it does.
    preview  = false,

    -- A bar whose stop never arrived — the mob died out of range, the boss mod
    -- was reloaded mid-pull — would otherwise sit at zero forever.
    SWEEP      = 2,
    sinceSweep = 0,
}

-- Namespaced per boss mod: the two number their bars independently and there is
-- no reason their ids can't collide.
local function dbmKey(id)  return "dbm\0" .. tostring(id)  end
local function bwKey(text) return "bw\0"  .. tostring(text) end

function Boss.dirty(guid)
    local f = guid and byGUID[guid]
    if f then f.bossDirty = true end
end

function Boss.forget(guid)
    local bag = guid and Boss.bars[guid]
    if not bag then return end
    for key in pairs(bag) do Boss.owner[key] = nil end
    Boss.bars[guid] = nil
    Boss.guids = Boss.guids - 1
    Boss.dirty(guid)
end

function Boss.drop(key)
    local guid = Boss.owner[key]
    if not guid then return end
    Boss.owner[key] = nil

    local bag = Boss.bars[guid]
    if not (bag and bag[key]) then return end
    bag[key] = nil
    Boss.dirty(guid)

    if next(bag) == nil then
        Boss.bars[guid] = nil
        Boss.guids = Boss.guids - 1
    end
end

-- Everything a boss mod must have told us for a bar to be drawable. A bar with
-- no GUID is about the encounter rather than a mob, so there's no plate for it.
function Boss.start(guid, key, icon, duration)
    duration = tonumber(duration) or 0
    if not (type(guid) == "string" and guid ~= "" and duration > 0) then return end

    local bag = Boss.bars[guid]
    if not bag then
        bag = {}
        Boss.bars[guid] = bag
        Boss.guids = Boss.guids + 1
    end

    -- Rebound rather than replaced, so a bar that restarts keeps its place in
    -- the row instead of the strip reshuffling under it.
    local rec = bag[key]
    if not rec then
        rec = {}
        bag[key] = rec
    end
    rec.icon     = icon
    rec.duration = duration
    rec.expires  = GetTime() + duration

    Boss.owner[key] = guid
    Boss.dirty(guid)
end

function Boss.wipe()
    if Boss.guids == 0 then return end
    for guid in pairs(Boss.bars) do Boss.dirty(guid) end
    wipe(Boss.bars)
    wipe(Boss.owner)
    Boss.guids = 0
end

-- Cheap when the store is empty, which is every moment outside a raid.
function Boss.sweep(elapsed)
    if Boss.guids == 0 then return end
    Boss.sinceSweep = Boss.sinceSweep + elapsed
    if Boss.sinceSweep < Boss.SWEEP then return end
    Boss.sinceSweep = 0

    local now = GetTime()
    for guid, bag in pairs(Boss.bars) do
        local live, pruned = false, false
        for key, rec in pairs(bag) do
            if now >= rec.expires then
                bag[key] = nil
                Boss.owner[key] = nil
                pruned = true
            else
                live = true
            end
        end
        if pruned then Boss.dirty(guid) end
        if not live then
            Boss.bars[guid] = nil
            Boss.guids = Boss.guids - 1
        end
    end
end

-- Read per callback rather than cached: these fire a handful of times a pull,
-- and a stale answer would mean a switch that only takes effect next reload.
function Boss.on(which)
    local d = cfg()
    local o = d and d.bossMods
    if not (isEnabled() and o and o.enabled ~= false) then return false end
    return o[which] ~= false
end

function Boss.hookDBM()
    if Boss.hooked.dbm then return end
    local dbm = _G.DBM
    if not (dbm and dbm.RegisterCallback) then return end
    Boss.hooked.dbm = true

    -- The GUID is the last argument and only newer DBM builds send it. Without one
    -- the bar isn't about a unit, and Boss.start drops it.
    local ok = pcall(dbm.RegisterCallback, dbm, "DBM_TimerStart",
        function(_, id, _, timer, icon, _, _, _, _, _, _, _, guid)
            if not Boss.on("dbm") then return end
            Boss.start(guid, dbmKey(id), icon, timer)
        end)
    if not ok then
        Boss.hooked.dbm = false
        return
    end

    pcall(dbm.RegisterCallback, dbm, "DBM_TimerStop", function(_, id)
        Boss.drop(dbmKey(id))
    end)

    -- Bars get extended mid-fight (a cast pushed back, a phase change). Without
    -- this the icon would keep counting down to a time that has moved.
    pcall(dbm.RegisterCallback, dbm, "DBM_TimerUpdate", function(_, id, elapsed, total)
        local key  = dbmKey(id)
        local guid = Boss.owner[key]
        local rec  = guid and Boss.bars[guid] and Boss.bars[guid][key]
        if not rec then return end
        total   = tonumber(total)   or rec.duration
        elapsed = tonumber(elapsed) or 0
        rec.duration = total
        rec.expires  = GetTime() + math.max(0, total - elapsed)
        Boss.dirty(guid)
    end)
end

function Boss.hookBigWigs()
    if Boss.hooked.bigwigs then return end
    local loader = _G.BigWigsLoader
    if not (loader and loader.RegisterMessage) then return end
    Boss.hooked.bigwigs = true

    -- The nameplate messages specifically, not BigWigs_StartBar: an ordinary bar
    -- carries no GUID. A build without the nameplate feature never fires these.
    local ok = pcall(loader.RegisterMessage, Boss.listener, "BigWigs_StartNameplateBar",
        function(_, _, _, text, time, icon, guid)
            if not Boss.on("bigwigs") then return end
            Boss.start(guid, bwKey(text), icon, time)
        end)
    if not ok then
        Boss.hooked.bigwigs = false
        return
    end

    pcall(loader.RegisterMessage, Boss.listener, "BigWigs_StopNameplateBar",
        function(_, _, text)
            Boss.drop(bwKey(text))
        end)

    -- The whole unit at once, which is what BigWigs sends when a mob dies.
    pcall(loader.RegisterMessage, Boss.listener, "BigWigs_StopNameplateBars",
        function(_, _, guid)
            Boss.forget(guid)
        end)
end

-- Boss.on already answers "and is the whole feature on", so there is nothing to
-- check ahead of these.
function Boss.sync()
    if Boss.on("dbm")     then Boss.hookDBM()     end
    if Boss.on("bigwigs") then Boss.hookBigWigs() end
end

-- Stand-in art for the preview.
Boss.PREVIEW_ART = {
    "Interface\\Icons\\Ability_Warrior_ShieldWall",
    "Interface\\Icons\\Spell_Shadow_AntiMagicShell",
    "Interface\\Icons\\Spell_Fire_SelfDestruct",
    "Interface\\Icons\\Ability_Creature_Cursed_02",
}

-- Deliberately uneven, so the swipes don't sweep as one block.
Boss.PREVIEW_DURATIONS = { 18, 27, 11, 40 }

function Boss.drawPreview(f, row, st, now)
    for i = 1, st.max do
        local icon     = Boss.PREVIEW_ART[((i - 1) % #Boss.PREVIEW_ART) + 1]
        local duration = Boss.PREVIEW_DURATIONS[((i - 1) % #Boss.PREVIEW_DURATIONS) + 1]
        -- Looped off the clock and offset per icon, so countdowns keep moving out of
        -- step rather than freezing at zero. An icon reaching zero marks the plate,
        -- bringing the row back here with fresh offsets.
        local left     = duration - ((now + i * 5) % duration)
        drawAuraIcon(row, i, st, icon, nil, duration, now + left, now)
    end
    finishAuraRow(f, row, st.max, st)
end

function Boss.updateRow(f)
    local row = f.bossRow
    if not row then return end
    f.bossDirty = nil

    local d = cfg()
    local o = d and d.bossMods
    if not (f.unit and o and o.enabled ~= false) then
        hideAuraRow(row)
        return
    end

    local st  = readAuraStyle(o, d.general, "TOPLEFT")
    local now = GetTime()

    -- Ahead of the store, like the aura preview sits ahead of the whitelist: it
    -- shows what the settings WOULD draw, and "no timer running" is exactly when
    -- that's worth seeing.
    if Boss.preview then
        Boss.drawPreview(f, row, st, now)
        return
    end

    local bag = f.guid and Boss.bars[f.guid]
    if not bag then
        hideAuraRow(row)
        return
    end

    local list = Boss.scratch
    wipe(list)
    for _, rec in pairs(bag) do
        if rec.expires > now then list[#list + 1] = rec end
    end
    table.sort(list, function(a, b) return a.expires < b.expires end)

    local shown = 0
    for _, rec in ipairs(list) do
        shown = shown + 1
        drawAuraIcon(row, shown, st, rec.icon, nil, rec.duration, rec.expires, now)
        if shown >= st.max then break end
    end
    finishAuraRow(f, row, shown, st)
end

-- ── Quest objectives ─────────────────────────────────────────────────────────
-- No unit API says "this mob counts towards a quest", so it comes off the unit
-- tooltip: a line carrying an "x/y" counter means this unit feeds an objective.
--
-- WHICH icon needs the objective's kind, and the tooltip only has the player's
-- language. So C_QuestLog classifies it — its objective text is the same string
-- the tooltip prints minus the progress tail, and stripping that off both makes
-- them comparable.
local QUEST_ICON = {
    monster = "Interface\\Icons\\INV_Sword_04",       -- kill it
    item    = "Interface\\Icons\\INV_Misc_Bag_08",    -- it drops something
}

local questTypes = {}          -- [stripped objective text] = "monster" | "item" | …
local questTypesStale = true

-- Text off a protected API can come back as a secret value that survives being
-- stored then throws the moment anything matches against it. Everything read
-- from the tooltip and quest log goes through here.
local function safeText(v)
    if issecretvalue and issecretvalue(v) then return nil end
    return type(v) == "string" and v or nil
end

local function objectiveKey(text)
    if not text or text == "" then return nil end
    local key = text:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", "")
    key = key:gsub("^%s+", ""):gsub("%s+$", "")
    return key ~= "" and key:lower() or nil
end

local function rebuildQuestTypes()
    questTypesStale = false
    wipe(questTypes)
    local log = C_QuestLog
    if not (log and log.GetNumQuestLogEntries and log.GetInfo and log.GetQuestObjectives) then
        return
    end
    for i = 1, (log.GetNumQuestLogEntries() or 0) do
        local info = log.GetInfo(i)
        if info and not info.isHeader and info.questID then
            local ok, objectives = pcall(log.GetQuestObjectives, info.questID)
            if ok and objectives then
                for _, obj in ipairs(objectives) do
                    local key = objectiveKey(safeText(obj.text))
                    if key then questTypes[key] = obj.type or "monster" end
                end
            end
        end
    end
end

-- Owned by this module rather than borrowed: driving the shared GameTooltip
-- would fight whatever is actually under the cursor.
local scanTip

-- Returns a kind, or false for "checked, not part of anything". Never nil, so
-- callers can cache it and still tell it from "not looked at yet".
local function scanQuestKind(unit)
    if not unit or not UnitExists(unit) or UnitIsPlayer(unit) then return false end

    if not scanTip then
        scanTip = CreateFrame("GameTooltip", "DrievNameplatesScanTip", nil, "GameTooltipTemplate")
    end
    scanTip:SetOwner(UIParent, "ANCHOR_NONE")
    scanTip:ClearLines()
    scanTip:SetUnit(unit)

    if questTypesStale then rebuildQuestTypes() end

    local name = safeText(UnitName(unit))
    name = name and name:lower() or nil

    local found = false
    -- From 2: line 1 is the unit's name, which can't be an objective and could
    -- match one by coincidence.
    for i = 2, scanTip:NumLines() do
        local line = _G["DrievNameplatesScanTipTextLeft" .. i]
        local text = line and safeText(line:GetText())
        if text and text:find("%d+%s*/%s*%d+") then
            local key = objectiveKey(text)
            local kind = key and questTypes[key]
            if not kind then
                -- Not in the log under that wording (a locale phrasing the tooltip differently).
                -- A line naming the mob itself is something to kill; anything else it drops.
                kind = (name and text:lower():find(name, 1, true)) and "monster" or "item"
            end
            -- A kill objective wins outright: it's the reason to attack the
            -- thing, where a drop is a side effect of having done so.
            if kind == "monster" then return "monster" end
            found = kind
        end
    end
    return found
end

-- Re-checked on a timer, not once on attach: a plate can appear before the
-- client has its tooltip data, and accepting a quest mid-pull has to light up
-- mobs already on screen.
local QUEST_RESCAN = 2

function Icons.updateQuest(f, force)
    local opt = iconOpts(cfg(), "quest")
    if f.nameOnly or not (opt and opt.enabled ~= false and f.unit) then
        f.questIcon:Hide()
        return
    end

    -- Ahead of the scan and its timestamp: the preview says nothing about this unit,
    -- so it must not leave a "checked just now" behind. Alternated per plate so both
    -- arts are on screen together.
    if Icons.preview then
        f.questIcon:SetTexture((Icons.seed(f) % 2 == 0) and QUEST_ICON.item or QUEST_ICON.monster)
        f.questIcon:Show()
        return
    end

    local now = GetTime()
    if force or not f.questCheckedAt or (now - f.questCheckedAt) >= QUEST_RESCAN then
        f.questCheckedAt = now
        f.questKind = scanQuestKind(f.unit)
    end

    local path = f.questKind and (QUEST_ICON[f.questKind] or QUEST_ICON.monster)
    if not path then
        f.questIcon:Hide()
        return
    end
    f.questIcon:SetTexture(path)
    f.questIcon:Show()
end

-- ── Mouseover highlight ──────────────────────────────────────────────────────
-- Keyed off the "mouseover" unit token, NOT a cursor-in-rect test: our frame is
-- parented to Blizzard's plate base, a restricted frame, where every
-- position-measurement API is blocked — IsMouseOver() throws "Can't measure
-- restricted regions" every frame it's polled.
--
-- The token also goes live when you point at the unit's 3D model, which is a
-- fair trade. Run every frame rather than the slow tick (a highlight trailing
-- 100ms reads as broken), so it does nothing unless the shown state changes.
-- `hasMouseover` is resolved once by the caller.
local function updateHover(f, hasMouseover)
    local hovered = (hasMouseover and f.unit and UnitIsUnit(f.unit, "mouseover")) and true or false
    if hovered == f.hovered then return end
    f.hovered = hovered
    f.hover:SetShown(hovered)
end

-- ── Target indicator ─────────────────────────────────────────────────────────
-- Anchor point, and which way this piece's x/y push it from the bar. The corner
-- order matches the order presets list their texture coords in.
local INDICATOR_CORNERS = {
    { "TOPLEFT",     -1,  1 },
    { "BOTTOMLEFT",  -1, -1 },
    { "BOTTOMRIGHT",  1, -1 },
    { "TOPRIGHT",     1,  1 },
}

-- Both sides push y the same way: these pieces are mirrored horizontally, not
-- diagonally, so a positive y raises both rather than splitting them apart.
local INDICATOR_SIDES = {
    { "LEFT",  -1, 1 },
    { "RIGHT",  1, 1 },
}

-- Below this the bar is a sliver: there's nothing to decorate, and the scale
-- maths would be asking for sub-pixel textures.
local INDICATOR_MIN_BAR = 4

local function hideIndicator(f)
    if not f.indCorners then return end
    for i = 1, 4 do f.indCorners[i]:Hide() end
    for i = 1, 2 do f.indSides[i]:Hide() end
end

-- Lay one piece out: art, crop, blend, size and position, all scaled together.
local function applyIndicatorPiece(tex, preset, coords, anchor, scale, r, g, b)
    tex:SetTexture(preset.path)
    tex:SetTexCoord(unpack(coords))
    tex:SetBlendMode(preset.blend or "BLEND")
    tex:SetDesaturated(preset.desaturated and true or false)
    tex:SetAlpha(preset.alpha or 1)
    tex:SetVertexColor(r, g, b)
    tex:SetSize(preset.width  * scale * (preset.wscale or 1),
                preset.height * scale * (preset.hscale or 1))

    local point, xDir, yDir = anchor[1], anchor[2], anchor[3]
    tex:ClearAllPoints()
    tex:SetPoint(point, tex:GetParent(), point,
        xDir * (preset.x or 0) * scale,
        yDir * (preset.y or 0) * scale)
end

local function updateIndicator(f, isTarget)
    local d = cfg()
    local t = (d and d.target) or {}
    local preset = Data.TARGET_INDICATORS[t.indicator or "None"]
    local barH = f:GetHeight() or 0

    if not preset or not isTarget or not t.enabled or barH < INDICATOR_MIN_BAR then
        hideIndicator(f)
        return
    end

    local color = (t.indicatorColorEnabled and t.indicatorColor)
        or Data.INDICATOR_COLORS[preset.color or "white"]
        or Data.INDICATOR_COLORS.white
    local cr, cg, cb = rgb(color, 1, 1, 1)

    local corners = (#preset.coords == 4)

    -- Re-anchoring art on every 10Hz tick is what makes an indicator shimmer, so the
    -- layout is only redone when the look changed. Bar height counts: it drives the
    -- scale. Showing is deliberately OUTSIDE the check — the pieces keep their
    -- layout while hidden, so a target dropped and re-picked mustn't wait on a cache
    -- that already matches.
    local st = f.indState
    if not st then
        st = {}
        f.indState = st
    end
    if st.style ~= t.indicator or st.height ~= barH
        or st.r ~= cr or st.g ~= cg or st.b ~= cb then
        st.style, st.height = t.indicator, barH
        st.r, st.g, st.b = cr, cg, cb

        -- autoScale measures the art against the bar so it keeps its proportions at any
        -- plate size; a fixed `scale` pins it; otherwise the art is treated as drawn for
        -- a 10px bar.
        local scale = (not preset.autoScale and preset.scale)
            or (barH / (preset.autoScale and preset.height or 10))

        local pieces  = corners and f.indCorners or f.indSides
        local anchors = corners and INDICATOR_CORNERS or INDICATOR_SIDES
        for i = 1, #anchors do
            applyIndicatorPiece(pieces[i], preset, preset.coords[i], anchors[i],
                scale, cr, cg, cb)
        end
    end

    -- Only ever one set on screen: the preset's shape picks which.
    for i = 1, 4 do f.indCorners[i]:SetShown(corners) end
    for i = 1, 2 do f.indSides[i]:SetShown(not corners) end
end

-- Split out of updateTarget because the two change on different schedules: the
-- target only moves when you retarget, while whether something is fighting you
-- changes on its own.
local function updateAlpha(f)
    local d = cfg()
    if not (d and f.unit) then return end
    local t = d.target or {}
    local g = d.general

    -- A Specific Unit opacity replaces the overall one; the dims below still
    -- multiply on top of it.
    local ov = f.override
    local alpha = pct(ov and ov.useAlpha and ov.alpha or g.alpha, 100)
    if t.enabled then
        if f.isTarget then
            alpha = alpha * pct(t.alpha, 100)
        elseif t.dimOthers and UnitExists("target") then
            alpha = alpha * pct(t.othersAlpha, 55)
        end
    end

    -- Multiplied in rather than replacing the target dim. Your own target is exempt
    -- however unbothered it is by you.
    if g.dimInactive and not f.isTarget and not engagedWithPlayer(f.unit) then
        alpha = alpha * pct(g.inactiveAlpha, 45)
    end

    f:SetAlpha(math.max(0, math.min(1, alpha)))
end

-- How far above everything else the target's plate lifts. Nine levels are the
-- plate's own (setPlateLevel), so this clears that plus room for anything
-- parented to a plate from outside.
local TARGET_RAISE = 20

-- Measured against the HIGHEST base plate seen rather than as a bump from this
-- plate's own base: the client gives every base its own level and they aren't
-- the same number per plate, so a target could land under its neighbour — which
-- shows in the indicator ornament, sliced through by the neighbour's bar.
local function raisedLevel()
    local top = 0
    for base in pairs(plates) do
        local lvl = base:GetFrameLevel() or 0
        if lvl > top then top = lvl end
    end
    return top + TARGET_RAISE
end

local function updateTarget(f)
    local d = cfg()
    if not (d and f.unit) then return end
    local t = d.target or {}

    local wasTarget = f.isTarget
    local isTarget  = UnitIsUnit(f.unit, "target") and true or false
    f.isTarget = isTarget

    -- Both of these frame the health bar, so on a name-only plate they'd ring
    -- and decorate empty space.
    local showGlow = isTarget and t.enabled and t.highlight and not f.nameOnly
    setBorderShown(f.glow, showGlow)
    updateIndicator(f, isTarget and not f.nameOnly)
    updateAlpha(f)

    local raise = t.enabled and t.raise and isTarget
    setPlateLevel(f, raise and raisedLevel() or f.baseLevel)

    -- The border counter-scale for the engine's target growth lives in
    -- updateStyle, so only re-run it when the flag flips.
    if wasTarget ~= isTarget then
        updateStyle(f)
        -- The target bar highlight, now rather than at the next slow tick.
        updateColor(f)
    end
    -- The threat glow hugs that ring and bends round the indicator's pins, so
    -- it follows both now rather than at the next tick. Last: how far the ring
    -- stands out comes from updateStyle's counter-scale.
    Aggro.update(f)
end

-- ── Cast bar ─────────────────────────────────────────────────────────────────
-- Polled rather than event-driven: nameplate units come and go constantly, and
-- routing eight spellcast events through a unit→plate map still misses a plate
-- appearing partway through a cast.
--
-- One table rather than a local apiece, for the same reason `Icons` and `Boss`
-- below are tables: this file is one Lua chunk, chunks get 200 locals, and it is
-- at the ceiling.
local Cast = {}

-- The longest the flash spends fading out. It fades INSIDE its hold rather than
-- after it, so "gone after a second" stays true whatever this is — the last of
-- the hold is the fade. Halved for a hold too short to give this much away, so a
-- 0.2s flash still spends half of itself solid.
Cast.FADE = 0.35

-- The flash raised and lowered as one. The bar carries its background, its fill
-- and every string on it as children, so one call covers all of those — but the
-- outline sits on `deco`, a different branch of the plate, and does not inherit
-- from the bar. Textures rather than a frame: createBorder hands back a plain
-- table of them, so there is nothing to SetAlpha but the pieces.
function Cast.setAlpha(f, a)
    f.cast:SetAlpha(a)
    for _, side in ipairs(BORDER_SIDES) do f.castBorder[side]:SetAlpha(a) end
end

-- Blizzard's own word for it, so this reads in the client's language rather than
-- in English on top of a translated UI.
Cast.INTERRUPTED = _G.INTERRUPTED or "Interrupted"

-- Hands the bar back to the normal cast strings. Safe to call on a plate with no
-- flash on it, which is what lets every path out of a cast just call it.
function Cast.endInterrupt(f)
    if not f.castHeld then return end
    f.castHeld = nil
    -- Back to solid before anything else: a new cast arriving mid-fade draws over
    -- this bar, and it has to be at full strength when it does.
    Cast.setAlpha(f, 1)
    f.castInterrupt:Hide()
    local grp = f.group
    f.castName:SetShown(not grp or grp.castShowName ~= false)
    f.castTime:SetShown(not grp or grp.castShowTimer ~= false)
end

-- Started by UNIT_SPELLCAST_INTERRUPTED, alone in this section, because polling
-- cannot answer the question. The poll sees that a cast has gone but not WHY it
-- went, and a kicked cast and a finished one both simply stop being reported.
--
-- The event is taken as AUTHORITATIVE: if it fired for this unit, that unit was
-- interrupted, and the flash is shown whatever the bar happened to be doing. It
-- deliberately does not ask whether a cast was on screen first. The bar is polled
-- at 10Hz and comes down on its own for reasons that have nothing to do with the
-- kick — pushback moving the end time, the client dropping the cast between two
-- ticks, a cast kicked so fast the poll never drew it — and every one of those is
-- a real interrupt with nothing on the plate to say so. Gating on the bar's state
-- lost exactly those, which is the case worth getting right.
--
-- `spellID` is the event's, and is what makes a flash possible over a bar that was
-- never drawn: the icon otherwise holds whatever the last cast left on it.
function Cast.startInterrupt(f, spellID)
    local grp = f.group
    if not (grp and grp.castShowInterrupt ~= false) then return end
    -- The only thing still asked: whether this plate HAS a cast bar to flash. A
    -- plate down to a name has none, nor has a unit type with it switched off.
    if grp.showCastBar == false or f.nameOnly then return end

    -- Cleared BEFORE the styling below, so the frame's own advance doesn't run
    -- against a bar that is no longer reporting progress.
    f.casting  = nil
    f.castSeen = nil
    local hold = math.max(0.1, tonumber(grp.castInterruptHold) or 1)
    f.castFade = math.min(Cast.FADE, hold * 0.5)
    f.castHeld = GetTime() + hold

    -- From the event rather than from whatever the poll last put there. The two
    -- agree for a cast the bar was showing; for one it never got to draw, this is
    -- the only thing that knows.
    if grp.castShowIcon ~= false and spellID then
        local _, icon = Data.SpellInfo(spellID)
        if icon then f.castIcon:SetTexture(icon) end
    end

    -- Solid to start with, in case the last flash on this plate was cut short
    -- somewhere that never restored it.
    Cast.setAlpha(f, 1)
    f.cast:SetStatusBarColor(rgb(grp.castInterruptColor, 0.85, 0.15, 0.15))
    -- Full rather than frozen wherever the cast got to: the bar has stopped being a
    -- progress reading and become a block of colour carrying one word.
    f.cast:SetMinMaxValues(0, 1)
    f.cast:SetValue(1)
    f.castName:Hide()
    f.castTime:Hide()
    f.castInterrupt:SetText(Cast.INTERRUPTED)
    f.castInterrupt:Show()
    -- Raises the bar rather than assuming it is already up: for every case this
    -- function exists to catch, it is not.
    showCast(f, true)
end

-- Runs every frame while a flash is up, in the same tick branch the cast fill
-- advances on. Nothing eases here on a schedule of its own; the alpha is derived
-- from how much of the hold is left, so a frame drop cannot leave it stranded
-- part-way down.
function Cast.tickInterrupt(f)
    local left = f.castHeld - GetTime()
    if left <= 0 then
        Cast.endInterrupt(f)
        showCast(f, false)
        return
    end
    local fade = f.castFade or 0
    if fade > 0 and left < fade then Cast.setAlpha(f, left / fade) end
end

function Cast.refresh(f)
    local unit = f.unit
    local grp  = f.group
    if not unit or grp.showCastBar == false or f.nameOnly then
        f.casting = nil
        Cast.endInterrupt(f)
        showCast(f, false)
        return
    end

    local name, text, texture, startMS, endMS = UnitCastingInfo(unit)
    local channel = false
    if not name then
        name, text, texture, startMS, endMS = UnitChannelInfo(unit)
        channel = name and true or false
    end

    if not name or not startMS or not endMS then
        f.casting = nil
        -- A kick flash outlives the cast it belongs to, so the poll tick that finds
        -- the cast gone must leave the bar alone. The frame tick that reaches the
        -- hold's expiry is what takes it down.
        if f.castHeld then return end
        showCast(f, false)
        return
    end

    -- A new cast beats a flash still on screen: what is happening now matters more
    -- than a note about what just stopped. Ahead of everything below, so the colour
    -- and the strings this sets are the ones that survive.
    Cast.endInterrupt(f)

    local start = startMS / 1000
    f.castStart   = start
    f.castEnd     = endMS / 1000
    f.cast:SetMinMaxValues(start, f.castEnd)

    -- Everything below is the same for every tick of one cast, and this runs 10Hz
    -- per plate. Re-reading the start time is how a pushback or a second cast of the
    -- same spell is still noticed.
    if f.casting and f.castSeen == start and f.castChannel == channel then return end
    f.casting     = true
    f.castSeen    = start
    f.castChannel = channel
    f.cast:SetStatusBarColor(rgb(channel and grp.castChannelColor or grp.castColor, 0.9, 0.7, 0.15))
    if grp.castShowName ~= false then f.castName:SetText(text or name) end
    if grp.castShowIcon ~= false then f.castIcon:SetTexture(texture) end
    showCast(f, true)
end

function Cast.advance(f)
    if not f.casting then return end
    local now = GetTime()
    if now >= f.castEnd then
        f.casting = nil
        showCast(f, false)
        return
    end
    -- A channel drains instead of filling, matching every other cast bar in the
    -- game (and making "how long do I have left" readable at a glance).
    f.cast:SetValue(f.castChannel and (f.castEnd - (now - f.castStart)) or now)
    if f.group.castShowTimer ~= false then
        f.castTime:SetFormattedText("%.1f", math.max(0, f.castEnd - now))
    end
end

-- Everything that only changes when the unit or the settings do.
local function fullUpdate(f)
    if not f.unit then return end
    updateStyle(f)
    updateName(f)
    updateHealth(f)
    updateColor(f)
    updateTarget(f)
    -- After updateTarget, which decides the ring the glow hugs. Forced: the
    -- art, its tint and its size are all re-read from settings here.
    Aggro.update(f, true)
    Cast.refresh(f)
    Icons.updateRaid(f)
    Icons.updateUnit(f)
    updateTargetOfTarget(f)
    updateAuras(f)
    -- Read straight from the store rather than left to the dirty flag: a plate that
    -- came into view mid-pull missed every timer callback naming this GUID.
    Boss.updateRow(f)
    -- Forced: this is a unit the plate has not shown before, so the rescan
    -- timer's "checked recently" is about the previous occupant.
    Icons.updateQuest(f, true)
end

-- ── Attach / detach ──────────────────────────────────────────────────────────
-- Base plates are recycled between units, so every field derived from the OLD
-- occupant is cleared here — above all isTarget and castSeen, which gate work
-- that would otherwise be skipped for the new one.
local function clearUnit(f)
    -- Guarded on identity: a handover can attach the new occupant before the old is
    -- cleared, and an unconditional wipe would take the entry the new plate had just
    -- claimed for the same GUID.
    if f.guid and byGUID[f.guid] == f then byGUID[f.guid] = nil end
    f.guid = nil
    f.unit, f.npcID, f.kind, f.group = nil, nil, nil, nil
    f.override = nil
    f.casting, f.castSeen = nil, nil
    -- The flash belongs to the unit that just left, not to whoever lands on this
    -- recycled plate next.
    Cast.endInterrupt(f)
    f.isTarget = false
    -- Both wiped, not just the answer: keeping the timestamp would let the next
    -- occupant inherit "checked two seconds ago" and wear this one's icon.
    f.questKind, f.questCheckedAt = nil, nil
    f.raidIcon:Hide()
    f.questIcon:Hide()
    -- The four static ones too: they describe the unit that has just left, and
    -- the plate can be handed a normal mob before anything reads them again.
    f.factionIcon:Hide()
    f.eliteIcon:Hide()
    f.rareIcon:Hide()
    f.petIcon:Hide()
    -- Likewise the target-of-target line and bar: they name whoever the OLD occupant
    -- was hitting.
    f.totText:Hide()
    f.totClip:Hide()
    f.totBar:Hide()
    -- The whole strip, not just the flag: the icons belong to the unit that just
    -- left, and leaving them up shows the new occupant wearing its debuffs.
    f.auraDirty, f.bossDirty = nil, nil
    if f.iconRows then
        for _, row in ipairs(f.iconRows) do hideAuraRow(row) end
    end
    -- Wiped so the next unit on this recycled plate snaps to its size instead of
    -- easing there from whatever the previous one was showing.
    f.curScale = nil
    showCast(f, false)
    f.hover:Hide()
    f.hovered = nil
    setBorderShown(f.glow, false)
    hideIndicator(f)
    -- The glow and the group scan behind the tank meter were both about the
    -- unit that just left.
    Aggro.hide(f)
    f.aggroScanAt, f.aggroTopClaim = nil, nil
end

-- ── Anchor for other addons ──────────────────────────────────────────────────
-- LibGetFrame is how WeakAuras and friends find a nameplate's frame. It walks a
-- list of known addons and, matching none, falls through to Blizzard's
-- `UnitFrame.healthBar` — which this module HIDES, so an anchored aura attaches
-- to a hidden frame and is never drawn.
--
-- `nameplate.unitFrame.Health` is its first check, and the lib tests that same
-- condition twice under different addon labels, so it's the closest thing to a
-- convention there is. Left alone if something else got there first.
local function exposeAnchor(base, f)
    if base.unitFrame and base.unitFrame ~= f then return end
    f.Health = f.health
    base.unitFrame = f
end

local function clearAnchor(base, f)
    if base.unitFrame == f then base.unitFrame = nil end
end

local function detach(base, f)
    if f then
        clearUnit(f)
        f:Hide()
        -- Blizzard's plate is coming back, so its bar is the right anchor again.
        clearAnchor(base, f)
    end
    setBlizzardShown(base, true)
end

local function attach(unit)
    local base = C_NamePlate.GetNamePlateForUnit(unit)
    if not base then return end
    local f = getPlate(base)

    local d = cfg()
    if not (d and isEnabled()) then
        detach(base, f)
        return
    end

    local kind = unitKind(unit)
    local grp  = groupFor(d, kind)
    -- A group switched off means "leave these alone", not "hide them" — the
    -- Blizzard plate comes back for that unit type.
    if not grp.enabled then
        detach(base, f)
        return
    end
    -- Friendly units only borrow the block while its "friendly too" switch is on.
    -- Inside dungeons and raids they never reach here at all: the client makes
    -- friendly plates there forbidden, and GetNamePlateForUnit hands back nil.
    if (kind == "friendlyPlayer" or kind == "friendlyNPC") and grp.styleFriendly == false then
        detach(base, f)
        return
    end

    clearUnit(f)
    -- Re-read rather than kept from buildPlate: the client hands base plates out and
    -- takes them back, and the level it gives one is not the level it had when we
    -- built on it. Every level here derives from this number.
    f.baseLevel = (base:GetFrameLevel() or 0) + 1
    f.unit  = unit
    f.kind  = kind
    f.group = grp
    f.guid  = UnitGUID(unit)
    f.npcID = npcIDFromGUID(f.guid)
    -- The Specific Unit entry for this NPC ID or name, or nil. Looked up once here rather
    -- than per repaint; every settings change comes back through attach via
    -- refresh, so an entry edited, removed or switched off is picked up there
    -- and the plate re-derives without it.
    f.override = Data.UnitOverride(unit, f.npcID)
    if f.guid then byGUID[f.guid] = f end

    setBlizzardShown(base, false)
    exposeAnchor(base, f)
    active[unit] = f
    f:Show()
    fullUpdate(f)
end

-- Deliberately OUT of attach(): a plate we don't take over is still an NPC
-- you've met, and mousing over one whose plate is hidden should count too.
local function rememberUnit(unit)
    if not (unit and UnitExists(unit)) then return end
    if UnitIsPlayer(unit) or not isEnabled() then return end
    local id = npcIDFromGUID(UnitGUID(unit))
    if not id then return end
    local zone = GetRealZoneText()
    if not zone or zone == "" then zone = GetZoneText() end
    if Data.Remember(id, UnitName(unit), zone) and NP.onNpcAdded then
        NP.onNpcAdded()
    end
end

local function release(unit)
    local f = active[unit]
    active[unit] = nil
    if not f then return end
    local base = f:GetParent()
    clearUnit(f)
    f:Hide()
    -- Deliberately does NOT re-show Blizzard's plate: the base is about to be
    -- recycled, and un-hiding here makes it flicker back in for a frame on every
    -- handover.
    if not isEnabled() then setBlizzardShown(base, true) end
end

-- ── CVars / engine settings ──────────────────────────────────────────────────
-- SetCVar is refused in combat, so a mid-fight change is replayed on
-- PLAYER_REGEN_ENABLED rather than lost.
local cvarsPending = false

local function setCVarSafe(name, value)
    pcall(SetCVar, name, value)
end

-- The clickable base plate is a separate frame from the bar, in WorldFrame's
-- space (scale 1) while the bar draws at the interface scale. So its size can't
-- be the bar's width: a 190-wide bar at 0.65 UI scale covers only 124 units of
-- base plate, and any flat number is wrong the moment either scale changes.
--
-- One size covers every plate (the API is global), from whichever unit type
-- draws the widest bar. The target multiplier is left out — growing every click
-- box for the one plate you already clicked makes packed plates fight over the
-- mouse. CLICK_PAD is slack so clicks just off a thin bar still land.
--
-- The vertical half is not only slack: it lands in the HEIGHT handed to
-- SetNamePlateSize, and that rect is what the client stacks plates by. On a 22px
-- bar it is most of the gap between two stacked plates, which is why it is a
-- setting (general.clickPadX/Y) rather than a constant — a "my plates are too far
-- apart" reading has to be able to tell this apart from Vertical spacing, and
-- then act on it. These are only the fallbacks behind those keys.
local CLICK_PAD_X_DEFAULT, CLICK_PAD_Y_DEFAULT = 10, 24

-- Floored at the read rather than the write, so a value that reached the profile
-- some other way (import, hand-edited SavedVariables) can't hand a fractional
-- size to the plate API.
--
-- NEGATIVE is allowed, and for the Y half it is the whole point: the client
-- stacks plates by this rect, so pulling the pad under the bar's own height is
-- the only way to stack tighter than the bar is tall. The X half goes negative
-- for the same reason in the other direction — a click box narrower than the bar,
-- for plates packed side by side.
--
-- What must never go negative is the RECT this produces, and computePlateSize is
-- where that is caught. A floor here couldn't do it anyway: how much of the pad
-- the bar can afford to give back depends on the bar.
local function clickPad(g)
    local x = math.floor(tonumber(g and g.clickPadX) or CLICK_PAD_X_DEFAULT)
    local y = math.floor(tonumber(g and g.clickPadY) or CLICK_PAD_Y_DEFAULT)
    return x, y
end

local sizesPending = false

-- The plate's size is NOT the clickable area: the client applies a per-type
-- inset cropping the rect inwards, which must be cleared or the outer part of a
-- plate sized to our bar won't take clicks.
--
-- Two generations of this, and 11509 has only the newer:
--
--   C_NamePlateManager.SetNamePlateHitTestInsets(type, l, r, t, b)
--       Current. Positive crops inwards, negative expands — Plater's "click
--       through" toggle is literally +10000 vs -10000 on these.
--
--       Zero does NOT mean "the hit area is the plate rect". Measured on 11509:
--       with the plate sized past the bar and zeros passed here, the outer bar
--       still refused clicks — the client crops by an amount of its own and
--       won't say how much, since the getter returns secret values.
--
--   C_NamePlate.SetNamePlate{Enemy,Friendly}PreferredClickInsets(l, r, t, b)
--       Older, and gone here. Blizzard filled these by measuring BLIZZARD'S
--       health bar against the plate — so with their bar hidden and ours a
--       different size, the crop described a bar that isn't on screen.
--
-- Kept both: the old costs a nil check where it survives, and nothing here can
-- tell which generation the next patch ships.
local lastInsetReport = nil

-- Why the client crops at all: Blizzard's own plate pins its click area to
-- BLIZZARD'S health bar (SetHitTestPoints, ±10px), which this module hides. Ours
-- is a different size, so the enemy inset widens that area back out over the
-- whole plate rect.
--
-- By the plate's own size per axis, NOT a swamp-it -10000. Blizzard's API doc
-- says the area is clamped to the plate, but -10000 on both types arrived with
-- near-misses on an enemy plate targeting a random friendly player in raids.
-- That is what an unclamped stretch looks like. A plate-sized stretch reaches
-- every edge of the plate from anywhere inside it, so where the clamp is real
-- nothing changes. Where it isn't, the overreach is one plate, not the screen.
--
-- Friendly plates get no stretch at all. In dungeons and raids they are
-- Blizzard's own (forbidden) plates, so Blizzard's click area already matches
-- the bar you see, and every unit of stretch was invisible clickable space.
-- Outside instances a friendly drawn with our wider bar takes clicks over its
-- middle rather than its full width, which is the right side to err on.
--
-- Being global rather than per-plate is what makes the hit area follow the
-- nameplate on its own: one write covers every plate, present and future.
--
-- nil is that plate-sized default. A number is the `/denp inset <n>` override,
-- on all four sides of both types, so a client can be dialled in live.
local hitInset = nil

-- One table for the hit-test pieces added since, because this file sits at Lua
-- 5.1's 200-local cap — one more file-scope local and the whole module fails to
-- load. The click debugging section further down hangs its helpers off it too.
--
-- CLICK_THROUGH is the other direction: a crop this deep leaves nothing of the
-- plate clickable, so clicks fall through to the world behind it. Plater's
-- friendly "click through" toggle is exactly this value on the Friendly type.
-- Classic Era has no SetNamePlateFriendlyClickThrough, so the inset is the only
-- way there.
local Hit = { CLICK_THROUGH = 10000 }

-- Per axis: x for left and right, y for top and bottom. The friendly pair
-- defaults to the enemy one: only the live apply splits them, the module-off
-- reset hands both types back the same zeros.
local function applyHitInsets(x, y, friendlyX, friendlyY)
    local report = {}
    local values = {
        Enemy    = { x = x, y = y },
        Friendly = { x = friendlyX or x, y = friendlyY or y },
    }

    local mgr = C_NamePlateManager
    if mgr and mgr.SetNamePlateHitTestInsets and Enum and Enum.NamePlateType then
        for _, key in ipairs({ "Enemy", "Friendly" }) do
            local kind = Enum.NamePlateType[key]
            local v = values[key]
            if kind ~= nil then
                local ok, err = pcall(mgr.SetNamePlateHitTestInsets, kind, v.x, v.x, v.y, v.y)
                table.insert(report, { name = "HitTestInsets." .. key, ok = ok, err = err })
            else
                table.insert(report, { name = "HitTestInsets." .. key, missing = true })
            end
        end
    end

    -- Never expanded, only cleared. On the older API zero already means "the whole
    -- plate rect" — its crop came from measuring Blizzard's health bar, not a hidden
    -- client-side shrink — so the swamp-it value the newer one needs has nothing to
    -- do here, and its behaviour past zero is untested on any client this runs on.
    for _, key in ipairs({ "Enemy", "Friendly" }) do
        local fn = C_NamePlate["SetNamePlate" .. key .. "PreferredClickInsets"]
        if fn then
            local ox, oy = math.max(values[key].x, 0), math.max(values[key].y, 0)
            local ok, err = pcall(fn, ox, ox, oy, oy)
            table.insert(report, { name = "PreferredClickInsets." .. key, ok = ok, err = err })
        end
    end

    lastInsetReport = report
end

local function clearClickInsets()
    if InCombatLockdown() then
        sizesPending = true
        return
    end
    local d = cfg()
    local through = d and d.general and d.general.friendlyClickThrough
    -- Hit.plateW/H are the size applyPlateSizes last handed the client; until it
    -- has run there is nothing to stretch over, so zero.
    local x = hitInset or -(Hit.plateW or 0)
    local y = hitInset or -(Hit.plateH or 0)
    local friendly = through and Hit.CLICK_THROUGH or (hitInset or 0)
    applyHitInsets(x, y, friendly, friendly)
end

-- Returns the click box the current settings ask for, in base-plate units, plus
-- the bar extents it came from. Split out of applyPlateSizes so the debug dump
-- reports exactly what was sent to the client rather than its own re-guess.
local function computePlateSize()
    local d = cfg()
    if not d then return nil end
    local g = d.general

    local ui, global = uiScale(), pct(g.scale, 100)
    local widest, tallest = 0, 0
    for _, key in ipairs({ "enemyNPC", "enemyPlayer" }) do
        local grp = d[key]
        if grp then
            local s = ui * global * pct(grp.scale, 100)
            widest  = math.max(widest,  (tonumber(grp.width)  or 124) * s)
            tallest = math.max(tallest, (tonumber(grp.height) or 12)  * s)
        end
    end
    if widest <= 0 then return nil end

    -- Rounded: these end up as frame sizes, and a fractional one only invites the
    -- same per-side pixel rounding that made the borders uneven.
    --
    -- Floored at 1, which is the only clamp a negative pad needs: a rect smaller
    -- than the bar is a legitimate ask (see clickPad), a rect of zero or less is
    -- not a smaller click box but an argument the plate API has no answer for.
    local padX, padY = clickPad(g)
    return math.max(1, math.floor(widest  + padX + 0.5)),
           math.max(1, math.floor(tallest + padY + 0.5)),
           widest, tallest
end

-- Every plate-size setter that has existed, newest first. SetNamePlateSize is
-- the unified one on current clients and it is the one that wins where it
-- exists — the per-type setters are the older API and are not necessarily
-- honoured alongside it (Plater branches on exactly this: `if
-- C_NamePlate.SetNamePlateSize then ... else the per-type ones ... end`).
-- Calling the whole list in this order costs nothing and stops us silently
-- writing to an API the client has stopped listening to.
local SIZE_SETTERS = {
    "SetNamePlateSize",
    "SetNamePlateOtherSize",
    "SetNamePlateEnemySize",
    "SetNamePlateFriendlySize",
}

-- Filled in by applyPlateSizes so `/denp dump` can report what was actually
-- attempted and what came back, rather than re-guessing it after the fact.
local lastSizeReport = nil

local function applyPlateSizes()
    if not isEnabled() then return end
    -- Plate geometry belongs to the secure nameplate system, so both the size
    -- setters and the inset ones are refused while the player is in combat.
    if InCombatLockdown() then
        sizesPending = true
        return
    end
    sizesPending = false

    local w, h = computePlateSize()
    if not w then return end

    -- Read by clearClickInsets below: the enemy stretch is this size.
    Hit.plateW, Hit.plateH = w, h

    local report = { w = w, h = h, calls = {} }
    for _, fn in ipairs(SIZE_SETTERS) do
        if C_NamePlate[fn] then
            local ok, err = pcall(C_NamePlate[fn], w, h)
            table.insert(report.calls, { name = fn, ok = ok, err = err })
        else
            table.insert(report.calls, { name = fn, missing = true })
        end
    end
    lastSizeReport = report

    -- Sizing the plate is only half of it: the insets crop that rect back down,
    -- and they are stale the moment we stop drawing Blizzard's bar.
    clearClickInsets()
end

-- Blizzard's driver recomputes plate sizes from its own CVars whenever it runs
-- (a CVar change, a resolution change, VARIABLES_LOADED), which silently throws
-- ours away — including on the very CVar writes applyEngineSettings does just
-- below. Re-asserting afterwards is what makes the size stick.
local sizeHookInstalled = false

local function hookNamePlateDriver()
    if sizeHookInstalled then return end
    if not (NamePlateDriverFrame and NamePlateDriverFrame.UpdateNamePlateOptions) then return end
    sizeHookInstalled = true
    hooksecurefunc(NamePlateDriverFrame, "UpdateNamePlateOptions", applyPlateSizes)

    -- Zeroing once isn't enough: UpdateNamePlateOptions wipes the driver's
    -- `preferredInsets` cache, and the next plate of each type re-derives them from
    -- Blizzard's hidden health bar. Re-zeroing right after it runs is what makes it
    -- hold. Guarded — a driver internal, absent on clients without per-type insets.
    if NamePlateDriverFrame.UpdateInsetsForType then
        hooksecurefunc(NamePlateDriverFrame, "UpdateInsetsForType", function()
            if isEnabled() then clearClickInsets() end
        end)
    end
end

-- Every CVar the engine scales a plate by with distance. The client scales by
-- distance between nameplateMinScale/MaxScale, which compounds with this
-- module's scale settings. Pinning them to 1 leaves those settings as the only
-- thing sizing a plate.
--
-- nameplateSelectedScale is deliberately not in here: it is the Target scale
-- setting itself, written by pinPlateScales whether or not the pin is on. The
-- engine applies it to the BASE plate, and the base plate is the click box, so
-- that is the only way the targeted plate's click box grows with it. Scaling our
-- own frame instead (as this module used to) grows the bar and leaves the box
-- behind; doing both compounds.
local SCALE_CVARS = {
    "nameplateMinScale", "nameplateMaxScale",
    "nameplateLargerScale", "nameplateGlobalScale",
}

-- Restoring means putting back what YOU had, not what Blizzard ships: these are
-- account-wide CVars this module didn't set, and guessing at defaults would
-- overwrite a deliberate choice. The originals are snapshotted on first pin.
--
-- `withSelected` also hands back nameplateSelectedScale, which has its own
-- snapshot because it is ours with the pin off too: only the module being
-- switched off gives it back.
local function restorePlateScales(g, withSelected)
    if withSelected and g and g.savedSelectedScale ~= nil then
        setCVarSafe("nameplateSelectedScale", g.savedSelectedScale)
        g.savedSelectedScale = nil
    end
    local saved = g and g.savedScaleCVars
    if not saved then return end
    for name, value in pairs(saved) do setCVarSafe(name, value) end
    -- Cleared as well as applied: leaving it behind would let a later re-pin
    -- treat our own 1s as "what you had before".
    g.savedScaleCVars = nil
end

local function pinPlateScales(g, tgt)
    -- A snapshot taken before the target scale moved onto this CVar still carries
    -- it in the pin set. Its value there is the real original — the pin only ever
    -- wrote 1 over it — so it becomes the separate snapshot rather than being lost.
    local old = g.savedScaleCVars
    if old and old.nameplateSelectedScale ~= nil then
        if g.savedSelectedScale == nil then g.savedSelectedScale = old.nameplateSelectedScale end
        old.nameplateSelectedScale = nil
    end
    if g.savedSelectedScale == nil then
        local ok, v = pcall(GetCVar, "nameplateSelectedScale")
        if ok and v ~= nil then g.savedSelectedScale = v end
    end
    -- The same expression updateStyle counter-scales the borders by; the two
    -- have to agree or the target's outline comes out thicker than the rest.
    setCVarSafe("nameplateSelectedScale", (tgt and tgt.enabled) and pct(tgt.scale, 115) or 1)

    if g.constantSize == false then
        restorePlateScales(g)
        return
    end

    if not g.savedScaleCVars then
        local saved = {}
        for _, name in ipairs(SCALE_CVARS) do
            local ok, v = pcall(GetCVar, name)
            -- Only what this client actually has: the family has shifted between builds, and
            -- a snapshot entry for a CVar that doesn't exist would fail the restore forever.
            if ok and v ~= nil then saved[name] = v end
        end
        g.savedScaleCVars = saved
    end

    for _, name in ipairs(SCALE_CVARS) do setCVarSafe(name, 1) end
end

-- Every CVar the engine fades a plate by, and why the Fade settings can look
-- ignored: the client dims the BASE plate our frame is a child of, so its alpha
-- and ours multiply. nameplateNotSelectedAlpha ships at 0.5, so targeting one mob
-- halves every other plate whether or not the fade option is ticked.
--
-- nameplateOccludedAlphaMult is deliberately absent: that fires for a unit
-- actually behind something, which is a fact about the world.
local ALPHA_CVARS = {
    "nameplateSelectedAlpha", "nameplateNotSelectedAlpha",
    "nameplateMinAlpha", "nameplateMaxAlpha",
}

local function restorePlateAlphas(g)
    local saved = g and g.savedAlphaCVars
    if not saved then return end
    for name, value in pairs(saved) do setCVarSafe(name, value) end
    g.savedAlphaCVars = nil
end

local function pinPlateAlphas(g)
    if g.constantAlpha == false then
        restorePlateAlphas(g)
        return
    end

    if not g.savedAlphaCVars then
        local saved = {}
        for _, name in ipairs(ALPHA_CVARS) do
            local ok, v = pcall(GetCVar, name)
            if ok and v ~= nil then saved[name] = v end
        end
        g.savedAlphaCVars = saved
    end

    for _, name in ipairs(ALPHA_CVARS) do setCVarSafe(name, 1) end
end

local function applyEngineSettings()
    local d = cfg()
    if not d then return end
    if InCombatLockdown() then
        cvarsPending = true
        return
    end
    cvarsPending = false
    local g = d.general

    if isEnabled() then
        pinPlateScales(g, d.target)
        pinPlateAlphas(g)
        setCVarSafe("nameplateShowEnemies", g.showEnemies and 1 or 0)
        -- 11509 splits friendly plates by kind; nameplateShowFriends is written
        -- as well, on whenever either is, so it can't veto them on a client that
        -- still treats it as the master switch.
        setCVarSafe("nameplateShowFriends", (g.showFriendlyPlayers or g.showFriendlyNPCs) and 1 or 0)
        setCVarSafe("nameplateShowFriendlyPlayers", g.showFriendlyPlayers and 1 or 0)
        setCVarSafe("nameplateShowFriendlyNPCs",    g.showFriendlyNPCs and 1 or 0)
        setCVarSafe("nameplateShowAll",     g.showAll and 1 or 0)
        setCVarSafe("nameplateMaxDistance", math.max(5, math.min(41, tonumber(g.maxDistance) or 41)))
        setCVarSafe("nameplateMotion",      g.stacking and 1 or 0)
        setCVarSafe("nameplateOverlapV",    (tonumber(g.overlapV) or 110) / 100)

        -- After the CVar writes above, not before: each of those can wake
        -- Blizzard's driver, which resets the sizes we are about to set.
        hookNamePlateDriver()
        applyPlateSizes()
    end
end

-- ── Driver ───────────────────────────────────────────────────────────────────
-- Assigned by the click-area debugging section at the bottom of the file. A
-- no-op until then, and afterwards unless the overlay is on.
local refreshClickDebug = function() end

local driver = CreateFrame("Frame")
local SLOW_INTERVAL = 0.1
local sinceSlow = 0

-- Exponential ease towards the goal scale, as a fraction of the remaining gap
-- per second. Frame-rate independent, so it takes the same ~0.2s at 30 or 144fps.
local SCALE_RATE = 14
-- Close enough to snap. Without it the ease approaches the goal forever and the
-- plate never stops re-scaling.
local SCALE_EPSILON = 0.002

local function advanceScale(f, elapsed)
    local goal = f.targetScale
    if not (goal and f.curScale) or f.curScale == goal then return end
    local gap = goal - f.curScale
    if math.abs(gap) <= SCALE_EPSILON then
        setPlateScale(f, goal)
        return
    end
    setPlateScale(f, f.curScale + gap * math.min(1, elapsed * SCALE_RATE))
end

-- Registered only while something needs them: COMBAT_LOG_EVENT_UNFILTERED fires
-- for every swing in a forty-man pull, and a profile that infers nothing
-- shouldn't pay to read one.
local inferEventsOn = false
local durationsOn   = false

-- Is any aura strip actually drawing? `requireFromEvents` narrows that to unit
-- types whose strips are ALSO fed by the combat log, which is what the inferred
-- store needs. The duration engine does not: rebuilding the timer on an aura
-- the client already listed has nothing to do with whether we additionally
-- infer the ones it won't list.
local function auraStripsWanted(requireFromEvents)
    if not isEnabled() then return false end
    local d = cfg()
    local a = d and d.auras
    if not (a and a.enabled ~= false and a.units) then return false end

    -- Both halves must hold for the SAME unit type: events on for players is no
    -- reason to listen if only the NPC lists have anything in them.
    for _, def in ipairs(Data.AURA_UNITS) do
        local u = a.units[def.key]
        if u and (u.fromEvents or not requireFromEvents) then
            for _, which in ipairs(AURA_KINDS) do
                local o = u[which]
                local lookup = Data.AuraLookup(def.key, which)
                -- `main`, not `count`: entries moved onto a special frame are
                -- not drawn by this row and can't keep it listening.
                if o and o.enabled ~= false and lookup.main > 0 then return true end
                -- And the frames themselves, which draw whether or not the row
                -- an entry came off is showing — so they answer for themselves.
                for _, bar in ipairs(Data.SpecialBars(def.key)) do
                    if bar.enabled ~= false and (lookup.bars[bar.id] or 0) > 0 then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function syncAuraEvents()
    -- The duration engine reads the combat log itself and costs nothing while
    -- nobody has registered, so it follows the weaker condition of the two.
    if Durations then
        local wantDurations = auraStripsWanted(false)
        if wantDurations ~= durationsOn then
            durationsOn = wantDurations
            if wantDurations then
                Durations.Register("Nameplates")
            else
                Durations.Unregister("Nameplates")
            end
        end
    end

    local want = auraStripsWanted(true)
    if want == inferEventsOn then return end
    inferEventsOn = want

    if want then
        driver:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
        driver:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
    else
        driver:UnregisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
        driver:UnregisterEvent("UNIT_SPELLCAST_SUCCEEDED")
        -- Held records are guesses that nothing is updating any more, so they
        -- go with the events that fed them.
        wipeInferred()
    end
end

driver:SetScript("OnUpdate", function(_, elapsed)
    -- Ahead of the early-out below: records outlive the plates that showed them,
    -- so the stores still need pruning on a screen with no nameplates on it.
    sweepInferred(elapsed)
    Boss.sweep(elapsed)
    if not next(active) then return end
    sinceSlow = sinceSlow + elapsed
    local slow = sinceSlow >= SLOW_INTERVAL
    if slow then sinceSlow = 0 end

    local d = cfg()
    local hover = d and d.general and d.general.hoverHighlight ~= false
    local hasMouseover = hover and UnitExists("mouseover")
    -- Read once for the whole pass rather than per plate, and only on a slow tick —
    -- learnFromPlate throttles again on top. Under the master switch as well as its
    -- own, since that checkbox sits above the tab the Learned page lives on.
    local learning = slow and d and d.auras
        and d.auras.enabled ~= false and d.auras.learn ~= false
    local now = learning and GetTime() or 0

    for _, f in pairs(active) do
        advanceScale(f, elapsed)
        if hover then updateHover(f, hasMouseover) end
        -- A slow tick runs the whole update below anyway.
        if not slow then Aggro.refit(f) end
        if slow then
            updateHealth(f)
            updateColor(f)
            -- No event to hang this off either: threat moves with every swing.
            Aggro.update(f)
            Cast.refresh(f)
            Icons.updateRaid(f)
            -- Self-throttling: this only reaches the tooltip every QUEST_RESCAN
            -- seconds per plate, the rest of the time it just re-reads a cache.
            Icons.updateQuest(f)
            -- No event says a mob has changed target, so this is the only way
            -- the line under the plate ever moves.
            updateTargetOfTarget(f)
            -- Nor does anything announce that the client has finally worked out
            -- whose guild this is — see updateGuild.
            updateGuild(f)
            -- Whether something is fighting you changes on its own, with no event to hang it
            -- off — unlike the target dim, which updateTarget covers.
            updateAlpha(f)
            -- Border thickness is snapped against the border frame's effective scale, so it
            -- goes stale when the game rescales the plate. Measured on `deco`, whose
            -- counter-scale cancels our own, so the target-scale animation doesn't drag a
            -- relayout with it.
            local es = f.deco:GetEffectiveScale()
            if es and math.abs(es - (f.borderScale or 0)) > 0.0001 then
                layoutPlateBorders(f)
            end
            -- UNIT_AURA only marks the plate; the rescan happens here, so a raid pull's
            -- burst of aura events costs one scan per plate per tick, not one per event.
            if f.auraDirty then updateAuras(f) end
            -- Marked by the boss mod callbacks and by the sweep, so a plate with
            -- no timers on it costs one nil check here.
            if f.bossDirty then Boss.updateRow(f) end
            advanceAuraTimers(f)
            if learning then learnFromPlate(f, now) end
        end
        -- Cast fill advances every frame (only for the handful of units actually
        -- casting), so the bar is smooth without polling everything at 60Hz.
        if f.casting then
            Cast.advance(f)
        elseif f.castHeld then
            -- A kick flash fading out, and then going. Reads the clock itself rather
            -- than the pass's `now`, which is only set when aura learning is on.
            Cast.tickInterrupt(f)
        end
    end
end)

driver:RegisterEvent("PLAYER_LOGIN")
driver:RegisterEvent("PLAYER_ENTERING_WORLD")
driver:RegisterEvent("PLAYER_REGEN_ENABLED")
driver:RegisterEvent("PLAYER_TARGET_CHANGED")
driver:RegisterEvent("NAME_PLATE_CREATED")
driver:RegisterEvent("NAME_PLATE_UNIT_ADDED")
driver:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
driver:RegisterEvent("UNIT_NAME_UPDATE")
driver:RegisterEvent("UNIT_LEVEL")
driver:RegisterEvent("UNIT_FACTION")
driver:RegisterEvent("UNIT_MAXHEALTH")
driver:RegisterEvent("UNIT_AURA")
-- The one spellcast event this module listens to. The bar itself is polled; this
-- says only that the cast which just vanished was kicked rather than finished,
-- which nothing else can tell us. See Cast.startInterrupt.
driver:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
driver:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
driver:RegisterEvent("RAID_TARGET_UPDATE")
-- The objective→type map is built from the quest log, so it goes stale whenever
-- the log does.
driver:RegisterEvent("QUEST_LOG_UPDATE")
driver:RegisterEvent("QUEST_ACCEPTED")
driver:RegisterEvent("QUEST_REMOVED")
-- Plate size and border thickness both derive from the interface scale and
-- neither re-derives itself, so a UI scale change would leave every plate sized
-- for the old one until recycled.
driver:RegisterEvent("UI_SCALE_CHANGED")
driver:RegisterEvent("DISPLAY_SIZE_CHANGED")
-- Only to clear boss mod timers left over from a pull that ended badly. Harmless
-- on a client that never fires it.
driver:RegisterEvent("ENCOUNTER_END")

driver:SetScript("OnEvent", function(_, event, arg1, arg2, arg3)
    -- First, and by itself: this is the one event here that arrives in the
    -- thousands, and every comparison ahead of it is paid per swing.
    if event == "COMBAT_LOG_EVENT_UNFILTERED" then
        onCombatLogAura()
        return
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        onCastSucceeded(arg1, arg3)
        return
    end

    if event == "NAME_PLATE_CREATED" then
        -- A brand-new base plate is built at whatever size Blizzard last told the
        -- pool to use, so it needs our click area stamped on straight away.
        applyPlateSizes()
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        rememberUnit(arg1)
        attach(arg1)
        -- After attach: a base plate only enters `plates` when it first gets a frame of
        -- ours, so this is the earliest the overlay can be hung on a recycled plate.
        refreshClickDebug()
    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        release(arg1)
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        rememberUnit("mouseover")
    elseif event == "RAID_TARGET_UPDATE" then
        for _, f in pairs(active) do Icons.updateRaid(f) end
    elseif event == "QUEST_LOG_UPDATE" or event == "QUEST_ACCEPTED" or event == "QUEST_REMOVED" then
        -- Rebuilt lazily on the next scan: QUEST_LOG_UPDATE fires in bursts, and walking
        -- the whole log per event is work the next one throws away.
        questTypesStale = true
        for _, f in pairs(active) do Icons.updateQuest(f, true) end
    elseif event == "PLAYER_TARGET_CHANGED" then
        rememberUnit("target")
        for _, f in pairs(active) do updateTarget(f) end
    elseif event == "UNIT_NAME_UPDATE" or event == "UNIT_LEVEL" then
        local f = active[arg1]
        if f then
            -- A plate can come up before the client knows the name ("Unknown"),
            -- so the Specific Unit lookup is redone once it does; a different
            -- answer touches size, colour and alpha too, not just the name.
            local ov = Data.UnitOverride(arg1, f.npcID)
            if ov ~= f.override then
                f.override = ov
                fullUpdate(f)
            else
                updateName(f)
            end
        end
    elseif event == "UNIT_FACTION" then
        local f = active[arg1]
        -- A faction flip can move the unit into a different settings group entirely, so
        -- re-run the whole attach rather than just recolouring. `active` misses a
        -- plate left to Blizzard (a friendly this module skips), and the flip may
        -- be exactly what makes it ours.
        if f or (type(arg1) == "string" and arg1:find("^nameplate")) then attach(arg1) end
    elseif event == "UNIT_MAXHEALTH" then
        local f = active[arg1]
        if f then updateHealth(f) end
    elseif event == "UNIT_SPELLCAST_INTERRUPTED" then
        -- (unitTarget, castGUID, spellID). The GUID is of no use here — nothing is
        -- keyed by cast — but the spell ID names the icon for a flash over a bar the
        -- poll never drew.
        local f = active[arg1]
        if f then Cast.startInterrupt(f, arg3) end
    elseif event == "UNIT_AURA" then
        -- Marked, not scanned: this fires for every aura tick on every unit in
        -- range, and the poll tick coalesces the burst into one scan per plate.
        local f = active[arg1]
        if f then f.auraDirty = true end
    elseif event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
        NP.refresh()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if cvarsPending then applyEngineSettings() end
        if sizesPending then applyPlateSizes() end
    elseif event == "ENCOUNTER_END" then
        -- Boss mods stop their own bars, but a wipe or a disconnect mid-pull can
        -- leave records behind with nothing coming to clear them.
        Boss.wipe()
    elseif event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
        Boss.wipe()
        Data.EnsureSeeded()
        applyEngineSettings()
        NP.refresh()
    end
end)

-- ── Public interface ─────────────────────────────────────────────────────────
-- Re-derives every visible plate from current settings. Called by the settings
-- UI on any change, and by core's RefreshAllModules after a profile switch.
function NP.refresh()
    Data.EnsureSeeded()
    -- Before anything reads the aura settings: a profile saved under the old
    -- single-pair shape still has its whitelists at auras.buffs/auras.debuffs.
    Data.MigrateAuras()
    -- After it, since both work on the per-unit-type blocks that migration
    -- creates. Like the NPC seed, they fire here as well as at login so a profile
    -- switched to later gets its starting setup on the switch.
    --
    -- The full seed goes first and claims the special-frame seed as it goes, so
    -- the older single "Special Buffs" frame is only added to a profile the full
    -- one declined to touch.
    Data.EnsureAuraSeed()
    Data.EnsureSpecialBars()
    -- The whitelists flatten into match maps nothing else diffs, so every path that
    -- can change them drops the cache here. The preview's list derives from them too.
    Data.InvalidateAuras()
    previewArtCache = {}
    applyEngineSettings()
    -- After the invalidate, not before: whether the events are worth listening to
    -- depends partly on whether the whitelists are empty.
    syncAuraEvents()
    -- Retried on every refresh rather than once at login: a boss mod can load on
    -- demand after we've been through here, and hooking is idempotent.
    Boss.sync()

    if not isEnabled() then
        for unit, f in pairs(active) do
            clearUnit(f)
            f:Hide()
            active[unit] = nil
        end
        for base, f in pairs(plates) do
            setBlizzardShown(base, true)
            -- Handing the anchor back too: with the module off, Blizzard's bar
            -- is on screen and ours isn't, so it's the one auras should follow.
            clearAnchor(base, f)
        end
        -- The insets and pinned CVars are globals the client keeps until something
        -- changes them, so switching the module off must hand them back.
        if not InCombatLockdown() then
            applyHitInsets(0, 0)
            local d = cfg()
            if d and d.general then
                restorePlateScales(d.general, true)
                restorePlateAlphas(d.general)
            end
        end
        return
    end

    -- Re-attach from the live plate list rather than `active`: a plate skipped while
    -- the module was off isn't in `active` and would stay Blizzard-styled.
    for _, base in ipairs(C_NamePlate.GetNamePlates() or {}) do
        local unit = base.namePlateUnitToken or (base.UnitFrame and base.UnitFrame.unit)
        if unit and UnitExists(unit) then attach(unit) end
    end
end

-- Draws made-up icon rows instead of real auras on one unit type's plates, so
-- size/spacing/nudge can be judged against real nameplates. Not persisted: a
-- /reload with the window shut mustn't leave fake icons behind.
function NP.SetAuraPreview(unitKey)
    if auraPreviewUnit == unitKey then return end
    auraPreviewUnit = unitKey
    previewArtCache = {}
    for _, f in pairs(active) do updateAuras(f) end
end

-- The same for the boss mod strip, also unpersisted. No unit key: that row is
-- fed by an encounter rather than a kind of unit.
function NP.SetBossPreview(on)
    on = on and true or false
    if Boss.preview == on then return end
    Boss.preview = on
    for _, f in pairs(active) do Boss.updateRow(f) end
end

-- And the markers hung off the bar, for the same reasons again. One call for all
-- six: they sit on one tab, so the tab being open is the whole condition.
function NP.SetIconPreview(on)
    on = on and true or false
    if Icons.preview == on then return end
    Icons.preview = on
    for _, f in pairs(active) do
        Icons.updateRaid(f)
        Icons.updateUnit(f)
        -- Forced: switching the preview off has to go back to what this unit
        -- really is, and the last real answer under it can be minutes old.
        Icons.updateQuest(f, true)
    end
end

-- And the threat indicators: while the Indicators page is open every plate
-- plays through them on a loop (Aggro.demoState), so they can be judged with
-- nothing to fight. Unpersisted like the rest.
function NP.SetThreatPreview(on)
    on = on and true or false
    if (Aggro.demo ~= nil) == on then return end
    Aggro.demo = on and GetTime() or nil
    for _, f in pairs(active) do Aggro.update(f, true) end
end

-- Ten seconds of stand-in target-of-target on every plate. Ends on a clock
-- rather than on the settings window closing, since this element is normally
-- only on screen while you're busy. Returns the seconds it runs for.
function NP.TestTargetOfTarget()
    totTestUntil = GetTime() + TOT_TEST_SECONDS
    -- Straight away rather than on the next tick: a button that takes up to a
    -- tenth of a second to do anything reads as a button that didn't work.
    for _, f in pairs(active) do updateTargetOfTarget(f) end
    return TOT_TEST_SECONDS
end

-- Set by the settings UI so a newly auto-detected NPC shows up in an open list
-- without needing the tab reopened. Left nil when the panel has never been built.
NP.onNpcAdded = nil

-- Same idea for the aura lists: a by-name entry that has just worked out what
-- it matches should stop showing a question mark while you are looking at it.
NP.onAuraLearned = nil

NP.plates = plates
NP.active = active

-- ── Click-area debugging ─────────────────────────────────────────────────────
-- The click area is invisible, in a different coordinate space from the bar, and
-- its crop has no getter, so "the edges won't click" can't be eyeballed.
--
--   /denp click  outlines each base plate's rect. With insets zeroed that rect
--                IS the click box: a bar outside it means the plate is too
--                small, a bar inside it with dead edges means something else is
--                cropping or covering it. Yellow while the client considers the
--                unit moused over — a cursor-in-rect test is impossible here,
--                see unitIsHovered.
--   /denp dump   the same as numbers, including the two widths in screen pixels.
local function debugPrint(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cfffb2c36Nameplates:|r " .. msg)
end

local clickDebugShown = false

-- Nameplates are hit-tested in the world, under the whole UI, so ANY
-- mouse-enabled frame over one swallows the click — classically an addon that
-- enabled the mouse on a full-screen frame like UIErrorsFrame. Indistinguishable
-- from a too-small click box, so the overlay names whatever is under the cursor.
-- Printed only on change and time-limited, or a cursor on a boundary is two
-- lines of chat a frame.
--
-- Reaches less than it used to, now that the caller's hover test is the mouseover
-- TOKEN rather than a cursor-in-rect test (see unitIsHovered): a frame that
-- blocks world hit-testing outright also stops the token being set, so this can't
-- fire for it. What it still catches is the token coming from the unit's 3D model
-- while a frame covers the plate itself — same finding, reached from the side.
local lastFocusKey, lastFocusAt = nil, 0
local FOCUS_REPORT_INTERVAL = 2

local mouseFocusFrame = addon.GetMouseFocusFrame

local function reportMouseFocus()
    local focus = mouseFocusFrame()
    local key = tostring(focus)
    if key == lastFocusKey then return end
    local now = GetTime()
    if now - lastFocusAt < FOCUS_REPORT_INTERVAL then return end
    lastFocusKey, lastFocusAt = key, now
    if focus and focus ~= WorldFrame then
        local name = (focus.GetName and focus:GetName()) or "an unnamed frame"
        debugPrint(("this unit is your mouseover, but |cffff4040%s|r is over its plate and takes the mouse — that frame is eating the click.")
            :format(name))
    end
end

-- This client pairs the setter with GetNamePlateHitTestInsets, so the overlay can
-- draw where clicks actually land. Insets are per-type and the type follows the
-- unit, so a plate with no unit reads as Friendly.
--
-- The returns need sanitising: pcall protects the CALL, not what comes back, and
-- this client hands out "secret values" that survive being stored then throw the
-- moment anything does arithmetic on or compares them. Plater carries
-- issecretvalue() checks for the same reason.
local function safeNumber(v)
    if issecretvalue and issecretvalue(v) then return nil end
    local ok, n = pcall(tonumber, v)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- The same restricted-region wall the hover test hits: measuring a base plate can
-- throw outright rather than return a number. nil means "the client won't say",
-- which is a different answer from 0 and has to stay tellable apart from it.
local function safeSize(frame)
    local ok, w, h = pcall(function() return frame:GetWidth(), frame:GetHeight() end)
    if not ok then return nil end
    return safeNumber(w), safeNumber(h)
end

function Hit.insetsFor(base)
    local mgr = C_NamePlateManager
    if not (mgr and mgr.GetNamePlateHitTestInsets and Enum and Enum.NamePlateType) then
        return nil
    end
    local f = plates[base]
    local unit = f and f.unit
    local hostile = unit and UnitCanAttack("player", unit)
    local kind = hostile and Enum.NamePlateType.Enemy or Enum.NamePlateType.Friendly
    local ok, rl, rr, rt, rb = pcall(mgr.GetNamePlateHitTestInsets, kind)
    if not ok then return nil end

    local l, r, t, b = safeNumber(rl), safeNumber(rr), safeNumber(rt), safeNumber(rb)
    if not (l and r and t and b) then return nil end
    return l, r, t, b, hostile and "enemy" or "friendly"
end

-- The getter reads back what was ASKED for, not what landed. Blizzard documents
-- the hit area as clamped to the plate rect, so an expanding (negative) side is
-- drawn as zero — drawn raw, a big stretch covers the screen in green. A crop that meets in the middle leaves nothing
-- clickable at all, which is what click-through is. The fallback size is for a
-- plate the client won't let us measure: only a click-through crop clears it.
function Hit.effective(base, l, r, t, b)
    l, r, t, b = math.max(l, 0), math.max(r, 0), math.max(t, 0), math.max(b, 0)
    local w, h = safeSize(base)
    local empty = l + r >= (w or Hit.CLICK_THROUGH)
               or t + b >= (h or Hit.CLICK_THROUGH)
    return l, r, t, b, empty
end

-- Keyed off the "mouseover" unit token for exactly the reason spelled out above
-- updateHover: the overlay is parented to the restricted base plate, where every
-- position-measurement API is blocked. `parent:IsMouseOver()` threw "Can't
-- measure restricted regions" once per plate per frame and took /denp click down
-- with it — and asking our own overlay instead fails the same way, since its rect
-- is anchored to the base.
--
-- So yellow means "the client considers this unit moused over", NOT "the cursor
-- is geometrically inside the outline". Weaker, but for a click box arguably the
-- more useful of the two: it says whether the client agrees your cursor is on the
-- unit at that spot, which is the question being asked. The token also lights up
-- when you point at the unit's 3D model, so it's the reading NEAR THE PLATE that
-- means anything.
local function unitIsHovered(base)
    if not UnitExists("mouseover") then return false end
    local f = plates[base]
    return (f and f.unit and UnitIsUnit(f.unit, "mouseover")) and true or false
end

local function clickBoxOverlay(base)
    local o = base.drievClickBox
    if o then return o end

    o = CreateFrame("Frame", nil, base)
    o:SetAllPoints(base)
    -- Clear of everything the module draws: the target's plate is lifted
    -- TARGET_RAISE above the highest base on screen, and a plate's top sits 8 above
    -- its own level again.
    o:SetFrameLevel((base:GetFrameLevel() or 0) + TARGET_RAISE + 20)

    local fill = o:CreateTexture(nil, "OVERLAY", nil, 6)
    fill:SetTexture(WHITE)
    fill:SetAllPoints(o)
    o.fill = fill

    -- The plate's own border helpers, so the outline is pixel-snapped and sits just
    -- OUTSIDE the rect — the last row of pixels inside it is still click box.
    o.edge = createBorder(o, 7)
    layoutBorder(o.edge, o, 1, 0)

    o:SetScript("OnUpdate", function(self)
        local parent = self:GetParent()

        -- Re-anchored only when the insets actually change: they're per-type and
        -- effectively static, and this runs per plate per frame.
        local l, r, t, b = Hit.insetsFor(parent)
        if l and (l ~= self.il or r ~= self.ir or t ~= self.it or b ~= self.ib) then
            self.il, self.ir, self.it, self.ib = l, r, t, b
            local el, er, et, eb, empty = Hit.effective(parent, l, r, t, b)
            self.empty = empty
            self:ClearAllPoints()
            if empty then
                -- Nothing to outline, and anchors that cross over would only make
                -- an inside-out rect; the alpha below keeps it off screen.
                self:SetAllPoints(parent)
            else
                -- Positive crops inwards, so the top-left corner moves in by (l, t)
                -- and the bottom-right by (r, b).
                self:SetPoint("TOPLEFT",     parent, "TOPLEFT",      el, -et)
                self:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -er,  eb)
            end
        end
        -- Hidden by alpha rather than Hide(), which would stop this OnUpdate
        -- noticing the toggle being switched back off.
        self:SetAlpha(self.empty and 0 or 1)

        local over = unitIsHovered(parent)
        local cr, cg = over and 1 or 0, over and 0.85 or 1
        self.fill:SetVertexColor(cr, cg, 0, over and 0.20 or 0.08)
        paintBorder(self.edge, cr, cg, 0, 1)
        if over then reportMouseFocus() end
    end)

    base.drievClickBox = o
    return o
end

local function setClickDebug(shown)
    clickDebugShown = shown and true or false
    for base in pairs(plates) do
        if clickDebugShown then
            clickBoxOverlay(base):Show()
        elseif base.drievClickBox then
            base.drievClickBox:Hide()
        end
    end
end

-- ── Click pad overlay ────────────────────────────────────────────────────────
-- Different question from /denp click, so a different overlay: that one asks
-- "where does the client take a click", this one asks "how much of the plate rect
-- is padding rather than bar" — which is the number that also sets how far apart
-- stacked plates sit, and the one you're tuning on the settings page.
--
-- Four textures covering exactly plate rect MINUS bar, once each: top and bottom
-- run the full width (so they own the corners), left and right only the bar's
-- height. Anchored rather than sized — the bar lives in a scaled frame and the
-- plate rect doesn't, and a cross-frame anchor resolves in screen space across
-- that difference, the same thing `deco` relies on. That also means the bands
-- re-fit themselves when the pad, the bar size or the scale changes, with nothing
-- to recompute.
local function padOverlay(base)
    local o = base.drievPadBox
    if o then return o end

    -- No bar to measure the pad against: a plate that has never held a unit has
    -- no frame of ours yet, and NAME_PLATE_UNIT_ADDED will come back through here.
    local f = plates[base]
    if not (f and f.health) then return nil end

    o = CreateFrame("Frame", nil, base)
    o:SetAllPoints(base)   -- the RAW plate rect, uncropped: what the pad produces
    -- One under the click box overlay, so running both at once layers the same way
    -- every time: the hit-area outline reads over the shaded pad, not through it.
    o:SetFrameLevel((base:GetFrameLevel() or 0) + TARGET_RAISE + 19)

    local h = f.health

    -- The four bands span from the plate rect's edge to the bar's, so a NEGATIVE
    -- pad — rect inside the bar — collapses them to nothing and only the cyan
    -- outline below is left. That reads correctly rather than wrongly: there is no
    -- slack to shade, and the outline is then sitting inside the bar showing you
    -- exactly that.
    local function band()
        local t = o:CreateTexture(nil, "OVERLAY", nil, 5)
        t:SetTexture(WHITE)
        -- Cyan, so it can't be confused with /denp click's green/yellow if both
        -- are up at once.
        t:SetVertexColor(0.2, 0.8, 1, 0.30)
        return t
    end

    local top = band()
    top:SetPoint("TOPLEFT",  o, "TOPLEFT")
    top:SetPoint("TOPRIGHT", o, "TOPRIGHT")
    top:SetPoint("BOTTOM",   h, "TOP")

    local bottom = band()
    bottom:SetPoint("BOTTOMLEFT",  o, "BOTTOMLEFT")
    bottom:SetPoint("BOTTOMRIGHT", o, "BOTTOMRIGHT")
    bottom:SetPoint("TOP",         h, "BOTTOM")

    local left = band()
    left:SetPoint("LEFT",   o, "LEFT")
    left:SetPoint("RIGHT",  h, "LEFT")
    left:SetPoint("TOP",    h, "TOP")
    left:SetPoint("BOTTOM", h, "BOTTOM")

    local right = band()
    right:SetPoint("RIGHT",  o, "RIGHT")
    right:SetPoint("LEFT",   h, "RIGHT")
    right:SetPoint("TOP",    h, "TOP")
    right:SetPoint("BOTTOM", h, "BOTTOM")

    -- The plate rect's own edge, so the outer boundary of the pad is a line rather
    -- than wherever the tint fades out against the world behind it.
    o.edge = createBorder(o, 7)
    layoutBorder(o.edge, o, 1, 0)
    paintBorder(o.edge, 0.2, 0.8, 1, 1)

    base.drievPadBox = o
    return o
end

-- 0 is off, otherwise the time it comes down at. One value rather than a shown
-- flag alongside a deadline, so the two can't disagree about whether it's up.
local padDebugUntil = 0

local function setPadDebug(until_)
    padDebugUntil = until_ or 0
    local on = padDebugUntil > GetTime()
    for base in pairs(plates) do
        if on then
            local o = padOverlay(base)
            if o then o:Show() end
        elseif base.drievPadBox then
            base.drievPadBox:Hide()
        end
    end

    if on then
        local deadline = padDebugUntil
        C_Timer.After(padDebugUntil - GetTime(), function()
            -- Only the run that scheduled this may take it down. Pressing the
            -- button again mid-window moves the deadline, and every plate that
            -- appears while it's up schedules one of these too — all of them fire,
            -- and this is what makes the stale ones no-ops instead of cutting the
            -- window short.
            if padDebugUntil == deadline then setPadDebug(0) end
        end)
    end
end

refreshClickDebug = function()
    if clickDebugShown then setClickDebug(true) end
    -- Re-run through setPadDebug rather than shown-checked here: a plate that
    -- entered the pool mid-window needs its overlay built, and the deadline is
    -- already carried in padDebugUntil.
    if padDebugUntil > GetTime() then setPadDebug(padDebugUntil) end
end

-- Seconds the settings page's button runs for, and the default for the command.
local PAD_SHOW_SECONDS = 10

-- Returns the seconds it will run for, so the caller can say so without the two
-- of them carrying separate copies of the number.
function NP.ShowClickPadArea(seconds)
    -- Clamped rather than trusted: a "show it for N seconds" call that was handed
    -- 0 or a negative would hide the thing it was asked to show, and the caller
    -- would still be told it was up.
    seconds = math.min(300, math.max(1, tonumber(seconds) or PAD_SHOW_SECONDS))
    setPadDebug(GetTime() + seconds)
    return seconds
end

local function cvarStr(name)
    local ok, v = pcall(GetCVar, name)
    if not ok or v == nil then return name .. "=n/a" end
    return name .. "=" .. tostring(v)
end

-- Base plates print "?" for their unit surprisingly often: namePlateUnitToken is
-- set by Blizzard's driver, not the client, so a plate can be styled before that
-- field appears. Ours is reliable, since attach() put the frame there.
local function plateUnit(base)
    local f = plates[base]
    return base.namePlateUnitToken
        or (f and f.unit)
        or (base.UnitFrame and base.UnitFrame.unit)
        or "?"
end

local function dumpPlate(i, base, w, h)
    local bw, bh = base:GetWidth() or 0, base:GetHeight() or 0
    local mismatch = math.abs(bw - w) > 0.5 or math.abs(bh - h) > 0.5
    debugPrint(("|cffffff00%d|r %s (%s) — rect %.1f x %.1f, scale %.2f%s")
        :format(i, plateUnit(base), base:GetName() or "unnamed", bw, bh, base:GetScale() or 1,
            mismatch and ("  |cffff4040<- we set %d x %d|r"):format(w, h) or ""))

    -- Per side, in screen pixels, from the real edges rather than the widths: a
    -- width comparison averages the sides and can't see a hit area that is the right
    -- SIZE but off-centre.
    local f = plates[base]
    if f and f:IsShown() then
        local bs, fs = base:GetEffectiveScale(), f:GetEffectiveScale()
        local hitL, hitR = (base:GetLeft() or 0) * bs, (base:GetRight() or 0) * bs
        local hitT, hitB = (base:GetTop() or 0) * bs, (base:GetBottom() or 0) * bs

        local l, r, t, b, kind = Hit.insetsFor(base)
        local empty = false
        if l then
            -- Printed as read, measured as landed: the raw numbers say what was
            -- asked for, the clamped ones where the edges really are.
            local el, er, et, eb
            el, er, et, eb, empty = Hit.effective(base, l, r, t, b)
            -- The insets are in plate units, so they scale with the plate.
            hitL, hitR = hitL + el * bs, hitR - er * bs
            hitT, hitB = hitT - et * bs, hitB + eb * bs
            debugPrint(("    hit insets (%s): L%.1f R%.1f T%.1f B%.1f%s"):format(kind, l, r, t, b,
                empty and "  |cffffff00click-through — this plate takes no clicks|r" or ""))
        else
            debugPrint("    hit insets: |cffff4040unreadable|r — box below is the raw plate rect")
        end

        -- A click-through plate has no hit edge to measure the bar against.
        if not empty then
            local barL, barR = (f:GetLeft() or 0) * fs, (f:GetRight() or 0) * fs
            local gapL, gapR = barL - hitL, hitR - barR
            -- Shifting the hit area right by d lifts gapR by d and drops gapL by d,
            -- so half their difference is the shift and its sign is the direction.
            local shift = (gapR - gapL) / 2
            debugPrint(("    gap to hit edge: left %.1fpx, right %.1fpx%s")
                :format(gapL, gapR,
                    math.abs(shift) > 0.5
                        and ("  |cffff4040hit area sits %.1fpx to the %s of the bar|r")
                            :format(math.abs(shift), shift > 0 and "right" or "left")
                        or ""))
            local barT, barB = (f:GetTop() or 0) * fs, (f:GetBottom() or 0) * fs
            debugPrint(("    vertical gap: %.1fpx above the bar, %.1fpx below")
                :format(hitT - barT, barB - hitB))

            if gapL < 0 or gapR < 0 then
                debugPrint("    |cffff4040the bar sticks out past the hit area on at least one side|r")
            end
        end
    end

    -- Only when it's there: on 11509 it never is, and a "not on this frame" line
    -- per plate is just noise now that the newer inset API is being read above.
    if base.GetPreferredInsets then
        local ok, l, r, t, b = pcall(base.GetPreferredInsets, base)
        if ok and tonumber(l) then
            debugPrint(("    Blizzard's preferred insets: L%.0f R%.0f T%.0f B%.0f")
                :format(l, r or 0, t or 0, b or 0))
        end
    end
end

local function dumpClickArea()
    local w, h, barW, barH = computePlateSize()
    if not w then
        debugPrint("Couldn't derive a plate size — settings aren't loaded yet.")
        return
    end

    debugPrint(("client %s, UI scale %.3f, combat %s")
        :format(tostring(select(4, GetBuildInfo())), uiScale(),
            InCombatLockdown() and "|cffff4040YES (writes are refused)|r" or "no"))
    debugPrint(("widest bar covers %.1f x %.1f plate units -> asking for %d x %d")
        :format(barW, barH, w, h))

    -- Which of the size API exists here, and what the last real attempt did with it.
    -- A "missing" line for SetNamePlateSize vs the per-type ones is the whole
    -- question of which API generation this client listens to.
    local parts = {}
    for _, fn in ipairs(SIZE_SETTERS) do
        table.insert(parts, fn:gsub("SetNamePlate", "") .. "="
            .. (C_NamePlate[fn] and "yes" or "|cffff4040MISSING|r"))
    end
    debugPrint("size api: " .. table.concat(parts, " "))

    if lastSizeReport then
        local r = {}
        for _, c in ipairs(lastSizeReport.calls) do
            if c.missing then
                -- already covered by the api line above
            elseif c.ok then
                table.insert(r, c.name:gsub("SetNamePlate", "") .. " ok")
            else
                table.insert(r, "|cffff4040" .. c.name:gsub("SetNamePlate", "") .. " ERR: "
                    .. tostring(c.err) .. "|r")
            end
        end
        debugPrint(("last apply (%d x %d): %s"):format(lastSizeReport.w, lastSizeReport.h,
            #r > 0 and table.concat(r, ", ") or "nothing to call"))
    else
        debugPrint("|cffff4040applyPlateSizes has never run|r — it bails in combat and on a disabled module.")
    end

    if lastInsetReport and #lastInsetReport > 0 then
        local r = {}
        for _, c in ipairs(lastInsetReport) do
            table.insert(r, c.missing and ("|cffff4040" .. c.name .. " no such type|r")
                or (c.ok and (c.name .. " ok")
                or ("|cffff4040" .. c.name .. " ERR: " .. tostring(c.err) .. "|r")))
        end
        debugPrint("insets zeroed: " .. table.concat(r, ", "))
    else
        debugPrint("|cffff4040no inset API was called|r — nothing is stopping the client cropping the hit area.")
    end

    -- Listed rather than probed by name: this is the generation that replaced the
    -- one that vanished, so read what it offers off the client instead of guessing.
    debugPrint("driver: UpdateNamePlateOptions="
        .. ((NamePlateDriverFrame and NamePlateDriverFrame.UpdateNamePlateOptions) and "yes" or "MISSING")
        .. " UpdateInsetsForType="
        .. ((NamePlateDriverFrame and NamePlateDriverFrame.UpdateInsetsForType) and "yes" or "MISSING")
        .. " hooked=" .. tostring(sizeHookInstalled))

    if C_NamePlateManager then
        local fns = {}
        for k, v in pairs(C_NamePlateManager) do
            if type(v) == "function" then table.insert(fns, k) end
        end
        table.sort(fns)
        debugPrint("C_NamePlateManager: " .. (#fns > 0 and table.concat(fns, " ") or "no functions"))
    end
    if Enum and Enum.NamePlateType then
        local kinds = {}
        for k, v in pairs(Enum.NamePlateType) do table.insert(kinds, k .. "=" .. tostring(v)) end
        table.sort(kinds)
        debugPrint("Enum.NamePlateType: " .. table.concat(kinds, " "))
    end

    -- Only the ones this client actually has: the old NamePlate*Scale names are
    -- gone here, and a wall of "n/a" hides the ones that do mean something.
    local cv = {}
    for _, name in ipairs({ "NamePlateHorizontalScale", "NamePlateVerticalScale",
                            "nameplateGlobalScale", "nameplateLargerScale",
                            "nameplateMinScale", "nameplateMaxScale",
                            "nameplateSelectedScale", "nameplateMotion",
                            "nameplateSelectedAlpha", "nameplateNotSelectedAlpha",
                            "nameplateMinAlpha", "nameplateMaxAlpha" }) do
        local s = cvarStr(name)
        if not s:find("=n/a", 1, true) then table.insert(cv, s) end
    end
    debugPrint("cvars: " .. (#cv > 0 and table.concat(cv, " ") or "none of the expected names exist"))

    -- GetNamePlates only returns what's on screen, which is the honest sample:
    -- pooled plates are resized as they're shown.
    local list = C_NamePlate.GetNamePlates() or {}
    if #list == 0 then
        debugPrint("No nameplates on screen — get something in view and run this again.")
        return
    end
    -- pcall'd per plate: this reads values straight off the client, and one that
    -- turns out not to be a plain number takes the whole dump down with it (see
    -- safeNumber). Reporting the error beats printing nothing.
    for i, base in ipairs(list) do
        local ok, err = pcall(dumpPlate, i, base, w, h)
        if not ok then
            debugPrint(("|cffff4040plate %d: dump failed|r — %s"):format(i, tostring(err)))
        end
    end
end

-- The default (nil) stretches enemy plates by their own size and leaves friendly
-- ones as Blizzard made them; see the hitInset comment. This stays so a client
-- clamping differently can be dialled in live rather than needing a rebuild, and
-- `auto` puts the default back.
local function setHitInset(raw)
    local auto = raw == "auto"
    local n = tonumber(raw)
    if not (n or auto) then
        local now = hitInset and tostring(hitInset)
            or ("auto: enemy %d x %d, friendly 0"):format(-(Hit.plateW or 0), -(Hit.plateH or 0))
        debugPrint(("hit inset is %s. Usage: /denp inset <number> or auto — negative expands the hit area, positive crops it, auto is the default.")
            :format(now))
        return
    end
    if InCombatLockdown() then
        debugPrint("|cffff4040In combat|r — the client refuses inset writes.")
        return
    end

    hitInset = n
    clearClickInsets()

    local applied = {}
    for _, c in ipairs(lastInsetReport or {}) do
        table.insert(applied, c.name .. (c.ok and " ok" or " FAILED"))
    end
    debugPrint(("hit inset set to %s: %s"):format(auto and "auto" or (n .. " on all four sides"),
        table.concat(applied, ", ")))
    debugPrint("Now try clicking the far left and right ends of a health bar.")
end

-- The pad is invisible, in WorldFrame's coordinate space rather than the bar's,
-- and it decides two things at once: how far off a thin bar a click still lands,
-- and — through the plate height — how far apart stacked plates sit. Printing it
-- alongside the rect it produces and the resulting stacking gap is what makes
-- those two separable.
--
-- Reads and writes general.clickPadX/Y, the same keys the settings page drives:
-- one source of truth, so dialling it in here and then opening the page doesn't
-- show two different answers.
local function showClickPad(rawX, rawY)
    local d = cfg()
    local g = d and d.general
    if not g then
        debugPrint("no profile loaded yet — try again once you're in the world.")
        return
    end

    local x, y = tonumber(rawX), tonumber(rawY)
    if x or y then
        if InCombatLockdown() then
            debugPrint("|cffff4040In combat|r — the client refuses plate geometry writes.")
            return
        end
        -- Written raw; clickPad() is what floors and clamps, so the slash command
        -- and the settings page can't disagree about what a stored value means.
        if x then g.clickPadX = x end
        if y then g.clickPadY = y end
        applyPlateSizes()
    end

    local padX, padY = clickPad(g)
    debugPrint(("click pad is |cffffff00%d|r x |cffffff00%d|r (default %d x %d)")
        :format(padX, padY, CLICK_PAD_X_DEFAULT, CLICK_PAD_Y_DEFAULT))
    local offY = math.floor(tonumber(g.clickOffsetY) or 0)
    debugPrint(("offset Y |cffffff00%d|r: %.1f of the Y pad above the bar, %.1f below")
        :format(offY, padY / 2 + offY, padY / 2 - offY))

    local w, h, barW, barH = computePlateSize()
    if w then
        debugPrint(("widest bar %.1f x %.1f  ->  plate rect %d x %d"):format(barW, barH, w, h))

        if g.stacking then
            local overlap = (tonumber(g.overlapV) or 110) / 100
            debugPrint(("stacking: %d x %.0f%% vertical spacing = |cffffff00%.1f|r apart, of which %d is pad and %.1f is bar")
                :format(h, overlap * 100, h * overlap, padY, barH))
        else
            debugPrint("stacking is off, so the height only sets the click box.")
        end
    else
        debugPrint("no plate size to report — the module is off, or no unit type has a width.")
    end

    debugPrint("Usage: /denp clickpad <x> <y> — saved to the profile, same as General > Engine > Click box padding. Lower Y stacks plates tighter; too low and clicks just off a thin bar stop landing. Negative is allowed and takes the box inside the bar; the rect itself stops at 1x1.")
end

-- The decisive test the dump alone can't do: measure, re-apply, measure again.
-- If the rect doesn't move, the setters aren't being honoured on this client. If
-- it moves and then drifts back, something is overwriting us afterwards.
local function testApply()
    if InCombatLockdown() then
        debugPrint("|cffff4040In combat|r — the client refuses plate geometry writes, so this would prove nothing.")
        return
    end

    local list = C_NamePlate.GetNamePlates() or {}
    if #list == 0 then
        debugPrint("No nameplates on screen — get something in view and run this again.")
        return
    end

    -- Probed once up front rather than per plate: they're all the same kind of
    -- frame, so if one refuses to be measured they all will, and the whole point
    -- of this command is the before/after comparison. Better to say it can't be
    -- done than to print a confident 0 x 0 -> 0 x 0.
    if not safeSize(list[1]) then
        debugPrint("this client won't let an addon measure a base plate (restricted region), so before/after can't be compared. |cffdddddd/denp clickpad|r still shows the size being ASKED for — whether it landed can't be read back.")
        return
    end

    local before = {}
    for i, base in ipairs(list) do
        local bw, bh = safeSize(base)
        before[i] = { bw or 0, bh or 0 }
    end

    applyPlateSizes()

    local w, h = computePlateSize()
    for i, base in ipairs(list) do
        local aw, ah = safeSize(base)
        aw, ah = aw or 0, ah or 0
        local moved    = math.abs(aw - before[i][1]) > 0.5 or math.abs(ah - before[i][2]) > 0.5
        local atTarget = math.abs(aw - (w or 0)) <= 0.5 and math.abs(ah - (h or 0)) <= 0.5

        -- "Unchanged" alone means nothing: a plate already the right size is supposed to
        -- stay put. Only unchanged AND wrong is a failure — the distinction the first
        -- version of this got backwards.
        local verdict
        if atTarget then
            verdict = moved and "|cff40ff40landed|r" or "|cff40ff40already correct|r"
        elseif moved then
            verdict = "|cffff4040moved, but not to what we asked for|r"
        else
            verdict = "|cffff4040unchanged and wrong — the setters did nothing|r"
        end

        debugPrint(("|cffffff00%d|r %s: %.1f x %.1f -> %.1f x %.1f  %s")
            :format(i, plateUnit(base), before[i][1], before[i][2], aw, ah, verdict))
    end
    debugPrint("Run this again in a few seconds: if it drifts back, something re-sizes plates after us.")
end

-- The armor gradient's test band, toggled from inside the dungeon it is for
-- rather than from a settings window you'd have to leave the pull to open.
-- A method on the Armor table rather than a local of its own, for the reason
-- given where that table is declared; it lives down here because it is a slash
-- command, and it needs debugPrint and NP.refresh, both of which are.
function Armor.toggleTest()
    local d = cfg()
    local a = d and d.armor
    if not a then return end

    a.testMode = not a.testMode
    NP.refresh()

    if not a.testMode then
        debugPrint("Armor test mode off. Mobs are back to the armor figures the list gives them, which for most of them is none.")
        return
    end

    debugPrint(("Armor test mode ON: every mob level %d-%d now counts as %d armor, whatever it really has. Five sunders (%d) is %d%% of the way along the gradient.")
        :format(tonumber(a.testMinLevel) or 0, tonumber(a.testMaxLevel) or 0,
                tonumber(a.testArmor) or 0, (tonumber(a.sunderPerStack) or 0) * 5,
                math.min(100, math.floor((tonumber(a.sunderPerStack) or 0) * 5
                    / math.max(1, tonumber(a.testArmor) or 1) * 100 + 0.5))))

    -- What it is for can't happen with either of these in the way, and both are
    -- switches on another window: say so here rather than let it look broken.
    if not a.enabled then
        debugPrint("Debuff coloring itself is switched off, so nothing will change colour yet — Nameplates > Coloring > Debuffs.")
    elseif d.threat and d.threat.enabled then
        debugPrint("Threat coloring is on, and the two are one or the other — switch it off on Nameplates > Coloring > Threat.")
    end
end

-- `/denp targetlog`: one chat line per target change, saying what changed it.
-- Built for "a click on empty screen targeted a friendly nowhere near the
-- cursor": the answer is in which of these it was —
--   a frame under the cursor that targets a unit when clicked (its name and unit
--   are printed), a key or macro (no mouse button in the last half second),
--   or a world click. A world click on the unit you're mousing over is the game
--   reading their plate or body under the cursor; on anyone else it isn't.
-- Its own frame, so it works with the module switched off (the case worth
-- comparing against). Built inside a function because this file's main chunk
-- is at Lua's 200-local cap: even a do-block's locals count against it.
function NP.SetupTargetLog()
    local CLICK_WINDOW = 0.5
    local lastButton, lastButtonAt, lastButtonDir
    -- What the game had under the cursor when a button last went DOWN. A held
    -- left button turns the camera and hides the cursor, and a click on the world
    -- targets on release, so by the target change both readings below can say
    -- nothing. The unit the click selects is the one under the cursor at press.
    local pressAt, pressMouseover, pressUnder

    local function frameLabel(frame)
        if not frame then return "nothing" end
        if frame == WorldFrame then return "WorldFrame (the game world)" end
        local ok, forbidden = pcall(frame.IsForbidden, frame)
        if not ok or forbidden then return "a locked Blizzard frame" end
        local name = frame:GetName()
            or (frame.GetDebugName and frame:GetDebugName())
            or "an unnamed frame"
        -- A secure unit button's whole job is targeting this on click.
        local okU, unit = pcall(frame.GetAttribute, frame, "unit")
        if okU and type(unit) == "string" and unit ~= "" then
            name = ("%s |cffff4040(targets \"%s\" when clicked)|r"):format(name, unit)
        end
        return name
    end

    local function describeTarget()
        if not UnitExists("target") then return "|cff808080cleared|r" end
        local bits = {}
        table.insert(bits, UnitCanAttack("player", "target") and "hostile"
            or UnitIsFriend("player", "target") and "friendly" or "neutral")
        table.insert(bits, UnitIsPlayer("target") and "player" or "NPC")
        if UnitInRaid("target") then table.insert(bits, "in your raid")
        elseif UnitInParty("target") then table.insert(bits, "in your party") end
        -- A friendly with a plate here means the "friendly plates off" setting
        -- isn't what the client is doing. Forbidden = Blizzard's locked plate.
        local plate = C_NamePlate.GetNamePlateForUnit("target")
        local locked = not plate and C_NamePlate.GetNamePlateForUnit("target", true)
        table.insert(bits, plate and "has a nameplate"
            or locked and "has a locked Blizzard nameplate" or "no nameplate")
        return ("|cffffd200%s|r (%s)"):format(UnitName("target") or "?", table.concat(bits, ", "))
    end

    local function snapshotPress()
        pressAt = GetTime()
        if UnitExists("mouseover") then
            local plate = C_NamePlate.GetNamePlateForUnit("mouseover")
            local locked = not plate and C_NamePlate.GetNamePlateForUnit("mouseover", true)
            pressMouseover = ("%s (%s, %s)"):format(UnitName("mouseover") or "?",
                UnitCanAttack("player", "mouseover") and "hostile" or "friendly",
                plate and "has a nameplate" or locked and "has a locked Blizzard nameplate" or "no nameplate")
        else
            pressMouseover = "nobody"
        end
        pressUnder = frameLabel(mouseFocusFrame())
    end

    local function onTargetChanged()
        -- Printed whatever its age: a long camera drag ends in a mouse-up that can
        -- land either side of the target change.
        local cause
        if not lastButtonAt then
            cause = "no mouse click seen yet"
        else
            local age = GetTime() - lastButtonAt
            cause = ("last mouse: %s %s %.2fs ago"):format(lastButton, lastButtonDir, age)
            if age > CLICK_WINDOW and not IsMouseButtonDown() then
                cause = cause .. " |cffff4040(so a key or macro did it)|r"
            end
        end
        -- Every frame under the cursor, front-most first, where the client says.
        local under = {}
        local foci = GetMouseFoci and GetMouseFoci()
        if foci and #foci > 0 then
            for i = 1, math.min(#foci, 3) do table.insert(under, frameLabel(foci[i])) end
        else
            table.insert(under, frameLabel(mouseFocusFrame()))
        end
        local mo
        if not UnitExists("mouseover") then
            mo = "nobody"
        elseif UnitExists("target") and UnitIsUnit("target", "mouseover") then
            mo = "the new target"
        else
            mo = UnitName("mouseover") or "?"
        end
        debugPrint(("Target -> %s"):format(describeTarget()))
        debugPrint(("    %s - under mouse: %s - mouseover: %s%s")
            :format(cause, table.concat(under, ", "), mo,
                    InCombatLockdown() and " - in combat" or ""))
        if pressAt then
            debugPrint(("    at the last press (%.2fs ago): mouseover: %s - under mouse: %s")
                :format(GetTime() - pressAt, pressMouseover, pressUnder))
        end
    end

    local function enabled()
        local d = cfg()
        return d and d.general and d.general.targetLog
    end

    local log = CreateFrame("Frame")
    log:RegisterEvent("PLAYER_LOGIN")
    log:RegisterEvent("PLAYER_TARGET_CHANGED")
    -- Not on every build; without them "cause" can't tell a click from a key.
    pcall(log.RegisterEvent, log, "GLOBAL_MOUSE_DOWN")
    pcall(log.RegisterEvent, log, "GLOBAL_MOUSE_UP")
    log:SetScript("OnEvent", function(_, event, arg1)
        if event == "GLOBAL_MOUSE_DOWN" or event == "GLOBAL_MOUSE_UP" then
            lastButton, lastButtonAt = arg1 or "mouse", GetTime()
            lastButtonDir = event == "GLOBAL_MOUSE_DOWN" and "down" or "up"
            -- Every click, so it is guarded: an error here would be a popup per click.
            if event == "GLOBAL_MOUSE_DOWN" and enabled() then pcall(snapshotPress) end
        elseif not enabled() then
            return
        elseif event == "PLAYER_TARGET_CHANGED" then
            local ok, err = pcall(onTargetChanged)
            if not ok then debugPrint("target log failed: " .. tostring(err)) end
        elseif event == "PLAYER_LOGIN" then
            debugPrint("Target log is ON — every target change prints here. /denp targetlog turns it off.")
        end
    end)

    function NP.ToggleTargetLog()
        local d = cfg()
        if not (d and d.general) then return end
        d.general.targetLog = not d.general.targetLog
        debugPrint(d.general.targetLog
            and "Target log ON, and it stays on across reloads. Every target change prints the new target, the last mouse click, and what was under the cursor. /denp targetlog again to stop."
            or  "Target log off.")
    end
end
NP.SetupTargetLog()

-- Guarded: a module folder updated ahead of core would otherwise error at load
-- over a listing, which is the least important thing this file does.
if addon.RegisterSlash then
    addon.RegisterSlash("Nameplates", {
        { "/denp help",             "this list (also /drievnameplates)" },
        { "/denp click",            "outline the hit area on every nameplate" },
        { "/denp dump",             "print the click box measurements and API surface" },
        { "/denp apply",            "re-apply the plate size and report whether it moved",
          changes = { "The client's nameplate size and click insets (re-sent)" },
          note    = "Nothing saved: re-sends what the Nameplates settings already ask for." },
        { "/denp inset <n>/auto",   "set the hit-test inset live (negative expands)",
          changes = { "Nameplate hit-test insets (client API, not a CVar)" },
          note    = "Live only, nothing saved: replaces the automatic inset that follows Nameplates > General > Engine > Click box padding until /denp inset auto or a reload. Click through friendly nameplates still wins on friendly plates." },
        { "/denp clickpad [x] [y]", "show or set the click padding around the bar, and what it does to stacking",
          changes = { "Nameplates > General > Engine > Click box padding X",
                      "Nameplates > General > Engine > Click box padding Y" },
          note    = "Saved to your profile. Without numbers it only reports." },
        { "/denp padbox [secs]",    "shade that padding on every nameplate on screen for 10 seconds" },
        { "/denp armortest",        "flat armor on low-level mobs, so the debuff gradient can be watched in the Stockades",
          changes = { "Nameplates > Coloring > Debuffs > Treat a level range as fixed armor" },
          note    = "Toggles it on or off. Saved to your profile." },
        { "/denp targetlog",        "print every target change and what caused it (stays on across reloads)",
          changes = { "Nameplates target log (no settings page control)" },
          note    = "Saved to your profile, so it stays on across reloads until run again." },
    })
end

SLASH_DRIEVNAMEPLATES1 = "/denp"
SLASH_DRIEVNAMEPLATES2 = "/drievnameplates"
SlashCmdList["DRIEVNAMEPLATES"] = function(msg)
    local raw = strtrim(msg or "")
    local cmd, arg = raw:match("^(%S*)%s*(.-)$")
    cmd = strlower(cmd or "")
    if cmd == "inset" then
        setHitInset(arg)
    elseif cmd == "clickpad" or cmd == "pad" then
        -- Both optional and independent: "/denp clickpad" reports, and a lone
        -- number sets X only, which is the shape `inset` already taught.
        local x, y = arg:match("^(%S*)%s*(%S*)")
        showClickPad(x, y)
    elseif cmd == "padbox" or cmd == "showpad" then
        local secs = NP.ShowClickPadArea(arg)
        debugPrint(("Click pad shaded on every plate for %.0f seconds — cyan is the padding, the clear gap inside it is the bar. The top and bottom bands are what stacking measures.")
            :format(secs))
    elseif cmd == "click" or cmd == "clickbox" then
        setClickDebug(not clickDebugShown)
        debugPrint(clickDebugShown
            and "Overlay ON. The outline is the hit area as the client reports it, clamped to the plate rect the way the client clamps it, falling back to the raw plate rect when the insets can't be read — so where clicks actually land falling short of the outline is itself the finding. A click-through plate draws no box at all. Yellow means the client agrees you're on that unit: drag the cursor in from outside and the edge where it turns yellow is the real one, wherever the outline is."
            or  "Overlay off.")
    elseif cmd == "dump" then
        dumpClickArea()
    elseif cmd == "apply" then
        testApply()
    elseif cmd == "armortest" or cmd == "armor" then
        Armor.toggleTest()
    elseif cmd == "targetlog" or cmd == "tlog" then
        NP.ToggleTargetLog()
    else
        debugPrint("/denp click            : outline the hit area on every nameplate")
        debugPrint("/denp dump             : print the click box measurements and API surface")
        debugPrint("/denp apply            : re-apply the plate size and report whether it moved")
        debugPrint("/denp inset <n>/auto   : set the hit-test inset live (negative expands)")
        debugPrint("/denp clickpad [x] [y] : show or set the click padding around the bar, and what it does to stacking")
        debugPrint("/denp padbox [secs]    : shade that padding on every nameplate on screen for 10 seconds")
        debugPrint("/denp armortest        : flat armor on low-level mobs, so the debuff gradient can be watched in the Stockades")
        debugPrint("/denp targetlog        : print every target change and what caused it (stays on across reloads)")
    end
end
