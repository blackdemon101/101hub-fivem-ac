-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- ENTITY & WORLD SANDBOX (SERVER)
-- ===========================================================================
-- entityCreating fires on the server BEFORE the entity replicates to clients
-- and is cancellable. That makes it the only place where a cage, a map prop or
-- a blacklisted vehicle can be stopped instead of merely logged.
--
-- ATTRIBUTION
--   entityCreating has no `source` argument, so the owner is resolved with
--   NetworkGetEntityOwner(). With OneSync enabled this returns the player in
--   control of the entity. When the owner is unknown the entity is left alone:
--   deleting server-owned map props is how an anti-cheat breaks a server.
-- ===========================================================================

AC_Entity = AC_Entity or {}

local registry = {}      -- [entity] = { owner, model, type, coords, createdAt }
local rateWindow = {}    -- [src] = { start, count10s, count60s, window10, window60 }

-----------------------------------------------------------------------------
-- HELPERS
-----------------------------------------------------------------------------

local function entityOwner(entity)
    local ok, owner = pcall(NetworkGetEntityOwner, entity)
    if not ok or type(owner) ~= 'number' or owner <= 0 then
        return nil
    end
    if not GetPlayerName(owner) then
        return nil
    end
    return owner
end

local function entityCoords(entity)
    local ok, coords = pcall(GetEntityCoords, entity)
    if ok and coords then
        return { x = coords.x, y = coords.y, z = coords.z }
    end
    return nil
end

local function modelName(hash)
    return AC_Config.hashes.vehicles[hash]
        or AC_Config.hashes.objects[hash]
        or AC_Config.hashes.peds[hash]
        or ('hash:' .. tostring(hash))
end

local function bumpRate(src)
    local now = GetGameTimer()
    local window = rateWindow[src]
    if not window then
        window = { start = now, count = 0, start60 = now, count60 = 0 }
        rateWindow[src] = window
    end

    if now - window.start > 10000 then
        window.start = now
        window.count = 0
    end
    if now - window.start60 > 60000 then
        window.start60 = now
        window.count60 = 0
    end

    window.count = window.count + 1
    window.count60 = window.count60 + 1
    return window
end

AddEventHandler('playerDropped', function()
    rateWindow[source] = nil
end)

-----------------------------------------------------------------------------
-- CREATION GATE
-----------------------------------------------------------------------------

AddEventHandler('entityCreating', function(entity)
    if not AC_Config.enabled then
        return
    end
    if not entity or entity == 0 then
        return
    end

    local model = GetEntityModel(entity)
    if not model then
        return
    end

    local owner = entityOwner(entity)
    if not owner and AC_Config.entity.requireKnownOwner then
        -- Server-side or other-resource spawns are none of our business.
        return
    end
    if owner and AC_IsBypassed(owner) then
        return
    end

    local entityType = GetEntityType(entity)

    -- 1. BLACKLISTED OBJECT ------------------------------------------------
    if entityType == 3 and AC_Config.hashes.objects[model] then
        if CancelEvent then
            CancelEvent()
        end
        if owner then
            AC_AddScore(owner, AC_Config.scores.weights.severe, 'entity.object_blacklist',
                modelName(model))
        end
        return
    end

    -- 2. BLACKLISTED PED ---------------------------------------------------
    if entityType == 1 and AC_Config.hashes.peds[model] then
        if CancelEvent then
            CancelEvent()
        end
        if owner then
            AC_AddScore(owner, AC_Config.scores.weights.moderate, 'entity.ped_blacklist',
                modelName(model))
        end
        return
    end

    -- 3. BLACKLISTED VEHICLE ----------------------------------------------
    -- Cancelling a vehicle after the game already acknowledged the spawn
    -- desyncs garages, so the vehicle is allowed to exist and then deleted by
    -- the sweep below. The score is what matters for repeat offenders.
    if entityType == 2 and AC_Config.hashes.vehicles[model] then
        if owner then
            AC_AddScore(owner, AC_Config.scores.weights.severe, 'entity.vehicle_blacklist',
                modelName(model))
        end
    end

    -- 4. RATE LIMITS -------------------------------------------------------
    if owner then
        local window = bumpRate(owner)

        if window.count60 > AC_Config.entity.maxEntitiesPer60s then
            if CancelEvent then
                CancelEvent()
            end
            AC_AddScore(owner, AC_Config.entity.pointsPerEntityFlood, 'entity.flood60',
                string.format('%d entities in 60s', window.count60))
            window.count60 = 0
            window.start60 = GetGameTimer()
            return
        end

        if window.count > AC_Config.entity.maxEntitiesPer10s then
            if CancelEvent then
                CancelEvent()
            end
            AC_AddScore(owner, AC_Config.entity.pointsPerEntityFlood, 'entity.flood10',
                string.format('%d entities in 10s', window.count))
            window.count = 0
            window.start = GetGameTimer()
            return
        end
    end

    -- Track it for the attachment sweep.
    if owner then
        registry[entity] = {
            owner = owner,
            model = model,
            type = entityType,
            createdAt = GetGameTimer(),
        }
    end
end)

