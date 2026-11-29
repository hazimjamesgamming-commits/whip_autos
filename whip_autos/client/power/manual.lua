-- ============================================
-- whip_autos power — the manual gearbox (client)
-- ============================================
-- A car with a manual gearbox (shared/gearbox_type.lua: its stock one, or what Whiplash fitted) changes gear only when
-- its driver does: Shift Up and Shift Down (Up and Down arrow; LB + D-pad up and down on a controller), through
-- R, N, 1st and up. R is GTA's reverse gear, put in only when stopped, and it backs up on the brake key as GTA does;
-- out of R the brake no longer backs the car up from a stop (ReverseGear; off, reverse is GTA's own from any gear).
--   * GTA is given one gear (SetVehicleHighGear 1) and that gear the ratio of the gear the driver is in
--     (SetVehicleGearRatio), as the gearbox computer drives an automatic (gearbox.lua): overruling GTA's own box does
--     not work, it puts a gear back within 50 ms. Both answers are read back as the car is taken: a game whose gear
--     natives take nothing drives every car as an automatic, said in F8.
--   * A change cuts torque with the old gear in, puts the new one in part way, then gives the torque back, over the
--     car's own change time (its clutch time: shift_time.lua sets it per kind and per transmission upgrade) ×
--     ShiftTimeScale, half that with the clutch already down. turbo.lua purges boost through it (GearboxShift).
--   * The driver's hand goes to the lever over the same time (the right hand, or the left in a right-hand-drive car).
--   * Neutral, and the clutch while it is held, take the drive away (a torque ask of 0); letting the clutch up bites
--     over CLUTCH_BITE_MS. Neutral carries the top gear's ratio, so a coasting car's revs sit low.
--   * A change down that would land the revs past the limiter does not happen (OverRevProtection), nor any change
--     without the clutch held (ClutchRequired): a sound says so, and a line the first time.
--   * The rev dial is told the gear (SetVehicleDialGear), N in neutral on a whip_core that knows it.
--   * Each change at speed is checked: the revs move with the ratio. When they do not (twice running), the car drives
--     as an automatic, said in F8 and once to the player.
-- Driver only, in the vehicles power works on (PowerClasses), never while Whiplash has the car. Twenty times a second
-- while cruising; every frame while a change, the clutch's bite or the hand on the lever is under way. A press acts
-- on its own frame: the torque cut and the hand do not wait for the next look.

ManualGearbox = {}

--- The torque while a change is under way, before its new gear is in, and how far through the change that is.
--- The gearbox computer's figures (gearbox.lua).
local SHIFT_DIP, SWITCH_AT = 0.05, 0.4

--- A change takes CLUTCH_SECONDS ÷ the car's fClutchChangeRateScaleUp/DownShift (gearbox.lua's), × ShiftTimeScale,
--- held to SHIFT_MIN..SHIFT_MAX seconds. With the clutch already down there is no lift and no bite: CLUTCHED_SHARE of it.
local CLUTCH_SECONDS = 0.9
local SHIFT_MIN, SHIFT_MAX = 0.12, 2.5
local CLUTCHED_SHARE = 0.5

--- Letting the clutch up: the drive comes back over this long.
local CLUTCH_BITE_MS = 250

