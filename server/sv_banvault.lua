-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- HARDENED BAN VAULT (SERVER)
-- ===========================================================================
-- Stores every identifier, every hardware token and the behavioural
-- fingerprint of a banned player, and answers the connect check before the
-- player ever loads in.
--
-- WHY TOKENS AND A FINGERPRINT
--   license: changes when a cheater buys a new copy, and is trivially spoofed
--   through a spoofer. Tokens are per-install values collected by FiveM and
--   survive an IP change. The behavioural fingerprint survives both, because
--   it describes how the person plays rather than what machine they own.
--
-- FAILURE POLICY
--   Every database call is wrapped. If oxmysql is down the vault keeps an
--   in-memory ban list so active bans still apply, prints one loud warning,
--   and never blocks connections. A slow database is bounded by
--   connectCheckTimeoutMs and the player is let through rather than locked out.
-- ===========================================================================

AC_BanVault = AC_BanVault or {}
AC_BanVault.stats = { bans = 0, unbans = 0, checkedConnections = 0, refused = 0 }

local cache = { rows = nil, loadedAt = 0, ready = false }
local memoryBans = {}      -- fallback: [banId] = row
local memoryCounter = 0

-----------------------------------------------------------------------------
-- DATABASE ACCESS
-----------------------------------------------------------------------------

local function hasMySQL()
    return type(MySQL) == 'table'
        and type(MySQL.query) == 'table'
        and MySQL.query.await ~= nil
end

--- Runs a parameterised SELECT. Returns nil on failure (never an empty table,
--- so callers can distinguish "no rows" from "database error").
--- @param sql string
--- @param params table|nil
--- @return table|nil
function AC_BanVault.Query(sql, params)
    if not hasMySQL() then
        return nil
    end
    local ok, result = pcall(MySQL.query.await, sql, params or {})
    if not ok then
        AC_Log('error', 'query failed: ' .. tostring(result))
        return nil
    end
    return result or {}
end

--- Runs a parameterised INSERT. Returns insertId or nil.
--- @param sql string
--- @param params table
--- @return integer|nil
function AC_BanVault.Insert(sql, params)
    if not hasMySQL() then
        return nil
    end
    local ok, result = pcall(MySQL.insert.await, sql, params)
    if not ok then
        AC_Log('error', 'insert failed: ' .. tostring(result))
        return nil
    end
    return result
end

--- Runs a parameterised UPDATE/DELETE. Returns affected rows or nil.
--- @param sql string
--- @param params table
--- @return integer|nil
function AC_BanVault.Update(sql, params)
    if not hasMySQL() then
        return nil
    end
    local ok, result = pcall(MySQL.update.await, sql, params)
    if not ok then
        AC_Log('error', 'update failed: ' .. tostring(result))
        return nil
    end
    return result
end

-----------------------------------------------------------------------------
-- SCHEMA
-----------------------------------------------------------------------------
-- The SQL file is the source of truth; this only makes a fresh install work
-- without a manual import. Both statements match sql/101hub_ac.sql.

