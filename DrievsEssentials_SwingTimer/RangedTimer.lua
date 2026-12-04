-- Ranged swing timer: the hunter's Auto Shot bar. It shares the swing timer's
-- addon and settings tab, but is a bar of its own with its own settings block,
-- position and Edit Mode entry.
local addon = _G.DrievEssentials
if not addon then return end

local UI = addon.UI

-- The bar works the way WeaponSwingTimer-SixxFix's hunter bar does, because the
-- shape is the whole point of it. An Auto Shot cycle has two phases:
--
--   cooldown  The shot has left and the next one isn't due yet. Moving and
--             casting are free. Drawn as a bar shrinking in from both ends
--             towards the centre.
--   wind-up   The last half second, where Auto Shot is "casting": moving
--             restarts it, and so does any other cast. Drawn in a second colour,
--             growing back out from the centre.
--
-- Multi-Shot has a hidden half-second cast of its own. Started too late in the
-- cooldown it is still casting when the wind-up is due, and the Auto Shot waits
-- for it — a clip. The translucent zone over the middle of the bar marks that
-- window: Multi-Shot goes out before the shrinking bar reaches it.

local WHITE       = "Interface\\Buttons\\WHITE8x8"
local DEFAULT_BAR = "Interface\\TargetingFrame\\UI-StatusBar"
local LABEL_INSET = 4
local RANGED_SLOT = 18

-- The wind-up's unhasted length. 0.5s on paper; the extra 20ms is the
-- reference's allowance for the shot leaving a little after the client's last
-- frame of it. Both this and Multi-Shot's cast shrink with ranged haste.
local WINDUP_TIME = 0.52
local MULTI_CAST  = 0.5
-- After an attempt that can't fire (out of range, facing away) Auto Shot waits
-- this long before trying again.
local RETRY_DELAY = 0.5
-- How long the cooldown bar wears the Multi-Shot colour once one goes out: until
-- the GCD it started is down to its last half second, as in the reference.
local MULTI_TINT  = 1.0
-- Feign Death and Trueshot Aura restart the cycle at the weapon's UNHASTED speed
-- plus this. The next Auto Shot puts it back on the hasted speed.
local FEIGN_EXTRA = 0.15
-- A centred bar narrower than this disappears into the backdrop. The wind-up
-- also sits at this width while it's held, which is what "ready" looks like.
local MIN_WIDTH   = 2
-- A missed cast-end event would hold the wind-up for good. Aimed Shot, the
-- longest cast a hunter has, is 3s.
local CAST_TIMEOUT = 6
local RECONCILE_STEP = 0.5

-- ── Spell tables ─────────────────────────────────────────────────────────────
local AUTO_SHOT   = 75
local FEIGN_DEATH = 5384

-- These fire the shot themselves, so the cycle starts over from them.
local AIMED_SHOT = {
    [19434] = true, [20900] = true, [20901] = true,   -- Aimed Shot 1-3
    [20902] = true, [20903] = true, [20904] = true,   -- Aimed Shot 4-6
}

local MULTI_SHOT = {
    [2643]  = true, [14288] = true, [14289] = true,   -- Multi-Shot 1-3
    [14290] = true, [25294] = true,                   -- Multi-Shot 4-5
}

local TRUESHOT_AURA = {
    [19506] = true, [20905] = true, [20906] = true,
}

-- ── Settings ─────────────────────────────────────────────────────────────────
-- Colours and opacity defaults follow the reference bar; everything about the
-- frame itself matches the melee bars, so the two sit together out of the box.
local DEFAULTS = {
    enabled         = false,
    width           = 255,
    height          = 13,
    showTimer       = true,    -- seconds until the shot fires
    timerAlign      = "RIGHT", -- "LEFT" | "CENTER" | "RIGHT"
    timerFont       = addon.Font.New({ size = 9 }),
    texture         = "Blizzard",
    cooldownColor   = { 0.95, 0.95, 0.95 },
    windupColor     = { 0.8, 0, 0 },
    clipZone        = true,
    clipColor       = { 1, 0, 0 },
    clipOpacity     = 70,
    multiShotTint   = true,
    multiShotColor  = { 0.8, 0.64, 0 },
    retryDelay      = true,
    backdropColor   = { 0.04, 0.04, 0.06 },
    backdropOpacity = 85,
    outline         = false,
    outlineColor    = { 0, 0, 0 },
    opacity         = 100,   -- in combat, or while Auto Shot is on
    opacityOOC      = 50,
    px              = nil,   -- position, absent until first moved
    py              = nil,
}

