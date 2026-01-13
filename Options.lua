--[[
    Simple Crafting Profit - Options Panel
    TBC Classic 2.5.x compatible

    Uses ONLY:
    - InterfaceOptionsFrame
    - InterfaceOptions_AddCategory
    - Basic frames, checkboxes, buttons

    Does NOT use:
    - Settings.* API (Retail only)
    - AddOnCompartmentFrame (Retail only)
    - Modern templates or mixins
]]

local addonName, ns = ...
local SCP = ns.SCP

--------------------------------------------------------------------------------
-- Create Panel
--------------------------------------------------------------------------------

local panel = CreateFrame("Frame", "SCPOptionsPanel")
panel.name = "Simple Crafting Profit"

-- Title
local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
title:SetPoint("TOPLEFT", 16, -16)
title:SetText("Simple Crafting Profit")

-- Subtitle
local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
subtitle:SetText("Lightweight crafting profit calculator for TBC Classic")

--------------------------------------------------------------------------------
-- Enable Checkbox
--------------------------------------------------------------------------------

local enableCheck = CreateFrame("CheckButton", "SCPEnableCheck", panel, "InterfaceOptionsCheckButtonTemplate")
enableCheck:SetPoint("TOPLEFT", 16, -60)
enableCheck.Text:SetText("Enable Simple Crafting Profit")

enableCheck:SetScript("OnClick", function(self)
    if SCP_DB then
        SCP_DB.settings.enabled = self:GetChecked() and true or false
    end
end)

--------------------------------------------------------------------------------
-- Crafted Item Price Source (radio group using checkboxes)
--------------------------------------------------------------------------------

local sourceLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
sourceLabel:SetPoint("TOPLEFT", 16, -100)
sourceLabel:SetText("Crafted Item Price Source:")

-- Radio buttons (checkboxes acting as radio group)
local radioGroup = {}

local function CreateRadio(name, labelText, yOffset, value)
    local check = CreateFrame("CheckButton", name, panel, "InterfaceOptionsCheckButtonTemplate")
    check:SetPoint("TOPLEFT", 32, yOffset)
    check.Text:SetText(labelText)
    check.value = value
    table.insert(radioGroup, check)
    return check
end

local radioAH = CreateRadio("SCPRadioAH", "Auction House Min Buyout", -120, "ah")
local radioVendor = CreateRadio("SCPRadioVendor", "Vendor Sell Price", -145, "vendor")
local radioManual = CreateRadio("SCPRadioManual", "Manual Override", -170, "manual")

-- Hint for manual mode
local manualHint = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
manualHint:SetPoint("TOPLEFT", 48, -190)
manualHint:SetText("Use /scp price <amount> to set manual prices")
manualHint:SetTextColor(0.5, 0.5, 0.5)

-- Radio group behavior
local function UpdateRadioGroup()
    local mode = SCP_DB and SCP_DB.settings.craftValueMode or "ah"
    for _, radio in ipairs(radioGroup) do
        radio:SetChecked(radio.value == mode)
    end
end

local function OnRadioClick(self)
    if SCP_DB then
        SCP_DB.settings.craftValueMode = self.value
    end
    UpdateRadioGroup()
end

for _, radio in ipairs(radioGroup) do
    radio:SetScript("OnClick", OnRadioClick)
end

--------------------------------------------------------------------------------
-- Action Buttons
--------------------------------------------------------------------------------

local actionsLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
actionsLabel:SetPoint("TOPLEFT", 16, -230)
actionsLabel:SetText("Actions:")

local scanBtn = CreateFrame("Button", "SCPScanBtn", panel, "UIPanelButtonTemplate")
scanBtn:SetPoint("TOPLEFT", 16, -250)
scanBtn:SetSize(150, 22)
scanBtn:SetText("Scan Selected Recipe")
scanBtn:SetScript("OnClick", function()
    SlashCmdList["SCP"]("scan recipe")
end)

local clearBtn = CreateFrame("Button", "SCPClearBtn", panel, "UIPanelButtonTemplate")
clearBtn:SetPoint("LEFT", scanBtn, "RIGHT", 10, 0)
clearBtn:SetSize(120, 22)
clearBtn:SetText("Clear Price Cache")
clearBtn:SetScript("OnClick", function()
    SlashCmdList["SCP"]("clear")
end)

--------------------------------------------------------------------------------
-- Debug Mode (tucked away)
--------------------------------------------------------------------------------

local advLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
advLabel:SetPoint("TOPLEFT", 16, -300)
advLabel:SetText("Advanced")
advLabel:SetTextColor(0.5, 0.5, 0.5)

local debugCheck = CreateFrame("CheckButton", "SCPDebugCheck", panel, "InterfaceOptionsCheckButtonTemplate")
debugCheck:SetPoint("TOPLEFT", 16, -320)
debugCheck.Text:SetText("Enable Debug Logging")
debugCheck.Text:SetTextColor(0.6, 0.6, 0.6)

debugCheck:SetScript("OnClick", function(self)
    SCP.debug = self:GetChecked() and true or false
end)

--------------------------------------------------------------------------------
-- Panel Refresh
--------------------------------------------------------------------------------

panel:SetScript("OnShow", function()
    if SCP_DB then
        enableCheck:SetChecked(SCP_DB.settings.enabled)
        UpdateRadioGroup()
    end
    debugCheck:SetChecked(SCP.debug)
end)

--------------------------------------------------------------------------------
-- Register with Blizzard Interface Options (TBC-compatible)
--------------------------------------------------------------------------------

InterfaceOptions_AddCategory(panel)
