-- Frames module: Dark Mode. Loads after Frames.lua, whose darkValue decides what
-- is darkened and how far.
local addon = _G.DrievEssentials
if not (addon and addon.Frames) then return end

local Frames = addon.Frames

-- Darkening is desaturate-then-tint: the gold and stone of Blizzard's art go grey
-- first, so every piece lands on the same neutral shade instead of a dim brown.
-- The player and target sheets are painted by Frames.lua, which also owns the
-- coloured elite dragon over them; this file covers everything else.

-- Interface\Minimap\MiniMap-TrackingBorder, the ring around every minimap
-- button — Blizzard's and LibDBIcon's alike.
local TRACKING_BORDER = 136430

-- What a texture looked like before we first touched it, and the shade it is
-- painted at now. Weak keys: a texture that goes away takes its entry with it.
local orig    = setmetatable({}, { __mode = "k" })
local painted = setmetatable({}, { __mode = "k" })
local sticky  = setmetatable({}, { __mode = "k" })
local guard   = false

local function paint(tex, v)
    if not (tex and tex.SetVertexColor) then return end
    if not orig[tex] then
        local r, g, b, a = tex:GetVertexColor()
        local desat = tex.IsDesaturated and tex:IsDesaturated() or false
        orig[tex] = { r or 1, g or 1, b or 1, a or 1, desat }
    end
    painted[tex] = v
    guard = true
    if tex.SetDesaturated then tex:SetDesaturated(true) end
    tex:SetVertexColor(v, v, v, orig[tex][4])
    guard = false
end

local function unpaint(tex)
    if painted[tex] == nil then return end
    local o = orig[tex]
    painted[tex] = nil
    -- Forgotten, so the next paint re-reads the stock look rather than trusting
    -- one captured before whatever changed it since.
    orig[tex] = nil
    guard = true
    if tex.SetDesaturated then tex:SetDesaturated(o[5]) end
    tex:SetVertexColor(o[1], o[2], o[3], o[4])
    guard = false
end

-- For art Blizzard recolours on its own schedule (an action button re-tints its
-- border as it updates): our shade is put back after each of its calls.
local function makeSticky(tex)
    if not tex or sticky[tex] then return end
    sticky[tex] = true
    hooksecurefunc(tex, "SetVertexColor", function(self)
        if guard then return end
        local v = painted[self]
        if v then
            guard = true
            self:SetVertexColor(v, v, v)
            guard = false
        end
    end)
end

