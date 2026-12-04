-- GCD module: a scrolling history of everything you cast. Loads only alongside
-- core (## Dependencies), so the shared namespace always exists.
local addon = _G.DrievEssentials
if not addon then return end

local UI = addon.UI

-- ── Why the icons don't bounce ───────────────────────────────────────────────
-- Every icon rides one conveyor, and its position is a pure function of how far
-- that conveyor has run since the icon was placed on it:
--
--     offset = (beltT - spawn) * speed
--
-- `beltT` is a clock of the belt's own, and every icon is measured against it.
-- An icon is never re-derived from the ones around it and never gets a position
-- of its own to catch up on, so the spacing between any two icons is fixed the
-- moment the second one is created.
--
-- That is the whole trick. TrufiGCD scales the speed of each icon by how many
-- are waiting behind it — so the gaps between them stretch and squash and the
-- icons judder sideways. Here, spooling the belt forward moves everything on it
-- by exactly the same amount, which cannot change a single gap.
--
-- So a new cast does not have to wait its turn. It gets the next free slot one
-- step behind the last icon, and the belt is told to cover that ground in
-- `pushTime` instead of a full step's worth of seconds (see `catchUp`). The
-- track visibly shoves over and the newcomer slides in from the near edge,
-- while every icon keeps its exact spacing all the way through.
local WHITE          = "Interface\\Buttons\\WHITE8x8"
local CANCEL_TEXTURE = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_7"
local FALLBACK_ICON  = "Interface\\Icons\\INV_Misc_QuestionMark"
-- Icon art is drawn with a border baked into the edges of the file; cropping
-- that much off each side is the standard "zoomed" look.
local ZOOM           = 0.08
-- How long a newly placed icon takes to reach full opacity. Short enough to
-- still read as instant, long enough that it doesn't pop. Measured from the
-- moment of the cast, not from the icon reaching the track, so a shove that is
-- still in progress doesn't keep the newcomer invisible.
local FADE_IN        = 0.15
-- A shove eases off exponentially rather than running out at a hard edge, so
-- the belt never changes speed abruptly at either end of it. The user's
-- pushTime is the span that covers ~95% of the distance, which is three of
-- these time constants.
local PUSH_TAU_RATIO = 3
-- Two casts of the same spell closer together than this are one cast as far as
-- the display is concerned. Multi-hit abilities and the SUCCEEDED that arrives
-- just before a channel's CHANNEL_START both land inside it.
local DEDUPE         = 0.3
-- Cast far faster than the belt moves and the queue would run minutes behind,
-- so the backlog is capped at this many steps. Past it icons are allowed to
-- overlap rather than fall arbitrarily far behind the cast that made them.
local MAX_BACKLOG    = 6
-- Beyond this many live icons the oldest is dropped. Only reachable with a huge
-- backlog; it exists so a stuck queue can't grow without bound.
local MAX_ACTIVE     = 40

-- ── Spell API ────────────────────────────────────────────────────────────────
-- C_Spell is the 1.15 form; the globals are still there on older builds.
local spellTexture, spellName
if C_Spell and C_Spell.GetSpellTexture then
    spellTexture = function(id) return C_Spell.GetSpellTexture(id) end
else
    spellTexture = function(id) return GetSpellTexture(id) end
end
if C_Spell and C_Spell.GetSpellInfo then
    spellName = function(id)
        local info = C_Spell.GetSpellInfo(id)
        return info and info.name
    end
else
    spellName = function(id) return (GetSpellInfo(id)) end
end

-- ── Settings ─────────────────────────────────────────────────────────────────
local DEFAULTS = {
    enabled      = false,
    -- Travel direction. "left" puts the newest cast on the right-hand end and
    -- walks it left, which is the way a history reads.
    direction    = "left",
    iconSize     = 32,
    iconCount    = 5,     -- how many icons long the track is
    spacing      = 2,     -- px between icons
    -- Seconds an icon takes to travel one step. At the Classic GCD a rotation
    -- cast on every global lands each icon exactly one slot behind the last.
    travel       = 1.5,
    -- Cast quicker than that and the belt spools forward to make room rather
    -- than making the new icon queue up behind the last one — the track shoves
    -- over and the newcomer slides in, in pushTime seconds.
    push         = true,
    pushTime     = 0.12,
    -- Appearance
    zoom         = true,
    border       = true,
    borderSize   = 1,
    borderColor  = { 0, 0, 0 },
    backdrop     = false,
    backdropColor   = { 0.04, 0.04, 0.06 },
    backdropOpacity = 60,
    -- The backdrop is a placement aid more than decoration, so by default it
    -- only exists while there is something on the belt.
    hideEmpty    = true,
    fade         = true,  -- fade an icon out over the last step of its travel
    fadeIn       = true,  -- and in over FADE_IN seconds as it arrives
    opacity      = 100,   -- in combat
    opacityOOC   = 60,    -- out of combat
    hideOOC      = false, -- ...or hide it entirely out of combat
    -- Behaviour
    showCancel   = true,  -- red cross over a cast that was stopped early
    tooltips     = true,
    pauseOnHover = true,
    clickBlock   = true,  -- ctrl+alt click an icon to blocklist that spell
    -- Empty, and nothing but the user ever puts anything in it. Every entry is
    -- therefore theirs, so removing one simply clears the key — there is no
    -- shipped default to survive the next defaults merge.
    blocklist    = {},
    px           = nil,   -- position, absent until first moved
    py           = nil,
}

addon.RegisterDefaults("gcd", DEFAULTS)

-- Makes the block above pickable on its own in the Profiles tab's export,
-- import and copy dialogs.
if addon.RegisterProfileSection then
    addon.RegisterProfileSection({ key = "gcd", label = "GCD Tracker", order = 16,
        settings = { "gcd" } })
end

local function gcdSettings()
    return addon.db and addon.db.settings and addon.db.settings.gcd
end

local function isEnabled()
    local s = gcdSettings()
    return (s and s.enabled) and true or false
end

local EMPTY = {}

local function blocklist()
    local s = gcdSettings()
    return (s and s.blocklist) or EMPTY
end

local function isBlocked(id)
    return blocklist()[id] == true
end

-- Track geometry, all of it derived from the three size settings. The last
-- return is how far an icon travels before it is completely off the far end.
local function geom()
    local s     = gcdSettings() or DEFAULTS
    local size  = s.iconSize  or DEFAULTS.iconSize
    local gap   = s.spacing   or DEFAULTS.spacing
    local count = s.iconCount or DEFAULTS.iconCount
    return s, size, gap, count, size + gap, count * size + (count - 1) * gap
end

local function travelTime()
    return math.max(0.05, (gcdSettings() or DEFAULTS).travel or DEFAULTS.travel)
end

local function pushTau()
    local s = gcdSettings() or DEFAULTS
    return math.max(0.005, (s.pushTime or DEFAULTS.pushTime) / PUSH_TAU_RATIO)
end

-- ── Masque ───────────────────────────────────────────────────────────────────
-- Registration is unconditional, matching Item Rack and the action bars: anyone
-- who doesn't want the icons skinned turns the group off in Masque's own
-- options. The group name is shared across the suite so all of it lists together.
--
-- A skinned button belongs to Masque: it owns the icon's texcoord, size and
-- anchors, and draws its own border. So our own zoom and border are stood down
-- for as long as a skin is attached — see styleIcon.
local masqueGroup

local function getMasqueGroup()
    if masqueGroup ~= nil then return masqueGroup or nil end
    local MSQ = LibStub and LibStub("Masque", true)
    masqueGroup = MSQ and MSQ:Group("Driev's Essentials", "GCD Tracker") or false
    return masqueGroup or nil
end

-- Whether a skin is actually painting these buttons. Masque hands back a group
-- whether or not it is switched on, and a disabled group leaves the button
-- exactly as we built it — so our border and zoom have to keep working then.
--
-- `group.db` is Masque's own table rather than a documented call (its Register
-- callback API is a no-op in current versions), so it is read defensively and
-- an unrecognised shape is taken as "skinned". Nothing re-runs when the user
-- changes a skin, but styleIcon asks again on every new icon, so the answer
-- catches up within a cast.
local function masqueSkinned()
    local group = getMasqueGroup()
    if not group then return false end
    local db = group.db
    if type(db) ~= "table" then return true end
    return not db.Disabled
