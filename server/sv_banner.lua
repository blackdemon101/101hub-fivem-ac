-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- STARTUP BANNER (SERVER)
-- ===========================================================================
-- Prints the 101 Hub banner to the server console once, after a short delay so
-- every other file has finished loading and the layer list is accurate.
-- ===========================================================================

CreateThread(function()
    Wait(750)

    local brand = AC_Config.brand
    local transport = (AC_Transport and AC_Transport.SessionCount) and AC_Transport.SessionCount() or 0
    local weaponProfiles = 0
    if AC_Weapons and AC_Weapons.data then
        for _ in pairs(AC_Weapons.data) do
            weaponProfiles = weaponProfiles + 1
        end
    end

    local oxmysqlReady = type(MySQL) == 'table' and MySQL.query and MySQL.query.await ~= nil
    local screenshotReady = pcall(function()
        return exports['screenshot-basic']
    end)

    local lines = {
        '',
        '  ╔══════════════════════════════════════════════════════╗',
        '  ║                  101 HUB ANTI-CHEAT                  ║',
        '  ║         Developed by Black Demon                     ║',
        '  ║      github.com/blackdemon101/101hub-fivem-ac        ║',
        '  ╠══════════════════════════════════════════════════════╣',
        '  ║  ✓ Layer 01 — Cryptographic Event Transport          ║',
        '  ║  ✓ Layer 02 — Behavioral Baseline Engine             ║',
        '  ║  ✓ Layer 03 — Server Weapon Authority Ledger         ║',
        '  ║  ✓ Layer 04 — Entity & World Event Sandbox           ║',
        '  ║  ✓ Layer 05 — Multi-Watchdog Heartbeat               ║',
        '  ║  ✓ Layer 06 — Lua Runtime Integrity Shield           ║',
        '  ║  ✓ Layer 07 — Physics & Movement Validator           ║',
        '  ║  ✓ Layer 08 — Hardened Ban Vault                     ║',
        '  ║  ✓ Layer 09 — Evidence Engine                        ║',
        '  ║  ✓ Layer 10 — Safe Bypass Export System              ║',
        '  ║  ✓ Layer 11 — NUI Admin Dashboard                    ║',
        '  ║  ✓ Layer 12 — Ban Evasion Fingerprint Engine         ║',
        '  ╚══════════════════════════════════════════════════════╝',
        '',
    }

    for _, line in ipairs(lines) do
        print('^5' .. line .. '^7')
    end

    print(string.format('^7  ^2%s^7 | MIT | %s', brand.name, brand.license))
    print(string.format('^7  ban floor: ^3%d^7 points  |  calibration: ^3%d s^7  |  sigma: ^3%.1f',
        AC_Config.scores.minimumBanScore,
        math.floor(AC_Config.calibration.durationMs / 1000),
        AC_Config.calibration.sigma))
    print(string.format('^7  weapon profiles: ^3%d^7  |  sessions: ^3%d', weaponProfiles, transport))
    print(string.format('^7  oxmysql: %s  |  screenshot-basic: %s  |  hex sanity: ^3%s',
        oxmysqlReady and '^2ok^7' or '^1missing (memory vault)^7',
        screenshotReady and '^2ok^7' or '^3unavailable (text evidence only)^7',
        string.sub(AC_SHA256.hex('101hub'), 1, 16)))
    print('')

    if not oxmysqlReady then
        print('^3  WARNING: oxmysql is not answering. Bans will not survive a restart.^7')
    end
    if AC_Config.webhooks.detections == '' then
        print('^3  WARNING: config/sv_config.lua has no detections webhook; alerts stay in-game only.^7')
    end
    if #AC_Config.blacklists.textures == 0 then
        print('^5  NOTE: texture-dictionary scanning is idle (blacklists.textures is empty by design;^7')
        print('^5        add the cheat dictionaries your server actually sees, then set texturesEnabled = true).^7')
    end
end)
