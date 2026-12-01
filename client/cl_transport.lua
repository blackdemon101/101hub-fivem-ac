-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- CRYPTOGRAPHIC EVENT TRANSPORT (CLIENT)
-- ===========================================================================
-- Mirrors server/sv_transport.lua exactly:
--   payload = { n = nonce, q = challengeSeq, b = body, s = hexDigest }
--   sig     = HMAC-SHA256(key, logical .. '|' .. n .. '|' .. q .. '|' .. Serialize(body))
--
-- The session key is held in a FILE-LOCAL upvalue. It is never a global, never
-- in _G, never in a table reachable from an executor that only walks _G. The
-- only exported surface is CL.Send / CL.On, which are closures.
--
-- The key arrives in two halves, half a second apart, so a dumper that logs a
-- single packet holds half a key. See AUDIT.md for an honest account of what
-- this can and cannot stop.
-- ===========================================================================

CL = CL or {}

-- Handshake event names. These two are fixed (the client cannot receive a
-- randomised name before the handshake) and are not secrets: the payload is.
local HANDSHAKE_REQUEST = '101hub:ac:hello'
local HANDSHAKE_RESPONSE = '101hub:ac:sync'

local session = nil        -- { key, events, seq }
local keyPart1 = nil
local nonce = 0
local lastServerNonce = 0
local handlers = {}
local readyHandlers = {}

CL.ready = false
CL.Hints = { textures = {}, signatures = {} }

-----------------------------------------------------------------------------
-- SERIALISATION (must match the server byte for byte)
-----------------------------------------------------------------------------

