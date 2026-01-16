--
--	fixes by Sinala - Spineshatter [EU]
--	Hopefully the addon get's fixed by it's creator, too...
local ADDON_NAME = ...

-- Anniversary/modern clients often moved addon metadata APIs under C_AddOns
local _GetAddOnMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata

local _rawVersion = _GetAddOnMetadata and _GetAddOnMetadata(ADDON_NAME, "Version")
-- Be defensive: packagers sometimes leave placeholders like "@project-version@"
local ADDON_VERSION =
    (_rawVersion and (string.match(_rawVersion, "^v?(%d+%.%d+%.%d+)$") or _rawVersion))
    or "0.0.0"


local HealComm = LibStub("LibHealComm-4.0")
local HealComm_OVERTIME_HEALS = bit.bor(HealComm.HOT_HEALS, HealComm.CHANNEL_HEALS)

ClassicHealPredictionFrame_OnLoad = ClassicHealPredictionFrame_OnLoad or function() end
ClassicHealPredictionFrame_OnEvent = ClassicHealPredictionFrame_OnEvent or function() end


local assert = assert
local bit = bit
local format = format
local min = min
local max = max
local pairs = pairs
local ipairs = ipairs
local select = select
local wipe = wipe
local tinsert = tinsert
local unpack = unpack
local next = next

local GetTime = GetTime
local CreateColor = CreateColor

local UnitGUID = UnitGUID
local UnitCanAssist = UnitCanAssist
local CastingInfo = CastingInfo
local GetSpellPowerCost = GetSpellPowerCost
local GetSpellInfo = GetSpellInfo
local InCombatLockdown = InCombatLockdown

local PlayerFrame = PlayerFrame
local PetFrame = PetFrame
local TargetFrame = TargetFrame
local TargetFrameToT = TargetFrameToT
local FocusFrame = FocusFrame
local PartyMemberFrame = {}
local PartyMemberFramePetFrame = {}

-- Hard-disable the "shrink mana bar while casting" behavior for the PLAYER.
-- This is caused by UnitFrameUtil_UpdateManaFillBar, often called by Blizzard's mana cost prediction.
do
    local orig = _G.UnitFrameUtil_UpdateManaFillBar
    if type(orig) == "function" and not _G.__HPC_DisabledUnitFrameUtilManaFill then
        _G.__HPC_DisabledUnitFrameUtilManaFill = true

        _G.UnitFrameUtil_UpdateManaFillBar = function(frame, manaBarTexture, predictionTexture, cost)
            -- Suppress only for the player (avoid breaking other frames or addons)
            if frame == PlayerFrame or (type(frame) == "table" and frame.unit == "player") then
                -- Ensure any passed-in predictionTexture doesn't hide real mana
                if predictionTexture and predictionTexture.Hide then
                    predictionTexture:Hide()
                end
                return
            end
            return orig(frame, manaBarTexture, predictionTexture, cost)
        end
    end
end



for i = 1, MAX_PARTY_MEMBERS do
    PartyMemberFrame[i] = _G["PartyMemberFrame" .. i]

    PartyMemberFramePetFrame[i] = _G["PartyMemberFrame" .. i .. "PetFrame"]
end

local function toggleValue(value, bool)
    if bool == true then
        value = max(value, -(value + 1))
    elseif bool == false then
        value = min(value, -(value + 1))
    elseif bool == nil then
        value = -(value + 1)
    end
    return value
end

local colorCache = {}
local function getColor(r, g, b, a)
    a = a or 1
    colorCache[r] = colorCache[r] or {}
    colorCache[r][g] = colorCache[r][g] or {}
    colorCache[r][g][b] = colorCache[r][g][b] or {}
    colorCache[r][g][b][a] = colorCache[r][g][b][a] or CreateColor(r, g, b, a)
    return colorCache[r][g][b][a]
end

local function rgbToHsl(r, g, b, a)
    local max, min = max(r, g, b), min(r, g, b)
    local h, s, l

    l = (max + min) / 2

    if max == min then
        h, s = 0, 0
    else
        local d = max - min

        if l > 0.5 then
            s = d / (2 - max - min)
        else
            s = d / (max + min)
        end

        if max == r then
            h = (g - b) / d

            if g < b then
                h = h + 6
            end
        elseif max == g then
            h = (b - r) / d + 2
        elseif max == b then
            h = (r - g) / d + 4
        end

        h = h / 6
    end

    return h, s, l, a or 1
end

local function hslToRgb(h, s, l, a)
    local r, g, b

    if s == 0 then
        r, g, b = l, l, l
    else
        local function f(p, q, t)
            if t < 0 then
                t = t + 1
            elseif t > 1 then
                t = t - 1
            end

            if t < 1 / 6 then
                return p + (q - p) * 6 * t
            end

            if t < 1 / 2 then
                return q
            end

            if t < 2 / 3 then
                return p + (q - p) * (2 / 3 - t) * 6
            end

            return p
        end

        local q

        if l < 0.5 then
            q = l * (1 + s)
        else
            q = l + s - l * s
        end

        local p = 2 * l - q

        r = f(p, q, h + 1 / 3)
        g = f(p, q, h)
        b = f(p, q, h - 1 / 3)
    end

    return r, g, b, a or 1
end

local function dimColor(x, r, g, b, a)
    local h, s, l = rgbToHsl(r, g, b, a)
    return hslToRgb(h, s, x * l, a)
end

local function gradient(r, g, b, a)
    return r, g, b, a, dimColor(0.667, r, g, b, a)
end

local function complementaryColor(r, g, b, a)
    local h, s, l = rgbToHsl(r, g, b, a)

    if h < 0.333 then
        h = h * 1.5
    else
        h = (h - 0.333) * 0.5 + 0.5
    end

    h = (h + 0.5) % 1

    if h < 0.5 then
        h = h * 0.667
    else
        h = (h - 0.5) * 1.333 + 0.333
    end

    return hslToRgb(h % 1, s, l, a)
end

local function tappend(tbl, ...)
    for i = 1, select("#", ...) do
        local x = select(i, ...)
        tinsert(tbl, x)
    end

    return tbl
end

local ClassicHealPrediction = {}
_G.ClassicHealPrediction = ClassicHealPrediction

local ClassicHealPredictionDefaultSettings = {
    myFilter = toggleValue(HealComm.ALL_HEALS, true),
    otherFilter = toggleValue(HealComm.ALL_HEALS, true),
    myDelta = toggleValue(3, false),
    otherDelta = toggleValue(3, false),
    overhealThreshold = toggleValue(0.2, false),
    overlaying = false,
    colors = {
        {gradient(0.043, 0.533, 0.412, 1.0)},
        {gradient(0.043, 0.533, 0.412, 0.5)},
        {gradient(complementaryColor(0.043, 0.533, 0.412, 1.0))},
        {gradient(complementaryColor(0.043, 0.533, 0.412, 0.5))},
        {gradient(0.082, 0.349, 0.282, 1.0)},
        {gradient(0.082, 0.349, 0.282, 0.5)},
        {gradient(complementaryColor(0.082, 0.349, 0.282, 1.0))},
        {gradient(complementaryColor(0.082, 0.349, 0.282, 0.5))},
        {gradient(0.0, 0.827, 0.765, 1.0)},
        {gradient(0.0, 0.827, 0.765, 0.5)},
        {gradient(complementaryColor(0.0, 0.827, 0.765, 1.0))},
        {gradient(complementaryColor(0.0, 0.827, 0.765, 0.5))},
        {gradient(0.0, 0.631, 0.557, 1.0)},
        {gradient(0.0, 0.631, 0.557, 0.5)},
        {gradient(complementaryColor(0.0, 0.631, 0.557, 1.0))},
        {gradient(complementaryColor(0.0, 0.631, 0.557, 0.5))},
        {gradient(0.0, 0.447, 1.0, 1.0)}
    },
    showManaCostPrediction = true,
    raidFramesMaxOverflow = toggleValue(0.05, true),
    unitFramesMaxOverflow = toggleValue(0.0, true)
}
local ClassicHealPredictionSettings = ClassicHealPredictionDefaultSettings

local function getOtherEndTime()
    local delta = ClassicHealPredictionSettings.otherDelta

    if delta >= 0 then
        return GetTime() + delta
    end

    return nil
end

local function getChild(frame, ...)
    if not frame or type(frame.GetChildren) ~= "function" then
        return frame
    end

    local path = {...}

    for step, index in ipairs(path) do
        local children = { frame:GetChildren() }

        if not children[index] then
            return frame
        end

        frame = children[index]
    end

    return frame
end

local function getTexture(frame, name)
    while not frame:GetName() do
        frame = frame:GetParent()
    end

    name = name and string.gsub(name, "%$parent", frame:GetName())
    return name and _G[name]
end

local function createTexture(frame, name, layer, subLayer)
    local existing = getTexture(frame, name)

    if existing then
        -- Best case: it's already a Texture
        if existing.SetTexture then
            return existing
        end

        -- Anniversary/modern UnitFrames sometimes use "fill bar" frames that contain a Fill texture
        if existing.Fill and existing.Fill.SetTexture then
            return existing.Fill
        end

        -- StatusBar fallback
        if existing.GetStatusBarTexture then
            local tex = existing:GetStatusBarTexture()
            if tex and tex.SetTexture then
                return tex
            end
        end
    end

    -- If a named global exists but isn't a Texture, don't try to create another one with the same name.
    -- Create an unnamed Texture instead.
    return frame:CreateTexture(nil, layer, nil, subLayer)
end


local function deepcopy(orig)
    local orig_type = type(orig)
    local copy

    if orig_type == "table" then
        copy = {}

        for orig_key, orig_value in next, orig, nil do
            copy[deepcopy(orig_key)] = deepcopy(orig_value)
        end

        setmetatable(copy, deepcopy(getmetatable(orig)))
    else
        copy = orig
    end

    return copy
end

local function deepmerge(tbl1, tbl2)
    for k, v in pairs(tbl2) do
        if tbl1[k] == nil then
            if type(v) == "table" then
                tbl1[k] = {}
                deepmerge(tbl1[k], v)
            else
                tbl1[k] = v
            end
        end
    end
end

local weaktable = {__mode = "k"}
local healthBar = setmetatable({}, weaktable)
local myHealPrediction = setmetatable({}, weaktable)
local myHealPrediction2 = setmetatable({}, weaktable)
local otherHealPrediction = setmetatable({}, weaktable)
local otherHealPrediction2 = setmetatable({}, weaktable)
local healAbsorb = setmetatable({}, weaktable)
local overHealAbsorbGlow = setmetatable({}, weaktable)
local overAbsorbGlow = setmetatable({}, weaktable)
local healAbsorbRightShadow = setmetatable({}, weaktable)
local healAbsorbLeftShadow = setmetatable({}, weaktable)
local totalAbsorb = setmetatable({}, weaktable)
local totalAbsorbOverlay = setmetatable({}, weaktable)
local setGradient = setmetatable({}, weaktable)
local proxyFrame = setmetatable({}, weaktable)
local currUnitGUID = setmetatable({}, weaktable)

local tickIntervals

local guidToUnitFrame = {}
local guidToCompactUnitFrame = {}
local guidToNameplateFrame = {}

local lastFrameTime = -1
local deferredUnitFrames = {}
local deferredCompactUnitFrames = {}

local loadedSettings = false
local loadedFrame = false
local checkBoxes
local checkBox2
local checkBox3
local slider
local slider2
local slider3
local slider4
local sliderCheckBox
local sliderCheckBox2
local sliderCheckBox3
local sliderCheckBox4
local colorSwatches = {}

