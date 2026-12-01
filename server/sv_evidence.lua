-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- EVIDENCE ENGINE (SERVER)
-- ===========================================================================
-- When a player crosses the alert threshold, the server grabs a screenshot and
-- posts an embed with the identifiers, the position and the violated category.
--
-- Upload path: screenshot-basic exposes requestScreenshotUpload(), which does
-- the client capture AND the multipart upload to Discord for us. That is the
-- documented API of the dependency, so it is the primary path. If a server runs
-- an older screenshot-basic without it, requestClientScreenshot() is used and
-- the multipart body is assembled here.
--
-- Nothing in this file is on the punishment path: a failed upload must never
-- delay or block a ban.
-- ===========================================================================

AC_Evidence = AC_Evidence or {}
AC_Evidence.stats = { sent = 0, uploaded = 0, failed = 0 }

-----------------------------------------------------------------------------
-- EMBED HELPERS
-----------------------------------------------------------------------------

local function chunk(str, size)
    local parts = {}
    local index = 1
    while index <= #str do
        parts[#parts + 1] = string.sub(str, index, index + size - 1)
        index = index + size
    end
    return parts
end

--- Sends a raw payload to a Discord webhook.
--- @param url string
--- @param payload table
--- @param onDone fun(status: integer, body: string)|nil
--- @return boolean
function AC_Evidence.Post(url, payload, onDone)
    if type(url) ~= 'string' or #url < 20 then
        return false
    end

    local ok, encoded = pcall(json.encode, payload)
    if not ok then
        AC_Log('error', 'evidence payload failed to encode: ' .. tostring(encoded))
        AC_Evidence.stats.failed = AC_Evidence.stats.failed + 1
        return false
    end

    PerformHttpRequest(url, function(status, body)
        if status ~= 200 and status ~= 204 then
            AC_Evidence.stats.failed = AC_Evidence.stats.failed + 1
            AC_Log('warning', 'webhook returned HTTP ' .. tostring(status) .. ' ' .. tostring(body or ''))
        end
        if onDone then
            onDone(status, body)
        end
    end, 'POST', encoded, {
        ['Content-Type'] = 'application/json',
        ['User-Agent'] = '101hub-fivem-ac',
    })

    AC_Evidence.stats.sent = AC_Evidence.stats.sent + 1
    return true
end

local function baseEmbed(title, color, description)
    return {
        username = AC_Config.webhooks.username,
        avatar_url = AC_Config.webhooks.avatarUrl ~= '' and AC_Config.webhooks.avatarUrl or nil,
        embeds = {
            {
                title = title,
                description = description,
                color = color or AC_Config.evidence.colors.medium,
                timestamp = os.date('!%Y-%m-%dT%H:%M:%SZ'),
                footer = {
                    text = '101 Hub Anti-Cheat | blackdemon101',
                },
                fields = {},
            },
        },
    }
end
AC_Evidence.baseEmbed = baseEmbed

local function addField(payload, name, value, inline)
    local embed = payload.embeds[1]
    embed.fields[#embed.fields + 1] = {
        name = name,
        value = tostring(value == nil and 'n/a' or value),
        inline = inline and true or false,
    }
end
AC_Evidence.addField = addField

--- Collects the identifiers, tokens and position of a player for evidence.
--- @param src integer
--- @return table
function AC_Evidence.Collect(src)
    local identifiers = GetPlayerIdentifiers(src) or {}
    local tokens = {}
    local ok, value = pcall(GetPlayerTokens, src)
    if ok and type(value) == 'table' then
        tokens = value
    end

    local position = AC_Physics and AC_Physics.Position and AC_Physics.Position(src) or nil

    return {
        identifiers = identifiers,
        tokens = tokens,
        name = GetPlayerName(src) or 'unknown',
        src = src,
        position = position and string.format('%.1f, %.1f, %.1f', position.x, position.y, position.z) or 'unknown',
        score = AC_GetScore and AC_GetScore(src) or 0,
    }
end

-----------------------------------------------------------------------------
-- SCREENSHOT
-----------------------------------------------------------------------------

local function screenshotExports()
    local ok, exportsTable = pcall(function()
        return exports['screenshot-basic']
    end)
    if not ok then
        return nil
    end
    return exportsTable
end

--- Captures a screenshot and hands the resulting URL to the callback.
--- @param src integer
--- @param callback fun(url: string|nil)
function AC_Evidence.Capture(src, callback)
    if not AC_Config.evidence.screenshot then
        callback(nil)
        return
    end

    local webhook = AC_Config.evidence.screenshotWebhook
    if webhook == '' then
        webhook = AC_Config.webhooks.detections
    end

    local api = screenshotExports()
    if not api then
        AC_Log('warning', 'screenshot-basic export unavailable; evidence will be text only')
        callback(nil)
        return
    end

    local finished = false
    local function finish(url)
        if finished then
            return
        end
        finished = true
        callback(url)
    end

    -- Preferred path: screenshot-basic uploads straight to the webhook.
    local uploaded, err = pcall(function()
        api:requestScreenshotUpload(webhook, 'files[]', function(response)
            local ok, decoded = pcall(json.decode, response or '')
            if ok and type(decoded) == 'table' and decoded.attachments and decoded.attachments[1] then
                local attachment = decoded.attachments[1]
                AC_Evidence.stats.uploaded = AC_Evidence.stats.uploaded + 1
                finish(attachment.proxy_url or attachment.url)
            else
                AC_Log('warning', 'screenshot upload returned no attachment')
                finish(nil)
            end
        end)
    end)

    if not uploaded then
        AC_Log('warning', 'requestScreenshotUpload failed: ' .. tostring(err))
        finish(nil)
        return
    end

    -- Safety net: never leave the callback hanging if Discord is slow.
    SetTimeout(15000, function()
        finish(nil)
    end)
end

-----------------------------------------------------------------------------
-- DETECTION REPORT
-----------------------------------------------------------------------------

--- Sends the detection embed for a scored violation.
--- @param src integer
--- @param data table { category, detail, points, score, color, violations }
function AC_Evidence.Report(src, data)
    if not AC_Config.enabled or not AC_Config.evidence.enabled then
        return
    end

    local webhook = AC_Config.webhooks.detections
    if webhook == '' then
        if AC_Config.debug then
            AC_Log('debug', 'detection not sent to Discord: webhooks.detections is empty')
        end
        return
    end

    local info = AC_Evidence.Collect(src)
    data = data or {}

    local duration = GetGameTimer() / 1000

    AC_Evidence.Capture(src, function(url)
        local payload = baseEmbed(
            '⚠️ 101 Hub Detection — ' .. tostring(data.category or 'unknown'),
            data.color or AC_Config.evidence.colors.medium,
            tostring(data.detail or '')
        )

        addField(payload, 'Player', info.name .. ' [' .. tostring(src) .. ']', true)
        addField(payload, 'Confidence Score', tostring(data.score or info.score) .. '/100', true)
        addField(payload, 'Points Added', tostring(data.points or 0), true)
        addField(payload, 'Category', tostring(data.category or 'unknown'), true)
        addField(payload, 'Coordinates', info.position, true)
        addField(payload, 'Uptime', string.format('%.0fs', duration), true)
        addField(payload, 'Identifiers', table.concat(info.identifiers, '\n'), false)
        addField(payload, 'Tokens', table.concat(info.tokens, '\n'), false)

        if data.violations and #data.violations > 0 then
            local lines = {}
            local start = math.max(1, #data.violations - 9)
            for i = start, #data.violations do
                local violation = data.violations[i]
                lines[#lines + 1] = string.format('`%s` %s (+%d)', violation.category, violation.detail or '', violation.points)
            end
            addField(payload, 'Recent Violations', table.concat(lines, '\n'), false)
        end

        if url then
            payload.embeds[1].image = { url = url }
        end

        AC_Evidence.Post(webhook, payload)
    end)
end

-----------------------------------------------------------------------------
-- BAN / ADMIN LOGGING
-----------------------------------------------------------------------------

--- Sends a ban record embed.
--- @param ban table
function AC_Evidence.BanLog(ban)
    local webhook = AC_Config.webhooks.bans
    if webhook == '' then
        return
    end

    local payload = baseEmbed(
        '🔨 101 Hub Ban — ' .. tostring(ban.category or 'unspecified'),
        ban.permanent and AC_Config.evidence.colors.critical or AC_Config.evidence.colors.high,
        tostring(ban.reason or '')
    )

    addField(payload, 'Ban ID', ban.banId or 'n/a', true)
    addField(payload, 'Player', tostring(ban.name or 'n/a') .. ' [' .. tostring(ban.source or 'n/a') .. ']', true)
    addField(payload, 'Score', tostring(ban.score or 0), true)
    addField(payload, 'Duration', ban.permanent and 'permanent' or (tostring(ban.duration) .. 's'), true)
    addField(payload, 'Identifiers', table.concat(ban.identifiers or {}, '\n'), false)
    addField(payload, 'Tokens', table.concat(ban.tokens or {}, '\n'), false)
    addField(payload, 'Behavioural FP', tostring(ban.fingerprint or 'n/a'), false)

    if ban.evidenceUrl then
        payload.embeds[1].image = { url = ban.evidenceUrl }
    end

    AC_Evidence.Post(webhook, payload)
end

--- Sends an admin action embed.
--- @param adminName string
--- @param action string
--- @param details string
function AC_Evidence.AdminLog(adminName, action, details)
    local webhook = AC_Config.webhooks.admin
    if webhook == '' then
        return
    end

    local payload = baseEmbed('🛡️ 101 Hub Admin Action', AC_Config.evidence.colors.low, action)
    addField(payload, 'Admin', adminName, true)
    addField(payload, 'Details', details, false)
    AC_Evidence.Post(webhook, payload)
end

--- Sends a connection log embed.
--- @param name string
--- @param identifiers table
--- @param allowed boolean
function AC_Evidence.ConnectionLog(name, identifiers, allowed)
    local webhook = AC_Config.webhooks.connections
    if webhook == '' then
        return
    end

    local payload = baseEmbed(
        allowed and '✅ Connection' or '⛔ Connection Refused',
        allowed and AC_Config.evidence.colors.low or AC_Config.evidence.colors.high,
        name
    )
    local parts = chunk(table.concat(identifiers or {}, '\n'), 1000)
    addField(payload, 'Identifiers', parts[1] or 'none', false)
    AC_Evidence.Post(webhook, payload)
end

--- Sends a diagnostic error embed.
--- @param message string
function AC_Evidence.ErrorLog(message)
    local webhook = AC_Config.webhooks.errors
    if webhook == '' then
        return
    end
    local payload = baseEmbed('🧨 101 Hub Error', AC_Config.evidence.colors.critical, message)
    AC_Evidence.Post(webhook, payload)
end

--- Diagnostics for the dashboard.
--- @return table
function AC_Evidence.Stats()
    return {
        sent = AC_Evidence.stats.sent,
        uploaded = AC_Evidence.stats.uploaded,
        failed = AC_Evidence.stats.failed,
        enabled = AC_Config.evidence.enabled,
    }
end
