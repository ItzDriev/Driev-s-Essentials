local addonName, addon = ...

-- Blizzard's Edit Mode layout picker.
--
-- Edit Mode ships a preset layout that can't be edited, so anyone who wants to
-- move a frame has to save a layout of their own — and there's no way to mark
-- that one as the layout a character starts on. Every fresh character opens Edit
-- Mode and switches by hand. This does the switch for you, once, on login.
--
-- Stored on DrievSettingsDB directly rather than inside a profile: the case this
-- exists for is the character that has never been set up, which lands on
-- whatever profile is assigned to it (Default, usually). One account-wide answer
-- is what "always start on this layout" actually means.

local EditMode = {}
addon.EditMode = EditMode

local function data()
    if type(DrievSettingsDB) ~= "table" then return nil end
    DrievSettingsDB.editMode = DrievSettingsDB.editMode or {}
    local d = DrievSettingsDB.editMode
    if d.enabled == nil then d.enabled = false end
    -- [classToken] = { enabled = bool, layout = "name" }
    d.classLayouts = d.classLayouts or {}
    return d
end

EditMode.getData = data

--- The override block for one class token, created on demand so the settings
--- panel can bind nine rows without seeding nine unused tables on every install.
function EditMode.getClassData(token)
    local d = data()
    if not (d and token) then return nil end
    d.classLayouts[token] = d.classLayouts[token] or {}
    return d.classLayouts[token]
end

--- The layout this character should be on, and where that came from ("class" or
--- "general"). nil when nothing is configured. Read fresh every time rather than
--- resolved once at login — the panel edits it live.
function EditMode.resolveLayout()
    local d = data()
    if not d then return nil end
    local _, token = UnitClass("player")
    local cls = token and d.classLayouts[token]
    if cls and cls.enabled and cls.layout and cls.layout ~= "" then
        return cls.layout, "class"
    end
    if d.layout and d.layout ~= "" then return d.layout, "general" end
    return nil
end

-- ── Blizzard's manager ───────────────────────────────────────────────────────
-- EditModeManagerFrame doesn't exist on every build, and its layoutInfo isn't
-- populated until the server sends the layouts (some way after PLAYER_LOGIN), so
-- everything below re-checks rather than caching a handle at load time.
local function manager()
    local m = EditModeManagerFrame
    if type(m) ~= "table" then return nil end
    if type(m.layoutInfo) ~= "table" then return nil end
    return m
end

--- Whether this client can be driven at all. Checked by the settings panel so a
--- build without Edit Mode says so instead of showing an empty dropdown.
function EditMode.isSupported()
    return type(EditModeManagerFrame) == "table"
        and type(EditModeManagerFrame.SelectLayout) == "function"
end

