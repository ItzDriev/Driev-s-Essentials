local addonName, addon = ...

local UI = addon.UI

-- Two bars for casters, ported from the "5SR" and "Tick" bars of the user's
-- "Mana Bar" WeakAura group:
--
--   5 Second Rule — drains over the five seconds after you spend mana, while
--                   spirit-based regeneration is switched off.
--   Mana Tick     — fills over the two seconds between server regen ticks, so
--                   the next one can be seen coming.
--
-- Neither has a server event to read. Both are inferred from how the player's
-- own mana moves, exactly as the WeakAura did — but drawn from one OnUpdate
-- instead of WeakAuras states, and with the tick's loop worked out from one
-- anchor time and a measured period rather than a chain of 2s C_Timers
-- re-arming each other.

local WHITE       = "Interface\\Buttons\\WHITE8x8"
local DEFAULT_BAR = "Interface\\TargetingFrame\\UI-StatusBar"
local CAST_SPARK  = "Interface\\CastingBar\\UI-CastingBar-Spark"
-- The swing timer's soft glow. Core carries its own copy: a texture has to live
-- inside an addon folder, and the swing timer may not be installed.
local GLOW_SPARK  = "Interface\\AddOns\\DrievsEssentials\\Textures\\Square_AlphaGradient.tga"
local MANA        = 0   -- Enum.PowerType.Mana; UnitPower wants the number
local TEXT_INSET  = 4

-- texture, blend mode per spark style
local SPARK_STYLES = {
    cast  = { CAST_SPARK, "ADD" },
    glow  = { GLOW_SPARK, "ADD" },
    solid = { WHITE,      "BLEND" },
}

local FSR_DURATION  = 5
local TICK_INTERVAL = 2
-- A gain this close behind the last observed tick is something else landing
-- (a potion, Life Tap, a totem) rather than the next tick. The WeakAura's
-- `tickDuration - 0.25`.
local TICK_GUARD    = 0.25
-- The server's regen tick is nominally 2s, but a loop drawn at exactly 2.000
-- drifts off the real one wherever no tick can be seen (full mana, the 5SR):
-- the true cadence runs a touch long. So the period is MEASURED from the gaps
-- between observed ticks, and only seeded with 2.
local PERIOD_MIN, PERIOD_MAX = 1.9, 2.2
-- A gap this far off a whole number of periods isn't tick-to-tick (a potion
-- was taken for a tick), so it teaches the estimate nothing.
local PERIOD_TOLERANCE = 0.15
-- Periods averaged in full before the estimate starts to forget old ones, so
-- it settles quickly and then keeps following the server if the cadence moves.
local PERIOD_SETTLE    = 20
-- Longest gap trusted to count its periods by rounding.
local PERIOD_MAX_SPAN  = 30
-- How far apart a mana drop and a completed cast can arrive and still be one
-- spend. Both come off the same server spell-go, but the power update and the
-- cast event are separate messages and either can land first.
local SPEND_WINDOW  = 0.4
local PREVIEW_SECONDS = 15
-- Warriors and rogues have no mana to tick. Druids keep theirs in every form.
local NO_MANA = { WARRIOR = true, ROGUE = true }

-- ── Settings ─────────────────────────────────────────────────────────────────
-- Both bars share one shape, so every control on the settings page is written
-- once and pointed at either. Defaults follow the WeakAura: its size, its
-- colours, its fill directions and its tall additive spark.
local function barDefaults(o)
    return {
        enabled      = false,
        width        = 252,
        height       = 16,
        texture      = "Blizzard",
        color        = o.color,
        barOpacity   = 100,
        -- "fill" runs empty -> full over the period, "drain" full -> empty.
        direction    = o.direction,
        reverse      = false,      -- grow from the right edge instead
        bgColor      = { 0, 0, 0 },
        bgOpacity    = 50,
        border       = true,
        borderColor  = { 0, 0, 0 },
        borderSize   = 1,
        spark        = true,
        -- "cast" is the cast bar's own spark, blended additively like the
        -- WeakAura's. "glow" is the swing timer's soft gradient, also additive.
        -- "solid" is a flat opaque line that marks a hard edge.
        sparkStyle   = "cast",
        sparkWidth   = 10,
        sparkHeight  = 30,
        sparkColor   = { 1, 1, 1 },
        showText     = false,      -- seconds left in the current period
        textAlign    = "CENTER",
        font         = addon.Font.New({ size = 12 }),
        -- Percentages, per combat state, like every other opacity in the addon.
        opacity      = 100,
        opacityOOC   = 100,
        hideIdle      = o.hideIdle,       -- 5SR: hidden while no rule is running
        hideFull      = o.hideFull,       -- tick: hidden while mana is full
        hideDuringFSR = o.hideDuringFSR,  -- tick: hidden while the 5SR runs
        px = nil, py = nil,               -- absent until first moved
    }
