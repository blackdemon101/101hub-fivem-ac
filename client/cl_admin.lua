-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- ADMIN DASHBOARD BRIDGE (CLIENT)
-- ===========================================================================
-- This file only forwards. It never decides whether the local player is an
-- admin: it asks the server for data, and the server answers only if
-- IsPlayerAceAllowed(source, '101hub.admin') is true. Any action the dashboard
-- triggers is sent through the signed transport and re-authorised server-side.
-- ===========================================================================

CL = CL or {}

local isOpen = false
local spectating = false
local frozen = false
local latestData = nil

-----------------------------------------------------------------------------
-- NUI FOCUS
-----------------------------------------------------------------------------

local function setOpen(open)
    isOpen = open
    SetNuiFocus(open, open)
    SendNUIMessage({ action = 'visibility', data = { open = open } })
end

local function requestData()
    CL.Send('admin_open')
end

local function requestBans(search)
    CL.Send('admin_bans', { search = search or '' })
end

-----------------------------------------------------------------------------
-- KEYBIND + COMMAND
-----------------------------------------------------------------------------
-- RegisterKeyMapping is used instead of a raw control index, so the bind is
-- user-editable in the FiveM settings and works on every keyboard layout.

RegisterCommand('+101hub', function()
    if isOpen then
        setOpen(false)
        return
    end
    if not CL.IsReady() then
        return
    end
    requestData()
    -- The server answers with adminData only for authorised players; the panel
    -- is opened on arrival instead of here.
end, false)

RegisterCommand('-101hub', function() end, false)

RegisterKeyMapping('+101hub', '101 Hub - Open anti-cheat dashboard', 'keyboard', 'F9')

RegisterCommand('101hub', function(_, args)
    if args[1] == 'close' then
        setOpen(false)
        return
    end
    if not CL.IsReady() then
        return
    end
    requestData()
end, false)

TriggerEvent('chat:addSuggestion', '/101hub', 'Open the 101 Hub anti-cheat dashboard (requires 101hub.admin)')

-----------------------------------------------------------------------------
-- SERVER -> CLIENT EVENTS
-----------------------------------------------------------------------------

-- cl_transport loads after this file (client/*.lua is alphabetical), so the
-- transport API is used one tick later, when every client file has executed.
CreateThread(function()
    Wait(0)
    CL.On('admin_data', function(payload)
        latestData = payload
        SendNUIMessage({ action = 'data', data = payload })
        if not isOpen then
            setOpen(true)
        end
    end)
end)

RegisterNetEvent('101hub:ac:adminData')
AddEventHandler('101hub:ac:adminData', function(payload)
    latestData = payload
    SendNUIMessage({ action = 'data', data = payload })
    if not isOpen then
        setOpen(true)
    end
end)

RegisterNetEvent('101hub:ac:adminBans')
AddEventHandler('101hub:ac:adminBans', function(rows)
    SendNUIMessage({ action = 'bans', data = rows or {} })
end)

RegisterNetEvent('101hub:ac:adminScreenshot')
AddEventHandler('101hub:ac:adminScreenshot', function(payload)
    SendNUIMessage({ action = 'screenshot', data = payload or {} })
end)

RegisterNetEvent('101hub:ac:adminToast')
AddEventHandler('101hub:ac:adminToast', function(payload)
    SendNUIMessage({ action = 'toast', data = payload or {} })
end)

RegisterNetEvent('101hub:ac:banCard')
AddEventHandler('101hub:ac:banCard', function(card)
    setOpen(false)
    SendNUIMessage({ action = 'banCard', data = card or {} })
end)

-----------------------------------------------------------------------------
-- ADMIN CONVENIENCE CONTROLS
-----------------------------------------------------------------------------
-- These act on the local player only, so a tampered client can only harm
-- itself. Freezing and spectating a *target* are covered below.

RegisterNetEvent('101hub:ac:freeze')
AddEventHandler('101hub:ac:freeze', function(state)
    frozen = state == true
    local ped = PlayerPedId()
    FreezeEntityPosition(ped, frozen)
    if frozen then
        SendNUIMessage({ action = 'toast', data = { kind = 'info', message = 'You have been frozen by an administrator.' } })
    end
end)

local function stopSpectate()
    if not spectating then
        return
    end
    local ped = PlayerPedId()
    NetworkSetInSpectatorMode(false, ped)
    spectating = false
    SendNUIMessage({ action = 'toast', data = { kind = 'info', message = 'Spectate ended.' } })
end

RegisterNetEvent('101hub:ac:spectate')
AddEventHandler('101hub:ac:spectate', function(payload)
    if type(payload) ~= 'table' or not payload.netId then
        return
    end

    if spectating then
        stopSpectate()
        return
    end

    local ok, entity = pcall(NetworkGetEntityFromNetworkId, payload.netId)
    if not ok or not entity or entity == 0 then
        SendNUIMessage({ action = 'toast', data = { kind = 'error', message = 'Target is not available for spectating.' } })
        return
    end

    NetworkSetInSpectatorMode(true, entity)
    spectating = true
    SendNUIMessage({ action = 'toast', data = { kind = 'info', message = 'Spectating. Press the action again to stop.' } })
end)

-----------------------------------------------------------------------------
-- NUI CALLBACKS
-----------------------------------------------------------------------------

RegisterNUICallback('close', function(_, cb)
    setOpen(false)
    cb({ ok = true })
end)

RegisterNUICallback('refresh', function(_, cb)
    requestData()
    cb({ ok = true })
end)

RegisterNUICallback('requestBans', function(data, cb)
    requestBans(data and data.search)
    cb({ ok = true })
end)

RegisterNUICallback('action', function(data, cb)
    if type(data) ~= 'table' then
        cb({ ok = false })
        return
    end

    CL.Send('admin_action', {
        action = data.action,
        target = tonumber(data.target),
        duration = tonumber(data.duration),
        reason = data.reason,
        banId = data.banId,
    })

    cb({ ok = true })
end)

RegisterNUICallback('closeSpectate', function(_, cb)
    stopSpectate()
    cb({ ok = true })
end)

RegisterNUICallback('localState', function(_, cb)
    cb({
        open = isOpen,
        spectating = spectating,
        frozen = frozen,
        ready = CL.IsReady(),
        counters = CL.CounterSnapshot and CL.CounterSnapshot() or {},
        physics = CL.PhysicsStatus and CL.PhysicsStatus() or {},
        findings = CL.Integrity and CL.Integrity.Findings and CL.Integrity.Findings() or {},
        data = latestData ~= nil,
    })
end)

-----------------------------------------------------------------------------
-- CLEANUP
-----------------------------------------------------------------------------

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then
        return
    end
    if spectating then
        NetworkSetInSpectatorMode(false, PlayerPedId())
    end
    if frozen then
        FreezeEntityPosition(PlayerPedId(), false)
    end
end)

AddEventHandler('playerSpawned', function()
    if spectating then
        stopSpectate()
    end
    if frozen then
        frozen = false
        FreezeEntityPosition(PlayerPedId(), false)
    end
end)