-----------------------------------------------------------------------------
-- ATTACHMENT / CAGE SWEEP
-----------------------------------------------------------------------------
-- Two precise signals, both of which a legitimate emote cannot produce:
--   * an object the player created is attached to ANOTHER player's ped
--   * an object sits inside another player's collision capsule at close range
-- Self-attached props (emotes, props, jobs) are never touched.

local function playerPeds()
    local peds = {}
    for _, playerSrc in ipairs(GetPlayers()) do
        local src = tonumber(playerSrc)
        local ped = GetPlayerPed(src)
        if ped and ped ~= 0 then
            peds[src] = {
                ped = ped,
                coords = entityCoords(ped),
            }
        end
    end
    return peds
end

local function sweepAttachments()
    if next(registry) == nil then
        return
    end

    local peds = playerPeds()

    for entity, record in pairs(registry) do
        if not DoesEntityExist(entity) then
            registry[entity] = nil
        elseif GetPlayerName(record.owner) == nil then
            registry[entity] = nil
        else
            local coords = entityCoords(entity)

            -- Attached to another player's ped?
            local attachedTo = nil
            local ok, value = pcall(GetEntityAttachedTo, entity)
            if ok then
                attachedTo = value
            end

            if attachedTo and attachedTo ~= 0 then
                for src, info in pairs(peds) do
                    if info.ped == attachedTo and src ~= record.owner then
                        AC_AddScore(record.owner, AC_Config.scores.weights.severe, 'entity.attach_other_player',
                            modelName(record.model) .. ' attached to ' .. tostring(GetPlayerName(src)))
                        DeleteEntity(entity)
                        registry[entity] = nil
                        break
                    end
                end
            elseif coords then
                -- Sitting inside another player's capsule.
                local radius = AC_Config.entity.cageScanRadius
                for src, info in pairs(peds) do
                    if src ~= record.owner and info.coords then
                        local dx = coords.x - info.coords.x
                        local dy = coords.y - info.coords.y
                        local dz = coords.z - info.coords.z
                        if (dx * dx + dy * dy + dz * dz) < (radius * radius)
                            and (record.type == 3 or record.type == 2) then
                            AC_AddScore(record.owner, AC_Config.entity.pointsPerCage, 'entity.object_on_player',
                                modelName(record.model))
                            DeleteEntity(entity)
                            registry[entity] = nil
                            break
                        end
                    end
                end
            end

            if registry[entity] and GetGameTimer() - record.createdAt > 120000 then
                registry[entity] = nil
            end
        end
    end
end

CreateThread(function()
    while true do
        Wait(AC_Config.entity.attachScanIntervalMs or 5000)
        if AC_Config.enabled then
            local ok, err = pcall(sweepAttachments)
            if not ok then
                AC_Log('error', 'attachment sweep failed: ' .. tostring(err))
            end
        end
    end
end)

-----------------------------------------------------------------------------
-- BLACKLISTED VEHICLE REMOVAL
-----------------------------------------------------------------------------
-- Vehicle occupancy cannot be read server-side, so this sweep works from the
-- creation registry that entityCreating fills with a known owner. That is the
-- authoritative record of who spawned what, and it means a server-owned map
-- vehicle is never touched.

CreateThread(function()
    while true do
        Wait(3000)
        if AC_Config.enabled and AC_Config.entity.deleteBlacklistedVehicles then
            for entity, record in pairs(registry) do
                if record.type == 2 and AC_Config.hashes.vehicles[record.model] then
                    if DoesEntityExist(entity) then
                        if not AC_IsBypassed(record.owner) then
                            AC_AddScore(record.owner, AC_Config.scores.weights.severe,
                                'entity.blacklisted_vehicle', modelName(record.model))
                        end
                        DeleteEntity(entity)
                    end
                    registry[entity] = nil
                end
            end
        end
    end
end)

--- Diagnostics for the dashboard status panel.
--- @return table
function AC_Entity.Stats()
    local tracked = 0
    for _ in pairs(registry) do
        tracked = tracked + 1
    end
    return {
        tracked = tracked,
        objectBlacklist = (function()
            local count = 0
            for _ in pairs(AC_Config.hashes.objects) do
                count = count + 1
            end
            return count
        end)(),
        vehicleBlacklist = (function()
            local count = 0
            for _ in pairs(AC_Config.hashes.vehicles) do
                count = count + 1
            end
            return count
        end)(),
    }
end