end

local function isVertical()
    local dir = (gcdSettings() or DEFAULTS).direction or DEFAULTS.direction
    return dir == "up" or dir == "down"
end

-- ── Frame ────────────────────────────────────────────────────────────────────
local container
local pool, active, editIcons = {}, {}, {}
-- The belt's own clock, in seconds. Every icon's position is measured against
-- it, so spooling it forward moves the whole track together.
local beltT = 0
-- Real time at the last frame, for the delta the belt is advanced by. nil means
-- "no previous frame" — the belt must not swallow the gap while it was hidden
-- or empty as one enormous step.
local lastFrame = nil
-- Belt-seconds still owed to a shove, paid out exponentially by onUpdate.
local catchUp = 0
-- The belt coordinate the next icon may start from. Kept one step ahead of the
-- last icon handed out, which is the whole overlap rule.
local nextSpawn = 0
-- The last spell handed to the belt, for the dedupe window. Kept here rather
-- than read off the tail of `active`, which a short track may already have
-- recycled.
local lastAddID, lastAddAt = nil, 0
local editing, inCombat, paused = false, false, false

local applyLayout, applyVisibility, getOrCreate   -- forward declarations

local function styleIcon(btn, size)
    local s = gcdSettings() or DEFAULTS
    local skinned = masqueSkinned()
    local edge = (not skinned) and (s.border ~= false)
        and math.max(1, s.borderSize or DEFAULTS.borderSize) or 0
    local bc = s.borderColor or DEFAULTS.borderColor

    btn:SetSize(size, size)
    btn:SetBackdrop({ edgeFile = WHITE, edgeSize = math.max(1, edge) })
    btn:SetBackdropBorderColor(bc[1] or 0, bc[2] or 0, bc[3] or 0, edge > 0 and 1 or 0)

    -- A skin owns the icon's anchors, size and texcoord (Masque's Skin_Icon sets
    -- all three), so touching them here would just be undone on the next reskin
    -- — and would fight a skin that insets or masks its icon.
    if not skinned then
        btn.icon:ClearAllPoints()
        btn.icon:SetPoint("TOPLEFT",      edge, -edge)
        btn.icon:SetPoint("BOTTOMRIGHT", -edge,  edge)
        if s.zoom ~= false then
            btn.icon:SetTexCoord(ZOOM, 1 - ZOOM, ZOOM, 1 - ZOOM)
        else
            btn.icon:SetTexCoord(0, 1, 0, 1)
        end
    end

    -- Mouse is only enabled when something actually wants it, so with all three
    -- off the track can't swallow a click meant for the world behind it.
    btn:EnableMouse((s.tooltips ~= false) or (s.pauseOnHover ~= false) or (s.clickBlock ~= false))