--- Layout names in the manager's own order (presets first, then saved ones).
--- Empty while the layouts are still in flight.
function EditMode.getLayoutNames()
    local out = {}
    local m = manager()
    if not m or type(m.layoutInfo.layouts) ~= "table" then return out end
    for _, layout in ipairs(m.layoutInfo.layouts) do
        if type(layout) == "table" and layout.layoutName then
            out[#out + 1] = layout.layoutName
        end
    end
    return out
end

-- Layouts are addressed by NAME in our settings, not by index: the index shifts
-- whenever a layout is added or deleted, and a stale one would silently select
-- somebody else's layout.
local function indexOfLayout(name)
    local m = manager()
    if not m or type(m.layoutInfo.layouts) ~= "table" then return nil end
    for i, layout in ipairs(m.layoutInfo.layouts) do
        if type(layout) == "table" and layout.layoutName == name then return i end
    end
    return nil
end

function EditMode.getActiveLayoutName()
    local m = manager()
    if not m or type(m.layoutInfo.layouts) ~= "table" then return nil end
    local active = m.layoutInfo.activeLayout
    local layout = active and m.layoutInfo.layouts[active]
    return type(layout) == "table" and layout.layoutName or nil
end

-- ── Applying ─────────────────────────────────────────────────────────────────
local pendingApply = false

--- Switches to the configured layout — this character's class override if it has
--- one, else the general pick. Returns ok, reason, detail; the reason string is
--- what the settings panel turns into its status line, so every failure path
--- names itself rather than failing silently, and detail is whatever that message
--- needs to quote (the resolved layout name, or the error text).
---
--- `force` runs even with the feature switched off, for the panel's Apply Now.
function EditMode.apply(force)
    local d = data()
    if not d then return false, "notready" end
    if not (force or d.enabled) then return false, "disabled" end

    local want = EditMode.resolveLayout()
    if not want then return false, "nolayout" end
    if not EditMode.isSupported() then return false, "unsupported", want end

    local m = manager()
    if not m then return false, "notready", want end

    local index = indexOfLayout(want)
    if not index then return false, "missing", want end
    if m.layoutInfo.activeLayout == index then return true, "already", want end

    -- Selecting a layout re-anchors every frame Edit Mode owns, which is
    -- protected under combat lockdown. Same deal as Raid.lua's CVars: flag it
    -- and retry when combat drops.
    if InCombatLockdown() then
        pendingApply = true
        return false, "combat", want
    end
    -- Don't yank the layout out from under someone with the manager open.
    if m:IsShown() then
        pendingApply = true
        return false, "editing", want
    end

    -- pcall: SelectLayout reaches into the manager's dropdown and every system
    -- frame it owns. A build where one of those isn't ready must not take the
    -- login handler down with it.
    local ok, err = pcall(m.SelectLayout, m, index)
    if not ok then
        pendingApply = false
        return false, "error", tostring(err)
    end
    pendingApply = false
    return true, "applied", want
end

-- One wording per outcome, shared by the settings panel's status line and the
-- slash command, so the two can't drift apart.
local REASONS = {
    applied     = "Switched to \"%s\".",
    already     = "\"%s\" is already the active layout.",
    disabled    = "Automatic layout selection is off.",
    nolayout    = "No layout picked yet.",
    missing     = "\"%s\" isn't one of your saved layouts any more.",
    unsupported = "This client build has no Edit Mode.",
    notready    = "Edit Mode hasn't finished loading its layouts yet.",
    combat      = "Can't switch layouts in combat — it'll apply when you drop out.",
    editing     = "Close the Edit Mode window first — it'll apply when you do.",
    error       = "Edit Mode refused the switch: %s",
}

--- Human-readable outcome for an EditMode.apply() return. `detail` is apply()'s
--- third return where it has one, and otherwise the layout name the message
--- wants to quote.
function EditMode.reasonText(reason, detail)
    local text = REASONS[reason or ""] or "Couldn't switch layouts."
    if text:find("%%s") then
        return text:format(detail or "?")
    end
    return text
end

--- Apply on demand (the panel's button and /driev editmode), with the outcome
--- printed. Ignores the enable checkbox — pressing the button IS the intent.
function EditMode.applyNow()
    local ok, reason, detail = EditMode.apply(true)
    print("|cfffb2c36Driev's Essentials|r: " .. EditMode.reasonText(reason, detail))
    return ok, reason
end

-- ── Auto-apply ───────────────────────────────────────────────────────────────
-- Once per session only. The point is to set the starting layout, not to hold it
-- there — someone who switches layouts mid-session meant to.
local sessionDone = false

local function autoApply()
    if sessionDone then return end
    local d = data()
    if not (d and d.enabled) then return end
    if not EditMode.resolveLayout() then return end
    if not EditMode.isSupported() then return end
    -- Still in flight. Another EDIT_MODE_LAYOUTS_UPDATED is coming.
    if #EditMode.getLayoutNames() == 0 then return end

    local ok, reason, detail = EditMode.apply()
    if ok then
        -- No confirmation print: SelectLayout runs Blizzard's own
        -- NotifyChatOfLayoutChange, which already announces the new layout.
        sessionDone = true
    elseif reason == "missing" then
        -- The list HAS arrived and the layout isn't in it — renamed or deleted.
        -- Say so once rather than retrying on every event for the rest of the
        -- session.
        sessionDone = true
        print(("|cfffb2c36Driev's Essentials|r: Edit Mode layout |cffdddddd%s|r no longer exists — "
            .. "pick another one under Extras > Edit Mode."):format(tostring(detail)))
    end
    -- "combat" and "editing" leave sessionDone false, so the retry below lands.
end

EditMode.autoApply = autoApply

-- Closing the manager is the other half of the "editing" deferral above.
-- HookBlizzardEditMode reports whether it managed to register, so retry until it
-- does rather than giving up on a build where the manager appears late.
local editHooked = false
local function resumePending()
    if not pendingApply then return end
    pendingApply = false
    autoApply()
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
-- Fires when the server hands over the layout list, and again after every save.
-- Our own SelectLayout saves, so this comes back around — sessionDone is what
-- stops that being a loop. pcall'd because RegisterEvent errors outright on a
-- build that doesn't know the event.
pcall(frame.RegisterEvent, frame, "EDIT_MODE_LAYOUTS_UPDATED")

frame:SetScript("OnEvent", function(_, event)
    if not editHooked then
        editHooked = addon.HookBlizzardEditMode(nil, resumePending)
    end
    if event == "PLAYER_REGEN_ENABLED" then
        resumePending()
    else
        autoApply()
    end
end)

addon.RegisterSlash("Edit Mode", {
    { "/driev editmode", "switch to your saved Edit Mode layout now",
      changes = { "Blizzard's active Edit Mode layout" },
      note    = "Switches to the one picked in Extras > Edit Mode > Layout. The game keeps the switch." },
})