addon.RegisterDefaults("rangedTimer", DEFAULTS)

-- Rides along with the melee bars in the Profiles tab's "Swingtimer" section,
-- since the two share a settings tab.
if addon.RegisterProfileSection then
    addon.RegisterProfileSection({ key = "swingTimer", settings = { "rangedTimer" } })
end

local function rtSettings()
    return addon.db and addon.db.settings and addon.db.settings.rangedTimer
end

-- Hunters only: wands have a Shoot of their own that this bar doesn't model.
local function isEnabled()
    local s = rtSettings()
    if not (s and s.enabled) then return false end
    local _, token = UnitClass("player")
    return token == "HUNTER"
end

local function pct(v)
    return math.max(0, math.min(100, v or 100)) / 100
end

-- ── Weapon speed ─────────────────────────────────────────────────────────────
-- UnitRangedDamage reports the hasted speed. The wind-up shrinks by the same
-- factor, and the only way to that factor is the weapon's own speed — which no
-- API reports, so it's read off the tooltip once per item.
local scanTip
local baseSpeeds = {}
local speedPattern

local function scanLine(i)
    for _, side in ipairs({ "Right", "Left" }) do
        local fs   = _G["DrievRangedTimerScanTipText" .. side .. i]
        local text = fs and fs:GetText()
        local m    = text and text:match(speedPattern)
        if m then return tonumber((m:gsub(",", "."))) end
    end
    return nil
end

-- nil when there's no ranged weapon or its tooltip hasn't loaded; a miss isn't
-- cached, so the next call tries again.
local function baseSpeed()
    local id = GetInventoryItemID("player", RANGED_SLOT)
    if not id then return nil end
    if baseSpeeds[id] then return baseSpeeds[id] end

    if not scanTip then
        scanTip = CreateFrame("GameTooltip", "DrievRangedTimerScanTip", nil, "GameTooltipTemplate")
        -- "Speed 2.90" in English; some locales write the decimal with a comma.
        speedPattern = (SPEED or "Speed"):gsub("%p", "%%%0") .. "%s*(%d+[%.,]%d+)"
    end
    -- Re-owned every time: a tooltip that has lost its owner ignores SetX and
    -- goes on answering with the last item scanned. Bounded by NumLines, since
    -- lines past it keep the text of a longer tooltip.
    scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
    scanTip:SetInventoryItem("player", RANGED_SLOT)
    local speed
    for i = 1, scanTip:NumLines() do
        speed = scanLine(i)
        if speed then break end
    end
    scanTip:Hide()

    if speed and speed > 0 then
        baseSpeeds[id] = speed
        return speed
    end
    return nil
end

-- ── Cycle state ──────────────────────────────────────────────────────────────
local st = {
    shooting   = false,   -- Auto Shot toggled on
    castGUID   = nil,     -- a cast-time spell in progress, which holds the wind-up
    castAt     = 0,
    channeling = false,
    speed      = 0,       -- this cycle's length, shot to shot
    curSpeed   = 0,       -- the weapon's hasted speed right now
    haste      = 1,       -- curSpeed / unhasted speed
    lastShot   = 0,       -- when the cycle started
    windupFrom = 0,       -- when the current wind-up started (or was last held)
    retryUntil = 0,
    multiAt    = -100,
    feignArmed = false,   -- feigning: getting up (moving, jumping) restarts the cycle again
}

local function refreshSpeed()
    local cur  = UnitRangedDamage("player") or 0
    local base = baseSpeed()
    st.curSpeed = cur
    if cur > 0 and base and base > 0 then
        st.haste = math.max(0.1, math.min(2, cur / base))
    else
        st.haste = 1
    end
end

local function startCycle(now, speed)
    st.lastShot   = now
    st.speed      = speed
    st.retryUntil = 0
end

local function feignReset(now)
    startCycle(now, (baseSpeed() or st.curSpeed) + FEIGN_EXTRA)
end

-- When the cooldown phase ends, including any retry wait tacked onto it.
local function cooldownEnd(windup)
    local cdEnd = st.lastShot + st.speed - windup
    if st.retryUntil > cdEnd then cdEnd = st.retryUntil end
    return cdEnd
end