end

-- Pausing simply stops advancing the belt clock, so everything on it holds
-- exactly where it is and carries on from there — there is no position to
-- reconcile and nothing to catch up on afterwards.
local function setPaused(on)
    paused = on and true or false
end

local function showTooltip(btn)
    local s = gcdSettings() or DEFAULTS
    if s.tooltips == false or not btn.spellID then return end
    GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
    if GameTooltip.SetSpellByID then
        GameTooltip:SetSpellByID(btn.spellID)
    else
        GameTooltip:SetText(spellName(btn.spellID) or "")
    end
    GameTooltip:Show()
end

local function newIcon()
    local btn = CreateFrame("Button", nil, getOrCreate(), "BackdropTemplate")
    btn:Hide()

    btn.icon = btn:CreateTexture(nil, "ARTWORK")

    btn.cancel = btn:CreateTexture(nil, "OVERLAY")
    btn.cancel:SetTexture(CANCEL_TEXTURE)
    btn.cancel:SetAllPoints(btn.icon)
    btn.cancel:Hide()

    btn:SetScript("OnEnter", function(self)
        local s = gcdSettings() or DEFAULTS
        if s.pauseOnHover ~= false then setPaused(true) end
        showTooltip(self)
    end)
    btn:SetScript("OnLeave", function()
        setPaused(false)
        GameTooltip:Hide()
    end)
    btn:SetScript("OnMouseUp", function(self)
        local s = gcdSettings()
        if not s or s.clickBlock == false then return end
        if not (IsControlKeyDown() and IsAltKeyDown()) then return end
        if not self.spellID then return end
        s.blocklist = s.blocklist or {}
        s.blocklist[self.spellID] = true
        print(("|cfffb2c36Driev's Essentials|r: %s (%d) added to the GCD blocklist.")
            :format(spellName(self.spellID) or "spell", self.spellID))
        if addon.GCDUI and addon.GCDUI.refreshBlocklist then addon.GCDUI.refreshBlocklist() end
    end)

    -- Sized before it is handed over: Masque reads the button's size to scale
    -- the skin to it, so registering a 0x0 button would skin it at the default
    -- 36px until something forced a reskin.
    local _, size = geom()
    styleIcon(btn, size)

    local group = getMasqueGroup()
    if group then
        -- Only Icon is named. The cross is ours, not a skin layer, and every
        -- other region a skin draws is one Masque creates for itself.
        group:AddButton(btn, { Icon = btn.icon, Cooldown = false })
    end

    return btn
