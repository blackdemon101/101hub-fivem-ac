-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- PHYSICS & MOVEMENT VALIDATOR (SERVER)
-- ===========================================================================
-- The client collects a sample every 500 ms and signs it. The client is never
-- the arbiter: it only reports raw numbers, and every decision below is made
-- against a server-side baseline, server-side clocks and server-side history.
--
-- A player who patches the client to report fake "clean" numbers still has to
-- move on the server's OneSync grid, and the weapon ledger / entity sandbox
-- work from server events that do not pass through the client at all.
--
-- FALSE POSITIVE CONTROLS
--   * bypass tokens and ACE bypass (garages, hospital, admin teleport)
--   * explosion grace: a blast launch is not a teleport
--   * damage grace: knockback is not a teleport
--   * sample gap tolerance: alt-tab / loading screen breaks the chain, and a
--     broken chain is re-established instead of punished
--   * a hard minimum jump distance, so spawn points and interiors never trip it
-- ===========================================================================

AC_Positions = AC_Positions or {}
AC_Physics = AC_Physics or {}
AC_Physics.stats = { samples = 0 }

local lastSample = {}   -- [src] = { pos, tick, vehicle, onGround }

local function quantised(value)
    -- Client quantises to 1/100 of a metre so the signed payload is integers
    -- only, which keeps the transport serialisation byte-identical on both
    -- ends. Undo it here.
    return (tonumber(value) or 0) / 100
end

local function snapshot(src, body)
    local pos = body.p
    if type(pos) ~= 'table' then
        return nil
    end
    return {
        x = quantised(pos[1]),
        y = quantised(pos[2]),
        z = quantised(pos[3]),
        tick = GetGameTimer(),
        vehicle = tonumber(body.veh) or 0,
    }
end

-----------------------------------------------------------------------------
-- SAMPLE HANDLER
-----------------------------------------------------------------------------

local function validate(src, body)
    local baseline = AC_EnsureBaseline(src)
    local now = GetGameTimer()

    local sample = snapshot(src, body)
    if not sample then
        return
    end

    AC_Physics.stats.samples = AC_Physics.stats.samples + 1

    -- Publish the verified position for the weapon range check.
    AC_Positions[src] = sample

    local speed = quantised(body.s)
    local inVehicle = body.iv == 1 or body.iv == true
    local onGround = body.g == 1 or body.g == true
    local falling = body.f == 1 or body.f == true
    local collision = body.c ~= 0 and body.c ~= false
    local alpha = tonumber(body.a) or 255
    local invincible = body.i == 1 or body.i == true
    local health = tonumber(body.h) or 200
    local armor = tonumber(body.ar) or 0
    local vehicleHash = tonumber(body.veh) or 0
    local isParachute = body.pc == 1 or body.pc == true

    -- Record the sample into the behavioural baseline first: the baseline must
    -- include this frame, otherwise a cheating frame shifts its own threshold.
    AC_RecordVelocity(src, speed, inVehicle, vehicleHash ~= 0 and vehicleHash or nil)

    local previous = lastSample[src]
    lastSample[src] = {
        pos = sample,
        tick = now,
        speed = speed,
        health = health,
        armor = armor,
        vehicle = vehicleHash,
    }

    local bypassed = AC_IsBypassed(src)
    local inGrace = now < (baseline.explosionGraceUntil or 0)
        or now < (baseline.damageGraceUntil or 0)
        or now < (baseline.sampleGapUntil or 0)

    -- 1. TELEPORT ---------------------------------------------------------
    if previous and previous.pos and not bypassed and not inGrace then
        local dx = sample.x - previous.pos.x
        local dy = sample.y - previous.pos.y
        local dz = sample.z - previous.pos.z
        local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
        local elapsed = math.max(now - previous.tick, 1)
        local impliedSpeed = (distance / elapsed) * 1000

        local ceiling
        if isParachute then
            ceiling = AC_Config.behavioral.parachuteMaxSpeed
        elseif inVehicle then
            local perVehicle = vehicleHash ~= 0 and baseline.vehicleMaxSpeeds[vehicleHash] or 0
            if perVehicle and perVehicle > 0 then
                ceiling = math.max(perVehicle * 1.20, AC_Config.behavioral.hardMaxSpeedOnFoot)
            else
                ceiling = AC_Config.behavioral.hardMaxSpeedVehicle
            end
        else
            ceiling = AC_Threshold(baseline.avgVelocity, baseline.stdVelocity, AC_Config.behavioral.hardMaxSpeedOnFoot)
        end

        if distance >= AC_Config.physics.minTeleportDistance
            and impliedSpeed > ceiling * AC_Config.physics.teleportMultiplier then
            local severity = AC_Classify(impliedSpeed, ceiling)
            local points = AC_Config.scores.weights[severity] or AC_Config.scores.weights.moderate
            AC_AddScore(src, points, 'physics.teleport', string.format(
                '%.1fm in %dms (%.0f m/s, ceiling %.0f)', distance, elapsed, impliedSpeed, ceiling))
        end
    end

    if bypassed then
        return
    end

    -- 2. NOCLIP -----------------------------------------------------------
    if not collision then
        -- Collision off is used by noclip, but also by cutscenes and a few
        -- interiors. Score it, throttle it, never ban on it alone.
        if not baseline.lastCollisionReport or now - baseline.lastCollisionReport > 15000 then
            baseline.lastCollisionReport = now
            AC_AddScore(src, AC_Config.scores.weights.impossible, 'physics.collision_disabled', 'entity collision is off')
        end
    end

    -- 3. HOVER / FLOAT ----------------------------------------------------
    local isHovering = (not onGround) and (not falling) and (not inVehicle)
        and (speed > 2.0) and (not isParachute) and math.abs(quantised(body.vz)) < 0.5
    if isHovering and not inGrace then
        if not baseline.lastHoverReport or now - baseline.lastHoverReport > 15000 then
            baseline.lastHoverReport = now
            AC_AddScore(src, AC_Config.scores.weights.severe, 'physics.hover', string.format('speed %.1f m/s with no ground contact', speed))
        end
    end

    -- 4. GODMODE ----------------------------------------------------------
    if invincible then
        if not baseline.lastGodReport or now - baseline.lastGodReport > 20000 then
            baseline.lastGodReport = now
            AC_AddScore(src, AC_Config.scores.weights.impossible, 'physics.invincible', 'player invincibility flag set')
        end
    end

    -- 5. SILENT HEAL ------------------------------------------------------
    if previous and health > previous.health + AC_Config.physics.godmodeHealthJump then
        -- A framework heal is a bypass; a real heal takes time.
        AC_AddScore(src, AC_Config.scores.weights.moderate, 'physics.health_jump',
            string.format('%d -> %d hp', previous.health, health))
    end
    if previous and armor > previous.armor + 20 then
        AC_AddScore(src, AC_Config.scores.weights.minor, 'physics.armor_jump',
            string.format('%d -> %d armour', previous.armor, armor))
    end

    -- 6. INVISIBILITY -----------------------------------------------------
    if alpha < AC_Config.physics.invisibleAlpha then
        if not baseline.lastAlphaReport or now - baseline.lastAlphaReport > 20000 then
            baseline.lastAlphaReport = now
            AC_AddScore(src, AC_Config.scores.weights.severe, 'physics.invisible',
                string.format('alpha %d', alpha))
        end
    end
