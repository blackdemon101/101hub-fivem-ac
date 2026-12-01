-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- MULTI-WATCHDOG HEARTBEAT (SERVER)
-- ===========================================================================
-- Three independent Lua threads on the client (1000 ms, 1337 ms, 2000 ms) and
-- one NUI Web Worker (500 ms) each increment a counter. The server asks for
-- those counters at a random interval of 15-20 seconds and verifies:
--
--   1. the answer binds all four counters to server-chosen random seeds, so it
--      cannot be precomputed or replayed,
--   2. every counter advanced by roughly the expected number of ticks for the
--      elapsed time (a suspended thread does not advance at all),
--   3. the answer arrived inside the timeout.
--
-- WHY THIS BEATS A SINGLE HEARTBEAT
--   A cheat that kills one CreateThread still has to keep the other three
--   honest, because the result mixes all four. A cheat that fakes the answer
--   has to fake four counters that agree with wall-clock time, which means
--   running a replacement Lua scheduler inside our resource - exactly the kind
--   of load that shows up in the integrity layer.
--
-- The seeds are XOR-ed into the result. Lua 5.4 has native bitwise operators,
-- so this is a real XOR, not a string concatenation dressed up as math.
-- ===========================================================================

AC_Watchdog = AC_Watchdog or {}
AC_Watchdog.state = {}          -- [src] = { base, challenge, failures, strikes }
AC_Watchdog.stats = { challenges = 0, passed = 0, failed = 0 }

local INTERVALS = AC_Config.watchdog.intervals

local function randomSeed()
    -- 16 bits is plenty: the seed only needs to be unpredictable within one
    -- challenge round, and the whole answer is already HMAC signed.
    local entropy = AC_Transport.randomHex(2)
    return tonumber(entropy, 16) or math.random(0, 65535)
end

local function stateFor(src)
    local state = AC_Watchdog.state[src]
    if not state then
        state = {
            base = { a = 0, b = 0, c = 0, d = 0 },
            learned = false,
            challenge = nil,
            failures = 0,
        }
        AC_Watchdog.state[src] = state
    end
    return state
end

-----------------------------------------------------------------------------
-- CHALLENGE ISSUE
-----------------------------------------------------------------------------

--- Sends a challenge to one player.
--- @param src integer
--- @return boolean
function AC_Watchdog.IssueChallenge(src)
    if not AC_Config.enabled or not AC_Config.watchdog.enabled then
        return false
    end

    local session = AC_Transport.GetSession(src)
    if not session or not session.established then
        return false
    end

    local state = stateFor(src)
    local seedA = randomSeed()
    local seedB = randomSeed()

    AC_Transport.AdvanceChallenge(src)

    local challenge = {
        seedA = seedA,
        seedB = seedB,
        seq = session.seq,
        issuedAt = GetGameTimer(),
        base = {
            a = state.base.a,
            b = state.base.b,
            c = state.base.c,
            d = state.base.d,
        },
        intervals = {
            a = INTERVALS.a,
            b = INTERVALS.b,
            c = INTERVALS.c,
            d = INTERVALS.d,
        },
        learn = not state.learned,
    }

    state.challenge = challenge
    AC_Watchdog.stats.challenges = AC_Watchdog.stats.challenges + 1

    AC_Transport.SendToClient('watchdog_challenge', src, challenge)
    return true
end

-----------------------------------------------------------------------------
-- RESPONSE VALIDATION
-----------------------------------------------------------------------------

local function fail(src, state, reason, points)
    state.failures = state.failures + 1
    AC_Watchdog.stats.failed = AC_Watchdog.stats.failed + 1
    AC_AddScore(src, points or AC_Config.watchdog.failurePoints, 'watchdog.failure', reason)
    return false
end

local function expectedDelta(elapsedMs, intervalMs)
    if intervalMs <= 0 then
        return 0
    end
    return elapsedMs / intervalMs
end

