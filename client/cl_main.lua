-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- CLIENT LIFECYCLE
-- ===========================================================================
-- Small entry point: keeps the handshake alive across respawns and resource
-- restarts. The ban card itself is rendered by cl_admin.lua.
-- ===========================================================================

CL = CL or {}

local lastSpawnRequest = 0

AddEventHandler('playerSpawned', function()
    local now = GetGameTimer()
    if now - lastSpawnRequest < 1500 then
        return
    end
    lastSpawnRequest = now

    if not CL.IsReady() then
        CL.RequestSession(true)
    end
end)

-- If the resource is restarted the client keeps running but its key is
-- meaningless, so the handshake is repeated immediately.
AddEventHandler('onClientResourceStart', function(resource)
    if resource ~= GetCurrentResourceName() then
        return
    end
    if CL.RequestSession then
        CL.RequestSession(true)
    end
end)

CreateThread(function()
    while true do
        Wait(10000)
        if not CL.IsReady() and NetworkIsSessionStarted() then
            CL.RequestSession(true)
        end
    end
end)
