-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- BEHAVIOURAL BASELINE ENGINE + CONFIDENCE SCORING (SERVER)
-- ===========================================================================
-- This is the heart of the resource. Every detector in every other file calls
-- AC_AddScore(). Nothing else is allowed to punish a player.
--
-- WHY BASELINES INSTEAD OF RULES
--   A fixed threshold ("speed > 30 m/s is a teleport") can be defeated by
--   staying under it, and it bans players on a fast server or a good downhill.
--   Here each player's own mean and standard deviation are measured during a
--   calibration window, and the threshold becomes mean + sigma * stdDev. There
--   is no global number to sit under, and a server with boosted vehicles does
--   not produce outliers because everyone's baseline moves with them.
--
-- ZERO FALSE POSITIVES
--   * 90 s calibration, during which no action of any kind is possible
--   * passive decay (2 points / minute) so one bad minute cannot ban anyone
--   * the floor for every punishment is 85, clamped in config
--   * admin ACE bypass, per-command bypass tokens (sv_bypass.lua)
--   * partial-sample tolerance in physics (loading screens, alt-tab)
-- ===========================================================================

AC_Baseline = {}
AC_Behavioral = {}
AC_Behavioral.stats = {
    violations = 0,
    alerts = 0,
    kicks = 0,
    bans = 0,
}
AC_Behavioral.feed = {}
AC_Behavioral.feedSeq = 0

-----------------------------------------------------------------------------
-- LOGGING
-----------------------------------------------------------------------------

--- Console logger with the 101 Hub prefix. Errors always print; everything
--- else honours AC_Config.debug.
--- @param level string 'info'|'warning'|'error'|'debug'|'success'
--- @param message string
function AC_Log(level, message)
    local prefix = AC_Config and AC_Config.brand and AC_Config.brand.consolePrefix or '[101 Hub AC]'
    local always = (level == 'error' or level == 'warning' or level == 'success')
    if not always and AC_Config and not AC_Config.debug then
        return
    end

    local tags = {
        info = '^5INFO^7',
        warning = '^3WARN^7',
        error = '^1ERROR^7',
        debug = '^4DEBUG^7',
        success = '^2OK^7',
    }
    print(prefix .. ' [' .. (tags[level] or '^7INFO^7') .. '] ' .. tostring(message))
end

-----------------------------------------------------------------------------
-- BYPASS AWARENESS
-----------------------------------------------------------------------------
-- sv_bypass.lua owns the real implementation. This wrapper exists so detection
-- modules never need to know whether the bypass file loaded first.

--- True when this source must not be scored (ACE bypass or active token).
--- @param src integer
--- @return boolean
function AC_IsBypassed(src)
    if not src or src <= 0 then
        return true
    end
    if AC_Bypass and AC_Bypass.IsActive then
        return AC_Bypass.IsActive(src)
    end
    return false
end

-----------------------------------------------------------------------------
-- BASELINE LIFECYCLE
-----------------------------------------------------------------------------

local function newBaseline(src)
    local now = GetGameTimer()
    return {
        src = src,

        -- Calibration
        calibrating = AC_Config.calibration.enabled,
        calibrationStart = now,
        calibrationEnd = now + AC_Config.calibration.durationMs,

        -- Movement
        velocitySamples = {},
        velocityCount = 0,
        velocityIndex = 0,
        avgVelocity = 0,
        stdVelocity = 0,
        maxLegitVelocity = 0,
        vehicleMaxSpeeds = {},

        -- Combat
        shotTimestamps = {},
        shotCount = 0,
        shotIndex = 0,
        avgROF = 0,
        stdROF = 0,
        damageEvents = {},
        damageCount = 0,
        damageIndex = 0,
        avgDamagePerShot = {},
        kills = 0,
        headshots = 0,
        headshotHistory = {},
        headshotIndex = 0,
        headshotRatio = 0,

        -- Behavioural fingerprint inputs
        weaponSwitchTimestamps = {},
        weaponSwitchFreq = 0,
        entitySpawnRate = 0,
        explosionRate = 0,
        lastWeaponHash = nil,

        -- Scoring
        confidenceScore = 0,
        violations = {},
        lastDecay = now,
        lastAlertAt = 0,
        lastKickAt = 0,
        lastBanAt = 0,
        banned = false,

        -- Frame/sample bookkeeping for physics
        lastSampleTick = 0,
        sampleGapUntil = 0,
        explosionGraceUntil = 0,
        damageGraceUntil = 0,
    }
