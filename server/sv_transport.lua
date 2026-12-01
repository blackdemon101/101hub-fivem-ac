-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- CRYPTOGRAPHIC EVENT TRANSPORT (SERVER)
-- ===========================================================================
-- Every client -> server message that can cause a punishment travels through
-- this file. There is no other path: detection results, physics samples,
-- watchdog answers and admin actions are all signed.
--
-- WIRE PROTOCOL
--   payload = { n = nonce, q = challengeSeq, b = bodyTable, s = hexDigest }
--   sig     = HMAC-SHA256(sessionKey, logicalName .. '|' .. n .. '|' .. q .. '|'
--                         .. AC_Serialize(body))
--
-- VALIDATION (in this order, cheapest first):
--   1. a session exists for the source
--   2. nonce strictly greater than the last accepted nonce, and not absurdly
--      far ahead (a jump larger than maxNonceGap is a fabricated counter)
--   3. challenge sequence is the current one or within the accepted window
--   4. the event arrived inside signedEventWindowMs of that sequence
--   5. recomputed HMAC matches, compared in constant time
--
-- FAILURE HANDLING: a bad signature is the one class of event that cannot be
-- produced by a legitimate client, so it is worth the full crypto weight
-- (100 points, immediate permanent ban). Everything else degrades to a score
-- violation so a network hiccup can never ban anyone.
--
-- THREAT MODEL (honest version, see AUDIT.md for the full discussion)
--   The session key lives in the client's Lua VM, so a local attacker who can
--   read that VM can extract it. What HMAC + rotating names + nonce chains buy
--   you is: (a) blind/remote event injection from a *different* resource or a
--   third-party executor that does not read our VM state is impossible;
--   (b) every message is bound to a server-chosen challenge sequence, so
--   recorded traffic cannot be replayed; (c) a cheater who wants to forge
--   detection traffic must actively run code inside this resource, which is
--   itself detectable and defeats the "load menu, nothing else" pattern.
-- ===========================================================================

AC_Transport = AC_Transport or {}

-- Fixed handshake event names. They must match client/cl_transport.lua exactly
-- and are deliberately not configurable: the client needs them before it can
-- receive a session payload, so randomising them would be meaningless.
AC_Transport.HANDSHAKE = {
    request = '101hub:ac:hello',
    response = '101hub:ac:sync',
}

local AC_SHA256Lib = AC_SHA256

local sessions = {}          -- [src] = session table
local logicalHandler = {}    -- [logicalName] = function(src, body, session)
local wireByLogical = {}     -- [logicalName] = wireName (randomised per restart)
local logicalByWire = {}     -- [wireName] = logicalName

AC_Transport.stats = {
    rejected = 0,
    accepted = 0,
    sessions = 0,
}

-----------------------------------------------------------------------------
-- DETERMINISTIC SERIALISATION
-----------------------------------------------------------------------------
-- Both sides must produce byte-identical strings from the same table. Numbers
-- are transmitted as integers (clients quantise before signing), so the only
-- float path is the '%.9g' fallback, which is stable across identical Lua
-- builds. Keys are sorted so table order can never change the digest.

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

--- Deterministic serialisation used by both endpoints of the transport.
--- @param value any
--- @return string
function AC_Transport.Serialize(value)
    return serialize(value)
end

-----------------------------------------------------------------------------
-- ENTROPY
-----------------------------------------------------------------------------
-- Lua's math.random is seeded per Lua state. For key material we need
-- something an attacker cannot predict from the outside, so the pool is
-- re-hashed with SHA-256 on every draw and mixed with values the attacker
-- cannot observe: the process address of a fresh table, tick counts and a
-- monotonic counter.

local entropyPool

