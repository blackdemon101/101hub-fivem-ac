-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT

fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name '101hub-fivem-ac'
author 'Black Demon'
description '101 Hub - Server-authoritative behavioural anti-cheat for FiveM | blackdemon101'

-- ---------------------------------------------------------------------------
-- SERVER SCRIPT LOAD ORDER
--
-- config/sv_config.lua is loaded explicitly (never by glob) and is the ONLY
-- file that holds thresholds, blacklists, webhook URLs and ban durations.
-- It is a server script, so the client never receives a single config value.
--
-- @oxmysql/lib/MySQL.lua provides the global MySQL helper used by the ban
-- vault. Every database call is wrapped in pcall, so missing or broken
-- oxmysql degrades to an in-memory vault instead of taking the resource down.
-- ---------------------------------------------------------------------------
server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'config/sv_config.lua',
    'server/*.lua'
}

-- ---------------------------------------------------------------------------
-- CLIENT SCRIPTS
--
-- There is no shared_scripts block on purpose. The client loads cryptographic
-- primitives, transport, watchdog, integrity and physics collectors only.
-- A client-side dumper (Eulen, RedEngine, Skript, ...) that enumerates this
-- resource finds no config table, no thresholds and no blacklists.
-- ---------------------------------------------------------------------------
client_scripts {
    'client/*.lua'
}

ui_page 'web/dist/index.html'

files {
    'web/dist/index.html',
    'web/dist/style.css',
    'web/dist/app.js',
    'web/dist/worker.js'
}

dependencies {
    'oxmysql',
    'screenshot-basic'
}

server_exports {
    'BypassPlayer',
    'IsPlayerBypassed',
    'GiveWeapon',
    'RemoveWeapon',
    'BanPlayer',
    'UnbanPlayer',
    'GetPlayerScore',
    'GetSessionInfo',
    'GetBanCount',
    'AddScore'
}
