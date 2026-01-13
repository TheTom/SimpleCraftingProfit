--[[
    Simple Crafting Profit (SCP)
    A lightweight, standalone crafting profit calculator for TBC Classic

    Design principles:
    - User-initiated scans only (no background scanning)
    - Local data only (SavedVariables)
    - Simple pricing (minimum buyout)
    - Fast feedback (instant tooltip calc)
]]

local addonName, ns = ...

-- Constants
local CACHE_EXPIRY_DAYS = 7
local CACHE_EXPIRY_SECONDS = CACHE_EXPIRY_DAYS * 24 * 60 * 60
local THROTTLE_QUERIES = 30
local THROTTLE_WINDOW = 30 -- seconds
local COPPER_PER_SILVER = 100
local COPPER_PER_GOLD = 10000

-- Scan states
local SCAN_STATE = {
    IDLE = "IDLE",
    WAITING = "WAITING",      -- Waiting for AH query response
    PROCESSING = "PROCESSING", -- Processing results
    THROTTLED = "THROTTLED",   -- Rate limited, waiting
}

-- Craft value source modes
local CRAFT_VALUE_MODE = {
    AH = "ah",         -- Use AH min buyout (default)
    VENDOR = "vendor", -- Use vendor sell price
    MANUAL = "manual", -- Use manual override
}

-- Colors
local COLOR_PROFIT = "|cFF00FF00"   -- Green
local COLOR_LOSS = "|cFFFF0000"     -- Red
local COLOR_NEUTRAL = "|cFFFFFF00"  -- Yellow
local COLOR_MISSING = "|cFFFF8800"  -- Orange
local COLOR_INFO = "|cFF00CCFF"     -- Light blue
local COLOR_RESET = "|r"

-- Addon state
local SCP = {
    initialized = false,
    scanState = SCAN_STATE.IDLE,
    scanQueue = {},           -- Items to scan: {itemName, itemID}
    currentScan = nil,        -- Current item being scanned
    currentPage = 0,
    totalPages = 0,
    queryTimestamps = {},     -- Track query times for throttling
    selectedRecipe = nil,     -- Currently selected tradeskill recipe
    lastTooltipItem = nil,    -- Dedup guard for tooltip injection
    debug = false,            -- Debug mode for state transitions
}

ns.SCP = SCP

--------------------------------------------------------------------------------
-- Utility Functions
--------------------------------------------------------------------------------

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage(COLOR_INFO .. "[SCP]" .. COLOR_RESET .. " " .. msg)
end

local function Debug(msg)
    if SCP.debug then
        DEFAULT_CHAT_FRAME:AddMessage("|cFF888888[SCP DEBUG]|r " .. msg)
    end
end

local function SetScanState(newState)
    local oldState = SCP.scanState
    SCP.scanState = newState
    Debug("State: " .. oldState .. " -> " .. newState)
end

local function FormatMoney(copper)
    if not copper or copper == 0 then
        return "0c"
    end

    local negative = copper < 0
    copper = math.abs(copper)

    local gold = math.floor(copper / COPPER_PER_GOLD)
    local silver = math.floor((copper % COPPER_PER_GOLD) / COPPER_PER_SILVER)
    local copperRem = copper % COPPER_PER_SILVER

    local str = ""
    if gold > 0 then
        str = gold .. "g "
    end
    if silver > 0 or gold > 0 then
        str = str .. silver .. "s "
    end
    str = str .. copperRem .. "c"

    if negative then
        str = "-" .. str
    end

    return str:gsub("%s+$", "")
end

local function GetItemIDFromLink(link)
    if not link then return nil end
    local itemID = link:match("item:(%d+)")
    return itemID and tonumber(itemID) or nil
end

local function IsExpired(timestamp)
    if not timestamp then return true end
    return (time() - timestamp) > CACHE_EXPIRY_SECONDS
end

-- Format data age for display
local function FormatAge(timestamp)
    if not timestamp then return nil end

    local age = time() - timestamp
    if age < 60 then
        return "just now"
    elseif age < 3600 then
        local mins = math.floor(age / 60)
        return mins .. "m old"
    elseif age < 86400 then
        local hours = math.floor(age / 3600)
        return hours .. "h old"
    else
        local days = math.floor(age / 86400)
        if days >= 5 then
            return "stale (" .. days .. "d)"
        end
        return days .. "d old"
    end
end

