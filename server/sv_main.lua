-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- MAIN LIFECYCLE (SERVER)
-- ===========================================================================
-- Owns four things:
--   1. the connect gate (ban vault + required identifiers)
--   2. the handshake that creates a session and hands the client its key
--   3. wiring every detector's protected events at startup
--   4. teardown on disconnect, so no module leaks state across players
-- ===========================================================================

AC_Main = AC_Main or {}
AC_Main.startedAt = os.time()
AC_Main.wired = false

-----------------------------------------------------------------------------
-- STARTUP WIRING
-----------------------------------------------------------------------------
-- Detector modules expose an init() that registers their protected events on
-- randomised wire names. It runs once, after every file has loaded, and always
-- before any player can finish connecting.

local function wireDetectors()
    if AC_Main.wired then
        return
    end

    local modules = {
        { name = 'weapons', init = AC_Weapons and AC_Weapons.init },
        { name = 'physics', init = AC_Physics and AC_Physics.init },
        { name = 'watchdog', init = AC_Watchdog and AC_Watchdog.init },
        { name = 'admin', init = AC_Admin and AC_Admin.init },
        { name = 'main', init = AC_Main.InitProtected },
    }

    for _, module in ipairs(modules) do
        if type(module.init) == 'function' then
            local ok, err = pcall(module.init)
            if not ok then
                AC_Log('error', 'failed to wire ' .. module.name .. ': ' .. tostring(err))
            end
        else
            AC_Log('error', 'module not loaded: ' .. module.name)
        end
    end

    AC_Main.wired = true
end

-----------------------------------------------------------------------------
-- PROTECTED EVENTS OWNED BY THIS FILE
-----------------------------------------------------------------------------

AC_Main.InitProtected = function()
    -- The handshake must be registered before anything else, because it is the
    -- only way a client can obtain a session.
    AC_Main.InitHandshake()

    -- Client finished loading and is ready for physics sampling.
    AC_Transport.Register('client_ready', function(src)
        local session = AC_Transport.GetSession(src)
        if session then
            session.established = true
        end
        AC_Watchdog.Start(src)
    end)

    -- Client declares it spawned (used to reconcile the ledger and to arm the
    -- calibration window at the right moment).
    AC_Transport.Register('client_spawned', function(src)
        AC_EnsureBaseline(src)
        if AC_Admin and AC_Admin.NoteSpawn then
            AC_Admin.NoteSpawn(src)
        end
    end)

    -- Client-side integrity tripwires. These are supplementary: the server
    -- authority lies in the weapon, entity and physics layers. They are scored
    -- rather than banned because a hooked native can be a legitimate overlay.
    AC_Transport.Register('integrity_report', function(src, body)
        if type(body) ~= 'table' then
            return
        end

        local reason = tostring(body.reason or 'unknown')
        local severity = tostring(body.severity or 'moderate')
        local points = AC_Config.scores.weights[severity] or AC_Config.scores.weights.moderate

        -- Cryptographic failure is the only integrity reason that bans outright.
        if reason == 'signature_mismatch' then
            points = AC_Config.scores.weights.crypto
        end

        AC_AddScore(src, points, 'integrity.' .. reason, tostring(body.detail or ''))
    end)

    -- Client-side physics anomalies the client can see but the server cannot
    -- (infinite ammo inside a magazine, invisible attachments).
    AC_Transport.Register('client_anomaly', function(src, body)
        if type(body) ~= 'table' then
            return
        end
        local points = AC_Config.scores.weights.moderate
        if body.kind == 'infinite_ammo' then
            points = AC_Config.physics.ammoIncreasePoints
        elseif body.kind == 'texture_dict' then
            points = AC_Config.scores.weights.severe
        end
        AC_AddScore(src, points, 'client.' .. tostring(body.kind or 'anomaly'), tostring(body.detail or ''))
    end)
end

-----------------------------------------------------------------------------
-- HANDSHAKE
-----------------------------------------------------------------------------
-- The client asks for a session on spawn. Creating the session here (rather
-- than on playerJoining) avoids the temporary-id to real-id transition, and
-- means a player who reconnects always gets a fresh key.

local lastBootstrap = {}

