-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- SAFE BYPASS EXPORT SYSTEM (SERVER)
-- ===========================================================================
-- Frameworks move players around. Hospital revives, garages, housing, admin
-- noclip and cutscene teleports all look exactly like a cheat to a naive
-- detector. Instead of loosening every threshold (which is what the rule-based
-- anti-cheats do, and what makes them blind), the framework declares intent.
--
-- A bypass is:
--   * server-side only (a client cannot create one),
--   * time limited and clamped to maxDurationSeconds,
--   * logged so an admin who hands out immunity leaves a trail,
--   * automatically dropped on disconnect.
-- ===========================================================================

AC_Bypass = AC_Bypass or {}
AC_Bypass.tokens = {}   -- [src] = { expiresAt, reason, issuedBy, id }

local counter = 0

--- Returns true when the source is currently bypassed.
--- @param src integer
--- @return boolean, string|nil reason
function AC_Bypass.IsActive(src)
    if not src or src <= 0 then
        return true
    end

    -- ACE granted bypass wins always and needs no token.
    if IsPlayerAceAllowed(src, AC_Config.ace.bypass) then
        return true, 'ace'
    end

    local token = AC_Bypass.tokens[src]
    if not token then
        return false
    end

    if GetGameTimer() >= token.expiresAt then
        AC_Bypass.tokens[src] = nil
        return false
    end

    return true, token.reason
end

--- Grants a time-limited bypass.
--- @param src integer
--- @param durationSeconds number|nil
--- @param reason string|nil
--- @param issuedBy string|nil
--- @return table|nil token
function AC_Bypass.Grant(src, durationSeconds, reason, issuedBy)
    if type(src) ~= 'number' or src <= 0 or not GetPlayerName(src) then
        return nil
    end

    local duration = tonumber(durationSeconds) or AC_Config.bypass.defaultDurationSeconds
    if duration <= 0 then
        duration = AC_Config.bypass.defaultDurationSeconds
    end
    if duration > AC_Config.bypass.maxDurationSeconds then
        duration = AC_Config.bypass.maxDurationSeconds
    end

    counter = counter + 1
    local token = {
        id = 'bypass-' .. counter,
        expiresAt = GetGameTimer() + math.floor(duration * 1000),
        reason = reason or 'unspecified',
        issuedBy = issuedBy or 'server',
        duration = duration,
    }
    AC_Bypass.tokens[src] = token

    if AC_Config.bypass.log then
        AC_Log('info', string.format('bypass granted: %s [%s] for %ds (%s) by %s',
            tostring(GetPlayerName(src)), tostring(src), duration, token.reason, token.issuedBy))
    end

    return token
end

--- Removes an active bypass immediately.
--- @param src integer
function AC_Bypass.Revoke(src)
    AC_Bypass.tokens[src] = nil
end

--- Clears every bypass (used on resource stop and by /101hub reload).
function AC_Bypass.Clear()
    AC_Bypass.tokens = {}
end

AddEventHandler('playerDropped', function()
    local src = source
    AC_Bypass.tokens[src] = nil
end)

AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        AC_Bypass.Clear()
    end
end)

-- Expiry sweep. Tokens are also checked lazily in IsActive, so this is purely
-- to keep memory tidy on a long-running server.
CreateThread(function()
    while true do
        Wait(10000)
        local now = GetGameTimer()
        for src, token in pairs(AC_Bypass.tokens) do
            if now >= token.expiresAt or GetPlayerName(src) == nil then
                AC_Bypass.tokens[src] = nil
            end
        end
    end
end)

-----------------------------------------------------------------------------
-- EXPORTS
-----------------------------------------------------------------------------

--- exports['101hub-fivem-ac']:BypassPlayer(source, durationSeconds, reason)
exports('BypassPlayer', function(src, durationSeconds, reason)
    local invoking = GetInvokingResource() or 'unknown'
    return AC_Bypass.Grant(tonumber(src), tonumber(durationSeconds), tostring(reason or 'export'), invoking) ~= nil
end)

--- exports['101hub-fivem-ac']:IsPlayerBypassed(source)
exports('IsPlayerBypassed', function(src)
    local active = AC_Bypass.IsActive(tonumber(src) or 0)
    return active
end)

--- Truthiness helper used by the ACE gate in sv_admin.
--- @param src integer
--- @return boolean
function AC_IsAdmin(src)
    if type(src) ~= 'number' or src <= 0 then
        return false
    end
    return IsPlayerAceAllowed(src, AC_Config.ace.admin)
end