-- Get current tradeskill profession name
local function GetCurrentProfession()
    if not TradeSkillFrame or not TradeSkillFrame:IsVisible() then
        return nil
    end
    local skillName = GetTradeSkillLine and GetTradeSkillLine()
    return skillName
end

-- Normalize profession name for storage key
local function NormalizeProfession(name)
    if not name then return nil end
    return name:lower():gsub("%s+", "")
end

-- Parse money string like "45g", "10g50s", "100s25c" into copper
local function ParseMoney(str)
    if not str or str == "" then return nil end

    str = str:lower():gsub("%s+", "")

    local gold = tonumber(str:match("(%d+)g")) or 0
    local silver = tonumber(str:match("(%d+)s")) or 0
    local copper = tonumber(str:match("(%d+)c")) or 0

    -- Also support plain number (interpreted as gold)
    if not str:match("[gsc]") then
        local num = tonumber(str)
        if num then
            gold = num
        end
    end

    local total = (gold * COPPER_PER_GOLD) + (silver * COPPER_PER_SILVER) + copper
    return total > 0 and total or nil
end

--------------------------------------------------------------------------------
-- Database Management
--------------------------------------------------------------------------------

local function InitDB()
    if not SCP_DB then
        SCP_DB = {
            prices = {},
            manualPrices = {},  -- Manual price overrides for crafted items
            settings = {
                enabled = true,
                craftValueMode = CRAFT_VALUE_MODE.AH,  -- Default to AH pricing
            },
        }
    end

    -- Ensure structure exists
    SCP_DB.prices = SCP_DB.prices or {}
    SCP_DB.manualPrices = SCP_DB.manualPrices or {}
    SCP_DB.professionModes = SCP_DB.professionModes or {}  -- Per-profession craft value modes
    SCP_DB.settings = SCP_DB.settings or { enabled = true }
    SCP_DB.settings.craftValueMode = SCP_DB.settings.craftValueMode or CRAFT_VALUE_MODE.AH

    -- Clean expired entries
    local now = time()
    local cleaned = 0
    for itemID, data in pairs(SCP_DB.prices) do
        if IsExpired(data.timestamp) then
            SCP_DB.prices[itemID] = nil
            cleaned = cleaned + 1
        end
    end

    if cleaned > 0 then
        Print("Cleaned " .. cleaned .. " expired cache entries")
    end
end

local function GetCachedPrice(itemID)
    if not itemID or not SCP_DB or not SCP_DB.prices then return nil end

    local data = SCP_DB.prices[itemID]
    if not data then return nil end
    if IsExpired(data.timestamp) then
        SCP_DB.prices[itemID] = nil
        return nil
    end

    return data.minBuyout, data.scanned, data.timestamp
end

local function SetCachedPrice(itemID, minBuyout, scanned)
    if not itemID or not SCP_DB then return end

    SCP_DB.prices[itemID] = {
        minBuyout = minBuyout,
        scanned = scanned or false,
        timestamp = time(),
    }
end

--------------------------------------------------------------------------------
-- Vendor Price Fallback
--------------------------------------------------------------------------------

local function GetVendorSellPrice(itemID)
    if not itemID then return nil end

    -- GetItemInfo returns sell price as 11th return value
    local _, _, _, _, _, _, _, _, _, _, sellPrice = GetItemInfo(itemID)
    return sellPrice
end

--------------------------------------------------------------------------------
-- Price Resolution (Priority: Scan Cache > Passive Cache > Vendor)
--------------------------------------------------------------------------------

local function GetItemPrice(itemID)
    -- 1. Check AH cache (both scanned and passive)
    local cachedPrice, isScanned, timestamp = GetCachedPrice(itemID)
    if cachedPrice and cachedPrice > 0 then
        return cachedPrice, isScanned and "scan" or "passive", timestamp
    end

    -- 2. Vendor sell price fallback
    local vendorPrice = GetVendorSellPrice(itemID)
    if vendorPrice and vendorPrice > 0 then
        return vendorPrice, "vendor", nil
    end

    -- 3. No data
    return nil, "missing", nil
end

