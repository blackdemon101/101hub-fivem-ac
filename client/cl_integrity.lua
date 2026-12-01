-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- LUA RUNTIME INTEGRITY SHIELD (CLIENT)
-- ===========================================================================
-- Supplementary tripwires only. Every check here is reported to the server as
-- a scored violation and is never the final arbiter: the server's weapon,
-- entity and physics layers still apply if these are all bypassed.
--
-- Each check degrades to "no signal" if the API it needs is missing, because a
-- FiveM build difference must never look like a cheat.
-- ===========================================================================

CL = CL or {}
CL.Integrity = CL.Integrity or {}
CL.Integrity.findings = {}

local hasDebug = type(debug) == 'table' and type(debug.getinfo) == 'function'

-- Reference copies captured at resource start. An executor that replaces a
-- native after this point cannot replace the reference we are holding.
local references = {
    'GetEntityCoords',
    'GetEntityVelocity',
    'GetEntityHealth',
    'GetPlayerInvincible',
    'IsPedInAnyVehicle',
    'PlayerPedId',
    'GetSelectedPedWeapon',
}

local captured = {}
for _, name in ipairs(references) do
    local ok, value = pcall(function()
        return _G[name]
    end)
    if ok and value ~= nil then
        captured[name] = value
    end
end

local reported = {}

local function report(reason, detail, severity)
    -- One report per reason per session: repeat reports of the same signal add
    -- no information and would inflate the score into a false ban.
    if reported[reason] then
        return
    end
    reported[reason] = true

    CL.Integrity.findings[#CL.Integrity.findings + 1] = {
        reason = reason,
        detail = detail,
        at = GetGameTimer(),
    }

    CL.Send('integrity_report', {
        reason = reason,
        detail = detail,
        severity = severity or 'moderate',
    })
end

-----------------------------------------------------------------------------
-- 1. NATIVE REFERENCE VALIDATION
-----------------------------------------------------------------------------

local function signatureMatches(source)
    if type(source) ~= 'string' then
        return nil
    end
    local lowered = string.lower(source)
    for _, signature in ipairs(CL.Hints.signatures or {}) do
        if string.find(lowered, signature, 1, true) then
            return signature
        end
    end
    return nil
end

local function checkNatives()
    if not hasDebug then
        return
    end

    for name, reference in pairs(captured) do
        local ok, info = pcall(debug.getinfo, reference, 'S')
        if ok and type(info) == 'table' then
            -- FiveM natives are C functions. A Lua function where a native
            -- used to be means something replaced it.
            if info.what ~= 'C' then
                report('native_hooked', name .. ' is now ' .. tostring(info.what), 'severe')
            else
                local matched = signatureMatches(info.source) or signatureMatches(info.short_src)
                if matched then
                    report('native_signature', name .. ' -> ' .. matched, 'severe')
                end
            end
        end
        -- An unavailable debug API is not a signal; do nothing.
    end
end

-----------------------------------------------------------------------------
-- 2. _G METATABLE INJECTION
-----------------------------------------------------------------------------
-- FiveM gives each resource its own Lua state, so a metatable on _G can only
-- have been installed by code running inside this resource.

local function checkGlobalMetatable()
    local ok, metatable = pcall(getmetatable, _G)
    if not ok then
        return
    end
    if metatable ~= nil then
        report('global_metatable', 'a metatable was installed on _G', 'severe')
    end
end

-----------------------------------------------------------------------------
-- 3. DYNAMIC CODE EXECUTION TRAP
-----------------------------------------------------------------------------
-- Nothing in this resource calls load() or loadstring(). Any call is foreign
-- code executing inside our VM, so it is reported and then allowed through so
-- the caller does not crash loudly (a crash would hide the behaviour).

local function trapDynamicCode()
    local originalLoad = nil
    local ok, value = pcall(function()
        return _G.load
    end)
    if ok then
        originalLoad = value
    end

    if type(originalLoad) == 'function' then
        _G.load = function(...)
            report('dynamic_load', 'load() called inside the anti-cheat VM', 'severe')
            return originalLoad(...)
        end
    end

    local okString, loadstringFn = pcall(function()
        return _G.loadstring
    end)
    if okString and type(loadstringFn) == 'function' then
        _G.loadstring = function(...)
            report('dynamic_loadstring', 'loadstring() called inside the anti-cheat VM', 'severe')
            return loadstringFn(...)
        end
    end
end

-----------------------------------------------------------------------------
-- 4. STREAMED TEXTURE DICTIONARY SCAN
-----------------------------------------------------------------------------
-- The dictionary list is supplied by the server at handshake time. It is empty
-- by default in the config: this check is only meaningful once a server owner
-- adds the dictionaries their own players are actually using.

local function checkTextures()
    local textures = CL.Hints.textures or {}
    if #textures == 0 then
        return
    end

    for _, dictionary in ipairs(textures) do
        local ok, loaded = pcall(HasStreamedTextureDictLoaded, dictionary)
        if ok and loaded then
            report('texture_dict', dictionary, 'severe')
        end
    end
end

-----------------------------------------------------------------------------
-- SCHEDULER
-----------------------------------------------------------------------------

CreateThread(function()
    Wait(3000)
    checkGlobalMetatable()
    trapDynamicCode()

    while true do
        Wait(30000)
        if CL.IsReady() then
            checkNatives()
            checkTextures()
        end
    end
end)

-----------------------------------------------------------------------------
-- CHEAT EVENT TRIPWIRES
-----------------------------------------------------------------------------
-- Some cheat menus trigger named events on the client. The list comes from the
-- server config at handshake time. Firing one is reported; the server decides
-- what it is worth.

CreateThread(function()
    -- cl_transport loads after this file, so wait for its API before using it.
    Wait(0)
    CL.onReady(function()
        local events = CL.Hints.cheatEvents or {}
        for _, eventName in ipairs(events) do
            -- A name this build refuses to register is simply skipped; it is a
            -- configuration hint, not an error worth spamming the console with.
            pcall(function()
                RegisterNetEvent(eventName)
                AddEventHandler(eventName, function()
                    report('cheat_event', eventName, 'moderate')
                end)
            end)
        end
    end)
end)

--- Findings for the dashboard debug panel.
--- @return table
function CL.Integrity.Findings()
    return CL.Integrity.findings
end