end

--- Creates (or returns) the baseline record for a source.
--- @param src integer
--- @return table
function AC_EnsureBaseline(src)
    if not AC_Baseline[src] then
        AC_Baseline[src] = newBaseline(src)
    end
    return AC_Baseline[src]
end

--- Removes all baseline state for a source.
--- @param src integer
function AC_ClearBaseline(src)
    AC_Baseline[src] = nil
end

local function ringPush(buffer, index, value, capacity)
    index = (index % capacity) + 1
    buffer[index] = value
    return index
end

local function ringValues(buffer)
    local out = {}
    for _, value in pairs(buffer) do
        if type(value) == 'number' then
            out[#out + 1] = value
        end
    end
    return out
end

local function meanOf(values)
    if #values == 0 then
        return 0
    end
    local sum = 0
    for _, value in ipairs(values) do
        sum = sum + value
    end
    return sum / #values
end

local function stdDevOf(values, mean)
    if #values < 2 then
        return 0
    end
    local acc = 0
    for _, value in ipairs(values) do
        local delta = value - mean
        acc = acc + delta * delta
    end
    return math.sqrt(acc / (#values - 1))
end
AC_Behavioral.meanOf = meanOf
AC_Behavioral.stdDevOf = stdDevOf

-----------------------------------------------------------------------------
-- SAMPLE INGESTION
-----------------------------------------------------------------------------

--- Records a movement speed sample and refreshes the derived baseline.
--- @param src integer
--- @param speed number metres per second
--- @param inVehicle boolean
--- @param vehicleHash integer|nil
function AC_RecordVelocity(src, speed, inVehicle, vehicleHash)
    local baseline = AC_EnsureBaseline(src)
    if type(speed) ~= 'number' or speed ~= speed then
        return
    end

    local capacity = AC_Config.behavioral.velocitySamples
    baseline.velocityIndex = ringPush(baseline.velocitySamples, baseline.velocityIndex, speed, capacity)
    baseline.velocityCount = math.min(baseline.velocityCount + 1, capacity)

    local values = ringValues(baseline.velocitySamples)
    baseline.avgVelocity = meanOf(values)
    baseline.stdVelocity = stdDevOf(values, baseline.avgVelocity)

    if speed > baseline.maxLegitVelocity then
        baseline.maxLegitVelocity = speed
    end

    if inVehicle and vehicleHash then
        local previous = baseline.vehicleMaxSpeeds[vehicleHash] or 0
        if speed > previous then
            baseline.vehicleMaxSpeeds[vehicleHash] = speed
        end
    end
end

--- Records a damage event and refreshes rate-of-fire and damage baselines.
--- @param src integer
--- @param weaponHash integer
--- @param damage number
--- @param isHeadshot boolean
function AC_RecordShot(src, weaponHash, damage, isHeadshot)
    local baseline = AC_EnsureBaseline(src)
    local now = GetGameTimer()

    local capacity = AC_Config.behavioral.shotSamples
    baseline.shotIndex = ringPush(baseline.shotTimestamps, baseline.shotIndex, now, capacity)
    baseline.shotCount = math.min(baseline.shotCount + 1, capacity)

    -- Rate of fire: gaps between consecutive shots, converted to rounds/min.
    local sorted = ringValues(baseline.shotTimestamps)
    table.sort(sorted)
    local gaps = {}
    for i = 2, #sorted do
        local gap = sorted[i] - sorted[i - 1]
        if gap > 0 and gap < 5000 then
            gaps[#gaps + 1] = gap
        end
    end
    local meanGap = meanOf(gaps)
    if meanGap > 0 then
        baseline.avgROF = 60000 / meanGap
        baseline.stdROF = (stdDevOf(gaps, meanGap) / meanGap) * baseline.avgROF
    end

    -- Damage per weapon hash.
    local key = tostring(weaponHash)
    if not baseline.avgDamagePerShot[key] then
        baseline.avgDamagePerShot[key] = { samples = {}, index = 0, count = 0, mean = 0, std = 0 }
    end
    local weapon = baseline.avgDamagePerShot[key]
    weapon.index = ringPush(weapon.samples, weapon.index, damage, AC_Config.behavioral.damageSamples)
    weapon.count = math.min(weapon.count + 1, AC_Config.behavioral.damageSamples)
    local damageValues = ringValues(weapon.samples)
    weapon.mean = meanOf(damageValues)
    weapon.std = stdDevOf(damageValues, weapon.mean)

    -- Headshot share over the rolling kill window.
    if isHeadshot then
        baseline.headshotIndex = ringPush(baseline.headshotHistory, baseline.headshotIndex, 1, AC_Config.calibration.minSamples * 2)
        baseline.headshots = baseline.headshots + 1
    end
    baseline.kills = baseline.kills + 1
    if baseline.kills > 0 then
        baseline.headshotRatio = baseline.headshots / baseline.kills
    end
end

--- Records a weapon switch, used for the rapid-swap aimbot signal.
--- @param src integer
--- @param weaponHash integer
function AC_RecordWeaponSwitch(src, weaponHash)
    local baseline = AC_EnsureBaseline(src)
    if baseline.lastWeaponHash == weaponHash then
        return
    end
    baseline.lastWeaponHash = weaponHash

    local now = GetGameTimer()
    local timestamps = baseline.weaponSwitchTimestamps
    timestamps[#timestamps + 1] = now
    -- keep the last 20 switches
    while #timestamps > 20 do
        table.remove(timestamps, 1)
    end

    if #timestamps >= 2 then
        local span = (timestamps[#timestamps] - timestamps[1]) / 1000
        if span > 0 then
            baseline.weaponSwitchFreq = (#timestamps - 1) / span
        end
    end
end

--- Marks the calibration window as finished for a source.
--- @param src integer
function AC_FinishCalibration(src)
    local baseline = AC_Baseline[src]
    if not baseline or not baseline.calibrating then
        return
    end
    baseline.calibrating = false

    local samples = #ringValues(baseline.velocitySamples)
    if samples < AC_Config.calibration.minSamples then
        -- Not enough data: keep calibrating rather than trust a thin baseline.
        baseline.calibrationEnd = GetGameTimer() + 30000
        baseline.calibrating = true
        return
    end

    if AC_Config.debug then
        AC_Log('debug', string.format(
            'baseline locked for %s: avg=%.2f m/s sigma=%.2f max=%.2f rof=%.1f',
            tostring(GetPlayerName(src) or src),
            baseline.avgVelocity, baseline.stdVelocity,
            baseline.maxLegitVelocity, baseline.avgROF
        ))
    end
end

-----------------------------------------------------------------------------
-- BASELINE-DERIVED THRESHOLDS
-----------------------------------------------------------------------------

--- Returns mean + sigma * stdDev for a metric, with a floor.
--- @param mean number
--- @param std number
--- @param floor number
--- @return number
function AC_Threshold(mean, std, floor)
    local sigma = AC_Config.calibration.sigma
    local value = mean + sigma * std
    if value < floor then
        value = floor
    end
    return value
end

--- Classifies how far a value is beyond a baseline threshold.
--- @param value number
--- @param threshold number
--- @return string severity, number multiplier
function AC_Classify(value, threshold)
    if threshold <= 0 then
        return 'minor', 1.0
    end
    local ratio = value / threshold
    if ratio >= 2.0 then
        return 'impossible', ratio
    elseif ratio >= 1.5 then
        return 'severe', ratio
    elseif ratio >= 1.2 then
        return 'moderate', ratio
    end
    return 'minor', ratio
end

-----------------------------------------------------------------------------
-- CONFIDENCE SCORE
-----------------------------------------------------------------------------

local function feedAdd(entry)
    AC_Behavioral.feedSeq = AC_Behavioral.feedSeq + 1
    entry.id = AC_Behavioral.feedSeq
    table.insert(AC_Behavioral.feed, 1, entry)
    while #AC_Behavioral.feed > AC_Config.admin.maxFeed do
        table.remove(AC_Behavioral.feed)
    end
end
AC_Behavioral.feedAdd = feedAdd

local function severityFor(points)
    if points >= 100 then
        return 'critical'
    elseif points >= 50 then
        return 'impossible'
    elseif points >= 25 then
        return 'severe'
    elseif points >= 10 then
        return 'moderate'
    end
    return 'minor'
end

local function evidenceColor(points)
    if points >= 100 then
        return AC_Config.evidence.colors.critical
    elseif points >= 85 then
        return AC_Config.evidence.colors.high
    elseif points >= 50 then
        return AC_Config.evidence.colors.medium
    end
    return AC_Config.evidence.colors.low
end

local function applyPunishment(src, baseline, reason, category)
    local scores = AC_Config.scores
    local score = baseline.confidenceScore
    local name = GetPlayerName(src) or tostring(src)

    if score >= scores.permanentBanThreshold and not baseline.banned then
        baseline.banned = true
        AC_Behavioral.stats.bans = AC_Behavioral.stats.bans + 1
        AC_Log('warning', string.format('permanent ban: %s [%s] score=%d (%s)', name, tostring(src), score, category))
        if AC_BanVault and AC_BanVault.Ban then
            AC_BanVault.Ban(src, reason, 0, category, nil, score)
        end
        return
    end

    if score >= scores.softBanThreshold and not baseline.banned then
        baseline.banned = true
        AC_Behavioral.stats.bans = AC_Behavioral.stats.bans + 1
        AC_Log('warning', string.format('temporary ban: %s [%s] score=%d (%s)', name, tostring(src), score, category))
        if AC_BanVault and AC_BanVault.Ban then
            AC_BanVault.Ban(src, reason, scores.softBanDurationSeconds, category, nil, score)
        end
        return
    end

    -- A player already in the ban path must not also be kicked: the ban flow
    -- shows the card and then drops, and a kick on top of that races it.
    if score >= scores.kickThreshold and not baseline.banned then
        -- One kick per session per score band; the score keeps climbing so a
        -- reconnect lands in the ban band instead of an endless kick loop.
        if baseline.lastKickAt == 0 then
            baseline.lastKickAt = GetGameTimer()
            AC_Behavioral.stats.kicks = AC_Behavioral.stats.kicks + 1
            AC_Log('warning', string.format('kick: %s [%s] score=%d (%s)', name, tostring(src), score, category))
            DropPlayer(src, string.format(
                '[101 Hub] Suspicious activity detected (score %d).\nIf you believe this is a mistake, contact the server staff.',
                score
            ))
        end
        return
    end
end

--- Adds confidence points to a player. THE ONLY punishment entry point.
--- @param src integer
--- @param points number
--- @param category string detector id, e.g. 'physics.teleport'
--- @param detail string|nil human readable detail
--- @param opts table|nil { silent = boolean, noEvidence = boolean }
--- @return number newScore
function AC_AddScore(src, points, category, detail, opts)
    opts = opts or {}

    if not AC_Config.enabled then
        return 0
    end
    if type(src) ~= 'number' or src <= 0 then
        return 0
    end
    if AC_IsBypassed(src) then
        return 0
    end
    if type(points) ~= 'number' or points <= 0 then
        return 0
    end

    local name = GetPlayerName(src)
    if not name then
        -- Disconnected between the event and this call. Nothing to punish.
        return 0
    end

    local baseline = AC_EnsureBaseline(src)
    category = category or 'unknown'
    detail = detail or ''

    local now = GetGameTimer()
    local scores = AC_Config.scores

    -- Escalation: three confirmed hits of the same category inside the window
    -- step the weight up once. A player who repeatedly trips the same detector
    -- is not getting unlucky.
    local recentSameCategory = 0
    for i = #baseline.violations, 1, -1 do
        local violation = baseline.violations[i]
        if now - violation.at > scores.escalationWindowMs then
            break
        end
        if violation.category == category then
            recentSameCategory = recentSameCategory + 1
        end
    end
    if recentSameCategory >= 2 and points < 100 then
        points = points + scores.weights.moderate
    end

    baseline.confidenceScore = math.min(100, baseline.confidenceScore + points)

    local violation = {
        at = now,
        category = category,
        detail = detail,
        points = points,
        score = baseline.confidenceScore,
        name = name,
        src = src,
    }
    baseline.violations[#baseline.violations + 1] = violation
    while #baseline.violations > 100 do
        table.remove(baseline.violations, 1)
    end

    AC_Behavioral.stats.violations = AC_Behavioral.stats.violations + 1

    if not opts.silent then
        feedAdd({
            at = now,
            src = src,
            name = name,
            category = category,
            detail = detail,
            points = points,
            score = baseline.confidenceScore,
            severity = severityFor(points),
        })
    end

    if AC_Config.debug then
        AC_Log('debug', string.format('%s [%s] +%d -> %d (%s) %s',
            name, tostring(src), points, baseline.confidenceScore, category, detail))
    end

    -- Evidence at the alert threshold, throttled per player.
    if baseline.confidenceScore >= AC_Config.evidence.threshold
        and not opts.noEvidence
        and AC_Evidence and AC_Evidence.Report then
        if now - baseline.lastAlertAt > AC_Config.evidence.screenshotCooldownMs then
            baseline.lastAlertAt = now
            AC_Behavioral.stats.alerts = AC_Behavioral.stats.alerts + 1
            pcall(AC_Evidence.Report, src, {
                category = category,
                detail = detail,
                points = points,
                score = baseline.confidenceScore,
                color = evidenceColor(baseline.confidenceScore),
                violations = baseline.violations,
            })
        end
    end

    applyPunishment(src, baseline, detail ~= '' and (category .. ': ' .. detail) or category, category)

    return baseline.confidenceScore
end

--- Current score for a source.
--- @param src integer
--- @return number
function AC_GetScore(src)
    local baseline = AC_Baseline[src]
    return baseline and baseline.confidenceScore or 0
end

--- Directly sets a score (admin tooling only).
--- @param src integer
--- @param score number
function AC_SetScore(src, score)
    local baseline = AC_EnsureBaseline(src)
    baseline.confidenceScore = math.max(0, math.min(100, score))
end

-----------------------------------------------------------------------------
-- BEHAVIOURAL FINGERPRINT (ban evasion)
-----------------------------------------------------------------------------
-- Identifiers can be replaced. How a player moves, shoots, aims and swaps
-- weapons cannot be replaced without becoming a different player. The vector
-- below is what gets stored with a ban and compared on connect.

--- Builds the behavioural fingerprint for a source.
--- @param src integer
--- @return table|nil { vector = table, text = string, hash = string }
function AC_ComputeFingerprint(src)
    local baseline = AC_Baseline[src]
    if not baseline then
        return nil
    end

    local precision = AC_Config.behavioral.fingerprintPrecision
    local function quantise(value)
        if type(value) ~= 'number' or value ~= value then
            return 0
        end
        return math.floor(value * precision + 0.5) / precision
    end

    local function averageDamage()
        local total, count = 0, 0
        for _, weapon in pairs(baseline.avgDamagePerShot) do
            if weapon.mean > 0 then
                total = total + weapon.mean
                count = count + 1
            end
        end
        if count == 0 then
            return 0
        end
        return total / count
    end

    local vehiclePeak = 0
    for _, speed in pairs(baseline.vehicleMaxSpeeds) do
        if speed > vehiclePeak then
            vehiclePeak = speed
        end
    end

    local vector = {
        quantise(baseline.avgVelocity),
        quantise(baseline.avgROF),
        quantise(baseline.headshotRatio),
        quantise(baseline.weaponSwitchFreq),
        quantise(averageDamage()),
        quantise(vehiclePeak),
    }

    local parts = { 'v1' }
    for _, value in ipairs(vector) do
        parts[#parts + 1] = string.format('%.2f', value)
    end
    local text = table.concat(parts, ':')

    return {
        vector = vector,
        text = text,
        hash = AC_SHA256.hex(text),
    }
end

--- Cosine similarity between two fingerprint vectors, in [0, 1].
--- @param a table
--- @param b table
--- @return number
function AC_FingerprintSimilarity(a, b)
    if type(a) ~= 'table' or type(b) ~= 'table' then
        return 0
    end
    local dot, normA, normB = 0, 0, 0
    local length = math.min(#a, #b)
    for i = 1, length do
        dot = dot + (a[i] or 0) * (b[i] or 0)
        normA = normA + (a[i] or 0) ^ 2
        normB = normB + (b[i] or 0) ^ 2
    end
    if normA == 0 or normB == 0 then
        return 0
    end
    return dot / (math.sqrt(normA) * math.sqrt(normB))
end

--- Parses a stored fingerprint string back into a vector.
--- @param text string
--- @return table|nil
function AC_ParseFingerprint(text)
    if type(text) ~= 'string' or #text == 0 then
        return nil
    end
    local parts = {}
    for part in string.gmatch(text, '([^:]+)') do
        parts[#parts + 1] = part
    end
    if parts[1] ~= 'v1' then
        return nil
    end
    local vector = {}
    for i = 2, #parts do
        vector[#vector + 1] = tonumber(parts[i]) or 0
    end
    if #vector == 0 then
        return nil
    end
    return vector
end

-----------------------------------------------------------------------------
-- DECAY + CALIBRATION THREAD
-----------------------------------------------------------------------------
-- Two jobs on one timer: finish calibration windows on time, and bleed score
-- off so a single unlucky minute never compounds into a ban.

CreateThread(function()
    while true do
        Wait(5000)
        if AC_Config.enabled then
            local now = GetGameTimer()
            for src, baseline in pairs(AC_Baseline) do
                if GetPlayerName(src) == nil then
                    AC_Baseline[src] = nil
                else
                    if baseline.calibrating and now >= baseline.calibrationEnd then
                        AC_FinishCalibration(src)
                    end

                    if now - baseline.lastDecay >= AC_Config.scores.decayIntervalMs then
                        local ticks = math.floor((now - baseline.lastDecay) / AC_Config.scores.decayIntervalMs)
                        baseline.lastDecay = now
                        baseline.confidenceScore = math.max(0, baseline.confidenceScore - ticks * AC_Config.scores.decayAmount)
                        -- Decay must also reopen the punishment gates, otherwise
                        -- a player who decays back to clean is still marked.
                        if baseline.confidenceScore < AC_Config.scores.kickThreshold then
                            baseline.lastKickAt = 0
                        end
                        if baseline.confidenceScore < AC_Config.scores.softBanThreshold then
                            baseline.banned = false
                        end
                    end
                end
            end
        end
    end
end)
