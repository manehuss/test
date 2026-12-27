-- maneshub | combat | updated for the 2026-12-05 build (new place file diff)
-- made by manepough | maneshub

local K = {}

K.windcharge_id = "wind_charge"
K.spear_id = "netherite_spear"
K.lunge_speed = 0.1
K.lunge_locked = false
K.lunge_debounce = false
K.cobwebLocked = false
K.catchLocked = false
K.invLocked = false
K.instaLocked = false

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local LP = Players.LocalPlayer

local env = (getgenv and getgenv()) or _G
if env.ManeClientUnload then pcall(env.ManeClientUnload) end

local connections = {}
local function track(conn)
    table.insert(connections, conn)
    return conn
end

-- module map for the 2026-11-29 build, from dump c27578 (Minecraft_smp_ffa_scripts_c27578.txt)
-- [path | build 2026-11-29 dump c27578 | read from dump, not yet confirmed live]
local Client = LP:WaitForChild("PlayerScripts"):WaitForChild("Client")
local Shared = ReplicatedStorage:WaitForChild("GameShared")

local function resolveModule(root, path)
    local parts = {}
    for part in path:gmatch("[^%.]+") do table.insert(parts, part) end
    local node = root
    for _, part in ipairs(parts) do
        node = node and node:WaitForChild(part, 8)
        if not node then break end
    end
    if not node or not node:IsA("ModuleScript") then
        node = nil
        local want = parts[#parts]
        for _, inst in ipairs(root:GetDescendants()) do
            if inst.Name == want and inst:IsA("ModuleScript") then
                node = inst
                break
            end
        end
    end
    if not node then
        error("maneclient: module not found: " .. root.Name .. "." .. path, 2)
    end
    return require(node)
end

local Config     = resolveModule(Shared, "Settings.Config")
local Combat     = resolveModule(Shared, "Systems.Combat")
local Items      = resolveModule(Shared, "Data.Items.Items")
local Net        = resolveModule(Client, "Core.Net")
local Input      = resolveModule(Client, "Core.Input")
local Controller = resolveModule(Client, "Player.Controller")
local Hands      = resolveModule(Client, "Player.Hands")
local World      = resolveModule(Client, "WorldView.World")
local RunService = game:GetService("RunService")
K.UIS = game:GetService("UserInputService")

-- AUTO MACE
local Cfg = {
    AutoMace            = false,
    MaceSilentAim       = true,
    Mace1TickSwap       = true,
    MaceDualSmart       = true,
    MaceAutoReturnSword = true,
    MaceElytraDive      = true,
    ShieldBreaker       = false,
    AutoTotem           = false,
    AutoCobweb          = false,
    AutoEscapeWeb       = false,
    BreachSwap          = false,
    AuraWeapon          = "netherite_sword",
    AntiKB              = false,
    XbowAntiKB          = true,
    SmartGapple         = false,
    AutoPearl           = false,
    KillAura            = false,
    AuraCritOnly        = false,
    AuraAutoCrit        = false,
    MaceFallSpoof       = false,
    MaceSpoofHeight     = 12,
    MaceMinFall         = Combat.SMASH_MIN_FALL or 1.5,
}

local savedYaw, savedPitch   = nil, nil
local pendingRestoreSlot     = nil
local pendingRestoreTick     = 0
local lastMaceSmashTick      = -100
local lastArmorSwapTick      = 0
local elytraTargetId         = nil
local elytraGlow             = nil
local elyGui                 = nil
local xbowGui                = nil
local elyLocked              = false
local MINI                   = {locked = false}
local xbowLocked             = false
local stopElytraChain
local elyBtn                 = nil
local u116_queue             = nil
local u224_targets           = nil

local function upv(fn, i)
    local ok, a, b = pcall(debug.getupvalue, fn, i)
    if not ok then return nil end
    if b ~= nil then return b end
    return a
end

local function looksLikeTargetQueue(t)
    return type(t) == "table" and rawget(t, "inv") == nil
        and rawget(t, "attacks") == nil and rawget(t, "select") == nil
end

local function fnName(f)
    local ok, name = pcall(debug.info, f, "n")
    if ok then return name end
    return nil
end

local function bindHandsQueues()
    for _, btFn in ipairs(Controller.beforeTick) do
        if type(btFn) == "function" then
            local okSrc, src = pcall(debug.info, btFn, "s")
            if okSrc and type(src) == "string" and src:find("Hands", 1, true) then
                local q = upv(btFn, 1)
                if type(q) == "table" and q.attacks ~= nil and q.swaps ~= nil then
                    u116_queue = q
                    local pool = {}
                    for idx = 1, 12 do
                        local f = upv(btFn, idx)
                        if type(f) == "function" then table.insert(pool, f) end
                    end
                    for _, f in ipairs(pool) do
                        if fnName(f) == "attack" then
                            local t = upv(f, 1)
                            if looksLikeTargetQueue(t) then
                                u224_targets = t
                                break
                            end
                        end
                    end
                    if not u224_targets then
                        for _, f in ipairs(pool) do
                            local t = upv(f, 1)
                            if looksLikeTargetQueue(t) then
                                u224_targets = t
                                break
                            end
                        end
                    end
                    return true
                end
            end
        end
    end
    return false
end
bindHandsQueues()
if not u116_queue then
    warn("[maneclient] Hands queue not bound: auto mace and hotbar armor swap are off")
elseif not u224_targets then
    warn("[maneclient] attack target queue not bound: smash uses the game's own aim pick")
end

local function isAlive()
    if workspace:GetAttribute("JugHold") == true then return false end
    local char = LP.Character
    return Controller.state ~= nil and char ~= nil and char:GetAttribute("Alive") == true
end

local function findAnySlot(predicate)
    for i = 1, 9 do
        local item = Hands.inv.hotbar[i]
        if item and predicate(item) then return i, item, "hotbar" end
    end
    for k, item in pairs(Hands.inv.inventory) do
        if type(k) == "number" and item and predicate(item) then
            return k + 10, item, "inventory"
        end
    end
    return nil, nil, nil
end

local function findHotbarSlot(predicate)
    for i = 1, 9 do
        local item = Hands.inv.hotbar[i]
        if item and predicate(item) then return i, item end
    end
    return nil, nil
end

local function getBestSwordSlot()
    return (findHotbarSlot(function(it)
        local def = Items.def(it)
        return def and def.kind == "sword"
    end))
end

local function getBestMaceSlot(fallDist)
    local densitySlot, breachSlot, anyMaceSlot = nil, nil, nil
    for i = 1, 9 do
        local item = Hands.inv.hotbar[i]
        if item and item.id == "mace" then
            anyMaceSlot = anyMaceSlot or i
            if item.ench then
                if (item.ench.density or 0) > 0 or (item.ench.wind_burst or 0) > 0 then densitySlot = densitySlot or i end
                if (item.ench.breach or 0) > 0 then breachSlot = breachSlot or i end
            end
        end
    end
    if not Cfg.MaceDualSmart then return densitySlot or breachSlot or anyMaceSlot end
    if fallDist > 5.5 and densitySlot then return densitySlot end
    if breachSlot and fallDist <= 5.5 then return breachSlot end
    return densitySlot or breachSlot or anyMaceSlot
end

local function swapChestArmor(wantElytra, hotbarOnly)
    if not isAlive() or Controller.tickCount - lastArmorSwapTick < 5 then return false end
    local currentChest = Hands.inv.armor and Hands.inv.armor.chest
    local currentlyElytra = currentChest and currentChest.id == "elytra"
    if wantElytra ~= nil and currentlyElytra == wantElytra then return false end
    local targetSlot, _, where = findAnySlot(function(it)
        if wantElytra == true then return it.id == "elytra"
        elseif wantElytra == false then
            local def = Items.def(it)
            return def and def.kind == "armor" and def.slot == "chest"
        else
            local def = Items.def(it)
            return it.id == "elytra" or (def and def.kind == "armor" and def.slot == "chest")
        end
    end)
    if not targetSlot then return false end
    if hotbarOnly and where ~= "hotbar" then return false end
    lastArmorSwapTick = Controller.tickCount
    if where == "hotbar" and u116_queue then
        local prev = Hands.inv.selected
        if prev ~= targetSlot then
            u116_queue.select = targetSlot
            pendingRestoreSlot = prev
            pendingRestoreTick = Controller.tickCount + 1
        end
        u116_queue.uses = (u116_queue.uses or 0) + 1
        return true
    else
        Net.send({a = "inv", op = "open"})
        Net.send({a = "inv", op = "click", slot = targetSlot, shift = false, right = false})
        Net.send({a = "inv", op = "click", slot = 102, shift = false, right = false})
        Net.send({a = "inv", op = "click", slot = targetSlot, shift = false, right = false})
        Net.send({a = "inv", op = "close"})
        return true
    end
end

local function getBestAimPointAndAngles(eyePos, target)
    local width  = target.width  or Config.WIDTH
    local height = target.height or Config.HEIGHT
    local halfW  = (width * 0.5) * 0.80
    local minB = Vector3.new(target.feet.X - halfW, target.feet.Y + 0.08, target.feet.Z - halfW)
    local maxB = Vector3.new(target.feet.X + halfW, target.feet.Y + height - 0.08, target.feet.Z + halfW)
    local closestPt = Vector3.new(
        math.clamp(eyePos.X, minB.X, maxB.X),
        math.clamp(eyePos.Y, minB.Y, maxB.Y),
        math.clamp(eyePos.Z, minB.Z, maxB.Z)
    )
    local centerPt = target.feet + Vector3.new(0, height * 0.5, 0)
    local aimPt = closestPt:Lerp(centerPt, 0.25)
    local delta = aimPt - eyePos
    if delta.Magnitude < 1e-5 then return Controller.look(), Controller.yaw, Controller.pitch end
    local unit = delta.Unit
    return unit, math.atan2(-unit.X, -unit.Z), math.asin(math.clamp(unit.Y, -0.999, 0.999))
end

local function getClosestTarget(maxReach, fovDeg)
    local eye = Controller.eye()
    if not eye then return nil end
    local myLook = Controller.look()
    local cosHalf = math.cos(math.rad((fovDeg or 360) * 0.5))
    local bestT, bestD = nil, maxReach
    for _, t in ipairs(World.targets()) do
        local aimDir = getBestAimPointAndAngles(eye, t)
        if (fovDeg or 360) >= 359 or myLook:Dot(aimDir) >= cosHalf then
            local hitDist = World.rayBox(eye, aimDir, t.feet, t.height, 0, t.width)
            if hitDist and hitDist <= bestD then
                local wall = World.blockRay(eye, aimDir, hitDist, {"Solid"})
                if not wall or wall.dist >= hitDist then bestT, bestD = t, hitDist end
            end
        end
    end
    return bestT
end

local function queueMaceSmash(target)
    local state = Controller.state
    local eye = Controller.eye()
    if not state or not eye or not target or not u116_queue then return false end
    if Controller.tickCount - lastMaceSmashTick < 6 then return false end
    local aimLook, aimYaw, aimPitch
    if Cfg.MaceSilentAim then
        aimLook, aimYaw, aimPitch = getBestAimPointAndAngles(eye, target)
    else
        aimLook, aimYaw, aimPitch = Controller.look(), Controller.yaw, Controller.pitch
    end
    local effFall = Cfg.MaceFallSpoof and math.max(state.fallDistance, Cfg.MaceSpoofHeight) or state.fallDistance
    local maceSlot = getBestMaceSlot(effFall)
    if not maceSlot then return false end
    -- stun slam: a shielding target takes an axe hit first, the mace follows about 0.1s later
    local followUp = false
    if K.slam then
        if os.clock() < K.slam.at and os.clock() - K.slam.started < 1 then return false end
        K.slam = nil
        followUp = true
    elseif K.stunSlamStart(target) then
        return true
    end
    local origSlot = Hands.inv.selected
    if Hands.using and Hands.using.kind == "shield" then pcall(Hands.stopUsing, false) end
    if maceSlot ~= origSlot then
        u116_queue.select = maceSlot
        if Cfg.MaceAutoReturnSword then
            pendingRestoreSlot = getBestSwordSlot() or origSlot
            pendingRestoreTick = Controller.tickCount + 1
        end
        if not Cfg.Mace1TickSwap and not followUp then return true end
    end
    if Cfg.MaceFallSpoof then
        state.fallDistance = math.max(state.fallDistance, Cfg.MaceSpoofHeight)
        state.onGround = false
        state.gliding = false
    end
    if Cfg.MaceSilentAim then
        if savedYaw == nil then savedYaw = Controller.yaw; savedPitch = Controller.pitch end
        Controller.yaw = aimYaw
        Controller.pitch = aimPitch
        K.headNote(aimYaw, aimPitch)
    end
    u116_queue.attacks = 1
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = Controller.look(), target = target})
    end
    lastMaceSmashTick = Controller.tickCount
    if K.playMaceSound then K.playMaceSound() end
    if K.noteMaceHit then K.noteMaceHit(target) end
    return true
end

local function onPreTick(state)
    if not state or not isAlive() then return end

    if pendingRestoreSlot and Controller.tickCount >= pendingRestoreTick and u116_queue then
        if not u116_queue.select and Hands.inv.selected ~= pendingRestoreSlot then
            u116_queue.select = pendingRestoreSlot
        end
        pendingRestoreSlot = nil
    end

    if not Cfg.AutoMace and not elytraTargetId and not K.triTargetId then return end
    local reach = K.reach and K.reach(Config.REACH) or Config.REACH
    local hasMace = getBestMaceSlot(state.fallDistance) ~= nil
    if not hasMace then return end

    if Cfg.MaceElytraDive and state.gliding and state.fallDistance > 2.0 then
        local diveTarget = getClosestTarget(reach + (K.DIVE_LEAD or 2.5), 360)
        if diveTarget then
            if swapChestArmor(false, true) then return end
        end
    end

    local falling = (state.fallDistance > Cfg.MaceMinFall) or Cfg.MaceFallSpoof
    if falling and not state.gliding then
        local maceTarget = getClosestTarget(reach, 360)
        if maceTarget and queueMaceSmash(maceTarget) then return end
    end
end

local function onPostTick()
    if savedYaw ~= nil and savedPitch ~= nil then
        Controller.yaw = savedYaw
        Controller.pitch = savedPitch
        savedYaw, savedPitch = nil, nil
    end
end

table.insert(Controller.beforeTick, 1, onPreTick)
table.insert(Controller.onTick, onPostTick)

K.SHIELD_RELOCK_TICKS = 40
K.lastShieldHitTick = -100
K.shieldLock = {}

local function getShieldBreakSlot()
    return (findHotbarSlot(function(it)
        local def = Items.def(it)
        return def and def.disablesShield == true
    end))
end

-- Stun slam | called from queueMaceSmash, so it covers AutoMace and the Ely chain and has no setting of its own
K.STUN_GAP = 0.1
K.slam = nil

function K.stunSlamStart(target)
    if not target or not target.model or not u116_queue then return false end
    if target.model:GetAttribute("Using") ~= "shield" then return false end
    if (K.shieldLock[target.id] or 0) > Controller.tickCount then return false end
    local axeSlot = getShieldBreakSlot()
    local eye = Controller.eye()
    if not axeSlot or not eye then return false end
    local _, aimYaw, aimPitch = getBestAimPointAndAngles(eye, target)
    if Hands.using and Hands.using.kind == "shield" then pcall(Hands.stopUsing, false) end
    if Hands.inv.selected ~= axeSlot then u116_queue.select = axeSlot end
    if savedYaw == nil then
        savedYaw = Controller.yaw
        savedPitch = Controller.pitch
    end
    Controller.yaw = aimYaw
    Controller.pitch = aimPitch
    K.headNote(aimYaw, aimPitch)
    u116_queue.attacks = 1
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = Controller.look(), target = target})
    end
    K.lastShieldHitTick = Controller.tickCount
    K.shieldLock[target.id] = Controller.tickCount + K.SHIELD_RELOCK_TICKS
    K.slam = {at = os.clock() + K.STUN_GAP, started = os.clock()}
    return true
end

local function onShieldTick(state)
    if not Cfg.ShieldBreaker or not state or not isAlive() or not u116_queue then return end
    if Controller.tickCount - K.lastShieldHitTick < 8 then return end
    if lastMaceSmashTick == Controller.tickCount or u116_queue.attacks > 0 or u116_queue.select then return end
    local target = getClosestTarget(Config.REACH, 360)
    if not target or not target.model then return end
    if target.model:GetAttribute("Using") ~= "shield" then return end
    if (K.shieldLock[target.id] or 0) > Controller.tickCount then return end
    local axeSlot = getShieldBreakSlot()
    local eye = Controller.eye()
    if not axeSlot or not eye then return end
    local _, aimYaw, aimPitch = getBestAimPointAndAngles(eye, target)
    local origSlot = Hands.inv.selected
    if Hands.using and Hands.using.kind == "shield" then pcall(Hands.stopUsing, false) end
    -- after the axe: mace only while AutoMace or the Ely chain is running, otherwise the sword as before
    local maceMode = Cfg.AutoMace or elytraTargetId ~= nil or K.triTargetId ~= nil
    local followSlot = getBestSwordSlot() or origSlot
    if maceMode then followSlot = getBestMaceSlot(state.fallDistance) or followSlot end
    if axeSlot ~= origSlot then
        u116_queue.select = axeSlot
        pendingRestoreSlot = followSlot
        pendingRestoreTick = Controller.tickCount + 1
    elseif maceMode and followSlot ~= axeSlot then
        pendingRestoreSlot = followSlot
        pendingRestoreTick = Controller.tickCount + 1
    end
    if savedYaw == nil then
        savedYaw = Controller.yaw
        savedPitch = Controller.pitch
    end
    Controller.yaw = aimYaw
    Controller.pitch = aimPitch
    K.headNote(aimYaw, aimPitch)
    u116_queue.attacks = 1
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = Controller.look(), target = target})
    end
    K.lastShieldHitTick = Controller.tickCount
    K.shieldLock[target.id] = Controller.tickCount + K.SHIELD_RELOCK_TICKS
end


local EL = {
    height = 14,
    maxRockets = 2,
    swapRange = 16,
    climbPitch = math.rad(60),
    pickRange = 200,
    pickCone = 20,
    aimRocketsMax = 2,
    turnScreen = true,
    lastJump = -100,
    lastFirework = -100,
    swapTick = nil,
    rockets = 0,
    mark = -1,
    feet = nil,
    trackTick = nil,
    vel = Vector3.new(0, 0, 0),
    phase = "launch",
    flipTick = nil,
    aimRockets = 0,
}

-- Head Turn | silent aim never moves the screen, it turns the head. Every silent look is noted here. For K.headHold ticks after
-- it, then a K.headFade tick blend back to your real look, the "l" field of Net.state (the look the game replicates for other
-- players' head and pitch) carries the noted look instead of the real one. Camera, movement and attack packets are untouched:
-- they read Controller.yaw and Controller.pitch, which are restored every tick. Your own third-person head is not changed.
K.headOn = true
K.headHold = 10
K.headFade = 6
K.headSelf = true
K.head = nil
K.headDead = false

function K.headNote(yaw, pitch)
    if not K.headOn then return end
    K.head = {look = CFrame.fromEulerAnglesYXZ(pitch, yaw, 0).LookVector, yaw = yaw, pitch = pitch, tick = Controller.tickCount}
end

function K.headWeight()
    local h = K.head
    if not h then return 0 end
    local age = Controller.tickCount - h.tick
    if age <= K.headHold then return 1 end
    local f = (age - K.headHold) / math.max(K.headFade, 1)
    if f >= 1 then
        K.head = nil
        return 0
    end
    return 1 - f
end

K.netStateOrig = Net.state
K.netStateHook = function(p)
    if K.smallHit and not K.unloaded and type(p) == "table" then p.spin = math.max(p.spin or 0, 2) end
    local h = K.head
    if K.headOn and not K.headDead and h and type(p) == "table" and typeof(p.l) == "Vector3" and h.tick ~= Controller.tickCount then
        local w = K.headWeight()
        if w > 0 then
            local mixed = p.l:Lerp(h.look, w)
            if mixed.Magnitude > 1e-3 then p.l = mixed.Unit end
        end
    end
    return K.netStateOrig(p)
end
Net.state = K.netStateHook

-- Head Turn on your own rig | the game poses your head from Controller.pitch and the yaw of your root part. Right after the
-- game's step (priority Last) the pitch and root yaw are swapped for the head look, right before the next one (priority First)
-- the real pitch goes back, so the camera, input and ticks never read the head look. Root yaw only moves the head: the body
-- follows it only past the game's own 50 degree head limit.
K.headSwapped = false
K.headRealPitch = 0

function K.headAngle(a, b)
    return (b - a + math.pi) % (2 * math.pi) - math.pi
end

function K.headVisualSet()
    if K.unloaded or not K.headOn or not K.headSelf then return end
    local h = K.head
    if not h or not h.yaw then return end
    local w = K.headWeight()
    if w <= 0 then return end
    local realYaw = Controller.yaw
    K.headRealPitch = Controller.pitch
    Controller.pitch = K.headRealPitch + (h.pitch - K.headRealPitch) * w
    K.headSwapped = true
    local char = LP.Character
    local root = char and char.PrimaryPart
    if root then
        local ang = realYaw + K.headAngle(realYaw, h.yaw) * w
        root.CFrame = CFrame.new(root.Position) * CFrame.fromEulerAnglesYXZ(0, ang, 0)
    end
end

function K.headVisualRestore()
    if K.headSwapped then
        Controller.pitch = K.headRealPitch
        K.headSwapped = false
    end
end

game:GetService("RunService"):BindToRenderStep("ManeHeadRestore", Enum.RenderPriority.First.Value, K.headVisualRestore)
game:GetService("RunService"):BindToRenderStep("ManeHeadSet", Enum.RenderPriority.Last.Value, K.headVisualSet)

local function silentLook(yaw, pitch)
    if savedYaw == nil then
        savedYaw = Controller.yaw
        savedPitch = Controller.pitch
    end
    Controller.yaw = yaw
    Controller.pitch = pitch
    K.headNote(yaw, pitch)
end

local function findTargetById(id)
    for _, t in ipairs(World.targets()) do
        if t.id == id then return t end
    end
    return nil
end

local function pulseJump()
    Input.setVirtual("jump", true)
    task.delay(0.06, function() Input.setVirtual("jump", false) end)
end

local function getFireworkSlot()
    return (findHotbarSlot(function(it)
        local def = Items.def(it)
        return def and def.kind == "firework"
    end))
end

local function chainLook(yaw, pitch)
    if EL.turnScreen then
        Controller.yaw = yaw
        Controller.pitch = pitch
    else
        silentLook(yaw, pitch)
    end
end

local function chainFire(tick)
    local fwSlot = getFireworkSlot()
    if K.boostForFireworks and K.boostForFireworks(fwSlot) then
        if K.boostThrust() then
            EL.lastFirework = tick
            return true
        end
        return false
    end
    if not fwSlot then return false end
    local prev = Hands.inv.selected
    if prev ~= fwSlot then
        u116_queue.select = fwSlot
        pendingRestoreSlot = prev
        pendingRestoreTick = tick + 1
    end
    u116_queue.uses = (u116_queue.uses or 0) + 1
    EL.lastFirework = tick
    return true
end

local function resetChainCycle()
    EL.rockets = 0
    EL.aimRockets = 0
    EL.phase = "launch"
    EL.flipTick = nil
    EL.swapTick = nil
end

local function onElytraChainTick(state)
    if not elytraTargetId or not state or not isAlive() or not u116_queue then return end
    local target = findTargetById(elytraTargetId)
    if not target then
        stopElytraChain()
        return
    end
    local tick = Controller.tickCount
    if EL.feet and EL.trackTick and tick > EL.trackTick then
        EL.vel = EL.vel:Lerp((target.feet - EL.feet) / (tick - EL.trackTick), 0.5)
    end
    EL.feet, EL.trackTick = target.feet, tick
    if getBestMaceSlot(state.fallDistance) == nil then return end
    if EL.mark ~= lastMaceSmashTick then
        EL.mark = lastMaceSmashTick
        resetChainCycle()
    end
    if state.onGround and EL.phase ~= "launch" then resetChainCycle() end
    local sinceSmash = tick - lastMaceSmashTick
    if sinceSmash < 4 then return end

    local dx, dz = target.feet.X - state.pos.X, target.feet.Z - state.pos.Z
    local hdist = math.sqrt(dx * dx + dz * dz)
    local height = state.pos.Y - target.feet.Y
    local dist3 = math.sqrt(hdist * hdist + height * height)
    local predicted = target.feet + Vector3.new(EL.vel.X, 0, EL.vel.Z) * math.clamp(dist3 / 2, 0, 15)
    local headYaw = math.atan2(-(predicted.X - state.pos.X), -(predicted.Z - state.pos.Z))
    local aimYaw, aimPitch = headYaw, 0
    local eye = Controller.eye()
    if eye then
        local _, ay, ap = getBestAimPointAndAngles(eye, {feet = predicted, width = target.width, height = target.height})
        aimYaw, aimPitch = ay, ap
    end
    local chest = Hands.inv.armor and Hands.inv.armor.chest
    local wearingElytra = chest ~= nil and chest.id == "elytra"
    local rocketActive = (state.rocketTicks or 0) > 0

    if EL.phase == "launch" then
        if not wearingElytra then
            if not state.gliding then swapChestArmor(true, false) end
            return
        end
        chainLook(headYaw, math.rad(70))
        if state.gliding then
            EL.phase = "climb"
            return
        end
        if tick - EL.lastJump >= 6 then
            pulseJump()
            EL.lastJump = tick
        end
        return
    end

    if EL.phase == "climb" then
        if not state.gliding then
            EL.phase = "launch"
            return
        end
        chainLook(headYaw, EL.climbPitch)
        local spent = EL.rockets >= EL.maxRockets
        if not rocketActive and not spent and state.vel.Y < 0.5 and tick - EL.lastFirework >= 8 then
            if chainFire(tick) then EL.rockets = EL.rockets + 1 end
        end
        if height >= EL.height or (spent and not rocketActive and state.vel.Y <= 0) then
            EL.phase = "flip"
            EL.flipTick = nil
        end
        return
    end

    if EL.phase == "flip" then
        if not EL.flipTick then
            if swapChestArmor(false, false) then EL.flipTick = tick end
            return
        end
        if tick - EL.flipTick >= 5 and swapChestArmor(true, false) then
            EL.phase = "aim"
        end
        return
    end

    if EL.phase == "aim" then
        chainLook(aimYaw, aimPitch)
        if dist3 <= K.STRIKE_RANGE then K.govern(state, K.STRIKE_CAP) end
        if not wearingElytra then
            swapChestArmor(true, false)
            return
        end
        if not state.gliding then
            if tick - EL.lastJump >= 4 then
                pulseJump()
                EL.lastJump = tick
            end
            return
        end
        if not rocketActive and dist3 > K.STRIKE_RANGE and EL.aimRockets < EL.aimRocketsMax and tick - EL.lastFirework >= 8 then
            if chainFire(tick) then EL.aimRockets = EL.aimRockets + 1 end
        end
        if dist3 <= EL.swapRange then EL.phase = "strike" end
        return
    end

    chainLook(aimYaw, aimPitch)
    if dist3 <= K.STRIKE_RANGE then K.govern(state, K.STRIKE_CAP) end
    if dist3 > EL.swapRange + 12 then
        EL.phase = "aim"
        return
    end
    if state.gliding and wearingElytra and not rocketActive and dist3 > K.STRIKE_RANGE and EL.aimRockets < EL.aimRocketsMax and tick - EL.lastFirework >= 8 then
        if chainFire(tick) then EL.aimRockets = EL.aimRockets + 1 end
    end
    if wearingElytra and swapChestArmor(false, false) then EL.swapTick = tick end
    if state.gliding and EL.swapTick and tick - EL.swapTick >= 6 then
        state.gliding = false
        EL.swapTick = nil
    end
end

table.insert(Controller.beforeTick, 2, onShieldTick)
table.insert(Controller.beforeTick, 3, onElytraChainTick)

-- LUNGE
local function findSlot(itemId)
    local inv = Hands.inv
    if not inv or not inv.hotbar then return nil end
    for i = 1, 9 do
        local item = inv.hotbar[i]
        if item and (item.id or item.item or item.name) == itemId then return i end
    end
    return nil
end

-- "Wind Charge", "wind-charge" and "wind_charge" all become wind_charge
function K.normalizeItemId(text)
    local id = tostring(text or ""):lower()
    id = id:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[%s%-]+", "_")
    return id
end

local function doLunge()
    if K.lunge_debounce or not isAlive() then return end
    K.lunge_debounce = true
    local windSlot = findSlot(K.windcharge_id)
    local spearSlot = findSlot(K.spear_id)
    if windSlot and spearSlot then
        pcall(function()
            Hands.select(spearSlot)
            Input.setVirtual("attack", true)
            Input.setVirtual("attack", false)
            if K.lungeFx then K.lungeFx() end
            task.wait(K.lunge_speed)
            Hands.select(windSlot)
        end)
    elseif K.notifyFn then
        K.notifyFn("Lunge", "Hotbar needs " .. K.windcharge_id .. " and " .. K.spear_id)
    end
    K.lunge_debounce = false
end

local ROLE = {
    roles = {
        ilovemydadaphone = {key = "moderator", text = "Moderator"},
        alexthelion608 = {key = "headmod", text = "Head Moderator"},
        rip_light110311 = {key = "admin", text = "Administrator"},
        manepouh = {key = "owner", text = "Owner"},
        manepough = {key = "owner", text = "Owner"},
        vurii = {key = "friend", text = "[nether kingdom [Friend]]", textColor = Color3.fromRGB(0, 0, 0)},
    },
    colors = {
        moderator = Color3.fromRGB(255, 150, 30),
        headmod = Color3.fromRGB(230, 40, 40),
        admin = Color3.fromRGB(50, 110, 255),
        owner = Color3.fromRGB(255, 204, 51),
        friend = Color3.fromRGB(220, 30, 30),
    },
    url = "",
    alive = true,
    tags = {},
}

function ROLE.of(player)
    return ROLE.roles[player.Name:lower()] or ROLE.roles[player.DisplayName:lower()]
end

function ROLE.isOwner()
    local r = ROLE.roles[LP.Name:lower()]
    return r ~= nil and r.key == "owner"
end

function ROLE.pill(parent, role, order)
    local tag = Instance.new("TextLabel")
    tag.Size = UDim2.new(0, 0, 0, 20)
    tag.AutomaticSize = Enum.AutomaticSize.X
    tag.BackgroundColor3 = ROLE.colors[role.key]
    tag.TextColor3 = role.textColor or Color3.fromRGB(255, 255, 255)
    tag.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
    tag.TextStrokeTransparency = role.textColor and 1 or 0.4
    tag.Font = Enum.Font.GothamBold
    tag.TextSize = 13
    tag.Text = role.text
    tag.LayoutOrder = order
    tag.Parent = parent
    local tagCorner = Instance.new("UICorner")
    tagCorner.CornerRadius = UDim.new(0, 6)
    tagCorner.Parent = tag
    local tagPad = Instance.new("UIPadding")
    tagPad.PaddingLeft = UDim.new(0, 8)
    tagPad.PaddingRight = UDim.new(0, 8)
    tagPad.Parent = tag
    return tag
end

function ROLE.apply(tbl)
    for key, hex in pairs(tbl) do
        if type(hex) == "string" and ROLE.colors[key] then
            local ok, c = pcall(Color3.fromHex, hex)
            if ok then ROLE.colors[key] = c end
        end
    end
end

local ARMOR_SLOTS = {"head", "chest", "legs", "feet"}
local EspHttp = game:GetService("HttpService")
local okIcons, Icons = pcall(resolveModule, Client, "UI.Framework.Icons")
if not okIcons then Icons = nil end

local espGui = Instance.new("ScreenGui")
espGui.Name = "ManeEspGui"
espGui.ResetOnSpawn = false
espGui.IgnoreGuiInset = true
espGui.DisplayOrder = 5
espGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
espGui.Parent = LP:WaitForChild("PlayerGui")

local espEnabled = false
local activeESP = {}
local espParts = {}

local function decodeStack(raw)
    if type(raw) ~= "string" or raw == "" then return nil end
    local ok, value = pcall(EspHttp.JSONDecode, EspHttp, raw)
    if ok and type(value) == "table" then return value end
    return nil
end

local function removeESP(player)
    local holder = activeESP[player]
    if holder then holder:Destroy() end
    activeESP[player] = nil
    espParts[player] = nil
end

local function espLine(parent, order, size, bold)
    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, 0, 0, size + 4)
    label.BackgroundTransparency = 1
    label.TextColor3 = Color3.fromRGB(255, 255, 255)
    label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
    label.TextStrokeTransparency = 0.2
    label.TextSize = size
    label.Font = bold and Enum.Font.GothamBold or Enum.Font.GothamMedium
    label.RichText = true
    label.Text = ""
    label.LayoutOrder = order
    label.Parent = parent
    return label
end

local function makeSlot(parent, order, size, alwaysShow)
    size = size or 28
    local slot = Instance.new("Frame")
    slot.Size = UDim2.new(0, size, 0, size + 6)
    slot.BackgroundColor3 = Color3.fromRGB(80, 160, 255)
    slot.BackgroundTransparency = 1
    slot.BorderSizePixel = 0
    slot.LayoutOrder = order
    slot.Visible = alwaysShow == true
    slot.Parent = parent
    local iconBox = Instance.new("Frame")
    iconBox.Size = UDim2.new(0, size, 0, size)
    iconBox.BackgroundColor3 = Color3.fromRGB(20, 20, 24)
    iconBox.BackgroundTransparency = 0.35
    iconBox.BorderSizePixel = 0
    iconBox.ZIndex = 3
    iconBox.Parent = slot
    local boxCorner = Instance.new("UICorner")
    boxCorner.CornerRadius = UDim.new(0, 4)
    boxCorner.Parent = iconBox
    local barBack = Instance.new("Frame")
    barBack.Position = UDim2.new(0, 2, 0, size + 2)
    barBack.Size = UDim2.new(1, -4, 0, 3)
    barBack.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    barBack.BorderSizePixel = 0
    barBack.Visible = false
    barBack.Parent = slot
    local barFill = Instance.new("Frame")
    barFill.Size = UDim2.new(1, 0, 1, 0)
    barFill.BackgroundColor3 = Color3.fromRGB(85, 255, 85)
    barFill.BorderSizePixel = 0
    barFill.Parent = barBack
    return {slot = slot, iconBox = iconBox, barBack = barBack, barFill = barFill, key = nil, alwaysShow = alwaysShow}
end

local function setSlot(slotData, stack)
    local key = ""
    if type(stack) == "table" and stack.id then
        key = tostring(stack.id) .. "|" .. tostring(stack.dmg) .. "|" .. tostring(stack.count)
    end
    if slotData.key == key then return end
    slotData.key = key
    for _, child in ipairs(slotData.iconBox:GetChildren()) do
        if not child:IsA("UICorner") then child:Destroy() end
    end
    if key == "" then
        slotData.slot.Visible = slotData.alwaysShow == true
        slotData.barBack.Visible = false
        return
    end
    slotData.slot.Visible = true
    local drawn = false
    if Icons then
        local view = table.clone(stack)
        view.ench = view.ench or {}
        view.dmg = nil
        drawn = pcall(Icons.fill, slotData.iconBox, view, {ZIndex = 3})
    end
    if not drawn then
        local fallback = Instance.new("TextLabel")
        fallback.Size = UDim2.new(1, 0, 1, 0)
        fallback.BackgroundTransparency = 1
        fallback.Font = Enum.Font.GothamBold
        fallback.TextSize = 9
        fallback.TextColor3 = Color3.fromRGB(255, 255, 255)
        fallback.TextStrokeTransparency = 0.3
        fallback.ZIndex = 4
        fallback.Text = tostring(stack.id):sub(1, 4)
        fallback.Parent = slotData.iconBox
    end
    local okDur, left, max = pcall(Items.durabilityLeft, stack)
    if okDur and left and max and max > 0 then
        local ratio = math.clamp(left / max, 0, 1)
        slotData.barFill.Size = UDim2.new(ratio, 0, 1, 0)
        slotData.barFill.BackgroundColor3 = Color3.fromHSV(ratio / 3, 1, 1)
        slotData.barBack.Visible = true
    else
        slotData.barBack.Visible = false
    end
end

local function createESP(player)
    removeESP(player)
    if player == LP then return end
    local char = player.Character
    if not char then return end
    local head = char:FindFirstChild("Head")
    if not head then return end

    local holder = Instance.new("Frame")
    holder.Name = "EspHolder"
    holder.AnchorPoint = Vector2.new(0.5, 1)
    holder.Size = UDim2.new(0, 300, 0, 110)
    holder.BackgroundTransparency = 1
    holder.Visible = false
    holder.Parent = espGui
    local scale = Instance.new("UIScale")
    scale.Parent = holder

    local stack = Instance.new("Frame")
    stack.Size = UDim2.new(1, 0, 1, 0)
    stack.BackgroundTransparency = 1
    stack.Parent = holder
    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
    layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
    layout.Padding = UDim.new(0, 2)
    layout.Parent = stack

    local role = ROLE.of(player)
    local rolePill = nil
    if role then rolePill = ROLE.pill(stack, role, 1) end

    local heartsRow = Instance.new("Frame")
    heartsRow.Size = UDim2.new(1, 0, 0, 14)
    heartsRow.BackgroundTransparency = 1
    heartsRow.LayoutOrder = 2
    heartsRow.Parent = stack
    local heartsLayout = Instance.new("UIListLayout")
    heartsLayout.FillDirection = Enum.FillDirection.Horizontal
    heartsLayout.SortOrder = Enum.SortOrder.LayoutOrder
    heartsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
    heartsLayout.Parent = heartsRow
    local hearts = {}
    local heartRed = Color3.fromRGB(255, 59, 59)
    local heartBlack = Color3.fromRGB(0, 0, 0)
    for i = 1, 10 do
        local h = Instance.new("TextLabel")
        h.Size = UDim2.new(0, 13, 0, 14)
        h.BackgroundTransparency = 1
        h.Font = Enum.Font.GothamBold
        h.TextSize = 14
        h.Text = "\u{2665}"
        h.TextColor3 = heartBlack
        h.TextStrokeColor3 = Color3.fromRGB(110, 110, 110)
        h.TextStrokeTransparency = 0.3
        h.LayoutOrder = i
        h.Parent = heartsRow
        local grad = Instance.new("UIGradient")
        grad.Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, heartRed),
            ColorSequenceKeypoint.new(0.5, heartRed),
            ColorSequenceKeypoint.new(0.501, heartBlack),
            ColorSequenceKeypoint.new(1, heartBlack),
        })
        grad.Enabled = false
        grad.Parent = h
        hearts[i] = {label = h, grad = grad}
    end

    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, 0, 0, 34)
    row.BackgroundTransparency = 1
    row.LayoutOrder = 3
    row.Parent = stack
    local rowLayout = Instance.new("UIListLayout")
    rowLayout.FillDirection = Enum.FillDirection.Horizontal
    rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
    rowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
    rowLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
    rowLayout.Padding = UDim.new(0, 3)
    rowLayout.Parent = row

    local nameLabel = espLine(stack, 4, 14, true)
    local wantedLabel = espLine(stack, 5, 13, true)

    activeESP[player] = holder
    espParts[player] = {
        head = head,
        scale = scale,
        nameLabel = nameLabel,
        wantedLabel = wantedLabel,
        role = role,
        rolePill = rolePill,
        heartsRow = heartsRow,
        hearts = hearts,
        slots = {
            off = makeSlot(row, 1),
            head = makeSlot(row, 2),
            chest = makeSlot(row, 3),
            legs = makeSlot(row, 4),
            feet = makeSlot(row, 5),
            held = makeSlot(row, 6),
        },
    }
end

local function setHearts(parts, hp)
    if type(hp) ~= "number" then
        parts.heartsRow.Visible = false
        return
    end
    parts.heartsRow.Visible = true
    for i = 1, 10 do
        local h = parts.hearts[i]
        if hp >= i * 2 then
            h.grad.Enabled = false
            h.label.TextColor3 = Color3.fromRGB(255, 59, 59)
            h.label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
        elseif hp >= i * 2 - 1 then
            h.label.TextColor3 = Color3.fromRGB(255, 255, 255)
            h.grad.Enabled = true
            h.label.TextStrokeColor3 = Color3.fromRGB(110, 110, 110)
        else
            h.grad.Enabled = false
            h.label.TextColor3 = Color3.fromRGB(0, 0, 0)
            h.label.TextStrokeColor3 = Color3.fromRGB(110, 110, 110)
        end
    end
end

local ESPK = {t = 0, map = {}}

local function espKill(char, parts, hp, absorb)
    local state = Controller.state
    if type(hp) ~= "number" or not state then return false end
    local now = os.clock()
    if now - ESPK.t > 0.2 then
        ESPK.t = now
        ESPK.map = {}
        for _, t in ipairs(World.targets()) do ESPK.map[t.model] = t end
    end
    local target = ESPK.map[char]
    if not target then return false end
    local mace = nil
    for i = 1, 9 do
        local it = Hands.inv.hotbar[i]
        if it and it.id == "mace" then
            mace = it
            break
        end
    end
    if not mace then return false end
    local fall = math.max(state.fallDistance, state.pos.Y - target.feet.Y)
    if fall <= Combat.SMASH_MIN_FALL then return false end
    local ok, dmg = pcall(function()
        local def = Items.def(mace)
        local raw = (def.damage or 6) + Combat.maceBonus(fall, Items.ench(mace, "density"))
        local armor, toughness, _, blast = Combat.armorTotals(parts.armorTable or {})
        return Combat.afterArmor(raw, armor, toughness, blast)
    end)
    return ok and type(dmg) == "number" and dmg >= hp + absorb
end

local function updateESPData(player, char, parts, blocks)
    if parts.rolePill then parts.rolePill.BackgroundColor3 = ROLE.colors[parts.role.key] end
    local armorRaw = char:GetAttribute("Armor")
    if armorRaw ~= parts.armorRaw then
        parts.armorRaw = armorRaw
        parts.armorTable = decodeStack(armorRaw) or {}
        for _, slot in ipairs(ARMOR_SLOTS) do
            setSlot(parts.slots[slot], parts.armorTable[slot])
        end
    end
    local hp = char:GetAttribute("Health")
    local absorb = char:GetAttribute("Absorption") or 0
    local kill = espKill(char, parts, hp, absorb)
    if hp ~= parts.hp or absorb ~= parts.absorb or blocks ~= parts.blocks or kill ~= parts.kill then
        parts.hp, parts.absorb, parts.blocks, parts.kill = hp, absorb, blocks, kill
        setHearts(parts, hp)
        local text = char:GetAttribute("DisplayName") or player.Name
        if type(hp) == "number" then
            local ratio = math.clamp(hp / 20, 0, 1)
            local color = Color3.fromRGB(255, 85, 85):Lerp(Color3.fromRGB(85, 255, 85), ratio)
            text = text .. string.format(' <font color="#%s">\u{2665} %s</font>', color:ToHex(), tostring(math.floor(hp * 10 + 0.5) / 10))
            if absorb > 0 then
                text = text .. string.format(' <font color="#ffaa00">+%s</font>', tostring(math.floor(absorb * 10 + 0.5) / 10))
            end
        end
        if blocks then
            text = text .. ' <font color="#55ffff">[' .. blocks .. 'm]</font>'
        end
        if kill then
            text = text .. ' <font color="#ff4040">KILL</font>'
        end
        parts.nameLabel.Text = text
    end
    local heldRaw = char:GetAttribute("Held")
    if heldRaw ~= parts.heldRaw then
        parts.heldRaw = heldRaw
        setSlot(parts.slots.held, decodeStack(heldRaw))
    end
    local offRaw = char:GetAttribute("Offhand")
    if offRaw ~= parts.offRaw then
        parts.offRaw = offRaw
        setSlot(parts.slots.off, decodeStack(offRaw))
    end
end

track(Players.PlayerRemoving:Connect(removeESP))

track(RunService.RenderStepped:Connect(function()
    if not espEnabled then
        for p in pairs(activeESP) do removeESP(p) end
        return
    end
    local cam = workspace.CurrentCamera
    local myChar = LP.Character
    local myRoot = myChar and (myChar.PrimaryPart or myChar:FindFirstChild("HumanoidRootPart"))
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LP then
            local char = player.Character
            local head = char and char:FindFirstChild("Head")
            local holder = activeESP[player]
            local parts = espParts[player]
            if head and (not holder or parts.head ~= head or not holder.Parent) then
                createESP(player)
                holder = activeESP[player]
                parts = espParts[player]
            elseif not head and holder then
                removeESP(player)
                holder = nil
            end
            if holder then
                local root = char.PrimaryPart or char:FindFirstChild("HumanoidRootPart")
                local on = char:GetAttribute("Alive") ~= false
                local blocks = nil
                local studs = nil
                if on and myRoot and root then
                    studs = (root.Position - myRoot.Position).Magnitude
                    on = studs <= 500
                    blocks = math.floor(studs / Config.BLOCK + 0.5)
                end
                if on then updateESPData(player, char, parts, blocks) end
                if on and cam then
                    local screen, visible = cam:WorldToViewportPoint(head.Position + Vector3.new(0, 1.3, 0))
                    on = visible and screen.Z > 0
                    if on then
                        holder.Position = UDim2.fromOffset(screen.X, screen.Y)
                        parts.scale.Scale = math.clamp(70 / math.max(studs or 70, 1), 0.6, 1)
                    end
                end
                holder.Visible = on
            end
        end
    end
end))

-- WINDUI | replaced by ManeUI, the luaui skin with the same call surface
local WindUI = (function()
-- ManeUI | luaui skin with the WindUI call surface maneshub already uses
-- supported: CreateWindow, Window:Tab/Dialog/Destroy, Tab:Section/Toggle/Slider/Dropdown/Input/Button/Paragraph/Colorpicker, UI:Notify
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local isMobile = UserInputService.TouchEnabled

local IconsV2
pcall(function()
    IconsV2 = loadstring(game:HttpGet("https://raw.githubusercontent.com/Footagesus/Icons/main/Main-v2.lua"))()
    if IconsV2 and IconsV2.SetIconsType then IconsV2.SetIconsType("lucide") end
end)
local iconAliases = { flask = "flask-conical" }

local Theme = {
    Background   = Color3.fromRGB(0, 0, 0),
    Panel        = Color3.fromRGB(13, 13, 15),
    PanelLight   = Color3.fromRGB(20, 20, 24),
    PanelLighter = Color3.fromRGB(28, 28, 32),
    ActiveTab    = Color3.fromRGB(28, 28, 32),
    Accent       = Color3.fromRGB(255, 255, 255),
    Text         = Color3.fromRGB(255, 255, 255),
    TextDim      = Color3.fromRGB(120, 120, 125),
    TextVeryDim  = Color3.fromRGB(80, 80, 85),
    Border       = Color3.fromRGB(38, 38, 42),
    BorderLight  = Color3.fromRGB(60, 60, 65),
    ToggleOff    = Color3.fromRGB(42, 42, 46),
    Success      = Color3.fromRGB(100, 220, 140),
}

local Fonts = {
    Bold    = Enum.Font.GothamBold,
    Medium  = Enum.Font.GothamMedium,
    Regular = Enum.Font.Gotham,
}

local Spring = TweenInfo.new(0.35, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local Quick  = TweenInfo.new(0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local Snappy = TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local PageTransition = TweenInfo.new(0.3, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

local toastTypes = {
    success = { color = Color3.fromRGB(100, 220, 140), icon = "check",          bg = Color3.fromRGB(12, 28, 18) },
    error   = { color = Color3.fromRGB(235, 80, 80),   icon = "x",              bg = Color3.fromRGB(28, 12, 12) },
    warning = { color = Color3.fromRGB(235, 165, 50),  icon = "alert-triangle", bg = Color3.fromRGB(28, 22, 10) },
    info    = { color = Color3.fromRGB(90, 160, 255),  icon = "info",           bg = Color3.fromRGB(10, 18, 30) },
}

local function mk(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    if parent then o.Parent = parent end
    return o
end

local function corner(o, r)
    return mk("UICorner", { CornerRadius = UDim.new(0, r) }, o)
end

local function stroke(o, color, thickness, transparency)
    return mk("UIStroke", {
        Color = color,
        Thickness = thickness or 1,
        Transparency = transparency or 0,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, o)
end

local function tween(o, info, props)
    TweenService:Create(o, info, props):Play()
end

local function safeCall(cb, ...)
    if type(cb) ~= "function" then return end
    local ok, err = pcall(cb, ...)
    if not ok then warn("[ManeUI] callback error: " .. tostring(err)) end
end

local function setIcon(img, name)
    img.Image = ""
    if type(name) ~= "string" or name == "" then return false end
    if name:find("rbxassetid") then img.Image = name return true end
    if not IconsV2 or not IconsV2.GetIcon then return false end
    local candidates = { name, iconAliases[name] }
    for i = 1, 2 do
        local n = candidates[i]
        if n then
            local ok, r, r2 = pcall(IconsV2.GetIcon, n)
            if ok and r then
                if type(r) == "string" and r ~= "" then
                    img.Image = r
                    if type(r2) == "table" then
                        if r2.ImageRectPosition then img.ImageRectOffset = r2.ImageRectPosition end
                        if r2.ImageRectSize then img.ImageRectSize = r2.ImageRectSize end
                    end
                    return true
                elseif type(r) == "table" then
                    local image = r.Image or r[1]
                    if type(image) == "string" and image ~= "" then
                        img.Image = image
                        local rect = r.ImageRectPosition and r or (type(r[2]) == "table" and r[2] or nil)
                        if rect then
                            if rect.ImageRectPosition then img.ImageRectOffset = rect.ImageRectPosition end
                            if rect.ImageRectSize then img.ImageRectSize = rect.ImageRectSize end
                        end
                        return true
                    end
                end
            end
        end
    end
    return false
end

local UI = { Version = "luaui-skin 1" }

function UI:Notify(o)
    if UI._notify then UI._notify(o) end
end

function UI:CreateWindow(opts)
    opts = type(opts) == "table" and opts or {}
    local winTitle = tostring(opts.Title or "ManeClient")
    local winAuthor = tostring(opts.Author or "")
    local toggleKey = opts.ToggleKey or Enum.KeyCode.RightShift
    local guiName = "ManeClientUI"

    Theme.Accent = Color3.fromRGB(255, 255, 255)

    local conns = {}
    local destroyed = false
    local function track(c)
        conns[#conns + 1] = c
        return c
    end

    -- remove a previous copy
    do
        local hosts = { CoreGui }
        if gethui then
            local ok, h = pcall(gethui)
            if ok and h then hosts[#hosts + 1] = h end
        end
        hosts[#hosts + 1] = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        for _, h in ipairs(hosts) do
            pcall(function()
                local old = h:FindFirstChild(guiName)
                if old then old:Destroy() end
            end)
        end
    end

    local ScreenGui = mk("ScreenGui", {
        Name = guiName,
        ResetOnSpawn = false,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        IgnoreGuiInset = true,
    })
    if gethui then
        pcall(function() ScreenGui.Parent = gethui() end)
    end
    if not ScreenGui.Parent then pcall(function() ScreenGui.Parent = CoreGui end) end
    if not ScreenGui.Parent then ScreenGui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

    local mainSize = UDim2.fromOffset(860, 540)
    local sidebarWidth = 200

    local scaleObj
    if isMobile then
        scaleObj = mk("UIScale", { Scale = 1 }, ScreenGui)
        task.spawn(function()
            local camera = workspace.CurrentCamera
            local function applyScale()
                local vp = camera.ViewportSize
                scaleObj.Scale = math.min(vp.X / 940, vp.Y / 580) * 0.95
            end
            applyScale()
            track(camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyScale))
        end)
    end
    local function curScale()
        return scaleObj and scaleObj.Scale or 1
    end

    ------------------------------------------------------------------ frame + glow
    local GlowWrap = mk("Frame", {
        Name = "GlowWrap",
        Size = UDim2.fromOffset(0, 0),
        Position = UDim2.fromScale(0.5, 0.5),
        AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundTransparency = 1,
    }, ScreenGui)

    local Main = mk("Frame", {
        Name = "Main",
        Size = UDim2.fromOffset(0, 0),
        Position = UDim2.fromScale(0.5, 0.5),
        AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundColor3 = Theme.Background,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        ZIndex = 2,
    }, GlowWrap)
    corner(Main, 14)

    local glow1 = stroke(Main, Theme.Accent, 1, 0.1)

    local glowLayers = {}
    local glowPads = { 3, 7, 13, 22 }
    local glowAlphas = { 0.78, 0.88, 0.93, 0.97 }
    for i, pad in ipairs(glowPads) do
        local f = mk("Frame", {
            Size = UDim2.new(1, pad * 2, 1, pad * 2),
            Position = UDim2.fromScale(0.5, 0.5),
            AnchorPoint = Vector2.new(0.5, 0.5),
            BackgroundColor3 = Theme.Accent,
            BackgroundTransparency = glowAlphas[i],
            BorderSizePixel = 0,
            ZIndex = 1,
        }, GlowWrap)
        corner(f, 14 + pad)
        glowLayers[i] = f
    end

    local openYOffset = 30
    local isOpen = false

    local function setGlowVisible(visible)
        glow1.Transparency = visible and 0.1 or 1
        for i, f in ipairs(glowLayers) do
            f.BackgroundTransparency = visible and glowAlphas[i] or 1
        end
    end

    local FloatBtn -- assigned below

    local function animateOpen()
        isOpen = true
        if FloatBtn then FloatBtn.Visible = false end
        GlowWrap.Visible = true
        GlowWrap.Size = mainSize
        Main.Size = UDim2.fromOffset(0, 0)
        Main.Position = UDim2.new(0.5, 0, 0.5, openYOffset)
        Main.BackgroundTransparency = 1
        setGlowVisible(false)
        tween(Main, Spring, { Size = mainSize, Position = UDim2.fromScale(0.5, 0.5), BackgroundTransparency = 0 })
        task.delay(0.1, function()
            if destroyed or not isOpen then return end
            tween(glow1, Quick, { Transparency = 0.1 })
            for i, f in ipairs(glowLayers) do
                tween(f, Quick, { BackgroundTransparency = glowAlphas[i] })
            end
        end)
    end

    local function animateClose(cb)
        isOpen = false
        tween(glow1, Quick, { Transparency = 1 })
        for _, f in ipairs(glowLayers) do
            tween(f, Quick, { BackgroundTransparency = 1 })
        end
        tween(Main, Spring, {
            Size = UDim2.fromOffset(0, 0),
            Position = UDim2.new(0.5, 0, 0.5, openYOffset),
            BackgroundTransparency = 1,
        })
        task.delay(0.35, function()
            if destroyed or isOpen then return end
            GlowWrap.Visible = false
            Main.Position = UDim2.fromScale(0.5, 0.5)
            Main.BackgroundTransparency = 0
            if cb then cb() end
        end)
    end

    task.spawn(function()
        local sine = TweenInfo.new(2.2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
        while not destroyed and Main.Parent do
            if isOpen then
                tween(glow1, sine, { Transparency = 0.45 })
                tween(glowLayers[1], sine, { BackgroundTransparency = 0.88 })
            end
            task.wait(2.2)
            if isOpen then
                tween(glow1, sine, { Transparency = 0.0 })
                tween(glowLayers[1], sine, { BackgroundTransparency = 0.70 })
            end
            task.wait(2.2)
        end
    end)

    ------------------------------------------------------------------ sidebar
    local Sidebar = mk("Frame", {
        Size = UDim2.new(0, sidebarWidth, 1, 0),
        BackgroundColor3 = Theme.Background,
        BorderSizePixel = 0,
    }, Main)
    corner(Sidebar, 14)

    local SideDivider = mk("Frame", {
        Size = UDim2.new(0, 1, 1, -30),
        Position = UDim2.new(1, -1, 0, 15),
        BackgroundColor3 = Theme.Border,
        BorderSizePixel = 0,
    }, Sidebar)
    mk("UIGradient", {
        Rotation = 90,
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1),
            NumberSequenceKeypoint.new(0.5, 0),
            NumberSequenceKeypoint.new(1, 1),
        }),
    }, SideDivider)

    local Header = mk("Frame", { Size = UDim2.new(1, 0, 0, 84), BackgroundTransparency = 1 }, Sidebar)
    local logoX = 22
    if opts.Icon then
        local logoIcon = mk("ImageLabel", {
            Size = UDim2.fromOffset(26, 26),
            Position = UDim2.fromOffset(22, 23),
            BackgroundTransparency = 1,
            ImageColor3 = Theme.Accent,
        }, Header)
        if setIcon(logoIcon, opts.Icon) then logoX = 56 else logoIcon:Destroy() end
    end
    mk("TextLabel", {
        Size = UDim2.new(1, -logoX, 0, 44),
        Position = UDim2.fromOffset(logoX, 14),
        BackgroundTransparency = 1,
        Text = winTitle,
        Font = Fonts.Bold,
        TextSize = logoX > 22 and 22 or 26,
        TextColor3 = Theme.Accent,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, Header)
    mk("TextLabel", {
        Size = UDim2.new(1, -logoX, 0, 12),
        Position = UDim2.fromOffset(logoX, 58),
        BackgroundTransparency = 1,
        Text = winAuthor ~= "" and ("BY " .. winAuthor:upper()) or "",
        Font = Fonts.Medium,
        TextSize = 9,
        TextColor3 = Theme.TextVeryDim,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, Header)

    local SearchWrap = mk("Frame", {
        Size = UDim2.new(1, -24, 0, 30),
        Position = UDim2.fromOffset(12, 90),
        BackgroundColor3 = Theme.PanelLight,
        BorderSizePixel = 0,
    }, Sidebar)
    corner(SearchWrap, 8)
    local swStroke = stroke(SearchWrap, Theme.Border)
    local searchIcon = mk("ImageLabel", {
        Size = UDim2.fromOffset(14, 14),
        Position = UDim2.new(0, 8, 0.5, -7),
        BackgroundTransparency = 1,
        ImageColor3 = Theme.TextDim,
    }, SearchWrap)
    setIcon(searchIcon, "search")
    local searchInput = mk("TextBox", {
        Size = UDim2.new(1, -32, 1, 0),
        Position = UDim2.fromOffset(26, 0),
        BackgroundTransparency = 1,
        Text = "",
        PlaceholderText = "Search tabs...",
        PlaceholderColor3 = Theme.TextVeryDim,
        Font = Fonts.Regular,
        TextSize = 12,
        TextColor3 = Theme.Text,
        TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false,
    }, SearchWrap)
    track(searchInput.Focused:Connect(function() tween(swStroke, Quick, { Color = Theme.BorderLight }) end))
    track(searchInput.FocusLost:Connect(function() tween(swStroke, Quick, { Color = Theme.Border }) end))

    local NavContainer = mk("ScrollingFrame", {
        Size = UDim2.new(1, 0, 1, -132),
        Position = UDim2.fromOffset(0, 128),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 0,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, Sidebar)
    mk("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, NavContainer)
    mk("UIPadding", {
        PaddingLeft = UDim.new(0, 12),
        PaddingRight = UDim.new(0, 12),
        PaddingBottom = UDim.new(0, 20),
    }, NavContainer)

    ------------------------------------------------------------------ content
    local Content = mk("Frame", {
        Size = UDim2.new(1, -sidebarWidth, 1, 0),
        Position = UDim2.new(0, sidebarWidth, 0, 0),
        BackgroundTransparency = 1,
        ClipsDescendants = true,
    }, Main)

    local StatusBar = mk("Frame", {
        Name = "StatusBar",
        Size = UDim2.new(1, 0, 0, 22),
        Position = UDim2.new(0, 0, 1, -22),
        BackgroundColor3 = Theme.Panel,
        BorderSizePixel = 0,
        ZIndex = 6,
    }, Content)
    corner(StatusBar, 14)
    mk("Frame", {
        Size = UDim2.new(1, 0, 0, 1),
        BackgroundColor3 = Theme.Border,
        BorderSizePixel = 0,
        ZIndex = 7,
    }, StatusBar)
    mk("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal,
        VerticalAlignment = Enum.VerticalAlignment.Center,
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, StatusBar)
    mk("UIPadding", { PaddingLeft = UDim.new(0, 10) }, StatusBar)

    local function sbItem(text, width, order)
        return mk("TextLabel", {
            Size = UDim2.new(0, width, 1, 0),
            BackgroundTransparency = 1,
            Text = text,
            Font = Fonts.Regular,
            TextSize = 10,
            TextColor3 = Theme.TextDim,
            TextXAlignment = Enum.TextXAlignment.Left,
            ZIndex = 7,
            LayoutOrder = order,
        }, StatusBar)
    end
    local sbFPS = sbItem("FPS: --", 90, 1)
    local sbPing = sbItem("Ping: --ms", 100, 2)
    local sbPlayers = sbItem("Players: --", 100, 3)
    local sbKey = sbItem("Menu key: " .. toggleKey.Name, 160, 4)

    local TopBar = mk("Frame", { Size = UDim2.new(1, 0, 0, 74), BackgroundTransparency = 1 }, Content)
    local PageTitle = mk("TextLabel", {
        Size = UDim2.new(1, -90, 0, 32),
        Position = UDim2.fromOffset(24, 16),
        BackgroundTransparency = 1,
        Text = "",
        Font = Fonts.Bold,
        TextSize = 24,
        TextColor3 = Theme.Accent,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, TopBar)
    local PageSubtitle = mk("TextLabel", {
        Size = UDim2.new(1, -90, 0, 16),
        Position = UDim2.fromOffset(24, 46),
        BackgroundTransparency = 1,
        Text = "",
        Font = Fonts.Regular,
        TextSize = 12,
        TextColor3 = Theme.TextDim,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, TopBar)

    local CloseBtn = mk("TextButton", {
        Size = UDim2.fromOffset(32, 32),
        Position = UDim2.new(1, -42, 0, 21),
        BackgroundColor3 = Theme.Panel,
        Text = "",
        AutoButtonColor = false,
    }, TopBar)
    corner(CloseBtn, 8)
    stroke(CloseBtn, Theme.Border)
    local closeIcon = mk("ImageLabel", {
        Size = UDim2.fromOffset(14, 14),
        Position = UDim2.new(0.5, -7, 0.5, -7),
        BackgroundTransparency = 1,
        ImageColor3 = Theme.Text,
    }, CloseBtn)
    if not setIcon(closeIcon, "x") then
        closeIcon:Destroy()
        mk("TextLabel", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            Text = "x",
            Font = Fonts.Bold,
            TextSize = 14,
            TextColor3 = Theme.Text,
        }, CloseBtn)
    end
    track(CloseBtn.MouseEnter:Connect(function() tween(CloseBtn, Quick, { BackgroundColor3 = Theme.PanelLight }) end))
    track(CloseBtn.MouseLeave:Connect(function() tween(CloseBtn, Quick, { BackgroundColor3 = Theme.Panel }) end))

    local PageArea = mk("Frame", {
        Size = UDim2.new(1, -30, 1, -108),
        Position = UDim2.fromOffset(15, 80),
        BackgroundTransparency = 1,
        ClipsDescendants = true,
    }, Content)

    ------------------------------------------------------------------ popup layer (dropdown lists, dialogs)
    local popup -- { catcher, list }
    local function closePopup()
        if popup then
            if popup.catcher then popup.catcher:Destroy() end
            if popup.list then popup.list:Destroy() end
            popup = nil
        end
    end

    local function openList(anchor, values, current, pick)
        closePopup()
        if #values == 0 then return end
        local sc = curScale()
        local rel = anchor.AbsolutePosition - Main.AbsolutePosition
        local w = anchor.AbsoluteSize.X / sc
        local h = math.min(#values * 26 + 4, 182)
        local x = rel.X / sc
        local y = (rel.Y + anchor.AbsoluteSize.Y) / sc + 4
        if y + h > mainSize.Y.Offset - 8 then
            y = rel.Y / sc - h - 4
        end
        local catcher = mk("TextButton", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            Text = "",
            AutoButtonColor = false,
            ZIndex = 40,
        }, Main)
        local list = mk("ScrollingFrame", {
            Size = UDim2.fromOffset(w, h),
            Position = UDim2.fromOffset(x, y),
            BackgroundColor3 = Theme.PanelLighter,
            BorderSizePixel = 0,
            ScrollBarThickness = 2,
            ScrollBarImageColor3 = Theme.BorderLight,
            CanvasSize = UDim2.new(0, 0, 0, 0),
            AutomaticCanvasSize = Enum.AutomaticSize.Y,
            ZIndex = 41,
        }, Main)
        corner(list, 6)
        stroke(list, Theme.BorderLight)
        mk("UIPadding", { PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 2) }, list)
        mk("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, list)
        popup = { catcher = catcher, list = list }
        catcher.MouseButton1Click:Connect(closePopup)
        for i, opt in ipairs(values) do
            local isCur = (opt == current)
            local o = mk("TextButton", {
                Size = UDim2.new(1, 0, 0, 26),
                BackgroundColor3 = Theme.Accent,
                BackgroundTransparency = 1,
                Text = "  " .. opt,
                Font = isCur and Fonts.Bold or Fonts.Medium,
                TextSize = 12,
                TextColor3 = Theme.Text,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                AutoButtonColor = false,
                LayoutOrder = i,
            }, list)
            o.MouseEnter:Connect(function() tween(o, Quick, { BackgroundTransparency = 0.85 }) end)
            o.MouseLeave:Connect(function() tween(o, Quick, { BackgroundTransparency = 1 }) end)
            o.MouseButton1Click:Connect(function()
                closePopup()
                pick(opt)
            end)
        end
    end

    ------------------------------------------------------------------ tabs
    local tabs = {}
    local activeTab
    local orderCounters = setmetatable({}, { __mode = "k" })
    local function nextOrder(parent)
        orderCounters[parent] = (orderCounters[parent] or 0) + 1
        return orderCounters[parent]
    end

    local function selectTab(tab)
        if activeTab == tab then return end
        activeTab = tab
        closePopup()
        for _, t in ipairs(tabs) do
            local on = (t == tab)
            t.active = on
            if on then
                t.wrapper.Visible = true
                t.wrapper.Position = UDim2.fromOffset(0, 20)
                tween(t.wrapper, PageTransition, { Position = UDim2.fromOffset(0, 0) })
            else
                t.wrapper.Visible = false
            end
            tween(t.nav, Spring, { BackgroundTransparency = on and 0 or 1 })
            tween(t.navIcon, Spring, { ImageColor3 = on and Theme.Accent or Theme.TextDim })
            tween(t.navLabel, Spring, { TextColor3 = on and Theme.Accent or Theme.TextDim })
            tween(t.navBar, Spring, { Size = on and UDim2.new(0, 2, 0.55, 0) or UDim2.new(0, 0, 0.55, 0) })
            tween(t.navStroke, Spring, { Transparency = on and 0 or 1 })
        end
        tween(PageTitle, Quick, { TextTransparency = 1 })
        tween(PageSubtitle, Quick, { TextTransparency = 1 })
        task.delay(0.12, function()
            if destroyed or activeTab ~= tab then return end
            PageTitle.Text = tab.title
            PageSubtitle.Text = tab.desc
            tween(PageTitle, Spring, { TextTransparency = 0 })
            tween(PageSubtitle, Spring, { TextTransparency = 0 })
        end)
    end

    local function newCard(tab, title)
        local hasHeader = title ~= nil and title ~= ""
        local card = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundColor3 = Theme.Panel,
            BorderSizePixel = 0,
            LayoutOrder = nextOrder(tab.page),
        }, tab.page)
        corner(card, 10)
        stroke(card, Theme.Border)
        mk("UIPadding", { PaddingLeft = UDim.new(0, 16), PaddingRight = UDim.new(0, 16) }, card)
        mk("UIListLayout", { Padding = UDim.new(0, 0), SortOrder = Enum.SortOrder.LayoutOrder }, card)

        local headerBtn, chevron
        if hasHeader then
            headerBtn = mk("TextButton", {
                Size = UDim2.new(1, 0, 0, 34),
                BackgroundTransparency = 1,
                Text = "",
                AutoButtonColor = false,
                LayoutOrder = 1,
            }, card)
            mk("TextLabel", {
                Size = UDim2.new(1, -24, 1, 0),
                BackgroundTransparency = 1,
                Text = tostring(title):upper(),
                Font = Fonts.Bold,
                TextSize = 11,
                TextColor3 = Theme.TextDim,
                TextXAlignment = Enum.TextXAlignment.Left,
            }, headerBtn)
            chevron = mk("TextLabel", {
                Size = UDim2.fromOffset(14, 14),
                Position = UDim2.new(1, -16, 0.5, -7),
                BackgroundTransparency = 1,
                Text = "v",
                Font = Fonts.Bold,
                TextSize = 11,
                TextColor3 = Theme.TextVeryDim,
            }, headerBtn)
        end

        local body = mk("Frame", {
            Name = "Body",
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = 2,
        }, card)
        mk("UIPadding", {
            PaddingTop = UDim.new(0, hasHeader and 0 or 14),
            PaddingBottom = UDim.new(0, 14),
        }, body)
        mk("UIListLayout", { Padding = UDim.new(0, 12), SortOrder = Enum.SortOrder.LayoutOrder }, body)

        if headerBtn then
            local collapsed = false
            local lastH = 0
            track(headerBtn.MouseButton1Click:Connect(function()
                collapsed = not collapsed
                body.ClipsDescendants = true
                if collapsed then
                    lastH = body.AbsoluteSize.Y / curScale()
                    body.AutomaticSize = Enum.AutomaticSize.None
                    body.Size = UDim2.new(1, 0, 0, lastH)
                    tween(body, Quick, { Size = UDim2.new(1, 0, 0, 0) })
                    tween(chevron, Quick, { Rotation = -90 })
                else
                    tween(body, Quick, { Size = UDim2.new(1, 0, 0, lastH) })
                    tween(chevron, Quick, { Rotation = 0 })
                    task.delay(0.22, function()
                        if not collapsed and body.Parent then
                            body.AutomaticSize = Enum.AutomaticSize.Y
                            body.ClipsDescendants = false
                        end
                    end)
                end
            end))
        end
        return body
    end

    local function getBody(self)
        if self._fixed then return self._fixed end
        if not self._current then self._current = newCard(self, nil) end
        return self._current
    end

    -- title + wrapped description, stacked
    local function infoBlock(parent, title, desc, widthOffset)
        local f = mk("Frame", {
            Size = UDim2.new(1, widthOffset or 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
        }, parent)
        mk("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, f)
        local t = mk("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Text = tostring(title or ""),
            Font = Fonts.Medium,
            TextSize = 13,
            TextColor3 = Theme.Text,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextWrapped = true,
            LayoutOrder = 1,
        }, f)
        local d = mk("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Text = tostring(desc or ""),
            Font = Fonts.Regular,
            TextSize = 10,
            TextColor3 = Theme.TextDim,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextWrapped = true,
            Visible = desc ~= nil and desc ~= "",
            LayoutOrder = 2,
        }, f)
        return f, t, d
    end

    local function elementBase(el, row, t, d)
        function el:SetTitle(s) t.Text = tostring(s) end
        function el:SetDesc(s)
            d.Text = tostring(s or "")
            d.Visible = d.Text ~= ""
        end
        function el:Lock() end
        function el:Unlock() end
        function el:Destroy() row:Destroy() end
    end

    local Methods = {}
    Methods.__index = Methods

    function Methods:Section(o)
        local tab = self._tab or self
        local title = type(o) == "table" and o.Title or tostring(o or "")
        local body = newCard(tab, title)
        tab._current = body
        return setmetatable({ _tab = tab, _fixed = body }, Methods)
    end

    function Methods:Divider()
        local body = getBody(self)
        mk("Frame", {
            Size = UDim2.new(1, 0, 0, 1),
            BackgroundColor3 = Theme.Border,
            BorderSizePixel = 0,
            LayoutOrder = nextOrder(body),
        }, body)
    end

    function Methods:Space()
        local body = getBody(self)
        mk("Frame", { Size = UDim2.new(1, 0, 0, 6), BackgroundTransparency = 1, LayoutOrder = nextOrder(body) }, body)
    end

    function Methods:Paragraph(o)
        o = o or {}
        local body = getBody(self)
        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        local _, t, d = infoBlock(row, o.Title, o.Desc, 0)
        t.Font = Fonts.Bold
        local el = {}
        elementBase(el, row, t, d)
        return el
    end

    function Methods:Toggle(o)
        o = o or {}
        local body = getBody(self)
        local cb = o.Callback
        local state = (o.Default == true) or (o.Value == true)
        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        mk("UISizeConstraint", { MinSize = Vector2.new(0, 24) }, row)
        local _, t, d = infoBlock(row, o.Title, o.Desc, -54)

        local sw = mk("TextButton", {
            Size = UDim2.fromOffset(38, 20),
            AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 0),
            BackgroundColor3 = state and Theme.Accent or Theme.ToggleOff,
            Text = "",
            AutoButtonColor = false,
        }, row)
        corner(sw, 10)
        local swGlow = stroke(sw, Theme.Accent, state and 2 or 0, 0.6)
        local knob = mk("Frame", {
            Size = UDim2.fromOffset(14, 14),
            Position = state and UDim2.new(1, -17, 0.5, -7) or UDim2.fromOffset(3, 3),
            BackgroundColor3 = state and Color3.fromRGB(0, 0, 0) or Color3.fromRGB(255, 255, 255),
            BorderSizePixel = 0,
        }, sw)
        corner(knob, 7)

        local el = { Value = state }
        local function render()
            tween(sw, Snappy, { BackgroundColor3 = state and Theme.Accent or Theme.ToggleOff })
            tween(knob, Snappy, {
                Position = state and UDim2.new(1, -17, 0.5, -7) or UDim2.fromOffset(3, 3),
                BackgroundColor3 = state and Color3.fromRGB(0, 0, 0) or Color3.fromRGB(255, 255, 255),
            })
            tween(swGlow, Spring, { Thickness = state and 2 or 0 })
        end
        function el:Set(v, silent)
            v = v and true or false
            state = v
            el.Value = v
            render()
            if not silent then safeCall(cb, v) end
        end
        track(sw.MouseButton1Click:Connect(function() el:Set(not state) end))
        elementBase(el, row, t, d)
        return el
    end

    function Methods:Slider(o)
        o = o or {}
        local body = getBody(self)
        local cb = o.Callback
        local vr = type(o.Value) == "table" and o.Value or {}
        local min = vr.Min or 0
        local max = vr.Max or 100
        if max <= min then max = min + 1 end
        local step = (o.Step and o.Step > 0) and o.Step or 1
        local current = vr.Default or min
        local suffix = o.Suffix or ""

        local stepStr = tostring(step)
        local dot = stepStr:find("%.")
        local decimals = dot and (#stepStr - dot) or 0
        local mult = 10 ^ decimals

        local function snap(v)
            v = math.clamp(v, min, max)
            v = min + math.floor((v - min) / step + 0.5) * step
            v = math.floor(v * mult + 0.5) / mult
            return math.clamp(v, min, max)
        end
        local function fmt(v)
            if decimals == 0 then return tostring(math.floor(v + 0.5)) .. suffix end
            return string.format("%." .. decimals .. "f", v) .. suffix
        end
        current = snap(current)

        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, row)

        local header = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = 1,
        }, row)
        local _, t, d = infoBlock(header, o.Title, o.Desc, -76)
        local valLbl = mk("TextLabel", {
            Size = UDim2.fromOffset(70, 16),
            AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 0),
            BackgroundTransparency = 1,
            Text = fmt(current),
            Font = Fonts.Bold,
            TextSize = 12,
            TextColor3 = Theme.Text,
            TextXAlignment = Enum.TextXAlignment.Right,
        }, header)

        local hitbox = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 22),
            BackgroundTransparency = 1,
            Text = "",
            AutoButtonColor = false,
            LayoutOrder = 2,
        }, row)
        local track_ = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 4),
            Position = UDim2.new(0, 0, 0.5, -2),
            BackgroundColor3 = Theme.ToggleOff,
            BorderSizePixel = 0,
        }, hitbox)
        corner(track_, 2)
        local rel0 = (current - min) / (max - min)
        local fill = mk("Frame", {
            Size = UDim2.fromScale(rel0, 1),
            BackgroundColor3 = Theme.Accent,
            BorderSizePixel = 0,
        }, track_)
        corner(fill, 2)
        local knob = mk("Frame", {
            Size = UDim2.fromOffset(14, 14),
            Position = UDim2.new(rel0, -7, 0.5, -7),
            BackgroundColor3 = Theme.Accent,
            BorderSizePixel = 0,
            ZIndex = 2,
        }, track_)
        corner(knob, 7)
        stroke(knob, Theme.Accent, 2, 0.6)

        local el = { Value = current }
        local function render()
            local rel = (current - min) / (max - min)
            valLbl.Text = fmt(current)
            fill.Size = UDim2.fromScale(rel, 1)
            knob.Position = UDim2.new(rel, -7, 0.5, -7)
        end
        local function apply(v, silent)
            v = snap(v)
            local changed = (v ~= current)
            current = v
            el.Value = v
            render()
            if changed and not silent then safeCall(cb, v) end
        end
        function el:Set(v, silent)
            if type(v) == "table" then v = v.Default end
            if type(v) ~= "number" then return end
            current = snap(v)
            el.Value = current
            render()
            if not silent then safeCall(cb, current) end
        end

        local function fromInput(input)
            local w = math.max(track_.AbsoluteSize.X, 1)
            local rel = math.clamp((input.Position.X - track_.AbsolutePosition.X) / w, 0, 1)
            apply(min + (max - min) * rel)
        end
        track(hitbox.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                UI._drag = fromInput
                fromInput(input)
            end
        end))
        elementBase(el, row, t, d)
        return el
    end

    function Methods:Dropdown(o)
        o = o or {}
        local body = getBody(self)
        local cb = o.Callback
        local values = {}
        for _, v in ipairs(o.Values or {}) do values[#values + 1] = tostring(v) end
        local current = (o.Value ~= nil) and tostring(o.Value) or nil

        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        mk("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, row)
        local info, t, d = infoBlock(row, o.Title, o.Desc, 0)
        info.LayoutOrder = 1

        local btn = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 28),
            BackgroundColor3 = Theme.PanelLight,
            Text = "",
            AutoButtonColor = false,
            LayoutOrder = 2,
        }, row)
        corner(btn, 6)
        stroke(btn, Theme.Border)
        local txt = mk("TextLabel", {
            Size = UDim2.new(1, -28, 1, 0),
            Position = UDim2.fromOffset(10, 0),
            BackgroundTransparency = 1,
            Text = "",
            Font = Fonts.Medium,
            TextSize = 12,
            TextColor3 = Theme.Text,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, btn)
        mk("TextLabel", {
            Size = UDim2.fromOffset(20, 28),
            Position = UDim2.new(1, -22, 0, 0),
            BackgroundTransparency = 1,
            Text = "v",
            Font = Fonts.Bold,
            TextSize = 11,
            TextColor3 = Theme.TextDim,
        }, btn)

        local el = { Value = current }
        local function show() txt.Text = current or "None" end
        show()

        function el:Select(v, silent)
            current = (v ~= nil) and tostring(v) or nil
            el.Value = current
            show()
            if not silent then safeCall(cb, current) end
        end
        el.Set = el.Select
        function el:Refresh(newValues)
            values = {}
            for _, v in ipairs(newValues or {}) do values[#values + 1] = tostring(v) end
            if current == nil and values[1] then
                current = values[1]
                el.Value = current
                show()
            end
        end
        track(btn.MouseButton1Click:Connect(function()
            if popup then closePopup() return end
            openList(btn, values, current, function(opt) el:Select(opt) end)
        end))
        elementBase(el, row, t, d)
        return el
    end

    function Methods:Input(o)
        o = o or {}
        local body = getBody(self)
        local cb = o.Callback
        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        mk("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, row)
        local info, t, d = infoBlock(row, o.Title, o.Desc, 0)
        info.LayoutOrder = 1

        local box = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 34),
            BackgroundColor3 = Theme.PanelLight,
            BorderSizePixel = 0,
            LayoutOrder = 2,
        }, row)
        corner(box, 7)
        local bs = stroke(box, Theme.Border)
        local tb = mk("TextBox", {
            Size = UDim2.new(1, -20, 1, 0),
            Position = UDim2.fromOffset(12, 0),
            BackgroundTransparency = 1,
            Text = o.Value ~= nil and tostring(o.Value) or "",
            PlaceholderText = tostring(o.Placeholder or ""),
            PlaceholderColor3 = Theme.TextVeryDim,
            Font = Fonts.Medium,
            TextSize = 13,
            TextColor3 = Theme.Text,
            TextXAlignment = Enum.TextXAlignment.Left,
            ClearTextOnFocus = o.ClearTextOnFocus == true,
        }, box)
        track(tb.Focused:Connect(function() tween(bs, Quick, { Color = Theme.BorderLight }) end))
        local el = { Value = tb.Text }
        track(tb.FocusLost:Connect(function()
            tween(bs, Quick, { Color = Theme.Border })
            el.Value = tb.Text
            safeCall(cb, tb.Text)
        end))
        function el:Set(v, silent)
            tb.Text = v ~= nil and tostring(v) or ""
            el.Value = tb.Text
            if not silent then safeCall(cb, tb.Text) end
        end
        elementBase(el, row, t, d)
        return el
    end

    function Methods:Button(o)
        o = o or {}
        local body = getBody(self)
        local cb = o.Callback
        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        mk("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, row)

        local btn = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 34),
            BackgroundColor3 = Theme.Accent,
            Text = "",
            AutoButtonColor = false,
            LayoutOrder = 1,
        }, row)
        corner(btn, 7)
        local lbl = mk("TextLabel", {
            Size = UDim2.new(1, -20, 1, 0),
            Position = UDim2.fromOffset(10, 0),
            BackgroundTransparency = 1,
            Text = tostring(o.Title or ""),
            Font = Fonts.Bold,
            TextSize = 13,
            TextColor3 = Color3.fromRGB(0, 0, 0),
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, btn)
        if o.Icon then
            local img = mk("ImageLabel", {
                Size = UDim2.fromOffset(16, 16),
                Position = UDim2.new(0, 12, 0.5, -8),
                BackgroundTransparency = 1,
                ImageColor3 = Color3.fromRGB(0, 0, 0),
            }, btn)
            if setIcon(img, o.Icon) then
                lbl.Size = UDim2.new(1, -64, 1, 0)
                lbl.Position = UDim2.fromOffset(32, 0)
                lbl.TextXAlignment = Enum.TextXAlignment.Center
            else
                img:Destroy()
            end
        end
        local d = mk("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Text = tostring(o.Desc or ""),
            Font = Fonts.Regular,
            TextSize = 10,
            TextColor3 = Theme.TextDim,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextWrapped = true,
            Visible = o.Desc ~= nil and o.Desc ~= "",
            LayoutOrder = 2,
        }, row)

        track(btn.MouseEnter:Connect(function() tween(btn, Quick, { BackgroundColor3 = Color3.fromRGB(215, 215, 220) }) end))
        track(btn.MouseLeave:Connect(function() tween(btn, Quick, { BackgroundColor3 = Theme.Accent }) end))
        track(btn.MouseButton1Click:Connect(function() safeCall(cb) end))

        local el = {}
        elementBase(el, row, lbl, d)
        return el
    end

    function Methods:Colorpicker(o)
        o = o or {}
        local body = getBody(self)
        local cb = o.Callback
        local color = typeof(o.Default) == "Color3" and o.Default or Color3.fromRGB(255, 255, 255)
        local h, s, v = color:ToHSV()

        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = nextOrder(body),
        }, body)
        mk("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, row)
        local header = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = 1,
        }, row)
        mk("UISizeConstraint", { MinSize = Vector2.new(0, 24) }, header)
        local _, t, d = infoBlock(header, o.Title, o.Desc, -54)
        local swatch = mk("TextButton", {
            Size = UDim2.fromOffset(38, 20),
            AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 0),
            BackgroundColor3 = color,
            Text = "",
            AutoButtonColor = false,
        }, header)
        corner(swatch, 6)
        stroke(swatch, Theme.BorderLight)

        local panel = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Visible = false,
            LayoutOrder = 2,
        }, row)
        mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, panel)

        local el = { Value = color }
        local minis = {}
        local function emit()
            color = Color3.fromHSV(h, s, v)
            el.Value = color
            swatch.BackgroundColor3 = color
            safeCall(cb, color)
        end
        local function mini(name, order, getter, setter)
            local r = mk("TextButton", {
                Size = UDim2.new(1, 0, 0, 20),
                BackgroundTransparency = 1,
                Text = "",
                AutoButtonColor = false,
                LayoutOrder = order,
            }, panel)
            mk("TextLabel", {
                Size = UDim2.fromOffset(14, 20),
                BackgroundTransparency = 1,
                Text = name,
                Font = Fonts.Bold,
                TextSize = 10,
                TextColor3 = Theme.TextDim,
            }, r)
            local tr = mk("Frame", {
                Size = UDim2.new(1, -24, 0, 4),
                Position = UDim2.new(0, 22, 0.5, -2),
                BackgroundColor3 = Theme.ToggleOff,
                BorderSizePixel = 0,
            }, r)
            corner(tr, 2)
            local kn = mk("Frame", {
                Size = UDim2.fromOffset(12, 12),
                Position = UDim2.new(getter(), -6, 0.5, -6),
                BackgroundColor3 = Theme.Accent,
                BorderSizePixel = 0,
            }, tr)
            corner(kn, 6)
            minis[#minis + 1] = function() kn.Position = UDim2.new(getter(), -6, 0.5, -6) end
            local function fromInput(input)
                local rel = math.clamp((input.Position.X - tr.AbsolutePosition.X) / math.max(tr.AbsoluteSize.X, 1), 0, 1)
                setter(rel)
                kn.Position = UDim2.new(rel, -6, 0.5, -6)
                emit()
            end
            track(r.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                    UI._drag = fromInput
                    fromInput(input)
                end
            end))
        end
        mini("H", 1, function() return h end, function(x) h = x end)
        mini("S", 2, function() return s end, function(x) s = x end)
        mini("V", 3, function() return v end, function(x) v = x end)

        track(swatch.MouseButton1Click:Connect(function() panel.Visible = not panel.Visible end))
        function el:Set(c, silent)
            if typeof(c) ~= "Color3" then return end
            h, s, v = c:ToHSV()
            color = c
            el.Value = c
            swatch.BackgroundColor3 = c
            for _, f in ipairs(minis) do f() end
            if not silent then safeCall(cb, c) end
        end
        elementBase(el, row, t, d)
        return el
    end

    ------------------------------------------------------------------ window object
    local Win = {}

    function Win:Tab(topts)
        topts = type(topts) == "table" and topts or {}
        local name = tostring(topts.Title or "Tab")
        local order = #tabs + 1

        local nav = mk("TextButton", {
            Name = name,
            Size = UDim2.new(1, 0, 0, 42),
            BackgroundColor3 = Theme.ActiveTab,
            BackgroundTransparency = 1,
            Text = "",
            AutoButtonColor = false,
            LayoutOrder = order,
        }, NavContainer)
        corner(nav, 8)
        local navStroke = stroke(nav, Theme.BorderLight, 1, 1)
        local navBar = mk("Frame", {
            Size = UDim2.new(0, 0, 0.55, 0),
            Position = UDim2.new(0, -6, 0.225, 0),
            BackgroundColor3 = Theme.Accent,
            BorderSizePixel = 0,
        }, nav)
        corner(navBar, 2)
        local navIcon = mk("ImageLabel", {
            Size = UDim2.fromOffset(18, 18),
            Position = UDim2.fromOffset(14, 12),
            BackgroundTransparency = 1,
            ImageColor3 = Theme.TextDim,
        }, nav)
        setIcon(navIcon, topts.Icon)
        local navLabel = mk("TextLabel", {
            Size = UDim2.new(1, -46, 1, 0),
            Position = UDim2.fromOffset(42, 0),
            BackgroundTransparency = 1,
            Text = name,
            Font = Fonts.Medium,
            TextSize = 14,
            TextColor3 = Theme.TextDim,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, nav)

        local wrapper = mk("Frame", {
            Name = name .. "_wrap",
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            Visible = false,
        }, PageArea)
        local page = mk("ScrollingFrame", {
            Name = name,
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            ScrollBarThickness = 2,
            ScrollBarImageColor3 = Theme.BorderLight,
            CanvasSize = UDim2.new(0, 0, 0, 0),
            AutomaticCanvasSize = Enum.AutomaticSize.Y,
        }, wrapper)
        mk("UIListLayout", { Padding = UDim.new(0, 12), SortOrder = Enum.SortOrder.LayoutOrder }, page)
        mk("UIPadding", {
            PaddingTop = UDim.new(0, 10),
            PaddingBottom = UDim.new(0, 10),
            PaddingLeft = UDim.new(0, 2),
            PaddingRight = UDim.new(0, 6),
        }, page)

        local tab = setmetatable({
            title = name,
            desc = tostring(topts.Desc or ""),
            nav = nav, navStroke = navStroke, navBar = navBar, navIcon = navIcon, navLabel = navLabel,
            wrapper = wrapper, page = page,
            active = false,
        }, Methods)
        tabs[#tabs + 1] = tab

        track(nav.MouseEnter:Connect(function()
            if tab.active then return end
            tween(nav, Quick, { BackgroundTransparency = 0.85 })
            tween(navIcon, Quick, { ImageColor3 = Color3.fromRGB(210, 210, 215) })
            tween(navLabel, Quick, { TextColor3 = Color3.fromRGB(210, 210, 215) })
        end))
        track(nav.MouseLeave:Connect(function()
            if tab.active then return end
            tween(nav, Quick, { BackgroundTransparency = 1 })
            tween(navIcon, Quick, { ImageColor3 = Theme.TextDim })
            tween(navLabel, Quick, { TextColor3 = Theme.TextDim })
        end))
        track(nav.MouseButton1Click:Connect(function() selectTab(tab) end))

        function tab:Select() selectTab(tab) end

        if not activeTab then selectTab(tab) end
        return tab
    end

    track(searchInput:GetPropertyChangedSignal("Text"):Connect(function()
        local q = searchInput.Text:lower()
        for _, t in ipairs(tabs) do
            t.nav.Visible = (q == "") or (t.title:lower():find(q, 1, true) ~= nil)
        end
    end))
    function Win:Dialog(o)
        o = type(o) == "table" and o or {}
        local backdrop = mk("TextButton", {
            Size = UDim2.fromScale(1, 1),
            BackgroundColor3 = Color3.fromRGB(0, 0, 0),
            BackgroundTransparency = 0.45,
            Text = "",
            AutoButtonColor = false,
            ZIndex = 60,
        }, Main)
        local card = mk("Frame", {
            Size = UDim2.new(0, 330, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromScale(0.5, 0.5),
            BackgroundColor3 = Theme.Panel,
            BorderSizePixel = 0,
            ZIndex = 61,
        }, Main)
        corner(card, 10)
        stroke(card, Theme.BorderLight)
        mk("UIPadding", {
            PaddingTop = UDim.new(0, 16),
            PaddingBottom = UDim.new(0, 16),
            PaddingLeft = UDim.new(0, 16),
            PaddingRight = UDim.new(0, 16),
        }, card)
        mk("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, card)
        mk("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Text = tostring(o.Title or ""),
            Font = Fonts.Bold,
            TextSize = 15,
            TextColor3 = Theme.Text,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextWrapped = true,
            LayoutOrder = 1,
        }, card)
        mk("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Text = tostring(o.Content or o.Desc or ""),
            Font = Fonts.Regular,
            TextSize = 12,
            TextColor3 = Theme.TextDim,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextWrapped = true,
            LayoutOrder = 2,
        }, card)

        local function close()
            if card.Parent then card:Destroy() end
            if backdrop.Parent then backdrop:Destroy() end
        end
        backdrop.MouseButton1Click:Connect(close)

        local order = 3
        local function addBtn(text, primary, fn)
            local b = mk("TextButton", {
                Size = UDim2.new(1, 0, 0, 32),
                BackgroundColor3 = primary and Theme.Accent or Theme.PanelLight,
                Text = tostring(text),
                Font = Fonts.Bold,
                TextSize = 12,
                TextColor3 = primary and Color3.fromRGB(0, 0, 0) or Theme.Text,
                AutoButtonColor = false,
                LayoutOrder = order,
            }, card)
            corner(b, 7)
            if not primary then stroke(b, Theme.Border) end
            order = order + 1
            b.MouseButton1Click:Connect(function()
                safeCall(fn)
                close()
            end)
        end
        for _, bo in ipairs(o.Buttons or {}) do
            addBtn(bo.Title or "OK", true, bo.Callback)
        end
        addBtn("Close", false, nil)
    end

    function Win:Open() if not isOpen then animateOpen() end end
    function Win:Close() if isOpen then animateClose(function() if FloatBtn then FloatBtn.Visible = true end end) end end
    function Win:Toggle() if isOpen then Win:Close() else Win:Open() end end

    function Win:Destroy()
        if destroyed then return end
        destroyed = true
        if UI._notify == Win._notify then UI._notify = nil end
        for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
        conns = {}
        pcall(function() ScreenGui:Destroy() end)
    end

    ------------------------------------------------------------------ float button, drag, keys
    local floatPx = isMobile and 48 or 44
    FloatBtn = mk("TextButton", {
        Size = UDim2.fromOffset(floatPx, floatPx),
        Position = UDim2.new(0.5, -math.floor(floatPx / 2), 0, 12),
        BackgroundColor3 = Theme.Background,
        Text = "M",
        Font = Fonts.Bold,
        TextSize = 16,
        TextColor3 = Theme.Text,
        AutoButtonColor = false,
        Visible = false,
    }, ScreenGui)
    corner(FloatBtn, math.floor(floatPx / 2))
    stroke(FloatBtn, Theme.Accent, 1.5)

    local DRAG_THRESHOLD = 10
    local fDrag, fMoved, fStart, fPos
    track(FloatBtn.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            fDrag = true
            fMoved = false
            fStart = input.Position
            fPos = FloatBtn.Position
        end
    end))

    local winDrag, wStart, wPos
    local function beginWinDrag(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            winDrag = true
            wStart = input.Position
            wPos = GlowWrap.Position
        end
    end
    track(TopBar.InputBegan:Connect(beginWinDrag))
    track(Header.InputBegan:Connect(beginWinDrag))

    track(UserInputService.InputChanged:Connect(function(input)
        local moving = input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch
        if not moving then return end
        if UI._drag then
            UI._drag(input)
            return
        end
        if winDrag then
            local delta = input.Position - wStart
            GlowWrap.Position = UDim2.new(wPos.X.Scale, wPos.X.Offset + delta.X / curScale(), wPos.Y.Scale, wPos.Y.Offset + delta.Y / curScale())
        end
        if fDrag then
            local delta = input.Position - fStart
            if not fMoved and (math.abs(delta.X) > DRAG_THRESHOLD or math.abs(delta.Y) > DRAG_THRESHOLD) then
                fMoved = true
            end
            if fMoved then
                FloatBtn.Position = UDim2.new(fPos.X.Scale, fPos.X.Offset + delta.X, fPos.Y.Scale, fPos.Y.Offset + delta.Y)
            end
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            UI._drag = nil
            winDrag = false
            if fDrag then
                fDrag = false
                if not fMoved then Win:Open() end
                fMoved = false
            end
        end
    end))

    track(CloseBtn.MouseButton1Click:Connect(function() Win:Close() end))
    track(UserInputService.InputBegan:Connect(function(input, gpe)
        if gpe then return end
        if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == toggleKey then
            Win:Toggle()
        end
    end))

    task.spawn(function()
        while not destroyed and Main.Parent do
            local frames = 0
            local c = RunService.RenderStepped:Connect(function() frames = frames + 1 end)
            task.wait(1)
            c:Disconnect()
            local pingMs = 0
            pcall(function() pingMs = math.floor(LocalPlayer:GetNetworkPing() * 1000) end)
            sbFPS.Text = "FPS: " .. frames
            sbPing.Text = "Ping: " .. pingMs .. "ms"
            sbPlayers.Text = "Players: " .. #Players:GetPlayers()
        end
    end)

    ------------------------------------------------------------------ toasts
    local Toasts = mk("Frame", {
        Name = "Toasts",
        Size = UDim2.fromOffset(290, 0),
        Position = UDim2.new(1, -302, 1, -12),
        AnchorPoint = Vector2.new(0, 1),
        BackgroundTransparency = 1,
        ZIndex = 120,
    }, ScreenGui)
    mk("UIListLayout", {
        VerticalAlignment = Enum.VerticalAlignment.Bottom,
        HorizontalAlignment = Enum.HorizontalAlignment.Right,
        Padding = UDim.new(0, 6),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, Toasts)

    local toastCount = 0
    local function notify(n)
        n = type(n) == "table" and n or { Title = tostring(n) }
        local td = toastTypes[n.Type or "info"] or toastTypes.info
        local dur = tonumber(n.Duration) or 3
        toastCount = toastCount + 1

        local toast = mk("Frame", {
            Size = UDim2.fromOffset(290, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundColor3 = td.bg,
            BorderSizePixel = 0,
            ClipsDescendants = true,
            LayoutOrder = toastCount,
            BackgroundTransparency = 1,
        }, Toasts)
        corner(toast, 10)
        stroke(toast, td.color, 1, 0.5)
        mk("UIPadding", { PaddingBottom = UDim.new(0, 12) }, toast)
        mk("UISizeConstraint", { MinSize = Vector2.new(0, 56) }, toast)
        mk("Frame", {
            Size = UDim2.new(0, 3, 1, 0),
            BackgroundColor3 = td.color,
            BorderSizePixel = 0,
        }, toast)
        local ic = mk("ImageLabel", {
            Size = UDim2.fromOffset(20, 20),
            Position = UDim2.fromOffset(14, 12),
            BackgroundTransparency = 1,
            ImageColor3 = td.color,
        }, toast)
        setIcon(ic, td.icon)
        mk("TextLabel", {
            Size = UDim2.new(1, -50, 0, 18),
            Position = UDim2.fromOffset(42, 10),
            BackgroundTransparency = 1,
            Text = tostring(n.Title or ""),
            Font = Fonts.Bold,
            TextSize = 13,
            TextColor3 = Color3.fromRGB(255, 255, 255),
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, toast)
        mk("TextLabel", {
            Size = UDim2.new(1, -54, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            Position = UDim2.fromOffset(42, 30),
            BackgroundTransparency = 1,
            Text = tostring(n.Content or ""),
            Font = Fonts.Regular,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(180, 180, 185),
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextWrapped = true,
        }, toast)
        local progBg = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 3),
            Position = UDim2.new(0, 0, 1, -3),
            BackgroundColor3 = Color3.fromRGB(30, 30, 35),
            BorderSizePixel = 0,
        }, toast)
        local prog = mk("Frame", {
            Size = UDim2.fromScale(1, 1),
            BackgroundColor3 = td.color,
            BorderSizePixel = 0,
        }, progBg)

        toast.Position = UDim2.fromOffset(320, 0)
        tween(toast, Quick, { BackgroundTransparency = 0, Position = UDim2.fromOffset(0, 0) })
        tween(prog, TweenInfo.new(dur, Enum.EasingStyle.Linear), { Size = UDim2.fromScale(0, 1) })

        local function dismiss()
            if not toast.Parent then return end
            tween(toast, Quick, { BackgroundTransparency = 1, Position = UDim2.fromOffset(320, 0) })
            task.delay(0.22, function()
                if toast.Parent then toast:Destroy() end
            end)
        end
        task.delay(dur, dismiss)
        local hit = mk("TextButton", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            Text = "",
            ZIndex = 10,
        }, toast)
        hit.MouseButton1Click:Connect(dismiss)
    end
    Win._notify = notify
    UI._notify = notify

    animateOpen()
    return Win
end

return UI
end)()

local Window = WindUI:CreateWindow({
    Title = "ManeClient",
    Author = "manepough",
    Icon = "sword",
    Folder = "ManeClient",
    NewElements = true,
    Size = UDim2.fromOffset(580, 460),
})

-- Autosave registry: tabs made from here on record every Toggle, Slider, Dropdown and Input under "tab/kind/title"
-- (a repeated title gets #2, #3), so the settings can be saved and put back on the next launch
K.ui = {}
K.uiCount = {}
K.floatReg = K.floatReg or {}
K.autosaveDirty = false
do
    local originalTab = Window.Tab
    Window.Tab = function(self, opts)
        local tab = originalTab(self, opts)
        local tabName = type(opts) == "table" and opts.Title or "Tab"
        for _, method in ipairs({"Toggle", "Slider", "Dropdown", "Input"}) do
            local originalElement = tab[method]
            if type(originalElement) == "function" then
                tab[method] = function(tabSelf, o)
                    local entry = {kind = method}
                    if type(o) == "table" and o.Title then
                        local base = tabName .. "/" .. method .. "/" .. o.Title
                        K.uiCount[base] = (K.uiCount[base] or 0) + 1
                        K.ui[K.uiCount[base] > 1 and (base .. "#" .. K.uiCount[base]) or base] = entry
                        entry.cb = o.Callback
                        if method == "Slider" then entry.value = o.Value and o.Value.Default
                        elseif method == "Toggle" then entry.value = o.Default
                        else entry.value = o.Value end
                        o.Callback = function(v)
                            if type(v) ~= "table" then entry.value = v end
                            K.autosaveDirty = true
                            if entry.cb then return entry.cb(v) end
                        end
                    end
                    local el = originalElement(tabSelf, o)
                    entry.el = el
                    return el
                end
            end
        end
        return tab
    end
end

local function notify(title, content)
    pcall(function()
        WindUI:Notify({Title = title, Content = content, Duration = 3, Icon = "info"})
    end)
end
K.notifyFn = notify

if Config.NO_MACE == true then
    notify("ManeClient", "Maces are disabled on this place")
end

stopElytraChain = function()
    elytraTargetId = nil
    resetChainCycle()
    EL.feet = nil
    EL.trackTick = nil
    EL.vel = Vector3.new(0, 0, 0)
    if elytraGlow then
        elytraGlow:Destroy()
        elytraGlow = nil
    end
    if elyBtn then elyBtn.Text = "ELY MACE" end
end

local function startElytraChain(forced)
    if not isAlive() then return end
    local target = forced or getClosestTarget(EL.pickRange, EL.pickCone)
    if not target or not target.model then
        notify("Elytra Mace", "Look at a player first")
        return
    end
    local missing = {}
    if getBestMaceSlot(0) == nil then table.insert(missing, "mace (hotbar)") end
    if not getFireworkSlot() and not (K.boostInstead or K.boostWhenOut) then table.insert(missing, "fireworks (hotbar)") end
    local worn = Hands.inv.armor and Hands.inv.armor.chest
    if not (worn and worn.id == "elytra") and not findAnySlot(function(it) return it.id == "elytra" end) then
        table.insert(missing, "elytra")
    end
    if #missing > 0 then
        notify("Elytra Mace", "Missing: " .. table.concat(missing, ", "))
        return
    end
    stopElytraChain()
    elytraTargetId = target.id
    resetChainCycle()
    local glow = Instance.new("Highlight")
    glow.Name = "ManeElyGlow"
    glow.Adornee = target.model
    glow.FillColor = Color3.fromRGB(255, 60, 60)
    glow.FillTransparency = 0.45
    glow.OutlineColor = Color3.fromRGB(255, 255, 255)
    glow.OutlineTransparency = 0
    glow.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    glow.Parent = target.model
    elytraGlow = glow
    if elyBtn then elyBtn.Text = "ELY: ON" end
end

local function toggleElytraChain()
    if elytraTargetId then
        stopElytraChain()
    else
        startElytraChain()
    end
end

local MainTab = Window:Tab({
    Title = "Main",
    Icon = "star",
})

local CombatTab = Window:Tab({
    Title = "Combat",
    Icon = "swords",
})

-- tab order sets the sidebar order: Config second to last, Misc last
local VisualTab = Window:Tab({
    Title = "Visual",
    Icon = "eye",
})
local KeybindsTab = Window:Tab({
    Title = "Keybinds",
    Icon = "keyboard",
})
local PotionTab = Window:Tab({
    Title = "Potion",
    Icon = "flask",
})
local SettingsTab = Window:Tab({
    Title = "Settings",
    Icon = "settings",
})
local ConfigTab = Window:Tab({
    Title = "Config",
    Icon = "save",
})
local MusicTab = Window:Tab({
    Title = "Music",
    Icon = "music",
})

local MiscTab = Window:Tab({
    Title = "Misc",
    Icon = "info",
})

local lunge_enabled = false

function K.cornerFor(shape, radius)
    if shape == "Circle" then return UDim.new(0.5, 0) end
    if shape == "Square" then return UDim.new(0, 0) end
    return UDim.new(0, radius or 10)
end

function K.applyButtonStyle(reg)
    local base = reg.baseSize
    local mul = (K.btnScale or 1) * (reg.scale or 1)
    reg.btn.Size = UDim2.new(base.X.Scale, base.X.Offset * mul, base.Y.Scale, base.Y.Offset * mul)
    reg.btn.Rotation = reg.rot or 0
    if reg.corner then reg.corner.CornerRadius = K.cornerFor(K.btnShape or "Rounded", 10 * mul) end
    if reg.resizeHandle then reg.resizeHandle.Visible = K.customizeOn == true end
    if reg.rotateHandle then reg.rotateHandle.Visible = K.customizeOn == true end
end

function K.refreshAllButtonStyles()
    for _, reg in pairs(K.floatReg or {}) do pcall(K.applyButtonStyle, reg) end
    for _, kb in ipairs(keybindData) do
        if kb.gui and kb.baseSize then pcall(K.applyButtonStyle, kb) end
    end
end

local function makeFloatBtn(text, callback, xOffset, lockFn)
    local gui = Instance.new("ScreenGui")
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = LP:WaitForChild("PlayerGui")
    local btn = Instance.new("TextButton")
    btn.AnchorPoint = Vector2.new(0.5, 0.5)
    btn.Size = UDim2.new(0, 72, 0, 72)
    btn.Position = UDim2.new(1, xOffset, 0.5, 0)
    btn.BackgroundColor3 = Color3.fromRGB(13, 13, 17)
    btn.BackgroundTransparency = 0.1
    btn.TextColor3 = Color3.fromRGB(210, 210, 210)
    btn.Text = text
    btn.Font = Enum.Font.GothamBold
    btn.TextSize = 13
    btn.BorderSizePixel = 0
    btn.Parent = gui
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 10)
    c.Parent = btn
    local s = Instance.new("UIStroke")
    s.Color = Color3.fromRGB(50, 50, 80)
    s.Thickness = 1
    s.Parent = btn

    local resizeHandle = Instance.new("Frame")
    resizeHandle.Name = "ResizeHandle"
    resizeHandle.AnchorPoint = Vector2.new(0.5, 0.5)
    resizeHandle.Size = UDim2.new(0, 18, 0, 18)
    resizeHandle.Position = UDim2.new(1, 0, 1, 0)
    resizeHandle.BackgroundColor3 = Color3.fromRGB(90, 160, 255)
    resizeHandle.BorderSizePixel = 0
    resizeHandle.Visible = false
    resizeHandle.ZIndex = 5
    resizeHandle.Parent = btn
    Instance.new("UICorner", resizeHandle).CornerRadius = UDim.new(0.5, 0)

    local rotateHandle = Instance.new("Frame")
    rotateHandle.Name = "RotateHandle"
    rotateHandle.AnchorPoint = Vector2.new(0.5, 0.5)
    rotateHandle.Size = UDim2.new(0, 18, 0, 18)
    rotateHandle.Position = UDim2.new(0.5, 0, 0, -22)
    rotateHandle.BackgroundColor3 = Color3.fromRGB(255, 180, 70)
    rotateHandle.BorderSizePixel = 0
    rotateHandle.Visible = false
    rotateHandle.ZIndex = 5
    rotateHandle.Parent = btn
    Instance.new("UICorner", rotateHandle).CornerRadius = UDim.new(0.5, 0)

    local reg = {gui = gui, btn = btn, def = btn.Position, baseSize = btn.Size, scale = 1, rot = 0, corner = c, resizeHandle = resizeHandle, rotateHandle = rotateHandle}
    K.floatReg = K.floatReg or {}
    K.floatReg[text] = reg

    local drag, dragStart, startPos, wasDragged = false, nil, nil, false
    btn.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            drag = true; wasDragged = false; dragStart = i.Position; startPos = btn.Position
        end
    end)
    btn.InputChanged:Connect(function(i)
        if drag and K.customizeOn and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMove) then
            local d = i.Position - dragStart
            if math.abs(d.X) > 10 or math.abs(d.Y) > 10 then wasDragged = true end
            btn.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end)
    btn.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            drag = false
            if wasDragged then K.autosaveDirty = true end
            if not wasDragged and not K.customizeOn then task.spawn(callback) end
        end
    end)

    local rsDrag, rsStart, rsScale0 = false, nil, 1
    resizeHandle.InputBegan:Connect(function(i)
        if not K.customizeOn then return end
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            rsDrag = true; rsStart = i.Position; rsScale0 = reg.scale
        end
    end)
    resizeHandle.InputChanged:Connect(function(i)
        if rsDrag and K.customizeOn and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMove) then
            local d = i.Position - rsStart
            local delta = (d.X + d.Y) / 2 / 80
            reg.scale = math.clamp(rsScale0 + delta, 0.5, 2.5)
            K.applyButtonStyle(reg)
            K.autosaveDirty = true
        end
    end)
    resizeHandle.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then rsDrag = false end
    end)

    local rtDrag, rtStart, rtRot0 = false, nil, 0
    rotateHandle.InputBegan:Connect(function(i)
        if not K.customizeOn then return end
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            rtDrag = true; rtStart = i.Position; rtRot0 = reg.rot
        end
    end)
    rotateHandle.InputChanged:Connect(function(i)
        if rtDrag and K.customizeOn and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMove) then
            local d = i.Position - rtStart
            reg.rot = math.clamp(rtRot0 + d.X, -180, 180)
            K.applyButtonStyle(reg)
            K.autosaveDirty = true
        end
    end)
    rotateHandle.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then rtDrag = false end
    end)

    return gui, btn
end

local lungeGui = makeFloatBtn("LUNGE", doLunge, -90)
lungeGui.Enabled = false

local elyBtnRef
elyGui, elyBtnRef = makeFloatBtn("ELY MACE", toggleElytraChain, -170, function() return elyLocked end)
elyGui.Enabled = false
elyBtn = elyBtnRef
elyBtn.TextSize = 11

K.miniGui, K.miniBtn = makeFloatBtn("INV", function()
    if not MINI.gui then return end
    MINI.gui.Enabled = not MINI.gui.Enabled
    if MINI.gui.Enabled then MINI.refresh() end
end, -430, function() return K.invLocked end)
K.miniGui.Enabled = false

-- LUNGE SECTION
CombatTab:Section({ Title = "Lunge" })

CombatTab:Toggle({
    Title = "Lunge Button",
    Desc = "Show the floating lunge button on screen.",
    Default = false,
    Callback = function(val)
        lunge_enabled = val
        lungeGui.Enabled = val
    end,
})

CombatTab:Button({
    Title = "Lunge Settings",
    Desc = "Adjust lunge speed and lock floating button position.",
    Icon = "settings",
    Callback = function()
        Window:Dialog({
            Title = "Lunge Settings",
            Content = "Current speed: " .. K.lunge_speed .. "s",
            Buttons = {
                { Title = "Speed -", Callback = function() K.lunge_speed = math.max(0.05, math.floor((K.lunge_speed - 0.05) * 100 + 0.5) / 100) end },
                { Title = "Speed +", Callback = function() K.lunge_speed = math.min(1, math.floor((K.lunge_speed + 0.05) * 100 + 0.5) / 100) end },
            },
        })
    end,
})

local lungeEquipInput = CombatTab:Input({
    Title = "Lunge Equip Item",
    Desc = "Item selected after the lunge hit. Default: wind_charge.",
    Placeholder = "wind_charge",
    Value = K.windcharge_id,
    Callback = function(text)
        local id = K.normalizeItemId(text)
        if id == "" then id = "wind_charge" end
        K.windcharge_id = id
    end,
})

-- AUTO MACE SECTION
CombatTab:Section({ Title = "Auto Mace" })

local autoMaceToggle = CombatTab:Toggle({
    Title = "Auto Mace",
    Desc = "Automatically smashes with mace when falling near a target. Uses silent aim.",
    Default = false,
    Callback = function(val)
        Cfg.AutoMace = val
    end,
})

CombatTab:Toggle({
    Title = "Elytra Mace Button",
    Desc = "Shows the floating ELY MACE button. Look at a player and tap it to dive-attack them.",
    Default = false,
    Callback = function(val)
        if elyGui then elyGui.Enabled = val end
        if not val then stopElytraChain() end
    end,
})

CombatTab:Toggle({
    Title = "Kill Aura",
    Desc = "Swings at enemies in real reach with a fully charged hit, lowest health first. Your screen never turns.",
    Default = false,
    Callback = function(val)
        Cfg.KillAura = val
    end,
})

SettingsTab:Section({ Title = "Kill Aura" })

SettingsTab:Toggle({
    Title = "Crit Only",
    Desc = "Only swings when a real crit is available: airborne, falling and not sprinting.",
    Default = false,
    Callback = function(val)
        Cfg.AuraCritOnly = val
    end,
})

SettingsTab:Toggle({
    Title = "Auto Crit",
    Desc = "Reports a crit on every swing, even without jumping. The server may ignore it.",
    Default = false,
    Callback = function(val)
        Cfg.AuraAutoCrit = val
    end,
})

SettingsTab:Slider({
    Title = "Extra Reach",
    Desc = "Extra reach for your own taps, used by the Hitbox Expander only. Kill Aura, Auto Mace and Elytra Mace always use the normal reach.",
    Step = 0.25,
    Value = {Min = 0, Max = 10, Default = 0},
    Callback = function(val)
        K.extraReach = math.min(val, K.REACH_CAP - Config.REACH)
    end,
})

SettingsTab:Dropdown({
    Title = "Weapon",
    Desc = "What Kill Aura equips when an enemy is close and you hold no weapon.",
    Values = {"netherite_sword", "netherite_axe"},
    Value = "netherite_sword",
    Callback = function(val)
        Cfg.AuraWeapon = val
    end,
})

MiscTab:Section({ Title = "Mace Sound" })

-- Mace sound | one "huss" per mace hit while the toggle is on. The default sound is written into the executor workspace
-- folder Maneclient_sounds on launch. The custom box can point to a Roblox sound id, a direct mp3/ogg link or a workspace file.
K.SOUND_FOLDER = "Maneclient_sounds"
K.SOUND_DEFAULT = "Maneclient_sounds/huss.mp3"
K.maceSoundOn = false
K.maceCustom = ""
K.maceSound = nil
K.HUSS_B64 = "SUQzBAAAAAABBlRYWFgAAAASAAADbWFqb3JfYnJhbmQAaXNvbQBUWFhYAAAAEwAAA21pbm9yX3ZlcnNpb24ANTEyAFRYWFgAAAAgAAADY29tcGF0aWJsZV9icmFuZHMAaXNvbWlzbzJtcDQxAFRTU0UAAAAPAAADTGF2ZjU4Ljc2LjEwMAAAAAAAAAAAAAAA//vgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAASW5mbwAAAA8AAAAHAAAgpgA/Pz8/Pz8/Pz8/Pz8/P19fX19fX19fX19fX19ff39/f39/f39/f39/f3+fn5+fn5+fn5+fn5+fn5+/v7+/v7+/v7+/v7+/v9/f39/f39/f39/f39/f//////////////////8AAAAATGF2YzU4LjEzAAAAAAAAAAAAAAAAJAKaAAAAAAAAIKb9uAi5AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA//vgZAAAAAAAaQUAAAgAAA0goAABKxoufBlrAAAAADSDAAAA0jUDY0h4DSJALJ9gOayugGDaa4GM8eIGJsFO7Abkk/AY9gN9N0ALBXAz7KSA0gAI+eN0AM7ZQQP+s/wMHDSANkBbv/AzRkHAwTEOAyVCQAzcE8AwJmF/pMmyYGecgoGWNbAHAobgG2dOoHFVIYGQY8H+paboJgZMAmAZzikAYVBMgYyQvgZikfAaxlPAZ2hef//gYiQcAiJYBinDeBioBEBgcHIBlUGABjlGOBhON4BpAJ9/9F0DxugeT2A0bhNAwGrpA43qlA1CvxA4mqLAw+DgA3yu3A1Fg6A0EFOA27KmAxWH9//6ZuYGn92wNWJewMo5MANeTRgNNQ+gM+5QQMdSugNmRuAMS4cQMNhegM6g/AM7J6QMh5RgNJRWgMqIzwoFP/////////AwPgTAwxhJBQGwCgBAGgVhxgN4w5cMIBYoCIBYhUBQAYDAHxshc2GqwSAAAoAxMQU1FMy4xMDBVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVMQU1FMy4xMDBVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVW22222/8UFjLBgxvCMrOf9poGFD3I845B/4zfEpMs5/mVCCghkCCZSyf/oDDKRcQghiB+YckH1mH//gYcN5bzVTEWFzbEIxBjMsPjBzH///MDBQgHuJaA4AMfHzIhwYCzGCA1st////nTY2M1c5DCs1s9AReYwoGaCB7t0aehGvqywn////prmACRQQmHgJg4aYeDqTHQc2NeMeawsiGIphhoKZym//////goPgeXg4MTLQrY6CQUOAzDSowsDDiIlJQMoBiIJCZtBiZ+h///////5lY+YqIg4bMgKDMCoFGEseNp4CJBABGIoBjCEZnlGgs4LOQYeiB5FvEw9FMiSTg6z/////////8DDgWKTXV0zUDMnBwoCKQGg8AAiNAcDGHAz8goHXWYIJmMT5wQAa6gGVqxmJedIInUGB4b+NaJhqsYBOmqBy1EN///////////////////i8P97///////////////+sEPAy//viZLaAC3iESS5vYAAAAA0gwAAAPemnKR3OAAgAADSDgAAETFtAHEAABhDLxGFAUaZkBv5uGKxOYpCxsGxFAoNCGQEAAxiBDaIoGhyZfBK2EmzDI0McmAaFI6Ix0UGbA+LAswWNEIhEUjJ6sOLAs4qaTJYYM7FUzoOTEYDHiKYEA5hxMlQvGhR6aUEphQVCxSVCYFAwgApiMHhBdMCjcxYISgCt1MCABWJrBgMHbAI6AocMAj0eHACHJgAfgYCGHB2YgHBnUrGPQybQSpn0dOqYeLZjoAGOjuYYAhMAzAQDJgKYBABgAAmAAEWRTOMeD0wYKTB48a6BhIYkKpiYIlqy6Zg4UmETcFQmDQgTCMGhMDCQxMVSgRAYQAgIEwjUJ8vCYQCOJhEIF30HTEwRBwmBoTBxXLAoKEGYTFIGEAEDpCAzDpYMNgUwCASIAGOg2ZdHplo+GIAAUH4qgAy2ejEJCMEh0x2sjTA/Jj0ZYaZQNAKOjLwhQ6GPSCYBHph0wmWy4ZaO5hoOkg6GBGAQKAgQYBDplsNAkSmHQKneZ0SsDmGxwRA0w+AQMCAMNjAAbMbJUz0tDO5jMQAQx0WwAIQxujoRMIg4MDRIFDEg7BQYM2mwHH4FCcweVDNZoM1lQwmDTBA7MdA8GhACCtIkIDIOEwhHRlUTGDh6Y6BphMIFpQcIVZkA3P9Wcu7tWdAKVQCVgAFVTEFNRTMuMTAwVVVVVVVAAgAAMahTS0oCAnmKCiaYtgTphHC2mB4I8aJya5o9OnVYua1PZqslGvGOqqYIBJhwkA4cGAQCZrO5ggWFgWGISKbTCZiMBGYgmZDMRs0sFgOFihGWSwbMSYsi0kAQORUEmFUeZeEB6w0GMjSZoGYENCBSbBhlCmGRmYNGpgwGmDRqEEBTgsCAzoDAgMBUaKcIqmDRqYhBhjQGIqhCXMal4IDJjclhCXM6jVTkyeTisnlgMmMhmBAyYzGX/6BZYNKBZaQDJwKgwIIZjcamNBAYgJZg0GmISUEGsrEAVEBg0GmDBqY3EBYEJg0vKcmDAYZvAhYAhWKTFIFKwL/lgCFglmBRSYpAhgQClgUmBAIZLFBWKTAooMUigzckTAiRLBKKw6ZYLJlgslgOlgOGHQ6aSSZYSZWWDDoc8sFkw4HDDqSMsh0w4zCtJGzYQaTSRpMsGHSyZYDhlksGHEmZYSZYCJj0eGPR4Y9CBWEDCA9MeDwrCBjwemPTWaYNZmpMmPAiZrHhhEIGPAgZrCJj0ImEAiWAgYQHpWajHqYNMhEsGswgESwazSJK8rApigUlgClYEMCCkxQkTJRLLApM3G4wKKTApLKxQVgQyWBTFApMCCgxSBSwKTAgEKxSVgQyWKTAoEMCAUrFJigCeVgT///MCv/74mT4i/+QZ8bDfuAgAAANIAAAAT4NoxgPc23QAAA0gAAABAUAAJmBmCCFQiTImNfMtMrMxEgYjQCAdOCNSgwFQFDB3EqMRIS4wLxJzQXBpMDMBkCAMlghmszGZiEZkuhmiS+ZeGhkolGogGYiARmMpmcjmb7ApktamtTeVm40iSzXQYApoLBOAzSMZDMCmgxkTzGa7Ai7MMGg0IhAM0DDCfMME4CLo5InjJyfNqoUDJ4081AM0zDAYMZBg0IGAgMBBpCohMQDUxuNTEKJNEnU7ZWDTqyM6CExASjRIgMYTzMhkCJ5mQwWmA04BmRNgzNpNpGTTjIsJxjBmZknoFgVoOFGThDMCGRaUzJPMYMgNPGMwpWMFgZQKKxk2hPQKLAyaUlmCgpgpQVgpWC/5YBCwlmCght4IYKUFZQYIlmCghWCeVgpgpSbc3GCgpYPTPRAxEQMREDED0xGYMQPCweG1HpYECwImInhWIlg8LAgYgeGeHptQiWD0xERMRETPDwxBqM8EDPRE2s9MQECw1G1HhYPStrM8ESwIGICBiAgViJiIgYi1lYiYiIGIHhiOKeKenMiBnkwWJgxE9MQETETwxARM9ECsRLBAYaGlg0NKSjDA0yFeNLNzDHUIQQhAM3NjIF80o0LBoEDajRmpAYYQmQGpmoYYYQBA0WDUyAMLAapwWCArDAgaRW9Tn/CgYEDSK6nCkxBTUUzLjEwMKqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqoxhBJjASB6MAUNcxHFMjUQeoNrJKgy4gSzZKKdMAgOYxewjzF8FWMCQCU0QhYjBTFTMbMRMEBBGKQLYLComFmBAEDxBQF8KDLnhWseEaxrRam+46aR9xx1aHHVqWEib7WprMlmNxCaIRBnQQGSxoaJLxrQ3GKGuZvN5ik3GSyWaRN5rUUmBBSFXidtTptpOBGOOX20xuNTOsFM6nQyW2wheFhCgZpmTjQaEDJYJxk40GaBmZOQoGn5k5qAUMGnk8acLxg0alYNCgMMGCEwaICsveYNBhiEaGIRqioYML5gwvBCXCoNMGiExCDDOpfMQiFRsxCNQqDDBpLMGjc0SIQgNGDAYEBkyWNTBg0KxhYGBRCEazGDDQSj6SgiAFBhyxgRrMZeNA1CIBoUJoRpYGIrlgabVCYxAbOeBTJsjCbAGZmZZHpMgTQZhkbJkZgwBTJWYLSFpwMzApnysyBmRaczDMtKgUmwWlLBktOZkwBsoEMlgwWkNkYMwZLBktOWkAzA2ZgtMZhmbLSgWZgyBmIFMIFFpU2S0paQ0RMOimDJGzZB2YQMxAjKyRkyTVDJEiwSauYJG1UsAg4IqYODmTRGCBNVVOWARggYcnL/++Jk5Y//DGnIA9zUcAAADSAAAAE7aaMqD3NywAAANIAAAASwTVzBAvMECas1RqqphCDauIQZWELAQydgJTAzFQMMUaYy5V5DlLb4Nb4G4xbAqDK7BrMHUQAy5C8jWva5NJso8xsxczFiFDMEIHIWGyMNkQswgxqzEuKHMSY9Ixo0mzKtA5MeIYIy8w0zFiLzMRMNI60aDDOsOFp80JkDhbxMBEIwmkg5TmE0GayORmIpGSgaYggpgxEBUvmShCacBqnISCjXZoOSIQzT/TNJpN46w9Y1DNCfNCvAwwGQIaQKZgbQNPujhBgDTpwpmWDI9QYMZnjnp454YAxmZmhGJEZmTEYGBmRqZYIvNSMjM0Nq5kQmZkBiAyKyI2JCNDIjAiIsCRkSmZmRmZgYhIjEhIyIjMjQzczIwMCMyAjIxMsGRoQEFAxFYIQzICAIQggaRUCBlFYzQ0CpAZAGGlGijZhgYEIQVDTDUsw01CEE18gNoCTe482kvNDSzCBwIXyyRkpcY4EmckgCJS3yEaEBb0t8hGiqhCNHZbtyhgSGBIsBIhA1TNWKwMyMTaoIRMyMDMCAg4kVKWCJqwcSFgCKwJUqpFTBwIYEBFYEqVUpWJhwIqVSLZhEAIBTAQFprThIDUgWBZdrZEqAYAGDgJgICpN/iwAFgOUZUTLAA00HB6iTS2lKHg0AXaIgERALS0A6jIOA1DZMQU1FMy4xMDCqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqgAAAAAAAOZRECSAUAQgMZTRMXhRMg5wNegsNegsARDmQ55GTqFm1WtGi4ZP8DAXMIAJMUjZNVCoBScAopjCAUzP5tzeilT6QUjtNtzIMjiteBEcYqvGW+Zu5AZCWiwmCSwEnAIIDOS0VIS5YopmWIpkJYCUQwksBRUXIMgODXuY8BeBcyZYpm1Wp2haVr5zpaYqEgksNFgjOUU16CMgXgQWFyzCVIyEJMhUjCDg1OARCCqTVIURLlM4BYQqqLgs4LkpGihJwkAlUXCSOOEkEQi1JYIBYIuAWCAWEWCS5CR5cl8S5ZkkptJGlykjVEQUiWIXyTbOFUVhLlPkkioikgZPBwks5VjcsZJCtxkEKwoqqwOSESIR/8GQa5EHoqKcwbBiscHfB7lwcW6ChCEJZFAkqsW7VhcpWJWM0iSySjQ0gWRLfgAkt3BsHIQuRBzlKwwagRQJKrKNqNqqqcIES3iBFRtyhgguc//viZLQG/FFpTWO7zMAAAA0gAAABOfWlLw9zM8AAADSAAAAEquApEIwCQhGW9U5VgChKKpblFRVZCByPWnBiqqDaEBZFnKBADDKAWIA0BkA4w3ADzCTBXMIon4yqABzBREHMAoFIwNgZTBcBdMRUuAyYQoSsOcwcAKAwKMwKwPjDPEqMr4UQwQQiTBYBZLACZgfAAmGyVEYqcTxnMoom0aiZFWhm4bGYT6Y3DRigsmcQkCQmZBOJnFEGiCAZcihlwumIQAYAAJWIDLi4NcD4sD4xCICsAGXR+V5E1zjysumPxCYgHxYTZnwQGfXsZcLpYHxgAQmAAAYhXBiEQmPk0YgHxj4QmIC6ZcPhj4QFgfGIAAYgEBiEQmIBAViAx8ACwXDAAALABMuAAxAPjEA+BRTMJFgEikFLEyAKDFCIBSBBRTLlgk4lyjIASBASBApMUhMyyQQQEjCQSMJFgyCEjCYSBQmURLllgUlYTMJEExSEi5ZigUeYpCZchNry5YJIAKKIYYp2YwxjVBb4r+McYLDqdFgYLMGwwmIp2p2mOVjhh6Ypjjhh6nzHHU7TG8LDhYcMNP4YLMGMMbDAYYp862TGGTEU8WBwvWF6wzMMPTFC45WMGG+p5T6Y7JWSqmTZQEGYIPEGaaaosmQFNWao/xmisgVIZgiAkDFqmVMBmEClSoCkBCpn9kj+KkZI/hadAfJWRFgCTEFNRTMuMTAwqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqMFoB4wwgCxGBQARsjDQCKMBpMQwgA7zBwEoMH0DEIAiMG4FowkB4DKvDeAQfQiAMMCkAwsAGGCmIyYxIYRgUAUmDeEyYG4TJgbh2mEwOcZs5NBjuhoGEyEWIxiDIUHqMJgXsx3RXjmo3KymYNN5vxaGKIycKIpWNxJugKKIEl3miymaYIpYKQkUC/RlI+gJEHe0UZhGxt8iGb2gYoKZjc+m0EWZ9GxkQirtLAaMUO028wzDREEouAmCZSGwjhRoopFa0N9pkxSKQCRTGwoMbCgABsBDYxQRDDZ8MwlI1MUzNwNNMt81qKQENzFKKMGG8xQUjUxSAQ0NFg0w0GzMCYMbG8AnwBIsBFMAhoAG4yIGhGKC+i7f8w0RCwUjDZFM3CkzcbzBrQMUjZAmX2L7FgNIEC/ZkQwgIaiIYVjSyAjNG2UgJou8AGywoNQoOKNMaNEZsRqQFSEQw1Awxjcxhv2ytlMZFAW0xgwSbgIwImxm2wC3CTYSbmNbiTQzVMvsY1uJUBIwu81BsvyY0aY02Y0aX2AJszRsRGjUNyyYkaB1xPQxxkzK9y3IBi81w8x5kxw4wZlRIwQIzA8YRg4IWDEHIBBgEDro1KMEYBv/74mTmB/9QasuD3NVgAAANIAAAATpxrTUVzYAAAAA0goAABA4wYIHH3LBx0aOwbBzkKJOSMjwaCcsHMi/Bfhs7ZoFDHg4MuocyCVTVr1Pm/k7czTIocMOIEFLciPRg4miMJmWCIoiVg9eYYAzBxTRVNUWzHgoQjJlQ+YOJmTJZy5sCpQvCdfMGPIZtTWZ4XgaHESebMwigAhSAhkyoUCpSmeFQMyoGMRFgISByA/Jg60Y6cg4zAwwYqPmbMoYemmJZniuDBkz8ejYsBGqhRKIlgSMVdTDB404hM7BTMiMypSMFLzGXlTU2tQARaZmWnUCIiPgE8CUGYiYmrHps54Q04ohG0tBnaiZshGYhoIYDAEAzpeBK4aKdmFlIgDzxy0z8qNKNTUVMFSQYEQjiR5h5wXsJmw1BADsEwozMVojGhozIGMGCWPpiFqDChAwAaMNEBEEMveJVhnq+aSHmKCIBN4iY0ZGaGAXJzExsmAaoGGTIx0GjBoBEGCIJDSgzhowgYRjCAsw4sMuFDLSEs0EIAkSGbCQQJJ4jQeY6MozNMXO6BgpCXhMlCRI5MHQzJVEzUWMmPAIGhyuYCdoqmFnZmoCFRQ05eM2JTS3kzcLEJwaQKBxenMECqcxiRSDlcxg2CGoxwuM4Ah4QMeVgoCmRkJlBYYEQiIlMdC2sKWmBhIFCViwEAB4ycXMREzHR0cBjBAK72kxBTUUzLjEwMKqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqACSJFqAAAMKr86BbDEiEPrOczCsjVJyNMjgSEplYXmRgUHKYRgoMWpgsEgJ8AwQkAVAw5MDUTKzYcEz5+QLAQVKTfkkzNpAyMYAOgqKNTEjDgYwwLQREIUNGZk4IZwCCyqacAjx8Z+GGBhRc5xwqOAgRJhU0sKNKASQTAw6AC8KDhgBghSWVGQIsmYKCO0Chcx1CM+awaOGRIYKPhplMZNRZNMABjHQcxUlFQNi6sAjBS0zXhYfM+bDRS0xcUMUFTHxoEpxgIqYaHGQiZggycAlmsABMGqqgQdMgExYEMIJTDhAzUiKEQsA5kzEZaXhgwZmMGMBgoLlgUMCCRQxERWY6ZFrFgDNCAwMnIVEwUICw2YcKGKB5dpCQYECuyGAJQ8GBkARNjUuAgM1JSMbJTQSRYxihMCRoxsIM3WTOjwyleEY8EGhkIGZkRGljgXBQMeL/++JkqQAP4YvOpnNgAAAADSDAAAAo8b7/Wc6AAAAANIMAAAD9YmIAJHgyEsMxOk9DEwB1DBBMIETIUMwMJFrg08iLamDl5liKZ3bGwDKPZIDm3ihjZYBk4VDTARAUITLygxsaMQMjIyASPgAkmYA4XRjCgcyEqNCQgSDCEBZS7VUQDJi5gZKMEw2YGGF3jH0Isqoss9p6eCUYGGbMCf///////////////gwZIgNTOz///////////////+kkzq/qrWxpbV6zfpLFukqV6gAAAECEAAAAAAAABw72ngCvlv/NGqgzGmNZf5gMnmVY9vX+ZgpUYmjvlv/NB8KNXZKNVST1rf/5kgEiERhMB5jacn////+ZnuYb6lkcMdib7XyZwMF//vX//+YaJqZLHaYZDsYSI6Y5GyPJBvet71///+GC0YICuZACmYgl4YhCaYnkAYzKn+//f/////5ggPJmYNZn2+hoazhjia5hu5hjyXhguLJiynH/+W9Zb1/////+ZDmkYTjCYkpcZAm0YwhiYMmMZDmQKkqYLpAYbjoLFNlvWW9Zb1////////5g8D5hIDZiiLBkQqpkMZ5gUPBiEnZh4QJisBxjiSRiqUxjmBZj0T5kIbZigKH///r///////////////8RlOYNCCGB4TAPAxbUwBCYEgAFAHMAw4MCQWIQHBIaGBYQFkyUGjAUGhoE2OVMQU1FMy4xMDBVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV"

function K.b64decode(data)
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local lookup = {}
    for i = 1, #alphabet do lookup[alphabet:sub(i, i)] = i - 1 end
    local out, buffer, bits = {}, 0, 0
    for i = 1, #data do
        local v = lookup[data:sub(i, i)]
        if v then
            buffer = buffer * 64 + v
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                out[#out + 1] = string.char(math.floor(buffer / 2 ^ bits) % 256)
                buffer = buffer % 2 ^ bits
            end
        end
    end
    return table.concat(out)
end

-- creates Maneclient_sounds and the default sound inside it, returns the file path or nil when the executor cannot
function K.ensureDefaultSound()
    if not (makefolder and isfolder and isfile and writefile) then return nil end
    pcall(function()
        if not isfolder(K.SOUND_FOLDER) then makefolder(K.SOUND_FOLDER) end
    end)
    if not isfile(K.SOUND_DEFAULT) then
        local ok = pcall(function() writefile(K.SOUND_DEFAULT, K.b64decode(K.HUSS_B64)) end)
        if not ok then return nil end
    end
    return isfile(K.SOUND_DEFAULT) and K.SOUND_DEFAULT or nil
end

function K.resolveSoundId(source)
    source = tostring(source or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if source == "" then
        local path = K.ensureDefaultSound()
        if path and getcustomasset then return getcustomasset(path) end
        return nil
    end
    if source:match("^%d+$") then return "rbxassetid://" .. source end
    if source:find("^rbxassetid://") or source:find("^rbxasset://") then return source end
    if not (getcustomasset and isfile and writefile) then return nil end
    if source:find("^https?://") then
        local ext = source:lower():match("%.(mp3)") or source:lower():match("%.(ogg)") or "mp3"
        K.ensureDefaultSound()
        local path = K.SOUND_FOLDER .. "/custom." .. ext
        local ok = pcall(function() writefile(path, game:HttpGet(source)) end)
        if ok and isfile(path) then return getcustomasset(path) end
        return nil
    end
    if isfile(source) then return getcustomasset(source) end
    return nil
end

function K.dropMaceSound()
    if K.maceSound then
        K.maceSound:Destroy()
        K.maceSound = nil
    end
end

function K.buildMaceSound()
    K.dropMaceSound()
    task.spawn(function()
        local id = K.resolveSoundId(K.maceCustom)
        if not id then
            notify("Mace Sound", "Could not load the sound, this executor may not support custom files")
            return
        end
        if not K.maceSoundOn then return end
        local snd = Instance.new("Sound")
        snd.Name = "ManeMaceSound"
        snd.SoundId = id
        snd.Volume = 1
        snd.Parent = game:GetService("SoundService")
        K.maceSound = snd
    end)
end

function K.playMaceSound()
    local snd = K.maceSound
    if K.maceSoundOn and snd then
        pcall(function()
            snd.TimePosition = 0
            snd:Play()
        end)
    end
end

task.spawn(K.ensureDefaultSound)

MiscTab:Toggle({
    Title = "Mace Sound",
    Desc = "Plays a huss on every mace hit. Uses the sound in the Maneclient_sounds folder unless a custom one is set below.",
    Default = false,
    Callback = function(val)
        K.maceSoundOn = val
        if val then K.buildMaceSound() else K.dropMaceSound() end
    end,
})

-- every mp3/ogg inside Maneclient_sounds, so a file is picked from a list instead of typed
function K.soundFiles()
    local names = {}
    if listfiles and isfolder and isfolder(K.SOUND_FOLDER) then
        local ok, paths = pcall(listfiles, K.SOUND_FOLDER)
        if ok then
            for _, path in ipairs(paths) do
                local name = tostring(path):match("([^/\\]+)$")
                local lower = name and name:lower()
                if lower and (lower:match("%.mp3$") or lower:match("%.ogg$")) then table.insert(names, name) end
            end
        end
    end
    table.sort(names)
    if #names == 0 then names = {"huss.mp3"} end
    return names
end

K.soundDropdown = MiscTab:Dropdown({
    Title = "Sound File",
    Desc = "Files in the Maneclient_sounds folder of your executor workspace. Drop your own mp3 or ogg there, then press Refresh.",
    Values = K.soundFiles(),
    Value = "huss.mp3",
    Callback = function(name)
        if type(name) ~= "string" then return end
        K.maceCustom = (name == "huss.mp3") and "" or (K.SOUND_FOLDER .. "/" .. name)
        if K.maceSoundOn then K.buildMaceSound() end
    end,
})

MiscTab:Button({
    Title = "Refresh Sound List",
    Callback = function()
        pcall(function() K.soundDropdown:Refresh(K.soundFiles()) end)
    end,
})

MiscTab:Input({
    Title = "Custom Mace Sound",
    Desc = "Optional. A Roblox sound id or a direct mp3 link. Empty keeps the file chosen above.",
    Placeholder = "empty = default huss",
    Value = "",
    Callback = function(text)
        K.maceCustom = tostring(text or "")
        if K.maceSoundOn then K.buildMaceSound() end
    end,
})

SettingsTab:Section({ Title = "Breach Swap" })

SettingsTab:Toggle({
    Title = "Breach Swap",
    Desc = "Tap attack while jumping: after the delay below it hits with the Breach mace, then swaps to your sword for a crit. No fall height needed. Needs a Breach mace and a sword in the hotbar.",
    Default = false,
    Callback = function(val)
        Cfg.BreachSwap = val
    end,
})

SettingsTab:Slider({
    Title = "Breach Swap Delay",
    Desc = "How long after your tap the swap begins. 5 is about 0.5 seconds, 10 is about 4 seconds, the lowest settings still wait 0.2s.",
    Step = 1,
    Value = {Min = 1, Max = 10, Default = 5},
    Callback = function(val)
        K.breachScale = val
    end,
})

SettingsTab:Section({ Title = "Hitbox Expander" })

SettingsTab:Toggle({
    Title = "Hitbox Expander",
    Desc = "Enlarges enemy hitboxes for your own taps. A swing that just misses is silent-aimed onto the player so it still hits. Separate from Kill Aura.",
    Default = false,
    Callback = function(val)
        K.hitboxOn = val
    end,
})

SettingsTab:Slider({
    Title = "Hitbox Size",
    Desc = "How many blocks bigger the hitbox is on every side.",
    Step = 0.25,
    Value = {Min = 0.25, Max = 1.25, Default = 0.5},
    Callback = function(val)
        K.hitboxSize = math.min(val, 1.25)
    end,
})

SettingsTab:Section({ Title = "Head Turn" })

SettingsTab:Toggle({
    Title = "Head Turn",
    Desc = "Silent aim (Kill Aura, Auto Mace, potions, pearls, webs and the rest) turns your head toward the aim without moving your screen. Other players see the head turn and hold.",
    Default = true,
    Callback = function(val)
        K.headOn = val
        if not val then K.head = nil end
    end,
})

SettingsTab:Toggle({
    Title = "Head Turn On My Rig",
    Desc = "Also turns the head of your own character, the one you see in third person. Camera stays put.",
    Default = true,
    Callback = function(val)
        K.headSelf = val
    end,
})

SettingsTab:Slider({
    Title = "Head Hold (ticks)",
    Desc = "How many ticks the head stays on the aim before easing back to where you look.",
    Step = 1,
    Value = {Min = 1, Max = 20, Default = 10},
    Callback = function(val)
        K.headHold = math.floor(val)
    end,
})

SettingsTab:Section({ Title = "Triggerbot" })

SettingsTab:Toggle({
    Title = "Triggerbot",
    Desc = "Swings for you when your crosshair is on an enemy inside reach with a clear line. Uses the enlarged hitbox when the Hitbox Expander is on. Needs a weapon in hand and a charged swing.",
    Default = false,
    Callback = function(val)
        K.trigOn = val
    end,
})

SettingsTab:Slider({
    Title = "Trigger Delay (ms)",
    Desc = "How long the crosshair must stay on the enemy before the swing fires.",
    Step = 10,
    Value = {Min = 0, Max = 300, Default = 0},
    Callback = function(val)
        K.trigDelay = val / 1000
    end,
})

SettingsTab:Section({ Title = "Mace Wind Boost" })

SettingsTab:Toggle({
    Title = "Mace Wind Boost",
    Desc = "Holding a mace, right click switches to the wind charge, throws it, then returns to the mace. Mouse right click only.",
    Default = false,
    Callback = function(val)
        K.mwcOn = val
    end,
})

SettingsTab:Toggle({
    Title = "Wind Boost Aims Down",
    Desc = "Silent-aims the wind charge at your feet. Off throws it where you look.",
    Default = true,
    Callback = function(val)
        K.mwcDown = val
    end,
})

SettingsTab:Section({ Title = "Elytra Mace" })

SettingsTab:Toggle({
    Title = "Lock Button",
    Desc = "Pins the ELY MACE button so taps never drag it.",
    Default = false,
    Callback = function(val)
        elyLocked = val
    end,
})

SettingsTab:Section({ Title = "Xbow Cart" })

SettingsTab:Slider({
    Title = "Xbow Cart Step Delay",
    Desc = "Ticks between rail, cart, fire and shot. 1 is fastest, raise it if a step misfires.",
    Step = 1,
    Value = {Min = 1, Max = 5, Default = 1},
    Callback = function(val)
        K.XBOW_STEP_TICKS = math.floor(val)
    end,
})

SettingsTab:Slider({
    Title = "Xbow Fire Wait (ticks)",
    Desc = "Ticks the fire step waits to appear before the shot goes. It was fixed at 4. 2 is the fast default, raise it if the shot flies before the fire shows.",
    Step = 1,
    Value = {Min = 1, Max = 6, Default = 2},
    Callback = function(val)
        K.XBOW_FIRE_TICKS = math.floor(val)
    end,
})

SettingsTab:Toggle({
    Title = "Anti-Knockback While Xbow Cart",
    Desc = "Ignores knockback only for the length of an xbow cart run, without turning the global toggle on.",
    Default = true,
    Callback = function(val)
        Cfg.XbowAntiKB = val
    end,
})

SettingsTab:Toggle({
    Title = "Lock Button",
    Desc = "Pins the XBOW CART button so taps never drag it.",
    Default = false,
    Callback = function(val)
        xbowLocked = val
    end,
})

SettingsTab:Toggle({
    Title = "Lock Insta Cart Button",
    Desc = "Pins the INSTA CART button so taps never drag it.",
    Default = false,
    Callback = function(val)
        K.instaLocked = val
    end,
})

SettingsTab:Section({ Title = "Mini Inventory" })

MainTab:Toggle({
    Title = "Anti-Knockback",
    Desc = "Ignores knockback from hits. Always on while enabled here.",
    Default = false,
    Callback = function(val)
        Cfg.AntiKB = val
    end,
})

MainTab:Toggle({
    Title = "Small Inventory",
    Desc = "Small floating inventory. Tap an item, then tap a slot to move it onto your real hotbar.",
    Default = false,
    Callback = function(val)
        if MINI.gui then
            MINI.gui.Enabled = val
            if val then MINI.refresh() end
        end
    end,
})

SettingsTab:Toggle({
    Title = "Show Toggle Button",
    Desc = "Shows a floating INV button that opens and closes the mini inventory.",
    Default = false,
    Callback = function(val)
        if K.miniGui then K.miniGui.Enabled = val end
    end,
})


SettingsTab:Toggle({
    Title = "Lock Window",
    Desc = "Pins the mini inventory so its title bar never drags it.",
    Default = false,
    Callback = function(val)
        MINI.locked = val
    end,
})

CombatTab:Toggle({
    Title = "Xbow Cart Button",
    Desc = "Shows the floating XBOW CART button.",
    Default = false,
    Callback = function(val)
        if xbowGui then xbowGui.Enabled = val end
    end,
})

CombatTab:Toggle({
    Title = "Insta Cart Button",
    Desc = "Shows a floating INSTA CART button: rail, TNT cart, then a normal bow drawn for 0.2s and released at the cart. Needs rail, TNT minecart, bow and arrows in the hotbar.",
    Default = false,
    Callback = function(val)
        if K.instaGui then K.instaGui.Enabled = val end
    end,
})

CombatTab:Toggle({
    Title = "Auto Totem",
    Desc = "Keeps a totem of undying in your offhand and refills it after one pops.",
    Default = false,
    Callback = function(val)
        Cfg.AutoTotem = val
    end,
})

MainTab:Toggle({
    Title = "Auto Cobweb Button",
    Desc = "Shows a floating WEB button. One tap places one cobweb under the nearest enemy within 4 blocks. Needs cobwebs in the hotbar.",
    Default = false,
    Callback = function(val)
        if K.webGui then K.webGui.Enabled = val end
    end,
})

MainTab:Toggle({
    Title = "Lock Cobweb Button",
    Desc = "Pins the WEB button so taps never drag it.",
    Default = false,
    Callback = function(val)
        K.cobwebLocked = val
    end,
})

MainTab:Toggle({
    Title = "Auto Escape Cobweb",
    Desc = "Stuck in a cobweb: throws an ender pearl to a nearby spot with no cobweb. Takes a pearl from your inventory to the hotbar if needed.",
    Default = false,
    Callback = function(val)
        Cfg.AutoEscapeWeb = val
    end,
})

MainTab:Toggle({
    Title = "Smart Gapple",
    Desc = "Eats a golden apple when health is low and an enemy is near. Uses the enchanted one when you are very low.",
    Default = false,
    Callback = function(val)
        Cfg.SmartGapple = val
    end,
})

MainTab:Toggle({
    Title = "Auto Pearl Escape",
    Desc = "At low health with an enemy close, throws an ender pearl away from them toward open space.",
    Default = false,
    Callback = function(val)
        Cfg.AutoPearl = val
    end,
})

MainTab:Toggle({
    Title = "Pearl Catching Button",
    Desc = "Shows a floating CATCH button. One tap: silent aim straight up, throw an ender pearl, then a wind charge. Needs both in the hotbar.",
    Default = false,
    Callback = function(val)
        if K.catchGui then K.catchGui.Enabled = val end
    end,
})

MainTab:Toggle({
    Title = "Lock Pearl Catching Button",
    Desc = "Pins the CATCH button so taps never drag it.",
    Default = false,
    Callback = function(val)
        K.catchLocked = val
    end,
})

MainTab:Slider({
    Title = "Catch Gap (ticks)",
    Desc = "Ticks between the pearl throw and the wind charge throw. 2 matches the old 0.1s gap. Tune this on the live build.",
    Step = 1,
    Value = {Min = 2, Max = 6, Default = 2},
    Callback = function(val)
        K.catchTicks = math.floor(val)
    end,
})

CombatTab:Toggle({
    Title = "Shield Breaker",
    Desc = "Axe hit on a target blocking with a shield, then back to your sword.",
    Default = false,
    Callback = function(val)
        Cfg.ShieldBreaker = val
    end,
})

-- VISUAL TAB

VisualTab:Section({ Title = "ESP" })

VisualTab:Toggle({
    Title = "Name ESP",
    Desc = "Shows player names above their heads.",
    Default = false,
    Callback = function(val)
        espEnabled = val
        if val then
            for _, p in ipairs(Players:GetPlayers()) do
                if p ~= LP then createESP(p) end
            end
        else
            for p in pairs(activeESP) do removeESP(p) end
        end
    end,
})

-- MISC TAB

MiscTab:Section({ Title = "Discord" })

local unloadManeClient

MiscTab:Button({
    Title = "ManeClient Discord",
    Desc = "discord.gg/Gknr9B5nUG, tap to copy",
    Icon = "link",
    Callback = function()
        local ok = pcall(setclipboard, "https://discord.gg/Gknr9B5nUG")
        notify("Discord", ok and "Link copied" or "Clipboard is not available on this executor")
    end,
})

MiscTab:Button({
    Title = "UROUS Discord",
    Desc = "discord.gg/kddmYvzH2, tap to copy",
    Icon = "link",
    Callback = function()
        local ok = pcall(setclipboard, "https://discord.gg/kddmYvzH2")
        notify("Discord", ok and "Link copied" or "Clipboard is not available on this executor")
    end,
})

MiscTab:Section({ Title = "Client" })

MiscTab:Button({
    Title = "Unload ManeClient",
    Desc = "Removes the window, floating buttons, ESP and all hooks.",
    Icon = "power",
    Callback = function()
        if unloadManeClient then unloadManeClient() end
    end,
})

-- ============================================================
-- KEYBINDS + CONFIG SYSTEM
-- ============================================================

local HS = game:GetService("HttpService")
K.FOLDER = "ManeClient"
K.MAX_CONFIGS = 5
local keybindData = {}
local configs = {}

-- ensure folder exists
pcall(function() makefolder(K.FOLDER) end)

local function saveToFile(name, data)
    pcall(function() writefile(K.FOLDER .. "/" .. name .. ".json", HS:JSONEncode(data)) end)
end

local function loadFromFile(name)
    local ok, result = pcall(function()
        return HS:JSONDecode(readfile(K.FOLDER .. "/" .. name .. ".json"))
    end)
    return ok and result or nil
end

-- load persisted configs on start
K.savedCfgs = loadFromFile("configs")
if K.savedCfgs then configs = K.savedCfgs end

-- ============================================================
-- INLINE DROPDOWN KIT
-- chevron "v" triggers, option chips open in a panel under the row.
-- inline panel (not an overlay) so the tab's ScrollingFrame never clips it.
-- ============================================================

local KIT = {
    text     = Color3.fromRGB(235, 235, 240),
    muted    = Color3.fromRGB(150, 150, 160),
    fill     = Color3.fromRGB(255, 255, 255),
    font     = Enum.Font.GothamMedium,
    fontBold = Enum.Font.GothamBold,
    h        = 28,
}

local function mk(class, props, children)
    local inst = Instance.new(class)
    local parent = nil
    for k, v in pairs(props or {}) do
        if k == "Parent" then parent = v else inst[k] = v end
    end
    for _, child in ipairs(children or {}) do child.Parent = inst end
    inst.Parent = parent
    return inst
end

local function kitCorner(r)
    return mk("UICorner", {CornerRadius = UDim.new(0, r)})
end

local function kitStroke(transparency)
    return mk("UIStroke", {
        Color = KIT.fill,
        Transparency = transparency,
        Thickness = 1,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    })
end

local function kitPad(l, r, t, b)
    return mk("UIPadding", {
        PaddingLeft = UDim.new(0, l), PaddingRight = UDim.new(0, r),
        PaddingTop = UDim.new(0, t), PaddingBottom = UDim.new(0, b),
    })
end

local openHost = nil

local function newHost(parent)
    local host = {current = nil, triggers = {}}

    host.frame = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundColor3 = KIT.fill,
        BackgroundTransparency = 0.93,
        BorderSizePixel = 0,
        Parent = parent,
    }, {
        kitCorner(10), kitStroke(0.9), kitPad(10, 10, 8, 8),
        mk("UIListLayout", {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)}),
    })

    host.bar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
        LayoutOrder = 1,
        Parent = host.frame,
    }, {
        mk("UIListLayout", {
            FillDirection = Enum.FillDirection.Horizontal,
            Wraps = true,
            SortOrder = Enum.SortOrder.LayoutOrder,
            VerticalAlignment = Enum.VerticalAlignment.Center,
            Padding = UDim.new(0, 8),
        }),
    })

    host.panel = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
        Visible = false,
        LayoutOrder = 2,
        Parent = host.frame,
    }, {
        mk("UIListLayout", {
            FillDirection = Enum.FillDirection.Horizontal,
            Wraps = true,
            SortOrder = Enum.SortOrder.LayoutOrder,
            Padding = UDim.new(0, 6),
        }),
    })

    local function refreshAll()
        for _, tr in ipairs(host.triggers) do tr.refresh() end
    end

    function host.renderPanel()
        for _, child in ipairs(host.panel:GetChildren()) do
            if child:IsA("TextButton") then child:Destroy() end
        end
        local t = host.current
        if not t then return end
        for i, entry in ipairs(t.values) do
            local on
            if t.multi then
                on = t.get()[entry.value] == true
            else
                on = (t.get() == entry.value)
            end
            local chip = mk("TextButton", {
                Text = entry.text,
                AutoButtonColor = false,
                Font = KIT.font,
                TextSize = 12,
                TextColor3 = on and KIT.text or KIT.muted,
                Size = UDim2.new(0, 0, 0, 26),
                AutomaticSize = Enum.AutomaticSize.X,
                BackgroundColor3 = KIT.fill,
                BackgroundTransparency = on and 0.72 or 0.92,
                BorderSizePixel = 0,
                LayoutOrder = i,
                Parent = host.panel,
            }, {kitCorner(7), kitPad(10, 10, 0, 0)})
            chip.Activated:Connect(function() host.pick(t, entry) end)
        end
    end

    function host.close()
        host.current = nil
        host.panel.Visible = false
        if openHost == host then openHost = nil end
        refreshAll()
    end

    function host.toggle(t)
        if host.current == t then
            host.close()
            return
        end
        if openHost and openHost ~= host then openHost.close() end
        host.current = t
        openHost = host
        host.panel.Visible = true
        host.renderPanel()
        refreshAll()
    end

    function host.pick(t, entry)
        if t.multi then
            local map = t.get()
            t.set(entry.value, not (map[entry.value] == true))
            refreshAll()
            host.renderPanel()
        else
            t.set(entry.value)
            host.close()
        end
    end

    function host.destroy()
        if openHost == host then openHost = nil end
        host.frame:Destroy()
    end

    -- def: label, width, order, values = {{text=, value=}}, multi, get(), set(value[, on])
    function host.addTrigger(def)
        local t = {values = def.values, multi = def.multi, get = def.get, set = def.set}

        local holder = mk("Frame", {
            Size = UDim2.new(0, 0, 0, KIT.h),
            AutomaticSize = Enum.AutomaticSize.X,
            BackgroundTransparency = 1,
            LayoutOrder = def.order,
            Parent = host.bar,
        }, {
            mk("UIListLayout", {
                FillDirection = Enum.FillDirection.Horizontal,
                SortOrder = Enum.SortOrder.LayoutOrder,
                VerticalAlignment = Enum.VerticalAlignment.Center,
                Padding = UDim.new(0, 6),
            }),
        })

        if def.label then
            mk("TextLabel", {
                Text = def.label,
                Font = KIT.font,
                TextSize = 12,
                TextColor3 = KIT.muted,
                BackgroundTransparency = 1,
                Size = UDim2.new(0, 0, 1, 0),
                AutomaticSize = Enum.AutomaticSize.X,
                LayoutOrder = 1,
                Parent = holder,
            })
        end

        local btn = mk("TextButton", {
            Text = "",
            AutoButtonColor = false,
            Size = UDim2.new(0, def.width, 1, 0),
            BackgroundColor3 = KIT.fill,
            BackgroundTransparency = 0.9,
            BorderSizePixel = 0,
            LayoutOrder = 2,
            Parent = holder,
        }, {kitCorner(8), kitStroke(0.88)})

        local valueLabel = mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(1, -30, 1, 0),
            Position = UDim2.new(0, 10, 0, 0),
            Font = KIT.font,
            TextSize = 12,
            TextColor3 = KIT.text,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            Text = "",
            Parent = btn,
        })

        local chevron = mk("TextLabel", {
            Text = "v",
            Font = KIT.fontBold,
            TextSize = 13,
            TextColor3 = KIT.muted,
            BackgroundTransparency = 1,
            AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.new(1, -14, 0.5, 0),
            Size = UDim2.new(0, 14, 0, 14),
            Parent = btn,
        })

        function t.text()
            if t.multi then
                local names, map = {}, t.get()
                for _, e in ipairs(t.values) do
                    if map[e.value] then table.insert(names, e.text) end
                end
                if #names == 0 then return "None" end
                return table.concat(names, ", ")
            end
            local v = t.get()
            for _, e in ipairs(t.values) do
                if e.value == v then return e.text end
            end
            return "--"
        end

        function t.refresh()
            local open = host.current == t
            valueLabel.Text = t.text()
            chevron.Rotation = open and 180 or 0
            chevron.TextColor3 = open and KIT.text or KIT.muted
            btn.BackgroundTransparency = open and 0.82 or 0.9
        end

        btn.Activated:Connect(function() host.toggle(t) end)
        table.insert(host.triggers, t)
        t.refresh()
        return t
    end

    -- ghost button: muted until hovered/clicked
    function host.addGhost(text, order, onClick)
        local b = mk("TextButton", {
            Text = text,
            AutoButtonColor = false,
            Font = KIT.font,
            TextSize = 12,
            TextColor3 = KIT.muted,
            TextTransparency = 0.3,
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            Size = UDim2.new(0, 0, 0, KIT.h),
            AutomaticSize = Enum.AutomaticSize.X,
            LayoutOrder = order,
            Parent = host.bar,
        }, {kitPad(6, 6, 0, 0)})
        b.MouseEnter:Connect(function()
            b.TextColor3 = KIT.text
            b.TextTransparency = 0
        end)
        b.MouseLeave:Connect(function()
            b.TextColor3 = KIT.muted
            b.TextTransparency = 0.3
        end)
        b.Activated:Connect(onClick)
        return b
    end

    return host
end

-- ============================================================
-- KEYBIND MODEL
-- kb = {name, actions = {{slot = 1..9|nil, action = "attack"|"use"|"glide"|"jump"|nil}, ...}, pos*}
-- ============================================================

K.MAX_STEPS = 5

local SLOT_VALUES = {{text = "None"}}
for i = 1, 9 do table.insert(SLOT_VALUES, {text = tostring(i), value = i}) end

local ACTION_VALUES = {
    {text = "None"},
    {text = "Attack", value = "attack"},
    {text = "Use",    value = "use"},
    {text = "Glide",  value = "glide"},
    {text = "Jump",   value = "jump"},
}

-- upgrades the old {slot, slot2, action = "attack+use"} format in place
local function normalizeKb(kb)
    if type(kb.actions) == "table" and #kb.actions > 0 then
        for _, st in ipairs(kb.actions) do st.slot = tonumber(st.slot) end
        return kb
    end
    local act = kb.action or "attack"
    local s1, s2 = tonumber(kb.slot), tonumber(kb.slot2)
    local steps
    if act == "jump" or act == "glide" then
        steps = {{action = act}}
    elseif act == "attack" or act == "use" then
        steps = {{slot = s1, action = act}}
    elseif act == "slot+attack" then
        steps = {{slot = s2, action = "attack"}}
    elseif act == "slot+use" then
        steps = {{slot = s2, action = "use"}}
    else
        local a1, a2 = act:match("^(%a+)%+(%a+)$")
        if a1 then steps = {{slot = s1, action = a1}, {slot = s2, action = a2}} end
    end
    kb.actions = steps or {{slot = s1, action = "attack"}}
    kb.action, kb.slot, kb.slot2 = nil, nil, nil
    return kb
end

local function copyKb(kb)
    local steps = {}
    for _, st in ipairs(kb.actions or {}) do
        table.insert(steps, {slot = st.slot, action = st.action})
    end
    return {
        name = kb.name, actions = steps, locked = kb.locked,
        posXS = kb.posXS, posXO = kb.posXO, posYS = kb.posYS, posYO = kb.posYO,
        scale = kb.scale, rot = kb.rot,
    }
end

-- one job step per K.KB_STEP_DELAY: Hands consumes queued actions on the next tick, so steps closer
-- together than a tick would run their action under the wrong slot
K.KB_STEP_DELAY = 0.1

local function runKeybind(kb)
    if kb.running then return end
    kb.running = true
    local prevSlot = Hands.inv.selected
    local swapped = false
    local steps = kb.actions or {}
    pcall(function()
        for i, step in ipairs(steps) do
            local slot = tonumber(step.slot)
            if slot then
                Hands.select(slot)
                swapped = true
            end
            local act = step.action
            if act == "attack" then
                Input.setVirtual("attack", true)
                Input.setVirtual("attack", false)
            elseif act == "use" then
                Input.setVirtual("use", true)
                task.wait(0.0001)
                Input.setVirtual("use", false)
            elseif act == "jump" then
                Input.setVirtual("jump", true)
                task.wait(0.1)
                Input.setVirtual("jump", false)
            elseif act == "glide" then
                -- double jump to start gliding
                Input.setVirtual("jump", true)
                task.wait(0.08)
                Input.setVirtual("jump", false)
                task.wait(0.1)
                Input.setVirtual("jump", true)
                task.wait(0.08)
                Input.setVirtual("jump", false)
            end
            if i < #steps then task.wait(K.KB_STEP_DELAY) end
        end
        if swapped and prevSlot and Hands.inv.selected ~= prevSlot then
            task.wait(0.06)
            Hands.select(prevSlot)
        end
    end)
    kb.running = false
end

-- floating keybind button factory
local keybindsLocked = false

local function spawnKeybindButton(kb)
    if kb.gui then kb.gui:Destroy() end
    if kb.locked == nil then kb.locked = keybindsLocked end
    local gui = Instance.new("ScreenGui")
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = LP:WaitForChild("PlayerGui")

    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(0, 72, 0, 72)
    btn.Position = UDim2.new(kb.posXS or 1, kb.posXO or -170, kb.posYS or 0.5, kb.posYO or 0)
    btn.BackgroundColor3 = Color3.fromRGB(13,13,17)
    btn.BackgroundTransparency = 0.1
    btn.TextColor3 = Color3.fromRGB(210,210,210)
    btn.Text = kb.name or "BTN"
    btn.Font = Enum.Font.GothamBold
    btn.TextSize = 11
    btn.BorderSizePixel = 0
    btn.Parent = gui
    local c = Instance.new("UICorner") c.CornerRadius = UDim.new(0,10) c.Parent = btn
    local s = Instance.new("UIStroke") s.Color = Color3.fromRGB(50,50,80) s.Thickness = 1 s.Parent = btn

    kb.baseSize = kb.baseSize or btn.Size
    kb.scale = kb.scale or 1
    kb.rot = kb.rot or 0
    kb.corner = c

    local drag, ds, sp, wd, fired = false, nil, nil, false, false
    btn.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            drag = true; wd = false; ds = i.Position; sp = btn.Position
            if kb.locked and not K.customizeOn then fired = true; task.spawn(runKeybind, kb) end
        end
    end)
    btn.InputChanged:Connect(function(i)
        if drag and K.customizeOn and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMove) then
            local d = i.Position - ds
            if math.abs(d.X) > 10 or math.abs(d.Y) > 10 then wd = true end
            btn.Position = UDim2.new(sp.X.Scale, sp.X.Offset + d.X, sp.Y.Scale, sp.Y.Offset + d.Y)
            kb.posXS = sp.X.Scale; kb.posXO = sp.X.Offset + d.X
            kb.posYS = sp.Y.Scale; kb.posYO = sp.Y.Offset + d.Y
        end
    end)
    btn.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            drag = false
            if not wd and not fired and not K.customizeOn then task.spawn(runKeybind, kb) end
            fired = false
        end
    end)
    kb.gui = gui
    pcall(K.applyButtonStyle, kb)
end

-- restore saved keybind buttons on load
K.savedKbs = loadFromFile("keybinds")
if K.savedKbs then
    for _, kb in ipairs(K.savedKbs) do
        kb.gui = nil
        normalizeKb(kb)
        table.insert(keybindData, kb)
        spawnKeybindButton(kb)
    end
end

local function persistKeybinds()
    local clean = {}
    for _, kb in ipairs(keybindData) do
        table.insert(clean, copyKb(kb))
    end
    saveToFile("keybinds", clean)
end

-- KEYBINDS TAB

KeybindsTab:Section({ Title = "New Button" })

local builder = {name = "", steps = {{slot = 1, action = "attack"}}}
local builderRoot = mk("Frame", {
    Name = "KeybindBuilder",
    Size = UDim2.new(1, 0, 0, 0),
    AutomaticSize = Enum.AutomaticSize.Y,
    BackgroundTransparency = 1,
    Parent = KeybindsTab.UIElements.ContainerFrame,
}, {
    mk("UIListLayout", {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6)}),
})
local builderHosts = {}

local function renderBuilder()
    for _, h in ipairs(builderHosts) do h.destroy() end
    builderHosts = {}

    for i, step in ipairs(builder.steps) do
        local host = newHost(builderRoot)
        host.frame.LayoutOrder = i
        table.insert(builderHosts, host)

        -- name: input on the first row, plain label on the rest
        if i == 1 then
            local box = mk("TextBox", {
                Text = builder.name,
                PlaceholderText = "Button name",
                PlaceholderColor3 = KIT.muted,
                ClearTextOnFocus = false,
                Font = KIT.font,
                TextSize = 12,
                TextColor3 = KIT.text,
                TextXAlignment = Enum.TextXAlignment.Left,
                Size = UDim2.new(0, 112, 0, KIT.h),
                BackgroundColor3 = KIT.fill,
                BackgroundTransparency = 0.9,
                BorderSizePixel = 0,
                LayoutOrder = 1,
                Parent = host.bar,
            }, {kitCorner(8), kitStroke(0.88), kitPad(10, 10, 0, 0)})
            box:GetPropertyChangedSignal("Text"):Connect(function() builder.name = box.Text end)
        else
            mk("TextLabel", {
                Text = "Action " .. i,
                Font = KIT.font,
                TextSize = 12,
                TextColor3 = KIT.muted,
                TextXAlignment = Enum.TextXAlignment.Left,
                BackgroundTransparency = 1,
                Size = UDim2.new(0, 112, 0, KIT.h),
                LayoutOrder = 1,
                Parent = host.bar,
            }, {kitPad(10, 0, 0, 0)})
        end

        host.addTrigger({
            label = "Slot:", width = 62, order = 2, values = SLOT_VALUES,
            get = function() return step.slot end,
            set = function(v) step.slot = v end,
        })

        host.addTrigger({
            label = "Action:", width = 96, order = 3, values = ACTION_VALUES,
            get = function() return step.action end,
            set = function(v) step.action = v end,
        })

        if i == #builder.steps and #builder.steps < K.MAX_STEPS then
            host.addGhost(i == 1 and "+ Add Second Action" or "+ Add Another Action", 4, function()
                table.insert(builder.steps, {})
                renderBuilder()
            end)
        end

        if i > 1 then
            host.addGhost("x", 5, function()
                table.remove(builder.steps, i)
                renderBuilder()
            end)
        end
    end
end

renderBuilder()

KeybindsTab:Button({
    Title = "Add Button",
    Desc = "Spawns a draggable floating button with the settings above.",
    Icon = "plus",
    Callback = function()
        local steps = {}
        for _, st in ipairs(builder.steps) do
            if st.slot or st.action then
                table.insert(steps, {slot = st.slot, action = st.action})
            end
        end
        if #steps == 0 then steps[1] = {slot = 1, action = "attack"} end
        local kb = {
            name    = builder.name ~= "" and builder.name or "BTN",
            actions = steps,
            posXS = 1, posXO = -170, posYS = 0.5, posYO = 0,
        }
        table.insert(keybindData, kb)
        spawnKeybindButton(kb)
        persistKeybinds()
    end,
})

KeybindsTab:Section({ Title = "Active Buttons" })

KeybindsTab:Toggle({
    Title = "Lock All Buttons",
    Desc = "Prevents all floating keybind buttons from being dragged.",
    Default = false,
    Callback = function(val)
        keybindsLocked = val
        -- update all existing buttons
        for _, kb in ipairs(keybindData) do
            kb.locked = val
        end
    end,
})

KeybindsTab:Button({
    Title = "Remove Last Button",
    Desc = "Removes the most recently added floating button.",
    Icon = "trash",
    Callback = function()
        if #keybindData == 0 then return end
        local kb = table.remove(keybindData)
        if kb.gui then kb.gui:Destroy() end
        persistKeybinds()
    end,
})

KeybindsTab:Button({
    Title = "Remove All Buttons",
    Desc = "Clears all floating buttons.",
    Icon = "trash",
    Callback = function()
        for _, kb in ipairs(keybindData) do if kb.gui then kb.gui:Destroy() end end
        keybindData = {}
        persistKeybinds()
    end,
})

local potionEnabled
local potionHost
K.pendingConfigName = ""
local slotButtons = {}

local function slotDesc(idx)
    return configs[idx] and ("Load: " .. configs[idx].name) or "Empty"
end

local function refreshSlots()
    for idx, btn in pairs(slotButtons) do
        pcall(function() btn:SetDesc(slotDesc(idx)) end)
    end
end

ConfigTab:Section({ Title = "Save Config" })

ConfigTab:Input({
    Title = "Config Name",
    Desc = "Name for this config (max 5 configs)",
    Placeholder = "e.g. PVP Setup",
    Value = "",
    Callback = function(v) K.pendingConfigName = v end,
})

ConfigTab:Button({
    Title = "Save Config",
    Desc = "Saves keybinds, Auto Mace, lunge speed and potion selection.",
    Icon = "save",
    Callback = function()
        if #configs >= K.MAX_CONFIGS then
            notify("Config", "All " .. K.MAX_CONFIGS .. " slots are full, delete one first")
            return
        end
        local name = K.pendingConfigName ~= "" and K.pendingConfigName or ("Config " .. (#configs + 1))
        local kbCopy = {}
        for _, kb in ipairs(keybindData) do
            table.insert(kbCopy, copyKb(kb))
        end
        table.insert(configs, {
            name       = name,
            keybinds   = kbCopy,
            autoMace   = Cfg.AutoMace,
            lungeSpeed = K.lunge_speed,
            lungeEquip = K.windcharge_id,
            potions    = {
                swiftness       = potionEnabled.swiftness == true,
                strength        = potionEnabled.strength == true,
                fire_resistance = potionEnabled.fire_resistance == true,
            },
        })
        saveToFile("configs", configs)
        refreshSlots()
        notify("Config", "Saved " .. name)
    end,
})

ConfigTab:Section({ Title = "Load / Delete Config" })

for i = 1, K.MAX_CONFIGS do
    local idx = i
    slotButtons[idx] = ConfigTab:Button({
        Title = "Slot " .. i,
        Desc = slotDesc(idx),
        Icon = "folder",
        Callback = function()
            local cfg = configs[idx]
            if not cfg then return end
            for _, kb in ipairs(keybindData) do if kb.gui then kb.gui:Destroy() end end
            keybindData = {}
            for _, kb in ipairs(cfg.keybinds or {}) do
                local newKb = copyKb(normalizeKb(kb))
                table.insert(keybindData, newKb)
                spawnKeybindButton(newKb)
            end
            Cfg.AutoMace = cfg.autoMace or false
            pcall(function() autoMaceToggle:Set(Cfg.AutoMace) end)
            K.lunge_speed = cfg.lungeSpeed or 0.1
            K.windcharge_id = K.normalizeItemId(cfg.lungeEquip or "wind_charge")
            pcall(function() lungeEquipInput:Set(K.windcharge_id) end)
            if cfg.potions and potionEnabled then
                for potionType in pairs(potionEnabled) do
                    potionEnabled[potionType] = cfg.potions[potionType] == true
                end
                if potionHost then
                    for _, tr in ipairs(potionHost.triggers) do tr.refresh() end
                end
            end
            persistKeybinds()
            notify("Config", "Loaded " .. cfg.name)
        end,
    })
end

ConfigTab:Button({
    Title = "Delete Last Config",
    Desc = "Removes the most recently saved config.",
    Icon = "trash",
    Callback = function()
        if #configs == 0 then return end
        local removed = table.remove(configs)
        saveToFile("configs", configs)
        refreshSlots()
        notify("Config", "Deleted " .. removed.name)
    end,
})

-- AUTO POTION TAB

-- potion type IDs match inventory dump exactly
local POTION_TYPES = {
    strength       = "strength",
    swiftness      = "swiftness",
    fire_resistance = "fire_resistance",
}
potionEnabled = {
    strength        = false,
    swiftness       = false,
    fire_resistance = false,
}
local lastPotionThrow = {
    strength        = 0,
    swiftness       = 0,
    fire_resistance = 0,
}
local potionBusy = false

local function findPotionInHotbar(potionType)
    for i = 1, 9 do
        local item = Hands.inv.hotbar[i]
        if item and item.id == "splash_potion" and item.potion == potionType then
            return i
        end
    end
    return nil
end

local function findPotionInInventory(potionType)
    for k, item in pairs(Hands.inv.inventory) do
        if type(k) == "number" and item and item.id == "splash_potion" and item.potion == potionType then
            return k
        end
    end
    return nil
end

-- polls until cond() holds or the timeout runs out; the server confirms every inv packet with an "inv" event
local function waitFor(cond, timeout)
    local t0 = os.clock()
    while os.clock() - t0 < timeout do
        if cond() then return true end
        task.wait(0.03)
    end
    return cond() and true or false
end

local function isPotion(stack, potionType)
    return stack ~= nil and stack.id == "splash_potion" and stack.potion == potionType
end

K.POTION_STEP  = 0.06   -- one tick plus margin: Hands runs a queued use on the next tick
K.POTION_ORDER = {"swiftness", "strength", "fire_resistance"}
K.POTION_NAMES = {swiftness = "Speed", strength = "Strength", fire_resistance = "Fire Resistance"}
K.potionWarn = {}

-- the Effects attribute sits on the Player (not the character), the game's StatusEffects.decode turns it into
-- {name = {ticks = ...}}, exactly what its own effect HUD reads
K.POTION_EFFECT = {swiftness = {"speed", "swiftness"}, strength = {"strength"}, fire_resistance = {"fire_resistance"}}
K.potionRetry = {}
do
    local ok, m = pcall(resolveModule, Shared, "Systems.StatusEffects")
    if ok and type(m) == "table" and type(m.decode) == "function" then K.statusEffects = m end
end

local function potionEffectActive(potionType)
    local raw = LP:GetAttribute("Effects")
    if type(raw) ~= "string" or raw == "" then return false end
    local names = K.POTION_EFFECT[potionType] or {potionType}
    if K.statusEffects then
        local ok, fx = pcall(K.statusEffects.decode, raw)
        if ok and type(fx) == "table" then
            for _, name in ipairs(names) do
                local e = fx[name]
                if e and (type(e) ~= "table" or (e.ticks or 1) > 0) then return true end
            end
            return false
        end
    end
    for _, name in ipairs(names) do
        if raw:find(name, 1, true) then return true end
    end
    return false
end

local function enabledPotionTypes(dueOnly)
    local list = {}
    for _, potionType in ipairs(K.POTION_ORDER) do
        if potionEnabled[potionType] then
            if not dueOnly or (not potionEffectActive(potionType)
                and tick() - lastPotionThrow[potionType] >= 3
                and tick() >= (K.potionRetry[potionType] or 0)) then
                table.insert(list, potionType)
            end
        end
    end
    return list
end

-- inventory slots: hotbar 1-9, offhand 10, main inventory 11-37 (index + 10), armor 101-104
-- [slot map | build 2026-11-29 dump c27578 InventoryScreen.stackAt | read from dump, not confirmed live]
local function invClick(slot)
    Net.send({a = "inv", op = "click", slot = slot, shift = false, right = false})
end

-- hotbar slots to park potions in: empty ones first, then the selected slot and the rest;
-- slots that already hold a wanted potion are never touched
local function pickParkingSlots(count, reserved, prevSlot)
    local slots = {}
    for i = 1, 9 do
        if not reserved[i] and Hands.inv.hotbar[i] == nil then table.insert(slots, i) end
    end
    local order = {prevSlot}
    for i = 1, 9 do
        if i ~= prevSlot then table.insert(order, i) end
    end
    for _, i in ipairs(order) do
        if #slots >= count then break end
        if not reserved[i] and Hands.inv.hotbar[i] ~= nil then table.insert(slots, i) end
    end
    while #slots > count do table.remove(slots) end
    return slots
end

-- aim down once, then per potion: select it, hold use until the game has taken the use, release, and confirm the stack
-- went down. A failed one is retried once. About 0.1s per potion.
-- silent aim straight down for the whole run: this tick hook sets it before the game reads your look on every tick, and the
-- normal post-tick restore gives your real look back afterwards
K.potionAimUntil = 0

function K.potionAimTick(state)
    if os.clock() < K.potionAimUntil and isAlive() then
        silentLook(Controller.yaw, -math.rad(85))
    end
end

-- per potion: select it, hold use until the game has taken the use, release, confirm the stack went down, up to 3 tries
function K.lobPotions(list)
    for _, entry in ipairs(list) do
        K.potionAimUntil = os.clock() + 1.5
        local startStack = Hands.inv.hotbar[entry.slot]
        local startCount = startStack and (startStack.count or 1) or 1
        local function consumed()
            local it = Hands.inv.hotbar[entry.slot]
            return it == nil or it.id ~= "splash_potion" or it.potion ~= entry.type or (it.count or 1) < startCount
        end
        for attempt = 1, 3 do
            Hands.select(entry.slot)
            task.wait(0.05)
            Input.setVirtual("use", true)
            if u116_queue then
                waitFor(function() return u116_queue.uses == 0 end, 0.4)
            end
            task.wait(0.03)
            Input.setVirtual("use", false)
            if waitFor(consumed, 0.5) then break end
            K.potionAimUntil = os.clock() + 1.5
        end
        entry.done = consumed()
    end
    K.potionAimUntil = 0
end

-- one potion from the inventory onto a hotbar slot: the hotbar-number swap first, then the cursor clicks the game's own
-- inventory screen uses if the swap did not land. Never leaves an item on the cursor.
-- what potion-like stacks the hub can see, so a "not found" is never a mystery
function K.potionSummary()
    local seen = {}
    local function add(st, where)
        if st and tostring(st.id):find("potion") then
            table.insert(seen, where .. " " .. tostring(st.id) .. ":" .. tostring(st.potion) .. " x" .. tostring(st.count or 1))
        end
    end
    for i = 1, 9 do add(Hands.inv.hotbar[i], "hotbar") end
    for k, st in pairs(Hands.inv.inventory) do
        if type(k) == "number" then add(st, "inv") end
    end
    if #seen == 0 then return "no potion items at all" end
    return table.concat(seen, ", ", 1, math.min(#seen, 6))
end

function K.parkPotion(mv, hbSlot)
    local function landed() return isPotion(Hands.inv.hotbar[hbSlot], mv.type) end
    local function dropCursor()
        if Hands.inv.cursor ~= nil then
            invClick(mv.invSlot)
            waitFor(function() return Hands.inv.cursor == nil end, 0.6)
        end
    end
    Net.send({a = "inv", op = "key", slot = mv.invSlot, target = hbSlot})
    if waitFor(landed, 0.35) then return true end
    invClick(mv.invSlot)
    if waitFor(function() return isPotion(Hands.inv.cursor, mv.type) end, 0.6) then
        invClick(hbSlot)
        waitFor(landed, 0.6)
    end
    dropCursor()
    return landed()
end

-- the reverse: what the potion displaced goes back to its hotbar slot, and leftover potions go back to the inventory
function K.unparkPotion(p)
    local function restored()
        local now = Hands.inv.hotbar[p.slot]
        if p.displaced then return now ~= nil and now.id == p.displaced.id end
        return not (now ~= nil and now.id == "splash_potion")
    end
    if restored() then return true end
    Net.send({a = "inv", op = "key", slot = p.invSlot, target = p.slot})
    if waitFor(restored, 0.35) then return true end
    invClick(p.invSlot)
    if waitFor(function() return Hands.inv.cursor ~= nil end, 0.6) then
        invClick(p.slot)
        waitFor(restored, 0.6)
    end
    if Hands.inv.cursor ~= nil then
        invClick(p.invSlot)
        waitFor(function() return Hands.inv.cursor == nil end, 0.6)
    end
    return restored()
end

-- Potions | one tap: park every wanted potion on the hotbar with hotbar-number swaps (no cursor), splash them all,
-- then swap everything back
local function throwPotions(types)
    if potionBusy or not isAlive() then return end
    potionBusy = true
    local prevSlot = Hands.inv.selected
    local order = {}
    for i, t in ipairs(K.POTION_ORDER) do order[t] = i end
    local list, pending, reserved, missing, parked, stuck = {}, {}, {}, {}, {}, {}
    local why = {}

    local ok, err = pcall(function()
        -- 1. what is on the hotbar already, and what has to come out of the inventory
        for _, potionType in ipairs(types) do
            local hb = findPotionInHotbar(potionType)
            if hb then
                table.insert(list, {slot = hb, type = potionType})
                reserved[hb] = true
            else
                local idx = findPotionInInventory(potionType)
                if idx then
                    table.insert(pending, {type = potionType, invSlot = idx + 10})
                else
                    table.insert(missing, potionType)
                    why[potionType] = "no splash_potion:" .. potionType .. " in the hotbar or inventory. I can see: " .. K.potionSummary()
                end
            end
        end

        -- 2. every missing potion goes onto the hotbar in one inventory session
        if #pending > 0 then
            local targets = pickParkingSlots(#pending, reserved, prevSlot)
            Net.send({a = "inv", op = "open"})
            task.wait(0.08)
            for i, mv in ipairs(pending) do
                local hb = targets[i]
                if hb then
                    local displaced = Hands.inv.hotbar[hb]
                    if K.parkPotion(mv, hb) then
                        table.insert(parked, {slot = hb, invSlot = mv.invSlot, displaced = displaced})
                        table.insert(list, {slot = hb, type = mv.type})
                    else
                        table.insert(missing, mv.type)
                        why[mv.type] = "found in the inventory but moving it to the hotbar failed (swap and clicks)"
                    end
                else
                    table.insert(missing, mv.type)
                    why[mv.type] = "no hotbar slot was free to put it in"
                end
            end
            Net.send({a = "inv", op = "close"})
            task.wait(0.12) -- a throw is ignored while the server still has the inventory open
        end

        -- 3. splash them all, aimed straight down
        if #list > 0 then
            table.sort(list, function(a, b) return order[a.type] < order[b.type] end)
            K.lobPotions(list)
            for _, e in ipairs(list) do
                if e.done then
                    lastPotionThrow[e.type] = tick()
                else
                    table.insert(missing, e.type)
                    why[e.type] = "it was on the hotbar but the game did not take the throw"
                end
            end
        end

        -- 4. put back what the potions displaced
        if #parked > 0 then
            Net.send({a = "inv", op = "open"})
            task.wait(0.08)
            for _, p in ipairs(parked) do
                if not K.unparkPotion(p) then table.insert(stuck, p) end
            end
            Net.send({a = "inv", op = "close"})
            task.wait(0.1)
        end
        pcall(Hands.select, prevSlot)
    end)
    K.potionAimUntil = 0
    if not ok then warn("[maneclient] potions: " .. tostring(err)) end

    for _, potionType in ipairs(missing) do
        K.potionRetry[potionType] = tick() + 10
        if tick() - (K.potionWarn[potionType] or -100) > 30 then
            K.potionWarn[potionType] = tick()
            notify("Potions", (K.POTION_NAMES[potionType] or potionType) .. " was not thrown: " .. (why[potionType] or "unknown reason"))
        end
    end
    if #stuck > 0 then notify("Potions", "Could not put every hotbar item back, check your hotbar") end
    potionBusy = false
end

_G.ManeAutoPotion = false

K.autoPotionClock = 0
track(RunService.Heartbeat:Connect(function(dt)
    if not _G.ManeAutoPotion then return end
    K.autoPotionClock = K.autoPotionClock + dt
    if K.autoPotionClock < 0.25 then return end
    K.autoPotionClock = 0
    if potionBusy or not isAlive() then return end
    local due = enabledPotionTypes(true)
    if #due > 0 then task.spawn(throwPotions, due) end
end))

-- floating potion button
local potionFloatGui = Instance.new("ScreenGui")
potionFloatGui.ResetOnSpawn = false
potionFloatGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
potionFloatGui.Parent = LP:WaitForChild("PlayerGui")
potionFloatGui.Enabled = false

local potionFloatBtn = Instance.new("TextButton")
potionFloatBtn.Size = UDim2.new(0, 72, 0, 72)
potionFloatBtn.Position = UDim2.new(1, -260, 0.5, 0)
potionFloatBtn.BackgroundColor3 = Color3.fromRGB(13,13,17)
potionFloatBtn.BackgroundTransparency = 0.1
potionFloatBtn.TextColor3 = Color3.fromRGB(210,210,210)
potionFloatBtn.Text = "POTION"
potionFloatBtn.Font = Enum.Font.GothamBold
potionFloatBtn.TextSize = 11
potionFloatBtn.BorderSizePixel = 0
potionFloatBtn.Parent = potionFloatGui
local pfc = Instance.new("UICorner") pfc.CornerRadius = UDim.new(0,10) pfc.Parent = potionFloatBtn
local pfs = Instance.new("UIStroke") pfs.Color = Color3.fromRGB(50,50,80) pfs.Thickness = 1 pfs.Parent = potionFloatBtn

local potionBtnLocked = false
local pfDrag, pfDs, pfSp, pfWd = false, nil, nil, false
potionFloatBtn.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
        pfDrag = true; pfWd = false; pfDs = i.Position; pfSp = potionFloatBtn.Position
    end
end)
potionFloatBtn.InputChanged:Connect(function(i)
    if pfDrag and not potionBtnLocked and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMove) then
        local d = i.Position - pfDs
        if math.abs(d.X) > 10 or math.abs(d.Y) > 10 then pfWd = true end
        potionFloatBtn.Position = UDim2.new(pfSp.X.Scale, pfSp.X.Offset + d.X, pfSp.Y.Scale, pfSp.Y.Offset + d.Y)
    end
end)
potionFloatBtn.InputEnded:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
        pfDrag = false
        if not pfWd then
            task.spawn(function()
                local list = enabledPotionTypes(false)
                if #list == 0 then
                    notify("Potions", "Pick a potion in the Potion tab first")
                    return
                end
                throwPotions(list)
            end)
        end
    end
end)

PotionTab:Section({ Title = "Auto Splash Potion" })

PotionTab:Toggle({
    Title = "Show Potion Button",
    Desc = "Shows a floating button that throws all selected potions at once.",
    Default = false,
    Callback = function(val)
        potionFloatGui.Enabled = val
    end,
})

PotionTab:Toggle({
    Title = "Lock Potion Button",
    Desc = "Prevents the floating potion button from being dragged.",
    Default = false,
    Callback = function(val)
        potionBtnLocked = val
    end,
})

PotionTab:Section({ Title = "Select Potions" })

potionHost = newHost(PotionTab.UIElements.ContainerFrame)
potionHost.addTrigger({
    label = "Potions:", width = 200, order = 1, multi = true,
    values = {
        {text = "Speed",           value = "swiftness"},
        {text = "Strength",        value = "strength"},
        {text = "Fire Resistance", value = "fire_resistance"},
    },
    get = function() return potionEnabled end,
    set = function(v, on) potionEnabled[v] = on end,
})

PotionTab:Section({ Title = "Auto Throw" })

PotionTab:Toggle({
    Title = "Auto Throw",
    Desc = "Throws an enabled potion again the moment its effect runs out.",
    Default = false,
    Callback = function(val)
        -- reset timers so it throws immediately on enable
        if val then
            for k in pairs(lastPotionThrow) do lastPotionThrow[k] = 0 end
        end
        -- store in a flag
        _G.ManeAutoPotion = val
    end,
})

PotionTab:Button({
    Title = "Throw Now",
    Desc = "Immediately throws all selected potions.",
    Icon = "flask",
    Callback = function()
        task.spawn(function()
            local list = enabledPotionTypes(false)
            for _, potionType in ipairs(list) do lastPotionThrow[potionType] = 0 end
            throwPotions(list)
        end)
    end,
})

K.XBOW_REACH = 4.5
K.XBOW_STEP_TICKS = 1
K.XBOW_FIRE_TICKS = 2
local xbowJob = nil

local function hotbarKindSlot(kind)
    return (findHotbarSlot(function(it)
        local def = Items.def(it)
        return def and def.kind == kind
    end))
end

local lastCartSlot = nil
local restocking = false

local function isCartStack(stack)
    if not stack then return false end
    local def = Items.def(stack)
    return def ~= nil and def.kind == "tntcart"
end

local function ensureCartStock(force)
    if restocking or xbowJob or potionBusy or not isAlive() then return end
    if not force and not lastCartSlot then return end
    if hotbarKindSlot("tntcart") then return end
    local invIndex = nil
    for k, item in pairs(Hands.inv.inventory) do
        if type(k) == "number" and isCartStack(item) then
            invIndex = k
            break
        end
    end
    if not invIndex then return end
    local targetSlot = lastCartSlot
    if not (targetSlot and Hands.inv.hotbar[targetSlot] == nil) then
        targetSlot = nil
        for i = 1, 9 do
            if Hands.inv.hotbar[i] == nil then
                targetSlot = i
                break
            end
        end
    end
    if not targetSlot then return end
    restocking = true
    local invSlot = invIndex + 10
    pcall(function()
        Net.send({a = "inv", op = "open"})
        task.wait(0.1)
        invClick(invSlot)
        if waitFor(function() return isCartStack(Hands.inv.cursor) end, 0.8) then
            invClick(targetSlot)
            waitFor(function() return isCartStack(Hands.inv.hotbar[targetSlot]) end, 0.8)
            if Hands.inv.cursor ~= nil then
                invClick(invSlot)
                waitFor(function() return Hands.inv.cursor == nil end, 0.8)
            end
        end
        Net.send({a = "inv", op = "close"})
        task.wait(0.1)
    end)
    restocking = false
end

K.restockClock = 0
track(RunService.Heartbeat:Connect(function(dt)
    K.restockClock = K.restockClock + dt
    if K.restockClock < 1 then return end
    K.restockClock = 0
    if lastCartSlot and not restocking then task.spawn(ensureCartStock, false) end
end))

local function xbowAimPoint(base, eye, filter)
    local delta = base - eye
    if delta.Magnitude < 1e-4 then return base end
    local hit = World.blockRay(eye, delta.Unit, 8, filter)
    return hit and hit.pos or base
end

-- the real TNT cart entity, found the way the game's own pickCart does: a Model with a CartId attribute under
-- World.folder.Carts, its pivot in studs, divided by Config.BLOCK for block units. Returns the middle of the cart box.
function K.findCart(near, maxDist)
    local folder = World.folder
    local carts = folder and folder:FindFirstChild("Carts")
    if not carts then return nil end
    local best, bestD = nil, maxDist
    for _, m in ipairs(carts:GetChildren()) do
        if m:IsA("Model") and m:GetAttribute("CartId") then
            local pos = m:GetPivot().Position / Config.BLOCK
            local d = (pos - near).Magnitude
            if d <= bestD then best, bestD = pos + Vector3.new(0, 0.35, 0), d end
        end
    end
    return best
end

-- is there fire in the block cell centred on cellCenter (block units)
function K.fireAt(cellCenter)
    local folder = World.folder
    local fire = folder and folder:FindFirstChild("Fire")
    if not fire then return false end
    for _, part in ipairs(fire:GetChildren()) do
        if part:IsA("BasePart") and (part.Position / Config.BLOCK - cellCenter).Magnitude < 0.3 then return true end
    end
    return false
end

function K.rayHitsBox(origin, dir, maxT, center, half)
    local tmin, tmax = 0, maxT
    for _, axis in ipairs({"X", "Y", "Z"}) do
        local o, d = origin[axis], dir[axis]
        local lo, hi = center[axis] - half, center[axis] + half
        if math.abs(d) < 1e-9 then
            if o < lo or o > hi then return false end
        else
            local t1, t2 = (lo - o) / d, (hi - o) / d
            if t1 > t2 then t1, t2 = t2, t1 end
            tmin = math.max(tmin, t1)
            tmax = math.min(tmax, t2)
            if tmin > tmax then return false end
        end
    end
    return true
end

-- aim point on the cart whose line from the eye crosses no fire cell and no solid block, the arrow cannot clip the fire
function K.cartAimPoint(eye, center)
    local cells = {}
    local fire = World.folder and World.folder:FindFirstChild("Fire")
    if fire then
        for _, part in ipairs(fire:GetChildren()) do
            if part:IsA("BasePart") then table.insert(cells, part.Position / Config.BLOCK) end
        end
    end
    -- the cart box is 0.98 wide and 0.7 tall; center is its middle, offsets are tried from the middle outwards
    local candidates = {center}
    for _, off in ipairs({
        {0, 0.3, 0}, {0.3, 0, 0}, {-0.3, 0, 0}, {0, 0, 0.3}, {0, 0, -0.3},
        {0.3, 0.3, 0}, {-0.3, 0.3, 0}, {0, 0.3, 0.3}, {0, 0.3, -0.3},
        {0.4, 0.2, 0.4}, {-0.4, 0.2, 0.4}, {0.4, 0.2, -0.4}, {-0.4, 0.2, -0.4},
        {0, -0.25, 0}, {0.4, 0, 0}, {-0.4, 0, 0}, {0, 0, 0.4}, {0, 0, -0.4},
    }) do
        table.insert(candidates, center + Vector3.new(off[1], off[2], off[3]))
    end
    for _, point in ipairs(candidates) do
        local delta = point - eye
        local dist = delta.Magnitude
        if dist > 1e-4 then
            local dir = delta.Unit
            local clear = true
            for _, cell in ipairs(cells) do
                if K.rayHitsBox(eye, dir, dist, cell, 0.5) then clear = false break end
            end
            if clear then
                local wall = World.blockRay(eye, dir, dist, {"Solid"})
                if not wall or wall.dist >= dist - 0.05 then return point end
            end
        end
    end
    return center
end

K.INSTA_DRAW = 0.2 -- seconds the normal bow is drawn before the release

local function finishXbow(job)
    Input.setVirtual("use", false)
    if Hands.using and (Hands.using.kind == "crossbow" or Hands.using.kind == "bow") then pcall(Hands.stopUsing, false) end
    if u116_queue and Hands.inv.selected ~= job.prevSlot then u116_queue.select = job.prevSlot end
    xbowJob = nil
    task.delay(0.15, ensureCartStock)
end

local function onXbowTick(state)
    local job = xbowJob
    if not job then return end
    if not state or not isAlive() or not u116_queue then
        finishXbow(job)
        return
    end
    local tick = Controller.tickCount
    local step = job.steps[job.idx]
    local eye = Controller.eye()
    local function aimAt(point)
        local delta = point - eye
        if delta.Magnitude > 1e-4 then
            local unit = delta.Unit
            silentLook(math.atan2(-unit.X, -unit.Z), math.asin(math.clamp(unit.Y, -0.999, 0.999)))
        end
    end
    if eye then
        if job.holdAim and tick <= job.holdAim.untilTick then
            -- the bow release is processed after this hook, so the aim stays on for one more tick
            aimAt(job.holdAim.point)
        elseif step and step.kind == "use" then
            if step.rail then
                aimAt(xbowAimPoint(job.floor, eye, {"Solid"}))
            elseif step.fire then
                aimAt(xbowAimPoint(job.fireFloor, eye, {"Solid"}))
            elseif step.cart then
                aimAt(xbowAimPoint(job.floor, eye, {"Solid", "Rails"}))
            else
                -- the crossbow shot: straight at the real TNT cart
                local cart = K.findCart(job.floor, 2.5)
                aimAt(cart and K.cartAimPoint(eye, cart) or (job.floor + Vector3.new(0, 0.35, 0)))
            end
        end
    end
    if tick < job.nextTick then return end
    if not step then
        finishXbow(job)
        return
    end
    if step.kind == "use" and step.cart then
        local ready = false
        if eye then
            local delta = job.floor - eye
            if delta.Magnitude > 1e-4 then
                local rh = World.blockRay(eye, delta.Unit, 8, {"Solid", "Rails"})
                ready = rh ~= nil and rh.part ~= nil and rh.part:GetAttribute("Block") == "Rail"
            end
        end
        if not ready then
            job.waited = (job.waited or 0) + 1
            if job.waited > 20 then
                notify("Xbow Cart", "The rail did not place")
                finishXbow(job)
            end
            return
        end
    end
    if step.kind == "use" then
        if Hands.using then pcall(Hands.stopUsing, false) end
        if Hands.inv.selected ~= step.slot then u116_queue.select = step.slot end
        u116_queue.uses = (u116_queue.uses or 0) + 1
        job.idx = job.idx + 1
        job.waited = 0
        -- the fire needs a moment to appear before the shot goes, every other step keeps the delay from the slider
        job.nextTick = tick + (step.fire and math.max(K.XBOW_STEP_TICKS, K.XBOW_FIRE_TICKS) or K.XBOW_STEP_TICKS)
    elseif step.kind == "draw" then
        -- insta cart: normal bow, hold use for K.INSTA_DRAW seconds, release aimed at the cart
        if not job.drawStart then
            if Hands.using then pcall(Hands.stopUsing, false) end
            if Hands.inv.selected ~= step.slot then u116_queue.select = step.slot end
            job.drawStart = os.clock()
            job.nextTick = tick + 1
            return
        end
        Input.setVirtual("use", true)
        local cart = K.findCart(job.floor, 2.5)
        local held = os.clock() - job.drawStart
        -- bowPower rises with draw time (full power at 1s), so a far cart gets a longer draw: 0.2s up to 3 blocks, 1s from 10
        local reach = eye and ((cart or (job.floor + Vector3.new(0, 0.35, 0))) - eye).Magnitude or 0
        local needed = K.INSTA_DRAW + math.clamp((reach - 3) / 7, 0, 1) * 0.8
        if held >= needed and (cart or held > 1.5) and eye then
            local point = cart and K.cartAimPoint(eye, cart) or (job.floor + Vector3.new(0, 0.35, 0))
            aimAt(point)
            job.holdAim = {point = point, untilTick = tick + 1}
            Input.setVirtual("use", false)
            job.drawStart = nil
            job.idx = job.idx + 1
            job.nextTick = tick + 3
        end
    else
        local held = Hands.inv.hotbar[step.slot]
        if held and held.loaded then
            Input.setVirtual("use", false)
            job.charging = nil
            job.idx = job.idx + 1
            job.nextTick = tick + K.XBOW_STEP_TICKS
        elseif not job.charging then
            if Hands.using then pcall(Hands.stopUsing, false) end
            if Hands.inv.selected ~= step.slot then u116_queue.select = step.slot end
            job.charging = tick
            job.nextTick = tick + 1
        elseif tick - job.charging > 45 then
            Input.setVirtual("use", false)
            job.charging = nil
            job.idx = job.idx + 1
            job.nextTick = tick + K.XBOW_STEP_TICKS
        else
            Input.setVirtual("use", true)
        end
    end
end

table.insert(Controller.beforeTick, 4, onXbowTick)

-- Anti-Knockback | on while Cfg.AntiKB is set, or only for the length of an xbow cart job when Cfg.XbowAntiKB is set
function K.akActive()
    return Cfg.AntiKB or (Cfg.XbowAntiKB and xbowJob ~= nil)
end

-- hits reach the client as the net events "kb" and "kbSet", which the controller queues and applies to your own state.
-- Net.emit is looked up on the module table for every event, so wrapping it drops those two before they are queued.
-- "push" (wind charges, explosions) is left alone so your own boosts keep working.
do
    local originalEmit = Net.emit
    if type(originalEmit) == "function" then
        Net.emit = function(name, data)
            if (name == "kb" or name == "kbSet") and K.akActive() then return end
            return originalEmit(name, data)
        end
        K.akRestore = function() Net.emit = originalEmit end
    else
        warn("[maneclient] anti-knockback: Net.emit not found, feature disabled")
    end
end

-- Cobweb button: one tap queues one cobweb under the nearest enemy, AUTO.web resolves it within about half a second
K.webGui, K.webBtn = makeFloatBtn("WEB", function()
    K.webOnce = true
    K.webOnceUntil = nil
end, -590, function() return K.cobwebLocked end)
K.webGui.Enabled = false
K.webBtn.TextSize = 12

-- Pearl Catching button: one tap runs the sequence once
K.catchGui, K.catchBtn = makeFloatBtn("CATCH", function()
    K.catchStart()
end, -670, function() return K.catchLocked end)
K.catchGui.Enabled = false
K.catchBtn.TextSize = 12

local function startXbowCart()
    if xbowJob or not isAlive() then return end
    local state = Controller.state
    local eye = Controller.eye()
    if not state or not eye then return end
    local hit = World.blockRay(eye, Controller.look(), K.XBOW_REACH, {"Solid"})
    if not hit or hit.normal.Y < 0.5 then
        notify("Xbow Cart", "Look at the floor within 4 blocks")
        return
    end
    if not hotbarKindSlot("tntcart") then ensureCartStock(true) end
    local railSlot = hotbarKindSlot("rail")
    local cartSlot = hotbarKindSlot("tntcart")
    local fireSlot = hotbarKindSlot("igniter")
    local bowSlot = hotbarKindSlot("crossbow")
    local missing = {}
    if not railSlot then table.insert(missing, "rail") end
    if not cartSlot then table.insert(missing, "TNT minecart") end
    if not fireSlot then table.insert(missing, "flint and steel") end
    if not bowSlot then table.insert(missing, "crossbow") end
    if #missing > 0 then
        notify("Xbow Cart", "Missing in hotbar: " .. table.concat(missing, ", "))
        return
    end
    if Hands.hasItem and not Hands.hasItem("arrow") then
        notify("Xbow Cart", "No arrows for the crossbow")
        return
    end
    local steps = {}
    local bow = Hands.inv.hotbar[bowSlot]
    if not (bow and bow.loaded) then table.insert(steps, {kind = "charge", slot = bowSlot}) end
    table.insert(steps, {kind = "use", slot = railSlot, rail = true})
    table.insert(steps, {kind = "use", slot = cartSlot, cart = true})
    table.insert(steps, {kind = "use", slot = fireSlot, fire = true})
    table.insert(steps, {kind = "use", slot = bowSlot})
    local toPlayer = Vector3.new(state.pos.X - (hit.cell.X + 0.5), 0, state.pos.Z - (hit.cell.Z + 0.5))
    local side
    if math.abs(toPlayer.X) >= math.abs(toPlayer.Z) then
        side = Vector3.new(toPlayer.X >= 0 and 1 or -1, 0, 0)
    else
        side = Vector3.new(0, 0, toPlayer.Z >= 0 and 1 or -1)
    end
    -- standing diagonal: the player side fire cell sits on the eye to cart line and blocks every aim point, so pick the
    -- placeable side that is farthest from that line instead
    local ax, az = math.abs(toPlayer.X), math.abs(toPlayer.Z)
    if math.min(ax, az) > 0.55 * math.max(ax, az) then
        local cartXZ = Vector3.new(hit.cell.X + 0.5, 0, hit.cell.Z + 0.5)
        local eyeXZ = Vector3.new(eye.X, 0, eye.Z)
        local ab = cartXZ - eyeXZ
        local bestSide, bestScore = nil, -1
        for _, cand in ipairs({Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0), Vector3.new(0, 0, 1), Vector3.new(0, 0, -1)}) do
            local center = cartXZ + cand
            local ground = World.blockRay(Vector3.new(center.X, hit.cell.Y + 1.5, center.Z), Vector3.new(0, -1, 0), 1.2, {"Solid"})
            local wall = World.blockRay(Vector3.new(cartXZ.X, hit.cell.Y + 1.5, cartXZ.Z), cand, 0.9, {"Solid"})
            if ground and not wall then
                local t = math.clamp((center - eyeXZ):Dot(ab) / math.max(ab:Dot(ab), 1e-6), 0, 1)
                local score = (center - (eyeXZ + ab * t)).Magnitude
                if score > bestScore then bestSide, bestScore = cand, score end
            end
        end
        if bestSide then side = bestSide end
    end
    lastCartSlot = cartSlot
    xbowJob = {
        steps = steps,
        idx = 1,
        nextTick = Controller.tickCount,
        prevSlot = Hands.inv.selected,
        floor = hit.pos,
        fireFloor = hit.cell + side + Vector3.new(0.5, 1, 0.5),
    }
end

-- insta cart: rail, cart, then a normal (flame) bow drawn for K.INSTA_DRAW seconds and released at the cart
local function startInstaCart()
    if xbowJob or not isAlive() then return end
    local state = Controller.state
    local eye = Controller.eye()
    if not state or not eye then return end
    local hit = World.blockRay(eye, Controller.look(), K.XBOW_REACH, {"Solid"})
    if not hit or hit.normal.Y < 0.5 then
        notify("Insta Cart", "Look at the floor within 4 blocks")
        return
    end
    if not hotbarKindSlot("tntcart") then ensureCartStock(true) end
    local railSlot = hotbarKindSlot("rail")
    local cartSlot = hotbarKindSlot("tntcart")
    local bowSlot = hotbarKindSlot("bow")
    local missing = {}
    if not railSlot then table.insert(missing, "rail") end
    if not cartSlot then table.insert(missing, "TNT minecart") end
    if not bowSlot then table.insert(missing, "bow") end
    if #missing > 0 then
        notify("Insta Cart", "Missing in hotbar: " .. table.concat(missing, ", "))
        return
    end
    if Hands.hasItem and not Hands.hasItem("arrow") then
        notify("Insta Cart", "No arrows for the bow")
        return
    end
    lastCartSlot = cartSlot
    xbowJob = {
        steps = {
            {kind = "use", slot = railSlot, rail = true},
            {kind = "use", slot = cartSlot, cart = true},
            {kind = "draw", slot = bowSlot},
        },
        idx = 1,
        nextTick = Controller.tickCount,
        prevSlot = Hands.inv.selected,
        floor = hit.pos,
        insta = true,
    }
end

local xbowBtn
xbowGui, xbowBtn = makeFloatBtn("XBOW CART", startXbowCart, -350, function() return xbowLocked end)
xbowGui.Enabled = false
xbowBtn.TextSize = 11
xbowBtn.TextWrapped = true

K.instaGui, K.instaBtn = makeFloatBtn("INSTA CART", startInstaCart, -750, function() return K.instaLocked end)
K.instaGui.Enabled = false
K.instaBtn.TextSize = 11
K.instaBtn.TextWrapped = true

local TT = {busy = false, last = -100}

local function isTotemStack(stack)
    if not stack then return false end
    local def = Items.def(stack)
    return def ~= nil and def.kind == "totem"
end

local function onTotemTick(state)
    if not Cfg.AutoTotem or not state or not isAlive() or not u116_queue or TT.busy then return end
    if isTotemStack(Hands.inv.offhand) then return end
    local tick = Controller.tickCount
    if tick - TT.last < 5 then return end
    if u116_queue.select or u116_queue.swaps > 0 or u116_queue.attacks > 0 or u116_queue.uses > 0 then return end
    local slot = hotbarKindSlot("totem")
    if slot then
        local prev = Hands.inv.selected
        if prev ~= slot then
            u116_queue.select = slot
            pendingRestoreSlot = prev
            pendingRestoreTick = tick + 1
        end
        u116_queue.swaps = u116_queue.swaps + 1
        TT.last = tick
        return
    end
    local invIndex = nil
    for k, item in pairs(Hands.inv.inventory) do
        if type(k) == "number" and isTotemStack(item) then
            invIndex = k
            break
        end
    end
    if not invIndex or potionBusy or restocking then return end
    TT.last = tick
    TT.busy = true
    task.spawn(function()
        pcall(function()
            local invSlot = invIndex + 10
            Net.send({a = "inv", op = "open"})
            task.wait(0.1)
            invClick(invSlot)
            if waitFor(function() return isTotemStack(Hands.inv.cursor) end, 0.8) then
                invClick(10)
                waitFor(function() return isTotemStack(Hands.inv.offhand) end, 0.8)
                if Hands.inv.cursor ~= nil then
                    invClick(invSlot)
                    waitFor(function() return Hands.inv.cursor == nil end, 0.8)
                end
            end
            Net.send({a = "inv", op = "close"})
            task.wait(0.1)
        end)
        TT.busy = false
    end)
end

table.insert(Controller.beforeTick, 5, onTotemTick)

local AUTO = {
    gappleHp = 10,
    pearlHp = 6,
    webRange = 4.3,
    ga = {phase = 0, prev = nil, start = 0, last = -1000},
    pearlLast = -1000,
}

function AUTO.busy()
    return u116_queue.select ~= nil or u116_queue.swaps > 0 or u116_queue.attacks > 0 or u116_queue.uses > 0
end

function AUTO.slotById(id)
    return (findHotbarSlot(function(it) return it.id == id end))
end

function AUTO.nearest(state, radius)
    local best, bestD = nil, radius
    for _, t in ipairs(World.targets()) do
        local d = (t.feet - state.pos).Magnitude
        if d <= bestD then best, bestD = t, d end
    end
    return best, bestD
end

function AUTO.pearl(state)
    if not Cfg.AutoPearl or not state or not isAlive() or not u116_queue then return end
    local tick = Controller.tickCount
    if tick - AUTO.pearlLast < 30 or AUTO.busy() then return end
    local hp = LP.Character and LP.Character:GetAttribute("Health")
    if type(hp) ~= "number" or hp > AUTO.pearlHp then return end
    local enemy = AUTO.nearest(state, 10)
    if not enemy then return end
    local slot = AUTO.slotById("ender_pearl")
    if not slot or (Hands.cooldownFraction("ender_pearl") or 0) > 0 then return end
    local eye = Controller.eye()
    if not eye then return end
    local away = Vector3.new(state.pos.X - enemy.feet.X, 0, state.pos.Z - enemy.feet.Z)
    if away.Magnitude < 1e-3 then away = Vector3.new(1, 0, 0) end
    away = away.Unit
    local bestYaw, bestClear = nil, nil
    for _, off in ipairs({0, 35, -35, 70, -70}) do
        local a = math.rad(off)
        local d = Vector3.new(away.X * math.cos(a) - away.Z * math.sin(a), 0, away.X * math.sin(a) + away.Z * math.cos(a))
        local hit = World.blockRay(eye, (d + Vector3.new(0, 0.45, 0)).Unit, 40, {"Solid"})
        local clear = hit and hit.dist or 40
        if not bestClear or clear > bestClear then
            bestClear = clear
            bestYaw = math.atan2(-d.X, -d.Z)
        end
    end
    local prev = Hands.inv.selected
    if prev ~= slot then
        u116_queue.select = slot
        pendingRestoreSlot = prev
        pendingRestoreTick = tick + 1
    end
    silentLook(bestYaw, math.rad(25))
    u116_queue.uses = u116_queue.uses + 1
    AUTO.pearlLast = tick
end

function AUTO.gapple(state)
    local ga = AUTO.ga
    if not state or not isAlive() or not u116_queue then return end
    local tick = Controller.tickCount
    if ga.phase == 1 then
        Input.setVirtual("use", true)
        ga.phase = 2
        return
    end
    if ga.phase == 2 then
        if (Hands.using == nil and tick - ga.start > 8) or tick - ga.start > 70 then
            Input.setVirtual("use", false)
            if ga.prev and Hands.inv.selected ~= ga.prev then u116_queue.select = ga.prev end
            ga.phase = 0
            ga.last = tick
        end
        return
    end
    if not Cfg.SmartGapple or tick - ga.last < 40 or AUTO.busy() or Hands.using then return end
    local char = LP.Character
    local hp = char and char:GetAttribute("Health")
    local absorb = (char and char:GetAttribute("Absorption")) or 0
    if type(hp) ~= "number" or hp > AUTO.gappleHp or absorb >= 3 then return end
    local enemy = AUTO.nearest(state, 20)
    if not enemy and hp > 6 then return end
    local slot
    if hp <= 6 then
        slot = AUTO.slotById("enchanted_golden_apple") or AUTO.slotById("golden_apple")
    else
        slot = AUTO.slotById("golden_apple") or AUTO.slotById("enchanted_golden_apple")
    end
    if not slot then return end
    ga.prev = Hands.inv.selected
    if ga.prev ~= slot then u116_queue.select = slot end
    ga.phase = 1
    ga.start = tick
end

-- one placement attempt, returns true when a cobweb use was queued
function AUTO.webTry(state)
    if not state or not isAlive() or not u116_queue or AUTO.busy() then return end
    local eye = Controller.eye()
    if not eye then return end
    local slot = AUTO.slotById("cobweb")
    if not slot then return end
    local tick = Controller.tickCount
    local best, bestD = nil, AUTO.webRange
    for _, t in ipairs(World.targets()) do
        local d = (t.feet - state.pos).Magnitude
        if d <= bestD then best, bestD = t, d end
    end
    if not best then return end
    local delta = Vector3.new(best.feet.X, best.feet.Y - 0.05, best.feet.Z) - eye
    if delta.Magnitude < 1e-4 then return end
    local hit = World.blockRay(eye, delta.Unit, 4.5, {"Solid"})
    if not hit or hit.normal.Y < 0.5 then return end
    if math.abs(hit.pos.X - best.feet.X) > 0.9 or math.abs(hit.pos.Z - best.feet.Z) > 0.9 then return end
    local prev = Hands.inv.selected
    if prev ~= slot then
        u116_queue.select = slot
        pendingRestoreSlot = prev
        pendingRestoreTick = tick + 1
    end
    local look = (hit.pos - eye).Unit
    silentLook(math.atan2(-look.X, -look.Z), math.asin(math.clamp(look.Y, -0.999, 0.999)))
    u116_queue.uses = u116_queue.uses + 1
    return true
end

-- Cfg.AutoCobweb keeps the old always-on behaviour, K.webOnce is the WEB button: one tap, one cobweb at the nearest enemy
function AUTO.web(state)
    local once = K.webOnce
    if not (Cfg.AutoCobweb or once) then return end
    if once and not K.webOnceUntil then K.webOnceUntil = Controller.tickCount + 10 end
    local placed = AUTO.webTry(state)
    if once then
        if placed then
            K.webOnce, K.webOnceUntil = nil, nil
        elseif Controller.tickCount >= K.webOnceUntil then
            K.webOnce, K.webOnceUntil = nil, nil
            if K.notifyFn then K.notifyFn("Cobweb", "No enemy within range, or no cobweb in the hotbar") end
        end
    end
end

-- Pearl Catching | silent aim straight up, pearl first, then a wind charge K.catchTicks later.
-- Tick-exact: the wind charge is selected in the gap tick and thrown on tick (pearl throw + K.catchTicks). Both cooldowns are
-- checked before the pearl leaves the hand, every throw is checked against its item cooldown and retried, a busy queue waits
-- instead of cancelling.
K.catchTicks = 2
K.CATCH_TIMEOUT = 3
K.CATCH_RETRIES = 2
K.catchJob = nil

function K.catchStart()
    if K.catchJob then return end
    K.catchJob = {stage = "pearl", started = os.clock(), tries = 0, prev = nil, throwTick = 0, windTick = 0}
end

function K.catchFinish(job, msg)
    if job.prev and u116_queue then
        pendingRestoreSlot = job.prev
        pendingRestoreTick = Controller.tickCount + 1
    end
    K.catchJob = nil
    if msg and K.notifyFn then K.notifyFn("Pearl Catching", msg) end
end

function AUTO.catch(state)
    local job = K.catchJob
    if not job then return end
    if not state or not isAlive() or not u116_queue then
        K.catchJob = nil
        return
    end
    if os.clock() - job.started > K.CATCH_TIMEOUT then
        K.catchFinish(job, "Timed out, sequence cancelled")
        return
    end
    local tick = Controller.tickCount
    local pearlSlot = AUTO.slotById("ender_pearl")
    local windSlot = AUTO.slotById("wind_charge")
    if not pearlSlot or not windSlot then
        K.catchFinish(job, "Hotbar needs ender_pearl and wind_charge")
        return
    end

    if job.stage == "pearl" then
        if job.prev == nil then
            if (Hands.cooldownFraction("ender_pearl") or 0) > 0 or (Hands.cooldownFraction("wind_charge") or 0) > 0 then
                K.catchFinish(job, "ender_pearl or wind_charge is on cooldown")
                return
            end
            job.prev = Hands.inv.selected
        end
        if AUTO.busy() then return end
        if Hands.inv.selected ~= pearlSlot then
            u116_queue.select = pearlSlot
            return
        end
        silentLook(Controller.yaw, math.rad(89))
        u116_queue.uses = u116_queue.uses + 1
        job.throwTick = tick
        job.stage = "pearlCheck"
    end

    if job.stage == "pearlCheck" then
        if tick <= job.throwTick then return end
        if (Hands.cooldownFraction("ender_pearl") or 0) > 0 then
            job.tries = 0
            job.stage = "wind"
        else
            job.tries = job.tries + 1
            if job.tries > K.CATCH_RETRIES then
                K.catchFinish(job, "Pearl throw did not register")
                return
            end
            job.stage = "pearl"
            return
        end
    end

    if job.stage == "wind" then
        if AUTO.busy() then return end
        if Hands.inv.selected ~= windSlot then
            u116_queue.select = windSlot
            return
        end
        if tick < job.throwTick + K.catchTicks then return end
        silentLook(Controller.yaw, math.rad(89))
        u116_queue.uses = u116_queue.uses + 1
        job.windTick = tick
        job.stage = "windCheck"
        return
    end

    if job.stage == "windCheck" then
        if tick <= job.windTick then return end
        if (Hands.cooldownFraction("wind_charge") or 0) > 0 then
            K.catchFinish(job, nil)
            return
        end
        job.tries = job.tries + 1
        if job.tries > K.CATCH_RETRIES then
            K.catchFinish(job, "Wind charge throw did not register")
            return
        end
        job.stage = "wind"
    end
end

-- Breach Swap | your own attack tap arms it. After the delay from the scale (5 is 0.5s, 10 is about 4s, never under 0.2s)
-- and only while you are in the air, a jump is enough and no height is needed, it hits with the Breach mace, then swaps to
-- the sword and lands a crit.
K.breachScale = 5
K.breachJob = nil

function K.breachDelay()
    return math.max(0.2, 0.5 * 2 ^ ((K.breachScale - 5) * 0.6))
end

-- runs first in every tick, so an attack already queued at that point is your own tap
function K.breachArm(state)
    if not Cfg.BreachSwap or K.breachJob or not u116_queue then return end
    if (u116_queue.attacks or 0) <= 0 then return end
    K.breachJob = {stage = "wait", at = os.clock() + K.breachDelay(), started = os.clock()}
end

function K.breachTick(state)
    local job = K.breachJob
    if not job then return end
    if os.clock() - job.started > 12 then K.breachJob = nil return end
    if os.clock() < job.at then return end
    if not state or not isAlive() or not u116_queue or AUTO.busy() then return end
    local eye = Controller.eye()
    if not eye then K.breachJob = nil return end

    if job.stage == "wait" then
        if state.onGround then K.breachJob = nil return end
        local maceSlot = K.breachMaceSlot()
        local target = getClosestTarget(Config.REACH, 360)
        if not maceSlot or not target then K.breachJob = nil return end
        local _, aimYaw, aimPitch = getBestAimPointAndAngles(eye, target)
        if Hands.inv.selected ~= maceSlot then u116_queue.select = maceSlot end
        silentLook(aimYaw, aimPitch)
        u116_queue.attacks = 1
        if u224_targets then
            table.clear(u224_targets)
            table.insert(u224_targets, {look = Controller.look(), target = target})
        end
        job.stage = "sword"
        job.at = os.clock() + 0.05
        job.id = target.id
        return
    end

    local swordSlot = K.slotForId(Cfg.AuraWeapon) or getBestSwordSlot()
    local target = nil
    for _, t in ipairs(World.targets()) do
        if t.id == job.id then target = t break end
    end
    K.breachJob = nil
    if not swordSlot or not target then return end
    local _, aimYaw, aimPitch = getBestAimPointAndAngles(eye, target)
    if Hands.inv.selected ~= swordSlot then u116_queue.select = swordSlot end
    K.critSpoof(state)
    silentLook(aimYaw, aimPitch)
    u116_queue.attacks = 1
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = Controller.look(), target = target})
    end
end

-- Auto Escape Cobweb | stuck in a web: find a water bucket, park it on the hotbar if it is in the inventory, aim at your
-- own feet and place the water in the cell with the web
K.escapeLast = -100
K.escapeBusy = false

function K.findPhysics()
    local function isPhysics(m)
        return type(m) == "table" and type(rawget(m, "webAt")) == "function" and type(rawget(m, "knockbackVelocity")) == "function"
    end
    if getloadedmodules then
        for _, inst in ipairs(getloadedmodules()) do
            local ok, m = pcall(require, inst)
            if ok and isPhysics(m) then return m end
        end
    end
    for _, inst in ipairs(Shared:GetDescendants()) do
        if inst:IsA("ModuleScript") then
            local ok, m = pcall(require, inst)
            if ok and isPhysics(m) then return m end
        end
    end
    return nil
end
K.physics = K.findPhysics()
if not K.physics then warn("[maneclient] auto escape cobweb: physics module not found, feature disabled") end

function K.fetchItemToHotbar(itemId)
    if K.escapeBusy then return end
    K.escapeBusy = true
    task.spawn(function()
        pcall(function()
            local invIndex = nil
            for k, item in pairs(Hands.inv.inventory) do
                if type(k) == "number" and item and item.id == itemId then invIndex = k break end
            end
            if not invIndex then
                if K.notifyFn then K.notifyFn("Auto Escape Cobweb", "No " .. itemId .. " in the inventory") end
                return
            end
            local targets = pickParkingSlots(1, {}, Hands.inv.selected)
            local hb = targets[1]
            if not hb then return end
            Net.send({a = "inv", op = "open"})
            task.wait(0.08)
            Net.send({a = "inv", op = "key", slot = invIndex + 10, target = hb})
            waitFor(function()
                local st = Hands.inv.hotbar[hb]
                return st ~= nil and st.id == itemId
            end, 1.0)
            Net.send({a = "inv", op = "close"})
        end)
        K.escapeBusy = false
    end)
end

-- water does not break the cobweb, so the way out is a pearl to a nearby spot that has no web
function AUTO.escape(state)
    if not Cfg.AutoEscapeWeb or not K.physics or not state or not isAlive() or not u116_queue then return end
    if K.escapeBusy or AUTO.busy() then return end
    local tick = Controller.tickCount
    if tick - K.escapeLast < 10 then return end
    local inWeb = K.physics.webAt(state.pos) or K.physics.webAt(state.pos + Vector3.new(0, 0.9, 0))
    if not inWeb then return end
    local slot = AUTO.slotById("ender_pearl")
    if not slot then
        K.escapeLast = tick
        K.fetchItemToHotbar("ender_pearl")
        return
    end
    if (Hands.cooldownFraction("ender_pearl") or 0) > 0 then return end
    local eye = Controller.eye()
    if not eye then return end
    -- eight directions: the spot 6 blocks out must not be a web, and the line to it must be open; the longest open line wins
    local bestYaw, bestClear = nil, nil
    for step = 0, 7 do
        local a = math.rad(step * 45)
        local d = Vector3.new(math.cos(a), 0, math.sin(a))
        local spot = state.pos + d * 6
        if not K.physics.webAt(spot) and not K.physics.webAt(spot + Vector3.new(0, 0.9, 0)) then
            local hit = World.blockRay(eye, (d + Vector3.new(0, 0.3, 0)).Unit, 30, {"Solid"})
            local clear = hit and hit.dist or 30
            if clear >= 8 and (not bestClear or clear > bestClear) then
                bestClear = clear
                bestYaw = math.atan2(-d.X, -d.Z)
            end
        end
    end
    if not bestYaw then
        K.escapeLast = tick
        if K.notifyFn then K.notifyFn("Auto Escape Cobweb", "No open web-free spot to pearl to") end
        return
    end
    local prev = Hands.inv.selected
    if prev ~= slot then
        u116_queue.select = slot
        pendingRestoreSlot = prev
        pendingRestoreTick = tick + 1
    end
    silentLook(bestYaw, math.rad(20))
    u116_queue.uses = u116_queue.uses + 1
    K.escapeLast = tick
end

table.insert(Controller.beforeTick, 6, AUTO.pearl)
table.insert(Controller.beforeTick, 7, AUTO.gapple)
table.insert(Controller.beforeTick, 8, AUTO.web)
table.insert(Controller.beforeTick, 9, AUTO.catch)
table.insert(Controller.beforeTick, 9, K.breachTick)
table.insert(Controller.beforeTick, 1, K.breachArm)
table.insert(Controller.beforeTick, 9, K.potionAimTick)
table.insert(Controller.beforeTick, 9, AUTO.escape)

local AURA = {}

function AURA.pick(eye)
    local best, bestScore = nil, nil
    local reach = Config.REACH
    for _, t in ipairs(World.targets()) do
        local aimDir = getBestAimPointAndAngles(eye, t)
        local hitDist = World.rayBox(eye, aimDir, t.feet, t.height, 0, t.width)
        if hitDist and hitDist <= reach then
            local wall = World.blockRay(eye, aimDir, hitDist, {"Solid"})
            if not wall or wall.dist >= hitDist then
                local hp = t.model and t.model:GetAttribute("Health")
                local score = (type(hp) == "number" and hp or 20) * 100 + hitDist
                if not bestScore or score < bestScore then best, bestScore = t, score end
            end
        end
    end
    return best
end

-- enemy inside reach: the aura is about to hit, so a sword may be equipped
-- what a crit needs in the attack snapshot: falling, off the ground, not sprinting, moving down
function K.critSpoof(state)
    state.fallDistance = math.max(state.fallDistance, 0.3)
    state.onGround = false
    state.sprinting = false
    local v = state.vel
    if v and v.Y > -0.1 then state.vel = Vector3.new(v.X, -0.1, v.Z) end
end

-- Breach Swap | the mace that carries the Breach enchant goes first, then straight to the sword with a crit
function K.breachMaceSlot()
    for i = 1, 9 do
        local st = Hands.inv.hotbar[i]
        if st and tostring(st.id):find("mace") and st.ench and st.ench.breach then return i end
    end
    return nil
end

function K.slotForId(id)
    for i = 1, 9 do
        local st = Hands.inv.hotbar[i]
        if st and st.id == id then return i end
    end
    return nil
end

-- reach: Config.REACH is the base, the game's own REACH_LENIENCY is the most the server forgives, a spear reaches def.maxReach.
K.extraReach = 0
K.REACH_CAP = Config.REACH + Config.REACH_LENIENCY

function K.reach(base)
    return math.min((base or Config.REACH) + K.extraReach, K.REACH_CAP)
end

function K.maceMode()
    return Cfg.AutoMace or elytraTargetId ~= nil
end

-- Hitbox Expander | separate from Kill Aura, it only acts on your own taps. When your look misses every real hitbox but
-- crosses an enlarged one inside reach, the swing is silent-aimed at that player's real body so the hit lands on them.
K.hitboxOn = false
K.hitboxSize = math.min(0.5, 1.25)

function K.hitboxAssist(state)
    if not K.hitboxOn or not u116_queue or (u116_queue.attacks or 0) <= 0 or not isAlive() then return end
    local eye = Controller.eye()
    if not eye then return end
    local held = Hands.held()
    local def = held and Items.def(held)
    local reach = K.reach((def and def.kind == "spear" and def.maxReach) or Config.REACH)
    local look = Controller.look()
    local targets = World.targets()
    for _, t in ipairs(targets) do
        local d = World.rayBox(eye, look, t.feet, t.height, 0, t.width)
        if d and d <= reach then return end
    end
    local best, bestDist = nil, nil
    for _, t in ipairs(targets) do
        local d = World.rayBox(eye, look, t.feet, t.height, math.min(K.hitboxSize, 1.25), t.width)
        if d then
            local aimDir = getBestAimPointAndAngles(eye, t)
            local realDist = World.rayBox(eye, aimDir, t.feet, t.height, 0, t.width)
            if realDist and realDist <= reach then
                local wall = World.blockRay(eye, aimDir, realDist, {"Solid"})
                if (not wall or wall.dist >= realDist) and (not bestDist or d < bestDist) then
                    best, bestDist = t, d
                end
            end
        end
    end
    if not best then return end
    local _, aimYaw, aimPitch = getBestAimPointAndAngles(eye, best)
    silentLook(aimYaw, aimPitch)
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = Controller.look(), target = best})
    end
end

function AURA.enemyClose()
    return getClosestTarget(Config.REACH, 360)
end

function AURA.tick(state)
    if not Cfg.KillAura or not state or not isAlive() or not u116_queue then return end
    local tick = Controller.tickCount
    if lastMaceSmashTick == tick or AUTO.busy() then return end
    if Cfg.AutoMace and state.fallDistance > Cfg.MaceMinFall and not state.gliding then return end
    local eye = Controller.eye()
    if not eye then return end
    local held = Hands.held()
    local def = held and Items.def(held)
    local weapon = def and (def.kind == "sword" or def.kind == "axe" or def.kind == "spear" or def.kind == "mace" or def.kind == "trident")
    if not weapon then
        local near = AURA.enemyClose()
        if near then
            local sw = K.slotForId(Cfg.AuraWeapon) or getBestSwordSlot()
            if sw and Hands.inv.selected ~= sw then u116_queue.select = sw end
        end
        return
    end
    if Hands.strength(0) < 0.95 then return end
    local target = AURA.pick(eye)
    if not target then return end
    local critReady = state.fallDistance > 0 and not state.onGround and not state.inWater and not state.sprinting
    if not critReady then
        if Cfg.AuraAutoCrit then
            state.fallDistance = math.max(state.fallDistance, 0.3)
            state.onGround = false
            state.sprinting = false
            -- the attack snapshot also sends vel, a hit from the ground has no downward speed
            local v = state.vel
            if v and v.Y > -0.1 then state.vel = Vector3.new(v.X, -0.1, v.Z) end
        elseif Cfg.AuraCritOnly then
            return
        end
    end
    local _, aimYaw, aimPitch = getBestAimPointAndAngles(eye, target)
    if Hands.using and Hands.using.kind == "shield" then pcall(Hands.stopUsing, false) end
    silentLook(aimYaw, aimPitch)
    u116_queue.attacks = 1
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = Controller.look(), target = target})
    end
end

table.insert(Controller.beforeTick, 9, AURA.tick)
table.insert(Controller.beforeTick, 1, K.hitboxAssist)

-- Triggerbot | queues your swing when the crosshair is on a target inside reach with a clear line. With the Hitbox Expander on
-- it fires on the enlarged box and hitboxAssist (next in the tick order) silent-aims the swing onto the real body.
K.trigOn = false
K.trigDelay = 0
K.trigSince = nil

function K.triggerPick(eye, look, reach, grow)
    local best, bestD = nil, reach
    for _, t in ipairs(World.targets()) do
        local d = World.rayBox(eye, look, t.feet, t.height, grow, t.width)
        if d and d <= bestD then
            local wall = World.blockRay(eye, look, d, {"Solid"})
            if not wall or wall.dist >= d then best, bestD = t, d end
        end
    end
    return best
end

function K.triggerTick(state)
    if not K.trigOn or not state or not isAlive() or not u116_queue then
        K.trigSince = nil
        return
    end
    if AUTO.busy() or lastMaceSmashTick == Controller.tickCount or Hands.using then return end
    local held = Hands.held()
    local def = held and Items.def(held)
    local weapon = def and (def.kind == "sword" or def.kind == "axe" or def.kind == "spear" or def.kind == "mace" or def.kind == "trident")
    if not weapon then
        K.trigSince = nil
        return
    end
    local eye = Controller.eye()
    if not eye then return end
    local reach = K.reach((def.kind == "spear" and def.maxReach) or Config.REACH)
    local grow = K.hitboxOn and math.min(K.hitboxSize, 1.25) or 0
    local look = Controller.look()
    local target = K.triggerPick(eye, look, reach, grow)
    if not target then
        K.trigSince = nil
        return
    end
    local now = os.clock()
    K.trigSince = K.trigSince or now
    if now - K.trigSince < K.trigDelay then return end
    if Hands.strength(0) < 0.95 then return end
    u116_queue.attacks = 1
    if u224_targets then
        table.clear(u224_targets)
        table.insert(u224_targets, {look = look, target = target})
    end
end

table.insert(Controller.beforeTick, 1, K.triggerTick)

-- Mace Wind Boost | holding a mace, a use press (mouse, touch button or pad, through the game's own Input) switches to
-- wind_charge, throws it aimed at your feet, then goes back to the mace. Select and use are two separate ticks.
K.mwcOn = false
K.mwcDown = true
K.mwcRespectGP = false
K.mwcPending = nil
K.mwcJob = nil
K.mwcLast = -100

function K.mwcHeldIsMace()
    local held = Hands.held()
    local def = held and Items.def(held)
    return def ~= nil and def.kind == "mace"
end

function K.mwcPress()
    if K.unloaded or not K.mwcOn then return end
    if K.esTarget or K.triTargetId or K.mwcJob then return end
    if not K.mwcHeldIsMace() then return end
    K.mwcPending = os.clock()
end

Input.onPressed("use", K.mwcPress)

track(K.UIS.InputBegan:Connect(function(input, gp)
    if input.UserInputType ~= Enum.UserInputType.MouseButton2 then return end
    if gp and K.mwcRespectGP then return end
    if K.UIS:GetFocusedTextBox() then return end
    K.mwcPress()
end))

function K.mwcTick(state)
    local tick = Controller.tickCount
    local job = K.mwcJob
    if not job then
        if not K.mwcPending then return end
        if not K.mwcOn or not state or not isAlive() or not u116_queue or os.clock() - K.mwcPending > 0.4 then
            K.mwcPending = nil
            return
        end
        if AUTO.busy() then return end
        if tick - K.mwcLast < 6 then
            K.mwcPending = nil
            return
        end
        local slot = AUTO.slotById("wind_charge")
        if not slot then
            K.mwcPending = nil
            notify("Mace Wind Boost", "Hotbar needs wind_charge")
            return
        end
        if (Hands.cooldownFraction("wind_charge") or 0) > 0 then
            K.mwcPending = nil
            return
        end
        job = {slot = slot, prev = Hands.inv.selected, start = tick, used = false, useTick = 0}
        K.mwcJob = job
        K.mwcPending = nil
        K.mwcLast = tick
    end
    if not state or not isAlive() or not u116_queue or tick - job.start > 14 then
        if job.prev and job.prev ~= Hands.inv.selected then
            pendingRestoreSlot = job.prev
            pendingRestoreTick = tick + 1
        end
        K.mwcJob = nil
        return
    end
    silentLook(Controller.yaw, K.mwcDown and -math.rad(89) or Controller.pitch)
    if not job.used then
        if Hands.inv.selected ~= job.slot then
            if not AUTO.busy() then u116_queue.select = job.slot end
            return
        end
        if AUTO.busy() then return end
        u116_queue.uses = u116_queue.uses + 1
        job.used = true
        job.useTick = tick
        return
    end
    if tick > job.useTick then
        if job.prev ~= job.slot then
            pendingRestoreSlot = job.prev
            pendingRestoreTick = tick + 1
        end
        K.mwcJob = nil
    end
end

table.insert(Controller.beforeTick, 9, K.mwcTick)

-- Whitelist | names in K.WL are dropped from World.targets, so Kill Aura, Auto Mace, Elytra Mace, Elytra Spear, Trident Smash,
-- the Triggerbot and the hitbox assist never see them. Matches the model name or its DisplayName attribute, lower case.
K.WL = {}
K.unloaded = false
K.targetsOrig = World.targets
K.targetsHook = function(...)
    local list = K.targetsOrig(...)
    if K.unloaded or next(K.WL) == nil then return list end
    local out = {}
    for _, t in ipairs(list) do
        local m = t.model
        local a = m and m.Name:lower() or ""
        local b = m and tostring(m:GetAttribute("DisplayName") or ""):lower() or ""
        if not (K.WL[a] or K.WL[b]) then table.insert(out, t) end
    end
    return out
end
World.targets = K.targetsHook

function K.wlCount()
    local n = 0
    for _ in pairs(K.WL) do n = n + 1 end
    return n
end

function K.wlToggle(name)
    name = tostring(name or ""):lower():gsub("^%s+", "")
    name = name:gsub("%s+$", "")
    if name == "" then return end
    if K.WL[name] then
        K.WL[name] = nil
        notify("Whitelist", name .. " removed (" .. K.wlCount() .. " listed)")
    else
        K.WL[name] = true
        notify("Whitelist", name .. " added (" .. K.wlCount() .. " listed)")
    end
end

CombatTab:Section({ Title = "Whitelist" })

CombatTab:Input({
    Title = "Whitelist Player",
    Desc = "Type a player name and press enter to add them. Type it again to remove. Whitelisted players are never targeted.",
    Placeholder = "player name",
    Value = "",
    Callback = function(text)
        K.wlToggle(text)
    end,
})

CombatTab:Button({
    Title = "Whitelist Player I'm Looking At",
    Callback = function()
        local t = getClosestTarget(EL.pickRange, EL.pickCone)
        if not t or not t.model then
            notify("Whitelist", "Look at a player first")
            return
        end
        K.WL[t.model.Name:lower()] = true
        notify("Whitelist", t.model.Name .. " added (" .. K.wlCount() .. " listed)")
    end,
})

CombatTab:Button({
    Title = "Clear Whitelist",
    Callback = function()
        K.WL = {}
        notify("Whitelist", "Cleared")
    end,
})

-- Elytra Spear | elytra in to about K.ES_RING blocks from the target, then dive at them with the spear in hand and use held.
-- After the pass it breaks away back to the ring and goes again until the target is dead or the button is pressed.
K.ES_RING = 15
K.ES_BAND = 3
K.ES_CHARGE_TICKS = 30
K.ES_CLIMB = 18
K.esTarget = nil
K.es = {phase = "launch", lastJump = -100, holding = false, chargeTick = 0, minDist = nil, startY = 0, climbRockets = 0}
K.esGlow = nil

function K.spearSlot()
    return (findHotbarSlot(function(it)
        local def = Items.def(it)
        return def and def.kind == "spear"
    end))
end

function K.esRelease()
    if K.es.holding then
        Input.setVirtual("use", false)
        K.es.holding = false
    end
end

function K.esStop(msg)
    K.esRelease()
    K.esTarget = nil
    if K.esGlow then
        K.esGlow:Destroy()
        K.esGlow = nil
    end
    if K.esBtn then K.esBtn.Text = "ELY SPEAR" end
    if msg then notify("Elytra Spear", msg) end
end

function K.esStart(forced)
    if not isAlive() then return end
    local target = forced or getClosestTarget(EL.pickRange, EL.pickCone)
    if not target or not target.model then
        notify("Elytra Spear", "Look at a player first")
        return
    end
    local missing = {}
    if not K.spearSlot() then table.insert(missing, "spear (hotbar)") end
    if not getFireworkSlot() and not (K.boostInstead or K.boostWhenOut) then table.insert(missing, "fireworks (hotbar)") end
    local worn = Hands.inv.armor and Hands.inv.armor.chest
    if not (worn and worn.id == "elytra") and not findAnySlot(function(it) return it.id == "elytra" end) then
        table.insert(missing, "elytra")
    end
    if #missing > 0 then
        notify("Elytra Spear", "Missing: " .. table.concat(missing, ", "))
        return
    end
    K.esStop(nil)
    K.esTarget = target.id
    K.es = {phase = "launch", lastJump = -100, holding = false, chargeTick = 0, minDist = nil, startY = 0, climbRockets = 0}
    local glow = Instance.new("Highlight")
    glow.Name = "ManeEsGlow"
    glow.Adornee = target.model
    glow.FillColor = Color3.fromRGB(80, 160, 255)
    glow.FillTransparency = 0.45
    glow.OutlineColor = Color3.fromRGB(255, 255, 255)
    glow.OutlineTransparency = 0
    glow.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    glow.Parent = target.model
    K.esGlow = glow
    if K.esBtn then K.esBtn.Text = "SPEAR: ON" end
end

function K.esToggle()
    if K.esTarget then K.esStop(nil) else K.esStart() end
end

function K.esTick(state)
    if not K.esTarget then return end
    if not state or not isAlive() or not u116_queue then
        K.esStop(nil)
        return
    end
    local target = findTargetById(K.esTarget)
    if not target then
        K.esStop("Target down")
        return
    end
    local spearSlot = K.spearSlot()
    if not spearSlot then
        K.esStop("The spear left the hotbar")
        return
    end
    local es = K.es
    local tick = Controller.tickCount
    local dx, dz = target.feet.X - state.pos.X, target.feet.Z - state.pos.Z
    local hdist = math.sqrt(dx * dx + dz * dz)
    local height = state.pos.Y - target.feet.Y
    local dist3 = math.sqrt(hdist * hdist + height * height)
    local headYaw = math.atan2(-dx, -dz)
    local aimYaw, aimPitch = headYaw, 0
    local eye = Controller.eye()
    if eye then
        local _, ay, ap = getBestAimPointAndAngles(eye, target)
        aimYaw, aimPitch = ay, ap
    end
    -- level flight: pitch just enough to hold the target's height, never a climb to altitude
    local levelPitch = math.clamp(math.atan2(target.feet.Y + 1 - state.pos.Y, math.max(hdist, 8)), -0.6, 0.6)
    local chest = Hands.inv.armor and Hands.inv.armor.chest
    local wearing = chest ~= nil and chest.id == "elytra"
    local rocketActive = (state.rocketTicks or 0) > 0

    if es.phase == "launch" then
        K.esRelease()
        if not wearing then
            if not state.gliding then swapChestArmor(true, false) end
            return
        end
        chainLook(headYaw, math.rad(20))
        if state.gliding then
            es.phase = "ring"
            return
        end
        if tick - es.lastJump >= 6 then
            pulseJump()
            es.lastJump = tick
        end
        return
    end

    if not state.gliding or not wearing then
        K.esRelease()
        es.phase = "launch"
        return
    end

    if es.phase == "ring" then
        K.esRelease()
        local lo, hi = K.ES_RING - K.ES_BAND, K.ES_RING + K.ES_BAND
        if dist3 >= lo and dist3 <= hi then
            es.phase = "charge"
            es.chargeTick = tick
            es.minDist = nil
            return
        end
        local away = dist3 < lo
        chainLook(away and (headYaw + math.pi) or aimYaw, levelPitch)
        if not rocketActive and tick - EL.lastFirework >= 8 then chainFire(tick) end
        return
    end

    -- charge: spear in hand, use held, aimed at the target
    chainLook(aimYaw, aimPitch)
    K.govern(state, K.SPEAR_CAP)
    if pendingRestoreSlot ~= nil or AUTO.busy() then return end
    if Hands.inv.selected ~= spearSlot then
        u116_queue.select = spearSlot
        return
    end
    Input.setVirtual("use", true)
    es.holding = true
    es.minDist = math.min(es.minDist or dist3, dist3)
    if tick - es.chargeTick >= K.ES_CHARGE_TICKS or dist3 > es.minDist + 6 then
        K.esRelease()
        es.phase = "ring"
    end
end

table.insert(Controller.beforeTick, 3, K.esTick)

K.esLocked = false
K.esGui, K.esBtn = makeFloatBtn("ELY SPEAR", K.esToggle, -260, function() return K.esLocked end)
K.esGui.Enabled = false
K.esBtn.TextSize = 11

CombatTab:Section({ Title = "Elytra Spear" })

CombatTab:Toggle({
    Title = "Elytra Spear Button",
    Desc = "Shows the floating ELY SPEAR button. Look at a player and tap it: elytra to about 15 blocks out, then dive at them with the spear and use held, again and again until they die.",
    Default = false,
    Callback = function(val)
        if K.esGui then K.esGui.Enabled = val end
        if not val then K.esStop(nil) end
    end,
})

SettingsTab:Section({ Title = "Buttons" })

-- Hide All Buttons | every floating button goes fully transparent but stays exactly where it is, so a tap or drag on its spot
-- still works. Nothing is moved or reset. Turning it off puts the look back.
K.btnHidden = false
K.btnVis = setmetatable({}, {__mode = "k"})

function K.allBtns()
    local list = {potionFloatBtn}
    for _, reg in pairs(K.floatReg) do table.insert(list, reg.btn) end
    for _, kb in ipairs(keybindData) do
        if kb.gui then
            local b = kb.gui:FindFirstChildOfClass("TextButton")
            if b then table.insert(list, b) end
        end
    end
    return list
end

-- puts every floating button back at the spot it was created at. Locks and on/off states are left alone.
function K.btnResetPositions()
    for _, reg in pairs(K.floatReg) do
        if reg.def and reg.btn then reg.btn.Position = reg.def end
    end
    potionFloatBtn.Position = UDim2.new(1, -260, 0.5, 0)
    for _, kb in ipairs(keybindData) do
        kb.posXS, kb.posXO, kb.posYS, kb.posYO = nil, nil, nil, nil
        if kb.gui then
            local b = kb.gui:FindFirstChildOfClass("TextButton")
            if b then b.Position = UDim2.new(1, -170, 0.5, 0) end
        end
    end
    pcall(persistKeybinds)
    pcall(K.btnClampAll)
    K.autosaveDirty = true
end

function K.btnVisSet(btn, hide)
    if not btn or not btn.Parent then return end
    local items = {btn}
    for _, d in ipairs(btn:GetDescendants()) do table.insert(items, d) end
    for _, o in ipairs(items) do
        local props
        if o:IsA("TextButton") or o:IsA("TextLabel") then
            props = {"BackgroundTransparency", "TextTransparency", "TextStrokeTransparency"}
        elseif o:IsA("ImageLabel") or o:IsA("ImageButton") then
            props = {"BackgroundTransparency", "ImageTransparency"}
        elseif o:IsA("Frame") then
            props = {"BackgroundTransparency"}
        elseif o:IsA("UIStroke") then
            props = {"Transparency"}
        end
        if props then
            local saved = K.btnVis[o]
            if hide then
                if not saved then
                    saved = {}
                    for _, pr in ipairs(props) do saved[pr] = o[pr] end
                    K.btnVis[o] = saved
                end
                for _, pr in ipairs(props) do o[pr] = 1 end
            elseif saved then
                for pr, v in pairs(saved) do o[pr] = v end
                K.btnVis[o] = nil
            end
        end
    end
end

function K.btnHideSet(on)
    K.btnHidden = on
    for _, b in ipairs(K.allBtns()) do pcall(K.btnVisSet, b, on) end
end

task.spawn(function()
    while not K.unloaded do
        task.wait(0.2)
        if K.btnHidden then
            for _, b in ipairs(K.allBtns()) do pcall(K.btnVisSet, b, true) end
        end
    end
end)

SettingsTab:Toggle({
    Title = "Hide All Buttons",
    Desc = "Makes every floating button invisible but leaves it where you put it, so you can still tap and drag it. Turning it off shows them again. Nothing is reset.",
    Default = false,
    Callback = function(val)
        K.btnHideSet(val)
    end,
})

SettingsTab:Button({
    Title = "Reset All Buttons",
    Callback = function()
        K.btnResetPositions()
        notify("Buttons", "Every button is back at its default spot")
    end,
})

SettingsTab:Section({ Title = "Elytra Spear" })


SettingsTab:Slider({
    Title = "Spear Ring Distance",
    Desc = "Blocks from the target where each dive starts. The band is plus or minus 3 around it.",
    Step = 1,
    Value = {Min = 8, Max = 30, Default = 15},
    Callback = function(val)
        K.ES_RING = math.floor(val)
    end,
})

SettingsTab:Slider({
    Title = "Spear Charge Ticks",
    Desc = "Longest a dive holds use before it breaks away and goes round again.",
    Step = 1,
    Value = {Min = 10, Max = 60, Default = 30},
    Callback = function(val)
        K.ES_CHARGE_TICKS = math.floor(val)
    end,
})

-- Trident Smash | riptide trident up and over the target, the second riptide charges while you fly and fires the moment you are
-- above them (K.TRI_ALIGN blocks across, K.TRI_MINH up), straight down at them, then the mace smash (Auto Mace logic
-- runs while this is on). Loops until the target dies or the button is pressed. Riptide works anywhere on this build
-- (Config riptideWater is false). Charge and peak values are uncalibrated.
K.TRI_CHARGE_TICKS = 10
K.TRI_PEAK_VEL = 0.2
K.TRI_ALIGN = 6
K.TRI_HEIGHT = 14
K.TRI_MINH = 8
K.TRI_ALIGN_TICKS = 30
K.triTargetId = nil
K.tri = {phase = "up", holding = false, holdTick = 0, phaseTick = 0, launched = false, tries = 0, mark = nil}
K.triGlow = nil

function K.tridentSlot()
    return (findHotbarSlot(function(it)
        local def = Items.def(it)
        return def and def.kind == "trident"
    end))
end

function K.triRelease()
    if K.tri.holding then
        Input.setVirtual("use", false)
        K.tri.holding = false
    end
end

function K.triStop(msg)
    K.triRelease()
    K.triTargetId = nil
    if K.triGlow then
        K.triGlow:Destroy()
        K.triGlow = nil
    end
    if K.triBtn then K.triBtn.Text = "TRI SMASH" end
    if msg then notify("Trident Smash", msg) end
end

function K.triStart(forced)
    if not isAlive() then return end
    local target = forced or getClosestTarget(EL.pickRange, EL.pickCone)
    if not target or not target.model then
        notify("Trident Smash", "Look at a player first")
        return
    end
    local missing = {}
    if not K.tridentSlot() then table.insert(missing, "trident (hotbar)") end
    if getBestMaceSlot(0) == nil then table.insert(missing, "mace (hotbar)") end
    if #missing > 0 then
        notify("Trident Smash", "Missing: " .. table.concat(missing, ", "))
        return
    end
    K.triStop(nil)
    K.triTargetId = target.id
    K.tri = {phase = "up", holding = false, holdTick = 0, phaseTick = 0, launched = false, tries = 0, mark = lastMaceSmashTick}
    local glow = Instance.new("Highlight")
    glow.Name = "ManeTriGlow"
    glow.Adornee = target.model
    glow.FillColor = Color3.fromRGB(60, 220, 200)
    glow.FillTransparency = 0.45
    glow.OutlineColor = Color3.fromRGB(255, 255, 255)
    glow.OutlineTransparency = 0
    glow.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    glow.Parent = target.model
    K.triGlow = glow
    if K.triBtn then K.triBtn.Text = "TRI: ON" end
end

function K.triToggle()
    if K.triTargetId then K.triStop(nil) else K.triStart() end
end

-- hold use on the trident for K.TRI_CHARGE_TICKS then release; true once released
function K.triHoldRelease(tick, tSlot)
    local tri = K.tri
    if not tri.holding then
        if Hands.inv.selected ~= tSlot then
            if not AUTO.busy() then u116_queue.select = tSlot end
            return false
        end
        Input.setVirtual("use", true)
        tri.holding = true
        tri.holdTick = tick
        return false
    end
    if tick - tri.holdTick >= K.TRI_CHARGE_TICKS then
        Input.setVirtual("use", false)
        tri.holding = false
        return true
    end
    return false
end

function K.triTick(state)
    if not K.triTargetId then return end
    if not state or not isAlive() or not u116_queue then
        K.triStop(nil)
        return
    end
    local target = findTargetById(K.triTargetId)
    if not target then
        K.triStop("Target down")
        return
    end
    local tSlot = K.tridentSlot()
    if not tSlot then
        K.triStop("The trident left the hotbar")
        return
    end
    local tri = K.tri
    local tick = Controller.tickCount
    local dx, dz = target.feet.X - state.pos.X, target.feet.Z - state.pos.Z
    local hdist = math.sqrt(dx * dx + dz * dz)
    local above = state.pos.Y - target.feet.Y
    local headYaw = math.atan2(-dx, -dz)
    local aimYaw, aimPitch = headYaw, 0
    local eye = Controller.eye()
    if eye then
        local _, ay, ap = getBestAimPointAndAngles(eye, target)
        aimYaw, aimPitch = ay, ap
    end
    -- launch aim: up and toward a point K.TRI_HEIGHT above the target, so the first riptide carries you over them
    local launchPitch = math.clamp(math.atan2(target.feet.Y + K.TRI_HEIGHT - state.pos.Y, math.max(hdist, 4)), math.rad(35), math.rad(80))

    -- a smash just landed: reset the cycle
    if tri.mark ~= lastMaceSmashTick then
        tri.mark = lastMaceSmashTick
        K.triRelease()
        tri.phase, tri.launched, tri.tries = "up", false, 0
        return
    end
    if tick - lastMaceSmashTick < 4 then return end

    if tri.phase == "up" then
        chainLook(headYaw, launchPitch)
        if K.triHoldRelease(tick, tSlot) then
            tri.phase = "align"
            tri.phaseTick = tick
            tri.launched = false
        end
        return
    end

    if tri.phase == "align" then
        if not tri.launched then
            chainLook(headYaw, launchPitch)
            if (state.spinTicks or 0) > 0 or state.vel.Y > 0.5 then
                tri.launched = true
                tri.phaseTick = tick
            elseif tick - tri.phaseTick > 25 then
                tri.tries = tri.tries + 1
                if tri.tries >= 3 then
                    K.triStop("The riptide launch did not register")
                    return
                end
                tri.phase = "up"
            end
            return
        end
        -- flying: aim at the target, charge the second riptide while you go, release it when you are over them
        chainLook(aimYaw, aimPitch)
        if tri.holding and not Hands.using and tick - tri.holdTick > 3 then
            Input.setVirtual("use", false)
            tri.holding = false
        end
        if not tri.holding then
            if Hands.inv.selected == tSlot and not AUTO.busy() then
                Input.setVirtual("use", true)
                tri.holding = true
                tri.holdTick = tick
            end
            return
        end
        local aligned = hdist <= K.TRI_ALIGN and above >= K.TRI_MINH
        if (aligned or tick - tri.phaseTick > K.TRI_ALIGN_TICKS) and tick - tri.holdTick >= K.TRI_CHARGE_TICKS then
            Input.setVirtual("use", false)
            tri.holding = false
            tri.phase = "dive"
            tri.phaseTick = tick
        end
        return
    end

    -- dive: keep the aim on the target, the mace logic picks the mace and swings once the target is in reach
    chainLook(aimYaw, aimPitch)
    if state.onGround and tick - tri.phaseTick > 10 then
        tri.phase, tri.launched = "up", false
    end
end

table.insert(Controller.beforeTick, 3, K.triTick)

K.triLocked = false
K.triGui, K.triBtn = makeFloatBtn("TRI SMASH", K.triToggle, -510, function() return K.triLocked end)
K.triGui.Enabled = false
K.triBtn.TextSize = 11

CombatTab:Section({ Title = "Trident Smash" })

CombatTab:Toggle({
    Title = "Trident Smash Button",
    Desc = "Shows the floating TRI SMASH button. Look at a player and tap it: riptide trident up, riptide again down at them, then the mace smash. Repeats until they die.",
    Default = false,
    Callback = function(val)
        if K.triGui then K.triGui.Enabled = val end
        if not val then K.triStop(nil) end
    end,
})

SettingsTab:Section({ Title = "Trident Smash" })


SettingsTab:Slider({
    Title = "Trident Align Radius",
    Desc = "How close across, in blocks, you must be to the target before the downward riptide fires. You must also be 8 blocks above them.",
    Step = 1,
    Value = {Min = 3, Max = 12, Default = 6},
    Callback = function(val)
        K.TRI_ALIGN = math.floor(val)
    end,
})

SettingsTab:Slider({
    Title = "Trident Charge Ticks",
    Desc = "Ticks use is held on the trident before each release. Lower is faster. Uncalibrated: raise it if the riptide does not fire.",
    Step = 1,
    Value = {Min = 6, Max = 30, Default = 10},
    Callback = function(val)
        K.TRI_CHARGE_TICKS = math.floor(val)
    end,
})

-- Fly | the game's own creative flight. Sets your Gamemode attribute to creative on this client and keeps state.flying on, so
-- the movement code runs flyTick: jump goes up, sneak goes down, sprint doubles the speed. Turning it off puts the attribute back.
-- Whether the server tolerates the flight is not something the dump can say.
K.flyOn = false
K.flyOrig = nil
K.flySaved = false
K.flyLocked = false

function K.flySet(on)
    if on == K.flyOn then return end
    K.flyOn = on
    if on then
        if not K.flySaved then
            K.flyOrig = LP:GetAttribute("Gamemode")
            K.flySaved = true
        end
        LP:SetAttribute("Gamemode", "creative")
        if K.boostOn then K.boostSet(false) end
        if K.flyBtn then K.flyBtn.Text = "FLY: ON" end
    else
        if K.flySaved then
            LP:SetAttribute("Gamemode", K.flyOrig)
            K.flySaved = false
        end
        local st = Controller.state
        if st then st.flying = false end
        if K.flyBtn then K.flyBtn.Text = "FLY" end
    end
end

function K.flyTick(state)
    if not K.flyOn or not state or not isAlive() then return end
    if LP:GetAttribute("Gamemode") ~= "creative" then LP:SetAttribute("Gamemode", "creative") end
    state.flying = true
    state.gliding = false
end

table.insert(Controller.beforeTick, 4, K.flyTick)

-- Elytra Boost | while you glide, rocketTicks is kept topped up, so the firework thrust (up to 1.5 blocks a tick along your look)
-- never runs out and no firework is used. Jump in the air and it wears the elytra, starts the glide, and after K.boostGround
-- ticks on the ground it swaps the chestplate back. Steer with the camera.
K.boostOn = false
K.boostSwapBack = true
K.boostLocked = false
K.boostGround = 0
K.boostLastJump = -100
K.boostPct = 100
K.BOOST_MAX = 4

function K.boostSet(on)
    if on == K.boostOn then return end
    K.boostOn = on
    K.boostGround = 0
    if on and K.flyOn then K.flySet(false) end
    if K.boostBtn then K.boostBtn.Text = on and "BOOST: ON" or "ELY BOOST" end
end

function K.boostTick(state)
    if not K.boostOn or K.flyOn or not state or not isAlive() or not u116_queue then return end
    if elytraTargetId or K.esTarget then return end
    local tick = Controller.tickCount
    local chest = Hands.inv.armor and Hands.inv.armor.chest
    local wearing = chest ~= nil and chest.id == "elytra"
    if state.onGround then
        K.boostGround = K.boostGround + 1
        if wearing and K.boostSwapBack and K.boostGround >= 10 and not state.gliding then
            swapChestArmor(false, false)
        end
        return
    end
    K.boostGround = 0
    if state.gliding then
        if K.govOn and Cfg.AutoMace and getClosestTarget(K.STRIKE_RANGE, 360) then return end
        state.rocketTicks = math.max(state.rocketTicks or 0, 2)
        if K.boostPct > 100 then
            local extra = (K.boostPct - 100) / 100 * 0.15
            local nv = state.vel + Controller.look() * extra
            if nv.Magnitude <= K.BOOST_MAX then state.vel = nv end
        end
        return
    end
    if not wearing then
        swapChestArmor(true, false)
        return
    end
    if tick - K.boostLastJump >= 8 and state.vel.Y < 0 then
        pulseJump()
        K.boostLastJump = tick
    end
end

table.insert(Controller.beforeTick, 5, K.boostTick)

K.flyGui, K.flyBtn = makeFloatBtn("FLY", function() K.flySet(not K.flyOn) end, -830, function() return K.flyLocked end)
K.flyGui.Enabled = false
K.boostGui, K.boostBtn = makeFloatBtn("ELY BOOST", function() K.boostSet(not K.boostOn) end, -910, function() return K.boostLocked end)
K.boostGui.Enabled = false
K.boostBtn.TextSize = 11

MainTab:Section({ Title = "Fly and Elytra Boost" })

MainTab:Toggle({
    Title = "Fly Button",
    Desc = "Shows the floating FLY button. On: free flight, jump goes up, sneak goes down, sprint is faster.",
    Default = false,
    Callback = function(val)
        K.flyGui.Enabled = val
        if not val then K.flySet(false) end
    end,
})


MainTab:Toggle({
    Title = "Elytra Boost Button",
    Desc = "Shows the floating ELY BOOST button. On: jump in the air and you glide with endless firework thrust along your camera.",
    Default = false,
    Callback = function(val)
        K.boostGui.Enabled = val
        if not val then K.boostSet(false) end
    end,
})


MainTab:Slider({
    Title = "Elytra Boost Speed (percent)",
    Desc = "100 is the plain firework thrust, 1.5 blocks a tick. Above that adds extra forward speed along your camera while you glide, capped at 4 blocks a tick.",
    Step = 5,
    Value = {Min = 100, Max = 300, Default = 100},
    Callback = function(val)
        K.boostPct = val
    end,
})

MainTab:Toggle({
    Title = "Boost Swaps Chestplate Back",
    Desc = "After about half a second on the ground, Elytra Boost puts your chestplate back on.",
    Default = true,
    Callback = function(val)
        K.boostSwapBack = val
    end,
})

-- Elytra Boost as fireworks | chainFire (Elytra Mace, Elytra Spear) asks here first. "Instead" always uses boost thrust,
-- "when out" only when the hotbar has no firework. Thrust is rocketTicks topped up to K.BOOST_TICKS, so it needs a glide.
K.boostInstead = false
K.boostWhenOut = false
K.BOOST_TICKS = 20

function K.boostThrust()
    local st = Controller.state
    if st and st.gliding then
        st.rocketTicks = math.max(st.rocketTicks or 0, K.BOOST_TICKS)
        return true
    end
    return false
end

function K.boostForFireworks(fwSlot)
    return K.boostInstead == true or (K.boostWhenOut == true and not fwSlot)
end

SettingsTab:Section({ Title = "Elytra Boost As Fireworks" })

SettingsTab:Toggle({
    Title = "Use Elytra Boost Instead Of Fireworks",
    Desc = "Elytra Mace and Elytra Spear thrust with Elytra Boost and never use a firework, even if you have some.",
    Default = false,
    Callback = function(val)
        K.boostInstead = val
    end,
})

SettingsTab:Toggle({
    Title = "Use Elytra Boost When Fireworks Run Out",
    Desc = "Uses fireworks while the hotbar has them, then switches to Elytra Boost thrust. Those features also start with no fireworks at all.",
    Default = false,
    Callback = function(val)
        K.boostWhenOut = val
    end,
})

-- Button placement | the old defaults (-510, -830, -910 pixels from the right edge) sat off the screen on narrow viewports, that is
-- why FLY did not show for some players. Anything off screen is moved into rows above the main row, and so is its default.
function K.btnClampAll()
    local cam = workspace.CurrentCamera
    local vx = cam and cam.ViewportSize.X or 800
    local cols = math.max(1, math.floor((vx - 100) / 80))
    local names = {}
    for name in pairs(K.floatReg) do table.insert(names, name) end
    table.sort(names)
    local n = 0
    local function off(pos)
        return pos.X.Scale == 1 and (vx + pos.X.Offset) < 8
    end
    for _, name in ipairs(names) do
        local reg = K.floatReg[name]
        local defOff = reg.def and off(reg.def)
        local curOff = off(reg.btn.Position)
        if defOff or curOff then
            local col, row = n % cols, math.floor(n / cols) + 1
            local fresh = UDim2.new(1, -90 - col * 80, 0.5, -row * 80)
            if defOff then reg.def = fresh end
            if curOff then reg.btn.Position = fresh end
            n = n + 1
        end
    end
    if n > 0 then K.autosaveDirty = true end
end

-- Target Whole Server | picks a random one of the three closest players (bounty players first), runs the chosen method on them
-- until they are dead, then moves on to the next. Whitelisted players are never picked.
K.srvOn = false
K.srvMethod = "Elytra Spear"
K.srvLast = 0
K.srvFails = 0
K.srvMethods = {"Elytra Spear", "Trident Mace", "Elytra Mace"}

function K.srvActive()
    return K.esTarget ~= nil or K.triTargetId ~= nil or elytraTargetId ~= nil
end

function K.srvPick()
    local st = Controller.state
    if not st then return nil end
    local list = {}
    for _, t in ipairs(World.targets()) do
        if t.model and t.feet then table.insert(list, {t = t, d = (t.feet - st.pos).Magnitude}) end
    end
    if #list == 0 then return nil end
    table.sort(list, function(x, y) return x.d < y.d end)
    for _, e in ipairs(list) do
        if K.bountyOfModel and K.bountyOfModel(e.t.model) then return e.t end
    end
    return list[math.random(1, math.min(3, #list))].t
end

function K.srvStart(t)
    if K.srvMethod == "Trident Mace" then
        K.triStart(t)
    elseif K.srvMethod == "Elytra Mace" then
        startElytraChain(t)
    else
        K.esStart(t)
    end
end

task.spawn(function()
    while not K.unloaded do
        task.wait(0.5)
        if K.srvOn and isAlive() and not K.srvActive() and os.clock() - K.srvLast >= 1 then
            local t = K.srvPick()
            if t then
                K.srvLast = os.clock()
                pcall(K.srvStart, t)
                if K.srvActive() then
                    K.srvFails = 0
                else
                    K.srvFails = K.srvFails + 1
                    K.srvLast = os.clock() + 3
                    if K.srvFails >= 3 then
                        K.srvOn = false
                        notify("Target Whole Server", "Stopped, the method could not start. Check the hotbar for it.")
                    end
                end
            end
        end
    end
end)

CombatTab:Section({ Title = "Target Whole Server" })

CombatTab:Toggle({
    Title = "Target Whole Server",
    Desc = "Picks a random one of the closest players and goes at them with the method below until they die, then the next one. Turn it off before using a method button by hand.",
    Default = false,
    Callback = function(val)
        K.srvOn = val
        K.srvFails = 0
        if not val then
            if K.esTarget then K.esStop(nil) end
            if K.triTargetId then K.triStop(nil) end
            if elytraTargetId then stopElytraChain() end
        end
    end,
})

CombatTab:Dropdown({
    Title = "Server Target Method",
    Desc = "Elytra Spear, Trident Mace or Elytra Mace.",
    Values = K.srvMethods,
    Value = "Elytra Spear",
    Callback = function(val)
        if type(val) == "string" then K.srvMethod = val end
    end,
})

-- Bounty | only the owner role can place one. Entries live in the owner's saved file; a hosted JSON list (Bounty List URL)
-- is how everyone else gets them. A player on the list who is in the server triggers a notification once.
K.bounties = {}
K.bountyRemote = {}
K.bountyUrl = ""
K.bountySeen = {}
K.bountyForm = {who = "", reason = "", price = ""}

do
    local saved = loadFromFile("bounties")
    if type(saved) == "table" then K.bounties = saved end
    local savedUrl = loadFromFile("bountyurl")
    if type(savedUrl) == "table" and type(savedUrl.url) == "string" then K.bountyUrl = savedUrl.url end
end

function K.bountyList()
    local out = {}
    for _, b in ipairs(K.bounties) do table.insert(out, b) end
    for _, b in ipairs(K.bountyRemote) do table.insert(out, b) end
    return out
end

function K.bountyMatchPlayer(b, plr)
    if b.id and plr.UserId == b.id then return true end
    if b.user then
        local u = tostring(b.user):lower()
        return plr.Name:lower() == u or plr.DisplayName:lower() == u
    end
    return false
end

function K.bountyOfModel(model)
    if not model then return nil end
    local n = model.Name:lower()
    local dn = tostring(model:GetAttribute("DisplayName") or ""):lower()
    for _, b in ipairs(K.bountyList()) do
        if b.user then
            local u = tostring(b.user):lower()
            if u == n or u == dn then return b end
        end
        if b.id then
            local plr = Players:GetPlayerByUserId(b.id)
            if plr and plr.Name:lower() == n then return b end
        end
    end
    return nil
end

function K.bountyFetch()
    if K.bountyUrl == "" then return end
    local ok, body = pcall(function() return game:HttpGet(K.bountyUrl, true) end)
    if not ok or type(body) ~= "string" then return end
    local okJ, data = pcall(EspHttp.JSONDecode, EspHttp, body)
    if not okJ or type(data) ~= "table" then return end
    local list = {}
    for _, b in ipairs(data) do
        if type(b) == "table" and (b.user or b.id) then
            table.insert(list, {user = b.user, id = tonumber(b.id), reason = tostring(b.reason or ""), price = b.price ~= nil and tostring(b.price) or ""})
        end
    end
    K.bountyRemote = list
end

task.spawn(function()
    while not K.unloaded do
        pcall(K.bountyFetch)
        task.wait(60)
    end
end)

task.spawn(function()
    while not K.unloaded do
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LP and not K.bountySeen[plr.UserId] then
                for _, b in ipairs(K.bountyList()) do
                    if K.bountyMatchPlayer(b, plr) then
                        K.bountySeen[plr.UserId] = true
                        notify("Bounty", plr.Name .. " is in the server. " .. tostring(b.price) .. " for: " .. tostring(b.reason) .. ". Attack him.")
                        break
                    end
                end
            end
        end
        task.wait(3)
    end
end)

track(Players.PlayerRemoving:Connect(function(plr)
    K.bountySeen[plr.UserId] = nil
end))

K.BountyTab = Window:Tab({
    Title = "Bounty",
    Icon = "target",
})

K.BountyTab:Section({ Title = "Bounty List" })

K.BountyTab:Button({
    Title = "Show Bounties",
    Callback = function()
        local list = K.bountyList()
        if #list == 0 then
            notify("Bounty", "No bounties")
            return
        end
        for i = 1, math.min(#list, 8) do
            local b = list[i]
            notify("Bounty " .. i, tostring(b.user or b.id) .. " | " .. tostring(b.price) .. " | " .. tostring(b.reason))
        end
    end,
})

K.BountyTab:Button({
    Title = "Attack Bounty Target",
    Desc = "Starts the Server Target Method on the nearest bounty player in the server.",
    Callback = function()
        local best, bestD = nil, math.huge
        local st = Controller.state
        for _, t in ipairs(World.targets()) do
            if t.model and st and K.bountyOfModel(t.model) then
                local d = (t.feet - st.pos).Magnitude
                if d < bestD then best, bestD = t, d end
            end
        end
        if not best then
            notify("Bounty", "No bounty player in range")
            return
        end
        K.srvStart(best)
    end,
})

K.BountyTab:Input({
    Title = "Bounty List URL",
    Desc = "A link to a JSON list the owner hosts, so every player gets the same bounties. Format: [{\"user\":\"name\",\"id\":123,\"reason\":\"why\",\"price\":5000}]",
    Placeholder = "https://...",
    Value = K.bountyUrl,
    Callback = function(text)
        K.bountyUrl = tostring(text or "")
        saveToFile("bountyurl", {url = K.bountyUrl})
        task.spawn(function() pcall(K.bountyFetch) end)
    end,
})

if ROLE.isOwner() then
    K.BountyTab:Section({ Title = "Place Bounty (owner)" })

    K.BountyTab:Input({
        Title = "Player",
        Desc = "Username or user id.",
        Placeholder = "username or id",
        Value = "",
        Callback = function(text)
            K.bountyForm.who = tostring(text or "")
        end,
    })

    K.BountyTab:Input({
        Title = "Reason",
        Placeholder = "reason",
        Value = "",
        Callback = function(text)
            K.bountyForm.reason = tostring(text or "")
        end,
    })

    K.BountyTab:Input({
        Title = "Price",
        Placeholder = "5000 or a Netherite set",
        Value = "",
        Callback = function(text)
            K.bountyForm.price = tostring(text or "")
        end,
    })

    K.BountyTab:Button({
        Title = "Place Bounty",
        Callback = function()
            local f = K.bountyForm
            local who = f.who:gsub("^%s+", "")
            who = who:gsub("%s+$", "")
            if who == "" or f.price:gsub("%s", "") == "" then
                notify("Bounty", "Player and a price are needed")
                return
            end
            local entry = {reason = f.reason, price = f.price}
            if who:match("^%d+$") then entry.id = tonumber(who) else entry.user = who end
            table.insert(K.bounties, entry)
            saveToFile("bounties", K.bounties)
            notify("Bounty", "Placed on " .. who .. " for " .. tostring(f.price))
        end,
    })

    K.BountyTab:Button({
        Title = "Remove Last Bounty",
        Callback = function()
            local removed = table.remove(K.bounties)
            saveToFile("bounties", K.bounties)
            notify("Bounty", removed and "Removed the last bounty" or "No bounties to remove")
        end,
    })

    K.BountyTab:Button({
        Title = "Copy Bounty JSON",
        Desc = "Copies the list in the format the Bounty List URL expects, to paste into the file you host.",
        Callback = function()
            local json = EspHttp:JSONEncode(K.bounties)
            if setclipboard then
                setclipboard(json)
                notify("Bounty", "Copied")
            else
                notify("Bounty", "setclipboard is not available here")
            end
        end,
    })
else
    K.BountyTab:Section({ Title = "Place Bounty" })
    K.BountyTab:Button({
        Title = "Owner Only",
        Desc = "Only the owner can place bounties.",
        Callback = function()
            notify("Bounty", "Only the owner can place bounties")
        end,
    })
end

-- Optimization | No Fog, No Rain, Potato Mode. Everything changed is remembered and put back when the toggle goes off.
K.LIGHT = game:GetService("Lighting")
K.fogOn, K.rainOn, K.potatoOn = false, false, false
K.fogSaved = nil
K.rainSaved = setmetatable({}, {__mode = "k"})
K.potato = {on = false, fx = setmetatable({}, {__mode = "k"}), emit = setmetatable({}, {__mode = "k"}), shadow = setmetatable({}, {__mode = "k"})}

function K.fogApply(on)
    local L = K.LIGHT
    if on then
        if not K.fogSaved then
            K.fogSaved = {start = L.FogStart, finish = L.FogEnd, atm = {}}
            for _, a in ipairs(L:GetChildren()) do
                if a:IsA("Atmosphere") then K.fogSaved.atm[a] = {a.Density, a.Haze} end
            end
        end
        L.FogStart = 9e8
        L.FogEnd = 1e9
        for a in pairs(K.fogSaved.atm) do
            a.Density = 0
            a.Haze = 0
        end
    elseif K.fogSaved then
        L.FogStart = K.fogSaved.start
        L.FogEnd = K.fogSaved.finish
        for a, v in pairs(K.fogSaved.atm) do
            if a.Parent then
                a.Density = v[1]
                a.Haze = v[2]
            end
        end
        K.fogSaved = nil
    end
end

function K.rainMatch(name)
    local l = tostring(name):lower()
    return l:find("rain", 1, true) ~= nil and not l:find("terrain", 1, true) and not l:find("rainbow", 1, true)
end

function K.rainOff(d)
    if K.rainSaved[d] ~= nil then return end
    if d:IsA("PostEffect") or d:IsA("ParticleEmitter") or d:IsA("Beam") then
        K.rainSaved[d] = d.Enabled
        d.Enabled = false
    elseif d:IsA("Sound") then
        K.rainSaved[d] = d.Volume
        d.Volume = 0
    end
end

function K.rainApply(on)
    if on then
        for _, d in ipairs(K.LIGHT:GetChildren()) do
            if d:IsA("PostEffect") and K.rainMatch(d.Name) then K.rainOff(d) end
        end
        for _, d in ipairs(workspace:GetDescendants()) do
            if (d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Sound")) and (K.rainMatch(d.Name) or (d.Parent and K.rainMatch(d.Parent.Name))) then
                K.rainOff(d)
            end
        end
    else
        for d, v in pairs(K.rainSaved) do
            if d.Parent then
                if d:IsA("Sound") then d.Volume = v else d.Enabled = v end
            end
            K.rainSaved[d] = nil
        end
    end
end

K.EMIT = {"ParticleEmitter", "Trail", "Beam", "Smoke", "Fire", "Sparkles"}

function K.isEmitter(d)
    for _, c in ipairs(K.EMIT) do
        if d:IsA(c) then return true end
    end
    return false
end

function K.potatoApply(on)
    local L, P = K.LIGHT, K.potato
    if on then
        if not P.on then
            P.on = true
            P.shadows = L.GlobalShadows
            pcall(function() P.quality = settings().Rendering.QualityLevel end)
            pcall(function()
                local t = workspace.Terrain
                P.terrain = {t.Decoration, t.WaterReflectance, t.WaterWaveSize}
            end)
        end
        L.GlobalShadows = false
        pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Level01 end)
        pcall(function()
            local t = workspace.Terrain
            t.Decoration = false
            t.WaterReflectance = 0
            t.WaterWaveSize = 0
        end)
        for _, e in ipairs(L:GetChildren()) do
            if e:IsA("PostEffect") and P.fx[e] == nil then
                P.fx[e] = e.Enabled
                e.Enabled = false
            end
        end
        task.spawn(function()
            local n = 0
            for _, d in ipairs(workspace:GetDescendants()) do
                if not K.potatoOn then return end
                if K.isEmitter(d) then
                    if P.emit[d] == nil then
                        P.emit[d] = d.Enabled
                        d.Enabled = false
                    end
                elseif d:IsA("BasePart") and d.CastShadow and P.shadow[d] == nil then
                    P.shadow[d] = true
                    d.CastShadow = false
                end
                n = n + 1
                if n % 400 == 0 then task.wait() end
            end
        end)
    elseif P.on then
        P.on = false
        L.GlobalShadows = P.shadows
        if P.quality then pcall(function() settings().Rendering.QualityLevel = P.quality end) end
        if P.terrain then
            pcall(function()
                local t = workspace.Terrain
                t.Decoration, t.WaterReflectance, t.WaterWaveSize = P.terrain[1], P.terrain[2], P.terrain[3]
            end)
        end
        for e, v in pairs(P.fx) do
            if e.Parent then e.Enabled = v end
            P.fx[e] = nil
        end
        for d, v in pairs(P.emit) do
            if d.Parent then d.Enabled = v end
            P.emit[d] = nil
        end
        for d in pairs(P.shadow) do
            if d.Parent then d.CastShadow = true end
            P.shadow[d] = nil
        end
    end
end

track(workspace.DescendantAdded:Connect(function(d)
    if K.unloaded then return end
    if K.potatoOn then
        if K.isEmitter(d) then
            if K.potato.emit[d] == nil then
                K.potato.emit[d] = d.Enabled
                d.Enabled = false
            end
        elseif d:IsA("BasePart") and d.CastShadow and K.potato.shadow[d] == nil then
            K.potato.shadow[d] = true
            d.CastShadow = false
        end
    end
    if K.rainOn and (d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Sound")) and (K.rainMatch(d.Name) or (d.Parent and K.rainMatch(d.Parent.Name))) then
        K.rainOff(d)
    end
end))

task.spawn(function()
    while not K.unloaded do
        task.wait(1)
        if K.fogOn then pcall(K.fogApply, true) end
        if K.rainOn then
            for _, d in ipairs(K.LIGHT:GetChildren()) do
                if d:IsA("PostEffect") and K.rainMatch(d.Name) then K.rainOff(d) end
            end
        end
        if K.potatoOn then
            pcall(function() K.LIGHT.GlobalShadows = false end)
            for _, e in ipairs(K.LIGHT:GetChildren()) do
                if e:IsA("PostEffect") and K.potato.fx[e] == nil then
                    K.potato.fx[e] = e.Enabled
                    e.Enabled = false
                end
            end
        end
    end
end)

MiscTab:Section({ Title = "Optimization" })

MiscTab:Toggle({
    Title = "No Fog",
    Desc = "Pushes the fog out of range and zeroes the atmosphere haze. Put back when turned off.",
    Default = false,
    Callback = function(val)
        K.fogOn = val
        pcall(K.fogApply, val)
    end,
})

MiscTab:Toggle({
    Title = "No Rain",
    Desc = "Switches off the rain tint (GameRainLight) and any rain particles, beams and sounds. Put back when turned off.",
    Default = false,
    Callback = function(val)
        K.rainOn = val
        pcall(K.rainApply, val)
    end,
})

MiscTab:Toggle({
    Title = "Potato Mode",
    Desc = "Lowest render quality, no shadows, no post effects, no particles, trails or beams, plain terrain. Put back when turned off.",
    Default = false,
    Callback = function(val)
        K.potatoOn = val
        pcall(K.potatoApply, val)
    end,
})

task.delay(1.5, function()
    if not K.unloaded then pcall(K.btnClampAll) end
end)
pcall(K.btnClampAll)

-- Hit fixes | closing in at rocket speed (1.5 blocks a tick) is why the mace and spear swings went past the target: the server sees you
-- late and far. Inside K.STRIKE_RANGE blocks the sideways speed is capped (the rocket tops out at 1.5) and the thrust stops.
-- The Elytra Mace chain, the spear charge and Auto Mace while gliding all use it. Up and down speed is left alone.
K.govOn = false
K.STRIKE_RANGE = 16
K.STRIKE_CAP = 0.9
K.SPEAR_CAP = 1.1
K.DIVE_LEAD = 6

function K.govern(state, cap)
    if not K.govOn then return end
    local v = state.vel
    local h = math.sqrt(v.X * v.X + v.Z * v.Z)
    if h > cap then
        local k = cap / h
        state.vel = Vector3.new(v.X * k, v.Y, v.Z * k)
    end
    state.rocketTicks = 0
end

function K.governTick(state)
    if not Cfg.AutoMace or elytraTargetId or K.triTargetId or K.esTarget then return end
    if not state or not isAlive() or not state.gliding then return end
    if getClosestTarget(K.STRIKE_RANGE, 360) then K.govern(state, K.STRIKE_CAP) end
end

table.insert(Controller.beforeTick, 6, K.governTick)

SettingsTab:Section({ Title = "Mace and Spear Hits" })

SettingsTab:Toggle({
    Title = "Slow Down Near Target",
    Desc = "Caps your sideways speed and stops the boost thrust close to the target, so mace and spear swings land instead of flying past. Off by default because it makes the elytra slower. Turn it on if your hits miss.",
    Default = false,
    Callback = function(val)
        K.govOn = val
    end,
})

SettingsTab:Slider({
    Title = "Slowdown Range",
    Desc = "Blocks from the target where your sideways speed is capped and the boost thrust stops. Elytra Mace, spear charge and Auto Mace while gliding.",
    Step = 1,
    Value = {Min = 8, Max = 30, Default = 16},
    Callback = function(val)
        K.STRIKE_RANGE = math.floor(val)
    end,
})

SettingsTab:Slider({
    Title = "Mace Speed Cap (tenths of a block per tick)",
    Desc = "9 is 0.9 blocks a tick. Higher is faster but misses more.",
    Step = 1,
    Value = {Min = 4, Max = 15, Default = 9},
    Callback = function(val)
        K.STRIKE_CAP = val / 10
    end,
})

SettingsTab:Slider({
    Title = "Spear Speed Cap (tenths of a block per tick)",
    Desc = "11 is 1.1 blocks a tick, used while the spear charge is held.",
    Step = 1,
    Value = {Min = 4, Max = 15, Default = 11},
    Callback = function(val)
        K.SPEAR_CAP = val / 10
    end,
})

SettingsTab:Slider({
    Title = "Elytra Mace Height",
    Desc = "Blocks above the target the chain climbs to before it dives. Higher is more mace damage.",
    Step = 1,
    Value = {Min = 8, Max = 40, Default = 14},
    Callback = function(val)
        EL.height = math.floor(val)
    end,
})

SettingsTab:Slider({
    Title = "Auto Mace Dive Lead",
    Desc = "Blocks past reach where a gliding Auto Mace starts the dive that takes the elytra off.",
    Step = 1,
    Value = {Min = 2, Max = 12, Default = 6},
    Callback = function(val)
        K.DIVE_LEAD = math.floor(val)
    end,
})

-- Aimbot | moves the real camera (yaw and pitch) toward the best aim point of the player closest to your crosshair, inside the
-- radius and the angle. Speed is the share of the gap closed each tick. Not used while a chain feature is running.
K.aimOn = false
K.aimRadius = 30
K.aimSpeed = 30
K.aimAngle = 45

function K.aimTick(state)
    if not K.aimOn or not state or not isAlive() then return end
    if elytraTargetId or K.esTarget or K.triTargetId then return end
    local eye = Controller.eye()
    if not eye then return end
    local look = Controller.look()
    local bestAng, bestYaw, bestPitch = math.rad(K.aimAngle), nil, nil
    for _, t in ipairs(World.targets()) do
        if t.model and t.feet then
            local d = (t.feet - state.pos).Magnitude
            if d <= K.aimRadius then
                local _, ay, ap = getBestAimPointAndAngles(eye, t)
                local dir = CFrame.fromEulerAnglesYXZ(ap, ay, 0).LookVector
                local ang = math.acos(math.clamp(look:Dot(dir), -1, 1))
                if ang <= bestAng then
                    local wall = World.blockRay(eye, dir, d, {"Solid"})
                    if not wall or wall.dist >= d - 1.5 then
                        bestAng, bestYaw, bestPitch = ang, ay, ap
                    end
                end
            end
        end
    end
    if not bestYaw then return end
    local a = math.clamp(K.aimSpeed / 100, 0.02, 1)
    Controller.yaw = Controller.yaw + K.headAngle(Controller.yaw, bestYaw) * a
    Controller.pitch = math.clamp(Controller.pitch + (bestPitch - Controller.pitch) * a, -1.5, 1.5)
end

table.insert(Controller.beforeTick, 1, K.aimTick)

CombatTab:Section({ Title = "Aimbot" })

CombatTab:Toggle({
    Title = "Aimbot",
    Desc = "Turns your camera toward the player closest to your crosshair, inside the radius and angle below.",
    Default = false,
    Callback = function(val)
        K.aimOn = val
    end,
})

CombatTab:Slider({
    Title = "Aimbot Radius",
    Desc = "Blocks. Players farther than this are ignored.",
    Step = 1,
    Value = {Min = 5, Max = 120, Default = 30},
    Callback = function(val)
        K.aimRadius = math.floor(val)
    end,
})

CombatTab:Slider({
    Title = "Aimbot Speed",
    Desc = "How much of the gap to the player is closed each tick. 100 snaps, low is smooth.",
    Step = 1,
    Value = {Min = 1, Max = 100, Default = 30},
    Callback = function(val)
        K.aimSpeed = math.floor(val)
    end,
})

CombatTab:Slider({
    Title = "Aimbot Angle",
    Desc = "Degrees. A player must be within this angle of your crosshair to be targeted.",
    Step = 1,
    Value = {Min = 5, Max = 180, Default = 45},
    Callback = function(val)
        K.aimAngle = math.floor(val)
    end,
})

-- Lunge FX | the game's own lunge sound plays when the LUNGE button fires, and K.lungeBoost adds sideways speed along your look
K.lungeSoundOn = true
K.lungeSoundId = 140365441301368
K.lungeBoost = 0

function K.lungeFx()
    if K.lungeSoundOn then
        local snd = Instance.new("Sound")
        snd.SoundId = "rbxassetid://" .. K.lungeSoundId
        snd.Volume = 1
        snd.Parent = game:GetService("SoundService")
        snd:Play()
        game:GetService("Debris"):AddItem(snd, 4)
    end
    if K.lungeBoost > 0 then
        local st = Controller.state
        if st then
            local yaw = Controller.yaw
            st.vel = st.vel + Vector3.new(-math.sin(yaw), 0, -math.cos(yaw)) * K.lungeBoost
        end
    end
end

SettingsTab:Section({ Title = "Lunge Sound and Speed" })

SettingsTab:Toggle({
    Title = "Lunge Sound",
    Desc = "Plays the whoosh when the LUNGE button fires.",
    Default = true,
    Callback = function(val)
        K.lungeSoundOn = val
    end,
})

SettingsTab:Slider({
    Title = "Lunge Speed Boost (tenths of a block per tick)",
    Desc = "Extra forward speed on top of the game's own lunge. 0 is off, 10 adds a full block a tick.",
    Step = 1,
    Value = {Min = 0, Max = 20, Default = 0},
    Callback = function(val)
        K.lungeBoost = val / 10
    end,
})

-- Small Hitbox | the state packet carries spin, and the shared Physics.height uses the short glide height whenever spin is above
-- zero, so you walk normally while the hitbox stays the glide size. Only the packet is changed, your own camera and eye are not.
K.smallHit = false

SettingsTab:Section({ Title = "Small Hitbox" })

SettingsTab:Toggle({
    Title = "Small Hitbox",
    Desc = "Keeps your hitbox at the short glide size while you walk normally. Others may see the spin pose.",
    Default = false,
    Callback = function(val)
        K.smallHit = val
    end,
})

-- Wanted on ESP | a player on the bounty list gets a red WANTED line under their ESP name with the price and reason
function K.bountyOfPlayer(plr)
    for _, b in ipairs(K.bountyList()) do
        if K.bountyMatchPlayer(b, plr) then return b end
    end
    return nil
end

function K.richSafe(text)
    text = tostring(text):gsub("&", "&amp;")
    text = text:gsub("<", "&lt;")
    return (text:gsub(">", "&gt;"))
end

task.spawn(function()
    while not K.unloaded do
        for plr, parts in pairs(espParts) do
            local label = parts.wantedLabel
            if label and label.Parent then
                local b = K.bountyOfPlayer(plr)
                local text = ""
                if b then
                    text = '<font color="#ff3030">WANTED</font> ' .. K.richSafe(b.price) .. ' | ' .. K.richSafe(b.reason)
                end
                if label.Text ~= text then label.Text = text end
            end
        end
        task.wait(1)
    end
end)

-- Walk Speed | scales your sideways speed a little each tick while you walk on the ground, tuned for the usual ground friction so
-- 200 percent lands near double the normal pace. Capped at K.WALK_CAP blocks a tick. 100 is off.
K.walkPct = 100
K.WALK_CAP = 0.9

function K.walkTick(state)
    if K.walkPct <= 100 or not state or not isAlive() then return end
    if not state.onGround or state.flying or state.gliding or (state.spinTicks or 0) > 0 then return end
    local v = state.vel
    local h = math.sqrt(v.X * v.X + v.Z * v.Z)
    if h < 0.02 then return end
    local g = (1 - 0.454 / (K.walkPct / 100)) / 0.546
    local nh = math.min(h * g, K.WALK_CAP)
    if nh > h then
        local k = nh / h
        state.vel = Vector3.new(v.X * k, v.Y, v.Z * k)
    end
end

table.insert(Controller.beforeTick, 7, K.walkTick)

MainTab:Slider({
    Title = "Walk Speed (percent)",
    Desc = "Faster walking on the ground. 100 is normal and off, 200 is about double. The server may pull you back if it is set too high.",
    Step = 5,
    Value = {Min = 100, Max = 300, Default = 100},
    Callback = function(val)
        K.walkPct = val
    end,
})

SettingsTab:Section({ Title = "Customize Buttons" })

SettingsTab:Toggle({
    Title = "Customize Buttons",
    Desc = "Every button can be dragged, resized (bottom right handle) and rotated (top handle) while this is on. Off, the default on every load, buttons are fixed in place and only tap.",
    Default = false,
    Callback = function(val)
        K.customizeOn = val
        K.refreshAllButtonStyles()
    end,
})

SettingsTab:Dropdown({
    Title = "Button Shape",
    Desc = "Applies to every button at once.",
    Values = {"Rounded", "Circle", "Square"},
    Value = "Rounded",
    Callback = function(val)
        if type(val) == "string" then
            K.btnShape = val
            K.refreshAllButtonStyles()
        end
    end,
})

SettingsTab:Slider({
    Title = "Button Size (percent)",
    Desc = "Global size on top of each button's own resize handle.",
    Step = 5,
    Value = {Min = 50, Max = 200, Default = 100},
    Callback = function(val)
        K.btnScale = val / 100
        K.refreshAllButtonStyles()
    end,
})

-- Freecam | the camera flies free while your character stays put. Controller.locked stops movement and attack input from
-- going anywhere while it is on (read from the dump: both gate on the same flag), and the camera is driven by its own render
-- loop instead of the game's camera script.
K.freecamOn = false
K.freecamSpeed = 60
K.freecamYaw, K.freecamPitch = 0, 0
K.freecamPos = nil
K.freecamOrigType = nil

function K.freecamStep(dt)
    if not K.freecamOn then return end
    local cam = workspace.CurrentCamera
    if not cam then return end
    local delta = K.UIS:GetMouseDelta()
    K.freecamYaw = K.freecamYaw - delta.X * 0.0035
    K.freecamPitch = math.clamp(K.freecamPitch - delta.Y * 0.0035, -1.5, 1.5)
    local rot = CFrame.fromEulerAnglesYXZ(K.freecamPitch, K.freecamYaw, 0)
    local move = Vector3.new(
        (Input.isDown("right") and 1 or 0) - (Input.isDown("left") and 1 or 0),
        (Input.isDown("jump") and 1 or 0) - (Input.isDown("sneak") and 1 or 0),
        (Input.isDown("back") and 1 or 0) - (Input.isDown("forward") and 1 or 0)
    )
    if move.Magnitude > 0 then
        local speed = K.freecamSpeed * (Input.isDown("sprint") and 2 or 1)
        K.freecamPos = K.freecamPos + rot:VectorToWorldSpace(move.Unit) * speed * dt
    end
    cam.CFrame = CFrame.new(K.freecamPos) * rot
end

function K.freecamSet(on)
    if on == K.freecamOn then return end
    local cam = workspace.CurrentCamera
    if on then
        if K.freelookOn then K.freelookSet(false) end
        K.freecamOrigType = cam.CameraType
        K.freecamPos = cam.CFrame.Position
        local look = cam.CFrame.LookVector
        K.freecamYaw = math.atan2(-look.X, -look.Z)
        K.freecamPitch = math.asin(math.clamp(look.Y, -1, 1))
        cam.CameraType = Enum.CameraType.Scriptable
        Controller.locked = true
        K.freecamOn = true
        if K.freecamBtn then K.freecamBtn.Text = "FREECAM: ON" end
    else
        K.freecamOn = false
        Controller.locked = false
        if cam then cam.CameraType = K.freecamOrigType or Enum.CameraType.Custom end
        if K.freecamBtn then K.freecamBtn.Text = "FREECAM" end
    end
end

track(RunService.RenderStepped:Connect(function(dt)
    if K.unloaded then return end
    pcall(K.freecamStep, dt)
end))

-- Freelook | your facing for movement and attacks freezes at whatever it was the moment you turn this on; the camera keeps
-- turning freely from there, first person, until you turn it off. You can still walk, just not turn, while it is on.
K.freelookOn = false
K.flYaw, K.flPitch = 0, 0
K.flFrozenYaw, K.flFrozenPitch = 0, 0

function K.freelookSet(on)
    if on == K.freelookOn then return end
    if on then
        if K.freecamOn then K.freecamSet(false) end
        K.flFrozenYaw, K.flFrozenPitch = Controller.yaw, Controller.pitch
        K.flYaw, K.flPitch = Controller.yaw, Controller.pitch
        K.freelookOn = true
        if K.freelookBtn then K.freelookBtn.Text = "FREELOOK: ON" end
    else
        K.freelookOn = false
        if K.freelookBtn then K.freelookBtn.Text = "FREELOOK" end
    end
end

function K.freelookRestore()
    if K.freelookOn then
        Controller.yaw = K.flFrozenYaw
        Controller.pitch = K.flFrozenPitch
    end
end

function K.freelookSetCamera()
    if not K.freelookOn then return end
    local delta = K.UIS:GetMouseDelta()
    K.flYaw = K.flYaw - delta.X * 0.0035
    K.flPitch = math.clamp(K.flPitch - delta.Y * 0.0035, -1.5, 1.5)
    local char = LP.Character
    local head = char and char:FindFirstChild("Head")
    local pos = head and head.Position or (char and char.PrimaryPart and char.PrimaryPart.Position) or Vector3.new()
    workspace.CurrentCamera.CFrame = CFrame.new(pos) * CFrame.fromEulerAnglesYXZ(K.flPitch, K.flYaw, 0)
end

game:GetService("RunService"):BindToRenderStep("ManeFreelookRestore", Enum.RenderPriority.First.Value, K.freelookRestore)
game:GetService("RunService"):BindToRenderStep("ManeFreelookCamera", Enum.RenderPriority.Camera.Value + 1, K.freelookSetCamera)

K.freecamGui, K.freecamBtn = makeFloatBtn("FREECAM", function() K.freecamSet(not K.freecamOn) end, -990)
K.freecamGui.Enabled = false
K.freecamBtn.TextSize = 11
K.freelookGui, K.freelookBtn = makeFloatBtn("FREELOOK", function() K.freelookSet(not K.freelookOn) end, -1070)
K.freelookGui.Enabled = false
K.freelookBtn.TextSize = 11

SettingsTab:Section({ Title = "Freecam and Freelook" })

SettingsTab:Toggle({
    Title = "Freecam Button",
    Desc = "Flies the camera free (WASD, jump/sneak for up/down, sprint for faster) while your character stays put. Mouse-look build, a touch control is not wired in.",
    Default = false,
    Callback = function(val)
        K.freecamGui.Enabled = val
        if not val then K.freecamSet(false) end
    end,
})

SettingsTab:Slider({
    Title = "Freecam Speed",
    Desc = "Blocks a second.",
    Step = 5,
    Value = {Min = 10, Max = 200, Default = 60},
    Callback = function(val)
        K.freecamSpeed = val
    end,
})

SettingsTab:Toggle({
    Title = "Freelook Button",
    Desc = "Look around in first person without turning your character. Movement and attacks keep using the direction you were facing when you turned it on. Mouse-look build.",
    Default = false,
    Callback = function(val)
        K.freelookGui.Enabled = val
        if not val then K.freelookSet(false) end
    end,
})

-- Armor HUD | moves the game's own ArmorStatus frame (the durability numbers) into a gui of its own, so it stays up
-- even with the rest of the HUD hidden. Turning it off puts the frame back where it was.
K.armorOn = false
K.armorFrame = nil
K.armorHome = nil
K.armorGui = nil

function K.armorApply()
    local pg = LP:FindFirstChild("PlayerGui")
    if not pg then return end
    if K.armorOn then
        local frame = K.armorFrame
        if not frame or not frame.Parent then
            K.armorFrame, K.armorHome = nil, nil
            frame = pg:FindFirstChild("ArmorStatus", true)
        end
        if not frame then return end
        if not K.armorGui or not K.armorGui.Parent then
            K.armorGui = Instance.new("ScreenGui")
            K.armorGui.Name = "ManeArmorHud"
            K.armorGui.ResetOnSpawn = false
            K.armorGui.DisplayOrder = 50
            K.armorGui.Parent = pg
        end
        if frame.Parent ~= K.armorGui then
            if not K.armorHome then
                K.armorHome = {parent = frame.Parent, pos = frame.Position, anchor = frame.AnchorPoint}
            end
            K.armorFrame = frame
            frame.AnchorPoint = Vector2.new(1, 0)
            frame.Position = UDim2.new(1, -12, 0, 12)
            frame.Parent = K.armorGui
        end
    elseif K.armorFrame and K.armorHome then
        local frame, home = K.armorFrame, K.armorHome
        if frame.Parent and home.parent and home.parent.Parent then
            frame.AnchorPoint = home.anchor
            frame.Position = home.pos
            frame.Parent = home.parent
        end
        K.armorFrame, K.armorHome = nil, nil
    end
end

-- Kill effects | the game's own KillEffects.play, run locally when your kill lands ("killed" event), so only you see it
K.kfxOn = false
K.kfxName = "lightning"
K.kfxEffects = {"lightning", "rainbow_burst", "soul_pyre", "gust_tornado", "sculk_shriek", "ender_rift", "meteor", "dragon_breath", "amethyst"}
K.kfxSeen = {}

function K.kfxPlay(effect, studPos, id, model)
    local ok, KF = pcall(resolveModule, Client, "Effects.KillEffects")
    if not ok or type(KF) ~= "table" or type(KF.play) ~= "function" then
        notify("Kill Effects", "KillEffects module not found")
        return false
    end
    if model and not model.Parent then model = nil end
    local ok2, err = pcall(KF.play, effect, studPos, id, model)
    if not ok2 then
        notify("Kill Effects", tostring(err):sub(1, 90))
        return false
    end
    return true
end

function K.kfxTick(state)
    if K.unloaded or not K.kfxOn then return end
    for _, t in ipairs(K.targetsOrig()) do
        local m = t.model
        if m then
            local rec = {feet = t.feet, height = t.height, id = t.id, model = m, t = Controller.tickCount}
            K.kfxSeen[m.Name:lower()] = rec
            local dn = m:GetAttribute("DisplayName")
            if dn then K.kfxSeen[tostring(dn):lower()] = rec end
        end
    end
end

table.insert(Controller.beforeTick, 9, K.kfxTick)

Net.on("killed", function(p)
    if K.unloaded or not K.kfxOn then return end
    local victim = type(p) == "table" and tostring(p.victim or ""):lower() or ""
    local rec = K.kfxSeen[victim]
    if not rec then
        local newest = -1
        for _, r in pairs(K.kfxSeen) do
            if r.t > newest then rec, newest = r, r.t end
        end
        if rec and Controller.tickCount - rec.t > 100 then rec = nil end
    end
    local pos
    if rec then
        pos = (rec.feet + Vector3.new(0, rec.height * 0.5, 0)) * Config.BLOCK
    else
        local eye = Controller.eye()
        if not eye then return end
        pos = (eye + Controller.look() * 4 - Vector3.new(0, 1.5, 0)) * Config.BLOCK
    end
    K.kfxPlay(K.kfxName, pos, rec and rec.id, rec and rec.model)
end)

-- Weapon skins | sets the WSkins attribute the game's WeaponSkinFX reads from your character. The attribute is local to your
-- client, so only you see it. Re-applied twice a second in case the server writes it back.
K.wskinOn = false
K.wskinWeapons = "none"
K.wskinArmor = "none"
K.wskinSaved = false
K.wskinOrig = nil

function K.wskinApply()
    local char = LP.Character
    if not char then return end
    if K.wskinOn and (K.wskinWeapons ~= "none" or K.wskinArmor ~= "none") then
        if not K.wskinSaved then
            K.wskinOrig = char:GetAttribute("WSkins")
            K.wskinSaved = true
        end
        local set = {}
        if K.wskinWeapons ~= "none" then
            for _, kind in ipairs({"sword", "axe", "spear", "mace"}) do set[kind] = K.wskinWeapons end
        end
        if K.wskinArmor ~= "none" then
            set.armor = K.wskinArmor
            set.elytra = K.wskinArmor
        end
        local json = game:GetService("HttpService"):JSONEncode(set)
        if char:GetAttribute("WSkins") ~= json then char:SetAttribute("WSkins", json) end
    elseif K.wskinSaved then
        char:SetAttribute("WSkins", K.wskinOrig)
        K.wskinSaved = false
    end
end

-- Skin changer | clones the game's own SurfaceAppearance for the skin (Assets.Skins.SkinLooks or BotLooks) into your Skin_ mesh
-- parts, the way the game skins a rig, and sets the Skin attribute the first person arm reads. Client only. A TextureID on
-- those meshes came out black, the game paints them with a SurfaceAppearance.
K.skinOn = false
K.skinSA = nil
K.skinKey = nil
K.skinAttr = nil
K.skinSlim = false
K.skinStore = setmetatable({}, {__mode = "k"})
K.skinAttrSaved = false
K.skinAttrOrig = nil
K.skinSlimOrig = nil

function K.skinRestore(char)
    for part, saved in pairs(K.skinStore) do
        if part.Parent then
            for _, c in ipairs(part:GetChildren()) do
                if c:IsA("SurfaceAppearance") and c:GetAttribute("ManeSkin") then c:Destroy() end
            end
            if saved.sa and not saved.sa.Parent then saved.sa.Parent = part end
        end
        K.skinStore[part] = nil
    end
    if K.skinAttrSaved and char then
        char:SetAttribute("Skin", K.skinAttrOrig)
        char:SetAttribute("SkinSlim", K.skinSlimOrig)
    end
    K.skinAttrSaved = false
end

function K.skinApply()
    local char = LP.Character
    if not char then return end
    if not (K.skinOn and K.skinSA) then
        if next(K.skinStore) ~= nil or K.skinAttrSaved then K.skinRestore(char) end
        return
    end
    if K.skinAttr then
        if not K.skinAttrSaved then
            K.skinAttrOrig = char:GetAttribute("Skin")
            K.skinSlimOrig = char:GetAttribute("SkinSlim")
            K.skinAttrSaved = true
        end
        if char:GetAttribute("Skin") ~= K.skinAttr then char:SetAttribute("Skin", K.skinAttr) end
        if char:GetAttribute("SkinSlim") ~= K.skinSlim then char:SetAttribute("SkinSlim", K.skinSlim) end
    end
    for _, d in ipairs(char:GetDescendants()) do
        if d:IsA("MeshPart") and d.Name:match("^Skin_") then
            local saved = K.skinStore[d]
            if not saved then
                saved = {}
                K.skinStore[d] = saved
            end
            local cur = d:FindFirstChildOfClass("SurfaceAppearance")
            if not (cur and cur:GetAttribute("ManeSkin") == K.skinKey) then
                if cur then
                    if cur:GetAttribute("ManeSkin") then
                        cur:Destroy()
                    else
                        saved.sa = cur
                        cur.Parent = nil
                    end
                end
                local clone = K.skinSA:Clone()
                clone:SetAttribute("ManeSkin", K.skinKey)
                clone.Parent = d
            end
        end
    end
end

function K.slowTick()
    K.wskinApply()
    if K.armorOn or K.armorFrame then K.armorApply() end
end

task.spawn(function()
    while not K.unloaded do
        pcall(K.slowTick)
        task.wait(0.5)
    end
end)

task.spawn(function()
    while not K.unloaded do
        pcall(K.skinApply)
        task.wait(0.1)
    end
end)

VisualTab:Section({ Title = "Armor HUD" })

VisualTab:Toggle({
    Title = "Armor HUD",
    Desc = "Keeps the armor durability HUD on screen even when the rest of the HUD is hidden.",
    Default = false,
    Callback = function(val)
        K.armorOn = val
        pcall(K.armorApply)
    end,
})

VisualTab:Section({ Title = "Kill Effects (only you see them)" })

VisualTab:Toggle({
    Title = "Kill Effects",
    Desc = "Plays the chosen game kill effect on the spot where your kill lands. Local only.",
    Default = false,
    Callback = function(val)
        K.kfxOn = val
    end,
})

VisualTab:Dropdown({
    Title = "Kill Effect",
    Desc = "lightning, rainbow_burst, soul_pyre, gust_tornado, sculk_shriek, ender_rift, meteor, dragon_breath or amethyst.",
    Values = K.kfxEffects,
    Value = "lightning",
    Callback = function(val)
        if type(val) == "string" then K.kfxName = val end
    end,
})

VisualTab:Button({
    Title = "Preview Kill Effect",
    Callback = function()
        local eye = Controller.eye()
        if not eye then return end
        local pos = eye + Controller.look() * 6 - Vector3.new(0, 1.5, 0)
        K.kfxPlay(K.kfxName, pos * Config.BLOCK, nil, nil)
    end,
})

VisualTab:Section({ Title = "Weapon Skins (only you see them)" })

VisualTab:Toggle({
    Title = "Weapon Skins",
    Desc = "Shows the chosen weapon and armor skin sets on your own gear. Local only.",
    Default = false,
    Callback = function(val)
        K.wskinOn = val
        pcall(K.wskinApply)
    end,
})

VisualTab:Dropdown({
    Title = "Weapon Skin Set",
    Desc = "Sword, axe, spear and mace.",
    Values = {"none", "frost", "inferno", "void", "celestial"},
    Value = "none",
    Callback = function(val)
        if type(val) == "string" then K.wskinWeapons = val end
    end,
})

VisualTab:Dropdown({
    Title = "Armor + Elytra Skin Set",
    Desc = "Armor and elytra.",
    Values = {"none", "frost", "inferno", "void", "celestial"},
    Value = "none",
    Callback = function(val)
        if type(val) == "string" then K.wskinArmor = val end
    end,
})

VisualTab:Section({ Title = "Skin Changer (only you see it)" })

K.skinNames = {}
K.skinSource = {}
K.skinData = nil
do
    local okSk, SkinsMod = pcall(resolveModule, Shared, "Data.Cosmetics.Skins")
    if okSk and type(SkinsMod) == "table" then K.skinData = SkinsMod end
    local assets = Shared:FindFirstChild("Assets")
    local skins = assets and assets:FindFirstChild("Skins")
    if skins then
        for _, folderName in ipairs({"SkinLooks", "BotLooks"}) do
            local f = skins:FindFirstChild(folderName)
            if f then
                for _, sa in ipairs(f:GetChildren()) do
                    if sa:IsA("SurfaceAppearance") and not K.skinSource[sa.Name] then
                        K.skinSource[sa.Name] = sa
                        table.insert(K.skinNames, sa.Name)
                    end
                end
            end
        end
    end
    table.sort(K.skinNames, function(x, y) return x:lower() < y:lower() end)
end

VisualTab:Toggle({
    Title = "Skin Changer",
    Desc = "Wears the skin picked below (or the custom texture). Local only.",
    Default = false,
    Callback = function(val)
        K.skinOn = val
        pcall(K.skinApply)
    end,
})

if #K.skinNames > 0 then
    VisualTab:Dropdown({
        Title = "Skin",
        Desc = "Every skin the game ships, player and bot skins.",
        Values = K.skinNames,
        Value = K.skinNames[1],
        Callback = function(val)
            local sa = K.skinSource[val]
            if not sa then return end
            K.skinSA = sa
            K.skinKey = val
            local d = K.skinData and K.skinData[val]
            K.skinAttr = type(d) == "table" and val or nil
            K.skinSlim = type(d) == "table" and d.slim == true
            pcall(K.skinApply)
        end,
    })
end

VisualTab:Input({
    Title = "Custom Skin Texture ID",
    Desc = "Any Roblox image asset id for a 64x64 skin texture. Overrides the skin picked above.",
    Placeholder = "rbxassetid://123456789",
    Value = "",
    Callback = function(text)
        local digits = tostring(text or ""):match("%d+")
        if digits then
            local sa = Instance.new("SurfaceAppearance")
            sa.ColorMap = "rbxassetid://" .. digits
            K.skinSA = sa
            K.skinKey = "custom:" .. digits
            K.skinAttr = nil
            pcall(K.skinApply)
        end
    end,
})


function MINI.stackAt(n)
    if n <= 9 then return Hands.inv.hotbar[n] end
    return Hands.inv.inventory[n - 10]
end

function MINI.refresh()
    if not MINI.slots then return end
    for n, data in pairs(MINI.slots) do
        setSlot(data, MINI.stackAt(n))
        data.slot.BackgroundTransparency = (MINI.sel == n) and 0.55 or 1
    end
end

function MINI.move(src, dst)
    MINI.moving = true
    pcall(function()
        Net.send({a = "inv", op = "open"})
        task.wait(0.1)
        invClick(src)
        if waitFor(function() return Hands.inv.cursor ~= nil end, 0.8) then
            invClick(dst)
            waitFor(function() return MINI.stackAt(dst) ~= nil end, 0.8)
            if Hands.inv.cursor ~= nil then
                invClick(src)
                waitFor(function() return Hands.inv.cursor == nil end, 0.8)
            end
        end
        Net.send({a = "inv", op = "close"})
        task.wait(0.1)
    end)
    MINI.moving = false
    MINI.refresh()
end

function MINI.click(n)
    if MINI.moving or potionBusy or restocking or TT.busy then return end
    if not MINI.sel then
        if MINI.stackAt(n) then MINI.sel = n end
        MINI.refresh()
        return
    end
    if MINI.sel == n then
        MINI.sel = nil
        MINI.refresh()
        return
    end
    local src = MINI.sel
    MINI.sel = nil
    MINI.refresh()
    task.spawn(MINI.move, src, n)
end

MINI.slots = {}
MINI.sel = nil
MINI.moving = false

MINI.gui = Instance.new("ScreenGui")
MINI.gui.Name = "ManeMiniInv"
MINI.gui.ResetOnSpawn = false
MINI.gui.Enabled = false
MINI.gui.DisplayOrder = 6
MINI.gui.Parent = LP:WaitForChild("PlayerGui")

MINI.ok, MINI.err = pcall(function()
local miniFrame = Instance.new("Frame")
miniFrame.Size = UDim2.new(0, 284, 0, 190)
miniFrame.Position = UDim2.new(1, -300, 0.5, -95)
miniFrame.BackgroundColor3 = Color3.fromRGB(13, 13, 17)
miniFrame.BackgroundTransparency = 0.1
miniFrame.BorderSizePixel = 0
miniFrame.Parent = MINI.gui
local miniCorner = Instance.new("UICorner")
miniCorner.CornerRadius = UDim.new(0, 10)
miniCorner.Parent = miniFrame
local miniStroke = Instance.new("UIStroke")
miniStroke.Color = Color3.fromRGB(50, 50, 80)
miniStroke.Thickness = 1
miniStroke.Parent = miniFrame

local miniHeader = Instance.new("TextLabel")
miniHeader.Size = UDim2.new(1, 0, 0, 22)
miniHeader.BackgroundTransparency = 1
miniHeader.Font = Enum.Font.GothamBold
miniHeader.TextSize = 12
miniHeader.TextColor3 = Color3.fromRGB(235, 235, 240)
miniHeader.Text = "Inventory"
miniHeader.Parent = miniFrame

local miniHotbar = Instance.new("Frame")
miniHotbar.Position = UDim2.new(0, 13, 0, 26)
miniHotbar.Size = UDim2.new(1, -26, 0, 32)
miniHotbar.BackgroundTransparency = 1
miniHotbar.Parent = miniFrame
local hotLayout = Instance.new("UIListLayout")
hotLayout.FillDirection = Enum.FillDirection.Horizontal
hotLayout.SortOrder = Enum.SortOrder.LayoutOrder
hotLayout.Padding = UDim.new(0, 3)
hotLayout.Parent = miniHotbar

local miniGrid = Instance.new("Frame")
miniGrid.Position = UDim2.new(0, 13, 0, 66)
miniGrid.Size = UDim2.new(1, -26, 0, 108)
miniGrid.BackgroundTransparency = 1
miniGrid.Parent = miniFrame
local gridLayout = Instance.new("UIGridLayout")
gridLayout.CellSize = UDim2.new(0, 26, 0, 32)
gridLayout.CellPadding = UDim2.new(0, 3, 0, 3)
gridLayout.SortOrder = Enum.SortOrder.LayoutOrder
gridLayout.Parent = miniGrid

local function miniSlot(parent, order, n)
    local data = makeSlot(parent, order, 26, true)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 1, 0)
    btn.BackgroundTransparency = 1
    btn.Text = ""
    btn.ZIndex = 20
    btn.Parent = data.slot
    btn.Activated:Connect(function() MINI.click(n) end)
    MINI.slots[n] = data
end

for i = 1, 9 do miniSlot(miniHotbar, i, i) end
for k = 1, 27 do miniSlot(miniGrid, k, k + 10) end

local miniDragging, miniDragStart, miniDragPos = false, nil, nil
miniHeader.InputBegan:Connect(function(i)
    if MINI.locked then return end
    if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
        miniDragging = true
        miniDragStart = i.Position
        miniDragPos = miniFrame.Position
    end
end)
miniHeader.InputChanged:Connect(function(i)
    if miniDragging and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
        local d = i.Position - miniDragStart
        miniFrame.Position = UDim2.new(miniDragPos.X.Scale, miniDragPos.X.Offset + d.X, miniDragPos.Y.Scale, miniDragPos.Y.Offset + d.Y)
    end
end)
miniHeader.InputEnded:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
        miniDragging = false
    end
end)
miniHeader.Active = true

if type(Hands.onChanged) == "table" then table.insert(Hands.onChanged, MINI.refresh) end
MINI.clock = 0
track(RunService.Heartbeat:Connect(function(dt)
    if not MINI.gui.Enabled then return end
    MINI.clock = MINI.clock + dt
    if MINI.clock < 0.5 then return end
    MINI.clock = 0
    MINI.refresh()
end))
end)
if not MINI.ok then warn("[maneclient] mini inventory: " .. tostring(MINI.err)) end

do
    local savedRole = loadFromFile("rolecolor")
    if type(savedRole) == "table" then ROLE.apply(savedRole) end
end

if ROLE.url ~= "" then
    task.spawn(function()
        while ROLE.alive do
            local ok, body = pcall(function() return game:HttpGet(ROLE.url, true) end)
            if ok and type(body) == "string" then
                local okJ, data = pcall(EspHttp.JSONDecode, EspHttp, body)
                if okJ and type(data) == "table" then
                    if ROLE.isOwner() then data.owner = nil end
                    ROLE.apply(data)
                end
            end
            task.wait(60)
        end
    end)
end

if ROLE.isOwner() then
    local okOwner, errOwner = pcall(function()
    SettingsTab:Section({ Title = "Owner" })
    SettingsTab:Colorpicker({
        Title = "Owner Tag Color",
        Desc = "Sets the color of your Owner tag.",
        Default = ROLE.colors.owner,
        Callback = function(color)
            ROLE.colors.owner = color
            saveToFile("rolecolor", {owner = "#" .. color:ToHex()})
        end,
    })
    SettingsTab:Button({
        Title = "Copy Color JSON",
        Desc = "Copies the owner color as JSON for the shared color file.",
        Icon = "copy",
        Callback = function()
            local ok = pcall(setclipboard, '{"owner":"#' .. ROLE.colors.owner:ToHex() .. '"}')
            notify("Owner", ok and "Color JSON copied" or "Clipboard is not available on this executor")
        end,
    })
    end)
    if not okOwner then warn("[maneclient] owner color picker: " .. tostring(errOwner)) end
end

ROLE.gui = Instance.new("ScreenGui")
ROLE.gui.Name = "ManeRoleGui"
ROLE.gui.ResetOnSpawn = false
ROLE.gui.IgnoreGuiInset = true
ROLE.gui.DisplayOrder = 4
ROLE.gui.Parent = LP:WaitForChild("PlayerGui")

track(Players.PlayerRemoving:Connect(function(p)
    local t = ROLE.tags[p]
    if t then
        t:Destroy()
        ROLE.tags[p] = nil
    end
end))

track(RunService.RenderStepped:Connect(function()
    local cam = workspace.CurrentCamera
    if not cam then return end
    for _, player in ipairs(Players:GetPlayers()) do
        local role = player ~= LP and ROLE.of(player)
        local tag = ROLE.tags[player]
        local char = player.Character
        local head = char and char:FindFirstChild("Head")
        local holder = activeESP[player]
        local viaEsp = espEnabled and holder ~= nil and holder.Visible
        if role and head and not viaEsp then
            if not tag then
                tag = ROLE.pill(ROLE.gui, role, 0)
                tag.AnchorPoint = Vector2.new(0.5, 1)
                ROLE.tags[player] = tag
            end
            tag.BackgroundColor3 = ROLE.colors[role.key]
            local screen, visible = cam:WorldToViewportPoint(head.Position + Vector3.new(0, 1.6, 0))
            local near = (head.Position - cam.CFrame.Position).Magnitude <= 500
            tag.Visible = visible and screen.Z > 0 and near
            if tag.Visible then tag.Position = UDim2.fromOffset(screen.X, screen.Y) end
        elseif tag then
            tag.Visible = false
        end
    end
end))

unloadManeClient = function()
    K.unloaded = true
    pcall(K.headVisualRestore)
    pcall(function() game:GetService("RunService"):UnbindFromRenderStep("ManeHeadSet") end)
    pcall(function() game:GetService("RunService"):UnbindFromRenderStep("ManeHeadRestore") end)
    if K.btnHidden then pcall(K.btnHideSet, false) end
    if World.targets == K.targetsHook then World.targets = K.targetsOrig end
    if K.esStop then K.esStop(nil) end
    if K.triStop then K.triStop(nil) end
    K.aimOn = false
    K.smallHit = false
    K.srvOn = false
    if K.freecamOn then pcall(K.freecamSet, false) end
    if K.freelookOn then pcall(K.freelookSet, false) end
    pcall(function() game:GetService("RunService"):UnbindFromRenderStep("ManeFreelookRestore") end)
    pcall(function() game:GetService("RunService"):UnbindFromRenderStep("ManeFreelookCamera") end)
    pcall(K.fogApply, false)
    pcall(K.rainApply, false)
    pcall(K.potatoApply, false)
    if K.flyOn then pcall(K.flySet, false) end
    K.boostOn = false
    if K.flyGui then K.flyGui:Destroy() end
    if K.boostGui then K.boostGui:Destroy() end
    K.armorOn = false
    pcall(K.armorApply)
    K.wskinOn = false
    pcall(K.wskinApply)
    K.skinOn = false
    pcall(K.skinApply)
    if K.armorGui then K.armorGui:Destroy() end
    if K.esGui then K.esGui:Destroy() end
    if K.triGui then K.triGui:Destroy() end
    K.headDead = true
    K.head = nil
    if Net.state == K.netStateHook then Net.state = K.netStateOrig end
    if K.autosaveSave then pcall(K.autosaveSave) end
    for _, conn in ipairs(connections) do pcall(function() conn:Disconnect() end) end
    connections = {}
    for _, list in ipairs({Controller.beforeTick, Controller.onTick}) do
        for i = #list, 1, -1 do
            if list[i] == onPreTick or list[i] == onPostTick or list[i] == onShieldTick or list[i] == onElytraChainTick or list[i] == onXbowTick or list[i] == onTotemTick or list[i] == AUTO.pearl or list[i] == AUTO.gapple or list[i] == AUTO.web or list[i] == AUTO.catch or list[i] == K.breachTick or list[i] == K.breachArm or list[i] == K.potionAimTick or list[i] == K.hitboxAssist or list[i] == K.triggerTick or list[i] == K.mwcTick or list[i] == K.esTick or list[i] == K.walkTick or list[i] == K.aimTick or list[i] == K.governTick or list[i] == K.flyTick or list[i] == K.boostTick or list[i] == K.triTick or list[i] == K.kfxTick or list[i] == AUTO.escape or list[i] == AURA.tick then table.remove(list, i) end
        end
    end
    stopElytraChain()
    if xbowJob then finishXbow(xbowJob) end
    lastCartSlot = nil
    if AUTO.ga.phase ~= 0 then Input.setVirtual("use", false) end
    for i = #Hands.onChanged, 1, -1 do
        if Hands.onChanged[i] == MINI.refresh then table.remove(Hands.onChanged, i) end
    end
    if MINI.gui then MINI.gui:Destroy() end
    ROLE.alive = false
    if ROLE.gui then ROLE.gui:Destroy() end
    onPostTick()
    _G.ManeAutoPotion = false
    espEnabled = false
    for player in pairs(activeESP) do removeESP(player) end
    for _, kb in ipairs(keybindData) do
        if kb.gui then kb.gui:Destroy() end
    end
    if lungeGui then lungeGui:Destroy() end
    if potionFloatGui then potionFloatGui:Destroy() end
    if espGui then espGui:Destroy() end
    if elyGui then elyGui:Destroy() end
    if xbowGui then xbowGui:Destroy() end
    if K.miniGui then K.miniGui:Destroy() end
    if K.webGui then K.webGui:Destroy() end
    if K.catchGui then K.catchGui:Destroy() end
    if K.maceSound then K.maceSound:Destroy() end
    if K.music then K.music:Destroy() end
    if K.vizClear then K.vizClear() end
    if K.instaGui then K.instaGui:Destroy() end
    if K.akRestore then pcall(K.akRestore) end
    pcall(function() Window:Destroy() end)
    env.ManeClientUnload = nil
end
env.ManeClientUnload = unloadManeClient

-- Impact frames | when a mace hit takes 10 or more health off the target, the star flashes on screen for 0.2s
K.IMPACT_FOLDER = "Maneclient_images"
K.IMPACT_FILE = "Maneclient_images/impact_star.png"
K.IMPACT_B64 = "iVBORw0KGgoAAAANSUhEUgAAAQAAAAEACAMAAABrrFhUAAAAhFBMVEX///8AAAD39/e/v79kZGRAQEDk5OQbGxs4ODi4uLgICAiXl5dqamr29vabm5vHx8cSEhJHR0eRkZHo6OiNjY1vb28lJSVnZ2fh4eEXFxfb29t2dnYRERHu7u42NjYhISErKytbW1tKSkqCgoLOzs6urq6lpaVQUFAvLy/U1NR9fX1XV1eSsRWdAAAJhUlEQVR4nO2d63qiMBCGGwE5qChHkYOACmp7//e3OYGguOo+28Yyef/s1lqd+QiTZDIJHx8SiUjMvWgLBGOXoi0QTK2KtkAw9Vq0BYLZawvRJoiltDzRJohFTaELsAIuwFcaiTZBKJ6OatE2CGW6QrZoG4QCXgBvA/wWOFgI9mzIRciZiDZCJEQA0GNhKYAUAO1Ax4BPhLaZaCNEYiCElqKNEIkUQAogBZACHEQbIZBsiwUwRVshkAT7j06As4JrIkAOOCs4JwKEU9FmiEMKAF2AgAhQwA2CtBdEKdx+cJoSAdBMtB3C8FZUALgrA1IA6ALELAa4ou0Qxoz6Dzgt6jMBNCmAaENEIQWQAkgBYAvgMgHgVggkTIAT1NXBicYEsKCuDEgBpABSANgCfDhcAKirg1HIBABbLGpy/xHUfUNKI8BctCWCAC/AshEgEG2JIOpGgC+gs6F1I0AItEJACiAFgC2A1wwEkVWJtkUI0aoRAOjq4HQDXADwLaAdB+GRkGhbhOBfBNBE2yIE8AKUxPUN7Qv1WLQxAljQjGBJI4GliLZGAOAFONACodKmQQDiDmqWD+ICQMwJsQqpZGmRf3YA98+qVIA6owNigJsm+LKQzQRI4S0OTfWuAADXRpS0J0Ai2p4fh5fH2NkK6GA4YLkgZWLQ/4DbNsI2iyA9Y/uGkAVt28g5bQRg3SG4sSDPhlwEgJYTKa8F2MAaCnkFd9trpEBvlxr/1upFxeKpoEmbGHq3JeKJ8p3zk/Litcm1AJUV4uPgngCgRsNtRrwrAKAzppsCQZoIaQUAVC3X+kyGP4d2gQhOsdi8cZmeILNtfsihlM0rq54ARvvTp2jLfog2AlwLACQKVFZfgO3lRxAdQdZxmF5yp/MzhEnxJQLikTAZbXYWSVEx/inRvuMu2pFXZt1XjLH3BIrVddchL/UEGHt2VNHRAwHGnRoy+/6zW8BGVwqMt3J4v7r2lby6TK9e3Y10Yhx/oWtodVicX79cvF126D8wqW/85KeHnDc3r1vB6JYJKu3WfV4i650GfpXvx3TCWFY5Az4itGGdfjn4y9AfiwTLfTjoYXt8zOzOr1eq+evrJuJqr12H/ssdwEujFsbddxRBff61Y8NDvT5urHu+YY7NO+u/vAmlxnqv/C4R4nhpf263t8F9uAHgGDEUIXtvPZ1U24zP7z1EmkwWiqkkapnrd1t9h02ns48eKUBVyHVHVWvFjCaTt1Iixlfcde3yZJws629Nvku67mV/Mr948g+RZYXGVvNnrhnFwuLDAnNWlGWlquoxz/NnrnjHhdTwb5Jf0/qoP6se/5g81w1VLf0ltiTDFn2721EcRwfXnc0CQ9M0/bGJNyaHoa4FibkctvW89OdlnoePgsfQJ2OLjONsRttFHP+vO2TCr7SiJCWWOnz5WqPUohRYMM2vzSiKH12nKIoOdX0kDrE/Tl9rFwgbSWJFWVZNy3i1aXhRNI1nLuaIzXZeuR56rhM2x2BOsZdEPcX8t5E9+2PFTOhnBSr7cD1/RRHSVrU99sZfYr/uJNywRhNvhq8xoyAuPPpgenVS+vGasZvZlDqaUr4pseexT5+a7OtqlX29llNbHllsEf2+1szHMoknTdM4fzr4Og9NSK7Ri6IId58JZkavzpuUd8YmMaZKKEaIrXyoBu6FsdeaSrri/eM3c9ZVVdXvvnah1NjKZ4YVlC1uBJmZBEFSPnNjkW4+J8ppKgkR/izyGGJ8XUzpl2eVT6z5ZPfDCj03GNGw14HdyT0tcffG+HKcnfZcoElXhFRX52tCUJmMbwkCeJzJ2Kvs27bs65/smE47x3H2NvPRrR70lJMlYT/HbcMgkfe572gJNYMS0M4ER2ASu15xNsPvZz2RO/P5h21f7A9X2O4QexAEJnHmn5vpgjSzGrcP/4ibxvbxFw9gbTBl4OPLd37gOX5LPZ8Xq83mxSEHRycXOsHX2D1n+Pb4V68HwXOQSYa1xPNcLKuWhy+P2fDdqeNxvD2ogle55bZ4fjrRfmgY5gW2aL0/YONibOTPpFFwy8jOuDve43ZxN6Nxh9XRvjZSWT89HeLkO0eb2/ZMyYSFYcaCtouDr87VIryX/bph2ysKOzzVCxH0MDzO1UCh1/rtMmbTaFrZ7s55Kl516kGUJ6KsFTpaUtvn7xpn/kdwizhU87nxKEK0bSAaWDLo+V6Ua/cQv1ca5DHZod5rf5u5GE0L9u+/B62269r8xQny2Azu95y8CUzvNoC8rA9vd5+/TGYe79ziW9am78xGLM0dzSppnAxKwJ88f7toSjiOq14oToZCIl0djoa6zpG5Tzjsbt1kq8O3rSMc5akqE/+mR2D1ATcCfD2YMPxaquu8E90lolzpkn7+sv7+BaKrScNQkVQ6xvKQlqs1sAEBxu0/VkB/IMAow1+Xbqn0QJmcKtq+78ftuEufO/7ZbRLjjX8Xjhd/rf5+AbQZa//Xo1sYebVfAMiWkbIvwKUFbH7xtPcVOoP/vgCj7wEaLmEPT3kW7fDwBCECUi5RIOmOhIFEAEIbBbo7RyHtnm7Ple/uHX63/fPfSVYMCDDySUCf5PYWgHWQzoGHwdOi7RJGvVfohoz3fZ0zRMaXBPwrfPvk5RSZENQd0D5h5iIAgHlwj3hzJQC0B5CzM2UvAsB73BYP/tWiaLoDYPBMYHOeoCPanh+Hn53SnCjpi7bnx/HyngCQTlHisNQgP1YXRjKwz7wbA0IgybAubK/cnI2IoB2nSAB/tjhbFecCQBsHEtiJamoNcxz40QyGv1ywArBugJVGQ5sLMzqrpPAO1iaAf8xOp1IAzlGKXTzoD1uTT5tLgQtwOVgwBZYSb2hPFiwAzgUJ0B+62iTE4QoQtLcAyJFwuzoEb1WooVsmAZJWAIj5IIIUALoATZUEiPOkB+G7J4CcqX5L86AJmBnBDymAFAC8AB98L2kKNQg228YNcOUxDXxlAMROqUH4yoAmBRBtiCikAFIAKQAVAGw3yM8UL8G2gGkKeGGM4K2kAFIA0AKAjwELOh/egE0H8NVBqCuDBFohALFSvEEKAF0AWiKhAy2PINDz5Xa/6yFC/xdygArYnDCBCAB4GCAFkAKAF2ALXQAHcHkExYecEiW4kFcGCUQA8C0AtAA+dAFshI6gY0CcsgPWweJtAOeECdMVcAGiFOTRAReyENY5ireoKeBVAQJ4AUopAHABZkfRFgimhrpnsAG8ADbEQ7S6LAGeoyeRSCQSiUQikbwDfwDrQpOuPquotAAAAABJRU5ErkJggg=="
K.impactOn = false
K.impactWatch = nil
K.impactBusy = false

function K.ensureImpactImage()
    if not (makefolder and isfolder and isfile and writefile) then return nil end
    pcall(function()
        if not isfolder(K.IMPACT_FOLDER) then makefolder(K.IMPACT_FOLDER) end
    end)
    if not isfile(K.IMPACT_FILE) then
        pcall(function() writefile(K.IMPACT_FILE, K.b64decode(K.IMPACT_B64)) end)
    end
    return isfile(K.IMPACT_FILE) and K.IMPACT_FILE or nil
end

function K.noteMaceHit(target)
    if not K.impactOn or not target or not target.model then return end
    local hp = target.model:GetAttribute("Health")
    if type(hp) ~= "number" then return end
    K.impactWatch = {model = target.model, hp = hp, at = os.clock()}
end

function K.showImpact()
    if K.impactBusy then return end
    K.impactBusy = true
    task.spawn(function()
        pcall(function()
            local path = K.ensureImpactImage()
            local gui = Instance.new("ScreenGui")
            gui.Name = "ManeImpact"
            gui.IgnoreGuiInset = true
            gui.ResetOnSpawn = false
            gui.DisplayOrder = 999
            gui.Parent = LP:WaitForChild("PlayerGui")
            local flash = Instance.new("Frame")
            flash.Size = UDim2.fromScale(1, 1)
            flash.BackgroundColor3 = Color3.new(0, 0, 0)
            flash.BackgroundTransparency = 0.45
            flash.BorderSizePixel = 0
            flash.Parent = gui
            local star = Instance.new("ImageLabel")
            star.AnchorPoint = Vector2.new(0.5, 0.5)
            star.Position = UDim2.fromScale(0.5, 0.5)
            star.SizeConstraint = Enum.SizeConstraint.RelativeYY
            star.Size = UDim2.fromScale(0.45, 0.45)
            star.BackgroundTransparency = 1
            star.ImageColor3 = Color3.new(1, 1, 1)
            if path and getcustomasset then star.Image = getcustomasset(path) end
            star.Parent = gui
            local info = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
            local TweenService = game:GetService("TweenService")
            TweenService:Create(star, info, {Size = UDim2.fromScale(1.1, 1.1), Rotation = 25, ImageTransparency = 1}):Play()
            TweenService:Create(flash, info, {BackgroundTransparency = 1}):Play()
            task.wait(0.22)
            gui:Destroy()
        end)
        K.impactBusy = false
    end)
end

track(RunService.Heartbeat:Connect(function()
    local watch = K.impactWatch
    if not watch then return end
    if os.clock() - watch.at > 0.8 then
        K.impactWatch = nil
        return
    end
    local now = watch.model.Parent and watch.model:GetAttribute("Health") or nil
    if type(now) == "number" then
        if watch.hp - now >= 10 then
            K.impactWatch = nil
            K.showImpact()
        end
    elseif not watch.model.Parent and watch.hp >= 10 then
        K.impactWatch = nil
        K.showImpact()
    end
end))

VisualTab:Toggle({
    Title = "Impact Frames",
    Desc = "A mace hit that takes 10 or more health flashes a star on screen for 0.2s.",
    Default = false,
    Callback = function(val)
        K.impactOn = val
        if val then task.spawn(K.ensureImpactImage) else K.impactWatch = nil end
    end,
})

-- Texture packs | the same two on/off switches the game's own Texture Packs card flips: Settings.options[key] plus Settings.save().
-- They only change what you see and hear.
do
    local okSettings, gameSettings = pcall(resolveModule, Client, "Core.Settings")
    if okSettings and type(gameSettings) == "table" and type(gameSettings.options) == "table"
        and type(gameSettings.save) == "function" then
        local function packToggle(title, desc, key)
            VisualTab:Toggle({
                Title = title,
                Desc = desc,
                Default = gameSettings.options[key] == true,
                Callback = function(val)
                    if gameSettings.options[key] ~= val then
                        gameSettings.options[key] = val
                        pcall(gameSettings.save)
                    end
                end,
            })
        end
        packToggle("Owner's Pack", "Dark hotbar, inventory and buttons, purple hearts, selection and particles, and the pack's item images. Only you see it.", "indozePack")
        packToggle("Enhanced Hit Sounds", "Replaces the sound you hear when a player gets hurt. Only you hear it.", "hitSoundPack")
    else
        warn("[maneclient] texture packs: the game's Settings module was not found")
    end
end

-- Hitbox boxes | white is the real hitbox, red is the enlarged one while the Hitbox Expander is on
K.vizOn = false
K.vizBoxes = {}

function K.vizClear()
    for id, entry in pairs(K.vizBoxes) do
        entry.real:Destroy()
        entry.big:Destroy()
        K.vizBoxes[id] = nil
    end
end

function K.vizMake(color, transparency)
    local box = Instance.new("BoxHandleAdornment")
    box.Adornee = workspace.Terrain
    box.AlwaysOnTop = true
    box.ZIndex = 1
    box.Color3 = color
    box.Transparency = transparency
    box.Parent = workspace.Terrain
    return box
end

track(RunService.Heartbeat:Connect(function()
    if not K.vizOn then
        if next(K.vizBoxes) then K.vizClear() end
        return
    end
    local seen = {}
    local grow = K.hitboxOn and math.min(K.hitboxSize, 1.25) or 0
    local ok = pcall(function()
        for _, t in ipairs(World.targets()) do
            seen[t.id] = true
            local entry = K.vizBoxes[t.id]
            if not entry then
                entry = {real = K.vizMake(Color3.new(1, 1, 1), 0.65), big = K.vizMake(Color3.fromRGB(255, 60, 60), 0.8)}
                K.vizBoxes[t.id] = entry
            end
            local w, h = t.width, t.height
            local center = (t.feet + Vector3.new(0, h / 2, 0)) * Config.BLOCK
            entry.real.CFrame = CFrame.new(center)
            entry.real.Size = Vector3.new(w, h, w) * Config.BLOCK
            entry.big.Visible = grow > 0
            entry.big.CFrame = CFrame.new(center)
            entry.big.Size = Vector3.new(w + 2 * grow, h + 2 * grow, w + 2 * grow) * Config.BLOCK
        end
    end)
    for id, entry in pairs(K.vizBoxes) do
        if not seen[id] or not ok then
            entry.real:Destroy()
            entry.big:Destroy()
            K.vizBoxes[id] = nil
        end
    end
end))

VisualTab:Toggle({
    Title = "Show Hitboxes",
    Desc = "Draws a box around every enemy. White is the real hitbox, red is the enlarged one while the Hitbox Expander is on.",
    Default = false,
    Callback = function(val)
        K.vizOn = val
    end,
})

-- Music | drop mp3 or ogg files into the manemusic folder of your executor workspace, pick one, play it, loop it
K.MUSIC_FOLDER = "manemusic"
K.music = nil
K.musicLoop = false
K.musicVolume = 0.5
K.musicChoice = nil

if makefolder and isfolder then
    pcall(function()
        if not isfolder(K.MUSIC_FOLDER) then makefolder(K.MUSIC_FOLDER) end
    end)
end

function K.musicFiles()
    local names = {}
    if listfiles and isfolder and isfolder(K.MUSIC_FOLDER) then
        local ok, paths = pcall(listfiles, K.MUSIC_FOLDER)
        if ok then
            for _, path in ipairs(paths) do
                local name = tostring(path):match("([^/\\]+)$")
                local lower = name and name:lower()
                if lower and (lower:match("%.mp3$") or lower:match("%.ogg$") or lower:match("%.mp4$")
                    or lower:match("%.wav$") or lower:match("%.m4a$")) then
                    table.insert(names, name)
                end
            end
        end
    end
    table.sort(names)
    if #names == 0 then names = {"(no files in manemusic)"} end
    return names
end

function K.stopMusic()
    if K.music then
        K.music:Destroy()
        K.music = nil
    end
end

function K.playMusic()
    local name = K.musicChoice
    if not name or name:sub(1, 1) == "(" then
        notify("Music", "Put an mp3 or ogg file in the manemusic folder, then press Refresh")
        return
    end
    if not (getcustomasset and isfile) then
        notify("Music", "This executor cannot load custom files")
        return
    end
    local path = K.MUSIC_FOLDER .. "/" .. name
    if not isfile(path) then
        notify("Music", "File not found: " .. name)
        return
    end
    K.stopMusic()
    task.spawn(function()
        local snd = Instance.new("Sound")
        snd.Name = "ManeMusic"
        snd.SoundId = getcustomasset(path)
        snd.Volume = K.musicVolume
        snd.Looped = K.musicLoop
        snd.Parent = game:GetService("SoundService")
        K.music = snd
        snd:Play()
        -- a custom file can report IsLoaded late or never, TimeLength rises above 0 once it has decoded
        local waited = 0
        while K.music == snd and not (snd.IsLoaded or snd.TimeLength > 0 or snd.IsPlaying) and waited < 6 do
            task.wait(0.1)
            waited = waited + 0.1
        end
        if K.music ~= snd then return end
        if not (snd.IsLoaded or snd.TimeLength > 0 or snd.IsPlaying) then
            local ext = name:lower():match("%.(%w+)$") or "file"
            notify("Music", "Roblox could not decode " .. name .. " (." .. ext .. "). Check that the file is a real mp3 or ogg and not empty or renamed")
            K.stopMusic()
        end
    end)
end

MusicTab:Paragraph({
    Title = "manemusic",
    Desc = "Put mp3 or ogg files in the manemusic folder of your executor workspace. Roblox cannot play mp4, so convert it to mp3 first.",
})

K.musicDropdown = MusicTab:Dropdown({
    Title = "Track",
    Desc = "Files found in the manemusic folder.",
    Values = K.musicFiles(),
    Value = K.musicFiles()[1],
    Callback = function(name)
        if type(name) == "string" then K.musicChoice = name end
    end,
})
K.musicChoice = K.musicFiles()[1]

MusicTab:Button({
    Title = "Play",
    Callback = function() K.playMusic() end,
})

MusicTab:Button({
    Title = "Stop",
    Callback = function() K.stopMusic() end,
})

MusicTab:Toggle({
    Title = "Loop",
    Desc = "Plays the song again when it ends.",
    Default = false,
    Callback = function(val)
        K.musicLoop = val
        if K.music then K.music.Looped = val end
    end,
})

MusicTab:Slider({
    Title = "Volume",
    Step = 1,
    Value = {Min = 0, Max = 100, Default = 50},
    Callback = function(val)
        K.musicVolume = val / 100
        if K.music then K.music.Volume = K.musicVolume end
    end,
})

MusicTab:Button({
    Title = "Refresh List",
    Callback = function()
        pcall(function() K.musicDropdown:Refresh(K.musicFiles()) end)
    end,
})


-- Autosave | always on, no toggle: every switch, slider, dropdown and input by tab and title, the potion picks and
-- the position of every floating button go to ManeClient/autosave.json and come back on the next launch
function K.autosaveCollect()
    local data = {ui = {}, pos = {}, potions = {}, lunge = K.lunge_speed}
    for key, entry in pairs(K.ui) do
        local v = entry.value
        if v ~= nil and type(v) ~= "table" and type(v) ~= "function" then data.ui[key] = v end
    end
    for name, reg in pairs(K.floatReg) do
        local pos = reg.btn.Position
        data.pos[name] = {pos.X.Scale, pos.X.Offset, pos.Y.Scale, pos.Y.Offset, reg.scale or 1, reg.rot or 0}
    end
    if potionEnabled then
        for potionType, on in pairs(potionEnabled) do data.potions[potionType] = on == true end
    end
    data.kb = {}
    for _, kb in ipairs(keybindData) do
        if kb.scale or kb.rot then data.kb[kb.name] = {kb.scale or 1, kb.rot or 0} end
    end
    return data
end

function K.autosaveSignature(data)
    local parts = {}
    for key, v in pairs(data.ui) do table.insert(parts, key .. "=" .. tostring(v)) end
    for name, p in pairs(data.pos) do table.insert(parts, name .. "@" .. table.concat(p, ",")) end
    for name, on in pairs(data.potions) do table.insert(parts, name .. ":" .. tostring(on)) end
    for name, kp in pairs(data.kb or {}) do table.insert(parts, "kb:" .. name .. "@" .. table.concat(kp, ",")) end
    table.insert(parts, "lunge=" .. tostring(data.lunge))
    table.sort(parts)
    return table.concat(parts, "|")
end

function K.autosaveSave()
    local data = K.autosaveCollect()
    local sig = K.autosaveSignature(data)
    if sig == K.autosaveLastSig then return end
    saveToFile("autosave", data)
    K.autosaveLastSig = sig
    K.autosaveDirty = false
end

function K.autosaveLoad()
    local data = loadFromFile("autosave")
    if type(data) ~= "table" then return end
    for key, value in pairs(data.ui or {}) do
        local entry = K.ui[key]
        if entry and entry.el then
            entry.value = value
            pcall(function()
                if entry.kind == "Dropdown" then entry.el:Select(value) else entry.el:Set(value) end
            end)
            if entry.cb then pcall(entry.cb, value) end
        end
    end
    for name, p in pairs(data.pos or {}) do
        local reg = K.floatReg[name]
        if reg and type(p) == "table" and #p >= 4 then
            reg.btn.Position = UDim2.new(p[1], p[2], p[3], p[4])
            if p[5] then reg.scale = p[5] end
            if p[6] then reg.rot = p[6] end
            pcall(K.applyButtonStyle, reg)
        end
    end
    if type(data.kb) == "table" then
        for _, kb in ipairs(keybindData) do
            local saved = data.kb[kb.name]
            if saved then
                kb.scale = saved[1]
                kb.rot = saved[2]
                pcall(K.applyButtonStyle, kb)
            end
        end
    end
    if potionEnabled and type(data.potions) == "table" then
        for potionType in pairs(potionEnabled) do potionEnabled[potionType] = data.potions[potionType] == true end
        if potionHost then
            for _, tr in ipairs(potionHost.triggers) do pcall(tr.refresh) end
        end
    end
    if type(data.lunge) == "number" then K.lunge_speed = data.lunge end
    K.autosaveLastSig = K.autosaveSignature(K.autosaveCollect())
    K.autosaveDirty = false
end

pcall(K.autosaveLoad)

do
    local acc = 0
    track(RunService.Heartbeat:Connect(function(dt)
        acc = acc + dt
        if acc >= 3 then
            acc = 0
            pcall(K.autosaveSave)
        end
    end))
end