end

local DEFAULTS = {
    fsr  = barDefaults({ color = { 1, 0.627, 0.675 }, direction = "drain",
                         hideIdle = true }),
    tick = barDefaults({ color = { 0.773, 0.925, 1 }, direction = "fill",
                         hideFull = false, hideDuringFSR = false }),
}

addon.RegisterDefaults("ticks", DEFAULTS)
addon.RegisterProfileSection({ key = "ticks", label = "Ticks", order = 31,
    settings = { "ticks" } })

local BAR_KEYS = { "fsr", "tick" }

local function barData(key)
    local s = addon.db and addon.db.settings and addon.db.settings.ticks
    return s and s[key]
end

local function classHasMana()
    local _, token = UnitClass("player")
    return not NO_MANA[token]
end

local function isEnabled(key)
    local d = barData(key)
    return (d and d.enabled and classHasMana()) and true or false
end

local function anyEnabled()
    return isEnabled("fsr") or isEnabled("tick")
end

-- ── Tracking ─────────────────────────────────────────────────────────────────
local mana, manaMax = 0, 0
local fsrEnd = 0              -- the rule is running while GetTime() < fsrEnd
local tickAnchor              -- time of a real tick; nil until one is seen
local lastTickSeen = 0
-- Survives loading screens: the server's cadence doesn't change with the zone.
local tickPeriod  = TICK_INTERVAL
local periodCount = 0         -- periods' worth of evidence behind tickPeriod
-- One spend shows up as a mana drop AND a completed cast, in either order. The
-- first to arrive leaves its time here and the second pairs with it.
local dropAt, castAt
-- Set while a cast with a cast time is in progress, so a drop at any point
-- during it still pairs with its completion.
local castStartAt
-- On while either bar is, so the events are registered and mana is polled.
local tracking = false

local function startFSR(now)
    fsrEnd = now + FSR_DURATION
    dropAt, castAt = nil, nil
end

-- `gap` is the time between two accepted ticks, which may span several unseen
-- ones (full mana in between). A gap of n periods carries n periods' worth of
-- evidence — its timing error is spread over all of them — so it moves the
-- estimate n times as far as a single one would.
local function learnPeriod(gap)
    local n = math.floor(gap / tickPeriod + 0.5)
    if n < 1 or n > PERIOD_MAX_SPAN then return end
    if math.abs(gap - n * tickPeriod) > PERIOD_TOLERANCE then return end
    -- A plain running mean until PERIOD_SETTLE periods are in, then a moving
    -- average with that horizon.
    local w = math.max(n / (periodCount + n), math.min(0.5, n / PERIOD_SETTLE))
    tickPeriod  = tickPeriod + (gap / n - tickPeriod) * w
    tickPeriod  = math.max(PERIOD_MIN, math.min(PERIOD_MAX, tickPeriod))
    periodCount = periodCount + n
end

local function onPower(now)
    local cur = UnitPower("player", MANA) or 0
    manaMax   = UnitPowerMax("player", MANA) or 0
    if cur > mana then
        -- Every gain is a candidate tick. Once one has been seen, only a gain
        -- most of a period after it counts: anything sooner is a potion or a
        -- totem landing between ticks, and would yank the phase off true.
        if not tickAnchor then
            tickAnchor, lastTickSeen = now, now
        elseif now - lastTickSeen > tickPeriod - TICK_GUARD then
            learnPeriod(now - lastTickSeen)
            tickAnchor, lastTickSeen = now, now
        end
    elseif cur < mana then
        if castAt and now - castAt <= SPEND_WINDOW then
            startFSR(now)
        else
            dropAt = now
        end
    end
    mana = cur
