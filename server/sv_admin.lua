-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- ADMIN SURFACE (SERVER)
-- ===========================================================================
-- Every command and every dashboard action is authorised here, on the server,
-- with IsPlayerAceAllowed. The client never decides whether it is an admin: it
-- asks, and the server either answers with data or ignores it.
--
-- Console commands run without a source (source 0) and are trusted, because a
-- console command can already do anything to the server.
-- ===========================================================================

AC_Admin = AC_Admin or {}
AC_Admin.spawnAt = {}   -- [src] = GetGameTimer() of last spawn

-----------------------------------------------------------------------------
-- AUTHORISATION
-----------------------------------------------------------------------------

local function authorise(src)
    if src == 0 then
        return true
    end
    return AC_IsAdmin(src)
end

local function deny(src)
    if src == 0 then
        print('[101 Hub] command denied')
        return
    end
    TriggerClientEvent('chat:addMessage', src, {
        color = { 255, 68, 68 },
        args = { '101 Hub', 'You do not have permission to use this command.' },
    })
end

--- Records a spawn so the calibration window can start at the right moment.
--- @param src integer
function AC_Admin.NoteSpawn(src)
    AC_Admin.spawnAt[src] = GetGameTimer()
end

-----------------------------------------------------------------------------
-- DATA FOR THE DASHBOARD
-----------------------------------------------------------------------------

local function layerStatus()
    return {
        { name = 'Cryptographic Event Transport', ok = AC_Transport ~= nil, detail = string.format('%d sessions', AC_Transport.SessionCount()) },
        { name = 'Behavioral Baseline Engine', ok = AC_Baseline ~= nil, detail = string.format('%d baselines', (function()
            local count = 0
            for _ in pairs(AC_Baseline) do count = count + 1 end
            return count
        end)()) },
        { name = 'Server Weapon Authority Ledger', ok = AC_Weapons ~= nil, detail = string.format('%d weapon profiles', (function()
            local count = 0
            for _ in pairs(AC_Weapons.data) do count = count + 1 end
            return count
        end)()) },
        { name = 'Entity & World Event Sandbox', ok = AC_Entity ~= nil, detail = AC_Entity and string.format('%d tracked entities', AC_Entity.Stats().tracked) or 'n/a' },
        { name = 'Multi-Watchdog Heartbeat', ok = AC_Watchdog ~= nil, detail = AC_Watchdog and string.format('%d active', AC_Watchdog.Stats().active) or 'n/a' },
        { name = 'Lua Runtime Integrity Shield', ok = true, detail = 'client tripwires armed' },
        { name = 'Physics & Movement Validator', ok = AC_Physics ~= nil, detail = AC_Physics and string.format('%d positions tracked', AC_Physics.Stats().tracked) or 'n/a' },
        { name = 'Hardened Ban Vault', ok = true, detail = 'connect gate active' },
        { name = 'Evidence Engine', ok = AC_Config.evidence.enabled, detail = AC_Config.evidence.screenshot and 'screenshots on' or 'text only' },
        { name = 'Safe Bypass Export System', ok = AC_Bypass ~= nil, detail = string.format('%d active bypasses', (function()
            local count = 0
            for _ in pairs(AC_Bypass.tokens) do count = count + 1 end
            return count
        end)()) },
        { name = 'NUI Admin Dashboard', ok = true, detail = 'plain HTML/JS' },
        { name = 'Ban Evasion Fingerprint Engine', ok = true, detail = string.format('%.2f threshold', AC_Config.database.fingerprintSimilarityThreshold) },
    }
end

local function playerRows()
    local rows = {}
    local count = 0

    for _, playerSrc in ipairs(GetPlayers()) do
        count = count + 1
        if count > AC_Config.admin.maxPlayers then
            break
        end

        local src = tonumber(playerSrc)
        local baseline = AC_Baseline[src]
        local identifiers = AC_BanVault.ParseIdentifiers(GetPlayerIdentifiers(src) or {})

        rows[#rows + 1] = {
            id = src,
            name = GetPlayerName(src) or 'unknown',
            ping = GetPlayerPing(src) or 0,
            score = baseline and baseline.confidenceScore or 0,
            calibrating = baseline and baseline.calibrating or false,
            bypassed = AC_IsBypassed(src),
            license = identifiers.license or 'n/a',
            discord = identifiers.discord or 'n/a',
            steam = identifiers.steam or 'n/a',
            violations = baseline and #baseline.violations or 0,
            fingerprint = (function()
                local fingerprint = AC_ComputeFingerprint(src)
                return fingerprint and fingerprint.text or 'n/a'
            end)(),
        }
    end

    table.sort(rows, function(a, b)
        return a.score > b.score
    end)

    return rows, count
end