-- Get crafted item price based on user's preferred mode
local function GetCraftedItemPrice(itemID)
    -- Check for profession-specific mode first
    local profession = GetCurrentProfession()
    local profKey = NormalizeProfession(profession)
    local mode = profKey and SCP_DB.professionModes[profKey]

    -- Fall back to global mode
    if not mode then
        mode = SCP_DB and SCP_DB.settings.craftValueMode or CRAFT_VALUE_MODE.AH
    end

    if mode == CRAFT_VALUE_MODE.MANUAL then
        -- Check for manual override first
        local manualPrice = SCP_DB.manualPrices[itemID]
        if manualPrice and manualPrice > 0 then
            return manualPrice, "manual"
        end
        -- Fall back to AH if no manual price set
        Debug("No manual price for item " .. itemID .. ", falling back to AH")
    end

    if mode == CRAFT_VALUE_MODE.VENDOR then
        -- Vendor mode: always use vendor price
        local vendorPrice = GetVendorSellPrice(itemID)
        if vendorPrice and vendorPrice > 0 then
            return vendorPrice, "vendor"
        end
        return nil, "missing"
    end

    -- AH mode (default): use standard price resolution
    return GetItemPrice(itemID)
end

-- Set manual price override for an item
local function SetManualPrice(itemID, price)
    if not SCP_DB then return end
    SCP_DB.manualPrices[itemID] = price
end

-- Clear manual price for an item
local function ClearManualPrice(itemID)
    if not SCP_DB then return end
    SCP_DB.manualPrices[itemID] = nil
end

--------------------------------------------------------------------------------
-- Throttle Management
--------------------------------------------------------------------------------

local function CleanOldQueries()
    local now = time()
    local newTimestamps = {}
    for _, ts in ipairs(SCP.queryTimestamps) do
        if (now - ts) < THROTTLE_WINDOW then
            table.insert(newTimestamps, ts)
        end
    end
    SCP.queryTimestamps = newTimestamps
end

local function CanQuery()
    CleanOldQueries()
    return #SCP.queryTimestamps < THROTTLE_QUERIES
end

local function RecordQuery()
    table.insert(SCP.queryTimestamps, time())
end

local function GetThrottleWait()
    CleanOldQueries()
    if #SCP.queryTimestamps < THROTTLE_QUERIES then
        return 0
    end
    -- Wait until oldest query expires
    local oldest = SCP.queryTimestamps[1]
    return THROTTLE_WINDOW - (time() - oldest) + 1
end

--------------------------------------------------------------------------------
-- AH Scan State Machine
--------------------------------------------------------------------------------

local scanFrame = CreateFrame("Frame")
local scanTimer = nil

local function AbortScan(reason)
    SetScanState(SCAN_STATE.IDLE)
    SCP.scanQueue = {}
    SCP.currentScan = nil
    SCP.currentPage = 0
    SCP.totalPages = 0

    if scanTimer then
        scanTimer:Cancel()
        scanTimer = nil
    end

    if reason then
        Print("Scan aborted: " .. reason)
    end
end

local function ProcessScanResults()
    local numItems = GetNumAuctionItems("list")
    if numItems == 0 then
        return nil -- No results
    end

    local minBuyout = nil

    for i = 1, numItems do
        local _, _, count, _, _, _, _, _, _, buyoutPrice = GetAuctionItemInfo("list", i)

        if buyoutPrice and buyoutPrice > 0 and count and count > 0 then
            local perItem = buyoutPrice / count
            if not minBuyout or perItem < minBuyout then
                minBuyout = perItem
            end
        end
    end

    return minBuyout
end

local function StartNextScan()
    -- Check if AH is open
    if not AuctionFrame or not AuctionFrame:IsVisible() then
        AbortScan("Auction House closed")
        return
    end

    -- Check if queue is empty
    if #SCP.scanQueue == 0 then
        SetScanState(SCAN_STATE.IDLE)
        Print("Scan complete")
        return
    end

    -- Check throttle
    if not CanQuery() then
        local wait = GetThrottleWait()
        SetScanState(SCAN_STATE.THROTTLED)
        Print("Throttled, waiting " .. wait .. "s...")
        scanTimer = C_Timer.NewTimer(wait, function()
            SetScanState(SCAN_STATE.IDLE)
            StartNextScan()
        end)
        return
    end

    -- Get next item from queue
    SCP.currentScan = table.remove(SCP.scanQueue, 1)
    SCP.currentPage = 0
    SCP.totalPages = 0
    SetScanState(SCAN_STATE.WAITING)

    Print("Scanning AH: " .. SCP.currentScan.name)

    -- Execute query
    RecordQuery()
    -- QueryAuctionItems(name, minLevel, maxLevel, page, usable, rarity, exactMatch, filterData)
    QueryAuctionItems(SCP.currentScan.name, nil, nil, 0, nil, nil, true)