end

-- The WeakAura compared mana against a value it only ever lowered here, so a
-- drop from anything at all (Mana Burn ten seconds earlier) armed the next free
-- cast. Pairing within a window keeps a mana spend and a cast together and
-- nothing else.
local function onCastSucceeded(now)
    if dropAt and dropAt >= (castStartAt or now) - SPEND_WINDOW then
        startFSR(now)
    else
        castAt = now
    end
    castStartAt = nil
end

local function resetTracking()
    mana       = UnitPower("player", MANA) or 0
    manaMax    = UnitPowerMax("player", MANA) or 0
    dropAt, castAt, castStartAt = nil, nil, nil
end

-- ── Frames ───────────────────────────────────────────────────────────────────
-- Combat state for the two opacity settings, latched from REGEN_DISABLED /
-- ENABLED rather than read from InCombatLockdown, which isn't reliably set yet
-- while the entering-combat event is being handled. Same as the swing timer.
local inCombat = false
local previewUntil, previewStart = 0, 0
local previewTimer

local function isPreviewing(now)
    return (now or GetTime()) < previewUntil
end

local bars = {}

local function createBar(key, level)
    local f = CreateFrame("Frame", "DrievTicks_" .. key, UIParent, "BackdropTemplate")
    f:SetSize(252, 16)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, key == "fsr" and -240 or -220)
    f:SetFrameStrata("MEDIUM")
    f:SetFrameLevel(level)
    -- Deliberately not SetMovable: dragging is hand-rolled (see dragTick) so the
    -- drag can snap onto the centre line and onto the other bar.
    f:SetClampedToScreen(true)

    local fill = CreateFrame("StatusBar", nil, f)
    fill:SetMinMaxValues(0, 1)
    fill:SetValue(0)

    local spark = fill:CreateTexture(nil, "OVERLAY")
    spark:SetTexture(CAST_SPARK)
    spark:SetBlendMode("ADD")
    spark:Hide()

    -- Created from a font object so SetText is safe before settings exist.
    local text = fill:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    text:SetTextColor(1, 1, 1)
    text:SetText("")

    f:Hide()
    local bar = { key = key, frame = f, fill = fill, spark = spark, text = text }
    bars[key] = bar
    return bar
end

-- Tick drawn over the 5SR, as in the WeakAura group, for anyone stacking the
-- two on one mana bar.
createBar("fsr", 10)
createBar("tick", 20)

local function applyAlpha(bar)
    local d = barData(bar.key) or DEFAULTS[bar.key]
    if bar.editing then
        bar.frame:SetAlpha(1)
        return
    end
    local pct = (inCombat or isPreviewing()) and (d.opacity or 100) or (d.opacityOOC or 100)
    bar.frame:SetAlpha(math.max(0, math.min(100, pct)) / 100)
end

