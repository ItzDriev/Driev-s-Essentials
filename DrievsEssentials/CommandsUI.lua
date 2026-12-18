-- Info > Commands: every slash command the loaded modules registered through
-- addon.RegisterSlash, grouped by module. A module that isn't loaded never
-- registers, so its commands simply aren't here; the page is re-read every time
-- it opens, which also catches listings that are only known after login (Item
-- Rack's aliases, LibKeyBound's /kb).
local _, addon = ...
local UI = addon.UI
if not (UI and UI.RegisterTab) then return end

local C = UI.colors
local W = UI.widgets

local LEFT_X    = 14
local RIGHT_PAD = 16
local COL_GAP   = 14
local CMD_MIN_W = 120
local CMD_MAX_W = 260
local ROW_PAD   = 4    -- above and below a row's text
local HEAD_GAP  = 10   -- heading to its first row
local GROUP_GAP = 22   -- last row to the next heading

-- Font strings read a lone "|" as the start of an escape code; doubled, it's a
-- literal pipe. Entries are plain text, written for chat.
local function plain(text)
    return (tostring(text or ""):gsub("|", "||"))
end

-- What a click types into the chat box: the command up to its first placeholder
-- ("<set>", "[x]"), or the first of a set of alternatives ("on|off" gives "on",
-- "/kb | /keybind" gives "/kb"), trailing space kept so an argument can follow.
-- Nothing is sent; Enter is the user's.
local function chatText(command)
    local cut = command:find("[<%[|]")
    if not cut then return command end
    return (command:sub(1, cut - 1):gsub("%s+$", "")) .. " "
end

-- What the command writes, as its entry names it (see addon.RegisterSlash): a
-- string or a list, each one a line under "Changes", then how it's kept.
local function onRowEnter(row)
    local entry = row.entry or {}
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(plain(row.command), 1, 1, 1)

    local changes = entry.changes
    if type(changes) == "string" then changes = { changes } end
    if type(changes) == "table" and #changes > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Changes", C.red[1], C.red[2], C.red[3])
        for _, line in ipairs(changes) do
            GameTooltip:AddLine(plain(line), 1, 1, 1, true)
        end
        if entry.note and entry.note ~= "" then
            GameTooltip:AddLine(plain(entry.note), 0.75, 0.75, 0.75, true)
        end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click to type it into the chat box.", 0.5, 0.5, 0.55, true)
    GameTooltip:Show()
end

local function onRowLeave() GameTooltip:Hide() end

local function onRowClick(row)
    if ChatFrame_OpenChat and row.command then
        ChatFrame_OpenChat(chatText(row.command))
    end
end