end

local function OnAuctionListUpdate()
    if SCP.scanState ~= SCAN_STATE.WAITING then
        -- Passive caching during normal browsing
        PassiveCacheResults()
        return
    end

    if not SCP.currentScan then
        SetScanState(SCAN_STATE.IDLE)
        return
    end

    SetScanState(SCAN_STATE.PROCESSING)

    local numItems, totalCount = GetNumAuctionItems("list")
    SCP.totalPages = math.ceil(totalCount / 50) -- 50 items per page

    -- Process current page
    local minBuyout = ProcessScanResults()

    -- Update cache if we found a price
    if minBuyout then
        local existingPrice = GetCachedPrice(SCP.currentScan.itemID)
        if not existingPrice or minBuyout < existingPrice then
            SetCachedPrice(SCP.currentScan.itemID, minBuyout, true)
        end

        -- Found a buyout on first page, we can stop
        if SCP.currentPage == 0 then
            Print(SCP.currentScan.name .. " min buyout: " .. FormatMoney(minBuyout))
            SCP.currentScan = nil
            SetScanState(SCAN_STATE.IDLE)
            StartNextScan()
            return
        end
    end

    -- Check if we need more pages
    SCP.currentPage = SCP.currentPage + 1

    if SCP.currentPage < SCP.totalPages then
        -- More pages, but check throttle first
        if not CanQuery() then
            local wait = GetThrottleWait()
            SetScanState(SCAN_STATE.THROTTLED)
            Print("Throttled, waiting " .. wait .. "s...")
            scanTimer = C_Timer.NewTimer(wait, function()
                if SCP.currentScan then
                    SetScanState(SCAN_STATE.WAITING)
                    RecordQuery()
                    QueryAuctionItems(SCP.currentScan.name, nil, nil, SCP.currentPage, nil, nil, true)
                end
            end)
            return
        end

        Print(SCP.currentScan.name .. " (" .. SCP.currentPage .. "/" .. SCP.totalPages .. " pages)")
        SetScanState(SCAN_STATE.WAITING)
        RecordQuery()
        QueryAuctionItems(SCP.currentScan.name, nil, nil, SCP.currentPage, nil, nil, true)
    else
        -- Done with this item
        local finalPrice = GetCachedPrice(SCP.currentScan.itemID)
        if finalPrice then
            Print(SCP.currentScan.name .. " min buyout cached: " .. FormatMoney(finalPrice))
        else
            Print(SCP.currentScan.name .. " - no buyout found")
        end

        SCP.currentScan = nil
        SetScanState(SCAN_STATE.IDLE)
        StartNextScan()
    end
end

-- Passive caching during normal AH browsing
function PassiveCacheResults()
    local numItems = GetNumAuctionItems("list")
    if numItems == 0 then return end

    for i = 1, numItems do
        local _, _, count, _, _, _, _, _, _, buyoutPrice, _, _, _, _, _, _, itemID = GetAuctionItemInfo("list", i)

        if itemID and buyoutPrice and buyoutPrice > 0 and count and count > 0 then
            local perItem = buyoutPrice / count
            local existingPrice, isScanned = GetCachedPrice(itemID)

            -- Only update if no existing scanned price, or this is cheaper
            if not existingPrice or (not isScanned and perItem < existingPrice) then
                SetCachedPrice(itemID, perItem, false)
            end
        end
    end
end

local function OnAuctionClosed()
    if SCP.scanState ~= SCAN_STATE.IDLE then
        AbortScan("Auction House closed")
    end
end

--------------------------------------------------------------------------------
-- Scan API
--------------------------------------------------------------------------------

local function QueueItemScan(itemName, itemID)
    if not itemName or not itemID then return false end

    -- Check if already in queue
    for _, scan in ipairs(SCP.scanQueue) do
        if scan.itemID == itemID then
            return false -- Already queued
        end
    end

    table.insert(SCP.scanQueue, {
        name = itemName,
        itemID = itemID,
    })

    return true
end

local function ScanItem(itemName)
    if not AuctionFrame or not AuctionFrame:IsVisible() then
        Print("Open the Auction House first")
        return
    end

    -- Get item info
    local itemName, itemLink = GetItemInfo(itemName)
    if not itemName then
        Print("Item not found: " .. tostring(itemName))
        return
    end

    local itemID = GetItemIDFromLink(itemLink)
    if not itemID then
        Print("Could not get item ID")
        return
    end

    if QueueItemScan(itemName, itemID) then
        Print("Queued: " .. itemName)
    else
        Print("Already queued: " .. itemName)
    end

    if SCP.scanState == SCAN_STATE.IDLE then
        StartNextScan()
    end