local function checkCounter(label, reported, base, elapsedMs, intervalMs, tolerance)
    local expected = expectedDelta(elapsedMs, intervalMs)
    local delta = reported - base

    if delta < 0 then
        return false, string.format('%s counter went backwards (%d -> %d)', label, base, reported)
    end

    -- A frozen thread reports delta 0 no matter how much time passed.
    if delta < math.floor(expected) - tolerance then
        return false, string.format('%s counter stalled (expected ~%.0f, got %d)', label, expected, delta)
    end

    -- Nor can it run ahead of wall clock: that is a fabricated counter.
    if delta > math.ceil(expected) + tolerance * 2 + 2 then
        return false, string.format('%s counter ran ahead (expected ~%.0f, got %d)', label, expected, delta)
    end

    return true
end

--- Handles a watchdog answer. Called from the protected transport.
--- @param src integer
--- @param body table
local function onWatchdogResponse(src, body)
    local state = stateFor(src)
    local challenge = state.challenge

    if not challenge then
        -- No challenge outstanding: either a late answer to an expired
        -- challenge (ignored) or an unsolicited packet (scored).
        return
    end

    if type(body) ~= 'table' then
        fail(src, state, 'malformed_watchdog_answer', AC_Config.scores.weights.severe)
        return
    end

    local a = tonumber(body.a)
    local b = tonumber(body.b)
    local c = tonumber(body.c)
    local d = tonumber(body.d)
    local result = tonumber(body.r)
    local resourceState = body.rs

    if not (a and b and c and d and result) then
        fail(src, state, 'watchdog_answer_incomplete', AC_Config.scores.weights.severe)
        state.challenge = nil
        return
    end

    -- 1. the resource must still be running
    if resourceState ~= 'started' then
        fail(src, state, 'resource_state_' .. tostring(resourceState), AC_Config.scores.weights.impossible)
        state.challenge = nil
        return
    end

    -- 2. timeout
    local elapsed = GetGameTimer() - challenge.issuedAt
    if elapsed > AC_Config.watchdog.timeoutMs then
        fail(src, state, string.format('answer arrived after %dms', elapsed), AC_Config.watchdog.failurePoints)
        state.challenge = nil
        return
    end

    -- 3. the result must bind all four counters to the server's seeds
    local expectedResult = (challenge.seedA ~ challenge.seedB)
        + (a - challenge.base.a)
        + (b - challenge.base.b)
        + (c - challenge.base.c)
        + (d - challenge.base.d)

    if result ~= expectedResult then
        fail(src, state, 'watchdog_result_mismatch', AC_Config.scores.weights.severe)
        state.challenge = nil
        return
    end

    -- 4. every counter must have advanced plausibly
    if not challenge.learn then
        local tolerance = AC_Config.watchdog.tickTolerance
        local checks = {
            { 'a', a, challenge.base.a, INTERVALS.a },
            { 'b', b, challenge.base.b, INTERVALS.b },
            { 'c', c, challenge.base.c, INTERVALS.c },
        }

        -- The NUI worker counter is only enforced when the client has actually
        -- seen a NUI tick. A server forcing `-disableNui`, a slow first load or
        -- a CEF crash must not be scored as a freeze; if no NUI tick has ever
        -- arrived after a minute of session life, that is reported separately
        -- and only as a minor signal.
        local nuiActive = tonumber(body.nui) == 1
        if nuiActive then
            checks[#checks + 1] = { 'd', d, challenge.base.d, INTERVALS.d }
        else
            local session = AC_Transport.GetSession(src)
            if session and GetGameTimer() - session.createdAt > 60000 and not state.nuiWarned then
                state.nuiWarned = true
                AC_AddScore(src, AC_Config.scores.weights.minor, 'watchdog.nui_inactive',
                    'no NUI worker tick after 60s')
            end
        end

        local stalled = {}
        for _, check in ipairs(checks) do
            local ok, reason = checkCounter(check[1], check[2], check[3], elapsed, check[4], tolerance)
            if not ok then
                stalled[#stalled + 1] = reason
            end
        end

        if #stalled > 0 then
            -- A single stalled thread while the others run is targeted thread
            -- suspension; all four stalled is a whole frozen client and gets
            -- the milder weight.
            local points = (#stalled < 4) and AC_Config.watchdog.frozenThreadPoints
                or AC_Config.watchdog.failurePoints
            fail(src, state, table.concat(stalled, '; '), points)
            -- Re-base so the next round compares against reality again.
            state.base = { a = a, b = b, c = c, d = d }
            state.challenge = nil
            return
        end
    end

    -- Passed.
    state.base = { a = a, b = b, c = c, d = d }
    state.learned = true
    state.failures = 0
    state.challenge = nil
    AC_Watchdog.stats.passed = AC_Watchdog.stats.passed + 1

    if AC_Config.debug then
        AC_Log('debug', string.format('watchdog ok for %s in %dms', tostring(GetPlayerName(src)), elapsed))
    end
end

-----------------------------------------------------------------------------
-- SCHEDULER
-----------------------------------------------------------------------------
-- One loop per player, so each player's cadence is independent and randomised.
-- A cheater cannot predict when the next challenge lands.

local loops = {}

--- Starts the challenge loop for a player. Idempotent.
--- @param src integer
function AC_Watchdog.Start(src)
    if loops[src] or not AC_Config.watchdog.enabled then
        return
    end
    loops[src] = true

    CreateThread(function()
        -- Small initial delay so the handshake and the first physics samples
        -- land before the first challenge.
        Wait(3000)
        while loops[src] and GetPlayerName(src) ~= nil do
            if not AC_Config.enabled then
                Wait(1000)
            else
                AC_Watchdog.IssueChallenge(src)

                -- Watch for a timeout while waiting for the next round.
                local answered = false
                local waited = 0
                while loops[src] and GetPlayerName(src) ~= nil do
                    Wait(250)
                    waited = waited + 250
                    local state = AC_Watchdog.state[src]
                    if not state or state.challenge == nil then
                        answered = true
                        break
                    end
                    if waited > AC_Config.watchdog.timeoutMs then
                        break
                    end
                end

                if not answered then
                    local state = stateFor(src)
                    if state.challenge then
                        state.challenge = nil
                        state.failures = state.failures + 1
                        AC_Watchdog.stats.failed = AC_Watchdog.stats.failed + 1
                        AC_AddScore(src, AC_Config.watchdog.failurePoints, 'watchdog.timeout',
                            'no response to heartbeat challenge')
                    end
                end

                local delay = math.random(AC_Config.watchdog.challengeMinMs, AC_Config.watchdog.challengeMaxMs)
                Wait(delay)
            end
        end
        loops[src] = nil
    end)
end

--- Stops the loop for a player.
--- @param src integer
function AC_Watchdog.Stop(src)
    loops[src] = nil
    AC_Watchdog.state[src] = nil
end

--- Number of consecutive failures for a player.
--- @param src integer
--- @return integer
function AC_Watchdog.Failures(src)
    local state = AC_Watchdog.state[src]
    return state and state.failures or 0
end

-----------------------------------------------------------------------------
-- WIRING
-----------------------------------------------------------------------------

AddEventHandler('playerDropped', function()
    AC_Watchdog.Stop(source)
end)

AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        AC_Watchdog.state = {}
        loops = {}
    end
end)

AC_Watchdog.init = function()
    -- The challenge travels server -> client only, so it needs a channel name
    -- rather than an incoming handler.
    AC_Transport.RegisterChannel('watchdog_challenge')

    AC_Transport.Register('watchdog_response', function(src, body)
        onWatchdogResponse(src, body)
    end)
end

--- Diagnostics for the dashboard.
--- @return table
function AC_Watchdog.Stats()
    local active = 0
    for _ in pairs(loops) do
        active = active + 1
    end
    return {
        active = active,
        challenges = AC_Watchdog.stats.challenges,
        passed = AC_Watchdog.stats.passed,
        failed = AC_Watchdog.stats.failed,
    }
end
