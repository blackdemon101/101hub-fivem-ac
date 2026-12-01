-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- WORLD EVENT GUARDS (SERVER)
-- ===========================================================================
-- FiveM gives the server several game-event hooks that fire before the effect
-- is applied and can be cancelled with CancelEvent(). This file guards all of
-- them. Every hook is defensive about the payload shape: field names differ
-- between artifacts builds, and a missing field must never throw inside a game
-- event handler (which would spam the console and disable the hook).
--
-- Rate limits are per player and per event class. The first N events in the
-- window are free; only the ones beyond the budget are scored, so a legitimate
-- firefight or a scripted car explosion never reaches the threshold.
-- ===========================================================================

AC_WorldEvents = AC_WorldEvents or {}

local counters = {}   -- [src][bucket] = { start, count }

local function burst(src, bucket, windowMs, allowed)
    local now = GetGameTimer()
    local player = counters[src]
    if not player then
        player = {}
        counters[src] = player
    end

    local entry = player[bucket]
    if not entry or now - entry.start > windowMs then
        entry = { start = now, count = 0 }
        player[bucket] = entry
    end

    entry.count = entry.count + 1
    if entry.count > allowed then
        return entry.count - allowed
    end
    return 0
end

local function positionOf(src)
    local positions = AC_Positions
    if not positions then
        return nil
    end
    return positions[src]
end

local function distanceTo(src, x, y, z)
    local position = positionOf(src)
    if not position or not position.x then
        return nil
    end
    local dx = position.x - x
    local dy = position.y - y
    local dz = position.z - z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

AddEventHandler('playerDropped', function()
    counters[source] = nil
end)

-----------------------------------------------------------------------------
-- EXPLOSIONS
-----------------------------------------------------------------------------

AddEventHandler('explosionEvent', function(sender, event)
    if not AC_Config.enabled or type(event) ~= 'table' then
        return
    end
    if type(sender) ~= 'number' or sender <= 0 then
        return
    end
    if AC_IsBypassed(sender) then
        return
    end

    local explosionType = tonumber(event.explosionType)
    local x = tonumber(event.posX) or 0
    local y = tonumber(event.posY) or 0
    local z = tonumber(event.posZ) or 0

    -- 1. Blacklisted explosion type: always cancelled.
    if explosionType and AC_Config.blacklists.explosions[explosionType] then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.scores.weights.severe, 'world.explosion_type',
            (AC_Config.blacklists.explosions[explosionType] or tostring(explosionType)))
        return
    end

    -- 2. Remote explosion: the event did not come from where the player is.
    local distance = distanceTo(sender, x, y, z)
    if distance and distance > AC_Config.worldEvents.maxExplosionDistance then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.worldEvents.remoteExplosionPoints, 'world.remote_explosion',
            string.format('%.0fm from the sender', distance))
        return
    end

    -- 3. Rate limit.
    local excess = burst(sender, 'explosion', 10000, AC_Config.worldEvents.explosionsPer10s)
    if excess > 0 then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.worldEvents.pointsPerExtraExplosion * math.min(excess, 3),
            'world.explosion_flood', string.format('%d extra explosions in 10s', excess))
        return
    end

    -- 4. Invisible or inaudible explosions are the classic "silent nuke".
    if event.isInvisible == true or event.isAudible == false then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.scores.weights.severe, 'world.explosion_modifier',
            event.isInvisible and 'invisible' or 'inaudible')
        return
    end

    -- Legitimate explosion: mark the grace window so the physics layer does not
    -- read the resulting launch as a teleport.
    local baseline = AC_EnsureBaseline(sender)
    baseline.explosionGraceUntil = GetGameTimer() + AC_Config.behavioral.explosionGraceMs
end)

-----------------------------------------------------------------------------
-- PARTICLE EFFECTS
-----------------------------------------------------------------------------

AddEventHandler('ptFxEvent', function(sender, event)
    if not AC_Config.enabled or type(event) ~= 'table' then
        return
    end
    if type(sender) ~= 'number' or sender <= 0 or AC_IsBypassed(sender) then
        return
    end

    local effectHash = tonumber(event.effectHash) or tonumber(event.namedEffectHash)
    local assetHash = tonumber(event.assetHash) or tonumber(event.namedAssetHash)

    if effectHash and AC_Config.particleHashes[effectHash] then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.scores.weights.severe, 'world.particle_blacklist',
            AC_Config.particleHashes[effectHash])
        return
    end

    if assetHash and AC_Config.particleHashes[assetHash] then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.scores.weights.severe, 'world.particle_asset',
            AC_Config.particleHashes[assetHash])
        return
    end

    local excess = burst(sender, 'ptfx', 5000, AC_Config.worldEvents.ptFxPer5s)
    if excess > 0 then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.worldEvents.ptFxFloodPoints, 'world.particle_flood',
            string.format('%d particles in 5s', AC_Config.worldEvents.ptFxPer5s + excess))
    end