--- Builds the full dashboard payload.
--- @return table
function AC_Admin.BuildDashboard()
    local players, total = playerRows()
    local feed = {}

    for index, entry in ipairs(AC_Behavioral.feed) do
        if index > 50 then
            break
        end
        feed[#feed + 1] = {
            id = entry.id,
            at = entry.at,
            src = entry.src,
            name = entry.name,
            category = entry.category,
            detail = entry.detail,
            points = entry.points,
            score = entry.score,
            severity = entry.severity,
        }
    end

    return {
        brand = {
            name = AC_Config.brand.name,
            author = AC_Config.brand.author,
            github = AC_Config.brand.github,
            license = AC_Config.brand.license,
        },
        players = players,
        totalPlayers = total,
        feed = feed,
        layers = layerStatus(),
        status = {
            uptimeSeconds = os.time() - AC_Main.startedAt,
            bansToday = 0,
            bansTotal = AC_BanVault.Count(),
            watchdog = AC_Watchdog.Stats(),
            evidence = AC_Evidence.Stats(),
            transport = {
                accepted = AC_Transport.stats.accepted,
                rejected = AC_Transport.stats.rejected,
                sessions = AC_Transport.SessionCount(),
            },
            violations = AC_Behavioral.stats.violations,
            kicks = AC_Behavioral.stats.kicks,
            bans = AC_Behavioral.stats.bans,
        },
    }
end

-----------------------------------------------------------------------------
-- SCREENSHOT + ACTIONS
-----------------------------------------------------------------------------

local function pushData(src)
    local ok, payload = pcall(AC_Admin.BuildDashboard)
    if not ok then
        AC_Log('error', 'dashboard payload failed: ' .. tostring(payload))
        return
    end
    TriggerClientEvent('101hub:ac:adminData', src, payload)
end

local function actionBan(adminSrc, target, duration, reason)
    if not target or not GetPlayerName(target) then
        return false, 'player not found'
    end

    local adminName = adminSrc == 0 and 'console' or (GetPlayerName(adminSrc) or 'unknown')
    AC_BanVault.Ban(target, reason or ('Banned by ' .. adminName), tonumber(duration) or 0,
        'manual.admin', nil, nil, adminName)

    if AC_Evidence then
        AC_Evidence.AdminLog(adminName, 'banned ' .. tostring(GetPlayerName(target)),
            string.format('duration=%s reason=%s', tostring(duration), tostring(reason)))
    end
    return true
end

local function actionKick(adminSrc, target, reason)
    if not target or not GetPlayerName(target) then
        return false, 'player not found'
    end
    local adminName = adminSrc == 0 and 'console' or (GetPlayerName(adminSrc) or 'unknown')
    DropPlayer(target, '[101 Hub] ' .. (reason or ('Kicked by ' .. adminName)))
    if AC_Evidence then
        AC_Evidence.AdminLog(adminName, 'kicked ' .. tostring(GetPlayerName(target)), tostring(reason))
    end
    return true
end

local function actionScreenshot(adminSrc, target)
    if not target or not GetPlayerName(target) then
        return false, 'player not found'
    end
    AC_Evidence.Capture(target, function(url)
        if not url then
            TriggerClientEvent('101hub:ac:adminToast', adminSrc, {
                kind = 'error',
                message = 'Screenshot failed (check screenshot-basic and the webhook config).',
            })
            return
        end
        TriggerClientEvent('101hub:ac:adminScreenshot', adminSrc, { src = target, url = url })
    end)
    return true
end

local function actionFreeze(adminSrc, target, freeze)
    if not target or not GetPlayerName(target) then
        return false, 'player not found'
    end
    local adminName = adminSrc == 0 and 'console' or (GetPlayerName(adminSrc) or 'unknown')

    -- Freezing has to happen on the target's own client (FiveM has no server
    -- native for it), so this is a convenience, not a security control. A
    -- cheat that ignores it is still caught by the physics validator.
    TriggerClientEvent('101hub:ac:freeze', target, freeze)
    if AC_Evidence then
        AC_Evidence.AdminLog(adminName, freeze and 'froze player' or 'unfroze player',
            tostring(GetPlayerName(target)))
    end
    return true
end

local function actionSpectate(adminSrc, target)
    if not target or not GetPlayerName(target) then
        return false, 'player not found'
    end
    local netId = GetPlayerServerId and nil
    local _ = netId

    local ok, ped = pcall(GetPlayerPed, target)
    if not ok or not ped then
        return false, 'target ped unavailable'
    end

    local okNet, netIdValue = pcall(NetworkGetNetworkIdFromEntity, ped)
    if not okNet or not netIdValue or netIdValue == 0 then
        return false, 'target not networked yet'
    end

    TriggerClientEvent('101hub:ac:spectate', adminSrc, {
        target = target,
        netId = netIdValue,
    })
    return true