-- ── Collectors ───────────────────────────────────────────────────────────────
-- Each fills a list with the textures of one group. Everything is looked up by
-- name and nil-checked: which of these exist varies between Classic Era builds,
-- and whatever is missing is simply skipped.
local function add(list, tex)
    if tex and tex.SetVertexColor and not list[tex] then
        list[tex] = true
        list[#list + 1] = tex
    end
end

local function normalTexture(button)
    return button and button.GetNormalTexture and button:GetNormalTexture()
end

-- Calls fn on each argument that exists. Not ipairs over a table literal: that
-- stops at the first missing global and silently skips everything after it.
local function each(fn, ...)
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if v then fn(v) end
    end
end

local function unitFrameArt(list)
    local tot = TargetFrameToT
    add(list, TargetFrameToTTextureFrameTexture)
    add(list, tot and tot.textureFrame and tot.textureFrame.texture)
    add(list, PetFrameTexture)
    for i = 1, 4 do
        add(list, _G["PartyMemberFrame" .. i .. "Texture"])
        add(list, _G["PartyMemberFrame" .. i .. "PetFrameTexture"])
        local m = PartyFrame and PartyFrame["MemberFrame" .. i]
        if m then
            add(list, m.Texture)
            if m.PartyMemberOverlay then add(list, m.PartyMemberOverlay.Texture) end
            if m.PetFrame then add(list, m.PetFrame.Texture) end
        end
    end
end

-- Additive textures are glows and highlights, not frame art: darkening one only
-- makes it vanish.
local function isArt(tex)
    return tex:IsObjectType("Texture") and (not tex.GetBlendMode or tex:GetBlendMode() ~= "ADD")
end

local function isTrackingBorder(tex)
    local t = tex:GetTexture()
    if t == TRACKING_BORDER then return true end
    return type(t) == "string" and t:lower():find("minimap%-trackingborder") ~= nil
end

-- Buttons are the direct children of these frames; their ring is one of the
-- button's own regions. One level deep on purpose: the minimap also parents
-- every map pin other addons draw, and there can be hundreds of those.
local function scanButtons(parent, list)
    if not (parent and parent.GetChildren) then return end
    for _, child in ipairs({ parent:GetChildren() }) do
        -- Our own button's ring is tinted red on purpose.
        if child ~= addon.minimapButton then
            for _, region in ipairs({ child:GetRegions() }) do
                if region:IsObjectType("Texture") and isTrackingBorder(region) then
                    add(list, region)
                end
            end
        end
    end
end

local function minimapArt(list)
    add(list, MinimapBorder)
    add(list, MinimapBorderTop or (MinimapCluster and MinimapCluster.BorderTop))
    each(function(btn)
        add(list, normalTexture(btn))
        add(list, btn.GetPushedTexture and btn:GetPushedTexture())
        add(list, btn.GetDisabledTexture and btn:GetDisabledTexture())
    end, MinimapZoomIn, MinimapZoomOut)
    add(list, MiniMapTrackingBorder)
    add(list, MiniMapMailBorder)
    add(list, MiniMapBattlefieldBorder)
    add(list, MiniMapWorldBorder)
    add(list, MiniMapLFGFrameBorder)
    scanButtons(Minimap, list)
    scanButtons(MinimapBackdrop, list)
    scanButtons(MinimapCluster, list)
    -- The clock: its frame art, not the time drawn on it.
    if TimeManagerClockButton then
        for _, region in ipairs({ TimeManagerClockButton:GetRegions() }) do
            if isArt(region) then add(list, region) end
        end
    end
end

local function castBarArt(list)
    each(function(bar) add(list, bar.Border) end,
        PlayerCastingBarFrame, CastingBarFrame, PetCastingBarFrame,
        TargetFrameSpellBar, TargetFrame and TargetFrame.spellbar)
    add(list, CastingBarFrameBorder)
end

local BUTTON_BARS = {
    { "ActionButton", 12 }, { "MultiBarBottomLeftButton", 12 },
    { "MultiBarBottomRightButton", 12 }, { "MultiBarRightButton", 12 },
    { "MultiBarLeftButton", 12 }, { "BonusActionButton", 12 },
    { "PetActionButton", 10 }, { "StanceButton", 10 }, { "ShapeshiftButton", 10 },
}

-- Returns the list of art and, separately, the button rings that need to be
-- sticky.
local function actionBarArt(list, rings)
    for i = 0, 3 do
        add(list, _G["MainMenuBarTexture" .. i])
        add(list, _G["MainMenuMaxLevelBar" .. i])
        add(list, _G["MainMenuXPBarTexture" .. i])
        add(list, _G["ReputationWatchBarTexture" .. i])
        add(list, _G["ReputationXPBarTexture" .. i])
    end
    add(list, MainMenuBarTextureExtender)
    add(list, MainMenuBarLeftEndCap)
    add(list, MainMenuBarRightEndCap)
    local caps = MainActionBar and MainActionBar.EndCaps
    if caps then
        add(list, caps.LeftEndCap)
        add(list, caps.RightEndCap)
    end
    for i = 0, 1 do add(list, _G["SlidingActionBarTexture" .. i]) end
    local stance = StanceBar or StanceBarFrame
    if stance then
        add(list, stance.BackgroundArtLeft)
        add(list, stance.BackgroundArtMiddle)
        add(list, stance.BackgroundArtRight)
    end
    for _, spec in ipairs(BUTTON_BARS) do
        for i = 1, spec[2] do
            local tex = normalTexture(_G[spec[1] .. i])
            add(list, tex)
            add(rings, tex)
        end
    end
    for i = 0, 3 do
        local tex = normalTexture(_G["CharacterBag" .. i .. "Slot"])
        add(list, tex)
        add(rings, tex)
    end
    local backpack = normalTexture(MainMenuBarBackpackButton)
    add(list, backpack)
    add(rings, backpack)
end

-- `offset` lifts a group above the base shade: the action bar and cast bar art
-- starts out much darker than the frame sheets, and at the same value it would
-- go almost black.
local GROUPS = {
    { key = "unitFrames", offset = 0,    collect = unitFrameArt },
    { key = "minimap",    offset = 0,    collect = minimapArt   },
    { key = "castBars",   offset = 0.10, collect = castBarArt   },
    { key = "actionBars", offset = 0.25, collect = actionBarArt },
}

-- ── Apply ────────────────────────────────────────────────────────────────────
-- Every group is re-collected each pass: buttons from other addons and load-
-- on-demand frames (the clock) turn up later, and a texture turned off must be
-- found again to be handed back.
local function applyDark()
    for _, group in ipairs(GROUPS) do
        local list, rings = {}, {}
        group.collect(list, rings)
        local v = Frames.darkValue(group.key)
        if v then v = math.min(1, v + group.offset) end
        for _, tex in ipairs(list) do
            if v then paint(tex, v) else unpaint(tex) end
        end
        if v then
            for _, tex in ipairs(rings) do makeSticky(tex) end
        end
    end
    Frames.paintBorders()
end

Frames.applyDark = applyDark

-- LibDBIcon announces each button it builds, so one created long after login
-- (an addon loaded on demand) is still caught. Looked up at login rather than
-- now: the copy that wins is whichever addon loaded it, possibly after us.
local watchingIcons = false

local function watchIcons()
    if watchingIcons then return end
    local ldbi = LibStub and LibStub("LibDBIcon-1.0", true)
    if not (ldbi and ldbi.RegisterCallback) then return end
    watchingIcons = true
    ldbi.RegisterCallback(Frames, "LibDBIcon_IconCreated", function()
        if Frames.isEnabled() and Frames.darkValue("minimap") then applyDark() end
    end)
end

-- Late arrivals: other addons' minimap buttons appear over the first few seconds
-- after login, and the clock lives in a load-on-demand addon.
local late = CreateFrame("Frame")
late:RegisterEvent("PLAYER_ENTERING_WORLD")
late:RegisterEvent("ADDON_LOADED")
late:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" then
        if name == "Blizzard_TimeManager" and Frames.isEnabled() then applyDark() end
        return
    end
    watchIcons()
    if not Frames.isEnabled() then return end
    applyDark()
    C_Timer.After(3, function()
        if Frames.isEnabled() then applyDark() end
    end)
end)