end

local function acquire()
    local btn = table.remove(pool)
    if not btn then btn = newIcon() end
    local _, size = geom()
    styleIcon(btn, size)
    btn.cancel:Hide()
    return btn
end

local function release(btn)
    btn:Hide()
    btn:ClearAllPoints()
    btn:SetAlpha(1)
    btn.cancel:Hide()
    btn.spellID = nil
    pool[#pool + 1] = btn
end

-- Records outlive their button: a long cast can still be crossed out after its
-- icon has scrolled off and the button has gone back to the pool, so a retired
-- record is flagged rather than left looking live.
local function retire(rec)
    rec.dead = true
    release(rec.btn)
end

-- The backdrop is the one part of the track that exists when nothing is on it,
-- so `hideEmpty` is enforced here rather than by hiding the frame — hiding the
-- frame would take the icons with it.
local function applyBackdropColor()
    if not container then return end
    local s = gcdSettings() or DEFAULTS
    local c = s.backdropColor or DEFAULTS.backdropColor
    local on = s.backdrop == true
    if on and s.hideEmpty ~= false and #active == 0 and not editing then on = false end
    local a = on
        and math.max(0, math.min(100, s.backdropOpacity or DEFAULTS.backdropOpacity)) / 100
        or 0
    container:SetBackdropColor(c[1] or 0, c[2] or 0, c[3] or 0, a)
end

-- Anchors one icon `off` pixels along the belt and paints its alpha. Both ends
-- of the fade live here: the arrival ramp and the fade-out over the last step.
-- `real` is wall-clock time, which is what the arrival ramp runs on — a shove
-- would otherwise hold a new icon invisible for exactly as long as it takes to
-- make room for it.
local function place(rec, off, real, size, len)
    local s   = gcdSettings() or DEFAULTS
    local btn = rec.btn
    local dir = s.direction or DEFAULTS.direction

    btn:ClearAllPoints()
    if dir == "right" then
        btn:SetPoint("LEFT",   container, "LEFT",    off, 0)
    elseif dir == "up" then
        btn:SetPoint("BOTTOM", container, "BOTTOM",  0,  off)
    elseif dir == "down" then
        btn:SetPoint("TOP",    container, "TOP",     0, -off)
    else
        btn:SetPoint("RIGHT",  container, "RIGHT",  -off, 0)
    end

    local alpha = 1
    -- The icon sitting in the last slot is at exactly len - size, so the fade
    -- starts the moment it begins to leave that slot and never before.
    if s.fade ~= false and off > len - size then
        alpha = (len - off) / size
    end
    if s.fadeIn ~= false then
        local elapsed = real - rec.born
        if elapsed < FADE_IN then alpha = math.min(alpha, elapsed / FADE_IN) end
    end
    btn:SetAlpha(math.max(0, math.min(1, alpha)))
    btn:Show()
end

local function onUpdate()
    local real = GetTime()
    -- Always taken, even on the paths that return below, so the next frame's
    -- delta is a frame and not however long the belt sat idle.
    local dt = lastFrame and (real - lastFrame) or 0
    lastFrame = real

    if editing or paused then return end

    if catchUp > 0 then
        -- Exponential: the shove starts fast and lands softly, so there is no
        -- edge at either end of it for the eye to catch on.
        local eased = catchUp * (1 - math.exp(-dt / pushTau()))
        catchUp = catchUp - eased
        if catchUp < 0.001 then
            eased, catchUp = eased + catchUp, 0
        end
        dt = dt + eased
    end
    beltT = beltT + dt

    if #active == 0 then return end

    local s, size, _, _, stepPx, len = geom()
    local speed = stepPx / travelTime()
    -- The furthest past the near edge an icon may sit and still be drawn. With
    -- the shove on, a newcomer slides in from just outside; without it, it waits
    -- out of sight until the belt has made room. Either way an icon at exactly
    -- this offset is on the track — with the shove off that offset is 0, which
    -- is the first slot, not somewhere short of it.
    local minOff = (s.push ~= false) and -size or 0

    local i = 1
    while i <= #active do
        local rec = active[i]
        local off = (beltT - rec.spawn) * speed
        if off >= len then
            retire(rec)
            table.remove(active, i)
            applyBackdropColor()
        elseif off < minOff then
            -- Not on the track yet. Offsets only decrease along the list, so
            -- everything past this one is still off the end too.
            rec.btn:Hide()
            break
        else
            place(rec, off, real, size, len)
            i = i + 1
        end
    end
end

function getOrCreate()   -- forward-declared local, see newIcon
    if container then return container end

    local f = CreateFrame("Frame", "DrievGCDFrame", UIParent, "BackdropTemplate")
    f:SetSize(170, 32)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, -220)
    f:SetBackdrop({ bgFile = WHITE })
    f:SetBackdropColor(0, 0, 0, 0)
    f:SetClampedToScreen(true)
    f:SetFrameStrata("MEDIUM")
    f:SetMovable(true)
    f:Hide()

    container = f
    f:SetScript("OnUpdate", onUpdate)
    return f