end

--- Handles a dashboard action. Authorisation already happened for the caller.
--- @param adminSrc integer
--- @param body table
--- @return boolean ok, string|nil error
local function handleAdminAction(adminSrc, body)
    if type(body) ~= 'table' then
        return false, 'malformed action'
    end

    local action = tostring(body.action or '')
    local target = tonumber(body.target)
    local adminName = adminSrc == 0 and 'console' or (GetPlayerName(adminSrc) or 'unknown')

    if action == 'ban' then
        local duration = tonumber(body.duration) or 0
        if duration ~= 0 and duration ~= AC_Config.bans.durations.soft
            and duration ~= AC_Config.bans.durations.standard then
            duration = AC_Config.bans.durations.standard
        end
        return actionBan(adminSrc, target, duration, tostring(body.reason or 'Dashboard ban'))
    elseif action == 'kick' then
        return actionKick(adminSrc, target, tostring(body.reason or 'Dashboard kick'))
    elseif action == 'screenshot' then
        return actionScreenshot(adminSrc, target)
    elseif action == 'freeze' then
        return actionFreeze(adminSrc, target, true)
    elseif action == 'unfreeze' then
        return actionFreeze(adminSrc, target, false)
    elseif action == 'spectate' then
        return actionSpectate(adminSrc, target)
    elseif action == 'bypass' then
        local token = AC_Bypass.Grant(target, tonumber(body.duration) or AC_Config.bypass.defaultDurationSeconds,
            'admin_' .. adminName, adminName)
        if AC_Evidence then
            AC_Evidence.AdminLog(adminName, 'granted bypass',
                string.format('%s for %ss', tostring(GetPlayerName(target)), tostring(body.duration or 10)))
        end
        return token ~= nil
    elseif action == 'unban' then
        local banId = tostring(body.banId or '')
        AC_BanVault.Unban(banId)
        if AC_Evidence then
            AC_Evidence.AdminLog(adminName, 'unbanned ' .. banId, 'via dashboard')
        end
        return true
    elseif action == 'reset_score' then
        if target and GetPlayerName(target) then
            AC_SetScore(target, 0)
            if AC_Evidence then
                AC_Evidence.AdminLog(adminName, 'reset score', tostring(GetPlayerName(target)))
            end
            return true
        end
        return false, 'player not found'
    end

    return false, 'unknown action: ' .. action
end

-----------------------------------------------------------------------------
-- PROTECTED EVENTS
-----------------------------------------------------------------------------

AC_Admin.init = function()
    AC_Transport.Register('admin_open', function(src)
        if not AC_IsAdmin(src) then
            TriggerClientEvent('101hub:ac:adminToast', src, {
                kind = 'error',
                message = 'You do not have the 101hub.admin ACE permission.',
            })
            return
        end
        pushData(src)
    end)

    AC_Transport.Register('admin_refresh', function(src)
        if AC_IsAdmin(src) then
            pushData(src)
        end
    end)

    AC_Transport.Register('admin_action', function(src, body)
        if not AC_IsAdmin(src) then
            -- A non-admin reaching a signed admin action is an attack on the
            -- panel, not a mistake.
            AC_AddScore(src, AC_Config.scores.weights.impossible, 'admin.unauthorised_action',
                tostring(type(body) == 'table' and body.action or 'unknown'))
            return
        end

        local ok, errorMessage = handleAdminAction(src, body)
        if not ok and errorMessage then
            TriggerClientEvent('101hub:ac:adminToast', src, { kind = 'error', message = errorMessage })
        else
            pushData(src)
        end
    end)

    AC_Transport.Register('admin_bans', function(src, body)
        if not AC_IsAdmin(src) then
            return
        end
        local search = type(body) == 'table' and tostring(body.search or '') or ''
        TriggerClientEvent('101hub:ac:adminBans', src, AC_BanVault.Search(search))
    end)
end

-----------------------------------------------------------------------------
-- DASHBOARD PUSH LOOP
-----------------------------------------------------------------------------

CreateThread(function()
    while true do
        Wait(AC_Config.admin.refreshMs or 2000)
        if AC_Config.enabled then
            for _, playerSrc in ipairs(GetPlayers()) do
                local src = tonumber(playerSrc)
                if AC_IsAdmin(src) then
                    pushData(src)
                end
            end
        end
    end
end)

-----------------------------------------------------------------------------
-- COMMANDS
-----------------------------------------------------------------------------

local function reply(src, message)
    if src == 0 then
        print('[101 Hub] ' .. message)
    else
        TriggerClientEvent('chat:addMessage', src, {
            color = { 255, 68, 68 },
            args = { '101 Hub', message },
        })
    end