-- Registered from AC_Main.InitProtected, which runs after every server file
-- has loaded. sv_main.lua is earlier in alphabetical order than
-- sv_transport.lua, so touching AC_Transport at file load time would index nil.
AC_Main.InitHandshake = function()
    if AC_Main.handshakeWired then
        return
    end
    AC_Main.handshakeWired = true

    local requestEvent = AC_Transport.HANDSHAKE.request

    RegisterNetEvent(requestEvent)
    AddEventHandler(requestEvent, function()
        local src = source
        if type(src) ~= 'number' or src <= 0 then
            return
        end
        if not GetPlayerName(src) then
            return
        end

        -- One handshake per three seconds per source.
        local now = GetGameTimer()
        if lastBootstrap[src] and now - lastBootstrap[src] < 3000 then
            return
        end
        lastBootstrap[src] = now

        if not AC_Main.wired then
            wireDetectors()
        end

        AC_Transport.StartSession(src)

        AC_EnsureBaseline(src)
        AC_WeaponLedger.For(src)

        if AC_Config.debug then
            AC_Log('debug', string.format('session created for %s [%s]',
                tostring(GetPlayerName(src)), tostring(src)))
        end
    end)
end

-----------------------------------------------------------------------------
-- CONNECT GATE
-----------------------------------------------------------------------------

AddEventHandler('playerConnecting', function(name, setKickReason, deferrals)
    if not AC_Config.enabled then
        deferrals.done()
        return
    end

    deferrals.defer()

    local src = source
    local handled = pcall(AC_BanVault.CheckConnection, src, name, setKickReason, deferrals)

    if not handled then
        -- A failure in the gate must never lock the server. Let the player in
        -- and shout about it in the console.
        AC_Log('error', 'connect check threw; admitting player ' .. tostring(name))
        if AC_Evidence then
            AC_Evidence.ErrorLog('connect check threw for ' .. tostring(name))
        end
        deferrals.done()
    end
end)

-----------------------------------------------------------------------------
-- PLAYER LIFECYCLE
-----------------------------------------------------------------------------

AddEventHandler('playerJoining', function()
    local src = source
    -- Clear any stale state left by a previous occupant of this id.
    AC_Transport.EndSession(src)
    AC_ClearBaseline(src)
    AC_WeaponLedger.Clear(src)
    if AC_Watchdog and AC_Watchdog.Stop then
        AC_Watchdog.Stop(src)
    end
end)

AddEventHandler('playerDropped', function(reason)
    local src = source

    -- Persist the behavioural fingerprint before the baseline is destroyed: it
    -- is what lets a future connection be compared at connect time.
    if AC_BanVault and AC_BanVault.SaveFingerprint then
        pcall(AC_BanVault.SaveFingerprint, src)
    end
    if AC_BanVault and AC_BanVault.CloseSession then
        pcall(AC_BanVault.CloseSession, src)
    end

    if AC_Watchdog and AC_Watchdog.Stop then
        AC_Watchdog.Stop(src)
    end

    AC_Transport.EndSession(src)
    AC_ClearBaseline(src)
    AC_WeaponLedger.Clear(src)
    lastBootstrap[src] = nil

    if AC_Config.debug then
        AC_Log('debug', string.format('cleaned up %s (%s)', tostring(src), tostring(reason)))
    end
end)

-- Open the session row once the player actually exists on the server.
AddEventHandler('playerJoining', function()
    local src = source
    if AC_BanVault and AC_BanVault.OpenSession then
        pcall(AC_BanVault.OpenSession, src, GetPlayerName(src) or 'unknown')
    end
end)

-----------------------------------------------------------------------------
-- EXPORTS
-----------------------------------------------------------------------------

-- exports['101hub-fivem-ac']:GetPlayerScore(source)
exports('GetPlayerScore', function(src)
    return AC_GetScore(tonumber(src) or 0)
end)

-- exports['101hub-fivem-ac']:AddScore(source, points, category, detail)
exports('AddScore', function(src, points, category, detail)
    return AC_AddScore(tonumber(src) or 0, tonumber(points) or 0,
        tostring(category or 'external'), tostring(detail or 'export'))
end)

-- exports['101hub-fivem-ac']:GetSessionInfo(source)
exports('GetSessionInfo', function(src)
    local session = AC_Transport.GetSession(tonumber(src) or 0)
    if not session then
        return nil
    end
    return {
        createdAt = session.createdAt,
        sequence = session.seq,
        nonce = session.nonce,
        established = session.established,
        score = AC_GetScore(tonumber(src) or 0),
        bypassed = AC_IsBypassed(tonumber(src) or 0),
    }
end)

-----------------------------------------------------------------------------
-- BOOT
-----------------------------------------------------------------------------
-- Wait one tick so every file in server/*.lua has been executed before any
-- protected event is registered.

CreateThread(function()
    Wait(0)
    wireDetectors()

    if AC_Config.enabled then
        AC_Log('success', '101 Hub Anti-Cheat online')
    else
        AC_Log('warning', '101 Hub Anti-Cheat loaded but AC_Config.enabled is false: detection is idle')
    end
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then
        return
    end
    for src in pairs(AC_Baseline) do
        pcall(AC_BanVault.SaveFingerprint, src)
    end
    AC_Log('warning', '101 Hub Anti-Cheat stopped')
end)