local function isCasting(now)
    if st.castGUID and (now - st.castAt) > CAST_TIMEOUT then st.castGUID = nil end
    return st.castGUID ~= nil or st.channeling
end

-- ── Frame ────────────────────────────────────────────────────────────────────
local container, editing
-- Latched from PLAYER_REGEN_DISABLED/ENABLED; see SwingTimer.lua for why not
-- InCombatLockdown().
local inCombat = false

local function getOrCreate()
    if container then return container end

    local f = CreateFrame("Frame", "DrievRangedTimerFrame", UIParent, "BackdropTemplate")
    f:SetSize(255, 13)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, -210)
    f:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    f:SetBackdropColor(0.04, 0.04, 0.06, 0.85)
    f:SetBackdropBorderColor(0, 0, 0, 1)
    -- Dragged by hand in dragTick, like the melee bars, for the centre snap.
    f:SetClampedToScreen(true)
    f:SetFrameStrata("MEDIUM")

    -- The drawable rect: inset by applyLayout while the outline is on, so the
    -- bar never covers it.
    local inner = CreateFrame("Frame", nil, f)
    inner:SetAllPoints()

    -- Both are pinned top and bottom and sized only in width, so they stay
    -- centred whatever width they're given.
    local bar = inner:CreateTexture(nil, "ARTWORK", nil, 1)
    bar:SetPoint("TOP")
    bar:SetPoint("BOTTOM")

    local clip = inner:CreateTexture(nil, "ARTWORK", nil, 2)
    clip:SetPoint("TOP")
    clip:SetPoint("BOTTOM")
    clip:Hide()

    -- From a font object rather than bare, so SetText can't error before
    -- applyLayout's SetFont lands. GameFontNormal is yellow; white is set once.
    local timer = inner:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    timer:SetPoint("RIGHT", -LABEL_INSET, 0)
    timer:SetText("")
    timer:SetTextColor(1, 1, 1)

    f.inner, f.bar, f.clip, f.timer = inner, bar, clip, timer
    f:Hide()

    container = f
    return f
end

-- The bar is cropped rather than squeezed as it narrows: the texture keeps the
-- scale it has at full width, so a patterned one doesn't concertina.
local function setBarWidth(f, w)
    local innerW = f._innerW or 1
    if w > innerW then w = innerW end
    if w < MIN_WIDTH then w = MIN_WIDTH end
    f.bar:SetWidth(w)
    local cut = (1 - w / innerW) / 2
    if cut < 0 then cut = 0 end
    f.bar:SetTexCoord(cut, 1 - cut, 0, 1)
end

-- Full strength in combat and while Auto Shot is on, so a pull that opens with
-- a shot isn't spent waiting for the combat flag. Edit Mode is always full.
local function applyAlpha()
    local f = getOrCreate()
    local s = rtSettings() or DEFAULTS
    if editing then
        f:SetAlpha(1)
        return
    end
    local on = inCombat or st.shooting
    f:SetAlpha(pct(on and (s.opacity or DEFAULTS.opacity) or (s.opacityOOC or DEFAULTS.opacityOOC)))
end

local function setTint(f, kind)
    local s = rtSettings() or DEFAULTS
    local c
    if kind == "windup" then
        c = s.windupColor or DEFAULTS.windupColor
    elseif kind == "multi" then
        c = s.multiShotColor or DEFAULTS.multiShotColor
    else
        c = s.cooldownColor or DEFAULTS.cooldownColor
    end
    f._tint = kind
    f.bar:SetVertexColor(c[1] or 1, c[2] or 1, c[3] or 1)
end

-- What Edit Mode shows: a cooldown part-way down, with the clip zone sized for a
-- 3.0 speed bow, so there's something representative to place.
local function drawPlaceholder()
    local f = getOrCreate()
    local s = rtSettings() or DEFAULTS
    local innerW = f._innerW or 1
    setTint(f, "cooldown")
    setBarWidth(f, innerW * 0.6)
    f.clip:SetWidth(innerW * 2 * MULTI_CAST / 3)
    f.clip:SetShown(s.clipZone ~= false)
    f._text = nil
    f.timer:SetText("1.4")
end

