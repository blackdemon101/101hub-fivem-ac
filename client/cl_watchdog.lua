-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- MULTI-WATCHDOG HEARTBEAT (CLIENT)
-- ===========================================================================
-- Four independent tick sources:
--   counter A : Lua thread, 1000 ms
--   counter B : Lua thread, 1337 ms (deliberately not a divisor of A)
--   counter C : Lua thread, 2000 ms
--   counter D : NUI Web Worker, 500 ms, delivered back through a NUI callback
--
-- Because the intervals are co-prime-ish and the result mixes all four
-- counters under server-chosen random seeds, killing any one thread produces a
-- demonstrably different answer than the expected one on the server.
--
-- counter D needs the UI page to be alive. If no NUI tick has ever arrived,
-- the client reports `nui = 0` and the server skips that single check instead
-- of punishing an environment problem. Every other counter is still enforced.
-- ===========================================================================

CL = CL or {}
CL.counters = CL.counters or { a = 0, b = 0, c = 0, d = 0 }

local counters = CL.counters
local nuiSeen = false
local lastChallenge = nil

-----------------------------------------------------------------------------
-- LUA THREADS
-----------------------------------------------------------------------------

CreateThread(function()
    while true do
        Wait(1000)
        counters.a = counters.a + 1
    end
end)

CreateThread(function()
    while true do
        Wait(1337)
        counters.b = counters.b + 1
    end
end)

CreateThread(function()
    while true do
        Wait(2000)
        counters.c = counters.c + 1
    end
end)

-----------------------------------------------------------------------------
-- NUI WORKER BRIDGE
-----------------------------------------------------------------------------
-- web/dist/worker.js runs a Web Worker that ticks every 500 ms. app.js forwards
-- its value here through this callback.

RegisterNUICallback('watchdogTick', function(data, cb)
    local value = tonumber(data and data.d)
    if value and value > counters.d then
        counters.d = value
        nuiSeen = true
    end
    cb({ ok = true })
end)

-----------------------------------------------------------------------------
-- CROSS-THREAD LIVENESS
-----------------------------------------------------------------------------
-- If one Lua counter freezes while the others keep running, the client tells
-- the server immediately instead of waiting for the next challenge.

CreateThread(function()
    Wait(5000)
    local previous = { a = counters.a, b = counters.b, c = counters.c }

    while true do
        Wait(5000)
        local frozen = {}
        if counters.a == previous.a then
            frozen[#frozen + 1] = 'a'
        end
        if counters.b == previous.b then
            frozen[#frozen + 1] = 'b'
        end
        if counters.c == previous.c then
            frozen[#frozen + 1] = 'c'
        end

        -- A single frozen counter out of three is a suspended thread. Two or
        -- more is a frozen Lua VM, which also means nothing can be reported -
        -- so only the single-thread case is worth reporting.
        if #frozen == 1 then
            CL.Send('integrity_report', {
                reason = 'thread_frozen',
                detail = 'counter ' .. frozen[1] .. ' stopped advancing',
                severity = 'severe',
            })
        end

        previous.a = counters.a
        previous.b = counters.b
        previous.c = counters.c
    end
end)

-----------------------------------------------------------------------------
-- CHALLENGE RESPONSE
-----------------------------------------------------------------------------

CL.On('watchdog_challenge', function(challenge)
    if type(challenge) ~= 'table' then
        return
    end

    lastChallenge = challenge

    local seedA = tonumber(challenge.seedA) or 0
    local seedB = tonumber(challenge.seedB) or 0
    local base = challenge.base or {}

    -- The result binds all four counters to the server's random seeds. It
    -- cannot be precomputed because the seeds did not exist until now.
    local result = (seedA ~ seedB)
        + (counters.a - (tonumber(base.a) or 0))
        + (counters.b - (tonumber(base.b) or 0))
        + (counters.c - (tonumber(base.c) or 0))
        + (counters.d - (tonumber(base.d) or 0))

    -- Adopt the challenge sequence so subsequent signed events bind to it.
    if challenge.seq then
        CL.SetSequence(tonumber(challenge.seq) or 0)
    end

    CL.Send('watchdog_response', {
        r = result,
        a = counters.a,
        b = counters.b,
        c = counters.c,
        d = counters.d,
        nui = nuiSeen and 1 or 0,
        rs = GetResourceState(GetCurrentResourceName()),
    })
end)

--- Current counter snapshot (used by the dashboard's debug panel).
--- @return table
function CL.CounterSnapshot()
    return {
        a = counters.a,
        b = counters.b,
        c = counters.c,
        d = counters.d,
        nui = nuiSeen,
        pressure = lastChallenge ~= nil,
    }
end
