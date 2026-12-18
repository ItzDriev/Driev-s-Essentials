local addonName, addon = ...

local NAMES_CVARS = {
    "UnitNameFriendlyPlayerName",
    "UnitNameFriendlyPetName",
    "UnitNameFriendlyGuardianName",
    "UnitNameFriendlyTotemName",
}

-- Interact Key (SoftTargetInteract): 1 = off, 3 = on.
local INTERACT_CVAR = "SoftTargetInteract"
local INTERACT_OFF, INTERACT_ON = 1, 3

local function raidSettings()
    return addon.db and addon.db.settings and addon.db.settings.raid
end

-- Class filter at the top of the Raid tab. Off: the tab applies to every class.
-- On: only to the classes ticked in s.classes (none ticked = none at all).
local function classAllowed(s)
    if not s.classFilter then return true end
    local _, token = UnitClass("player")
    return token ~= nil and type(s.classes) == "table" and s.classes[token] == true
end

-- The master switch, narrowed by the class filter. Every raid-tab setting reads
-- this rather than s.enabled, so a filtered-out class behaves as "master off".
local function raidActive(s)
    return s and s.enabled and classAllowed(s) or false
end

-- Leading a raid needs the very things these settings turn off — friendly names
-- to spot who's out of position, chat bubbles to read a callout going past. So
-- either rank can opt the whole block out. Both off by default: the settings
-- apply regardless of rank until you say otherwise.
--
-- UnitIsGroupAssistant is false for the leader (leader is its own rank, not a
-- superset), which is why these are two independent checkboxes rather than one
-- "not a plain member" gate.
local function rankSuppressed()
    local s = raidSettings()
    if not raidActive(s) then return false end
    if s.skipIfLeader and UnitIsGroupLeader and UnitIsGroupLeader("player") then
        return true
    end
    if s.skipIfAssist and UnitIsGroupAssistant and UnitIsGroupAssistant("player") then
        return true
    end
    return false
end

-- All instance checks go through the State gate.
-- Returns false when the API hasn't settled yet (safe default: no CVars applied).
local function effectiveRaidLike()
    local S = addon.State
    if not S or not S.isReady() then return false end
    -- Ranked out: report "not raid-like" so refresh() takes the revert path and
    -- a mid-raid promotion undoes the CVars immediately.
    if rankSuppressed() then return false end
    if S.isInRaidInstance() then return true end
    local s = raidSettings()
    if raidActive(s) and s.debug and S.getInstanceType() == "party" then return true end
    return false
end

local function isInFelwood()
    local S = addon.State
    return S and S.isReady() and S.getZoneName() == "Felwood"
end

-- Which override, if any, currently wants the interact key CVar. Raid takes
-- precedence, though in practice it never meets the Felwood rule — Felwood is
-- an open-world zone and can't also be a raid instance. "Elsewhere" means
-- outside Felwood, so with only that one ticked Felwood gets your own setting.
-- The two Felwood/elsewhere toggles live on Extras > General.
local function desiredInteractCVar()
    local s = raidSettings()
    if not s then return nil end
    if raidActive(s) and s.disableInteractKey and effectiveRaidLike() then
        return INTERACT_OFF
    end
    local inFelwood = isInFelwood()
    if s.enableInteractInFelwood and inFelwood then
        return INTERACT_ON
    end
    if s.disableInteractElsewhere and not inFelwood then
        return INTERACT_OFF
    end
    return nil
end

-- None of the sub-settings has a fixed "normal" value to revert to — the
-- player's own Interface setting could be either. So instead of hardcoding a
-- baseline, capture whatever it was right before the first override and restore
-- that exact value once no override applies anymore.
--
-- Saved account-wide rather than held in a local: with "disable elsewhere" the
-- override is on nearly all the time, so after a relog a local would capture our
-- own OFF as the baseline and unticking would never give the key back.
local function interactBaseline()
    return type(DrievSettingsDB) == "table" and DrievSettingsDB.interactBaseline or nil
end

local function setInteractBaseline(v)
    if type(DrievSettingsDB) == "table" then DrievSettingsDB.interactBaseline = v end
end

local function applyInteractKey()
    -- Until State settles the zone reads as nil, which "elsewhere" would take
    -- for not-Felwood and flip the key off on the way into Felwood.
    local S = addon.State
    if not (S and S.isReady()) then return end
    local want  = desiredInteractCVar()
    local saved = interactBaseline()
    if want then
        if not saved then
            setInteractBaseline(tonumber(GetCVar(INTERACT_CVAR)) or INTERACT_ON)
        end
        SetCVar(INTERACT_CVAR, want)
    elseif saved then
        SetCVar(INTERACT_CVAR, saved)
        setInteractBaseline(nil)
    end