local function applyLayout()
    local f = getOrCreate()
    local s = rtSettings() or DEFAULTS
    local w  = s.width  or DEFAULTS.width
    local h  = s.height or DEFAULTS.height
    local oc = s.outlineColor or DEFAULTS.outlineColor
    local outlineOn = s.outline == true
    local pad = outlineOn and 1 or 0

    f:SetSize(w, h)
    f:SetBackdropBorderColor(oc[1] or 0, oc[2] or 0, oc[3] or 0, outlineOn and 1 or 0)
    local bd = s.backdropColor or DEFAULTS.backdropColor
    f:SetBackdropColor(bd[1] or 0, bd[2] or 0, bd[3] or 0,
        pct(s.backdropOpacity or DEFAULTS.backdropOpacity))

    f.inner:ClearAllPoints()
    f.inner:SetPoint("TOPLEFT",      pad, -pad)
    f.inner:SetPoint("BOTTOMRIGHT", -pad,  pad)
    f._innerW = math.max(1, w - pad * 2)

    -- SetTexture resets the tint, so the cached colour is dropped with it and
    -- the next render repaints.
    f.bar:SetTexture(addon.FetchMedia("statusbar", s.texture) or DEFAULT_BAR)
    f._tint = nil
    local cc = s.clipColor or DEFAULTS.clipColor
    f.clip:SetColorTexture(cc[1] or 1, cc[2] or 0, cc[3] or 0,
        pct(s.clipOpacity or DEFAULTS.clipOpacity))

    local cfg = rtSettings() and addon.Font.Block(s, "timerFont") or nil
    addon.Font.ApplyAt(f.timer, cfg, DEFAULTS.timerFont, {
        fill = f.inner, inset = LABEL_INSET,
        justifyH = s.timerAlign or DEFAULTS.timerAlign, justifyV = "MIDDLE",
    })
    addon.Font.ApplyColor(f.timer, cfg, DEFAULTS.timerFont, 1, 1, 1)
    f.timer:SetShown(s.showTimer ~= false)
    f._text = nil

    -- The render loop stands down in Edit Mode, so nothing else would redraw
    -- what this just reset.
    if editing then drawPlaceholder() end
    applyAlpha()
    if addon.RefreshEditBoxes then addon.RefreshEditBoxes() end
end

-- ── Position ─────────────────────────────────────────────────────────────────
-- Same as the melee bars: free placement, with the screen's vertical centre
-- line pulling the bar in while it's dragged past it.
local SNAP_DISTANCE = 15

local function applyPosition()
    local f = getOrCreate()
    local s = rtSettings()
    if s and s.px and s.py then
        f:ClearAllPoints()
        f:SetPoint("CENTER", UIParent, "BOTTOMLEFT", s.px, s.py)
    end
end

local function savePosition()
    local s = rtSettings()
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

local syncEvents   -- defined with the event frame below

local function applyVisibility()
    if syncEvents then syncEvents() end
    getOrCreate():SetShown(isEnabled())
end

local function applyAll()
    applyLayout()
    applyPosition()
    applyVisibility()
end

-- ── Rendering ────────────────────────────────────────────────────────────────
local reconcileAccum = 0

local function dragTick(self)
    local cursorX, cursorY = GetCursorPosition()
    local scale = self:GetEffectiveScale()
    local x = (self._dragBaseX or 0) + cursorX / scale - (self._dragCursorX or 0)
    local y = (self._dragBaseY or 0) + cursorY / scale - (self._dragCursorY or 0)

    local mid = (UIParent:GetWidth() or 0) / 2
    if math.abs(x - mid) <= SNAP_DISTANCE then x = mid end

    setPosition(x, y)
end