end

-----------------------------------------------------------------------------
-- SAMPLE GAP HANDLING
-----------------------------------------------------------------------------
-- A player who alt-tabs stops sending samples. When samples resume the
-- position delta is enormous. That is not a teleport, so the chain restarts
-- instead of scoring.

CreateThread(function()
    while true do
        Wait(1000)
        if AC_Config.enabled then
            local now = GetGameTimer()
            for src, last in pairs(lastSample) do
                if GetPlayerName(src) == nil then
                    lastSample[src] = nil
                    AC_Positions[src] = nil
                else
                    local gap = now - last.tick
                    if gap > (AC_Config.physics.sampleGapToleranceMs + AC_Config.physics.intervalMs * 2) then
                        local baseline = AC_Baseline[src]
                        if baseline then
                            -- Silence the next comparison window entirely.
                            baseline.sampleGapUntil = now + 3000
                        end
                        -- Drop the stale reference position so the next sample
                        -- becomes the new anchor.
                        lastSample[src] = nil
                    end
                end
            end
        end
    end
end)

AddEventHandler('playerDropped', function()
    local src = source
    lastSample[src] = nil
    AC_Positions[src] = nil
end)

-----------------------------------------------------------------------------
-- DAMAGE GRACE
-----------------------------------------------------------------------------
-- Knockback from a bullet is not a teleport.

AddEventHandler('weaponDamageEvent', function()
    local src = source
    if type(src) == 'number' and src > 0 then
        local baseline = AC_Baseline[src]
        if baseline then
            baseline.damageGraceUntil = GetGameTimer() + AC_Config.physics.damageGraceMs
        end
    end
end)

-----------------------------------------------------------------------------
-- PROTECTED EVENT
-----------------------------------------------------------------------------

AC_Physics.init = function()
    AC_Transport.Register('physics_sample', function(src, body)
        if type(body) ~= 'table' then
            return
        end
        validate(src, body)
    end)

    AC_Transport.Register('physics_heal', function(src)
        -- Frameworks that heal without a bypass still need to not trip the
        -- silent-heal detector. This is a signed declaration of intent.
        local baseline = AC_Baseline[src]
        if baseline then
            local last = lastSample[src]
            if last then
                last.health = 200
                last.armor = 100
            end
        end
    end)
end

--- Diagnostics.
--- @return table
function AC_Physics.Stats()
    local tracked = 0
    for _ in pairs(AC_Positions) do
        tracked = tracked + 1
    end
    return { tracked = tracked, samples = AC_Physics.stats.samples }
end

--- Last verified position of a player, if any.
--- @param src integer
--- @return table|nil
function AC_Physics.Position(src)
    return AC_Positions[src]
end