end

-- SetCVar is a protected function — it throws ADDON_ACTION_BLOCKED when called
-- during combat lockdown.  We store a pending flag and retry on PLAYER_REGEN_ENABLED.
local pendingApply = false

-- Master switch off by default. applyRaidCvars() always runs and treats the
-- sub-settings as off when the master is off, so flipping it off mid-raid
-- resets the CVars immediately instead of waiting for revertRaidCvars() on
-- leaving the raid.
local function applyRaidCvars()
    local s = raidSettings()
    if not s then return end
    local active = raidActive(s)
    local disableNames   = active and s.disableNames
    local disableBubbles = active and s.disableChatBubbles
    local nameVal = disableNames and 0 or 1
    for _, cvar in ipairs(NAMES_CVARS) do SetCVar(cvar, nameVal) end
    SetCVar("chatBubbles", disableBubbles and 0 or 1)
end

local function revertRaidCvars()
    local s = raidSettings()
    if not s then return end
    local active = raidActive(s)
    if active and s.disableNames then
        for _, cvar in ipairs(NAMES_CVARS) do SetCVar(cvar, 1) end
    end
    if active and s.disableChatBubbles then
        SetCVar("chatBubbles", 1)
    end
end

-- ── Camera distance ───────────────────────────────────────────────────────
-- One max-zoom factor inside raids, another everywhere else. Same baseline idea
-- as the interact key: capture the player's own value before the first override
-- and hand it back once the feature (or the whole tab) is switched off. Account-
-- wide because the "outside" value is applied nearly all the time, so a local
-- would capture our own override as the baseline after a relog.
local CAMERA_CVAR = "cameraDistanceMaxZoomFactor"
local CAMERA_MIN, CAMERA_MAX = 1.0, 4.0

local function cameraBaseline()
    return type(DrievSettingsDB) == "table" and DrievSettingsDB.cameraBaseline or nil
end

local function setCameraBaseline(v)
    if type(DrievSettingsDB) == "table" then DrievSettingsDB.cameraBaseline = v end
end

local function clampCamera(v)
    v = tonumber(v)
    if not v then return nil end
    return math.min(CAMERA_MAX, math.max(CAMERA_MIN, v))
end

local function desiredCamera()
    local s = raidSettings()
    local c = s and s.camera
    if not (raidActive(s) and type(c) == "table" and c.enabled) then return nil end
    if effectiveRaidLike() then return clampCamera(c.inRaid or 1.5) end
    return clampCamera(c.outside or 4.0)
end

local function applyCamera()
    local S = addon.State
    if not (S and S.isReady()) then return end
    local want  = desiredCamera()
    local saved = cameraBaseline()
    if want then
        if not saved then
            setCameraBaseline(tonumber(GetCVar(CAMERA_CVAR)) or CAMERA_MIN)
        end
        if tonumber(GetCVar(CAMERA_CVAR)) ~= want then SetCVar(CAMERA_CVAR, want) end
    elseif saved then
        SetCVar(CAMERA_CVAR, saved)
        setCameraBaseline(nil)
    end
end

local function refresh()
    if InCombatLockdown() then
        pendingApply = true
        return
    end
    pendingApply = false
    if effectiveRaidLike() then applyRaidCvars() else revertRaidCvars() end
    applyInteractKey()
    applyCamera()
end

-- Retry deferred CVars once combat ends.
local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
-- Rank is part of the gate now. State.lua re-settles on GROUP_ROSTER_UPDATE,
-- which covers being handed assist, but a straight leadership pass doesn't
-- always come with a roster change — so listen for that one directly.
frame:RegisterEvent("PARTY_LEADER_CHANGED")
frame:SetScript("OnEvent", function(_, event)
    if event == "PARTY_LEADER_CHANGED" then
        refresh()
    elseif event == "PLAYER_REGEN_ENABLED" and pendingApply then
        refresh()
    end
end)

-- No zone/group event handling here — State.lua owns that and calls
-- onStateReady once the API has settled after each transition.
addon.Raid = {
    refresh      = refresh,
    onStateReady = refresh,
    CAMERA_MIN   = CAMERA_MIN,
    CAMERA_MAX   = CAMERA_MAX,
}