local function buildCommandsPanel(parent)
    local shell, inner, refreshScroll = W.makeScrollPanel(parent)

    -- Pooled: the listing is rebuilt on every open, and a module's function
    -- entry can return a different number of rows from one open to the next.
    local headings, rows = {}, {}
    local usedHeadings, usedRows = 0, 0
    local lastWidth

    local function heading(i)
        local h = headings[i]
        if not h then
            -- GameFontNormalLarge tinted with the accent is what makes it a
            -- section heading, so it gets the same rule as every other page.
            h = inner:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
            UI.tint(h, C.red)
            headings[i] = h
        end
        return h
    end

    local function row(i)
        local r = rows[i]
        if not r then
            r = CreateFrame("Button", nil, inner)
            r:RegisterForClicks("LeftButtonUp")

            local wash = r:CreateTexture(nil, "HIGHLIGHT")
            wash:SetTexture(UI.WHITE)
            wash:SetAllPoints()
            wash:SetVertexColor(1, 1, 1, 0.06)

            r.cmd = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            r.cmd:SetPoint("TOPLEFT", 6, -ROW_PAD)
            r.cmd:SetJustifyH("LEFT")
            UI.tint(r.cmd, C.textWhite)

            r.desc = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            r.desc:SetPoint("TOPLEFT", r.cmd, "TOPRIGHT", COL_GAP, 0)
            r.desc:SetJustifyH("LEFT")
            r.desc:SetWordWrap(true)
            UI.tint(r.desc, C.textGrey)

            r:SetScript("OnEnter", onRowEnter)
            r:SetScript("OnLeave", onRowLeave)
            r:SetScript("OnClick", onRowClick)
            rows[i] = r
        end
        return r
    end

    -- Places what fill() bound. Split out because only a width change re-wraps
    -- the descriptions, and that must not re-read the registry.
    local function layout()
        local innerW = inner:GetWidth() or 0
        if innerW <= 1 then return end
        lastWidth = innerW
        local rowW = innerW - LEFT_X - RIGHT_PAD

        -- One command column for the whole page, as wide as its longest entry
        -- within bounds, so every description starts on the same line.
        local cmdW = CMD_MIN_W
        for i = 1, usedRows do
            rows[i].cmd:SetWidth(0)
            cmdW = math.max(cmdW, (rows[i].cmd:GetStringWidth() or 0) + 4)
        end
        cmdW = math.min(cmdW, CMD_MAX_W)
        local descW = math.max(80, rowW - 6 - cmdW - COL_GAP - 6)

        local y, ri = 14, 0
        for hi = 1, usedHeadings do
            local h = headings[hi]
            h:ClearAllPoints()
            h:SetPoint("TOPLEFT", LEFT_X, -y)
            y = y + (h:GetStringHeight() or 16) + HEAD_GAP
            for _ = 1, h.count do
                ri = ri + 1
                local r = rows[ri]
                r.cmd:SetWidth(cmdW)
                r.desc:SetWidth(descW)
                local textH = math.max(r.cmd:GetStringHeight() or 12, r.desc:GetStringHeight() or 12)
                r:ClearAllPoints()
                r:SetPoint("TOPLEFT", LEFT_X, -y)
                r:SetSize(rowW, textH + ROW_PAD * 2)
                y = y + textH + ROW_PAD * 2 + 1
            end
            y = y + GROUP_GAP
        end
    end

    local function fill()
        local groups = addon.GetSlashCommands and addon.GetSlashCommands() or {}
        usedHeadings, usedRows = 0, 0
        for _, group in ipairs(groups) do
            usedHeadings = usedHeadings + 1
            local h = heading(usedHeadings)
            h:SetText(plain(group.label))
            h.count = 0
            h:Show()
            for _, entry in ipairs(group.entries) do
                usedRows = usedRows + 1
                h.count = h.count + 1
                local r = row(usedRows)
                r.command = tostring(entry[1] or "")
                r.entry   = entry
                r.cmd:SetText(plain(entry[1]))
                r.desc:SetText(plain(entry[2]))
                r:Show()
            end
        end
        for i = usedHeadings + 1, #headings do headings[i]:Hide() end
        for i = usedRows + 1, #rows do rows[i]:Hide() end
        layout()
    end

    -- Hooked, not set: makeScrollPanel hangs its own scroll refresh off OnShow.
    shell:HookScript("OnShow", function()
        fill()
        refreshScroll()
        -- Layout settles a frame after showing: re-wrap at the real width.
        C_Timer.After(0, function()
            layout()
            refreshScroll()
        end)
    end)

    -- Resizing the window re-wraps the descriptions. Width only: refreshScroll
    -- resizes `inner`'s height, which would otherwise come straight back here.
    inner:HookScript("OnSizeChanged", function(self, w)
        if not shell:IsShown() or not w or math.abs(w - (lastWidth or 0)) < 1 then return end
        layout()
        refreshScroll()
    end)

    return shell
end

UI.RegisterNavGroup({ key = "info", label = "Info", order = 95 })

UI.RegisterTab({ key = "commands", label = "Commands", order = 95, group = "info",
    desc = "Slash commands of every loaded module", build = buildCommandsPanel })
