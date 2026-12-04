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
    if not s or not s.enabled then return false end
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
    if s and s.enabled and s.debug and S.getInstanceType() == "party" then return true end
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
    if s.enabled and s.disableInteractKey and effectiveRaidLike() then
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
    local disableNames   = s.enabled and s.disableNames
    local disableBubbles = s.enabled and s.disableChatBubbles
    local nameVal = disableNames and 0 or 1
    for _, cvar in ipairs(NAMES_CVARS) do SetCVar(cvar, nameVal) end
    SetCVar("chatBubbles", disableBubbles and 0 or 1)
end

local function revertRaidCvars()
    local s = raidSettings()
    if not s then return end
    if s.enabled and s.disableNames then
        for _, cvar in ipairs(NAMES_CVARS) do SetCVar(cvar, 1) end
    end
    if s.enabled and s.disableChatBubbles then
        SetCVar("chatBubbles", 1)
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
}