--- How often the one-gear setup is looked at (a tuning change can rebuild GTA's gearbox under it), and at every look for
--- GUARD_FAST_MS after the car is taken: whip_core writes the driver's handling layers as they take the wheel, and
--- each write rebuilds the gearbox.
local GUARD_MS, GUARD_FAST_MS = 500, 2500

--- Pinned again more than UNPIN_MAX times inside UNPIN_WINDOW_MS: this game does not hold the one gear.
local UNPIN_MAX, UNPIN_WINDOW_MS = 12, 10000

--- How often the driven car is asked whether it is a manual (a swap bought, a setting changed), and the look while
--- cruising: often enough that a change's new gear goes in on time (a press itself acts at once: applyNow).
local IDLE_MS, CRUISE_MS = 500, 50

--- A change is checked this long after its gear goes in: the revs should have moved with the ratio. Slower than
--- VERIFY_SPEED (m/s) the revs say little (the clutch slips).
local VERIFY_MS, VERIFY_SLACK, VERIFY_SPEED = 300, 0.06, 3.0
local MISSES_MAX = 2

--- GTA's revs: 0.2 at idle, 1.0 at the limiter.
local IDLE_RPM, LIMIT_RPM = 0.2, 1.0

--- Slower than this (m/s) the car is stopped.
local STOP_SPEED = 1.5

--- GTA's clutch at least this far in: the revs are the gear's, not a change's.
local CLUTCH_IN = 0.95

--- Going backwards along the car faster than this (m/s) is reversing.
local BACKWARDS = 0.5

--- With a reverse gear (ReverseGear), GTA's way to back up is held off unless the lever is in R: GTA reverses on the
--- brake from a stop, so out of R the brake is held off while the car goes forward slower than BRAKE_FREE m/s; in R the
--- throttle is, until the car backs up faster than THROTTLE_FREE m/s (then it brakes, as in GTA). Held by whip_core's
--- BlockControls, which holds controls every frame for every resource.
local BRAKE_FREE, THROTTLE_FREE = 0.5, 2.0

--- The revs a metre a second makes in each gear, learnt between LEARN_LOW and LEARN_HIGH revs and followed over
--- LEARN_SMOOTH seconds: where a change down would land them (landing).
local LEARN_SMOOTH, LEARN_LOW, LEARN_HIGH = 0.5, 0.25, 0.97

--- The hand stays on the lever this long after a change.
local LEVER_TAIL_MS = 180

local M = {}   -- Config.ManualGearbox's driving settings, read within the page's limits (shared/settings.lua)

local function readConfig()
    local c = type(Config.ManualGearbox) == 'table' and Config.ManualGearbox or {}
    local a = type(c.Animation) == 'table' and c.Animation or {}
    local scale = tonumber(c.ShiftTimeScale)
    M.startInNeutral   = c.StartInNeutral ~= false
    M.reverseGear      = c.ReverseGear ~= false
    M.clutchRequired   = c.ClutchRequired == true
    M.overRev          = c.OverRevProtection ~= false
    M.shiftScale       = (scale and scale == scale) and math.max(0.25, math.min(3.0, scale)) or 1.0
    M.sounds           = c.Sounds ~= false
    M.lever            = a.Enabled ~= false
    M.leverFirstPerson = a.FirstPerson ~= false
    M.lhd = { dict = type(a.Dict) == 'string' and a.Dict or nil, clip = type(a.Clip) == 'string' and a.Clip or nil }
    M.rhd = { dict = type(a.DictRHD) == 'string' and a.DictRHD or nil, clip = type(a.ClipRHD) == 'string' and a.ClipRHD or nil }
    M.noLever = {}
    for _, k in ipairs(type(a.NoLever) == 'table' and a.NoLever or {}) do
        if type(k) == 'string' then M.noLever[k] = true end
    end
end
readConfig()

--- The keyboard's keys: config.lua's, for each player's first join (RegisterKeyMapping, at the bottom).
local KEYS = type(Config.ManualGearbox) == 'table' and type(Config.ManualGearbox.Keys) == 'table' and Config.ManualGearbox.Keys or {}
local KEY_UP     = type(KEYS.Up) == 'string' and KEYS.Up or 'UP'
local KEY_DOWN   = type(KEYS.Down) == 'string' and KEYS.Down or 'DOWN'
local KEY_CLUTCH = type(KEYS.Clutch) == 'string' and KEYS.Clutch or 'LCONTROL'

-- The debug readout: what it does, in F8. /whiplashgearbox (client/dev.lua) turns it on.

local debugOn = false
local function say(fmt, ...)
    if debugOn then print(('[whip_autos manual] ' .. fmt):format(...)) end
end

-- ============================================
-- The game
-- ============================================

--- Whether the game has the gear natives (FiveM's own). Missing on a build: every car drives as an automatic, said once.
local gearsOk = type(GetVehicleCurrentGear) == 'function' and type(GetVehicleNextGear) == 'function'
    and type(SetVehicleNextGear) == 'function' and type(SetVehicleCurrentGear) == 'function'
    and type(GetVehicleHighGear) == 'function' and type(SetVehicleHighGear) == 'function'
    and type(GetVehicleGearRatio) == 'function' and type(SetVehicleGearRatio) == 'function'
if not gearsOk then
    print('[whip_autos] the manual gearbox is off: this game has no gear natives, so every car drives as an automatic')
end

--- False once a take reads back that the gear natives take nothing: for the rest of this session too.
local nativesWork = gearsOk

--- Which GTA V this is, for what F8 says: asked of whip_core once it answers.
local platform = nil
local function onWhat()
    if platform == nil then
        local p = Whip.core:GetPlatform()
        if p == 'legacy' or p == 'enhanced' then platform = p end
    end
    return platform == 'enhanced' and 'GTA V Enhanced' or 'GTA V Legacy'
end

--- Is GTA's clutch out (a change of its own still biting)? False when the game cannot say.
local clutchNative = type(GetVehicleClutch) == 'function'
local function gtaClutchOut(veh)
    if not clutchNative then return false end
    local c = GetVehicleClutch(veh)
    return type(c) == 'number' and c < CLUTCH_IN
end

--- The car's gearbox as GTA has it: its gears and their ratios. nil, why when it cannot be driven.
local function readGearbox(veh, high)
    high = high or GetVehicleHighGear(veh)
    if type(high) ~= 'number' or high < 2 then return nil, 'it has one gear' end
    local ratio = {}
    for g = 1, high do
        local r = GetVehicleGearRatio(veh, g)
        if type(r) ~= 'number' or r <= 0 then return nil, ('gear %d has no ratio'):format(g) end
        ratio[g] = r
    end
    return { high = high, ratio = ratio }
end

--- Is the steering wheel right of the car's middle? Then the lever is on the left.
local function rightHandDrive(veh)
    local bone = GetEntityBoneIndexByName(veh, 'steeringwheel')
    if bone == -1 then return false end
    local p = GetWorldPositionOfEntityBone(veh, bone)
    return GetOffsetFromEntityGivenWorldCoords(veh, p.x, p.y, p.z).x > 0.05
end

--- Does whip_core's dial show N (SetVehicleDialGear 'N')? nil until asked.
local dialTakesN = nil

--- The rev dial shows `gear`: 1 and up, 0 neutral (N, on a whip_core that knows it: else the game's gear), nil the
--- game's own again. Reverse (-1) is the game's own: GTA's reverse gear shows R.
local function showGear(veh, gear)
    if GetResourceState('whip_core') ~= 'started' then return end
    local value = gear
    if gear == 0 then value = dialTakesN ~= false and 'N' or nil
    elseif gear == -1 then value = nil end
    local called, ok = pcall(function() return exports.whip_core:SetVehicleDialGear({ entity = veh }, value) end)
    if value == 'N' and dialTakesN == nil then
        dialTakesN = called and ok == true
        if not dialTakesN then
            -- Stock whip_core's dial shows N only with the engine off. Said in F8, and once to a player in developer
            -- mode (the server's owner, testing), who is the one who can fix it.
            print('[whip_autos] the rev dial cannot show N on this whip_core: neutral shows the game\'s gear. Apply the whip_core dial patch (SetVehicleDialGear \'N\') to see N.')
            pcall(function() exports.whip_core:SetVehicleDialGear({ entity = veh }, nil) end)
            local asked, dev = pcall(function() return exports.whip_core:HasDevTools() end)
            if asked and dev == true then
                pcall(function()
                    exports.whip_core:Notify('The rev dial cannot show N: this whip_core needs the dial N patch (F8 says more)', 'warning', 8000)
                end)
            end
        end
    end
end

-- ============================================
-- State
-- ============================================

---@class WhipAutosManualCar
---@field veh number
---@field high number        the car's own gear count, put back when it is handed back
---@field ratio number[]     [gear] = GTA's ratio, put back when it is handed back
---@field gear number        the gear the lever is in: -1 reverse (ReverseGear), 0 neutral, 1..high
---@field applied number|nil the ratio GTA's gear 1 has now (ours)
---@field rhd boolean        right-hand drive: the left hand goes to the lever

--- The car this box drives, on one gear. nil: GTA's own box.
---@type WhipAutosManualCar|nil
local car = nil

---@class WhipAutosManualShift
---@field up boolean
---@field from number
---@field to number
---@field at number
---@field seconds number
---@field switched boolean

---@type WhipAutosManualShift|nil
local shift = nil            -- a change under way
local queued = nil           -- +1 / -1: a change asked for while one was under way, made when it is done
local check = nil            -- a change being checked: { from, to, factor, rpm, speed, at }
local missed = 0             -- changes running whose revs did not move
local off = false            -- this car's gears did not answer: an automatic until another car
local takenAt, guardAt = -1e9, -1e9
local unpins = {}            -- when the guard had to pin the one gear again
local revK = nil             -- revs above idle per m/s per unit of ratio, learnt in gear (landing)
local lastRpm, lastSpeed = 0.0, 0.0
local lastAlong = 0.0        -- m/s along the car at the last look: + forward, - backwards
local pedalHeld = nil        -- the control held off now (holdPedal): 71 the throttle, 72 the brake, or nil
local toldBacking = false    -- F8 told that GTA reversed with the lever out of R (this car)
local asking = false         -- a torque ask of ours is out ('manual', PowerHandling)
local clutchKey, clutchPad = false, false
local clutchUpAt = -1e9      -- when the clutch was last let up (its bite)

local driving = nil          -- the car this player drives (a kind power works on), or nil
local claimed = nil          -- that car while it is a manual this box drives: the gearbox computer stands down for it
local recheck = false        -- the driven car's gearbox may have changed: asked again at the next look
local turn = 0               -- bumped by every new car, so an older loop stops

local function clutchDown() return clutchKey or clutchPad end

local ORDINAL = { '1st', '2nd', '3rd' }
local function gearName(g)
    if g == -1 then return 'reverse' end
    if g == 0 then return 'neutral' end
    return ORDINAL[g] or (tostring(g) .. 'th')
end

-- ============================================
-- Each player's choices (the pause menu's Server Settings → Vehicles)
-- ============================================

local KVP_LEVER, KVP_TIPS = 'whip_autos:gearLever', 'whip_autos:gearTips'

--- A choice kept in this player's KVP: 1 on, 2 off, nothing yet (0) the default.
local function savedChoice(key)
    local v = GetResourceKvpInt(key)
    if v == 1 then return true elseif v == 2 then return false end
    return nil
end

local myLever = savedChoice(KVP_LEVER) ~= false
local myTips = savedChoice(KVP_TIPS) ~= false

Whip.playerSetting({
    key = 'autos.gearLever', group = 'Vehicles', label = 'Hand on the gear lever', type = 'toggle', default = true,
    help = 'In a car with a manual gearbox, your driver reaches for the gear lever at each change.',
    get = function() return myLever end,
    set = function(value)
        myLever = value == true
        SetResourceKvpInt(KVP_LEVER, myLever and 1 or 2)
    end,
})

Whip.playerSetting({
    key = 'autos.gearTips', group = 'Vehicles', label = 'Manual gearbox keys', type = 'toggle', default = true,
    help = 'Taking the wheel of a car with a manual gearbox says which keys change gear, once each time you play.',
    get = function() return myTips end,
    set = function(value)
        myTips = value == true
        SetResourceKvpInt(KVP_TIPS, myTips and 1 or 2)
    end,
})

-- ============================================
-- Words
-- ============================================

--- Readable names for the keys config.lua gives.
local KEY_WORDS = {
    UP = 'Up arrow', DOWN = 'Down arrow', LEFT = 'Left arrow', RIGHT = 'Right arrow', SPACE = 'Space',
    LCONTROL = 'Left Ctrl', RCONTROL = 'Right Ctrl', LSHIFT = 'Left Shift', RSHIFT = 'Right Shift',
    LMENU = 'Left Alt', RMENU = 'Right Alt', PAGEUP = 'Page Up', PAGEDOWN = 'Page Down', CAPITAL = 'Caps Lock',
}

local noBinding = nil   -- what GTA's help text names a binding nobody made (whip_core's pad.lua: an unbound one names it too)

--- The key a command is on ('E'), from GTA's help text ('t_E'); a key with no short name (an arrow) or none at all reads
--- as config.lua's default, by name.
local function keyOf(command, default)
    local ok, s = pcall(GetControlInstructionalButton, 0, GetHashKey(command) | 0x80000000, true)
    if ok and type(s) == 'string' then
        if noBinding == nil then
            local ok2, n = pcall(GetControlInstructionalButton, 0, GetHashKey('+whip_autos_no_such_binding') | 0x80000000, true)
            noBinding = ok2 and n or false
        end
        local key = s ~= noBinding and s:match('^t_(.+)$') or nil
        if key and key ~= '' and #key <= 12 then return key:upper() end
    end
    return KEY_WORDS[default] or default
end

local told = {}         -- [why] = said once this session
local refusedAt = -1e9

--- A change that does not happen: a short sound, and the first time words.
local function refuse(why, words)
    local now = GetGameTimer()
    if M.sounds and now - refusedAt > 300 then
        PlaySoundFrontend(-1, 'ERROR', 'HUD_FRONTEND_DEFAULT_SOUNDSET', true)
    end
    refusedAt = now
    if words and not told[why] then
        told[why] = true
        Whip.core:Notify(words, 'info', 5000)
    end
end

--- Taking the wheel of the first manual this session: which keys change gear. On a controller whip_core shows the
--- car's buttons beside the dial itself (the pad actions below come ready as the car is taken).
local function tip()
    if told.keys or not myTips then return end
    told.keys = true
    if Whip.core:IsControllerActive() == true then return end
    local text = ('Manual gearbox: %s to shift up, %s to shift down'):format(
        keyOf('+whip_gear_up', KEY_UP), keyOf('+whip_gear_down', KEY_DOWN))
    if M.reverseGear then text = text .. '. Reverse is below neutral: stop, shift down, then hold the brake to back up' end
    if M.clutchRequired then text = text .. ('. Hold %s to change gear'):format(keyOf('+whip_clutch', KEY_CLUTCH)) end
    Whip.core:Notify(text, 'info', 7000)
end

-- ============================================
-- The hand on the lever
-- ============================================

--- [dict/clip] = { dict, clip, ok, len, loading }: each animation checked once (it is the game's, or it is left out).
local leverAnims = {}

--- The lever's animation for this hand, loaded and checked; nil until it is (the first look starts the load).
local function leverAnim(which)
    if not which or not which.dict or not which.clip then return nil end
    local id = which.dict .. '/' .. which.clip
    local a = leverAnims[id]
    if not a then
        a = { dict = which.dict, clip = which.clip, ok = nil, len = nil, loading = false }
        leverAnims[id] = a
    end
    if a.ok == nil and not a.loading then
        a.loading = true
        CreateThread(function()
            local loaded = DoesAnimDictExist(a.dict) and Whip.core:LoadAnimDict(a.dict, 3000) == true
            local len = loaded and GetAnimDuration(a.dict, a.clip) or 0.0
            a.ok = loaded and type(len) == 'number' and len > 0.05
            a.len = a.ok and len or nil
            a.loading = false
            if not a.ok then
                print(('[whip_autos] the hand on the gear lever is left out: %s %s is not an animation in this game')
                    :format(a.dict, a.clip))
            end
        end)
    end
    return a.ok == true and a or nil
end

local lever = nil   -- the hand on its way: { ped, dict, clip, rate, untilAt }

--- Should the driver's hand go to the lever now? Not with no lever to reach (paddles, a motorbike), with the hands busy
--- (aiming out of the window, the phone), or by this player's or the server's choice.
local function leverWanted(ped, veh)
    if not M.lever or not myLever then return false end
    local class = PowerClasses[GetVehicleClass(veh)]
    if class and M.noLever[class.key] then return false end
    local model = GetEntityModel(veh)
    if IsThisModelABike(model) or (type(IsThisModelAQuadbike) == 'function' and IsThisModelAQuadbike(model)) then return false end
    if not M.leverFirstPerson and GetFollowVehicleCamViewMode() == 4 then return false end
    if IsPedDoingDriveby(ped) or IsPedRunningMobilePhoneTask(ped) or IsPedRagdoll(ped) or IsEntityDead(ped) then return false end
    return true
end

--- The hand to the lever and back, over a change of `seconds`: upper body only, so the driving goes on.
local function playLever(seconds)
    ---@cast car -nil
    local ped = PlayerPedId()
    if GetPedInVehicleSeat(car.veh, -1) ~= ped or not leverWanted(ped, car.veh) then return end
    local a = leverAnim(car.rhd and M.rhd or M.lhd)
    if not a or not HasAnimDictLoaded(a.dict) then return end
    -- Still on its way from the change before: it goes on (a hand restarted each change looks like a twitch).
    if lever and IsEntityPlayingAnim(ped, a.dict, a.clip, 3) then return end
    local ms = math.floor(seconds * 1000 + LEVER_TAIL_MS)
    TaskPlayAnim(ped, a.dict, a.clip, 8.0, 4.0, ms, 48, 0.0, false, false, false)   -- 48: upper body, the driving goes on
    lever = { ped = ped, dict = a.dict, clip = a.clip, untilAt = GetGameTimer() + ms,
              rate = math.max(0.75, math.min(3.0, a.len / (ms / 1000.0))) }   -- the whole reach inside the change
end

--- Each frame of the reach: its speed matches the change.
local function leverTick(now)
    local l = lever
    if not l then return end
    if now >= l.untilAt or not DoesEntityExist(l.ped) then lever = nil return end
    SetEntityAnimSpeed(l.ped, l.dict, l.clip, l.rate)
end

local function stopLever()
    local l = lever
    lever = nil
    if l and DoesEntityExist(l.ped) and IsEntityPlayingAnim(l.ped, l.dict, l.clip, 3) then
        StopAnimTask(l.ped, l.dict, l.clip, 4.0)
    end
end

-- ============================================
-- The controller: whip's buttons
-- ============================================
-- Whip pad actions (RegisterPadAction): whip_core reads the buttons, shows them beside the dial as the car is taken
-- (ready only while this box drives a car, so the buttons are whip's and GTA's otherwise), and players move them on the
-- pause menu's Controller screen. LB + D-pad up and down are the ones whip's default leaves free; the clutch starts on
-- no button.

local press, holdClutch   -- defined with the keyboard's keys below

local PAD = {
    { id = 'autos_gear_up', label = 'Shift up', slot = 'lb_dpad_up', press = function() press(1, false) end },
    { id = 'autos_gear_down', label = 'Shift down', slot = 'lb_dpad_down', press = function() press(-1, false) end },
    { id = 'autos_clutch', label = 'Clutch (hold)', press = function() holdClutch(true, 'pad') end,
      release = function() holdClutch(false, 'pad') end },
}

local function padReady(on)
    if GetResourceState('whip_core') ~= 'started' then return end
    for _, p in ipairs(PAD) do Whip.core:SetPadActionReady(p.id, on) end
end

-- ============================================
-- Driving the gears
-- ============================================

--- GTA's gear 1 gets the gear's ratio; neutral the top gear's (the lowest revs while it coasts).
local function applyRatio()
    ---@cast car -nil
    local r = car.ratio[car.gear >= 1 and car.gear or car.high]
    if car.applied == r then return end
    SetVehicleGearRatio(car.veh, 1, r + 0.0)
    car.applied = r
end

--- How much of the engine reaches the wheels now: none in neutral or with the clutch down, coming back as the clutch
--- bites, cut while a change is under way. With a reverse gear the lever says which way: R only backs up, a gear only
--- goes forward (the brake is held off from a stop, so GTA backing up out of R is a game where the hold did not take:
--- no drive then either). Without one, reverse is GTA's own: only the clutch.
---@param reversing boolean  GTA's reverse gear is in
local function powerShare(now, reversing)
    ---@cast car -nil
    if clutchDown() then return 0.0 end
    local share
    if M.reverseGear then
        if car.gear == -1 then share = reversing and 1.0 or 0.0
        elseif car.gear == 0 then share = 0.0
        else share = reversing and 0.0 or 1.0 end
    else
        share = (car.gear == 0 and not reversing) and 0.0 or 1.0
    end
    local bite = (now - clutchUpAt) / CLUTCH_BITE_MS
    if bite < 1.0 then share = share * math.max(0.0, bite) end
    if shift and (M.reverseGear or not reversing) then
        if not shift.switched then
            share = share * SHIFT_DIP
        else
            local t = (now - shift.at) / 1000.0 / shift.seconds
            share = share * (SHIFT_DIP + (1.0 - SHIFT_DIP) * math.max(0.0, math.min(1.0, (t - SWITCH_AT) / (1.0 - SWITCH_AT))))
        end
    end
    return share
end

--- The share as a torque ask (PowerHandling, whip_core's SetVehiclePower): none out while it is all of it.
local function applyPower(veh, now, reversing)
    local share = powerShare(now, reversing)
    if share >= 1.0 then
        if asking then
            asking = false
            PowerHandling.clear('manual')
        end
        return
    end
    asking = true
    PowerHandling.set('manual', veh, share)
end

--- With a reverse gear: the control GTA would go the lever's other way with, held off (whip_core's BlockControls holds
--- it every frame, and lets go of it if this resource stops). nil holds nothing.
---@param control integer|nil  71 the throttle, 72 the brake
local function holdPedal(control)
    if control == pedalHeld then return end
    pedalHeld = control
    if control then
        Whip.core:BlockControls('manualPedal', { controls = { control } })
    else
        Whip.core:UnblockControls('manualPedal')
    end
end

--- How long a change takes on this car: its own clutch time (with shift_time.lua's layer on it), × ShiftTimeScale.
local function shiftSeconds(veh, up)
    local rate = GetVehicleHandlingFloat(veh, 'CHandlingData', up and 'fClutchChangeRateScaleUpShift' or 'fClutchChangeRateScaleDownShift')
    local seconds = (type(rate) == 'number' and rate > 0) and CLUTCH_SECONDS / rate or 0.5
    seconds = seconds * M.shiftScale
    if clutchDown() then seconds = seconds * CLUTCHED_SHARE end
    return math.max(SHIFT_MIN, math.min(SHIFT_MAX, seconds))
end

--- Where gear `to` would put the revs at this speed: from the revs a metre a second makes (learnt), else from the revs
--- now and the ratios. nil when it cannot tell (slow, or nothing learnt and the revs at the limiter).
local function landing(to)
    ---@cast car -nil
    if to < 1 or lastSpeed < VERIFY_SPEED then return nil end
    if revK then return IDLE_RPM + revK * lastSpeed * car.ratio[to] end
    if car.gear >= 1 and lastRpm < LEARN_HIGH then
        return IDLE_RPM + (lastRpm - IDLE_RPM) * car.ratio[to] / car.ratio[car.gear]
    end
    return nil
end

--- The revs above idle go with speed × ratio: learnt in gear, going forward, with the clutch in and the revs clear of
--- idle and limiter.
local function learn(veh, now, rpm, speed, dt, reversing)
    ---@cast car -nil
    if reversing or car.gear < 1 or shift or clutchDown() or now - clutchUpAt < CLUTCH_BITE_MS then return end
    if speed < VERIFY_SPEED or rpm < LEARN_LOW or rpm > LEARN_HIGH or gtaClutchOut(veh) then return end
    local k = (rpm - IDLE_RPM) / (speed * car.ratio[car.gear])
    if not revK then revK = k else revK = revK + (k - revK) * (1.0 - math.exp(-dt / LEARN_SMOOTH)) end
end

--- The car back to GTA's own box, as it was. Safe at any time, with or without a car.
local function giveBack(why)
    if not car then return end
    local c = car
    car = nil
    shift, queued, check = nil, nil, nil
    stopLever()
    holdPedal(nil)
    if asking then
        asking = false
        PowerHandling.clear('manual')
    end
    padReady(false)
    if DoesEntityExist(c.veh) then
        pcall(function()
            SetVehicleGearRatio(c.veh, 1, c.ratio[1] + 0.0)
            SetVehicleHighGear(c.veh, c.high)
            -- Going forward, from the gear the lever was in (neutral or reverse go on in 1st): GTA's box goes on from
            -- there. In GTA's reverse gear it stays there.
            if GetVehicleCurrentGear(c.veh) >= 1 then
                local g = math.max(1, math.min(c.high, c.gear))
                SetVehicleNextGear(c.veh, g)
                SetVehicleCurrentGear(c.veh, g)
            end
        end)
        showGear(c.veh, nil)
    end
    say('GTA\'s own box again (%s)', why)
end

--- This car drives as an automatic: its gears did not answer. Said in F8, and once to the player.
local function goAuto(why)
    off = true
    claimed = nil
    giveBack(why)
    print(('[whip_autos] the manual gearbox is off for this car on %s: %s. It drives as an automatic.'):format(onWhat(), why))
    if not told.auto then
        told.auto = true
        Whip.core:Notify('This car drives as an automatic: its gears did not answer the manual gearbox', 'error', 7000)
    end
end

--- Take the car from GTA's box: stopped, in neutral (or 1st, StartInNeutral); moving, in the gear GTA has it in, so
--- nothing jolts, and backing up in reverse (with a reverse gear). False when it cannot be driven.
local function take(veh, now)
    local box, why = readGearbox(veh)
    if not box then
        say('not driving this car: %s', why)
        off = true
        claimed = nil
        return false
    end
    local gtaGear, speed = GetVehicleCurrentGear(veh), GetEntitySpeed(veh)
    local along = GetEntitySpeedVector(veh, true).y
    local gear
    if gtaGear >= 1 and speed >= STOP_SPEED then
        gear = math.min(box.high, gtaGear)
    elseif M.reverseGear and gtaGear < 1 and along < -BACKWARDS then
        gear = -1
    else
        gear = M.startInNeutral and 0 or 1
    end
    lastAlong = along
    car = { veh = veh, high = box.high, ratio = box.ratio, gear = gear, applied = nil, rhd = rightHandDrive(veh) }
    takenAt, guardAt = now, now
    SetVehicleHighGear(veh, 1)
    if gtaGear >= 1 then
        SetVehicleNextGear(veh, 1)
        SetVehicleCurrentGear(veh, 1)
    end
    applyRatio()
    -- Read back: a game whose gear natives exist but take nothing drives every car as an automatic, this session.
    local high, r1 = GetVehicleHighGear(veh), GetVehicleGearRatio(veh, 1)
    if high ~= 1 or type(r1) ~= 'number' or math.abs(r1 - car.applied) > 0.0005 then
        nativesWork = false
        goAuto(('this game did not take a gear from a script (it read back %s gears and a ratio of %s)')
            :format(tostring(high), tostring(r1)))
        return false
    end
    showGear(veh, gear)
    padReady(true)
    leverAnim(car.rhd and M.rhd or M.lhd)   -- loaded now, so the first change has it
    tip()
    say('driving it, in %s (of %d gears)%s', gearName(gear), box.high, car.rhd and ', right-hand drive' or '')
    return true
end

--- A change asked for: one up (+1) or down (-1), through R (with a reverse gear), N, 1st and up; past either end
--- nothing.
local function request(dir, now)
    if not car then return end
    -- GTA's own reverse (no reverse gear): really reversing, the lever is GTA's, and goes into 1st by itself (frame).
    if not M.reverseGear and GetVehicleCurrentGear(car.veh) < 1 and GetEntitySpeedVector(car.veh, true).y < -BACKWARDS then return end
    local from = car.gear
    local to = from + dir
    if to < (M.reverseGear and -1 or 0) or to > car.high then return end
    if M.clutchRequired and not clutchDown() then
        return refuse('clutch', ('Hold the clutch (%s) to change gear'):format(keyOf('+whip_clutch', KEY_CLUTCH)))
    end
    -- A change of way only stopped: into R not while going forward, into a gear not while rolling backwards.
    if to == -1 and lastAlong > STOP_SPEED then
        return refuse('reverse', 'Stop the car to put it in reverse')
    end
    if to >= 1 and from <= 0 and lastAlong < -STOP_SPEED then
        return refuse('forward', ('Stop the car to put it in %s'):format(gearName(to)))
    end
    -- Into a gear from above, or out of neutral, at speed: the revs must land under the limiter.
    if M.overRev and to >= 1 and (dir < 0 or from == 0) then
        local land = landing(to)
        if land and land > LIMIT_RPM then
            say('no %s: the revs would land at %.2f', gearName(to), land)
            return refuse('revs', ('Too fast for %s: the revs would pass the limiter'):format(gearName(to)))
        end
    end
    local up = to > from
    local seconds = shiftSeconds(car.veh, up)
    shift = { up = up, from = from, to = to, at = now, seconds = seconds, switched = false }
    check = nil   -- a change before it was checked is not checked now: the revs are this one's
    say('%s -> %s at %.2f revs, %.2f m/s, over %.2f s%s', gearName(from), gearName(to), lastRpm, lastSpeed, seconds,
        clutchDown() and ' (clutch down)' or '')
    playLever(seconds)
end

--- A change under way, this frame: the new gear goes in at its point (and is checked from there), and it ends after
--- its time. One asked for meanwhile is made then.
local function shiftStep(veh, now, rpm, speed)
    ---@cast car -nil
    ---@cast shift -nil
    local t = (now - shift.at) / 1000.0 / shift.seconds
    if not shift.switched and t >= SWITCH_AT then
        shift.switched = true
        local from = car.gear
        car.gear = shift.to
        -- Into R: GTA's reverse gear, and the brake backs up. Out of it: the one forward gear again.
        if car.gear == -1 then
            SetVehicleNextGear(veh, 0)
            SetVehicleCurrentGear(veh, 0)
        elseif from == -1 then
            SetVehicleNextGear(veh, 1)
            SetVehicleCurrentGear(veh, 1)
        end
        applyRatio()
        showGear(veh, car.gear)
        -- From a gear to a gear with the clutch in: the revs should follow the ratio.
        if from >= 1 and car.gear >= 1 and not clutchDown() then
            check = { from = from, to = car.gear, factor = car.ratio[car.gear] / car.ratio[from], rpm = rpm, speed = speed, at = now }
        end
    end
    if t >= 1.0 then
        shift = nil
        local again = queued
        queued = nil
        if again then request(again, now) end
    end
end

--- A change, checked: the revs moved with the ratio. If not twice running, this game does not drive the car by its
--- ratio, and it is an automatic (goAuto).
local function verify(veh, now, rpm, speed, reversing)
    local c = check
    if not c or now - c.at < VERIFY_MS then return end
    check = nil
    if reversing or clutchDown() or now - clutchUpAt < CLUTCH_BITE_MS or gtaClutchOut(veh) then return end
    if speed < VERIFY_SPEED or c.speed < VERIFY_SPEED or c.rpm >= LEARN_HIGH then return end
    -- The revs above idle go with speed × ratio: where they would be had nothing changed, and where the new ratio puts
    -- them.
    local sr = speed / c.speed
    local same = IDLE_RPM + (c.rpm - IDLE_RPM) * sr
    local moved = math.min(LIMIT_RPM, IDLE_RPM + (c.rpm - IDLE_RPM) * c.factor * sr)
    if math.abs(moved - same) < VERIFY_SLACK then return end   -- too close together to tell
    if math.abs(rpm - same) < math.abs(rpm - moved) then
        missed = missed + 1
        say('the revs did not follow %s -> %s (%.2f; %.2f expected, %.2f had it not changed)',
            gearName(c.from), gearName(c.to), rpm, moved, same)
        if missed >= MISSES_MAX then goAuto('the revs did not follow its gears') end
        return
    end
    missed = 0
end

--- The one-gear setup still as it was left? A tuning change (an engine swap's gear count, a handling layer) rebuilds
--- GTA's gearbox: read it again as the car's own and drive it again. Our ratio still in gear 1 means only the gear
--- count moved, so gear 1's own ratio is the one kept.
local function guard(veh, now)
    ---@cast car -nil
    local high = GetVehicleHighGear(veh)
    local r1 = GetVehicleGearRatio(veh, 1)
    local ours = type(r1) == 'number' and car.applied ~= nil and math.abs(r1 - car.applied) < 0.0005
    if high == 1 and ours then return true end
    for i = #unpins, 1, -1 do
        if now - unpins[i] > UNPIN_WINDOW_MS then table.remove(unpins, i) end
    end
    unpins[#unpins + 1] = now
    if #unpins > UNPIN_MAX then
        goAuto('GTA keeps putting its own gearbox back')
        return false
    end
    local box, why = readGearbox(veh, high ~= 1 and high or car.high)
    if box and ours then box.ratio[1] = car.ratio[1] end
    if not box then
        goAuto('its gearbox changed: ' .. tostring(why))
        return false
    end
    car.high, car.ratio, car.applied = box.high, box.ratio, nil
    car.gear = math.min(car.gear, car.high)
    revK = nil   -- the ratios moved: learnt again
    SetVehicleHighGear(veh, 1)
    applyRatio()
    showGear(veh, car.gear)
    say('its gearbox was rebuilt (a tuning change?): driving it again, %d gears', car.high)
    return true
end

--- One look at the car while this box drives it.
---@param veh number
---@param now number  ms
---@param dt number   seconds since the last look
local function frame(veh, now, dt)
    ---@cast car -nil
    -- Whiplash has the car: GTA's box while the shop is open (its Engine Swap screen revs it).
    if Session.isActive() then
        giveBack('Whiplash is open')
        return
    end

    local gear, nextGear = GetVehicleCurrentGear(veh), GetVehicleNextGear(veh)
    local rpm, speed = GetVehicleCurrentRpm(veh), GetEntitySpeed(veh)
    local along = GetEntitySpeedVector(veh, true).y

    if now - guardAt >= (now - takenAt < GUARD_FAST_MS and 0 or GUARD_MS) then
        guardAt = now
        if not guard(veh, now) then return end
    end

    -- No reverse gear (or switched off in /whip while driving: nothing held, and a lever in R comes out to neutral).
    if not M.reverseGear then
        holdPedal(nil)
        if car.gear == -1 then
            car.gear = 0
            applyRatio()
            showGear(veh, 0)
        end
    end

    -- No reverse gear: reversing is GTA's own, on the brake, from any gear. Really going backwards puts the lever in
    -- 1st, ready to go forward again.
    if not M.reverseGear and gear < 1 then
        shift, queued, check = nil, nil, nil
        if car.gear ~= 1 and along < -BACKWARDS then
            car.gear = 1
            applyRatio()
            showGear(veh, 1)
            say('reversing: the lever in 1st, ready to go forward')
        end
        lastRpm, lastSpeed, lastAlong = rpm, speed, along
        applyPower(veh, now, true)
        leverTick(now)
        return
    end

    -- A reverse gear: the lever says which way. In R, GTA's reverse gear stays in and the throttle is held off until
    -- the car backs up; out of it the brake is held off from a stop, so the brake never backs the car up.
    if M.reverseGear then
        if car.gear == -1 then
            if gear ~= 0 or nextGear ~= 0 then
                SetVehicleNextGear(veh, 0)
                SetVehicleCurrentGear(veh, 0)
            end
            holdPedal(along > -THROTTLE_FREE and 71 or nil)
        else
            holdPedal(along < BRAKE_FREE and 72 or nil)
            -- Backing up out of R all the same: this game let the brake through the hold. No drive (powerShare).
            if gear < 1 and along < -BACKWARDS and not toldBacking then
                toldBacking = true
                print(('[whip_autos] the manual gearbox: GTA backed up in %s on %s (the brake was not held off): no drive until it is in R')
                    :format(gearName(car.gear), onWhat()))
            end
        end
    end
    -- Going forward: GTA's one gear (its reverse gear stays its own). With a reverse gear that is GTA's gear out of R
    -- whenever the car is not really backing up and the engine runs: GTA can sit in its gear 0 at a stop, which the dial
    -- reads as R (with the engine off it reads N, and the 0 is GTA's own).
    local forward = gear >= 1
    if not forward and M.reverseGear and car.gear ~= -1 and along >= -BACKWARDS then
        local engine = GetIsVehicleEngineRunning(veh)
        forward = engine == true or engine == 1
    end
    if forward and car.gear ~= -1 and (gear ~= 1 or nextGear ~= 1) then
        SetVehicleNextGear(veh, 1)
        SetVehicleCurrentGear(veh, 1)
    end

    if shift then shiftStep(veh, now, rpm, speed) end
    local reversing = GetVehicleCurrentGear(veh) < 1   -- after the change's step: R may have gone in, or come out
    verify(veh, now, rpm, speed, reversing)
    if not car then return end   -- the check handed it back
    learn(veh, now, rpm, speed, dt, reversing)
    lastRpm, lastSpeed, lastAlong = rpm, speed, along
    applyPower(veh, now, reversing)
    leverTick(now)
end

--- Something quick happening, so the next look is the next frame: a change, the clutch biting, the hand on its way.
local function quick(now)
    return shift ~= nil or lever ~= nil or (not clutchDown() and now - clutchUpAt < CLUTCH_BITE_MS)
end

-- ============================================
-- While driving
-- ============================================

local function reset()
    giveBack('a new start')
    shift, queued, check, missed, off, revK = nil, nil, nil, 0, false, nil
    takenAt, guardAt, unpins = -1e9, -1e9, {}
    lastRpm, lastSpeed, lastAlong, toldBacking = 0.0, 0.0, 0.0, false
end

--- Is this car a manual this box can drive?
local function isManual(veh)
    return nativesWork and not off and GearboxType.of(veh) == 'manual' and GearboxType.canSwap(veh)
end

--- Follow the car this player now drives (nil: none).
local function follow(veh)
    turn = turn + 1
    reset()
    claimed = nil
    driving = (veh and veh ~= 0 and gearsOk and PowerClasses[GetVehicleClass(veh)]) and veh or nil
    if not driving then return end
    local me, drivenCar = turn, driving
    CreateThread(function()
        local last, checkedAt = GetGameTimer(), -1e9
        while me == turn and driving == drivenCar and DoesEntityExist(drivenCar) and GetResourceState('whip_core') == 'started' do
            local now = GetGameTimer()
            if recheck or now - checkedAt >= IDLE_MS then
                recheck, checkedAt = false, now
                claimed = isManual(drivenCar) and drivenCar or nil
                local want = claimed ~= nil and not Session.isActive()
                if want and not car then
                    -- The gearbox computer lets go first: it stands down for a car this box claims (gearbox.lua).
                    if not (GearboxHolds and GearboxHolds(drivenCar)) then take(drivenCar, now) end
                elseif car and not want then
                    giveBack(claimed and 'Whiplash is open' or 'not a manual now')
                end
            end
            if car then
                local cost = WhipCost.start()   -- /whipcost
                local fine, err = pcall(frame, drivenCar, now, math.min(0.5, (now - last) / 1000.0))
                WhipCost.stop('manual gearbox: a look at the driven car', cost)
                if not fine then
                    print(('[whip_autos] the manual gearbox is off for this car: %s'):format(tostring(err)))
                    off = true
                    claimed = nil
                    giveBack('an error')
                end
                last = now
                Wait((car and quick(now)) and 0 or CRUISE_MS)
            else
                last = now
                Wait(claimed and CRUISE_MS or IDLE_MS)
            end
        end
        if me == turn then
            giveBack('the car is gone')
            claimed = nil
        end
    end)
end

-- ============================================
-- The keyboard's keys
-- ============================================
-- Key mappings, so they are in each player's GTA Settings → Key Bindings → FiveM. A mapping fires under a screen, so a
-- change asks IsGameInputFree first; whip_core's pad actions wait for it themselves. The clutch's release always counts.

--- What a press changed, on the press's own frame: the torque (a change's cut, the clutch) and the hand, instead of at
--- the loop's next look.
local function applyNow()
    if not car or not DoesEntityExist(car.veh) then return end
    local now = GetGameTimer()
    applyPower(car.veh, now, GetVehicleCurrentGear(car.veh) < 1)
    leverTick(now)
end

press = function(dir, fromKeyboard)
    if not car then return end
    if fromKeyboard and Whip.core:IsGameInputFree() ~= true then return end
    -- Not by a dead driver: a key mapping fires through the death control lock.
    if Whip.core:IsPlayerDead() == true then return end
    if shift then queued = dir return end
    request(dir, GetGameTimer())
    if shift then applyNow() end
end

holdClutch = function(down, from)
    local was = clutchDown()
    if from == 'pad' then clutchPad = down else clutchKey = down end
    local held = clutchDown()
    if was and not held then clutchUpAt = GetGameTimer() end
    if was ~= held and car then
        say(held and 'clutch down' or 'clutch up')
        applyNow()
    end
end

RegisterCommand('+whip_gear_up', function() press(1, true) end, false)
RegisterCommand('-whip_gear_up', function() end, false)
RegisterKeyMapping('+whip_gear_up', 'Gearbox: Shift Up', 'keyboard', KEY_UP)

RegisterCommand('+whip_gear_down', function() press(-1, true) end, false)
RegisterCommand('-whip_gear_down', function() end, false)
RegisterKeyMapping('+whip_gear_down', 'Gearbox: Shift Down', 'keyboard', KEY_DOWN)

RegisterCommand('+whip_clutch', function()
    if Whip.core:IsGameInputFree() == true then holdClutch(true, 'key') end
end, false)
RegisterCommand('-whip_clutch', function() holdClutch(false, 'key') end, false)
RegisterKeyMapping('+whip_clutch', 'Gearbox: Clutch (hold)', 'keyboard', KEY_CLUTCH)

-- Death lets go of everything (a key held then may never come up).
AddEventHandler('whip_core:player:died', function()
    queued = nil
    clutchKey, clutchPad = false, false
end)

-- ============================================
-- Told by whip_core
-- ============================================

-- By whip_core's seat events, as the gearbox computer is: every car driven.
AddEventHandler('whip_core:vehicle:entered', function(d)
    if type(d) == 'table' then follow(d.seat == -1 and d.entity or nil) end
end)
AddEventHandler('whip_core:vehicle:exited', function() follow(nil) end)

local function RegisterWithWhip()
    for _, p in ipairs(PAD) do
        local ok, why = exports.whip_core:RegisterPadAction(p.id, {
            label = p.label, where = 'car', slot = p.slot, ready = car ~= nil, onPress = p.press, onRelease = p.release,
        })
        if not ok then print(('[whip_autos] no %s on the controller: %s'):format(p.label, tostring(why))) end
    end
    -- A swap bought or taken off at Whiplash, on the car this player drives: asked again at once.
    exports.whip_core:OnVehicleDataChanged(TUNING_GEARBOX_KEY, function(change)
        if type(change) == 'table' and change.entity ~= nil and change.entity == driving then recheck = true end
    end, 'manualGearbox', { table = true })
end

Whip.register(function()
    RegisterWithWhip()
    follow(AutosDrivenCar())
end)

-- A setting changed in /whip: read again, and the driven car asked again (manual or not, and how it drives).
Whip.onConfigChanged('ManualGearbox', function()
    readConfig()
    recheck = true
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    giveBack('whip_autos stopping')
    for _, a in pairs(leverAnims) do
        if a.ok then RemoveAnimDict(a.dict) end
    end
end)

-- ============================================
-- For the rest of whip_autos
-- ============================================

--- Is this car a manual this box drives (or will, once the gearbox computer lets go of it)? gearbox.lua stands down.
---@param veh number
---@return boolean
function ManualGearbox.claims(veh)
    return claimed ~= nil and claimed == veh
end

--- For turbo.lua, through GearboxShift: is a change under way on this car? nil when this box does not drive it; else
--- shifting, and whether up.
---@param veh number
---@return boolean|nil shifting, boolean up
function ManualGearbox.shifting(veh)
    if not car or car.veh ~= veh then return nil, false end
    return shift ~= nil, shift ~= nil and shift.up or false
end

--- Can this game drive a manual at all (it has the gear natives, and they took a gear when asked)? The shop sells no
--- swap to a manual on a game that cannot.
---@return boolean
function ManualGearbox.available()
    return nativesWork
end

--- Ask the driven car again at the next look (a Director copy given its look's gearbox: client/look.lua).
function ManualGearbox.recheck()
    recheck = true
end

--- The F8 readout on or off (/whiplashgearbox), or switched over with no argument; answers whether it is on.
---@param on boolean|nil
---@return boolean
function ManualGearbox.debug(on)
    if on == nil then debugOn = not debugOn else debugOn = on == true end
    return debugOn
end