end

local function splitCommand(raw)
    local parts = {}
    for token in string.gmatch(raw or '', '[^%s]+') do
        parts[#parts + 1] = token
    end
    return parts
end

RegisterCommand(AC_Config.admin.command, function(src, args, raw)
    if not authorise(src) then
        deny(src)
        return
    end

    local command = string.lower(args[1] or 'help')

    if command == 'ban' then
        local target = tonumber(args[2])
        local duration = tonumber(args[3]) or 0
        local reason = table.concat(args, ' ', 4)
        if reason == '' then
            reason = 'Banned by admin'
        end
        if not target then
            reply(src, 'usage: /' .. AC_Config.admin.command .. ' ban [id] [seconds|0] [reason]')
            return
        end
        local ok = actionBan(src, target, duration, reason)
        reply(src, ok and ('banned ' .. tostring(target)) or 'player not found')

    elseif command == 'kick' then
        local target = tonumber(args[2])
        local reason = table.concat(args, ' ', 3)
        if not target then
            reply(src, 'usage: /' .. AC_Config.admin.command .. ' kick [id] [reason]')
            return
        end
        actionKick(src, target, reason)
        reply(src, 'kicked ' .. tostring(target))

    elseif command == 'unban' then
        local banId = args[2]
        if not banId then
            reply(src, 'usage: /' .. AC_Config.admin.command .. ' unban [banid]')
            return
        end
        AC_BanVault.Unban(banId)
        reply(src, 'unbanned ' .. banId)

    elseif command == 'score' then
        local target = tonumber(args[2])
        if not target then
            reply(src, 'usage: /' .. AC_Config.admin.command .. ' score [id]')
            return
        end
        local baseline = AC_Baseline[target]
        if not baseline then
            reply(src, 'no baseline for ' .. tostring(target))
            return
        end
        reply(src, string.format('%s: score %d, %d violations, calibrating=%s',
            tostring(GetPlayerName(target)), baseline.confidenceScore,
            #baseline.violations, tostring(baseline.calibrating)))

    elseif command == 'bypass' then
        local target = tonumber(args[2])
        local seconds = tonumber(args[3]) or AC_Config.bypass.defaultDurationSeconds
        local reason = table.concat(args, ' ', 4)
        if not target then
            reply(src, 'usage: /' .. AC_Config.admin.command .. ' bypass [id] [seconds] [reason]')
            return
        end
        local token = AC_Bypass.Grant(target, seconds, reason ~= '' and reason or 'admin command',
            src == 0 and 'console' or (GetPlayerName(src) or 'admin'))
        reply(src, token and ('bypass granted for ' .. tostring(seconds) .. 's') or 'failed')

    elseif command == 'screenshot' then
        local target = tonumber(args[2])
        if not target then
            reply(src, 'usage: /' .. AC_Config.admin.command .. ' screenshot [id]')
            return
        end
        actionScreenshot(src == 0 and 0 or src, target)
        reply(src, 'screenshot requested')

    elseif command == 'players' then
        local rows = select(1, playerRows())
        reply(src, string.format('%d players online', #rows))
        for _, row in ipairs(rows) do
            reply(src, string.format('[%d] %s score=%d bypass=%s',
                row.id, row.name, row.score, tostring(row.bypassed)))
        end

    elseif command == 'feed' then
        for index, entry in ipairs(AC_Behavioral.feed) do
            if index > 10 then
                break
            end
            reply(src, string.format('%s [%s] %s +%d -> %d',
                entry.name, tostring(entry.src), entry.category, entry.points, entry.score))
        end

    elseif command == 'reload' then
        local count = AC_BanVault.RefreshCache()
        AC_Bypass.Clear()
        reply(src, string.format('reloaded: %d active bans cached, bypasses cleared', count))

    elseif command == 'status' then
        local layers = layerStatus()
        reply(src, string.format('101 Hub | %d sessions | %d bans',
            AC_Transport.SessionCount(), AC_BanVault.Count()))
        for _, layer in ipairs(layers) do
            reply(src, string.format('%s %s (%s)', layer.ok and 'OK ' or 'ERR', layer.name, layer.detail))
        end

    else
        reply(src, 'commands: ban, kick, unban, score, bypass, screenshot, players, feed, reload, status')
    end
end, true)

-- Console-only alias so staff can type `101hub status` from the server console.
RegisterCommand('101hub_status', function(src)
    if src ~= 0 then
        deny(src)
        return
    end
    ExecuteCommand(AC_Config.admin.command .. ' status')
end, true)

-----------------------------------------------------------------------------
-- CLEANUP
-----------------------------------------------------------------------------

AddEventHandler('playerDropped', function()
    AC_Admin.spawnAt[source] = nil
end)