local function getIncomingHeals(unit)
    if not unit or not UnitCanAssist("player", unit) then
        return 0, 0, 0, 0
    end

    local dstGUID = UnitGUID(unit)
    local dstBitFlag = ClassicHealPredictionSettings.otherFilter
    local dstTime = getOtherEndTime()
    local srcGUID = UnitGUID("player")
    local srcBitFlag = HealComm.ALL_HEALS
    local srcTime = nil

    local modifier = HealComm:GetHealModifier(dstGUID) or 1.0
    local dstAmount1, dstAmount2, srcAmount1, srcAmount2 = HealComm:GetHealAmountEx(dstGUID, dstBitFlag, dstTime, srcGUID, srcBitFlag, srcTime)

    return (srcAmount1 or 0) * modifier, (srcAmount2 or 0) * modifier, (dstAmount1 or 0) * modifier, (dstAmount2 or 0) * modifier
end

local function updateHealPrediction(frame, unit, cutoff, gradient, colorPalette, colorPalette2, updateFillBar)
    if not myHealPrediction[frame] then
        return
    end

    local _, maxHealth = healthBar[frame]:GetMinMaxValues()
    local health = healthBar[frame]:GetValue()
    local myIncomingHeal1, myIncomingHeal2, otherIncomingHeal1, otherIncomingHeal2 = getIncomingHeals(unit)
    local currentTotalAbsorb = 0
    local currentHealAbsorb = 0

    local healAbsorb = healAbsorb[frame]

    if healAbsorb then
        currentHealAbsorb = 0

        if health < currentHealAbsorb then
            overHealAbsorbGlow[frame]:Show()
            currentHealAbsorb = health
        else
            overHealAbsorbGlow[frame]:Hide()
        end
    end

    local overhealing = maxHealth <= 0 and 0 or max((health - currentHealAbsorb + myIncomingHeal1 + otherIncomingHeal1) / maxHealth - 1, 0)

    do
        local overhealThreshold = ClassicHealPredictionSettings.overhealThreshold

        if overhealThreshold >= 0 and overhealing > overhealThreshold then
            colorPalette = colorPalette2
        end
    end

    local colors = ClassicHealPredictionSettings.colors

    local myHealPrediction1 = myHealPrediction[frame]
    local myHealPrediction2 = myHealPrediction2[frame]
    local otherHealPrediction1 = otherHealPrediction[frame]
    local otherHealPrediction2 = otherHealPrediction2[frame]

    if gradient then
        local r, g, b, a, r2, g2, b2

        r, g, b, a, r2, g2, b2 = unpack(colors[colorPalette[1]])

        if a == 0 then
            myIncomingHeal1 = 0
        else
            myHealPrediction1:SetGradient("VERTICAL", getColor(r2, g2, b2, a), getColor(r, g, b, a))
        end

        r, g, b, a, r2, g2, b2 = unpack(colors[colorPalette[2]])

        if a == 0 then
            myIncomingHeal2 = 0
        else
            myHealPrediction2:SetGradient("VERTICAL", getColor(r2, g2, b2, a), getColor(r, g, b, a))
        end

        r, g, b, a, r2, g2, b2 = unpack(colors[colorPalette[3]])

        if a == 0 then
            otherIncomingHeal1 = 0
        else
            otherHealPrediction1:SetGradient("VERTICAL", getColor(r2, g2, b2, a), getColor(r, g, b, a))
        end

        r, g, b, a, r2, g2, b2 = unpack(colors[colorPalette[4]])

        if a == 0 then
            otherIncomingHeal2 = 0
        else
            otherHealPrediction2:SetGradient("VERTICAL", getColor(r2, g2, b2, a), getColor(r, g, b, a))
        end
    else
        local r, g, b, a

        r, g, b, a = unpack(colors[colorPalette[1]])

        if a == 0 then
            myIncomingHeal1 = 0
        else
            myHealPrediction1:SetVertexColor(r, g, b, a)
        end

        r, g, b, a = unpack(colors[colorPalette[2]])

        if a == 0 then
            myIncomingHeal2 = 0
        else
            myHealPrediction2:SetVertexColor(r, g, b, a)
        end

        r, g, b, a = unpack(colors[colorPalette[3]])

        if a == 0 then
            otherIncomingHeal1 = 0
        else
            otherHealPrediction1:SetVertexColor(r, g, b, a)
        end

        r, g, b, a = unpack(colors[colorPalette[4]])

        if a == 0 then
            otherIncomingHeal2 = 0
        else
            otherHealPrediction2:SetVertexColor(r, g, b, a)
        end
    end

    local incomingHeal1
    local incomingHeal2

    if ClassicHealPredictionSettings.overlaying then
        incomingHeal1 = max(myIncomingHeal1, otherIncomingHeal1)
        incomingHeal2 = max(myIncomingHeal2, otherIncomingHeal2)
    else
        incomingHeal1 = myIncomingHeal1 + otherIncomingHeal1
        incomingHeal2 = myIncomingHeal2 + otherIncomingHeal2
    end

    local allIncomingHeal = incomingHeal1 + incomingHeal2

    if cutoff then
        allIncomingHeal = min(allIncomingHeal, maxHealth * cutoff - health + currentHealAbsorb)
    end

    incomingHeal1 = min(incomingHeal1, allIncomingHeal)
    incomingHeal2 = allIncomingHeal - incomingHeal1

    myIncomingHeal1 = min(myIncomingHeal1, incomingHeal1)
    myIncomingHeal2 = min(myIncomingHeal2, incomingHeal2)

    otherIncomingHeal1 = incomingHeal1 - myIncomingHeal1
    otherIncomingHeal2 = incomingHeal2 - myIncomingHeal2

    local overAbsorb = false

    if health - currentHealAbsorb + allIncomingHeal + currentTotalAbsorb >= maxHealth or health + currentTotalAbsorb >= maxHealth then
        if currentTotalAbsorb > 0 then
            overAbsorb = true
        end

        if allIncomingHeal > currentHealAbsorb then
            currentTotalAbsorb = max(0, maxHealth - (health - currentHealAbsorb + allIncomingHeal))
        else
            currentTotalAbsorb = max(0, maxHealth - health)
        end
    end

    if overAbsorb then
        overAbsorbGlow[frame]:Show()
    else
        overAbsorbGlow[frame]:Hide()
    end

    local healthTexture = healthBar[frame]:GetStatusBarTexture()
    local currentHealAbsorbPercent = 0
    local healAbsorbTexture

    if healAbsorb then
        currentHealAbsorbPercent = maxHealth <= 0 and 0 or currentHealAbsorb / maxHealth

        local healAbsorbLeftShadow = healAbsorbLeftShadow[frame]
        local healAbsorbRightShadow = healAbsorbRightShadow[frame]

        if currentHealAbsorb > allIncomingHeal then
            local shownHealAbsorb = currentHealAbsorb - allIncomingHeal
            local shownHealAbsorbPercent = maxHealth <= 0 and 0 or shownHealAbsorb / maxHealth

            healAbsorbTexture = updateFillBar(frame, healthTexture, healAbsorb, shownHealAbsorb, -shownHealAbsorbPercent)

            if allIncomingHeal > 0 then
                healAbsorbLeftShadow:Hide()
            else
                healAbsorbLeftShadow:SetPoint("TOPLEFT", healAbsorbTexture, "TOPLEFT", 0, 0)
                healAbsorbLeftShadow:SetPoint("BOTTOMLEFT", healAbsorbTexture, "BOTTOMLEFT", 0, 0)
                healAbsorbLeftShadow:Show()
            end

            if currentTotalAbsorb > 0 then
                healAbsorbRightShadow:SetPoint("TOPLEFT", healAbsorbTexture, "TOPRIGHT", -8, 0)
                healAbsorbRightShadow:SetPoint("BOTTOMLEFT", healAbsorbTexture, "BOTTOMRIGHT", -8, 0)
                healAbsorbRightShadow:Show()
            else
                healAbsorbRightShadow:Hide()
            end
        else
            healAbsorb:Hide()
            healAbsorbLeftShadow:Hide()
            healAbsorbRightShadow:Hide()
        end
    end

    local incomingHealsTexture = updateFillBar(frame, healthTexture, myHealPrediction1, myIncomingHeal1, -currentHealAbsorbPercent)
    incomingHealsTexture = updateFillBar(frame, incomingHealsTexture, otherHealPrediction1, otherIncomingHeal1)
    incomingHealsTexture = updateFillBar(frame, incomingHealsTexture, myHealPrediction2, myIncomingHeal2)
    incomingHealsTexture = updateFillBar(frame, incomingHealsTexture, otherHealPrediction2, otherIncomingHeal2)

    local appendTexture = healAbsorbTexture or incomingHealsTexture
    updateFillBar(frame, appendTexture, totalAbsorb[frame], currentTotalAbsorb)
end

local CompactUnitFrame_UpdateHealPrediction
local UnitFrameHealPredictionBars_Update

do
    local compactUnitFrameColorPalette = {1, 2, 5, 6}
    local compactUnitFrameColorPalette2 = {3, 4, 7, 8}
    local unitFrameColorPalette = {9, 10, 13, 14}
    local unitFrameColorPalette2 = {11, 12, 15, 16}

    function CompactUnitFrame_UpdateHealPrediction(frame)
        local cutoff
        local maxOverflow = ClassicHealPredictionSettings.raidFramesMaxOverflow

        if maxOverflow >= 0 then
            cutoff = 1.0 + maxOverflow
        end

        updateHealPrediction(frame, frame.displayedUnit, cutoff, setGradient[frame], compactUnitFrameColorPalette, compactUnitFrameColorPalette2, CompactUnitFrameUtil_UpdateFillBar)
    end

    function UnitFrameHealPredictionBars_Update(frame)
        local cutoff
        local maxOverflow = ClassicHealPredictionSettings.unitFramesMaxOverflow

        if maxOverflow >= 0 then
            cutoff = 1.0 + maxOverflow
        end

        updateHealPrediction(frame, frame.unit, cutoff, false, unitFrameColorPalette, unitFrameColorPalette2, UnitFrameUtil_UpdateFillBar)
    end
end

local function defer_CompactUnitFrame_UpdateHealPrediction(frame)
    if GetTime() > lastFrameTime then
        deferredCompactUnitFrames[frame] = true
    else
        CompactUnitFrame_UpdateHealPrediction(frame)
    end
end

local function defer_UnitFrameHealPredictionBars_Update(frame)
    if GetTime() > lastFrameTime then
        deferredUnitFrames[frame] = true
    else
        UnitFrameHealPredictionBars_Update(frame)
    end
end
-- Remove/disable any Blizzard mana cost prediction visuals on a mana bar.
-- Anniversary UI may attach textures/frames that make the mana bar look "already spent".
local function KillBlizzardManaCostPrediction(manaBar)
    if not manaBar then return end

    -- 1) Hide named known fields (different clients use different names)
    local candidates = {
        manaBar.ManaCostPredictionBar,
        manaBar.manaCostPredictionBar,
        manaBar.CostPredictionBar,
        manaBar.costPredictionBar,
        manaBar.CostPrediction,
        manaBar.costPrediction,
    }

    for _, obj in ipairs(candidates) do
        if obj then
            if obj.UnregisterAllEvents then obj:UnregisterAllEvents() end
            if obj.SetScript then obj:SetScript("OnEvent", nil); obj:SetScript("OnUpdate", nil) end
            if obj.Hide then obj:Hide() end
            if obj.SetAlpha then obj:SetAlpha(0) end
        end
    end

    -- 2) Hide any child frames that look like cost prediction
    if manaBar.GetChildren then
        local children = { manaBar:GetChildren() }
        for _, child in ipairs(children) do
            local n = child and child.GetName and child:GetName()
            if n and (n:find("ManaCost", 1, true) or n:find("CostPrediction", 1, true)) then
                if child.UnregisterAllEvents then child:UnregisterAllEvents() end
                if child.SetScript then child:SetScript("OnEvent", nil); child:SetScript("OnUpdate", nil) end
                if child.Hide then child:Hide() end
                if child.SetAlpha then child:SetAlpha(0) end
            end
        end
    end

    -- 3) Hide any regions (textures) that look like cost prediction
    if manaBar.GetRegions then
        local regions = { manaBar:GetRegions() }
        for _, region in ipairs(regions) do
            if region and region.GetObjectType and region:GetObjectType() == "Texture" then
                local n = region.GetName and region:GetName()
                if n and (n:find("ManaCost", 1, true) or n:find("CostPrediction", 1, true)) then
                    if region.Hide then region:Hide() end
                    if region.SetAlpha then region:SetAlpha(0) end
                end
            end
        end
    end