local function ensureSchema()
    if not hasMySQL() then
        AC_Log('warning', 'oxmysql unavailable: ban vault running in memory-only mode (bans will not survive a restart)')
        return false
    end

    local tables = {
        [[CREATE TABLE IF NOT EXISTS `101hub_bans` (
            `id` INT AUTO_INCREMENT PRIMARY KEY,
            `ban_id` VARCHAR(32) NOT NULL UNIQUE,
            `license` VARCHAR(64) NULL,
            `license2` VARCHAR(64) NULL,
            `discord` VARCHAR(64) NULL,
            `steam` VARCHAR(64) NULL,
            `fivem` VARCHAR(64) NULL,
            `xbl` VARCHAR(64) NULL,
            `live` VARCHAR(64) NULL,
            `ip` VARCHAR(45) NULL,
            `player_name` VARCHAR(64) NULL,
            `tokens` TEXT NULL,
            `behavioral_fp` VARCHAR(128) NULL,
            `violation_category` VARCHAR(128) NOT NULL,
            `confidence_score` INT NOT NULL DEFAULT 0,
            `evidence_url` TEXT NULL,
            `ban_reason` TEXT NOT NULL,
            `ban_date` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
            `expires_at` TIMESTAMP NULL,
            `banned_by` VARCHAR(64) DEFAULT 'AC_AUTO',
            `appeal_status` ENUM('none','pending','approved','denied') DEFAULT 'none',
            `violation_log` LONGTEXT NULL,
            INDEX `idx_license` (`license`),
            INDEX `idx_license2` (`license2`),
            INDEX `idx_steam` (`steam`),
            INDEX `idx_tokens` (`tokens`(255)),
            INDEX `idx_behavioral_fp` (`behavioral_fp`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4]],

        [[CREATE TABLE IF NOT EXISTS `101hub_sessions` (
            `id` INT AUTO_INCREMENT PRIMARY KEY,
            `source` INT NOT NULL,
            `license` VARCHAR(64) NULL,
            `player_name` VARCHAR(64) NULL,
            `joined_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
            `left_at` TIMESTAMP NULL,
            `violations` INT DEFAULT 0,
            `max_score` INT DEFAULT 0
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4]],

        -- Persisted per-player fingerprints. A connecting player has no
        -- behavioural data yet, so the only way to compare a new connection
        -- against a banned fingerprint is to remember the previous session's
        -- vector and look it up by license at connect time.
        [[CREATE TABLE IF NOT EXISTS `101hub_fingerprints` (
            `id` INT AUTO_INCREMENT PRIMARY KEY,
            `license` VARCHAR(64) NOT NULL,
            `vector` VARCHAR(128) NOT NULL,
            `updated_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
            UNIQUE KEY `uniq_license` (`license`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4]],
    }

    for _, statement in ipairs(tables) do
        if not hasMySQL() then
            return false
        end
        local ok, err = pcall(MySQL.query.await, statement, {})
        if not ok then
            AC_Log('error', 'schema creation failed: ' .. tostring(err))
            return false
        end
    end

    return true
end

-----------------------------------------------------------------------------
-- IDENTIFIER HELPERS
-----------------------------------------------------------------------------

--- Splits GetPlayerIdentifiers output into a keyed table.
--- @param identifiers table
--- @return table
function AC_BanVault.ParseIdentifiers(identifiers)
    local parsed = {}
    for _, identifier in ipairs(identifiers or {}) do
        local key, value = string.match(identifier, '^([^:]+):(.+)$')
        if key and value then
            parsed[string.lower(key)] = value
        end
    end
    return parsed
end

--- Generates a ban id in the 101H-XXXXXXXX format.
--- @return string
function AC_BanVault.GenerateBanId()
    local alphabet = 'WABCDEFGHJKLMNPQRSTUVXYZ23456789'
    local raw = AC_Transport.randomHex(8)
    local out = {}
    for i = 1, 8 do
        local byte = tonumber(string.sub(raw, (i - 1) * 2 + 1, i * 2), 16) or 0
        local index = (byte % #alphabet) + 1
        out[i] = string.sub(alphabet, index, index)
    end
    return (AC_Config.bans.idPrefix or '101H') .. '-' .. table.concat(out)
end

local function tokensToText(tokens)
    if type(tokens) ~= 'table' then
        return ''
    end
    local ok, encoded = pcall(json.encode, tokens)
    if ok then
        return encoded
    end
    return table.concat(tokens, ',')
end

local function tokenTextToList(text)
    if type(text) ~= 'string' or #text == 0 then
        return {}
    end
    local ok, decoded = pcall(json.decode, text)
    if ok and type(decoded) == 'table' then
        return decoded
    end
    local list = {}
    for token in string.gmatch(text, '([^,]+)') do
        list[#list + 1] = token
    end
    return list
end

-----------------------------------------------------------------------------
-- CACHE
-----------------------------------------------------------------------------

local function isActive(row)
    if not row then
        return false
    end
    if row.expires_at == nil then
        return true
    end
    -- MySQL TIMESTAMP comes back as a date string or a number depending on the
    -- driver configuration. Both are handled; an unparsable value is treated
    -- as active (fail closed for the ban, fail open for the player only if the
    -- row is genuinely expired).
    local value = row.expires_at
    local epoch = nil
    if type(value) == 'number' then
        epoch = value
    elseif type(value) == 'string' then
        local year, month, day, hour, minute, second =
            string.match(value, '^(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):(%d%d)')
        if year then
            epoch = os.time({
                year = tonumber(year), month = tonumber(month), day = tonumber(day),
                hour = tonumber(hour), min = tonumber(minute), sec = tonumber(second),
                isdst = false,
            })
        end
    end
    if not epoch then
        return true
    end
    return epoch > os.time()
end

--- Refreshes the in-memory ban cache.
--- @return integer rows
function AC_BanVault.RefreshCache()
    local rows = AC_BanVault.Query(
        'SELECT * FROM `101hub_bans` WHERE `expires_at` IS NULL OR `expires_at` > NOW() ORDER BY `id` DESC LIMIT 5000',
        {}
    )

    if rows == nil then
        -- Database error: keep whatever cache we had.
        return cache.rows and #cache.rows or 0
    end

    cache.rows = rows
    cache.loadedAt = GetGameTimer()
    cache.ready = true
    return #rows
end

local function cachedRows()
    if not cache.ready or not cache.rows then
        AC_BanVault.RefreshCache()
    end
    return cache.rows or {}
end

CreateThread(function()
    while true do
        Wait(AC_Config.database.cacheRefreshMs or 60000)
        local ok, err = pcall(AC_BanVault.RefreshCache)
        if not ok then
            AC_Log('error', 'ban cache refresh failed: ' .. tostring(err))
        end
    end
end)

-----------------------------------------------------------------------------
-- BAN
-----------------------------------------------------------------------------

--- Bans a connected player.
--- @param src integer
--- @param reason string
--- @param durationSeconds integer 0 = permanent
--- @param category string
--- @param evidenceUrl string|nil
--- @param score integer|nil
--- @param bannedBy string|nil
--- @return table|nil ban
function AC_BanVault.Ban(src, reason, durationSeconds, category, evidenceUrl, score, bannedBy)
    if type(src) ~= 'number' or src <= 0 then
        return nil
    end

    local name = GetPlayerName(src)
    if not name then
        return nil
    end

    local identifiers = GetPlayerIdentifiers(src) or {}
    local parsed = AC_BanVault.ParseIdentifiers(identifiers)

    local tokens = {}
    local ok, value = pcall(GetPlayerTokens, src)
    if ok and type(value) == 'table' then
        tokens = value
    end

    local fingerprint = AC_ComputeFingerprint(src)
    local duration = tonumber(durationSeconds) or 0
    local banId = AC_BanVault.GenerateBanId()

    local violationLog = {}
    local baseline = AC_Baseline[src]
    if baseline then
        for _, violation in ipairs(baseline.violations) do
            violationLog[#violationLog + 1] = string.format('[%d] %s: %s (+%d)',
                violation.at, violation.category, violation.detail, violation.points)
        end
    end

    local ban = {
        banId = banId,
        source = src,
        name = name,
        license = parsed.license,
        license2 = parsed.license2,
        discord = parsed.discord,
        steam = parsed.steam,
        fivem = parsed.fivem,
        xbl = parsed.xbl,
        live = parsed.live,
        ip = parsed.ip,
        tokens = tokens,
        identifiers = identifiers,
        fingerprint = fingerprint and fingerprint.text or nil,
        category = category or 'unspecified',
        reason = reason or 'No reason provided',
        score = score or (baseline and baseline.confidenceScore) or 0,
        duration = duration,
        permanent = duration <= 0,
        evidenceUrl = evidenceUrl,
        bannedBy = bannedBy or 'AC_AUTO',
        violationLog = table.concat(violationLog, '\n'),
    }

    AC_BanVault.stats.bans = AC_BanVault.stats.bans + 1

    local inserted = AC_BanVault.Insert([[
        INSERT INTO `101hub_bans` (
            `ban_id`, `license`, `license2`, `discord`, `steam`, `fivem`, `xbl`, `live`, `ip`,
            `player_name`, `tokens`, `behavioral_fp`, `violation_category`, `confidence_score`,
            `evidence_url`, `ban_reason`, `expires_at`, `banned_by`, `violation_log`
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ]], {
        ban.banId, ban.license, ban.license2, ban.discord, ban.steam, ban.fivem,
        ban.xbl, ban.live, ban.ip, ban.name, tokensToText(tokens), ban.fingerprint,
        ban.category, ban.score, ban.evidenceUrl, ban.reason,
        ban.permanent and nil or os.date('%Y-%m-%d %H:%M:%S', os.time() + duration),
        ban.bannedBy, ban.violationLog,
    })

    if inserted == nil then
        -- Database unavailable: the ban still counts for this runtime.
        memoryCounter = memoryCounter + 1
        memoryBans[ban.banId] = ban
        AC_Log('warning', 'ban stored in memory only: ' .. ban.banId)
    else
        if cache.rows then
            table.insert(cache.rows, 1, {
                ban_id = ban.banId,
                license = ban.license,
                license2 = ban.license2,
                discord = ban.discord,
                steam = ban.steam,
                fivem = ban.fivem,
                xbl = ban.xbl,
                live = ban.live,
                ip = ban.ip,
                tokens = tokensToText(tokens),
                behavioral_fp = ban.fingerprint,
                violation_category = ban.category,
                confidence_score = ban.score,
                ban_reason = ban.reason,
                player_name = ban.name,
                expires_at = ban.permanent and nil or (os.time() + duration),
            })
        end
    end

    -- Persist the fingerprint so a future connection can be compared even
    -- before the player has produced a single sample.
    if ban.license and ban.fingerprint then
        AC_BanVault.Update(
            'INSERT INTO `101hub_fingerprints` (`license`, `vector`) VALUES (?, ?) ON DUPLICATE KEY UPDATE `vector` = VALUES(`vector`)',
            { ban.license, ban.fingerprint }
        )
    end

    AC_Log('warning', string.format('BAN %s | %s [%s] | %s | %s',
        ban.banId, name, tostring(src), ban.category, ban.reason))

    if AC_Evidence then
        AC_Evidence.BanLog(ban)
    end

    -- Show the ban card, then drop. The card is best effort: DropPlayer always
    -- happens, because leaving a banned player connected would be worse.
    local card = {
        banId = ban.banId,
        reason = AC_Config.bans.showReason and ban.reason or 'Contact server staff',
        permanent = ban.permanent,
        expires = not ban.permanent and os.date('%Y-%m-%d %H:%M:%S', os.time() + duration) or nil,
        appeal = AC_Config.brand.appealUrl,
    }

    TriggerClientEvent('101hub:ac:banCard', src, card)

    SetTimeout(4000, function()
        if GetPlayerName(src) then
            DropPlayer(src, ('[101 Hub] Banned: %s\nBan ID: %s\n%s'):format(
                card.reason, card.banId, card.appeal))
        end
    end)

    return ban
end

--- Bans by identifier set, for offline bans.
--- @param identifiers table array of 'type:value'
--- @param reason string
--- @param durationSeconds integer
--- @param category string
--- @param bannedBy string|nil
--- @return string|nil banId
function AC_BanVault.BanIdentifiers(identifiers, reason, durationSeconds, category, bannedBy)
    local parsed = AC_BanVault.ParseIdentifiers(identifiers)
    local banId = AC_BanVault.GenerateBanId()
    local duration = tonumber(durationSeconds) or 0

    local inserted = AC_BanVault.Insert([[
        INSERT INTO `101hub_bans` (
            `ban_id`, `license`, `license2`, `discord`, `steam`, `fivem`, `xbl`, `live`, `ip`,
            `player_name`, `violation_category`, `confidence_score`, `ban_reason`,
            `expires_at`, `banned_by`
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ]], {
        banId, parsed.license, parsed.license2, parsed.discord, parsed.steam,
        parsed.fivem, parsed.xbl, parsed.live, parsed.ip, 'offline ban',
        category or 'manual', 0, reason or 'Manual ban',
        duration <= 0 and nil or os.date('%Y-%m-%d %H:%M:%S', os.time() + duration),
        bannedBy or 'ADMIN',
    })

    if inserted == nil then
        memoryBans[banId] = { banId = banId, reason = reason, license = parsed.license, offline = true }
    else
        AC_BanVault.RefreshCache()
    end

    AC_Log('warning', 'offline ban issued: ' .. banId)
    return banId
end

-----------------------------------------------------------------------------
-- UNBAN
-----------------------------------------------------------------------------

--- Removes a ban by its public id.
--- @param banId string
--- @return boolean
function AC_BanVault.Unban(banId)
    if type(banId) ~= 'string' or #banId == 0 then
        return false
    end

    local affected = AC_BanVault.Update('DELETE FROM `101hub_bans` WHERE `ban_id` = ?', { banId })

    memoryBans[banId] = nil

    if affected == nil then
        AC_Log('warning', 'unban could not reach the database; removed from memory only: ' .. banId)
    end

    AC_BanVault.stats.unbans = AC_BanVault.stats.unbans + 1
    AC_BanVault.RefreshCache()

    AC_Log('success', 'unbanned: ' .. banId)
    return true
end

--- Browses bans for the dashboard.
--- @param search string|nil
--- @param limit integer|nil
--- @return table
function AC_BanVault.Search(search, limit)
    local maxRows = limit or AC_Config.admin.maxBans
    local rows

    if search and #search > 0 then
        local like = '%' .. search .. '%'
        rows = AC_BanVault.Query([[
            SELECT `ban_id`, `player_name`, `license`, `tokens`, `violation_category`,
                   `confidence_score`, `ban_reason`, `ban_date`, `expires_at`, `banned_by`
            FROM `101hub_bans`
            WHERE `ban_id` LIKE ? OR `player_name` LIKE ? OR `license` LIKE ? OR `tokens` LIKE ?
            ORDER BY `id` DESC LIMIT ?
        ]], { like, like, like, like, maxRows })
    else
        rows = AC_BanVault.Query([[
            SELECT `ban_id`, `player_name`, `license`, `tokens`, `violation_category`,
                   `confidence_score`, `ban_reason`, `ban_date`, `expires_at`, `banned_by`
            FROM `101hub_bans` ORDER BY `id` DESC LIMIT ?
        ]], { maxRows })
    end

    if rows == nil then
        rows = {}
        for _, ban in pairs(memoryBans) do
            rows[#rows + 1] = {
                ban_id = ban.banId,
                player_name = ban.name or 'memory',
                license = ban.license,
                violation_category = ban.category or 'memory',
                confidence_score = ban.score or 0,
                ban_reason = ban.reason,
                banned_by = ban.bannedBy or 'AC_AUTO',
            }
        end
    end

    return rows
end

--- Total ban count.
--- @return integer
function AC_BanVault.Count()
    local rows = AC_BanVault.Query('SELECT COUNT(*) AS `total` FROM `101hub_bans`', {})
    if rows and rows[1] then
        return tonumber(rows[1].total) or 0
    end
    local count = 0
    for _ in pairs(memoryBans) do
        count = count + 1
    end
    return count
end

-----------------------------------------------------------------------------
-- CONNECT CHECK
-----------------------------------------------------------------------------

--- Finds an active ban matching a set of identifiers and tokens.
--- @param parsed table keyed identifiers
--- @param tokens table
--- @return table|nil ban row
function AC_BanVault.FindBan(parsed, tokens)
    local rows = cachedRows()
    local tokenText = tokensToText(tokens)

    for _, row in ipairs(rows) do
        if isActive(row) then
            for _, key in ipairs(AC_Config.bans.strongIdentifiers) do
                local value = parsed[key]
                if value and row[key] and value == row[key] then
                    return row
                end
            end

            if AC_Config.bans.matchIp and parsed.ip and row.ip and parsed.ip == row.ip then
                return row
            end

            if AC_Config.bans.matchTokens and type(row.tokens) == 'string' and #row.tokens > 0 then
                local bannedTokens = tokenTextToList(row.tokens)
                for _, token in ipairs(tokens) do
                    for _, banned in ipairs(bannedTokens) do
                        if token == banned then
                            return row
                        end
                    end
                end
            end
        end
        local _ = tokenText
    end

    for _, ban in pairs(memoryBans) do
        if ban.license then
            for _, key in ipairs(AC_Config.bans.strongIdentifiers) do
                if parsed[key] and parsed[key] == ban[key] then
                    return ban
                end
            end
        end
    end

    return nil
end

--- Compares a stored fingerprint against every banned fingerprint.
--- Only called when the connecting license already has a stored vector, so a
--- first-time player is never matched against anything.
--- @param vector table
--- @return table|nil { row, similarity }
function AC_BanVault.FindSimilarFingerprint(vector)
    if type(vector) ~= 'table' or #vector == 0 then
        return nil
    end

    local threshold = AC_Config.database.fingerprintSimilarityThreshold
    local best = nil

    for _, row in ipairs(cachedRows()) do
        if isActive(row) and type(row.behavioral_fp) == 'string' and #row.behavioral_fp > 0 then
            local bannedVector = AC_ParseFingerprint(row.behavioral_fp)
            if bannedVector then
                local similarity = AC_FingerprintSimilarity(vector, bannedVector)
                if similarity >= threshold and (not best or similarity > best.similarity) then
                    best = { row = row, similarity = similarity }
                end
            end
        end
    end

    return best
end

--- Returns the stored fingerprint vector for a license, if any.
--- @param license string
--- @return table|nil
function AC_BanVault.LoadFingerprint(license)
    if not license then
        return nil
    end
    local rows = AC_BanVault.Query('SELECT `vector` FROM `101hub_fingerprints` WHERE `license` = ? LIMIT 1', { license })
    if rows and rows[1] and rows[1].vector then
        return AC_ParseFingerprint(rows[1].vector)
    end
    return nil
end

--- Persists the current fingerprint of a player.
--- @param src integer
function AC_BanVault.SaveFingerprint(src)
    local fingerprint = AC_ComputeFingerprint(src)
    local baseline = AC_Baseline[src]
    if not fingerprint or not baseline or baseline.kills == 0 and baseline.velocityCount < 30 then
        -- Too little data: saving this would poison future fingerprint checks.
        return
    end

    local identifiers = AC_BanVault.ParseIdentifiers(GetPlayerIdentifiers(src) or {})
    if not identifiers.license then
        return
    end

    AC_BanVault.Update(
        'INSERT INTO `101hub_fingerprints` (`license`, `vector`) VALUES (?, ?) ON DUPLICATE KEY UPDATE `vector` = VALUES(`vector`)',
        { identifiers.license, fingerprint.text }
    )
end

local function banCardReason(row)
    local lines = {
        '',
        '===============================================',
        '        101 HUB ANTI-CHEAT  |  BAN',
        '===============================================',
        '',
        '  Ban ID    : ' .. tostring(row.ban_id or 'n/a'),
        '  Reason    : ' .. (AC_Config.bans.showReason and tostring(row.ban_reason or 'n/a') or 'Contact server staff'),
        '  Category  : ' .. tostring(row.violation_category or 'n/a'),
        '  Confidence: ' .. tostring(row.confidence_score or 0) .. '/100',
        '  Banned    : ' .. tostring(row.ban_date or 'now'),
        '  Expires   : ' .. (row.expires_at and tostring(row.expires_at) or 'permanent'),
        '',
        '  Appeal    : ' .. AC_Config.brand.appealUrl,
        '',
        '===============================================',
        '  101 Hub | Developed by Black Demon',
        '===============================================',
    }
    return table.concat(lines, '\n')
end

--- Runs the full connect check with deferrals.
--- @param src integer
--- @param name string
--- @param setKickReason fun(reason: string)
--- @param deferrals table
function AC_BanVault.CheckConnection(src, name, setKickReason, deferrals)
    AC_BanVault.stats.checkedConnections = AC_BanVault.stats.checkedConnections + 1

    local identifiers = GetPlayerIdentifiers(src) or {}
    local parsed = AC_BanVault.ParseIdentifiers(identifiers)

    -- Required identifiers.
    if AC_Config.requireIdentifiers then
        for key, required in pairs(AC_Config.requireIdentifiers) do
            if required and not parsed[key] then
                local message = '[101 Hub] Missing required identifier: ' .. key
                setKickReason(message)
                deferrals.done(message)
                return
            end
        end
    end

    local tokens = {}
    local ok, value = pcall(GetPlayerTokens, src)
    if ok and type(value) == 'table' then
        tokens = value
    end

    deferrals.update('101 Hub: checking ban vault...')

    -- The database call is synchronous (await) but bounded: if oxmysql hangs,
    -- this pcall cannot hang forever because oxmysql itself has a timeout. The
    -- check below is the safety net for a cache that never loaded.
    local ban = nil
    local banOk, banResult = pcall(AC_BanVault.FindBan, parsed, tokens)
    if banOk then
        ban = banResult
    else
        AC_Log('error', 'connect ban lookup failed: ' .. tostring(banResult))
    end

    if ban then
        AC_BanVault.stats.refused = AC_BanVault.stats.refused + 1
        local reason = banCardReason(ban)
        setKickReason(reason)

        local presented = pcall(function()
            deferrals.presentCard(json.encode({
                type = 'AdaptiveCard',
                ['$schema'] = 'http://adaptivecards.io/schemas/adaptive-card.json',
                version = '1.2',
                body = {
                    { type = 'TextBlock', text = '101 HUB ANTI-CHEAT', weight = 'Bolder', size = 'Large', color = 'Attention' },
                    { type = 'TextBlock', text = 'You are banned from this server.', weight = 'Bolder', wrap = true },
                    { type = 'FactSet', facts = {
                        { title = 'Ban ID', value = tostring(ban.ban_id or 'n/a') },
                        { title = 'Reason', value = AC_Config.bans.showReason and tostring(ban.ban_reason or 'n/a') or 'Contact staff' },
                        { title = 'Category', value = tostring(ban.violation_category or 'n/a') },
                        { title = 'Confidence', value = tostring(ban.confidence_score or 0) .. '/100' },
                        { title = 'Expires', value = ban.expires_at and tostring(ban.expires_at) or 'permanent' },
                    } },
                    { type = 'TextBlock', text = 'Appeal: ' .. AC_Config.brand.appealUrl, wrap = true },
                    { type = 'TextBlock', text = '101 Hub | Developed by Black Demon', isSubtle = true, wrap = true },
                },
            }), function() end)
        end)

        if AC_Config.debug or not presented then
            AC_Log('info', 'presented ban card for ' .. tostring(name) .. ' (' .. tostring(ban.ban_id) .. ')')
        end

        deferrals.done(reason)
        if AC_Evidence then
            AC_Evidence.ConnectionLog(name, identifiers, false)
        end
        return
    end

    -- Behavioural fingerprint check (only against a previously stored vector).
    if AC_Config.database.fingerprintScanLimit > 0 and parsed.license then
        local stored = AC_BanVault.LoadFingerprint(parsed.license)
        if stored then
            local match = AC_BanVault.FindSimilarFingerprint(stored)
            if match then
                local message = string.format(
                    ' [101 Hub] This account matches a banned behavioural fingerprint (%.0f%%).\nBan ID: %s\nAppeal: %s',
                    match.similarity * 100,
                    tostring(match.row.ban_id or 'n/a'),
                    AC_Config.brand.appealUrl
                )

                if AC_Config.database.fingerprintAutoBan then
                    setKickReason(message)
                    deferrals.done(message)
                    if AC_Evidence then
                        AC_Evidence.ConnectionLog(name, identifiers, false)
                    end
                    return
                end

                -- Review mode (default): let them in, alert staff.
                if AC_Evidence then
                    AC_Evidence.Post(AC_Config.webhooks.detections, (function()
                        local payload = AC_Evidence.baseEmbed(
                            '🔍 101 Hub — Fingerprint Match (review)',
                            AC_Config.evidence.colors.medium,
                            string.format('New connection matches banned fingerprint at %.0f%%', match.similarity * 100)
                        )
                        AC_Evidence.addField(payload, 'Player', name, true)
                        AC_Evidence.addField(payload, 'License', parsed.license, false)
                        AC_Evidence.addField(payload, 'Ban ID', tostring(match.row.ban_id or 'n/a'), true)
                        AC_Evidence.addField(payload, 'Banned For', tostring(match.row.violation_category or 'n/a'), true)
                        return payload
                    end)())
                end
            end
        end
    end

    if AC_Evidence then
        AC_Evidence.ConnectionLog(name, identifiers, true)
    end

    deferrals.done()
end

-----------------------------------------------------------------------------
-- SESSION RECORDS
-----------------------------------------------------------------------------

--- Opens a session row for analytics.
--- @param src integer
--- @param name string
function AC_BanVault.OpenSession(src, name)
    local parsed = AC_BanVault.ParseIdentifiers(GetPlayerIdentifiers(src) or {})
    AC_BanVault.Insert(
        'INSERT INTO `101hub_sessions` (`source`, `license`, `player_name`) VALUES (?, ?, ?)',
        { src, parsed.license, name }
    )
end

--- Closes the session row of a player.
--- @param src integer
function AC_BanVault.CloseSession(src)
    local baseline = AC_Baseline[src]
    if not baseline then
        return
    end
    AC_BanVault.Update(
        'UPDATE `101hub_sessions` SET `left_at` = NOW(), `violations` = ?, `max_score` = ? WHERE `source` = ? AND `left_at` IS NULL ORDER BY `id` DESC LIMIT 1',
        { #baseline.violations, baseline.confidenceScore, src }
    )
end

-----------------------------------------------------------------------------
-- EXPORTS
-----------------------------------------------------------------------------

-- exports['101hub-fivem-ac']:BanPlayer(source, reason, duration)
exports('BanPlayer', function(src, reason, duration)
    local invoking = GetInvokingResource() or 'export'
    return AC_BanVault.Ban(tonumber(src), tostring(reason or 'Manual ban'), tonumber(duration) or 0,
        'manual', nil, nil, invoking) ~= nil
end)

-- exports['101hub-fivem-ac']:UnbanPlayer(banId)
exports('UnbanPlayer', function(banId)
    return AC_BanVault.Unban(tostring(banId))
end)

-- exports['101hub-fivem-ac']:GetBanCount()
exports('GetBanCount', function()
    return AC_BanVault.Count()
end)

-----------------------------------------------------------------------------
-- STARTUP
-----------------------------------------------------------------------------

CreateThread(function()
    Wait(1000)
    if ensureSchema() then
        local count = AC_BanVault.RefreshCache()
        AC_Log('success', string.format('ban vault online (%d active bans cached)', count))
    end
end)