end)

-----------------------------------------------------------------------------
-- FIRES
-----------------------------------------------------------------------------

AddEventHandler('fireEvent', function(sender, event)
    if not AC_Config.enabled or type(event) ~= 'table' then
        return
    end
    if type(sender) ~= 'number' or sender <= 0 or AC_IsBypassed(sender) then
        return
    end

    local excess = burst(sender, 'fire', 10000, AC_Config.worldEvents.firesPer10s)
    if excess > 0 then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.worldEvents.fireFloodPoints, 'world.fire_flood',
            string.format('%d extra fires in 10s', excess))
    end
end)

-----------------------------------------------------------------------------
-- CLEAR PED TASKS (griefing / force ragdoll)
-----------------------------------------------------------------------------

AddEventHandler('clearPedTasksEvent', function(sender, event)
    if not AC_Config.enabled or type(event) ~= 'table' then
        return
    end
    if type(sender) ~= 'number' or sender <= 0 or AC_IsBypassed(sender) then
        return
    end

    local targetPed = tonumber(event.pedId) or tonumber(event.entityId)
    local myPed = GetPlayerPed(sender)

    if targetPed and myPed and targetPed ~= 0 and targetPed ~= myPed then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.worldEvents.clearTasksPoints, 'world.clear_tasks',
            'cleared tasks on another ped')
    end
end)

-----------------------------------------------------------------------------
-- VEHICLE CONTROL REQUESTS
-----------------------------------------------------------------------------

AddEventHandler('requestControlEvent', function(sender, event)
    if not AC_Config.enabled or type(event) ~= 'table' then
        return
    end
    if type(sender) ~= 'number' or sender <= 0 or AC_IsBypassed(sender) then
        return
    end

    local entity = tonumber(event.entityId) or tonumber(event.entity)
    if not entity or entity == 0 then
        return
    end

    local ok, entityType = pcall(GetEntityType, entity)
    if not ok or entityType ~= 2 then
        return
    end

    -- Requesting control of a vehicle somebody else is sitting in is always a
    -- griefing attempt (vehicle theft scripts do not need network control).
    local occupiedByOther = false
    for _, playerSrc in ipairs(GetPlayers()) do
        local src = tonumber(playerSrc)
        if src ~= sender then
            local ped = GetPlayerPed(src)
            if ped then
                local okPed, inVehicle = pcall(GetVehiclePedIsIn, ped, false)
                if okPed and inVehicle == entity then
                    occupiedByOther = true
                    break
                end
            end
        end
    end

    if occupiedByOther then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.worldEvents.requestControlPoints, 'world.control_request',
            'requested control of an occupied vehicle')
    end
end)

-----------------------------------------------------------------------------
-- CLIENT-TO-CLIENT WEAPON EVENTS
-----------------------------------------------------------------------------
-- Never legitimate: the server owns the weapon ledger, so any give/remove
-- weapon event coming from a client is cancelled unconditionally.

AddEventHandler('giveWeaponEvent', function(sender, event)
    if not AC_Config.enabled or type(sender) ~= 'number' or sender <= 0 then
        return
    end
    if AC_IsBypassed(sender) then
        return
    end

    if CancelEvent then
        CancelEvent()
    end

    local weapon = type(event) == 'table' and (tonumber(event.weaponType) or tonumber(event.weapon)) or nil
    AC_AddScore(sender, AC_Config.worldEvents.giveWeaponPoints, 'world.give_weapon',
        weapon and AC_Weapons.Name(weapon) or 'client weapon grant')
end)

AddEventHandler('removeWeaponEvent', function(sender, event)
    if not AC_Config.enabled or type(sender) ~= 'number' or sender <= 0 then
        return
    end
    if AC_IsBypassed(sender) then
        return
    end

    if CancelEvent then
        CancelEvent()
    end

    local weapon = type(event) == 'table' and (tonumber(event.weaponType) or tonumber(event.weapon)) or nil
    AC_AddScore(sender, AC_Config.worldEvents.giveWeaponPoints, 'world.remove_weapon',
        weapon and AC_Weapons.Name(weapon) or 'client weapon removal')
end)

-----------------------------------------------------------------------------
-- DIAGNOSTICS
-----------------------------------------------------------------------------

--- Summarises whether each guard is receiving traffic. Used by the dashboard
--- status panel; a guard that never fires is a configuration problem, not a
--- security problem, so this is informational only.
--- @return table
function AC_WorldEvents.Stats()
    local players = 0
    for _ in pairs(counters) do
        players = players + 1
    end
    return {
        trackedPlayers = players,
        explosionBudget = AC_Config.worldEvents.explosionsPer10s,
        ptfxBudget = AC_Config.worldEvents.ptFxPer5s,
        fireBudget = AC_Config.worldEvents.firesPer10s,
    }
end