end

-- Helper: some Classic/TBC Anniversary builds use different field names for the mana/power bar.
local function resolveManaBar(frame)
    if not frame then return nil end

    -- Common field names across branches
    local bar = frame.manabar or frame.manaBar or frame.powerBar or frame.PowerBar or frame.ManaBar
    if bar and bar.GetStatusBarTexture then
        return bar
    end

    -- Fallback to well-known globals by frame name
    local name = frame.GetName and frame:GetName()
    if name then
        bar = _G[name .. "ManaBar"] or _G[name .. "PowerBar"]
        if bar and bar.GetStatusBarTexture then
            return bar
        end
    end

    -- Special-case: PlayerFrame almost always has a global mana bar
    if frame == PlayerFrame and _G.PlayerFrameManaBar and _G.PlayerFrameManaBar.GetStatusBarTexture then
        return _G.PlayerFrameManaBar
    end

    return nil
end
local function disableBlizzardManaCostPrediction(frame)
    if not frame or frame.unit ~= "player" then return end

    local manaBar = resolveManaBar(frame)
    if not manaBar then return end

    -- Common places where the default UI attaches a mana cost prediction region
    local candidates = {
        manaBar.ManaCostPredictionBar,
        manaBar.manaCostPredictionBar,
        manaBar.CostPredictionBar,
        manaBar.costPredictionBar,
        frame.ManaCostPredictionBar,
        frame.manaCostPredictionBar,
        _G.PlayerFrameManaCostPredictionBar,
        _G.PlayerFrameManaCostPrediction,
    }

    for _, obj in ipairs(candidates) do
        if obj then
            if obj.UnregisterAllEvents then obj:UnregisterAllEvents() end
            if obj.SetScript then obj:SetScript("OnEvent", nil); obj:SetScript("OnUpdate", nil) end
            if obj.Hide then obj:Hide() end
            if obj.SetAlpha then obj:SetAlpha(0) end
        end
    end