end

-- ── The belt ─────────────────────────────────────────────────────────────────
local function clearAll()
    for _, rec in ipairs(active) do retire(rec) end
    active = {}
    nextSpawn = 0
    catchUp = 0
    -- Not zeroed: beltT is monotonic and every spawn is relative to it, so an
    -- empty belt can leave it wherever it is. lastFrame is dropped so the idle
    -- gap isn't handed to the next frame as one huge delta.
    lastFrame = nil
    lastAddID, lastAddAt = nil, 0
    setPaused(false)
    applyBackdropColor()
end

-- Puts one icon on the belt with the next free spawn time. Shared by real casts
-- and the preview, which is the only reason it takes a texture rather than
-- looking one up itself.
local function pushIcon(id, tex)
    local s      = gcdSettings() or DEFAULTS
    local travel = travelTime()

    -- One step behind the previous icon, never less — that is the whole overlap
    -- rule, and it holds whether or not the belt is shoved. Capped so a burst of
    -- off-GCD casts shows up a little late rather than minutes late; past the
    -- cap icons are allowed to overlap instead.
    local spawn   = math.max(beltT, nextSpawn)
    local ceiling = beltT + travel * MAX_BACKLOG
    if spawn > ceiling then spawn = ceiling end
    nextSpawn = spawn + travel

    -- The new icon is due `spawn - beltT` belt-seconds from now. Rather than
    -- make the player wait that long to see it, the belt is told to cover that
    -- ground inside pushTime: the track shoves over, the newcomer slides in from
    -- the near edge, and because the whole belt moves at once not one gap on it
    -- changes while that happens.
    --
    -- Set, never added to. Each icon's deficit already contains whatever is left
    -- of the one before it — five casts at once owe four steps between them, not
    -- 1 + 2 + 3 + 4 — so adding them would send the belt flying.
    if s.push ~= false then
        catchUp = math.max(catchUp, spawn - beltT)
    end

    local btn = acquire()
    btn.spellID = id
    btn.icon:SetTexture(tex)
    btn:SetAlpha(0)
    btn:Hide()   -- shown by place() once it reaches the track

    local rec = { btn = btn, spellID = id, spawn = spawn, born = GetTime() }
    active[#active + 1] = rec

    while #active > MAX_ACTIVE do
        retire(active[1])
        table.remove(active, 1)
    end

    applyBackdropColor()
    return rec
end

-- Hands one spell to the belt, or decides not to. Returns the record, so the
-- cast tracking below can cross it out later.
local function addSpell(id)
    if not id or editing or not isEnabled() then return end
    -- A hidden track doesn't run its OnUpdate, so anything added to it would sit
    -- still and then arrive as a backlog the moment it is shown again. "Hide out
    -- of combat" is the setting that makes this reachable.
    if container and not container:IsShown() then return end
    if isBlocked(id) then return end

    local now = GetTime()
    if lastAddID == id and (now - lastAddAt) < DEDUPE then return end

    local tex = spellTexture(id)
    if not tex then return end

    getOrCreate()
    lastAddID, lastAddAt = id, now
    return pushIcon(id, tex)
end

local function crossOut(rec)
    local s = gcdSettings() or DEFAULTS
    if not rec or rec.dead or s.showCancel == false then return end
    rec.cancelled = true
    rec.btn.cancel:Show()
end

local function unCross(rec)
    if not rec or rec.dead then return end
    rec.cancelled = false
    rec.btn.cancel:Hide()
end

-- ── Cast tracking ────────────────────────────────────────────────────────────
-- `current` is the cast in flight, so its completion isn't shown twice.
-- `crossed` is the last cast that was stopped early, kept only long enough to
-- take the cross back off if a SUCCEEDED turns up for it after all.
local current, crossed = nil, nil

-- castGUID is what identifies a cast, but not every event on every build carries
-- one, so a nil falls back to matching on the spell itself.
local function isCurrent(guid, id)
    if not current then return false end
    if guid and current.guid then return current.guid == guid end
    return current.id == id
end

local function onSpellEvent(event, guid, id)
    if event == "UNIT_SPELLCAST_START" then
        -- A cast is shown the moment it starts, not when it lands, so the track
        -- reflects what you are doing rather than trailing it by the cast time.
        current = { id = id, guid = guid, rec = addSpell(id) }

    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        -- A channel's SUCCEEDED fires just BEFORE this, so the icon is normally
        -- already on the belt; addSpell's dedupe window is what stops a second.
        local rec = addSpell(id)
        current = { id = id, guid = guid, channel = true,
                    rec = rec or (current and current.rec) }

    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if crossed and guid and crossed.guid == guid then
            -- STOP arrived first and we crossed it out; it completed after all.
            unCross(crossed.rec)
            crossed = nil
            return
        end
        if isCurrent(guid, id) then
            -- The end of the cast that is already on the belt. A channel keeps
            -- going — its SUCCEEDED is not the end of anything.
            if not current.channel then current = nil end
            return
        end
        if current and current.id == id then return end  -- a channel's own ticks
        addSpell(id)

    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        if not isCurrent(guid, id) then return end
        -- A completed cast clears `current` on its SUCCEEDED above, so reaching
        -- here means the cast was cut short.
        if not current.channel then
            crossOut(current.rec)
            crossed = { guid = guid, rec = current.rec }
        end
        current = nil

    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        current = nil
    end
end

-- ── Layout ───────────────────────────────────────────────────────────────────
local function applyAlpha()
    local f = getOrCreate()
    local s = gcdSettings() or DEFAULTS
    if editing then
        f:SetAlpha(1)
        return
    end
    local pct = inCombat and (s.opacity or DEFAULTS.opacity)
        or (s.opacityOOC or DEFAULTS.opacityOOC)
    f:SetAlpha(math.max(0, math.min(100, pct)) / 100)
end

function applyLayout()
    local f = getOrCreate()
    local _, size, _, _, _, len = geom()

    if isVertical() then
        f:SetSize(size, len)
    else
        f:SetSize(len, size)
    end

    for _, rec in ipairs(active)    do styleIcon(rec.btn, size) end
    for _, btn in ipairs(editIcons) do styleIcon(btn, size)     end
    for _, btn in ipairs(pool)      do styleIcon(btn, size)     end

    -- Masque scales a skin to the button's size, and it reads that size when it
    -- skins — so every icon-size change has to be followed by a reskin or the
    -- borders stay at the old scale.
    local group = getMasqueGroup()
    if group then group:ReSkin() end

    applyBackdropColor()
    applyAlpha()
    if addon.RefreshEditBoxes then addon.RefreshEditBoxes() end
end

local function applyPosition()
    local f = getOrCreate()
    local s = gcdSettings()
    if s and s.px and s.py then
        f:ClearAllPoints()
        f:SetPoint("CENTER", UIParent, "BOTTOMLEFT", s.px, s.py)
    end
end

local syncEvents   -- defined with the event frame below

function applyVisibility()
    local f = getOrCreate()
    if syncEvents then syncEvents() end
    local s = gcdSettings() or DEFAULTS
    local show = isEnabled()
    if show and s.hideOOC and not inCombat and not editing then show = false end
    -- Emptied rather than frozen: a hidden frame runs no OnUpdate, so whatever
    -- was mid-track would still be sitting there when it comes back.
    if not show and #active > 0 then clearAll() end
    f:SetShown(show)
end

local function savePosition()
    local s = gcdSettings()
    if not s then return end
    local x, y = getOrCreate():GetCenter()
    s.px, s.py = x, y
end

local function getPosition()
    local x, y = getOrCreate():GetCenter()
    return x or 0, y or 0
end

local function setPosition(x, y)
    local f = getOrCreate()
    f:ClearAllPoints()
    f:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
end

local function applyAll()
    applyLayout()
    applyPosition()
    applyVisibility()
end

-- ── Preview ──────────────────────────────────────────────────────────────────
-- Real spell art, taken off the action bars, so a preview looks like the thing
-- it is previewing. Falls back to the question mark on a bare character.
local function sampleTextures(wanted)
    local list, seen = {}, {}
    for slot = 1, 120 do
        local tex = GetActionTexture and GetActionTexture(slot)
        if tex and not seen[tex] then
            seen[tex] = true
            list[#list + 1] = tex
            if #list >= wanted then break end
        end
    end
    while #list < wanted do list[#list + 1] = FALLBACK_ICON end
    return list
end

-- Pushes a run of icons onto the belt back to back. The spawn chain spaces them
-- out by itself, so they arrive one per step exactly as a real rotation would.
local function preview(count)
    if not isEnabled() then
        print("|cfffb2c36Driev's Essentials|r: the GCD tracker is turned off.")
        return
    end
    if not getOrCreate():IsShown() then
        print("|cfffb2c36Driev's Essentials|r: the GCD track is hidden out of combat.")
        return
    end
    local _, _, _, slots = geom()
    count = count or (slots + 2)
    local textures = sampleTextures(count)
    getOrCreate()
    -- No spell ID: these are art, not history, so they get no tooltip and can't
    -- be ctrl+alt clicked into the blocklist.
    for i = 1, count do pushIcon(nil, textures[i]) end
end

-- ── Edit mode ────────────────────────────────────────────────────────────────
-- Every slot filled and nothing moving, so the track can be sized and placed
-- against what it will actually look like when full.
local function fillEditIcons()
    local _, size, _, count, stepPx = geom()
    local dir = (gcdSettings() or DEFAULTS).direction or DEFAULTS.direction
    local textures = sampleTextures(count)

    while #editIcons < count do editIcons[#editIcons + 1] = acquire() end
    for i = #editIcons, count + 1, -1 do
        release(editIcons[i])
        editIcons[i] = nil
    end

    for i = 1, count do
        local btn = editIcons[i]
        styleIcon(btn, size)
        -- The placeholders sit on top of the frame being dragged, so they have
        -- to let the click through or there is nothing left to grab.
        btn:EnableMouse(false)
        btn.spellID = nil
        btn.icon:SetTexture(textures[i])
        btn:ClearAllPoints()
        local off = (i - 1) * stepPx
        if dir == "right" then
            btn:SetPoint("LEFT",   container, "LEFT",    off, 0)
        elseif dir == "up" then
            btn:SetPoint("BOTTOM", container, "BOTTOM",  0,  off)
        elseif dir == "down" then
            btn:SetPoint("TOP",    container, "TOP",     0, -off)
        else
            btn:SetPoint("RIGHT",  container, "RIGHT",  -off, 0)
        end
        btn:SetAlpha(1)
        btn:Show()
    end
end

local function clearEditIcons()
    for i = #editIcons, 1, -1 do
        release(editIcons[i])
        editIcons[i] = nil
    end
end

local function enterMoveMode()
    local f = getOrCreate()
    editing = true
    clearAll()
    applyLayout()
    fillEditIcons()

    f:SetFrameStrata("TOOLTIP")
    addon.ShowEditBox(f)
    f:EnableMouse(true)
    -- Driven off OnMouseDown/OnMouseUp rather than OnDragStart, so movement
    -- starts instantly instead of waiting on WoW's drag threshold. The same pair
    -- does click-vs-drag detection (net move < 4px = click) to open the X/Y editor.
    f:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        self._clickX, self._clickY = GetCursorPosition()
        self:StartMoving()
    end)
    f:SetScript("OnMouseUp", function(self, button)
        if button ~= "LeftButton" then return end
        self:StopMovingOrSizing()
        local x, y = GetCursorPosition()
        local sx, sy = self._clickX or x, self._clickY or y
        if math.abs(x - sx) < 4 and math.abs(y - sy) < 4 and addon.UI then
            addon.UI.OpenPositionEditor(addon.GCD, self)
        end
    end)
end

local function leaveMoveMode()
    local f = getOrCreate()
    editing = false
    clearEditIcons()
    f:StopMovingOrSizing()
    f:SetFrameStrata("MEDIUM")
    addon.HideEditBox(f)
    f:EnableMouse(false)
    f:SetScript("OnMouseDown", nil)
    f:SetScript("OnMouseUp",   nil)
    applyLayout()
end

-- ── Events ───────────────────────────────────────────────────────────────────
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

local UNIT_EVENTS = {
    "UNIT_SPELLCAST_START",
    "UNIT_SPELLCAST_CHANNEL_START",
    "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_STOP",
    "UNIT_SPELLCAST_CHANNEL_STOP",
    "UNIT_SPELLCAST_INTERRUPTED",
}
local COMBAT_EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

local eventsOn = false

function syncEvents()   -- forward-declared local, see applyVisibility
    local want = isEnabled()
    if want == eventsOn then return end
    eventsOn = want
    for _, e in ipairs(UNIT_EVENTS) do
        if want then
            eventFrame:RegisterUnitEvent(e, "player")
        else
            eventFrame:UnregisterEvent(e)
        end
    end
    for _, e in ipairs(COMBAT_EVENTS) do
        if want then eventFrame:RegisterEvent(e) else eventFrame:UnregisterEvent(e) end
    end
    if want then
        -- Direct query, not the latched flag: switching the module on mid-fight
        -- means the entering-combat event has already been and gone.
        inCombat = UnitAffectingCombat("player") and true or false
    else
        current, crossed = nil, nil
        clearAll()
    end
end

eventFrame:SetScript("OnEvent", function(_, event, unit, guid, id)
    if event == "PLAYER_ENTERING_WORLD" then
        inCombat = UnitAffectingCombat("player") and true or false
        current, crossed = nil, nil
        clearAll()
        applyAll()

    elseif event == "PLAYER_REGEN_DISABLED" then
        inCombat = true
        applyAlpha()
        applyVisibility()

    elseif event == "PLAYER_REGEN_ENABLED" then
        inCombat = false
        applyAlpha()
        applyVisibility()

    else
        onSpellEvent(event, guid, id)
    end
end)

addon.GCD = {
    getFrame        = getOrCreate,
    applyAll        = applyAll,
    applyLayout     = applyLayout,
    applyPosition   = applyPosition,
    applyVisibility = applyVisibility,
    savePosition    = savePosition,
    enterMoveMode   = enterMoveMode,
    leaveMoveMode   = leaveMoveMode,
    getPosition     = getPosition,
    setPosition     = setPosition,
    isEnabled       = isEnabled,
    preview         = preview,
    clear           = clearAll,
    -- The Appearance panel says so when a skin has taken the border and zoom
    -- settings over.
    hasMasque       = function() return getMasqueGroup() ~= nil end,
    masqueSkinned   = masqueSkinned,
}

UI.RegisterMovable("GCD")
UI.movableLabels.GCD = "GCD Tracker"

-- ── Slash ────────────────────────────────────────────────────────────────────
if addon.RegisterSlash then
    addon.RegisterSlash("GCD", {
        { "/degcd",       "open the settings window (also /drievgcd)" },
        { "/degcd test",  "send a run of icons across the track" },
        { "/degcd clear", "empty the track" },
        { "/degcd move",  "open Edit Mode to place the track" },
    })
end

SLASH_DRIEVGCD1 = "/degcd"
SLASH_DRIEVGCD2 = "/drievgcd"
SlashCmdList["DRIEVGCD"] = function(msg)
    local cmd = msg and msg:lower():match("^%s*(%S*)") or ""
    if cmd == "test" or cmd == "preview" then
        preview()
    elseif cmd == "clear" then
        clearAll()
    elseif cmd == "move" then
        UI.EnterMoveMode({ addon.GCD })
    elseif addon.ToggleUI then
        addon.ToggleUI()
    end
end
