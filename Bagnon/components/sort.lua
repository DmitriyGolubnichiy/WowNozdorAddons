--[[
    Made by PetrolPrince
	sort.lua
		Queue-based bag and bank sorter for Bagnon (3.3.5)
--]] local Bagnon = LibStub('AceAddon-3.0'):GetAddon('Bagnon')
local Sorter = {}
Bagnon.Sorter = Sorter

local STEP_DELAY = 0.12
local MAX_TICKS_WITHOUT_PROGRESS = 40

local state = {
    active = false,
    isBank = false,
    queue = {},
    elapsed = 0,
    stalled = 0
}
local bankOpen = false
local driver = CreateFrame('Frame')

local function GetBags(isBank)
    local bags = {0}
    for i = 1, NUM_BAG_SLOTS do bags[#bags + 1] = i end
    if isBank then
        bags = {BANK_CONTAINER}
        for i = NUM_BAG_SLOTS + 1, NUM_BAG_SLOTS + NUM_BANKBAGSLOTS do
            bags[#bags + 1] = i
        end
    end
    return bags
end

local function IsGenericBag(bagID)
    if bagID == 0 or bagID == BANK_CONTAINER then return true end
    local _, bagType = GetContainerNumFreeSlots(bagID)
    return bagType == 0
end

local function CollectSlots(isBank)
    local slots = {}
    for _, bag in ipairs(GetBags(isBank)) do
        if IsGenericBag(bag) then
            local numSlots = GetContainerNumSlots(bag)
            for slot = 1, numSlots do
                local texture, count, locked = GetContainerItemInfo(bag, slot)
                local link = GetContainerItemLink(bag, slot)
                local entry = {
                    bag = bag,
                    slot = slot,
                    locked = locked and true or false,
                    count = count or 0,
                    link = link,
                    itemID = link and tonumber(link:match('item:(%d+)')),
                    name = '',
                    rarity = -1,
                    ilvl = 0,
                    itemType = '',
                    itemSubType = '',
                    stackCount = 1
                }
                if entry.itemID then
                    local name, _, rarity, ilvl, _, itemType, itemSubType,
                          stackCount = GetItemInfo(link)
                    entry.name = name or ''
                    entry.rarity = rarity or -1
                    entry.ilvl = ilvl or 0
                    entry.itemType = itemType or ''
                    entry.itemSubType = itemSubType or ''
                    entry.stackCount = stackCount or 1
                end
                slots[#slots + 1] = entry
            end
        end
    end
    return slots
end

local function CompareSlots(a, b)
    local aEmpty = a.itemID == nil
    local bEmpty = b.itemID == nil
    if aEmpty ~= bEmpty then return not aEmpty end
    if aEmpty and bEmpty then
        if a.bag ~= b.bag then return a.bag < b.bag end
        return a.slot < b.slot
    end

    if a.itemType ~= b.itemType then return a.itemType < b.itemType end
    if a.itemSubType ~= b.itemSubType then
        return a.itemSubType < b.itemSubType
    end
    if a.rarity ~= b.rarity then return a.rarity > b.rarity end
    if a.ilvl ~= b.ilvl then return a.ilvl > b.ilvl end
    if a.name ~= b.name then return a.name < b.name end
    if a.itemID ~= b.itemID then return a.itemID < b.itemID end
    if a.count ~= b.count then return a.count > b.count end
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

local function BuildSwapPlan(slots)
    local desired = {}
    for i, s in ipairs(slots) do desired[i] = s end
    table.sort(desired, CompareSlots)

    -- Map current (bag, slot) -> index in slots
    local indexByPos = {}
    local currentItemAt = {}
    for i, s in ipairs(slots) do
        indexByPos[s.bag .. ':' .. s.slot] = i
        currentItemAt[i] = s.itemID
    end

    local plan = {}
    for targetIdx = 1, #slots do
        local wantID = desired[targetIdx].itemID
        if currentItemAt[targetIdx] ~= wantID then
            -- Find a donor slot after targetIdx with matching itemID (or any non-nil if wantID is nil)
            local donorIdx = nil
            for j = targetIdx + 1, #slots do
                if currentItemAt[j] == wantID then
                    donorIdx = j
                    break
                end
            end
            if donorIdx then
                plan[#plan + 1] = {
                    fromBag = slots[donorIdx].bag,
                    fromSlot = slots[donorIdx].slot,
                    toBag = slots[targetIdx].bag,
                    toSlot = slots[targetIdx].slot
                }
                currentItemAt[donorIdx], currentItemAt[targetIdx] =
                    currentItemAt[targetIdx], currentItemAt[donorIdx]
            end
        end
    end
    return plan
end

local function Stop(reason)

    state.active = false
    state.queue = {}
    state.elapsed = 0
    state.stalled = 0
    driver:SetScript('OnUpdate', nil)
    if reason then
        DEFAULT_CHAT_FRAME:AddMessage(('Bagnon Sort: %s'):format(reason))
    end
end

local function HasAnyLockedSlot(bags)
    for _, bag in ipairs(bags) do
        for slot = 1, GetContainerNumSlots(bag) do
            local _, _, locked = GetContainerItemInfo(bag, slot)
            if locked then return true end
        end
    end
    return false
end

driver:SetScript('OnUpdate', nil)
local function OnUpdate(_, dt)
    if not state.active then
        driver:SetScript('OnUpdate', nil)
        return
    end
    if InCombatLockdown() then
        Stop('stopped (combat)')
        return
    end
    if CursorHasItem() then
        state.stalled = state.stalled + 1
        if state.stalled >= MAX_TICKS_WITHOUT_PROGRESS then
            ClearCursor()
            Stop('stopped (cursor stuck)')
        end
        return
    end

    state.elapsed = state.elapsed + dt
    if state.elapsed < STEP_DELAY then return end
    state.elapsed = 0

    local bags = GetBags(state.isBank)
    if HasAnyLockedSlot(bags) then
        state.stalled = state.stalled + 1
        if state.stalled >= MAX_TICKS_WITHOUT_PROGRESS then
            Stop('stopped (slots locked)')
        end
        return
    end

    local step = table.remove(state.queue, 1)
    if not step then
        Stop('done')
        return
    end

    state.stalled = 0
    ClearCursor()
    PickupContainerItem(step.fromBag, step.fromSlot)
    if CursorHasItem() then PickupContainerItem(step.toBag, step.toSlot) end
end

driver:RegisterEvent('BANKFRAME_OPENED')
driver:RegisterEvent('BANKFRAME_CLOSED')
driver:RegisterEvent('PLAYER_LEAVING_WORLD')

driver:SetScript('OnEvent', function(_, event)
    if event == 'BANKFRAME_OPENED' then
        bankOpen = true
    elseif event == 'BANKFRAME_CLOSED' or event == 'PLAYER_LEAVING_WORLD' then
        bankOpen = false
        if state.active and state.isBank then
            Stop('stopped (bank closed)')
        end
    end
end)

function Sorter:Start(isBank)

    if state.active then
        Stop('cancelled')
        return
    end

    if InCombatLockdown() then
        DEFAULT_CHAT_FRAME:AddMessage('Bagnon Sort: cannot sort in combat')
        return
    end

    local bankSlots = GetContainerNumSlots(BANK_CONTAINER) or 0
    local bankReady = bankOpen or (BankFrame and BankFrame:IsShown()) or (bankSlots > 0)
    if isBank and not bankReady then
        DEFAULT_CHAT_FRAME:AddMessage('Bagnon Sort: open bank first')
        return
    end

    local slots = CollectSlots(isBank)
    local plan = BuildSwapPlan(slots)
    if #plan == 0 then
        DEFAULT_CHAT_FRAME:AddMessage('Bagnon Sort: already sorted')
        return
    end

    state.active = true
    state.isBank = isBank and true or false
    state.queue = plan
    state.elapsed = 0
    state.stalled = 0

    DEFAULT_CHAT_FRAME:AddMessage(('Bagnon Sort: %d moves'):format(#plan))
    driver:SetScript('OnUpdate', OnUpdate)

end