local function onUpdate(self, elapsed)
    if editing then
        if self._dragging then dragTick(self) end
        return
    end

    -- UNIT_RANGEDDAMAGE carries haste changes, but a missed one would leave the
    -- wind-up the wrong length for the rest of the session.
    reconcileAccum = reconcileAccum + elapsed
    if reconcileAccum >= RECONCILE_STEP then
        reconcileAccum = reconcileAccum % RECONCILE_STEP
        refreshSpeed()
    end

    local now    = GetTime()
    local moving = GetUnitSpeed("player") > 0

    -- Getting up out of Feign Death restarts the cycle a second time.
    if st.feignArmed and moving then
        st.feignArmed = false
        feignReset(now)
    end

    local s      = rtSettings() or DEFAULTS
    local innerW = self._innerW or 1
    local windup = WINDUP_TIME * st.haste
    local cdLen  = st.speed - windup
    local cdEnd  = cooldownEnd(windup)
    local tint, width, left

    if now < cdEnd then
        local remaining = cdEnd - now
        width = (cdLen > 0) and (innerW * remaining / cdLen) or 0
        tint  = (s.multiShotTint ~= false and (now - st.multiAt) < MULTI_TINT)
            and "multi" or "cooldown"
        left  = remaining + windup

        if s.clipZone ~= false and st.speed > 0 then
            -- Sized as the reference sizes it: twice Multi-Shot's cast over the
            -- whole cycle. That's wider than the bare cast time would map to,
            -- and the difference is the margin for latency — the press has to
            -- reach the server before the cast begins.
            local zone = innerW * 2 * MULTI_CAST * st.haste / st.speed
            self.clip:SetWidth(math.max(1, math.min(zone, innerW)))
            self.clip:Show()
        else
            self.clip:Hide()
        end
    else
        -- The wind-up is held at its start while anything would interrupt it,
        -- and while Auto Shot is off, which leaves the "ready" sliver showing.
        if st.windupFrom < cdEnd then st.windupFrom = cdEnd end
        if not st.shooting or moving or isCasting(now) then st.windupFrom = now end
        local done = now - st.windupFrom
        if done > windup then done = windup end
        width = (windup > 0) and (innerW * done / windup) or innerW
        tint  = "windup"
        left  = windup - done
        self.clip:Hide()
    end

    if tint ~= self._tint then setTint(self, tint) end
    setBarWidth(self, width)

    -- At one decimal the string only changes ten times a second, so most frames
    -- skip the SetText.
    if left < 0 then left = 0 end
    local text = string.format("%.1f", left)
    if self._text ~= text then
        self._text = text
        self.timer:SetText(text)
    end
end

-- ── Events ───────────────────────────────────────────────────────────────────
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

local trackingOn = false
local EVENTS = {
    "START_AUTOREPEAT_SPELL",
    "STOP_AUTOREPEAT_SPELL",
    "PLAYER_EQUIPMENT_CHANGED",
    "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED",
}
local UNIT_EVENTS = {
    "UNIT_RANGEDDAMAGE",
    "UNIT_SPELLCAST_START",
    "UNIT_SPELLCAST_STOP",
    "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_INTERRUPTED",
    "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_FAILED_QUIET",
    "UNIT_SPELLCAST_CHANNEL_START",
    "UNIT_SPELLCAST_CHANNEL_STOP",
}

-- After a /reload mid-fight the toggle event has already been and gone.
local function autoShotOn()
    if C_Spell and C_Spell.IsAutoRepeatSpell then
        local ok, on = pcall(C_Spell.IsAutoRepeatSpell, AUTO_SHOT)
        return ok and on and true or false
    end
    if IsAutoRepeatSpell and GetSpellInfo then
        local name = GetSpellInfo(AUTO_SHOT)
        return (name and IsAutoRepeatSpell(name)) and true or false
    end
    return false
end

function syncEvents()   -- forward-declared local, see applyVisibility
    local want = isEnabled()
    if want == trackingOn then return end
    trackingOn = want
    for _, e in ipairs(EVENTS) do
        if want then eventFrame:RegisterEvent(e) else eventFrame:UnregisterEvent(e) end
    end
    for _, e in ipairs(UNIT_EVENTS) do
        if want then
            eventFrame:RegisterUnitEvent(e, "player")
        else
            eventFrame:UnregisterEvent(e)
        end
    end
    if want then
        inCombat    = UnitAffectingCombat("player") and true or false
        st.shooting = autoShotOn()
        st.castGUID, st.channeling = nil, false
        refreshSpeed()
        -- Seeded as already through the cooldown, so nothing counts down before
        -- a shot has actually been seen.
        startCycle(GetTime() - st.curSpeed, st.curSpeed)
        applyAlpha()
    end
end

local function onCastSucceeded(castGUID, spellID)
    local now = GetTime()
    if castGUID and castGUID == st.castGUID then st.castGUID = nil end

    if spellID == AUTO_SHOT or AIMED_SHOT[spellID] then
        refreshSpeed()
        st.feignArmed = false
        startCycle(now, (st.curSpeed > 0) and st.curSpeed or st.speed)
    elseif spellID == FEIGN_DEATH then
        feignReset(now)
        st.feignArmed = true
    elseif TRUESHOT_AURA[spellID] then
        st.feignArmed = false
        feignReset(now)
    else
        st.feignArmed = false
        -- Marked here as well as at cast start, for whichever of the two the
        -- client actually sends; the first one wins.
        if MULTI_SHOT[spellID] and (now - st.multiAt) > MULTI_TINT then st.multiAt = now end
    end