local function serialize(value, depth)
    depth = depth or 0
    local valueType = type(value)

    if valueType == 'nil' then
        return 'n'
    elseif valueType == 'boolean' then
        return value and 'b1' or 'b0'
    elseif valueType == 'number' then
        if value == math.floor(value) and math.abs(value) < 1e15 then
            return 'i' .. string.format('%d', value)
        end
        return 'd' .. string.format('%.9g', value)
    elseif valueType == 'string' then
        return 's' .. #value .. ':' .. value
    elseif valueType == 'table' then
        if depth > 6 then
            return 'x'
        end
        local keys = {}
        for key in pairs(value) do
            keys[#keys + 1] = key
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)
        local parts = { 't' .. #keys .. '{' }
        for _, key in ipairs(keys) do
            parts[#parts + 1] = serialize(key, depth + 1)
            parts[#parts + 1] = '='
            parts[#parts + 1] = serialize(value[key], depth + 1)
            parts[#parts + 1] = ';'
        end
        parts[#parts + 1] = '}'
        return table.concat(parts)
    end
    return 'u'
end

CL.Serialize = serialize

-----------------------------------------------------------------------------
-- SENDING
-----------------------------------------------------------------------------

--- True once the handshake completed and the key is assembled.
--- @return boolean
function CL.IsReady()
    return session ~= nil and CL.ready
end

--- Registers a handler for a logical server -> client event.
--- @param logicalName string
--- @param handler fun(body: table)
function CL.On(logicalName, handler)
    handlers[logicalName] = handler
end

--- Runs every callback registered for the handshake completion.
function CL.onReady(callback)
    if CL.ready then
        callback()
    else
        readyHandlers[#readyHandlers + 1] = callback
    end
end

--- Signs and sends a body to the server over a protected wire name.
--- @param logicalName string
--- @param body table|nil
--- @return boolean sent
function CL.Send(logicalName, body)
    if not session then
        return false
    end

    local wire = session.events[logicalName]
    if not wire then
        return false
    end

    nonce = nonce + 1

    local payloadBody = body or {}
    local signature = AC_SHA256.hmacHex(
        session.key,
        logicalName .. '|' .. tostring(nonce) .. '|' .. tostring(session.seq) .. '|' .. serialize(payloadBody)
    )

    TriggerServerEvent(wire, {
        n = nonce,
        q = session.seq,
        b = payloadBody,
        s = signature,
    })
    return true
end

-----------------------------------------------------------------------------
-- RECEIVING
-----------------------------------------------------------------------------

local function dispatch(logicalName, body)
    local handler = handlers[logicalName]
    if handler then
        local ok, err = pcall(handler, body)
        if not ok then
            -- A handler failure must never break the transport loop.
            local _ = err
        end
    end
end

local function verifyAndDispatch(logicalName, envelope)
    if not session then
        return
    end
    if type(envelope) ~= 'table' then
        return
    end

    local incomingNonce = tonumber(envelope.n)
    local body = envelope.b or {}
    local signature = envelope.s

    if not incomingNonce or type(signature) ~= 'string' then
        return
    end

    -- Monotonic: a replayed server message is dropped.
    if incomingNonce <= lastServerNonce then
        return
    end

    local expected = AC_SHA256.hmacHex(
        session.key,
        logicalName .. '|' .. tostring(incomingNonce) .. '|' .. tostring(envelope.q or 0) .. '|' .. serialize(body)
    )

    if not AC_SHA256.constantTimeEquals(expected, signature) then
        -- The server never sends an unsigned message, so this is either a
        -- corrupted packet or a third-party injection attempt.
        CL.Send('integrity_report', {
            reason = 'signature_mismatch',
            detail = logicalName,
            severity = 'crypto',
        })
        return
    end

    lastServerNonce = incomingNonce
    dispatch(logicalName, body)
end

-----------------------------------------------------------------------------
-- HANDSHAKE
-----------------------------------------------------------------------------

RegisterNetEvent(HANDSHAKE_RESPONSE)
AddEventHandler(HANDSHAKE_RESPONSE, function(payload)
    if type(payload) ~= 'table' then
        return
    end

    if payload.stage == 1 then
        -- First half of the key. Nothing is usable until stage 2 arrives.
        keyPart1 = payload.part1
        return
    end

    if payload.stage ~= 2 or not keyPart1 or not payload.part2 then
        return
    end

    local key = keyPart1 .. payload.part2

    -- The server proves the client assembled the right key before the client
    -- starts trusting anything on this channel.
    local check = AC_SHA256.hmacHex(key, '101hub:handshake')
    if not AC_SHA256.constantTimeEquals(check, tostring(payload.check or '')) then
        keyPart1 = nil
        return
    end

    session = {
        key = key,
        events = payload.events or {},
        seq = tonumber(payload.seq) or 0,
    }
    keyPart1 = nil
    nonce = 0
    lastServerNonce = 0

    -- Detection hints the client needs to perform its own tripwire checks.
    -- These are inputs, not thresholds: a dict name or a signature string is
    -- useless to a cheater, who cannot unload a dictionary they are using.
    CL.Hints.textures = payload.textures or {}
    CL.Hints.signatures = payload.signatures or {}
    CL.Hints.watchdog = payload.watchdog or {}

    -- Register a listener for every protected server -> client wire.
    for logicalName, wire in pairs(session.events) do
        RegisterNetEvent(wire)
        AddEventHandler(wire, function(envelope)
            verifyAndDispatch(logicalName, envelope)
        end)
    end

    CL.ready = true

    local queued = readyHandlers
    readyHandlers = {}
    for _, callback in ipairs(queued) do
        local ok, err = pcall(callback)
        if not ok then
            print('[101 Hub] ready callback failed: ' .. tostring(err))
        end
    end
end)

-----------------------------------------------------------------------------
-- SESSION LIFECYCLE
-----------------------------------------------------------------------------

local lastRequest = 0

--- Asks the server for a session. Idempotent and rate limited locally.
--- @param force boolean|nil
function CL.RequestSession(force)
    local now = GetGameTimer()
    if not force and now - lastRequest < 2000 then
        return
    end
    lastRequest = now

    -- Reset local state: a reconnect must never reuse an old key.
    session = nil
    keyPart1 = nil
    CL.ready = false
    nonce = 0
    lastServerNonce = 0

    TriggerServerEvent(HANDSHAKE_REQUEST)
end

CreateThread(function()
    Wait(500)
    CL.RequestSession(true)

    -- Re-handshake if the server restarted under us.
    while true do
        Wait(30000)
        if not CL.IsReady() and NetworkIsSessionStarted() then
            CL.RequestSession(true)
        end
    end
end)

--- Latest challenge sequence received from the server.
--- @param seq integer
function CL.SetSequence(seq)
    if session and type(seq) == 'number' and seq > session.seq then
        session.seq = seq
    end
end