local function applyLayout(bar)
    local d   = barData(bar.key) or DEFAULTS[bar.key]
    local def = DEFAULTS[bar.key]
    local f, fill, spark = bar.frame, bar.fill, bar.spark

    local w, h = d.width or def.width, d.height or def.height
    f:SetSize(w, h)

    local border = (d.border ~= false) and math.max(1, d.borderSize or 1) or 0
    f:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = math.max(1, border) })
    local bg  = d.bgColor or def.bgColor
    f:SetBackdropColor(bg[1] or 0, bg[2] or 0, bg[3] or 0,
        math.max(0, math.min(100, d.bgOpacity or def.bgOpacity)) / 100)
    local bc  = d.borderColor or def.borderColor
    f:SetBackdropBorderColor(bc[1] or 0, bc[2] or 0, bc[3] or 0, border > 0 and 1 or 0)

    -- The fill sits inside the border, never under it.
    fill:ClearAllPoints()
    fill:SetPoint("TOPLEFT",      border, -border)
    fill:SetPoint("BOTTOMRIGHT", -border,  border)
    fill:SetStatusBarTexture(addon.FetchMedia("statusbar", d.texture) or DEFAULT_BAR)
    local c = d.color or def.color
    fill:SetStatusBarColor(c[1] or 1, c[2] or 1, c[3] or 1,
        math.max(0, math.min(100, d.barOpacity or 100)) / 100)
    if fill.SetReverseFill then fill:SetReverseFill(d.reverse == true) end

    local style = SPARK_STYLES[d.sparkStyle] or SPARK_STYLES.cast
    local sc = d.sparkColor or def.sparkColor
    -- Texture before tint: SetTexture resets the vertex colour.
    spark:SetTexture(style[1])
    spark:SetBlendMode(style[2])
    spark:SetVertexColor(sc[1] or 1, sc[2] or 1, sc[3] or 1)
    spark:SetSize(math.max(1, d.sparkWidth or def.sparkWidth),
        math.max(1, d.sparkHeight or def.sparkHeight))

    local cfg = addon.Font.Block(d, "font")
    addon.Font.ApplyAt(bar.text, cfg, def.font, {
        fill = fill, inset = TEXT_INSET,
        justifyH = d.textAlign or "CENTER", justifyV = "MIDDLE",
    })
    addon.Font.ApplyColor(bar.text, cfg, def.font, 1, 1, 1)

    -- Cached for the render path, so it never reads settings per frame.
    bar.innerW    = math.max(1, w - border * 2)
    bar.drain     = d.direction == "drain"
    bar.reverse   = d.reverse == true
    bar.sparkOn   = d.spark ~= false
    bar.textOn    = d.showText == true
    bar.lastValue, bar.lastText = nil, nil

    applyAlpha(bar)
    if addon.RefreshEditBoxes then addon.RefreshEditBoxes() end
end

-- `frac` is how far through its period the bar is (0 at the start, 1 at the
-- end), or nil for "nothing running". Direction decides what that looks like.
local function renderBar(bar, frac, left)
    local value = 0
    if frac then value = bar.drain and (1 - frac) or frac end
    if bar.lastValue ~= value then
        bar.lastValue = value
        bar.fill:SetValue(value)
    end

    if bar.sparkOn and frac and value > 0.001 and value < 0.999 then
        local x = value * bar.innerW
        if bar.reverse then x = bar.innerW - x end
        bar.spark:SetPoint("CENTER", bar.fill, "LEFT", x, 0)
        bar.spark:Show()
    else
        bar.spark:Hide()
    end

    -- SetText re-lays out the string, so only when the tenth actually changes.
    local text = (bar.textOn and frac and left) and string.format("%.1f", left) or ""
    if bar.lastText ~= text then
        bar.lastText = text
        bar.text:SetText(text)
    end
end

-- What each bar shows right now: whether it's up at all, how far through its
-- period it is, and the seconds left. A preview runs both on a fake loop.
local function fsrState(now, d)
    if isPreviewing(now) then
        local t = (now - previewStart) % FSR_DURATION
        return true, t / FSR_DURATION, FSR_DURATION - t
    end
    local left = fsrEnd - now
    if left > 0 then
        return true, 1 - left / FSR_DURATION, left
    end
    return not d.hideIdle, nil, nil
end

local function tickState(now, d)
    if isPreviewing(now) then
        local t = (now - previewStart) % TICK_INTERVAL
        return true, t / TICK_INTERVAL, TICK_INTERVAL - t
    end
    if d.hideFull and manaMax > 0 and mana >= manaMax then return false end
    if d.hideDuringFSR and fsrEnd > now then return false end
    -- Before the first tick there's no phase to draw, so the bar sits empty.
    if not tickAnchor then return true, nil, nil end
    local t = (now - tickAnchor) % tickPeriod
    return true, t / tickPeriod, tickPeriod - t
end

local STATE = { fsr = fsrState, tick = tickState }

local driver = CreateFrame("Frame")

local function onUpdate()
    local now = GetTime()
    -- Polled every frame as well as evented. Anchored on UNIT_POWER_FREQUENT
    -- alone, the bar was filmed finishing anywhere from 0 to 4 frames (60fps)
    -- after the mana bar's jump — consistent with the event trailing the value
    -- the mana bar redraws from by a varying amount. Polling sees the change on
    -- the frame UnitPower does. Whichever notices first handles it; the other
    -- then finds nothing new.
    if tracking and (UnitPower("player", MANA) or 0) ~= mana then onPower(now) end
    for _, key in ipairs(BAR_KEYS) do
        local bar = bars[key]
        if bar.editing then
            if bar.frame._dragging and bar.dragTick then bar.dragTick() end
        elseif isEnabled(key) then
            local shown, frac, left = STATE[key](now, barData(key))
            if shown then
                renderBar(bar, frac, left)
                if not bar.frame:IsShown() then bar.frame:Show() end
            elseif bar.frame:IsShown() then
                bar.frame:Hide()
            end
        end
    end
