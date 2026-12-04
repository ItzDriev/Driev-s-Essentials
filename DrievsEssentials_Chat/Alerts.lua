local addon = _G.DrievEssentials
if not addon then return end

-- Sound alerts. One trigger so far (incoming whisper); structured to take more.
--
-- Sounds come from LibSharedMedia-3.0, which core already bundles — so anything
-- a sound pack (or ElvUI, WeakAuras, ...) registers shows up automatically. LSM
-- ships only "None", so a few Blizzard files are registered below to give the
-- dropdown something on a fresh install. Registered INTO LSM, so others get them.

local LSM = LibStub and LibStub("LibSharedMedia-3.0", true)

-- Bundled with the addon (Media\Whisper.ogg) rather than one of Blizzard's, so
-- it's guaranteed present. Must match the whisperSound default below.
local DEFAULT_SOUND = "Driev Whisper"

-- LSM only accepts string paths under Interface\ (newer builds raise an error,
-- older ones silently drop it), so Blizzard's own sounds go in as FileDataIDs.
-- IDs from wago.tools' listfile; PlaySoundFile takes either form.
local BUILTIN_SOUNDS = {
    [DEFAULT_SOUND]  = [[Interface\AddOns\DrievsEssentials_Chat\Media\Whisper.ogg]],
    ["Whisper"]      = 567421, -- sound\interface\itellmessage.ogg
    ["Ready Check"]  = 567409, -- sound\interface\readycheck.ogg
    ["Raid Warning"] = 567397, -- sound\interface\raidwarning.ogg
    ["Level Up"]     = 567431, -- sound\interface\levelup.ogg
    ["Map Ping"]     = 567416, -- sound\interface\mapping.ogg
    ["Auction Open"] = 567482, -- sound\interface\auctionwindowopen.ogg
    ["Bell Toll"]    = 566564, -- sound\doodad\belltollalliance.ogg
}

if LSM then
    for name, path in pairs(BUILTIN_SOUNDS) do
        LSM:Register("sound", name, path)
    end
end

addon.RegisterDefaults("alerts", {
    whisperEnabled = true,
    whisperSound   = DEFAULT_SOUND,
    -- Whispers can arrive in bursts; without a floor between plays a few
    -- arriving together stack into one long noise.
    throttle       = 3,
})

-- Part of the one "Chat" section in the Profiles tab (see Chat.lua).
if addon.RegisterProfileSection then
    addon.RegisterProfileSection({ key = "chat", settings = { "alerts" } })
end

local function isReady()
    return addon.db ~= nil and addon.db.settings ~= nil
end

local function getData()
    addon.db.settings.alerts = addon.db.settings.alerts or {}
    return addon.db.settings.alerts
end

-- The list shown in the dropdown. Read live from LSM so sounds registered by
-- other addons after load still appear.
local function soundList()
    if not LSM then return { "None" } end
    local list = LSM:List("sound")
    -- LSM hands back its own internal table; copy it so sorting can't disturb
    -- the library's state.
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    table.sort(out)
    return out
end

-- Plays a named LSM sound. Returns whether it actually started, so the UI's
-- test button can report a sound that failed to load.
local function playSound(name)
    if not (LSM and name) or name == "None" then return false end
    local path = LSM:Fetch("sound", name, true)
    if not path or path == 1 then return false end
    local willPlay = PlaySoundFile(path, "Master")
    return willPlay and true or false
end

local lastPlayed = 0
local function fireWhisperAlert()
    if not isReady() then return end
    local d = getData()
    if not d.whisperEnabled then return end
    -- chat.enabled is the parent switch for the whole module — alerts enabled on
    -- their own tab still shouldn't fire while it's off.
    if addon.Chat and not addon.Chat.isEnabled() then return end

    local now = GetTime()
    if now - lastPlayed < (d.throttle or 3) then return end
    lastPlayed = now

    playSound(d.whisperSound)
end

local f = CreateFrame("Frame")
f:RegisterEvent("CHAT_MSG_WHISPER")
f:RegisterEvent("CHAT_MSG_BN_WHISPER")
f:SetScript("OnEvent", function(_, _, _, sender)
    -- Ignore our own whispers echoed back (CHAT_MSG_WHISPER_INFORM is a
    -- separate event, but guard anyway for oddities like addon relays).
    if sender and sender == UnitName("player") then return end
    fireWhisperAlert()
end)

addon.Alerts = {
    soundList = soundList,
    playSound = playSound,
    getData   = getData,
}