local function entropyBytes(count)
    local pieces = {
        entropyPool or '',
        tostring(os.time()),
        tostring(math.floor((os.clock() or 0) * 1000000)),
        tostring(GetGameTimer()),
        tostring({}),
        tostring(math.random()),
        tostring(math.random()),
        tostring(math.random()),
        tostring(GetHashKey(tostring(os.clock()) .. tostring({}))),
    }
    local seed = table.concat(pieces, '|')

    local out = {}
    local block = seed
    while #table.concat(out) < count do
        block = AC_SHA256Lib.raw(block)
        out[#out + 1] = block
    end

    entropyPool = AC_SHA256Lib.hex(seed .. table.concat(out))
    return string.sub(table.concat(out), 1, count)
end
AC_Transport.entropyBytes = entropyBytes

local function toHex(raw)
    return (raw:gsub('.', function(c)
        return string.format('%02x', string.byte(c))
    end))
end

--- Cryptographically mixed random hex string of `count` bytes.
--- @param count integer
--- @return string
function AC_Transport.randomHex(count)
    return toHex(entropyBytes(count or 32))
end

local function generateWireName()
    return '101h_' .. AC_Transport.randomHex(9)
end

-----------------------------------------------------------------------------
-- SESSION MANAGEMENT
-----------------------------------------------------------------------------

local function buildSession(src)
    local keyHex = AC_Transport.randomHex(AC_Config.transport.keyBytes or 32)
    -- Split for two-stage delivery. Neither half is usable alone.
    local half = math.floor(#keyHex / 2)
    return {
        src = src,
        key = keyHex,
        keyPart1 = string.sub(keyHex, 1, half),
        keyPart2 = string.sub(keyHex, half + 1),
        nonce = 0,            -- last accepted client nonce
        seq = 0,              -- current challenge sequence
        seqIssuedAt = 0,      -- server tick when seq was issued
        prevSeq = 0,
        prevSeqIssuedAt = 0,
        serverNonce = 0,      -- nonce for server -> client messages
        eventWindow = {},     -- timestamps for the flood guard
        eventWindowStart = 0,
        eventCount = 0,
        createdAt = GetGameTimer(),
        challenge = nil,
        failures = 0,
        established = false,
    }
end

--- Returns the live session for a source, or nil.
--- @param src integer
--- @return table|nil
function AC_Transport.GetSession(src)
    return sessions[src]
end

--- Number of live sessions.
--- @return integer
function AC_Transport.SessionCount()
    local count = 0
    for _ in pairs(sessions) do
        count = count + 1
    end
    return count
end

--- Creates a fresh session and pushes the two key stages to the client.
--- @param src integer
--- @return table
function AC_Transport.StartSession(src)
    sessions[src] = buildSession(src)
    AC_Transport.stats.sessions = AC_Transport.stats.sessions + 1

    local session = sessions[src]

    -- Stage 1: half the key. Deliberately sent before the client knows any
    -- protected event name, so a sniffer sees an opaque string.
    TriggerClientEvent(AC_Transport.HANDSHAKE.response, src, {
        stage = 1,
        part1 = session.keyPart1,
    })

    -- Stage 2: the other half plus the event map and the first sequence.
    local deliverySrc = src
    SetTimeout(AC_Config.transport.keyStage2DelayMs or 500, function()
        local live = sessions[deliverySrc]
        if not live or live ~= session then
            return
        end
        if not GetPlayerName(deliverySrc) then
            return
        end

        local eventMap = {}
        for logical, wire in pairs(wireByLogical) do
            eventMap[logical] = wire
        end

        TriggerClientEvent(AC_Transport.HANDSHAKE.response, deliverySrc, {
            stage = 2,
            part2 = live.keyPart2,
            events = eventMap,
            seq = live.seq,
            -- Derived confirmation value so the client can prove it assembled
            -- the key correctly before it starts signing.
            check = AC_SHA256Lib.hmacHex(live.key, '101hub:handshake'),
            watchdog = {
                a = AC_Config.watchdog.intervals.a,
                b = AC_Config.watchdog.intervals.b,
                c = AC_Config.watchdog.intervals.c,
                d = AC_Config.watchdog.intervals.d,
            },
            -- Detection inputs the client needs to run its own tripwires.
            -- These are names and signatures, never thresholds, and knowing
            -- them gives a cheater nothing: they cannot unload a dictionary
            -- they are actively using, nor unhook a function once hooked.
            textures = AC_Config.blacklists.texturesEnabled and AC_Config.blacklists.textures or {},
            signatures = AC_Config.blacklists.cheatSignatures,
            cheatEvents = AC_Config.blacklists.cheatEvents,
        })
    end)

    return session
end

--- Drops a session and its buffers.
--- @param src integer
function AC_Transport.EndSession(src)
    sessions[src] = nil
end

-----------------------------------------------------------------------------
-- REGISTRATION
-----------------------------------------------------------------------------

--- Registers a protected client -> server event under a randomised wire name.
--- The handler receives (src, body, session) and is only ever called after the
--- signature, nonce, sequence and timing checks have passed.
--- @param logicalName string stable name used in signatures and logs
--- @param handler fun(src: integer, body: table|nil, session: table)
function AC_Transport.Register(logicalName, handler)
    if type(logicalName) ~= 'string' or type(handler) ~= 'function' then
        error('AC_Transport.Register requires a name and a handler')
    end

    local wire = generateWireName()
    wireByLogical[logicalName] = wire
    logicalByWire[wire] = logicalName
    logicalHandler[logicalName] = handler

    RegisterNetEvent(wire)
    AddEventHandler(wire, function(payload)
        local src = source
        if type(src) ~= 'number' then
            return
        end
        AC_Transport.handleProtected(src, logicalName, payload)
    end)
end

--- Allocates a randomised wire name for a server -> client only channel.
---
--- `Register` is for client -> server handlers. A channel is a one-way name
--- that only appears in the session event map, so the client can listen on it.
--- Both directions share the same map: the client registers a listener for
--- every name it is handed, and the server only listens on the names it has an
--- incoming handler for.
--- @param logicalName string
--- @return string wire
function AC_Transport.RegisterChannel(logicalName)
    if wireByLogical[logicalName] then
        return wireByLogical[logicalName]
    end

    local wire = generateWireName()
    wireByLogical[logicalName] = wire
    logicalByWire[wire] = logicalName
    return wire
end

--- Returns the wire name for a logical event (used in logs only).
--- @param logicalName string
--- @return string|nil
function AC_Transport.WireName(logicalName)
    return wireByLogical[logicalName]
end

--- True when the wire name belongs to one of our protected events.
--- @param wire string
--- @return boolean
function AC_Transport.IsProtectedWire(wire)
    return logicalByWire[wire] ~= nil
end

--- Signs a body for a source. Used for server -> client messages so a cheater
--- cannot fabricate "clean" replies to our own challenges.
--- @param session table
--- @param logicalName string
--- @param body table
--- @return table
local function signForSession(session, logicalName, body)
    session.serverNonce = session.serverNonce + 1
    local nonce = session.serverNonce
    local seq = session.seq
    local digest = AC_SHA256Lib.hmacHex(
        session.key,
        logicalName .. '|' .. tostring(nonce) .. '|' .. tostring(seq) .. '|' .. serialize(body)
    )
    return { n = nonce, q = seq, b = body, s = digest }
end

-----------------------------------------------------------------------------
-- SERVER -> CLIENT
-----------------------------------------------------------------------------

--- Sends a signed message to a client over a protected wire name.
--- @param logicalName string
--- @param target integer
--- @param body table
--- @return boolean sent
function AC_Transport.SendToClient(logicalName, target, body)
    local wire = wireByLogical[logicalName]
    local session = sessions[target]
    if not wire or not session then
        return false
    end

    TriggerClientEvent(wire, target, signForSession(session, logicalName, body))
    return true
end

--- Broadcasts a signed message to every established session.
--- @param logicalName string
--- @param body table
--- @param filter fun(src: integer): boolean|nil
function AC_Transport.BroadcastToClients(logicalName, body, filter)
    for src, session in pairs(sessions) do
        if session.established and (not filter or filter(src)) then
            local wire = wireByLogical[logicalName]
            if wire then
                TriggerClientEvent(wire, src, signForSession(session, logicalName, body))
            end
        end
    end
end

-----------------------------------------------------------------------------
-- VALIDATION
-----------------------------------------------------------------------------

local function protocolViolation(src, reason, points)
    AC_Transport.stats.rejected = AC_Transport.stats.rejected + 1

    -- A signature failure cannot come from a legitimate client. Everything
    -- else is scored so lag/version skew can never ban a real player.
    if points and AC_AddScore then
        AC_AddScore(src, points, 'transport', reason, { silent = points >= 100 })
    end
end

--- Validates and dispatches a protected payload. Exposed so the watchdog can
--- reuse the exact same checks for the handshake itself.
--- @param src integer
--- @param logicalName string
--- @param payload any
function AC_Transport.handleProtected(src, logicalName, payload)
    local session = sessions[src]

    if not session then
        if AC_Config.transport.requireSession and AC_AddScore then
            -- A protected event from a source that never completed the
            -- handshake is a forged or replayed packet. Not a ban: a client
            -- reconnecting mid-flight can legitimately hit this.
            AC_AddScore(src, AC_Config.scores.weights.moderate, 'transport',
                'protected_event_without_session:' .. logicalName)
        end
        return
    end

    if type(payload) ~= 'table' then
        protocolViolation(src, 'malformed_payload:' .. logicalName, AC_Config.scores.weights.impossible)
        return
    end

    local nonce = payload.n
    local seq = payload.q
    local body = payload.b
    local signature = payload.s

    if type(nonce) ~= 'number' or nonce ~= math.floor(nonce) then
        protocolViolation(src, 'nonce_not_integer:' .. logicalName, AC_Config.scores.weights.impossible)
        return
    end
    if type(seq) ~= 'number' then
        protocolViolation(src, 'sequence_missing:' .. logicalName, AC_Config.scores.weights.severe)
        return
    end
    if type(signature) ~= 'string' or #signature ~= 64 then
        protocolViolation(src, 'signature_malformed:' .. logicalName, AC_Config.scores.weights.crypto)
        return
    end

    -- 1. nonce must advance
    if nonce <= session.nonce then
        protocolViolation(src, 'nonce_replay:' .. logicalName, AC_Config.scores.weights.crypto)
        return
    end
    if nonce - session.nonce > (AC_Config.transport.maxNonceGap or 512) then
        protocolViolation(src, 'nonce_gap:' .. logicalName, AC_Config.scores.weights.crypto)
        return
    end

    -- 2. challenge sequence must be live
    local window = AC_Config.transport.acceptedSeqWindow or 2
    if seq > session.seq or seq < session.seq - (window - 1) then
        protocolViolation(src, 'challenge_sequence_invalid:' .. logicalName, AC_Config.scores.weights.severe)
        return
    end

    -- 3. and recent enough
    local issuedAt = (seq == session.seq) and session.seqIssuedAt or session.prevSeqIssuedAt
    if issuedAt > 0 then
        local age = GetGameTimer() - issuedAt
        if age > (AC_Config.transport.signedEventWindowMs or 30000) then
            protocolViolation(src, 'signed_event_expired:' .. logicalName, AC_Config.scores.weights.moderate)
            return
        end
    end

    -- 4. flood guard
    local now = GetGameTimer()
    if now - session.eventWindowStart > 1000 then
        session.eventWindowStart = now
        session.eventCount = 0
    end
    session.eventCount = session.eventCount + 1
    if session.eventCount > (AC_Config.transport.maxEventsPerSecond or 60) then
        protocolViolation(src, 'transport_flood:' .. logicalName, AC_Config.scores.weights.severe)
        return
    end

    -- 5. signature
    local expected = AC_SHA256Lib.hmacHex(
        session.key,
        logicalName .. '|' .. tostring(nonce) .. '|' .. tostring(seq) .. '|' .. serialize(body)
    )
    if not AC_SHA256Lib.constantTimeEquals(expected, signature) then
        protocolViolation(src, 'signature_mismatch:' .. logicalName, AC_Config.scores.weights.crypto)
        return
    end

    -- Signature good: commit the nonce so this exact packet cannot be replayed.
    session.nonce = nonce
    AC_Transport.stats.accepted = AC_Transport.stats.accepted + 1

    local handler = logicalHandler[logicalName]
    if handler then
        local ok, err = pcall(handler, src, body, session)
        if not ok and AC_Log then
            AC_Log('error', 'handler failed for ' .. logicalName .. ': ' .. tostring(err))
        end
    end
end

-----------------------------------------------------------------------------
-- PROTOCOL ERRORS OBSERVED AT THE NETWORK LAYER
-----------------------------------------------------------------------------
-- Any net event that FiveM reports as fired by a client, but which is not one
-- of our random wire names and not a known framework event, is a raw
-- TriggerServerEvent from an executor. We cannot cancel arbitrary events, but
-- we can score them.

local frameworkPrefixes = {
    'esx_', 'qb-', 'QBCore:', 'ox_', 'oxmysql', 'chat:', 'txAdmin:',
    'screenshot-basic', 'monitor:', 'gameEventTriggered', 'playerJoining',
    'playerDropped', 'onResourceStart', 'onResourceStop',
}

--- Heuristic used by the raw injection monitor.
--- @param name string
--- @return boolean
function AC_Transport.IsFrameworkEvent(name)
    for _, prefix in ipairs(frameworkPrefixes) do
        if string.sub(name, 1, #prefix) == prefix then
            return true
        end
    end
    if AC_Transport.IsProtectedWire(name) then
        return true
    end
    if name == AC_Transport.HANDSHAKE.request then
        return true
    end
    return false
end

-----------------------------------------------------------------------------
-- CHALLENGE ISSUE (used by sv_watchdog)
-----------------------------------------------------------------------------

--- Issues a new challenge sequence. Every signed event after this must be
--- bound to it, which is what stops recorded traffic from being replayed.
--- @param src integer
--- @return boolean
function AC_Transport.AdvanceChallenge(src)
    local session = sessions[src]
    if not session then
        return false
    end
    session.prevSeq = session.seq
    session.prevSeqIssuedAt = session.seqIssuedAt
    session.seq = session.seq + 1
    session.seqIssuedAt = GetGameTimer()
    return true
end

AC_Transport.logicalHandler = logicalHandler
