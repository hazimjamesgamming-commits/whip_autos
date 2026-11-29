-- ============================================
-- whip_autos — manual or automatic: which gearbox a car has
-- ============================================
-- Every car has one of the two from the factory (Config.ManualGearbox): its model's (ByModel), else a manual when its
-- own handling says so (GTA's CF_GEARBOX_MANUAL flag, client side), else its kind's (ByClass), else Default. A car
-- swapped at Whiplash carries what it was given as VehicleData (TUNING_GEARBOX_KEY, written by server/tuning.lua with
-- the payment), which wins. A shared script, so both sides read the same rules from the same Config.
--
-- The server never needs a car's factory gearbox: a swap is priced the same either way, and putting the stock one back
-- only takes the swap off (server/tuning.lua). The client works it out to drive the car (client/power/manual.lua) and
-- to label the shop's list (client/catalogue.lua).

GearboxType = {}

local VALID = { manual = true, auto = true }

--- GTA's CCarHandlingData advanced flag for a manual gearbox (game build 3095 and up).
local CF_GEARBOX_MANUAL = 1024

--- Config.ManualGearbox, or an empty table when it is missing (config.lua's row left off the page reads as nil).
local function cfg()
    return type(Config.ManualGearbox) == 'table' and Config.ManualGearbox or {}
end

--- Config.ManualGearbox.ByModel by model hash. Built again when an admin changes the list in /whip.
local byModel = {}

local function buildModels()
    byModel = {}
    local list = cfg().ByModel
    for name, kind in pairs(type(list) == 'table' and list or {}) do
        if type(name) == 'string' and VALID[kind] then byModel[GetHashKey(name:lower())] = kind end
    end
end
buildModels()
Whip.onConfigChanged('ManualGearbox', buildModels)

--- Are the gearboxes on? Off: every car is an automatic and Whiplash sells no swap.
---@return boolean
function GearboxType.enabled()
    return cfg().Enabled ~= false
end

--- The gearbox a kind of vehicle has (a PowerClasses key, shared/power.lua), else Default.
---@param classKey string|nil
---@return 'manual'|'auto'
function GearboxType.byKind(classKey)
    local c = cfg()
    local byClass = type(c.ByClass) == 'table' and c.ByClass or {}
    if classKey and VALID[byClass[classKey]] then return byClass[classKey] end
    return VALID[c.Default] and c.Default or 'auto'
end

--- The gearbox a model has by name in ByModel, or nil when it is not listed.
---@param model number  its hash
---@return 'manual'|'auto'|nil
function GearboxType.byModel(model)
    return byModel[model]
end

if not IsDuplicityVersion() then
    --- [model hash] = whether its handling has GTA's manual flag: read once per model (it is the model's data).
    local flagged = {}

    --- [entity] = 'manual' | 'auto': a Director copy's look (client/look.lua). The copy is this game's own and carries no
    --- VehicleData, so its look's gearbox is kept here.
    local copies = {}

    local function gameSaysManual(veh, model)
        local known = flagged[model]
        if known ~= nil then return known end
        -- A bike has no CCarHandlingData, and a build before 3095 no advanced flags: either reads as no flag.
        local ok, flags = pcall(GetVehicleHandlingInt, veh, 'CCarHandlingData', 'strAdvancedFlags')
        flags = ok and math.tointeger(flags) or nil
        local manual = flags ~= nil and (flags & CF_GEARBOX_MANUAL) ~= 0
        flagged[model] = manual
        return manual
    end

    --- The gearbox this car has from the factory.
    ---@param veh number
    ---@return 'manual'|'auto'
    function GearboxType.factoryOf(veh)
        local model = GetEntityModel(veh)
        local listed = byModel[model]
        if listed then return listed end
        if cfg().GameFlag ~= false and gameSaysManual(veh, model) then return 'manual' end
        local class = PowerClasses[GetVehicleClass(veh)]
        return GearboxType.byKind(class and class.key)
    end

    --- The gearbox this car has now: a swap at Whiplash (its VehicleData), a Director copy's look, else the factory one.
    --- Every car is an automatic while the gearboxes are off.
    ---@param veh number
    ---@return 'manual'|'auto'
    function GearboxType.of(veh)
        if not GearboxType.enabled() then return 'auto' end
        local copy = copies[veh]
        if copy then
            if DoesEntityExist(veh) then return copy end
            copies[veh] = nil   -- the handle of a copy that has gone
        end
        -- A refusal (whip_core not ready) reads as no swap: the factory gearbox until it answers.
        local data = TuningCleanGearbox(Whip.core:GetVehicleData({ entity = veh }, TUNING_GEARBOX_KEY))
        if data then return data.type end
        return GearboxType.factoryOf(veh)
    end

    --- Does this car have a gearbox to choose: a kind power works on (PowerClasses), with more than one gear? An electric
    --- motor has one; an engine swap brings its donor's count (nInitialDriveGears is one of the fields it moves).
    ---@param veh number|nil
    ---@return boolean
    function GearboxType.canSwap(veh)
        if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
        if not PowerClasses[GetVehicleClass(veh)] then return false end
        local ok, gears = pcall(GetVehicleHandlingInt, veh, 'CHandlingData', 'nInitialDriveGears')
        return ok and (tonumber(gears) or 0) >= 2
    end

    --- A Director copy wears its look's gearbox (nil: the factory one again).
    ---@param veh number
    ---@param kind 'manual'|'auto'|nil
    function GearboxType.wearCopy(veh, kind)
        copies[veh] = VALID[kind] and kind or nil
    end
end