end

-- The loop only runs while there's something to draw or drag.
local function syncDriver()
    local want = anyEnabled() or bars.fsr.editing or bars.tick.editing
    driver:SetScript("OnUpdate", want and onUpdate or nil)
end

-- ── Events ───────────────────────────────────────────────────────────────────
local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")

local UNIT_EVENTS = {
    "UNIT_POWER_FREQUENT", "UNIT_MAXPOWER",
    "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED",
}
local function syncEvents()
    local want = anyEnabled()
    if want == tracking then return end
    tracking = want
    for _, e in ipairs(UNIT_EVENTS) do
        if want then events:RegisterUnitEvent(e, "player") else events:UnregisterEvent(e) end
    end
    if want then
        events:RegisterEvent("PLAYER_REGEN_DISABLED")
        events:RegisterEvent("PLAYER_REGEN_ENABLED")
        -- Direct query: switching on mid-fight misses the entering-combat event.
        inCombat = UnitAffectingCombat("player") and true or false
        resetTracking()
    else
        events:UnregisterEvent("PLAYER_REGEN_DISABLED")
        events:UnregisterEvent("PLAYER_REGEN_ENABLED")
    end
end

local function applyVisibility(bar)
    if bar.editing then return end
    -- Shown by the render loop once it has something to draw; hidden here so a
    -- bar switched off disappears at once rather than freezing mid-fill.
    if not isEnabled(bar.key) then bar.frame:Hide() end
end

local function applyPosition(bar)
    local d = barData(bar.key)
    if d and d.px and d.py then
        bar.frame:ClearAllPoints()
        bar.frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", d.px, d.py)
    end
end

local function applyAll()
    syncEvents()
    for _, key in ipairs(BAR_KEYS) do
        local bar = bars[key]
        applyLayout(bar)
        applyPosition(bar)
        applyVisibility(bar)
    end
    syncDriver()
end

events:SetScript("OnEvent", function(_, event)
    local now = GetTime()
    if event == "UNIT_POWER_FREQUENT" or event == "UNIT_MAXPOWER" then
        -- Not filtered on the power type: a druid's mana moves under a form's
        -- energy or rage, and re-reading an unchanged value is a no-op.
        onPower(now)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        onCastSucceeded(now)
    elseif event == "UNIT_SPELLCAST_START" then
        castStartAt = now
    elseif event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        castStartAt = nil
    elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
        inCombat = event == "PLAYER_REGEN_DISABLED"
        for _, key in ipairs(BAR_KEYS) do applyAlpha(bars[key]) end
    elseif event == "PLAYER_ENTERING_WORLD" then
        inCombat = UnitAffectingCombat("player") and true or false
        resetTracking()
        applyAll()
    end
end)

-- Both bars run a fake loop for a while, so the settings can be judged without
-- going and casting something. Re-clicking restarts it.
local function preview()
    previewStart = GetTime()
    previewUntil = previewStart + PREVIEW_SECONDS
    for _, key in ipairs(BAR_KEYS) do applyAlpha(bars[key]) end
    if previewTimer then previewTimer:Cancel() end
    previewTimer = C_Timer.NewTimer(PREVIEW_SECONDS, function()
        previewTimer, previewUntil = nil, 0
        for _, key in ipairs(BAR_KEYS) do applyAlpha(bars[key]) end
    end)
end

-- ── Edit mode ────────────────────────────────────────────────────────────────
-- Each bar is its own movable, so either can be parked in the Modules list. A
-- drag snaps to the screen's vertical centre line and onto the other bar's
-- centre, which is what stacking both on one mana bar wants.
local SNAP_DISTANCE = 15

