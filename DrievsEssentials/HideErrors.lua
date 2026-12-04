local _, addon = ...

-- Extras > General > "Hide Error Text": the persistent form of
-- `/run UIErrorsFrame:Hide()`. Typed by hand it only lasts the session — the
-- frame is built shown on every login — and anything that calls Show() on it
-- mid-session undoes it too. So the hide is re-asserted on every world entry
-- and from an OnShow hook, which catches every route back to visible, including
-- a Show() made while UIParent was hidden (OnShow fires when it surfaces).

local HideErrors = {}
addon.HideErrors = HideErrors

local function enabled()
    local s = addon.db and addon.db.settings
    return s and s.hideErrorFrame and true or false
end

local hooked = false
-- Only a frame we hid gets shown again on untick: with the option off this
-- module keeps its hands off, so another addon hiding it still wins.
local hiddenByUs = false

function HideErrors.apply()
    local f = UIErrorsFrame
    if not f then return end
    if enabled() then
        if not hooked then
            hooked = true
            f:HookScript("OnShow", function(self)
                if enabled() then self:Hide() end
            end)
        end
        hiddenByUs = true
        f:Hide()
    elseif hiddenByUs then
        hiddenByUs = false
        f:Show()
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", HideErrors.apply)