end

eventFrame:SetScript("OnEvent", function(_, event, arg1, arg2, arg3)
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        onCastSucceeded(arg2, arg3)

    elseif event == "UNIT_SPELLCAST_START" then
        local now = GetTime()
        st.feignArmed = false
        if arg3 ~= AUTO_SHOT then st.castGUID, st.castAt = arg2, now end
        if MULTI_SHOT[arg3] and (now - st.multiAt) > MULTI_TINT then st.multiAt = now end

    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_INTERRUPTED"
        or event == "UNIT_SPELLCAST_FAILED" then
        -- Matched by GUID: pressing something mid-Aimed Shot fails THAT press,
        -- and the cast still in progress mustn't be forgotten because of it.
        if arg2 and arg2 == st.castGUID then st.castGUID = nil end

    elseif event == "UNIT_SPELLCAST_FAILED_QUIET" then
        -- Auto Shot tried to start and couldn't. Only once the cooldown's over,
        -- since that's the only time it tries: one arriving in the cooldown's
        -- last half second would otherwise push it back.
        local s = rtSettings() or DEFAULTS
        local now = GetTime()
        if arg3 == AUTO_SHOT and s.retryDelay ~= false and st.shooting
            and not isCasting(now) and now >= cooldownEnd(WINDUP_TIME * st.haste) then
            st.retryUntil = now + RETRY_DELAY
        end

    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        st.channeling = true

    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        st.channeling = false

    elseif event == "UNIT_RANGEDDAMAGE" then
        refreshSpeed()

    elseif event == "START_AUTOREPEAT_SPELL" then
        st.shooting = true
        applyAlpha()

    elseif event == "STOP_AUTOREPEAT_SPELL" then
        st.shooting = false
        applyAlpha()

    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        if arg1 == RANGED_SLOT then refreshSpeed() end

    elseif event == "PLAYER_REGEN_DISABLED" then
        inCombat = true
        applyAlpha()

    elseif event == "PLAYER_REGEN_ENABLED" then
        inCombat = false
        applyAlpha()

    elseif event == "PLAYER_ENTERING_WORLD" then
        applyAll()
    end
end)

-- Jumping out of Feign Death is getting up too, and a jump in place never shows
-- up in GetUnitSpeed.
if JumpOrAscendStart then
    hooksecurefunc("JumpOrAscendStart", function()
        if st.feignArmed then
            st.feignArmed = false
            feignReset(GetTime())
        end
    end)
end

getOrCreate():SetScript("OnUpdate", onUpdate)

-- ── Edit mode ────────────────────────────────────────────────────────────────
local function enterMoveMode()
    local f = getOrCreate()
    editing = true
    applyLayout()   -- draws the placeholder

    f:SetFrameStrata("TOOLTIP")
    addon.ShowEditBox(f)
    f:EnableMouse(true)
    -- Movement starts on mouse down; a net move under 4px is a click that opens
    -- the X/Y editor. Same handling as the melee bars.
    f:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        self._clickX, self._clickY = GetCursorPosition()
        local scale = self:GetEffectiveScale()
        local cx, cy = self:GetCenter()
        self._dragBaseX,   self._dragBaseY   = cx or 0, cy or 0
        self._dragCursorX, self._dragCursorY = self._clickX / scale, self._clickY / scale
        self._dragging = true
    end)
    f:SetScript("OnMouseUp", function(self, button)
        if button ~= "LeftButton" then return end
        self._dragging = false
        local x, y = GetCursorPosition()
        local sx, sy = self._clickX or x, self._clickY or y
        if math.abs(x - sx) < 4 and math.abs(y - sy) < 4 and addon.UI then
            addon.UI.OpenPositionEditor(addon.RangedTimer, self)
        end
    end)
end

local function leaveMoveMode()
    local f = getOrCreate()
    editing = false
    f._dragging = false
    f:SetFrameStrata("MEDIUM")
    addon.HideEditBox(f)
    f:EnableMouse(false)
    f:SetScript("OnMouseDown", nil)
    f:SetScript("OnMouseUp",   nil)
    f.clip:Hide()
    applyLayout()
end

addon.RangedTimer = {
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
}

UI.RegisterMovable("RangedTimer")
UI.movableLabels.RangedTimer = "Ranged Swing Timer"