local function makeMovable(bar, label)
    local f = bar.frame
    local other = bars[bar.key == "fsr" and "tick" or "fsr"]

    local function setPosition(x, y)
        f:ClearAllPoints()
        f:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
    end

    local function getPosition()
        local x, y = f:GetCenter()
        return x or 0, y or 0
    end

    function bar.dragTick()
        local cx, cy = GetCursorPosition()
        local scale = f:GetEffectiveScale()
        local x = (f._dragBaseX or 0) + cx / scale - (f._dragCursorX or 0)
        local y = (f._dragBaseY or 0) + cy / scale - (f._dragCursorY or 0)

        local mid = (UIParent:GetWidth() or 0) / 2
        if math.abs(x - mid) <= SNAP_DISTANCE then x = mid end
        if other.editing and other.frame:IsShown() then
            local ox, oy = other.frame:GetCenter()
            if ox and math.abs(x - ox) <= SNAP_DISTANCE then x = ox end
            if oy and math.abs(y - oy) <= SNAP_DISTANCE then y = oy end
        end
        setPosition(x, y)
    end

    local function enterMoveMode()
        bar.editing = true
        applyLayout(bar)
        f:Show()
        -- A still frame part-way through, so the spark and text are there to
        -- judge. The render loop leaves an editing bar alone.
        renderBar(bar, 0.6, 1.4)

        f:SetFrameStrata("TOOLTIP")
        addon.ShowEditBox(f)
        f:EnableMouse(true)
        -- Same click-vs-drag handling as the swing timer: movement starts on
        -- mouse down, and a net move under 4px is a click that opens the X/Y
        -- editor.
        f:SetScript("OnMouseDown", function(self, button)
            if button ~= "LeftButton" then return end
            self._clickX, self._clickY = GetCursorPosition()
            local scale = self:GetEffectiveScale()
            local x, y = self:GetCenter()
            self._dragBaseX,   self._dragBaseY   = x or 0, y or 0
            self._dragCursorX, self._dragCursorY = self._clickX / scale, self._clickY / scale
            self._dragging = true
        end)
        f:SetScript("OnMouseUp", function(self, button)
            if button ~= "LeftButton" then return end
            self._dragging = false
            local x, y = GetCursorPosition()
            local sx, sy = self._clickX or x, self._clickY or y
            if math.abs(x - sx) < 4 and math.abs(y - sy) < 4 and addon.UI then
                addon.UI.OpenPositionEditor(bar.movable, self)
            end
        end)
        syncDriver()
    end

    local function leaveMoveMode()
        bar.editing = false
        f._dragging = false
        f:SetFrameStrata("MEDIUM")
        addon.HideEditBox(f)
        f:EnableMouse(false)
        f:SetScript("OnMouseDown", nil)
        f:SetScript("OnMouseUp",   nil)
        f:Hide()   -- the render loop brings it back if it has anything to show
        applyLayout(bar)
        syncDriver()
    end

    local function savePosition()
        local d = barData(bar.key)
        if not d then return end
        local x, y = f:GetCenter()
        d.px, d.py = x, y
    end

    bar.movable = {
        label           = label,
        getFrame        = function() return f end,
        enterMoveMode   = enterMoveMode,
        leaveMoveMode   = leaveMoveMode,
        savePosition    = savePosition,
        getPosition     = getPosition,
        setPosition     = setPosition,
        applyVisibility = function() applyVisibility(bar) end,
        isEnabled       = function() return isEnabled(bar.key) end,
    }
    return bar.movable
end

addon.TicksFSR  = makeMovable(bars.fsr,  "5 Second Rule")
addon.TicksTick = makeMovable(bars.tick, "Mana Tick")
UI.RegisterMovable("TicksFSR")
UI.RegisterMovable("TicksTick")
UI.movableLabels.TicksFSR  = "5 Second Rule"
UI.movableLabels.TicksTick = "Mana Tick"

addon.Ticks = {
    applyAll       = applyAll,
    applyLayout    = function(key) applyLayout(bars[key]) end,
    isEnabled      = isEnabled,
    classHasMana   = classHasMana,
    preview        = preview,
    previewSeconds = PREVIEW_SECONDS,
    movable        = function(key) return bars[key].movable end,
    defaults       = DEFAULTS,
    -- The measured tick period, and how many periods of evidence it rests on
    -- (0 while it's still the 2s seed). Shown on the Mana Tick page.
    tickPeriod     = function() return tickPeriod, periodCount end,
}
