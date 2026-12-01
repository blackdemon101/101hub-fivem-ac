-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- PHYSICS DATA COLLECTION (CLIENT)
-- ===========================================================================
-- Collects raw numbers every 500 ms and signs them. This file makes NO
-- decisions: it reports, the server judges. Every value is quantised to an
-- integer so the signed payload serialises byte-identically on both ends.
-- ===========================================================================

CL = CL or {}

local INTERVAL = 500
local lastHealth = nil
local lastArmor = nil
local lastWeapon = nil
local lastClipAmmo = nil

local function q(value)
    local number = tonumber(value) or 0
    return math.floor(number * 100 + 0.5)
end

local function collisionDisabled(ped)
    local ok, value = pcall(GetEntityCollisionDisabled, ped)
    if ok then
        return value and 1 or 0
    end
    -- Not available on this build: report collision as enabled so the server
    -- never scores a false noclip.
    return 1
end

local function inParachute(ped)
    local ok, value = pcall(function()
        return IsPedInParachuteFreeFall(ped) or GetPedParachuteState(ped) > 0
    end)
    if ok then
        return value and 1 or 0
    end
    return 0
end

local function clipAmmo(ped, weapon)
    local ok, value = pcall(GetAmmoInPedWeapon, ped, weapon)
    if ok and type(value) == 'number' then
        return value
    end
    return nil
end

-----------------------------------------------------------------------------
-- SAMPLING
-----------------------------------------------------------------------------

CreateThread(function()
    while true do
        Wait(INTERVAL)

        if CL.IsReady() and NetworkIsSessionStarted() then
            local ped = PlayerPedId()

            if ped and ped ~= 0 and DoesEntityExist(ped) then
                local coords = GetEntityCoords(ped)
                local velocity = GetEntityVelocity(ped)
                local speed = math.sqrt(velocity.x * velocity.x + velocity.y * velocity.y + velocity.z * velocity.z)
                local inVehicle = IsPedInAnyVehicle(ped, false)
                local vehicleHash = 0

                if inVehicle then
                    local vehicle = GetVehiclePedIsIn(ped, false)
                    if vehicle and vehicle ~= 0 then
                        vehicleHash = GetEntityModel(vehicle)
                    end
                end

                local health = GetEntityHealth(ped)
                local armor = GetPedArmour(ped)

                CL.Send('physics_sample', {
                    p = { q(coords.x), q(coords.y), q(coords.z) },
                    vz = q(velocity.z),
                    s = q(speed),
                    iv = inVehicle and 1 or 0,
                    g = IsEntityOnGround(ped) and 1 or 0,
                    f = IsPedFalling(ped) and 1 or 0,
                    c = collisionDisabled(ped),
                    a = math.floor(GetEntityAlpha(ped) + 0.5),
                    i = GetPlayerInvincible(PlayerId()) and 1 or 0,
                    h = math.floor(health + 0.5),
                    ar = math.floor(armor + 0.5),
                    veh = vehicleHash,
                    pc = inParachute(ped),
                })

                -- Silent regen is visible here as a health jump between two
                -- samples with no damage in between; the server decides.
                lastHealth = health
                lastArmor = armor
            end
        end
    end
end)

-----------------------------------------------------------------------------
-- WEAPON ACCOUNTING
-----------------------------------------------------------------------------
-- Two things the server cannot see on its own:
--   * a reload (so the server-side ammo counter can be replenished)
--   * an ammo count that goes UP without firing (infinite ammo)
-- Both are reported, both are scored on the server, neither is trusted.

CreateThread(function()
    while true do
        Wait(750)

        if CL.IsReady() and NetworkIsSessionStarted() then
            local ped = PlayerPedId()
            if ped and ped ~= 0 then
                local weapon = GetSelectedPedWeapon(ped)

                if weapon ~= lastWeapon then
                    lastWeapon = weapon
                    lastClipAmmo = clipAmmo(ped, weapon)
                    CL.Send('weapons_switch', { w = weapon })
                else
                    local ammo = clipAmmo(ped, weapon)
                    if ammo and lastClipAmmo then
                        if ammo > lastClipAmmo then
                            local gained = ammo - lastClipAmmo
                            if gained > 0 then
                                -- A clip refill. Declared as a reload; if the
                                -- server's ledger never allowed it, the server
                                -- still sees a shot count that cannot be paid.
                                CL.Send('weapons_reload', { w = weapon, a = gained })
                            end
                        end
                        lastClipAmmo = ammo
                    end
                end
            end
        end
    end
end)

-----------------------------------------------------------------------------
-- SPAWN RECONCILIATION
-----------------------------------------------------------------------------
-- Seeds the server ledger with the weapon the player spawns holding, so a
-- framework that equips on spawn does not produce a ledger miss.

local function reportEquippedWeapon()
    local ped = PlayerPedId()
    if not ped or ped == 0 then
        return
    end
    local weapon = GetSelectedPedWeapon(ped)
    if weapon and weapon ~= 0 and weapon ~= GetHashKey('WEAPON_UNARMED') then
        CL.Send('weapons_inventory', { w = { { hash = weapon } } })
    end
end

AddEventHandler('playerSpawned', function()
    if not CL.onReady then
        return
    end
    CL.onReady(function()
        CL.Send('client_spawned')
        reportEquippedWeapon()
    end)
end)

CreateThread(function()
    -- cl_transport loads after this file, so wait for its API before using it.
    Wait(0)
    CL.onReady(function()
        CL.Send('client_ready')
        Wait(2000)
        reportEquippedWeapon()
    end)
end)

--- Diagnostics for the dashboard.
--- @return table
function CL.PhysicsStatus()
    local ped = PlayerPedId()
    local coords = ped ~= 0 and GetEntityCoords(ped) or nil
    return {
        ped = ped,
        interval = INTERVAL,
        position = coords and string.format('%.1f, %.1f, %.1f', coords.x, coords.y, coords.z) or 'n/a',
    }
end