end
-- Draw the mana cost overlay so it touches the CURRENT fill edge (not the bar's right edge).
-- This avoids "[mana][gap][highlight]" after the first cast.
local function UpdateManaCostOverlayAtFillEdge(manaBar, overlayTex, cost)
    cost = tonumber(cost) or 0
    if cost <= 0 then
        overlayTex:Hide()
        return
    end

    local maxPower = UnitPowerMax("player", manaBar.powerType)
    local curPower = UnitPower("player", manaBar.powerType) or 0
    if not maxPower or maxPower <= 0 or curPower < 0 then
        overlayTex:Hide()
        return
    end

    local barW = manaBar:GetWidth() or 0
    if barW <= 1 then
        overlayTex:Hide()
        return
    end

    -- Overlay width proportional to the SPELL COST (as part of max mana)
    local width = barW * (cost / maxPower)
    if width <= 1 then
        overlayTex:Hide()
        return
    end

    -- Shift the overlay left by the current empty portion, so RIGHT edge sits at fill edge.
    local emptyWidth = barW * (1 - (curPower / maxPower))
    if emptyWidth < 0 then emptyWidth = 0 end
    if emptyWidth > barW then emptyWidth = barW end

    overlayTex:ClearAllPoints()
    overlayTex:SetPoint("TOP", manaBar, "TOP", 0, 0)
    overlayTex:SetPoint("BOTTOM", manaBar, "BOTTOM", 0, 0)
    overlayTex:SetPoint("RIGHT", manaBar, "RIGHT", -emptyWidth, 0)
    overlayTex:SetWidth(width)
    overlayTex:Show()
end




local function unitFrameManaCostPredictionBars_Update(frame, isStarting, startTime, endTime, spellID)
    if frame.unit ~= "player" or not frame.myManaCostPredictionBar then
        return
    end

    if not ClassicHealPredictionSettings.showManaCostPrediction then
        frame.myManaCostPredictionBar:Hide()
        return
    end

    -- Resolve mana bar reliably across clients
    local manaBar = resolveManaBar(frame)
    if not manaBar then
        frame.myManaCostPredictionBar:Hide()
        return
    end
    frame.manabar = manaBar -- cache for later calls
disableBlizzardManaCostPrediction(frame)

    local cost = 0

    -- In some Classic clients (incl. some Anniversary builds), CastingInfo() / UnitCastingInfo()
    -- may not return spellID reliably. Use spellID from the UNIT_SPELLCAST_* events when possible,
    -- and fall back gracefully when it's missing.
    if not isStarting or startTime == endTime then
        local name = CastingInfo()
        if name and frame.predictedPowerCost then
            cost = frame.predictedPowerCost
        else
            frame.predictedPowerCost = nil
        end
    elseif spellID then
        local costTable = GetSpellPowerCost(spellID)
        if costTable then
            for _, costInfo in pairs(costTable) do
                if costInfo.type == manaBar.powerType then
                    cost = costInfo.cost or 0
                    break
                end
            end
        end
        frame.predictedPowerCost = cost
    else
        -- No spellID available: we can't compute an accurate cost prediction.
        frame.predictedPowerCost = nil
    end

    local manaBarTexture = manaBar:GetStatusBarTexture()

    local r, g, b, a = unpack(ClassicHealPredictionSettings.colors[17])
-- force a minimum alpha so it reads like a highlight, not like "missing mana"
if not a or a < 0.55 then a = 0.55 end
frame.myManaCostPredictionBar:SetVertexColor(r, g, b, a)
if frame.myManaCostPredictionBar.SetBlendMode then
    frame.myManaCostPredictionBar:SetBlendMode("ADD")
end


UnitFrameManaBar_Update(frame.manabar, "player")
UpdateManaCostOverlayAtFillEdge(frame.manabar, frame.myManaCostPredictionBar, cost)
end


local function UnitFrameHealPredictionBars_UpdateSize(self)
    if not myHealPrediction[self] or not otherHealPrediction[self] then
        return
    end

    defer_UnitFrameHealPredictionBars_Update(self)
end

hooksecurefunc(
    "CompactUnitFrame_UpdateUnitEvents",
    function(frame)
        if frame:IsForbidden() then return end

        -- Only unregister if the client actually provides frequent updates for this frame.
        -- Keeps compatibility with branches that still rely on UNIT_HEALTH.
        if frame:IsEventRegistered("UNIT_HEALTH_FREQUENT") then
            frame:UnregisterEvent("UNIT_HEALTH")
        end
    end
)

hooksecurefunc(
    "CompactUnitFrame_OnEvent",
    function(self, event, ...)
        if event == self.updateAllEvent and (not self.updateAllFilter or self.updateAllFilter(self, event, ...)) then
            return
        end

        local unit = ...

        if unit == self.unit or unit == self.displayedUnit then
            if event == "UNIT_HEALTH_FREQUENT" or event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
                defer_CompactUnitFrame_UpdateHealPrediction(self)
            end
        end
    end
)

local function compactUnitFrame_UpdateAll(frame)
    local unit = frame.displayedUnit

    do
        local unitGUID = currUnitGUID[frame]
        local newUnitGUID = unit and UnitGUID(unit)

        if newUnitGUID ~= unitGUID then
            if unitGUID then
                guidToCompactUnitFrame[unitGUID][frame] = nil

                if next(guidToCompactUnitFrame[unitGUID]) == nil then
                    guidToCompactUnitFrame[unitGUID] = nil
                end
            end

            if newUnitGUID then
                guidToCompactUnitFrame[newUnitGUID] = guidToCompactUnitFrame[newUnitGUID] or {}
                guidToCompactUnitFrame[newUnitGUID][frame] = true
            end

            currUnitGUID[frame] = newUnitGUID
        end
    end

    defer_CompactUnitFrame_UpdateHealPrediction(frame)
end

hooksecurefunc("CompactUnitFrame_UpdateAll", compactUnitFrame_UpdateAll)

hooksecurefunc("CompactUnitFrame_UpdateHealth", defer_CompactUnitFrame_UpdateHealPrediction)

hooksecurefunc("CompactUnitFrame_UpdateMaxHealth", defer_CompactUnitFrame_UpdateHealPrediction)

local function unitFrame_Update(self)
    do
        local unit = self.unit
        local unitGUID = currUnitGUID[self]
        local newUnitGUID = unit and UnitGUID(unit)

        if newUnitGUID ~= unitGUID then
            if unitGUID then
                guidToUnitFrame[unitGUID][self] = nil

                if next(guidToUnitFrame[unitGUID]) == nil then
                    guidToUnitFrame[unitGUID] = nil
                end
            end

            if newUnitGUID then
                guidToUnitFrame[newUnitGUID] = guidToUnitFrame[newUnitGUID] or {}
                guidToUnitFrame[newUnitGUID][self] = true
            end

            currUnitGUID[self] = newUnitGUID
        end
    end

    defer_UnitFrameHealPredictionBars_Update(self)
    unitFrameManaCostPredictionBars_Update(self)
end

hooksecurefunc("UnitFrame_SetUnit", unitFrame_Update)

hooksecurefunc("UnitFrame_Update", unitFrame_Update)

local function unitFrame_OnEvent(self, event, unit, castGUID, spellID)
    if unit == self.unit then
        if event == "UNIT_MAXHEALTH" then
            defer_UnitFrameHealPredictionBars_Update(self)

        elseif event == "UNIT_SPELLCAST_START"
            or event == "UNIT_SPELLCAST_STOP"
            or event == "UNIT_SPELLCAST_FAILED"
            or event == "UNIT_SPELLCAST_SUCCEEDED" then

            assert(unit == "player")

            -- CastingInfo() is still useful for timing, but spellID must come from the event in some clients
            local name, text, texture, startTime, endTime = CastingInfo()
            unitFrameManaCostPredictionBars_Update(self, event == "UNIT_SPELLCAST_START", startTime, endTime, spellID)
        end
    end
end


hooksecurefunc("UnitFrame_OnEvent", unitFrame_OnEvent)

hooksecurefunc(
    "UnitFrameHealthBar_OnUpdate",
    function(self)
        if not self.disconnected and not self.lockValues then
            if not self.ignoreNoUnit or UnitGUID(self.unit) then
                defer_UnitFrameHealPredictionBars_Update(self:GetParent())
            end
        end
    end
)

hooksecurefunc(
    "UnitFrameHealthBar_Update",
    function(statusbar, unit)
        if not statusbar or statusbar.lockValues then
            return
        end

        defer_UnitFrameHealPredictionBars_Update(statusbar:GetParent())
    end
)

local function UpdateHealPrediction(...)
    for j = 1, select("#", ...) do
        local unitGUID = select(j, ...)

        do
            local unitFrames = guidToUnitFrame[unitGUID]

            if unitFrames then
                for unitFrame in pairs(unitFrames) do
                    defer_UnitFrameHealPredictionBars_Update(unitFrame)
                end
            end
        end

        do
            local compactUnitFrames = guidToCompactUnitFrame[unitGUID]

            if compactUnitFrames then
                for compactUnitFrame in pairs(compactUnitFrames) do
                    defer_CompactUnitFrame_UpdateHealPrediction(compactUnitFrame)
                end
            end
        end

        do
            local namePlateFrame = guidToNameplateFrame[unitGUID]

            if namePlateFrame then
                defer_CompactUnitFrame_UpdateHealPrediction(namePlateFrame)
            end
        end
    end
end

local function updateAllFrames()
    do
        local allUnitFrames = {}

        for _, unitFrames in pairs(guidToUnitFrame) do
            if unitFrames then
                for unitFrame in pairs(unitFrames) do
                    allUnitFrames[unitFrame] = true
                end
            end
        end

        for unitFrame in pairs(allUnitFrames) do
            local isParty = unitFrame:GetID() ~= 0
            unitFrame_Update(unitFrame, isParty)
        end
    end

    do
        local allCompactUnitFrames = {}

        for _, compactUnitFrames in pairs(guidToCompactUnitFrame) do
            if compactUnitFrames then
                for compactUnitFrame in pairs(compactUnitFrames) do
                    allCompactUnitFrames[compactUnitFrame] = true
                end
            end
        end

        for compactUnitFrame in pairs(allCompactUnitFrames) do
            compactUnitFrame_UpdateAll(compactUnitFrame)
        end
    end

    do
        local allNameplateFrames = {}

        for _, namePlateFrame in pairs(guidToNameplateFrame) do
            allNameplateFrames[namePlateFrame] = namePlateFrame
        end

        for namePlateFrame in pairs(allNameplateFrames) do
            compactUnitFrame_UpdateAll(namePlateFrame)
        end
    end
end

local function ClassicHealPrediction_OnEvent(event, arg1)
    if event == "GROUP_ROSTER_UPDATE" then
        if InCombatLockdown() then
            for _, compactUnitFrames in pairs(guidToCompactUnitFrame) do
                if compactUnitFrames then
                    for compactUnitFrame in pairs(compactUnitFrames) do
                        defer_CompactUnitFrame_UpdateHealPrediction(compactUnitFrame)
                    end
                end
            end
        end
    else
        local namePlateUnitToken = arg1
		if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then
    return
end

if not namePlateUnitToken then
    return
end

        if not UnitCanAssist("player", namePlateUnitToken) then
            return
        end

        local unitGUID = UnitGUID(namePlateUnitToken)

        if event == "NAME_PLATE_UNIT_ADDED" then
            local namePlate = C_NamePlate.GetNamePlateForUnit(namePlateUnitToken)
            local namePlateFrame = namePlate and namePlate.UnitFrame
            guidToNameplateFrame[unitGUID] = namePlateFrame

            if namePlateFrame then
                defer_CompactUnitFrame_UpdateHealPrediction(namePlateFrame)
            end
        elseif event == "NAME_PLATE_UNIT_REMOVED" then
            guidToNameplateFrame[unitGUID] = nil
        end
    end
end

local function ClassicHealPrediction_OnUpdate()
    for unitFrame in pairs(deferredUnitFrames) do
        UnitFrameHealPredictionBars_Update(unitFrame)
    end

    for compactUnitFrame in pairs(deferredCompactUnitFrames) do
        CompactUnitFrame_UpdateHealPrediction(compactUnitFrame)
    end

    wipe(deferredUnitFrames)
    wipe(deferredCompactUnitFrames)

    lastFrameTime = GetTime()
end

do
    local function defaultCompactUnitFrameSetup(frame)
        if frame:IsForbidden() or myHealPrediction[frame] then
            return
        end

        setGradient[frame] = true
        healthBar[frame] = frame.healthBar
		-- Make sure we have the correct mana bar reference (client-dependent field names)
frame.manabar = frame.manabar or resolveManaBar(frame)


        myHealPrediction[frame] = createTexture(frame, "$parentMyHealPrediction", "BORDER", 5)
        myHealPrediction[frame]:ClearAllPoints()
        myHealPrediction[frame]:SetColorTexture(1, 1, 1)

        myHealPrediction2[frame] = createTexture(frame, "$parentMyHealPrediction2", "BORDER", 5)
        myHealPrediction2[frame]:ClearAllPoints()
        myHealPrediction2[frame]:SetColorTexture(1, 1, 1)

        otherHealPrediction[frame] = createTexture(frame, "$parentOtherHealPrediction", "BORDER", 5)
        otherHealPrediction[frame]:ClearAllPoints()
        otherHealPrediction[frame]:SetColorTexture(1, 1, 1)

        otherHealPrediction2[frame] = createTexture(frame, "$parentOtherHealPrediction2", "BORDER", 5)
        otherHealPrediction2[frame]:ClearAllPoints()
        otherHealPrediction2[frame]:SetColorTexture(1, 1, 1)

        totalAbsorb[frame] = createTexture(frame, "$parentTotalAbsorb", "BORDER", 5)
        totalAbsorb[frame]:ClearAllPoints()
        totalAbsorb[frame]:SetTexture("Interface\\RaidFrame\\Shield-Fill")

        totalAbsorbOverlay[frame] = createTexture(frame, "$parentTotalAbsorbOverlay", "BORDER", 6)
        totalAbsorb[frame].overlay = totalAbsorbOverlay[frame]
        totalAbsorbOverlay[frame]:SetTexture("Interface\\RaidFrame\\Shield-Overlay", true, true)
        totalAbsorbOverlay[frame]:SetAllPoints(totalAbsorb[frame])
        totalAbsorbOverlay[frame].tileSize = 32

        healAbsorb[frame] = createTexture(frame, "$parentMyHealAbsorb", "ARTWORK", 1)
        healAbsorb[frame]:ClearAllPoints()
        healAbsorb[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Fill", true, true)

        healAbsorbLeftShadow[frame] = createTexture(frame, "$parentMyHealAbsorbLeftShadow", "ARTWORK", 1)
        healAbsorbLeftShadow[frame]:ClearAllPoints()
        healAbsorbLeftShadow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Edge")

        healAbsorbRightShadow[frame] = createTexture(frame, "$parentMyHealAbsorbRightShadow", "ARTWORK", 1)
        healAbsorbRightShadow[frame]:ClearAllPoints()
        healAbsorbRightShadow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Edge")
        healAbsorbRightShadow[frame]:SetTexCoord(1, 0, 0, 1)

        overAbsorbGlow[frame] = createTexture(frame, "$parentOverAbsorbGlow", "ARTWORK", 2)
        overAbsorbGlow[frame]:ClearAllPoints()
        overAbsorbGlow[frame]:SetTexture("Interface\\RaidFrame\\Shield-Overshield")
        overAbsorbGlow[frame]:SetBlendMode("ADD")
        overAbsorbGlow[frame]:SetPoint("BOTTOMLEFT", healthBar[frame], "BOTTOMRIGHT", -7, 0)
        overAbsorbGlow[frame]:SetPoint("TOPLEFT", healthBar[frame], "TOPRIGHT", -7, 0)
        overAbsorbGlow[frame]:SetWidth(16)

        overHealAbsorbGlow[frame] = createTexture(frame, "$parentOverHealAbsorbGlow", "ARTWORK", 2)
        overHealAbsorbGlow[frame]:ClearAllPoints()
        overHealAbsorbGlow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Overabsorb")
        overHealAbsorbGlow[frame]:SetBlendMode("ADD")
        overHealAbsorbGlow[frame]:SetPoint("BOTTOMRIGHT", healthBar[frame], "BOTTOMLEFT", 7, 0)
        overHealAbsorbGlow[frame]:SetPoint("TOPRIGHT", healthBar[frame], "TOPLEFT", 7, 0)
        overHealAbsorbGlow[frame]:SetWidth(16)
    end

    hooksecurefunc("DefaultCompactUnitFrameSetup", defaultCompactUnitFrameSetup)

    local defaultCompactMiniFrameSetup = defaultCompactUnitFrameSetup

    hooksecurefunc("DefaultCompactMiniFrameSetup", defaultCompactMiniFrameSetup)

    local compactRaidFrameReservation_GetFrame

    hooksecurefunc(
        "CompactRaidFrameReservation_GetFrame",
        function(self, key)
            compactRaidFrameReservation_GetFrame = self.reservations[key]
        end
    )

    local frameCreationSpecifiers = {
        raid = {mapping = UnitGUID, setUpFunc = defaultCompactUnitFrameSetup},
        pet = {setUpFunc = defaultCompactMiniFrameSetup},
        flagged = {mapping = UnitGUID, setUpFunc = defaultCompactUnitFrameSetup},
        target = {setUpFunc = defaultCompactMiniFrameSetup}
    }

-- Some Classic/TBC Anniversary builds don't expose CompactRaidFrameContainer_GetUnitFrame as a global.
-- Try multiple hook targets and fall back gracefully if compact raid frames aren't present.
do
    local hookTarget, hookName

    if type(_G.CompactRaidFrameContainer_GetUnitFrame) == "function" then
        hookTarget = "CompactRaidFrameContainer_GetUnitFrame"
        hookName = nil
    elseif type(_G.CompactRaidFrameContainer) == "table" and type(_G.CompactRaidFrameContainer.GetUnitFrame) == "function" then
        hookTarget = _G.CompactRaidFrameContainer
        hookName = "GetUnitFrame"
    end

    if hookTarget then
        hooksecurefunc(
            hookTarget,
            hookName,
            function(self, unit, frameType)
                if not compactRaidFrameReservation_GetFrame then
                    local info = frameCreationSpecifiers[frameType]
                    if not info then return end

                    local mapping
                    if info.mapping then
                        mapping = info.mapping(unit)
                    else
                        mapping = unit
                    end

                    local frame = self.frameReservations
                        and self.frameReservations[frameType]
                        and self.frameReservations[frameType].reservations
                        and self.frameReservations[frameType].reservations[mapping]

                    if frame then
                        info.setUpFunc(frame)
                    end
                end
            end
        )
    end
end


    hooksecurefunc(
        "DefaultCompactNamePlateFrameSetup",
        function(frame)
            if frame:IsForbidden() or myHealPrediction[frame] then
                return
            end

            healthBar[frame] = frame.healthBar

            myHealPrediction[healthBar[frame]] = createTexture(healthBar[frame], nil, "BORDER", 5)
            myHealPrediction[frame] = myHealPrediction[healthBar[frame]]
            myHealPrediction[frame]:ClearAllPoints()
            myHealPrediction[frame]:SetTexture("Interface/TargetingFrame/UI-TargetingFrame-BarFill")

            otherHealPrediction[healthBar[frame]] = createTexture(healthBar[frame], nil, "BORDER", 5)
            otherHealPrediction[frame] = otherHealPrediction[healthBar[frame]]
            otherHealPrediction[frame]:ClearAllPoints()
            otherHealPrediction[frame]:SetTexture("Interface/TargetingFrame/UI-TargetingFrame-BarFill")

            myHealPrediction2[healthBar[frame]] = createTexture(healthBar[frame], nil, "BORDER", 5)
            myHealPrediction2[frame] = myHealPrediction2[healthBar[frame]]
            myHealPrediction2[frame]:ClearAllPoints()
            myHealPrediction2[frame]:SetTexture("Interface/TargetingFrame/UI-TargetingFrame-BarFill")

            otherHealPrediction2[healthBar[frame]] = createTexture(healthBar[frame], nil, "BORDER", 5)
            otherHealPrediction2[frame] = otherHealPrediction2[healthBar[frame]]
            otherHealPrediction2[frame]:ClearAllPoints()
            otherHealPrediction2[frame]:SetTexture("Interface/TargetingFrame/UI-TargetingFrame-BarFill")

            totalAbsorb[healthBar[frame]] = createTexture(healthBar[frame], nil, "BORDER", 5)
            totalAbsorb[frame] = totalAbsorb[healthBar[frame]]
            totalAbsorb[frame]:ClearAllPoints()
            totalAbsorb[frame]:SetTexture("Interface\\RaidFrame\\Shield-Fill")

            totalAbsorbOverlay[healthBar[frame]] = createTexture(healthBar[frame], nil, "BORDER", 6)
            totalAbsorbOverlay[frame] = totalAbsorbOverlay[healthBar[frame]]
            totalAbsorb[frame].overlay = totalAbsorbOverlay[frame]
            totalAbsorbOverlay[frame]:SetAllPoints(totalAbsorb[frame])
            totalAbsorbOverlay[frame]:SetTexture("Interface\\RaidFrame\\Shield-Overlay", true, true)
            totalAbsorbOverlay[frame].tileSize = 20

            healAbsorb[healthBar[frame]] = createTexture(healthBar[frame], nil, "ARTWORK", 1)
            healAbsorb[frame] = healAbsorb[healthBar[frame]]
            healAbsorb[frame]:ClearAllPoints()
            healAbsorb[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Fill", true, true)

            healAbsorbLeftShadow[healthBar[frame]] = createTexture(healthBar[frame], nil, "ARTWORK", 1)
            healAbsorbLeftShadow[frame] = healAbsorbLeftShadow[healthBar[frame]]
            healAbsorbLeftShadow[frame]:ClearAllPoints()
            healAbsorbLeftShadow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Edge")

            healAbsorbRightShadow[healthBar[frame]] = createTexture(healthBar[frame], nil, "ARTWORK", 1)
            healAbsorbRightShadow[frame] = healAbsorbRightShadow[healthBar[frame]]
            healAbsorbRightShadow[frame]:ClearAllPoints()
            healAbsorbRightShadow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Edge")
            healAbsorbRightShadow[frame]:SetTexCoord(1, 0, 0, 1)

            overAbsorbGlow[healthBar[frame]] = createTexture(healthBar[frame], nil, "ARTWORK", 2)
            overAbsorbGlow[frame] = overAbsorbGlow[healthBar[frame]]
            overAbsorbGlow[frame]:ClearAllPoints()
            overAbsorbGlow[frame]:SetTexture("Interface\\RaidFrame\\Shield-Overshield")
            overAbsorbGlow[frame]:SetBlendMode("ADD")
            overAbsorbGlow[frame]:SetPoint("BOTTOMLEFT", healthBar[frame], "BOTTOMRIGHT", -4, -1)
            overAbsorbGlow[frame]:SetPoint("TOPLEFT", healthBar[frame], "TOPRIGHT", -4, 1)
            overAbsorbGlow[frame]:SetHeight(8)

            overHealAbsorbGlow[healthBar[frame]] = createTexture(healthBar[frame], nil, "ARTWORK", 2)
            overHealAbsorbGlow[frame] = overHealAbsorbGlow[healthBar[frame]]
            overHealAbsorbGlow[frame]:ClearAllPoints()
            overHealAbsorbGlow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Overabsorb")
            overHealAbsorbGlow[frame]:SetBlendMode("ADD")
            overHealAbsorbGlow[frame]:SetPoint("BOTTOMRIGHT", healthBar[frame], "BOTTOMLEFT", 2, -1)
            overHealAbsorbGlow[frame]:SetPoint("TOPRIGHT", healthBar[frame], "TOPLEFT", 2, -1)
            overHealAbsorbGlow[frame]:SetHeight(8)
        end
    )
local function resolveHealthBar(frame)
    if not frame then return nil end

    -- common field names
    local bar = frame.healthbar or frame.healthBar or frame.HealthBar
    if bar and bar.GetStatusBarTexture then
        return bar
    end

    -- fallback via global names
    local name = frame.GetName and frame:GetName()
    if name then
        bar = _G[name .. "HealthBar"] or _G[name .. "healthbar"]
        if bar and bar.GetStatusBarTexture then
            return bar
        end
    end

    -- known globals
    if frame == PlayerFrame and _G.PlayerFrameHealthBar then return _G.PlayerFrameHealthBar end
    if frame == TargetFrame and _G.TargetFrameHealthBar then return _G.TargetFrameHealthBar end

    return nil
end



    local function initUnitFrame(frame, createTextureArgs)
	    if not frame then
			return
		end
        local textures = {}

        for _, args in pairs(createTextureArgs) do
            local depth, name, layer, subLayer = unpack(args)
            textures[name] = createTexture(getChild(frame, unpack(depth)), name, layer, subLayer)
        end

healthBar[frame] = resolveHealthBar(frame)
if not healthBar[frame] then
    -- Without a health bar, all prediction rendering will be unreliable.
    UnitFrame_Update(frame)
    return
end

-- Create a dedicated mana-cost overlay texture for the PLAYER only.
-- Do NOT reuse "$parentManaCostPredictionBar" because on some clients it can refer to a fill-bar object,
-- which makes the real mana bar look like it already spent the mana.
if frame.unit == "player" then
    local manaBar = resolveManaBar(frame)
    if manaBar then
        frame.manabar = manaBar -- cache
		KillBlizzardManaCostPrediction(manaBar)


        if not frame.myManaCostPredictionBar or not frame.myManaCostPredictionBar.SetTexture then
            frame.myManaCostPredictionBar = manaBar:CreateTexture(nil, "OVERLAY", nil, 7)
        end

        frame.myManaCostPredictionBar:ClearAllPoints()
        frame.myManaCostPredictionBar:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")
        frame.myManaCostPredictionBar:SetDrawLayer("OVERLAY", 7)
        if frame.myManaCostPredictionBar.SetBlendMode then
            frame.myManaCostPredictionBar:SetBlendMode("ADD") -- optional; remove if too "glowy"
        end
        frame.myManaCostPredictionBar:Hide()

        if not proxyFrame[frame] then
            proxyFrame[frame] = CreateFrame("Frame")
            proxyFrame[frame]:RegisterUnitEvent("UNIT_SPELLCAST_START", frame.unit)
            proxyFrame[frame]:RegisterUnitEvent("UNIT_SPELLCAST_STOP", frame.unit)
            proxyFrame[frame]:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", frame.unit)
            proxyFrame[frame]:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", frame.unit)
            proxyFrame[frame]:SetScript("OnEvent", function(_, ...) unitFrame_OnEvent(frame, ...) end)
        end
    end
end


        myHealPrediction[frame] = textures["$parentMyHealPredictionBar"]

        if not myHealPrediction[frame] then
            UnitFrame_Update(frame)
            return
        end

        myHealPrediction[frame]:ClearAllPoints()
        myHealPrediction[frame]:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")

        myHealPrediction2[frame] = textures["$parentMyHealPredictionBar2"]
        myHealPrediction2[frame]:ClearAllPoints()
        myHealPrediction2[frame]:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")

        otherHealPrediction[frame] = textures["$parentOtherHealPredictionBar"]
        otherHealPrediction[frame]:ClearAllPoints()
        otherHealPrediction[frame]:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")

        otherHealPrediction2[frame] = textures["$parentOtherHealPredictionBar2"]
        otherHealPrediction2[frame]:ClearAllPoints()
        otherHealPrediction2[frame]:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")

        totalAbsorb[frame] = textures["$parentTotalAbsorbBar"]
        totalAbsorb[frame]:ClearAllPoints()
        totalAbsorb[frame]:SetTexture("Interface\\RaidFrame\\Shield-Fill")

        totalAbsorbOverlay[frame] = textures["$parentTotalAbsorbBarOverlay"]
        totalAbsorb[frame].overlay = totalAbsorbOverlay[frame]
        totalAbsorbOverlay[frame]:ClearAllPoints()
        totalAbsorbOverlay[frame]:SetTexture("Interface\\RaidFrame\\Shield-Overlay", true, true)
        totalAbsorbOverlay[frame]:SetAllPoints(totalAbsorb[frame])
        totalAbsorbOverlay[frame].tileSize = 32

        healAbsorb[frame] = textures["$parentHealAbsorbBar"]
        healAbsorb[frame]:ClearAllPoints()
        healAbsorb[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Fill", true, true)

        healAbsorbLeftShadow[frame] = textures["$parentHealAbsorbBarLeftShadow"]
        healAbsorbLeftShadow[frame]:ClearAllPoints()
        healAbsorbLeftShadow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Edge")

        healAbsorbRightShadow[frame] = textures["$parentHealAbsorbBarRightShadow"]
        healAbsorbRightShadow[frame]:ClearAllPoints()
        healAbsorbRightShadow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Edge")
        healAbsorbRightShadow[frame]:SetTexCoord(1, 0, 0, 1)

        overAbsorbGlow[frame] = textures["$parentOverAbsorbGlow"]
        overAbsorbGlow[frame]:ClearAllPoints()
        overAbsorbGlow[frame]:SetTexture("Interface\\RaidFrame\\Shield-Overshield")
        overAbsorbGlow[frame]:SetBlendMode("ADD")
        overAbsorbGlow[frame]:SetPoint("BOTTOMLEFT", healthBar[frame], "BOTTOMRIGHT", -7, 0)
        overAbsorbGlow[frame]:SetPoint("TOPLEFT", healthBar[frame], "TOPRIGHT", -7, 0)
        overAbsorbGlow[frame]:SetWidth(16)

        overHealAbsorbGlow[frame] = textures["$parentOverHealAbsorbGlow"]
        overHealAbsorbGlow[frame]:ClearAllPoints()
        overHealAbsorbGlow[frame]:SetTexture("Interface\\RaidFrame\\Absorb-Overabsorb")
        overHealAbsorbGlow[frame]:SetBlendMode("ADD")
        overHealAbsorbGlow[frame]:SetPoint("BOTTOMRIGHT", healthBar[frame], "BOTTOMLEFT", 7, 0)
        overHealAbsorbGlow[frame]:SetPoint("TOPRIGHT", healthBar[frame], "TOPLEFT", 7, 0)
        overHealAbsorbGlow[frame]:SetWidth(16)

        frame:RegisterUnitEvent("UNIT_MAXHEALTH", frame.unit)

        healthBar[frame]:SetScript(
            "OnSizeChanged",
            function(self)
                UnitFrameHealPredictionBars_UpdateSize(self:GetParent())
            end
        )

        UnitFrame_Update(frame)
    end

    initUnitFrame(
        PlayerFrame,
        {
            {{}, "$parentTotalAbsorbBar", "ARTWORK"},
            {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
            {{1, 1}, "$parentMyHealPredictionBar", "BACKGROUND"},
            {{1, 1}, "$parentOtherHealPredictionBar", "BACKGROUND"},
            {{1, 1}, "$parentMyHealPredictionBar2", "BACKGROUND"},
            {{1, 1}, "$parentOtherHealPredictionBar2", "BACKGROUND"},
            {{1, 1}, "$parentHealAbsorbBar", "BACKGROUND"},
            {{1, 1}, "$parentHealAbsorbBarLeftShadow", "BACKGROUND"},
            {{1, 1}, "$parentHealAbsorbBarRightShadow", "BACKGROUND"},
            {{1, 1}, "$parentOverAbsorbGlow", "ARTWORK", 1},
            {{1, 1}, "$parentOverHealAbsorbGlow", "ARTWORK", 1}
        }
    )

    initUnitFrame(
        PetFrame,
        {
            {{}, "$parentTotalAbsorbBar", "ARTWORK"},
            {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
            {{1, 1}, "$parentMyHealPredictionBar", "OVERLAY"},
            {{1, 1}, "$parentOtherHealPredictionBar", "BACKGROUND"},
            {{1, 1}, "$parentMyHealPredictionBar2", "BACKGROUND"},
            {{1, 1}, "$parentOtherHealPredictionBar2", "BACKGROUND"},
            {{1, 1}, "$parentHealAbsorbBar", "BACKGROUND"},
            {{1, 1}, "$parentHealAbsorbBarLeftShadow", "BACKGROUND"},
            {{1, 1}, "$parentHealAbsorbBarRightShadow", "BACKGROUND"},
            {{1, 1}, "$parentOverAbsorbGlow", "ARTWORK"},
            {{1, 1}, "$parentOverHealAbsorbGlow", "ARTWORK"}
        }
    )

    initUnitFrame(
        TargetFrame,
        {
            {{}, "$parentTotalAbsorbBar", "ARTWORK"},
            {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
            {{}, "$parentMyHealPredictionBar", "ARTWORK", 1},
            {{}, "$parentOtherHealPredictionBar", "ARTWORK", 1},
            {{}, "$parentMyHealPredictionBar2", "ARTWORK", 1},
            {{}, "$parentOtherHealPredictionBar2", "ARTWORK", 1},
            {{}, "$parentHealAbsorbBar", "ARTWORK", 1},
            {{}, "$parentHealAbsorbBarLeftShadow", "ARTWORK", 1},
            {{}, "$parentHealAbsorbBarRightShadow", "ARTWORK", 1},
            {{1}, "$parentOverAbsorbGlow", "ARTWORK", 1},
            {{1}, "$parentOverHealAbsorbGlow", "ARTWORK", 1}
        }
    )

    initUnitFrame(
        TargetFrameToT,
        {
            {{}, "$parentTotalAbsorbBar", "ARTWORK"},
            {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
            {{}, "$parentMyHealPredictionBar", "ARTWORK", 1},
            {{}, "$parentOtherHealPredictionBar", "ARTWORK", 1},
            {{}, "$parentMyHealPredictionBar2", "ARTWORK", 1},
            {{}, "$parentOtherHealPredictionBar2", "ARTWORK", 1},
            {{}, "$parentHealAbsorbBar", "ARTWORK", 1},
            {{}, "$parentHealAbsorbBarLeftShadow", "ARTWORK", 1},
            {{}, "$parentHealAbsorbBarRightShadow", "ARTWORK", 1},
            {{1}, "$parentOverAbsorbGlow", "ARTWORK", 1},
            {{1}, "$parentOverHealAbsorbGlow", "ARTWORK", 1}
        }
    )

    if WOW_PROJECT_ID == WOW_PROJECT_BURNING_CRUSADE_CLASSIC then
        initUnitFrame(
            FocusFrame,
            {
                {{}, "$parentTotalAbsorbBar", "ARTWORK"},
                {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
                {{}, "$parentMyHealPredictionBar", "ARTWORK", 1},
                {{}, "$parentOtherHealPredictionBar", "ARTWORK", 1},
                {{}, "$parentMyHealPredictionBar2", "ARTWORK", 1},
                {{}, "$parentOtherHealPredictionBar2", "ARTWORK", 1},
                {{}, "$parentHealAbsorbBar", "ARTWORK", 1},
                {{}, "$parentHealAbsorbBarLeftShadow", "ARTWORK", 1},
                {{}, "$parentHealAbsorbBarRightShadow", "ARTWORK", 1},
                {{1}, "$parentOverAbsorbGlow", "ARTWORK", 1},
                {{1}, "$parentOverHealAbsorbGlow", "ARTWORK", 1}
            }
        )
    end

    for i = 1, MAX_PARTY_MEMBERS do
        initUnitFrame(
            PartyMemberFrame[i],
            {
                {{}, "$parentTotalAbsorbBar", "ARTWORK"},
                {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
                {{1, 1}, "$parentMyHealPredictionBar", "OVERLAY"},
                {{1, 1}, "$parentOtherHealPredictionBar", "BACKGROUND"},
                {{1, 1}, "$parentMyHealPredictionBar2", "BACKGROUND"},
                {{1, 1}, "$parentOtherHealPredictionBar2", "BACKGROUND"},
                {{1, 1}, "$parentHealAbsorbBar", "BACKGROUND"},
                {{1, 1}, "$parentHealAbsorbBarLeftShadow", "BACKGROUND"},
                {{1, 1}, "$parentHealAbsorbBarRightShadow", "BACKGROUND"},
                {{1, 1}, "$parentOverAbsorbGlow", "ARTWORK"},
                {{1, 1}, "$parentOverHealAbsorbGlow", "ARTWORK"}
            }
        )

        initUnitFrame(
            PartyMemberFramePetFrame[i],
            {
                {{}, "$parentTotalAbsorbBar", "ARTWORK"},
                {{}, "$parentTotalAbsorbBarOverlay", "ARTWORK", 1},
                {{1, 1}, "$parentMyHealPredictionBar", "BACKGROUND"},
                {{1, 1}, "$parentOtherHealPredictionBar", "BACKGROUND"},
                {{1, 1}, "$parentMyHealPredictionBar2", "BACKGROUND"},
                {{1, 1}, "$parentOtherHealPredictionBar2", "BACKGROUND"},
                {{1, 1}, "$parentHealAbsorbBar", "BACKGROUND"},
                {{1, 1}, "$parentHealAbsorbBarLeftShadow", "BACKGROUND"},
                {{1, 1}, "$parentHealAbsorbBarRightShadow", "BACKGROUND"},
                {{1, 1}, "$parentOverAbsorbGlow", "ARTWORK"},
                {{1, 1}, "$parentOverHealAbsorbGlow", "ARTWORK"}
            }
        )
    end
end

local function ClassicHealPredictionFrame_Refresh()
    if not loadedSettings or not loadedFrame then
        return
    end

    for i, checkBox in ipairs(checkBoxes) do
        if i == 1 then
            checkBox:SetChecked(ClassicHealPredictionSettings.otherFilter >= 0)
        else
            checkBox:SetChecked(bit.band(toggleValue(ClassicHealPredictionSettings.otherFilter, true), checkBox.flag) == checkBox.flag)
            checkBox:SetEnabled(ClassicHealPredictionSettings.otherFilter >= 0)

            if ClassicHealPredictionSettings.otherFilter >= 0 then
                checkBox.Text:SetTextColor(1.0, 1.0, 1.0)
            else
                checkBox.Text:SetTextColor(0.5, 0.5, 0.5)
            end
        end
    end

    sliderCheckBox:SetChecked(ClassicHealPredictionSettings.otherDelta >= 0)
    sliderCheckBox:SetEnabled(ClassicHealPredictionSettings.otherFilter >= 0)

    if ClassicHealPredictionSettings.otherFilter >= 0 then
        sliderCheckBox.Text:SetTextColor(1.0, 1.0, 1.0)
    else
        sliderCheckBox.Text:SetTextColor(0.5, 0.5, 0.5)
    end

    slider:SetValue(toggleValue(ClassicHealPredictionSettings.otherDelta, true))
    slider:SetEnabled(ClassicHealPredictionSettings.otherFilter >= 0 and ClassicHealPredictionSettings.otherDelta >= 0)

    if ClassicHealPredictionSettings.otherFilter >= 0 and ClassicHealPredictionSettings.otherDelta >= 0 then
        slider.Text:SetTextColor(1.0, 1.0, 1.0)
        slider.Low:SetTextColor(1.0, 1.0, 1.0)
        slider.High:SetTextColor(1.0, 1.0, 1.0)
    else
        slider.Text:SetTextColor(0.5, 0.5, 0.5)
        slider.Low:SetTextColor(0.5, 0.5, 0.5)
        slider.High:SetTextColor(0.5, 0.5, 0.5)
    end

    sliderCheckBox2:SetChecked(ClassicHealPredictionSettings.overhealThreshold >= 0)

    slider2:SetValue(toggleValue(ClassicHealPredictionSettings.overhealThreshold, true) * 100)
    slider2:SetEnabled(ClassicHealPredictionSettings.overhealThreshold >= 0)

    if ClassicHealPredictionSettings.overhealThreshold >= 0 then
        slider2.Text:SetTextColor(1.0, 1.0, 1.0)
        slider2.Low:SetTextColor(1.0, 1.0, 1.0)
        slider2.High:SetTextColor(1.0, 1.0, 1.0)
    else
        slider2.Text:SetTextColor(0.5, 0.5, 0.5)
        slider2.Low:SetTextColor(0.5, 0.5, 0.5)
        slider2.High:SetTextColor(0.5, 0.5, 0.5)
    end

    sliderCheckBox3:SetChecked(ClassicHealPredictionSettings.raidFramesMaxOverflow >= 0)

    slider3:SetValue(toggleValue(ClassicHealPredictionSettings.raidFramesMaxOverflow, true) * 100)
    slider3:SetEnabled(ClassicHealPredictionSettings.raidFramesMaxOverflow >= 0)

    if ClassicHealPredictionSettings.raidFramesMaxOverflow >= 0 then
        slider3.Text:SetTextColor(1.0, 1.0, 1.0)
        slider3.Low:SetTextColor(1.0, 1.0, 1.0)
        slider3.High:SetTextColor(1.0, 1.0, 1.0)
    else
        slider3.Text:SetTextColor(0.5, 0.5, 0.5)
        slider3.Low:SetTextColor(0.5, 0.5, 0.5)
        slider3.High:SetTextColor(0.5, 0.5, 0.5)
    end

    sliderCheckBox4:SetChecked(ClassicHealPredictionSettings.unitFramesMaxOverflow >= 0)

    slider4:SetValue(toggleValue(ClassicHealPredictionSettings.unitFramesMaxOverflow, true) * 100)
    slider4:SetEnabled(ClassicHealPredictionSettings.unitFramesMaxOverflow >= 0)

    if ClassicHealPredictionSettings.unitFramesMaxOverflow >= 0 then
        slider4.Text:SetTextColor(1.0, 1.0, 1.0)
        slider4.Low:SetTextColor(1.0, 1.0, 1.0)
        slider4.High:SetTextColor(1.0, 1.0, 1.0)
    else
        slider4.Text:SetTextColor(0.5, 0.5, 0.5)
        slider4.Low:SetTextColor(0.5, 0.5, 0.5)
        slider4.High:SetTextColor(0.5, 0.5, 0.5)
    end

    checkBox3:SetChecked(ClassicHealPredictionSettings.overlaying)

    checkBox2:SetChecked(ClassicHealPredictionSettings.showManaCostPrediction)

    for _, colorSwatch in ipairs(colorSwatches) do
        local r, g, b, a = unpack(ClassicHealPredictionSettings.colors[colorSwatch.index])
        colorSwatch:GetNormalTexture():SetVertexColor(r, g, b, a)
    end
end

function ClassicHealPredictionFrame_OnEvent(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        if not _G.ClassicHealPredictionSettings then
            _G.ClassicHealPredictionSettings = {}
        end

        deepmerge(_G.ClassicHealPredictionSettings, ClassicHealPredictionDefaultSettings)

        _G.ClassicHealPredictionSettings["version"] = ADDON_VERSION

        ClassicHealPredictionSettings = {}

        for k, v in pairs(_G.ClassicHealPredictionSettings) do
            ClassicHealPredictionSettings[k] = deepcopy(v)
        end

        self:RegisterEvent("PLAYER_ENTERING_WORLD")

        loadedSettings = true

        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_ENTERING_WORLD" then
        updateAllFrames()

        self:UnregisterEvent("PLAYER_ENTERING_WORLD")
    end
end


function ClassicHealPredictionFrame_Default()
    wipe(ClassicHealPredictionSettings)
    wipe(_G.ClassicHealPredictionSettings)

    for k, v in pairs(ClassicHealPredictionDefaultSettings) do
        ClassicHealPredictionSettings[k] = deepcopy(v)
        _G.ClassicHealPredictionSettings[k] = deepcopy(v)
    end

    ClassicHealPredictionSettings["version"] = ADDON_VERSION
    _G.ClassicHealPredictionSettings["version"] = ADDON_VERSION

    updateAllFrames()
end

_G.ClassicHealPredictionFrame_Default = ClassicHealPredictionFrame_Default

function ClassicHealPredictionFrame_Okay()
    wipe(_G.ClassicHealPredictionSettings)

    for k, v in pairs(ClassicHealPredictionSettings) do
        _G.ClassicHealPredictionSettings[k] = deepcopy(v)
    end

    updateAllFrames()
end

_G.ClassicHealPredictionFrame_Okay = ClassicHealPredictionFrame_Okay

function ClassicHealPredictionFrame_Cancel()
    wipe(ClassicHealPredictionSettings)

    for k, v in pairs(_G.ClassicHealPredictionSettings) do
        ClassicHealPredictionSettings[k] = deepcopy(v)
    end

    updateAllFrames()
end

_G.ClassicHealPredictionFrame_Cancel = ClassicHealPredictionFrame_Cancel

function ClassicHealPredictionFrame_OnLoad(self)
    self:RegisterEvent("ADDON_LOADED")

    local frame = CreateFrame("Frame")
    frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
    frame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
    frame:RegisterEvent("GROUP_ROSTER_UPDATE")

    frame:SetScript(
        "OnEvent",
        function(_, ...)
            ClassicHealPrediction_OnEvent(...)
        end
    )

    frame:SetScript(
        "OnUpdate",
        function(_, ...)
            ClassicHealPrediction_OnUpdate(...)
        end
    )

    local title = self:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 15, -15)
    title:SetText(ADDON_NAME)

    local version = self:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    version:SetPoint("BOTTOMLEFT", title, "BOTTOMRIGHT", 5, 0)
    version:SetTextColor(0.5, 0.5, 0.5)
    version:SetText(ADDON_VERSION and "v" .. ADDON_VERSION)

    checkBoxes = {}

    local sliderCheckBoxName = "ClassicHealPredictionSliderCheckbox"
    sliderCheckBox = CreateFrame("CheckButton", sliderCheckBoxName, self, "OptionsSmallCheckButtonTemplate")

    local sliderName = "ClassicHealPredictionSlider"
    slider = CreateFrame("Slider", sliderName, self, "ClassicHealPredictionOptionsSliderTemplate")

    for i, x in ipairs(
        {
            {"Show healing of others", HealComm.ALL_HEALS},
            {"Show direct healing", HealComm.DIRECT_HEALS},
            {"Show healing over time", HealComm.HOT_HEALS},
            {"Show channeled healing", HealComm.CHANNEL_HEALS},
            {"Show bomb healing", HealComm.BOMB_HEALS}
        }
    ) do
        local text, flag = unpack(x)
        local name = format("ClassicHealPredictionCheckButton%d", i)
        local template

        if i == 1 then
            template = "InterfaceOptionsCheckButtonTemplate"
        else
            template = "OptionsSmallCheckButtonTemplate"
        end

        local checkBox = CreateFrame("CheckButton", name, self, template)

        if i == 1 then
            checkBox:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
        else
            local anchor

            if i > 2 then
                anchor = "BOTTOMLEFT"
            else
                anchor = "BOTTOMRIGHT"
            end

            checkBox:SetPoint("TOPLEFT", checkBoxes[i - 1], anchor, 0, 0)
        end

        checkBox.Text = _G[name .. "Text"]
        checkBox.Text:SetText(text)
        checkBox.Text:SetTextColor(1, 1, 1)
        checkBox.flag = flag

        checkBox:SetScript(
            "OnClick",
            function(self)
                if self == checkBoxes[1] then
                    for j = 2, #checkBoxes do
                        checkBoxes[j]:SetEnabled(self:GetChecked())

                        if self:GetChecked() then
                            checkBoxes[j].Text:SetTextColor(1.0, 1.0, 1.0)
                        else
                            checkBoxes[j].Text:SetTextColor(0.5, 0.5, 0.5)
                        end
                    end

                    sliderCheckBox:SetEnabled(self:GetChecked())

                    if self:GetChecked() then
                        sliderCheckBox.Text:SetTextColor(1.0, 1.0, 1.0)
                    else
                        sliderCheckBox.Text:SetTextColor(0.5, 0.5, 0.5)
                    end

                    slider:SetEnabled(self:GetChecked() and sliderCheckBox:GetChecked())

                    if self:GetChecked() and sliderCheckBox:GetChecked() then
                        slider.Text:SetTextColor(1.0, 1.0, 1.0)
                        slider.Low:SetTextColor(1.0, 1.0, 1.0)
                        slider.High:SetTextColor(1.0, 1.0, 1.0)
                    else
                        slider.Text:SetTextColor(0.5, 0.5, 0.5)
                        slider.Low:SetTextColor(0.5, 0.5, 0.5)
                        slider.High:SetTextColor(0.5, 0.5, 0.5)
                    end

                    ClassicHealPredictionSettings.otherFilter = toggleValue(ClassicHealPredictionSettings.otherFilter, self:GetChecked())
                else
                    if self:GetChecked() then
                        ClassicHealPredictionSettings.otherFilter = bit.bor(toggleValue(ClassicHealPredictionSettings.otherFilter, true), self.flag)
                    else
                        ClassicHealPredictionSettings.otherFilter = bit.band(toggleValue(ClassicHealPredictionSettings.otherFilter, true), bit.bnot(self.flag))
                    end

                    ClassicHealPredictionSettings.otherFilter = toggleValue(ClassicHealPredictionSettings.otherFilter, checkBoxes[1]:GetChecked())
                end

                updateAllFrames()
            end
        )

        tinsert(checkBoxes, checkBox)
    end

    sliderCheckBox:SetPoint("TOPLEFT", checkBoxes[#checkBoxes], "BOTTOMLEFT", 0, 0)
    sliderCheckBox.Text = _G[sliderCheckBoxName .. "Text"]
    sliderCheckBox.Text:SetText("Set threshold for imminent healing to ... seconds")
    sliderCheckBox.Text:SetTextColor(1, 1, 1)

    slider:SetPoint("TOPLEFT", sliderCheckBox, "BOTTOMRIGHT", 0, -15)
    slider:SetWidth(300)
    slider:SetMinMaxValues(0.0, 30.0)
    slider:SetValueStep(0.1)
    slider:SetObeyStepOnDrag(true)
    slider.Text = _G[sliderName .. "Text"]
    slider.Low = _G[sliderName .. "Low"]
    slider.High = _G[sliderName .. "High"]
    slider.Text:SetText(format("%.1f", slider:GetValue()))
    slider.Low:SetText(format("%.1f", select(1, slider:GetMinMaxValues())))
    slider.High:SetText(format("%.1f", select(2, slider:GetMinMaxValues())))

    slider:SetScript(
        "OnValueChanged",
        function(self, event)
            self.Text:SetText(format("%.1f", event))
            ClassicHealPredictionSettings.otherDelta = toggleValue(event, ClassicHealPredictionSettings.otherDelta >= 0)

            updateAllFrames()
        end
    )

    sliderCheckBox:SetScript(
        "OnClick",
        function(self)
            if self:GetChecked() then
                slider.Text:SetTextColor(1.0, 1.0, 1.0)
                slider.Low:SetTextColor(1.0, 1.0, 1.0)
                slider.High:SetTextColor(1.0, 1.0, 1.0)
            else
                slider.Text:SetTextColor(0.5, 0.5, 0.5)
                slider.Low:SetTextColor(0.5, 0.5, 0.5)
                slider.High:SetTextColor(0.5, 0.5, 0.5)
            end

            slider:SetEnabled(self:GetChecked())
            ClassicHealPredictionSettings.otherDelta = toggleValue(ClassicHealPredictionSettings.otherDelta, self:GetChecked())

            updateAllFrames()
        end
    )

    local sliderCheckBoxName2 = "ClassicHealPredictionSliderCheckbox2"
    sliderCheckBox2 = CreateFrame("CheckButton", sliderCheckBoxName2, self, "InterfaceOptionsCheckButtonTemplate")

    local sliderName2 = "ClassicHealPredictionSlider2"
    slider2 = CreateFrame("Slider", sliderName2, self, "ClassicHealPredictionOptionsSliderTemplate")

    sliderCheckBox2:SetPoint("TOPLEFT", checkBoxes[1], "BOTTOMLEFT", 0, -180)
    sliderCheckBox2.Text = _G[sliderCheckBoxName2 .. "Text"]
    sliderCheckBox2.Text:SetText("Use different colors if overhealing exceeds ... percent of max health")
    sliderCheckBox2.Text:SetTextColor(1, 1, 1)

    slider2:SetPoint("TOPLEFT", sliderCheckBox2, "BOTTOMRIGHT", 0, -15)
    slider2:SetWidth(300)
    slider2:SetMinMaxValues(0, 100)
    slider2:SetValueStep(1)
    slider2:SetObeyStepOnDrag(true)
    slider2.Text = _G[sliderName2 .. "Text"]
    slider2.Low = _G[sliderName2 .. "Low"]
    slider2.High = _G[sliderName2 .. "High"]
    slider2.Text:SetText(format("%d", slider2:GetValue()))
    slider2.Low:SetText(format("%d", select(1, slider2:GetMinMaxValues())))
    slider2.High:SetText(format("%d", select(2, slider2:GetMinMaxValues())))

    slider2:SetScript(
        "OnValueChanged",
        function(self, event)
            self.Text:SetText(format("%d", event))
            ClassicHealPredictionSettings.overhealThreshold = toggleValue(event / 100, ClassicHealPredictionSettings.overhealThreshold >= 0)

            updateAllFrames()
        end
    )

    sliderCheckBox2:SetScript(
        "OnClick",
        function(self)
            if self:GetChecked() then
                slider2.Text:SetTextColor(1.0, 1.0, 1.0)
                slider2.Low:SetTextColor(1.0, 1.0, 1.0)
                slider2.High:SetTextColor(1.0, 1.0, 1.0)
            else
                slider2.Text:SetTextColor(0.5, 0.5, 0.5)
                slider2.Low:SetTextColor(0.5, 0.5, 0.5)
                slider2.High:SetTextColor(0.5, 0.5, 0.5)
            end

            slider2:SetEnabled(self:GetChecked())
            ClassicHealPredictionSettings.overhealThreshold = toggleValue(ClassicHealPredictionSettings.overhealThreshold, self:GetChecked())

            updateAllFrames()
        end
    )

    local sliderCheckBoxName3 = "ClassicHealPredictionSliderCheckbox3"
    sliderCheckBox3 = CreateFrame("CheckButton", sliderCheckBoxName3, self, "InterfaceOptionsCheckButtonTemplate")

    local sliderName3 = "ClassicHealPredictionSlider3"
    slider3 = CreateFrame("Slider", sliderName3, self, "ClassicHealPredictionOptionsSliderTemplate")

    sliderCheckBox3:SetPoint("TOPLEFT", sliderCheckBox2, "BOTTOMLEFT", 0, -50)
    sliderCheckBox3.Text = _G[sliderCheckBoxName3 .. "Text"]
    sliderCheckBox3.Text:SetText("Set max overflow in raid frames to ... percent of max health")
    sliderCheckBox3.Text:SetTextColor(1, 1, 1)

    slider3:SetPoint("TOPLEFT", sliderCheckBox3, "BOTTOMRIGHT", 0, -15)
    slider3:SetWidth(300)
    slider3:SetMinMaxValues(0, 100)
    slider3:SetValueStep(1)
    slider3:SetObeyStepOnDrag(true)
    slider3.Text = _G[sliderName3 .. "Text"]
    slider3.Low = _G[sliderName3 .. "Low"]
    slider3.High = _G[sliderName3 .. "High"]
    slider3.Text:SetText(format("%d", slider3:GetValue()))
    slider3.Low:SetText(format("%d", select(1, slider3:GetMinMaxValues())))
    slider3.High:SetText(format("%d", select(2, slider3:GetMinMaxValues())))

    slider3:SetScript(
        "OnValueChanged",
        function(self, event)
            self.Text:SetText(format("%d", event))
            ClassicHealPredictionSettings.raidFramesMaxOverflow = toggleValue(event / 100, ClassicHealPredictionSettings.raidFramesMaxOverflow >= 0)

            updateAllFrames()
        end
    )

    sliderCheckBox3:SetScript(
        "OnClick",
        function(self)
            if self:GetChecked() then
                slider3.Text:SetTextColor(1.0, 1.0, 1.0)
                slider3.Low:SetTextColor(1.0, 1.0, 1.0)
                slider3.High:SetTextColor(1.0, 1.0, 1.0)
            else
                slider3.Text:SetTextColor(0.5, 0.5, 0.5)
                slider3.Low:SetTextColor(0.5, 0.5, 0.5)
                slider3.High:SetTextColor(0.5, 0.5, 0.5)
            end

            slider3:SetEnabled(self:GetChecked())
            ClassicHealPredictionSettings.raidFramesMaxOverflow = toggleValue(ClassicHealPredictionSettings.raidFramesMaxOverflow, self:GetChecked())

            updateAllFrames()
        end
    )

    local sliderCheckBoxName4 = "ClassicHealPredictionSliderCheckbox4"
    sliderCheckBox4 = CreateFrame("CheckButton", sliderCheckBoxName4, self, "InterfaceOptionsCheckButtonTemplate")

    local sliderName4 = "ClassicHealPredictionSlider4"
    slider4 = CreateFrame("Slider", sliderName4, self, "ClassicHealPredictionOptionsSliderTemplate")

    sliderCheckBox4:SetPoint("TOPLEFT", sliderCheckBox3, "BOTTOMLEFT", 0, -50)
    sliderCheckBox4.Text = _G[sliderCheckBoxName4 .. "Text"]
    sliderCheckBox4.Text:SetText("Set max overflow in unit frames to ... percent of max health")
    sliderCheckBox4.Text:SetTextColor(1, 1, 1)

    slider4:SetPoint("TOPLEFT", sliderCheckBox4, "BOTTOMRIGHT", 0, -15)
    slider4:SetWidth(300)
    slider4:SetMinMaxValues(0, 100)
    slider4:SetValueStep(1)
    slider4:SetObeyStepOnDrag(true)
    slider4.Text = _G[sliderName4 .. "Text"]
    slider4.Low = _G[sliderName4 .. "Low"]
    slider4.High = _G[sliderName4 .. "High"]
    slider4.Text:SetText(format("%d", slider4:GetValue()))
    slider4.Low:SetText(format("%d", select(1, slider4:GetMinMaxValues())))
    slider4.High:SetText(format("%d", select(2, slider4:GetMinMaxValues())))

    slider4:SetScript(
        "OnValueChanged",
        function(self, event)
            self.Text:SetText(format("%d", event))
            ClassicHealPredictionSettings.unitFramesMaxOverflow = toggleValue(event / 100, ClassicHealPredictionSettings.unitFramesMaxOverflow >= 0)

            updateAllFrames()
        end
    )

    sliderCheckBox4:SetScript(
        "OnClick",
        function(self)
            if self:GetChecked() then
                slider4.Text:SetTextColor(1.0, 1.0, 1.0)
                slider4.Low:SetTextColor(1.0, 1.0, 1.0)
                slider4.High:SetTextColor(1.0, 1.0, 1.0)
            else
                slider4.Text:SetTextColor(0.5, 0.5, 0.5)
                slider4.Low:SetTextColor(0.5, 0.5, 0.5)
                slider4.High:SetTextColor(0.5, 0.5, 0.5)
            end

            slider4:SetEnabled(self:GetChecked())
            ClassicHealPredictionSettings.unitFramesMaxOverflow = toggleValue(ClassicHealPredictionSettings.unitFramesMaxOverflow, self:GetChecked())

            updateAllFrames()
        end
    )

    local checkBoxName3 = format("ClassicHealPredictionCheckbox%d", #checkBoxes + 2)
    checkBox3 = CreateFrame("CheckButton", checkBoxName3, self, "InterfaceOptionsCheckButtonTemplate")
    checkBox3:SetPoint("TOPLEFT", sliderCheckBox4, "BOTTOMLEFT", 0, -50)
    checkBox3.Text = _G[checkBoxName3 .. "Text"]
    checkBox3.Text:SetText("Overlay the healing of others with my healing")
    checkBox3.Text:SetTextColor(1, 1, 1)

    checkBox3:SetScript(
        "OnClick",
        function(self)
            ClassicHealPredictionSettings.overlaying = self:GetChecked()

            updateAllFrames()
        end
    )

    local checkBoxName2 = format("ClassicHealPredictionCheckbox%d", #checkBoxes + 1)
    checkBox2 = CreateFrame("CheckButton", checkBoxName2, self, "InterfaceOptionsCheckButtonTemplate")
    checkBox2:SetPoint("TOPLEFT", checkBox3, "BOTTOMLEFT", 0, 0)
    checkBox2.Text = _G[checkBoxName2 .. "Text"]
    checkBox2.Text:SetText("Show my mana cost prediction in the player unit frame")
    checkBox2.Text:SetTextColor(1, 1, 1)

    checkBox2:SetScript(
        "OnClick",
        function(self)
            ClassicHealPredictionSettings.showManaCostPrediction = self:GetChecked()

            updateAllFrames()
        end
    )

    for k, x in ipairs(
        {
            {"Raid Frames: My healing", {1, 2, 3, 4}},
            {"Raid Frames: Other healing", {5, 6, 7, 8}},
            {"Unit Frames: My healing", {9, 10, 11, 12}},
            {"Unit Frames: Other healing", {13, 14, 15, 16}},
            {"Unit Frames: My mana cost", {17}}
        }
    ) do
        local text, slots = unpack(x)

        local j = 1

        colorSwatches[k] = {}

        for _, i in pairs(slots) do
            local name = format("ClassicHealPredictionColorSwatch%d", i)
            local colorSwatch = CreateFrame("Button", name, self, "ClassicHealPredictionColorSwatchTemplate")

            colorSwatch.index = i

            if k == 1 and j == 1 then
                colorSwatch:SetPoint("TOPRIGHT", -235, -50)
            elseif k ~= 1 and j == 1 then
                colorSwatch:SetPoint("TOPLEFT", colorSwatches[k - 1][1], "BOTTOMLEFT", 0, -8)
            else
                colorSwatch:SetPoint("LEFT", colorSwatches[k][j - 1], "RIGHT", 0, 0)
            end

            j = j + 1

            local r, g, b, a = unpack(ClassicHealPredictionSettings.colors[colorSwatch.index])
            colorSwatch:GetNormalTexture():SetVertexColor(r, g, b, a)

            local function callback(previousValues)
                local newR, newG, newB, newA

                if previousValues then
                    newR, newG, newB, newA = unpack(previousValues)
                else
                    newA, newR, newG, newB = 1.0 - OpacitySliderFrame:GetValue(), ColorPickerFrame:GetColorRGB()
                end

                colorSwatch:GetNormalTexture():SetVertexColor(newR, newG, newB, newA)
                ClassicHealPredictionSettings.colors[colorSwatch.index] = {gradient(newR, newG, newB, newA)}

                updateAllFrames()
            end

            colorSwatch:SetScript(
                "OnClick",
                function(self)
                    local r, g, b, a = unpack(ClassicHealPredictionSettings.colors[colorSwatch.index])
                    ColorPickerFrame.hasOpacity, ColorPickerFrame.opacity = true, 1.0 - a
                    ColorPickerFrame.previousValues = {r, g, b, a}
                    ColorPickerFrame.func, ColorPickerFrame.opacityFunc, ColorPickerFrame.cancelFunc = callback, callback, callback
                    ColorPickerFrame:SetColorRGB(r, g, b)
                    ColorPickerFrame:Hide()
                    ColorPickerFrame:Show()
                end
            )

            tinsert(colorSwatches[k], colorSwatch)
        end

        local textString = self:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        textString:SetPoint("LEFT", colorSwatches[k][#colorSwatches[k]], "RIGHT", 16 * (4 - #colorSwatches[k]) + 5, 0)
        textString:SetTextColor(1, 1, 1)
        textString:SetText(text)
    end

    local colorSwatches2 = colorSwatches
    colorSwatches = {}

    for _, t in ipairs(colorSwatches2) do
        for _, x in ipairs(t) do
            tappend(colorSwatches, x)
        end
    end

    self.name = ADDON_NAME

    if InterfaceOptions_AddCategory then
        self.default = ClassicHealPredictionFrame_Default
        self.refresh = ClassicHealPredictionFrame_Refresh
        self.okay = ClassicHealPredictionFrame_Okay
        self.cancel = ClassicHealPredictionFrame_Cancel

        InterfaceOptions_AddCategory(self)
    else
        self.OnCommit = ClassicHealPredictionFrame_Okay
        self.OnDefault = ClassicHealPredictionFrame_Default
        self.OnRefresh = ClassicHealPredictionFrame_Refresh

        local category = Settings.RegisterCanvasLayoutCategory(self, self.name)
        Settings.RegisterAddOnCategory(category)
    end

    loadedFrame = true
end



do
    local healComm = {}

    local Renew = GetSpellInfo(139)
    local GreaterHealHot = GetSpellInfo(22009)
    local Rejuvenation = GetSpellInfo(774)
    local Regrowth = GetSpellInfo(8936)
    local Tranquility = GetSpellInfo(740)

    tickIntervals = {
        [Renew] = 3,
        [GreaterHealHot] = 3,
        [Rejuvenation] = 3,
        [Regrowth] = 3,
        [Tranquility] = 2
    }

    function healComm:HealComm_HealStarted(event, casterGUID, spellID, type, endTime, ...)
        local predictEndTime = getOtherEndTime()

        if casterGUID == UnitGUID("player") or not predictEndTime or endTime <= predictEndTime then
            UpdateHealPrediction(...)
            return
        end

        if bit.band(type, HealComm_OVERTIME_HEALS) > 0 then
            local tickInterval = tickIntervals[GetSpellInfo(spellID)] or 1
            local delta = predictEndTime - GetTime()
            local duration = tickInterval - delta % tickInterval + 0.001

            if duration < tickInterval then
                local guids = {...}

                C_Timer.After(
                    duration,
                    function()
                        UpdateHealPrediction(unpack(guids))
                    end
                )
            end

            UpdateHealPrediction(...)
        else
            local duration = endTime - predictEndTime + 0.001
            local guids = {...}

            C_Timer.After(
                duration,
                function()
                    UpdateHealPrediction(unpack(guids))
                end
            )
        end
    end

    function healComm:HealComm_HealStopped(event, casterGUID, spellID, type, interrupted, ...)
        UpdateHealPrediction(...)
    end

    function healComm:HealComm_ModifierChanged(event, ...)
        UpdateHealPrediction(...)
    end

    HealComm.RegisterCallback(healComm, "HealComm_HealStarted")
    HealComm.RegisterCallback(healComm, "HealComm_HealStopped")
    HealComm.RegisterCallback(healComm, "HealComm_HealDelayed", "HealComm_HealStarted")
    HealComm.RegisterCallback(healComm, "HealComm_HealUpdated", "HealComm_HealStarted")
    HealComm.RegisterCallback(healComm, "HealComm_ModifierChanged")
    HealComm.RegisterCallback(healComm, "HealComm_GUIDDisappeared", "HealComm_ModifierChanged")
end