end

local function ScanRecipe()
    if not AuctionFrame or not AuctionFrame:IsVisible() then
        Print("Open the Auction House first")
        return
    end

    -- Get selected tradeskill recipe
    local skillLineID, recipeID = C_TradeSkillUI and C_TradeSkillUI.GetTradeSkillLine and C_TradeSkillUI.GetTradeSkillLine()

    -- TBC Classic uses different API
    local numReagents, craftedLink, craftedName
    local selectedSkill = GetTradeSkillSelectionIndex and GetTradeSkillSelectionIndex() or nil

    if not selectedSkill or selectedSkill == 0 then
        Print("Select a recipe in the tradeskill window first")
        return
    end

    -- Get crafted item
    craftedLink = GetTradeSkillItemLink(selectedSkill)
    craftedName = GetTradeSkillInfo(selectedSkill)
    local craftedID = GetItemIDFromLink(craftedLink)

    if craftedID and craftedName then
        QueueItemScan(craftedName, craftedID)
    end

    -- Get reagents
    numReagents = GetTradeSkillNumReagents(selectedSkill)
    if numReagents then
        for i = 1, numReagents do
            local reagentName, _, reagentCount = GetTradeSkillReagentInfo(selectedSkill, i)
            local reagentLink = GetTradeSkillReagentItemLink(selectedSkill, i)
            local reagentID = GetItemIDFromLink(reagentLink)

            if reagentID and reagentName then
                QueueItemScan(reagentName, reagentID)
            end
        end
    end

    if #SCP.scanQueue > 0 then
        Print("Queued " .. #SCP.scanQueue .. " items for scanning")
        if SCP.scanState == SCAN_STATE.IDLE then
            StartNextScan()
        end
    else
        Print("No items to scan")
    end
end

--------------------------------------------------------------------------------
-- Tradeskill Tooltip
--------------------------------------------------------------------------------

local function CalculateRecipeProfit(skillIndex)
    if not skillIndex or skillIndex == 0 then return nil end

    local craftedLink = GetTradeSkillItemLink(skillIndex)
    local craftedID = GetItemIDFromLink(craftedLink)
    local craftedName = GetTradeSkillInfo(skillIndex)
    local numMade = GetTradeSkillNumMade(skillIndex)

    if not craftedID then return nil end

    -- Track oldest timestamp for freshness display
    local oldestTimestamp = nil

    -- Get crafted item value (uses mode-aware pricing)
    local craftValue, craftSource = GetCraftedItemPrice(craftedID)
    if craftValue and numMade then
        craftValue = craftValue * numMade
    end

    -- Calculate material cost
    local matCost = 0
    local missingCount = 0
    local totalReagents = GetTradeSkillNumReagents(skillIndex)

    if not totalReagents or totalReagents == 0 then
        return nil
    end

    for i = 1, totalReagents do
        local _, _, reagentCount = GetTradeSkillReagentInfo(skillIndex, i)
        local reagentLink = GetTradeSkillReagentItemLink(skillIndex, i)
        local reagentID = GetItemIDFromLink(reagentLink)

        if reagentID then
            local reagentPrice, source, timestamp = GetItemPrice(reagentID)
            if reagentPrice then
                matCost = matCost + (reagentPrice * reagentCount)
                -- Track oldest timestamp
                if timestamp and (not oldestTimestamp or timestamp < oldestTimestamp) then
                    oldestTimestamp = timestamp
                end
            else
                missingCount = missingCount + 1
            end
        else
            missingCount = missingCount + 1
        end
    end

    local missingPercent = (missingCount / totalReagents) * 100

    return {
        craftedName = craftedName,
        craftValue = craftValue,
        craftSource = craftSource,
        matCost = matCost,
        profit = craftValue and (craftValue - matCost) or nil,
        missingCount = missingCount,
        totalReagents = totalReagents,
        missingPercent = missingPercent,
        oldestTimestamp = oldestTimestamp,
    }
end

local function AddProfitToTooltip(tooltip, skillIndex)
    if not SCP_DB or not SCP_DB.settings.enabled then return end

    local data = CalculateRecipeProfit(skillIndex)
    if not data then return end

    tooltip:AddLine(" ")
    tooltip:AddLine("Crafting Profit:", 1, 0.82, 0)

    -- Material cost
    tooltip:AddDoubleLine("  Mat Cost:", FormatMoney(data.matCost), 1, 1, 1, 1, 1, 1)

    -- Craft value
    if data.craftValue then
        local sourceTag = ""
        if data.craftSource == "manual" then
            sourceTag = " (manual)"
        elseif data.craftSource == "vendor" then
            sourceTag = " (vendor)"
        elseif data.craftSource == "passive" then
            sourceTag = " (passive)"
        elseif data.craftSource == "scan" then
            sourceTag = " (AH)"
        end
        tooltip:AddDoubleLine("  Craft Value:", FormatMoney(data.craftValue) .. sourceTag, 1, 1, 1, 1, 1, 1)
    else
        tooltip:AddDoubleLine("  Craft Value:", "Unknown", 1, 1, 1, 0.5, 0.5, 0.5)
    end

    -- Profit/Loss
    if data.profit then
        local profitText = FormatMoney(data.profit)
        local profitPercent = data.matCost > 0 and math.floor((data.profit / data.matCost) * 100) or 0

        local r, g, b
        if data.profit > 0 then
            r, g, b = 0, 1, 0 -- Green
            profitText = "+" .. profitText .. " (" .. profitPercent .. "%)"
        elseif data.profit < 0 then
            r, g, b = 1, 0, 0 -- Red
            profitText = profitText .. " (" .. profitPercent .. "%)"
        else
            r, g, b = 1, 1, 0 -- Yellow
            profitText = profitText .. " (0%)"
        end

        tooltip:AddDoubleLine("  Profit:", profitText, 1, 1, 1, r, g, b)
    end

    -- Data freshness hint
    local ageStr = FormatAge(data.oldestTimestamp)
    if ageStr then
        local r, g, b = 0.5, 0.5, 0.5
        if ageStr:match("stale") then
            r, g, b = 1, 0.5, 0  -- Orange for stale
        end
        tooltip:AddDoubleLine("  Price Data:", ageStr, 1, 1, 1, r, g, b)
    end

    -- Missing data warning
    if data.missingPercent > 50 then
        tooltip:AddLine(" ")
        tooltip:AddLine("Some prices missing (" .. data.missingCount .. "/" .. data.totalReagents .. ")", 1, 0.5, 0)
        tooltip:AddLine("Use /scp scan recipe to cache AH data", 0.7, 0.7, 0.7)
    elseif data.missingCount > 0 then
        tooltip:AddLine("  (" .. data.missingCount .. " reagent prices missing)", 0.7, 0.7, 0.7)
    end

    tooltip:Show()
end

-- Hook tradeskill tooltip
local function HookTradeSkillTooltip()
    if not TradeSkillFrame then return end

    -- Hook the detail frame (where the selected recipe shows)
    hooksecurefunc("TradeSkillFrame_SetSelection", function(id)
        if not id or id == 0 then return end
        SCP.selectedRecipe = id
    end)

    -- Hook GameTooltip for tradeskill items
    GameTooltip:HookScript("OnTooltipSetItem", function(tooltip)
        if not SCP_DB or not SCP_DB.settings.enabled then return end
        if not TradeSkillFrame or not TradeSkillFrame:IsVisible() then return end

        -- Only add to crafted item tooltip, not reagents
        local selectedSkill = GetTradeSkillSelectionIndex and GetTradeSkillSelectionIndex()
        if not selectedSkill or selectedSkill == 0 then return end

        local craftedLink = GetTradeSkillItemLink(selectedSkill)
        local _, tooltipLink = tooltip:GetItem()

        if craftedLink and tooltipLink and craftedLink == tooltipLink then
            -- Dedup guard: prevent double injection if hooks fire twice
            local tooltipKey = tooltipLink .. ":" .. selectedSkill
            if SCP.lastTooltipItem == tooltipKey then
                Debug("Tooltip dedup: skipping " .. tooltipKey)
                return
            end
            SCP.lastTooltipItem = tooltipKey

            AddProfitToTooltip(tooltip, selectedSkill)
        end
    end)

    -- Clear dedup guard when tooltip hides
    GameTooltip:HookScript("OnHide", function()
        SCP.lastTooltipItem = nil
    end)
end

--------------------------------------------------------------------------------
-- Slash Commands
--------------------------------------------------------------------------------

local function HandleSlashCommand(msg)
    local cmd, arg = msg:match("^(%S*)%s*(.*)$")
    cmd = cmd:lower()

    if cmd == "" or cmd == "help" then
        Print("Commands:")
        Print("  /scp config - Open options panel")
        Print("  /scp recipe - Show profit snapshot (shareable)")
        Print("  /scp scan <item> - Scan single item")
        Print("  /scp scan recipe - Scan selected recipe")
        Print("  /scp scan cancel - Cancel current scan")
        Print("  /scp mode [ah|vendor|manual] - Set craft value source")
        Print("  /scp mode <profession> [ah|vendor|manual] - Per-profession mode")
        Print("  /scp price <amount> - Set manual price for selected recipe")
        Print("  /scp price clear - Clear manual price for selected recipe")
        Print("  /scp clear - Clear price cache")
        Print("  /scp toggle - Enable/disable addon")
        Print("  /scp status - Show cache status")
        Print("  /scp debug - Toggle debug mode")

    elseif cmd == "config" or cmd == "options" or cmd == "settings" then
        -- Open Blizzard Interface Options to our panel
        InterfaceOptionsFrame_OpenToCategory("Simple Crafting Profit")
        InterfaceOptionsFrame_OpenToCategory("Simple Crafting Profit")  -- Called twice due to Blizzard bug

    elseif cmd == "recipe" then
        -- Output profit snapshot to chat (shareable)
        local selectedSkill = GetTradeSkillSelectionIndex and GetTradeSkillSelectionIndex()
        if not selectedSkill or selectedSkill == 0 then
            Print("Select a recipe in the tradeskill window first")
            return
        end

        local profession = GetCurrentProfession() or "Unknown"
        local data = CalculateRecipeProfit(selectedSkill)
        if not data then
            Print("Could not calculate profit for this recipe")
            return
        end

        local profitStr
        if data.profit then
            local profitPercent = data.matCost > 0 and math.floor((data.profit / data.matCost) * 100) or 0
            if data.profit > 0 then
                profitStr = COLOR_PROFIT .. "+" .. FormatMoney(data.profit) .. " (" .. profitPercent .. "%)" .. COLOR_RESET
            elseif data.profit < 0 then
                profitStr = COLOR_LOSS .. FormatMoney(data.profit) .. " (" .. profitPercent .. "%)" .. COLOR_RESET
            else
                profitStr = COLOR_NEUTRAL .. "0c (0%)" .. COLOR_RESET
            end
        else
            profitStr = "Unknown"
        end

        local sourceTag = data.craftSource and (" (" .. data.craftSource .. ")") or ""
        Print("[" .. profession .. "] " .. (data.craftedName or "Unknown"))
        Print("  Mat Cost: " .. FormatMoney(data.matCost))
        Print("  Craft Value: " .. (data.craftValue and FormatMoney(data.craftValue) or "?") .. sourceTag)
        Print("  Profit: " .. profitStr)

    elseif cmd == "scan" then
        if arg == "recipe" then
            ScanRecipe()
        elseif arg == "cancel" then
            AbortScan("User cancelled")
        elseif arg ~= "" then
            ScanItem(arg)
        else
            Print("Usage: /scp scan <item name> or /scp scan recipe")
        end

    elseif cmd == "mode" then
        -- Parse: /scp mode [mode] OR /scp mode <profession> [mode]
        local parts = {}
        for part in arg:gmatch("%S+") do
            table.insert(parts, part:lower())
        end

        local validModes = { ah = true, vendor = true, manual = true }

        if #parts == 0 then
            -- Show current modes
            local globalMode = SCP_DB.settings.craftValueMode or "ah"
            Print("Global mode: " .. globalMode)
            local hasProfModes = false
            for prof, mode in pairs(SCP_DB.professionModes) do
                Print("  " .. prof .. ": " .. mode)
                hasProfModes = true
            end
            if not hasProfModes then
                Print("  (no per-profession overrides)")
            end
        elseif #parts == 1 and validModes[parts[1]] then
            -- Set global mode
            SCP_DB.settings.craftValueMode = parts[1]
            Print("Global craft value source: " .. parts[1])
        elseif #parts == 2 and validModes[parts[2]] then
            -- Set per-profession mode: /scp mode alchemy ah
            local profKey = NormalizeProfession(parts[1])
            SCP_DB.professionModes[profKey] = parts[2]
            Print(parts[1] .. " craft value source: " .. parts[2])
        elseif #parts == 2 and parts[2] == "clear" then
            -- Clear per-profession mode: /scp mode alchemy clear
            local profKey = NormalizeProfession(parts[1])
            SCP_DB.professionModes[profKey] = nil
            Print(parts[1] .. " now uses global mode")
        else
            Print("Usage: /scp mode [ah|vendor|manual]")
            Print("       /scp mode <profession> [ah|vendor|manual|clear]")
        end

    elseif cmd == "price" then
        -- Get currently selected recipe
        local selectedSkill = GetTradeSkillSelectionIndex and GetTradeSkillSelectionIndex()
        if not selectedSkill or selectedSkill == 0 then
            Print("Select a recipe in the tradeskill window first")
            return
        end

        local craftedLink = GetTradeSkillItemLink(selectedSkill)
        local craftedName = GetTradeSkillInfo(selectedSkill)
        local craftedID = GetItemIDFromLink(craftedLink)

        if not craftedID then
            Print("Could not get item ID for selected recipe")
            return
        end

        if arg == "clear" then
            ClearManualPrice(craftedID)
            Print("Cleared manual price for: " .. craftedName)
        elseif arg ~= "" then
            local price = ParseMoney(arg)
            if price then
                SetManualPrice(craftedID, price)
                Print(craftedName .. " manual price set to: " .. FormatMoney(price))
            else
                Print("Invalid price format. Examples: 45g, 10g50s, 100s25c")
            end
        else
            local currentPrice = SCP_DB.manualPrices[craftedID]
            if currentPrice then
                Print(craftedName .. " manual price: " .. FormatMoney(currentPrice))
            else
                Print(craftedName .. " has no manual price set")
            end
            Print("Usage: /scp price <amount> or /scp price clear")
        end

    elseif cmd == "clear" then
        SCP_DB.prices = {}
        Print("Price cache cleared")

    elseif cmd == "toggle" then
        SCP_DB.settings.enabled = not SCP_DB.settings.enabled
        Print("Addon " .. (SCP_DB.settings.enabled and "enabled" or "disabled"))

    elseif cmd == "status" then
        local count = 0
        local scannedCount = 0
        for _, data in pairs(SCP_DB.prices) do
            count = count + 1
            if data.scanned then
                scannedCount = scannedCount + 1
            end
        end
        local manualCount = 0
        for _ in pairs(SCP_DB.manualPrices or {}) do
            manualCount = manualCount + 1
        end
        Print("Cache: " .. count .. " items (" .. scannedCount .. " scanned, " .. (count - scannedCount) .. " passive)")
        Print("Manual prices: " .. manualCount .. " items")
        Print("Craft value mode: " .. (SCP_DB.settings.craftValueMode or "ah"))
        Print("Scan state: " .. SCP.scanState)
        Print("Queue: " .. #SCP.scanQueue .. " items")

    elseif cmd == "debug" then
        SCP.debug = not SCP.debug
        Print("Debug mode " .. (SCP.debug and "enabled" or "disabled"))

    else
        Print("Unknown command. Use /scp help")
    end
end

SLASH_SCP1 = "/scp"
SlashCmdList["SCP"] = HandleSlashCommand

--------------------------------------------------------------------------------
-- Event Handling
--------------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("AUCTION_ITEM_LIST_UPDATE")
eventFrame:RegisterEvent("AUCTION_HOUSE_CLOSED")
eventFrame:RegisterEvent("TRADE_SKILL_SHOW")

eventFrame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local loadedAddon = ...
        if loadedAddon == addonName then
            InitDB()
            SCP.initialized = true
            Print("v1.3.1 loaded. Type /scp for help")
        end

    elseif event == "AUCTION_ITEM_LIST_UPDATE" then
        OnAuctionListUpdate()

    elseif event == "AUCTION_HOUSE_CLOSED" then
        OnAuctionClosed()

    elseif event == "TRADE_SKILL_SHOW" then
        -- Delay hook to ensure frame exists
        C_Timer.After(0.1, HookTradeSkillTooltip)
    end
end)

-- Also hook CraftFrame for enchanting etc
local craftEventFrame = CreateFrame("Frame")
craftEventFrame:RegisterEvent("CRAFT_SHOW")
craftEventFrame:SetScript("OnEvent", function(self, event)
    -- TODO: Support Craft frame (Enchanting, Beast Training)
    -- CraftFrame uses slightly different API
end)

Print("Loading...")
