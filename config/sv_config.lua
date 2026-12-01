-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- SERVER-ONLY CONFIGURATION
-- ===========================================================================
-- This file is listed in `server_scripts`, never in `shared_scripts` and never
-- in `files`. The client therefore receives NONE of the values below. A client
-- dumper (Eulen, RedEngine, Skript, Lynx, ...) that walks the resource's Lua
-- environment finds an empty table: no thresholds, no blacklists, no webhooks.
--
-- Everything tunable lives here. Detection modules read this table and nothing
-- else. If you want to change how the anti-cheat behaves, change it here.
-- ===========================================================================

AC_Config = {}

-- ---------------------------------------------------------------------------
-- BRANDING
-- ---------------------------------------------------------------------------
AC_Config.brand = {
    name = '101 Hub',
    resource = '101hub-fivem-ac',
    author = 'Black Demon',
    github = 'https://github.com/blackdemon101/101hub-fivem-ac',
    license = 'MIT - Copyright (c) 2026 101 Hub | Developed by Black Demon',
    -- Prefix used in the server console and in the kick/ban card.
    consolePrefix = '^5[101 Hub AC]^7',
    -- Shown on the ban card. Set to your own appeal page/Discord invite.
    appealUrl = 'https://github.com/blackdemon101/101hub-fivem-ac',
}

-- Verbose console output. Keep false in production; ban/kick events are always
-- printed regardless of this flag.
AC_Config.debug = false

-- Master switch. When false the resource still answers the ban vault on
-- connect (so existing bans keep working) but all detection layers idle.
AC_Config.enabled = true

-- ---------------------------------------------------------------------------
-- ACE PERMISSIONS
-- ---------------------------------------------------------------------------
AC_Config.ace = {
    -- Full dashboard + every admin action.
    admin = '101hub.admin',
    -- Players with this ACE are never scored. Intended for staff noclip,
    -- spectate and admin tooling. Server-side only: a client cannot claim it.
    bypass = '101hub.bypass',
}

-- ---------------------------------------------------------------------------
-- DATABASE
-- ---------------------------------------------------------------------------
AC_Config.database = {
    tableBans = '101hub_bans',
    tableSessions = '101hub_sessions',
    -- The whole connect check (identifiers + tokens + fingerprint) must finish
    -- inside this budget or the player is let through unpunished. A slow
    -- database must never be able to lock players out of the server.
    connectCheckTimeoutMs = 7500,
    -- How many recently-banned fingerprints are compared on connect.
    fingerprintScanLimit = 500,
    -- Cosine similarity above this is reported. Only reported, never banned
    -- automatically, unless fingerprintAutoBan is set below.
    fingerprintSimilarityThreshold = 0.87,
    fingerprintAutoBan = false,
    -- Ban rows cached in memory for the connect check.
    cacheRefreshMs = 60000,
}

-- ---------------------------------------------------------------------------
-- CRYPTOGRAPHIC EVENT TRANSPORT
-- ---------------------------------------------------------------------------
AC_Config.transport = {
    -- NOTE: the two handshake event names are fixed constants, not config.
    -- They are defined in server/sv_transport.lua (AC_Transport.HANDSHAKE) and
    -- in client/cl_transport.lua. They cannot be randomised because the client
    -- must know them before it can receive anything else, and the payload they
    -- carry is encrypted-by-possession (two-stage key), not the names.
    --
    -- Two-stage key delivery: the second half arrives after this delay. A dumper
    -- that logs a single packet therefore holds only half of the session key.
    keyStage2DelayMs = 500,
    -- A protected event whose nonce is this far ahead of the server counter is
    -- rejected (a huge jump means a fabricated counter).
    maxNonceGap = 512,
    -- How many previous challenge sequences stay acceptable.
    acceptedSeqWindow = 2,
    -- Server-side validity window for a signed event measured from the moment
    -- the challenge sequence it is bound to was issued.
    signedEventWindowMs = 30000,
    -- Reject protected traffic that arrives before the handshake finished.
    requireSession = true,
    -- Per-source ceiling on protected events per second before the source is
    -- treated as a flood. Generous: normal play peaks around 10/s.
    maxEventsPerSecond = 60,
    -- Length in bytes of the session key material.
    keyBytes = 32,
}

-- ---------------------------------------------------------------------------
-- WATCHDOG HEARTBEAT
-- ---------------------------------------------------------------------------
AC_Config.watchdog = {
    enabled = true,
    -- Three independent Lua threads plus the NUI Web Worker.
    intervals = { a = 1000, b = 1337, c = 2000, d = 500 },
    -- Challenge cadence, randomised inside this range each round.
    challengeMinMs = 15000,
    challengeMaxMs = 20000,
    -- Allowed up-front error, in ticks, when converting elapsed milliseconds
    -- into an expected counter delta. Protects against frame hitches.
    tickTolerance = 2,
    -- Consecutive failures that count as a confirmed freeze.
    maxConsecutiveFailures = 3,
    -- Score added per failed challenge.
    failurePoints = 40,
    -- Score added when a single counter stops advancing while others keep
    -- running (targeted thread suspension).
    frozenThreadPoints = 45,
    -- A response slower than this counts as a timeout failure.
    timeoutMs = 22000,
}

-- ---------------------------------------------------------------------------
-- CONFIDENCE SCORE
-- ---------------------------------------------------------------------------
-- The score is the only thing that ever decides a punishment. No detection may
-- ban directly. This is what keeps legitimate players (lag, framework
-- teleports, admin tools) out of the ban list.
AC_Config.scores = {
    -- Points per severity class.
    weights = {
        minor = 3,
        moderate = 10,
        severe = 25,
        impossible = 50,
        crypto = 100,
    },
    -- Passive decay so a single unlucky minute never ends in a ban.
    decayIntervalMs = 60000,
    decayAmount = 2,
    -- Action thresholds.
    alertThreshold = 50,       -- 50+ : log + Discord alert with screenshot
    kickThreshold = 75,        -- 75+ : kick with warning
    softBanThreshold = 85,     -- 85+ : temporary ban
    permanentBanThreshold = 100, -- 100 : permanent ban
    -- Hard floor. The directive forbids bans below 85; this value is clamped
    -- to 85 at load, no matter what is written here.
    minimumBanScore = 85,
    softBanDurationSeconds = 3600,
    -- Three separate confirmed failures of the same category inside this
    -- window escalate the score by one severity step.
    escalationWindowMs = 180000,
}

-- ---------------------------------------------------------------------------
-- BEHAVIOURAL BASELINE
-- ---------------------------------------------------------------------------
AC_Config.calibration = {
    enabled = true,
    -- No punishment of any kind while calibrating. Samples only.
    durationMs = 90000,
    -- Below this many samples a baseline is not trusted and the detector
    -- falls back to conservative hard limits.
    minSamples = 20,
    -- Threshold = mean + sigma * stdDev, per player, per metric.
    sigma = 2.5,
}

AC_Config.behavioral = {
    velocitySamples = 200,
    shotSamples = 50,
    damageSamples = 100,
    killSamples = 100,
    -- Absolute physics ceilings. Used only before a baseline exists and as a
    -- sanity check afterwards: nothing legitimate reaches these.
    hardMaxSpeedOnFoot = 40.0,
    hardMaxSpeedVehicle = 130.0,
    parachuteMaxSpeed = 70.0,
    -- Post-explosion launches are legitimate; speed checks pause this long.
    explosionGraceMs = 2000,
    -- Aimbot signal: headshot share above this over a large enough sample.
    headshotRatioAlert = 0.78,
    headshotMinKills = 50,
    -- Weapon switching faster than this (switches per second sustained) is
    -- the classic rapid-swap aimbot pattern.
    maxWeaponSwitchesPerSecond = 4.0,
    -- Explosions per minute a normal player generates.
    maxExplosionsPerMinute = 12,
    -- Quantisation used when hashing the behavioural fingerprint. Coarser than
    -- the detector so tiny differences do not break matching.
    fingerprintPrecision = 10,
}

-- ---------------------------------------------------------------------------
-- PHYSICS / MOVEMENT
-- ---------------------------------------------------------------------------
AC_Config.physics = {
    -- Client sampling interval. The server validates every report.
    intervalMs = 500,
    -- Implied speed above baseline * this multiplier is a violation.
    teleportMultiplier = 2.0,
    -- Never flag a jump smaller than this many metres, whatever the maths says.
    -- Prevents respawn/garage/spawn-point false positives.
    minTeleportDistance = 25.0,
    -- Health gained between samples without a registered heal event.
    godmodeHealthJump = 5,
    -- Alpha below this with no bypass = invisibility.
    invisibleAlpha = 50,
    -- Ammo going UP without a pickup/heal event.
    ammoIncreasePoints = 55,
    -- Grace after taking damage or an explosion, both of which move players.
    damageGraceMs = 2000,
    -- A single report may be missing for this long before the sample chain is
    -- considered broken (alt-tab, loading screen). No punishment is applied
    -- during the reconnect of the chain.
    sampleGapToleranceMs = 4000,
}

-- ---------------------------------------------------------------------------
-- WEAPON LEDGER
-- ---------------------------------------------------------------------------
AC_Config.weapons = {
    -- Reject damage from a weapon that was never granted through the ledger
    -- or observed in the player's inventory by the framework.
    enforceLedger = true,
    -- Ledger misses inside this many milliseconds after a grant/reload are
    -- tolerated (event ordering).
    ledgerGraceMs = 1500,
    -- Distance tolerance when comparing damage range against the last verified
    -- position. Generous: positions are sampled twice a second.
    rangeTolerance = 1.18,
    -- Rate of fire above baseline * this multiple is suspicious.
    rpmMultiplier = 2.5,
    -- Damage above the weapon's theoretical maximum * this is impossible.
    damageTolerance = 1.25,
    -- A weapon whose ammo counter goes negative with no reported reload.
    ammoPoints = 60,
    defaultMaxRange = 300.0,
}

-- ---------------------------------------------------------------------------
-- ENTITY SANDBOX
-- ---------------------------------------------------------------------------
AC_Config.entity = {
    maxEntitiesPer10s = 8,
    maxEntitiesPer60s = 20,
    -- Blacklisted objects are cancelled before they replicate. This is the
    -- only reliable defence against cages and map-destroying props.
    cancelBlacklistedObjects = true,
    -- Vehicles are deleted rather than silently cancelled, because a cancelled
    -- vehicle spawn desyncs framework garages. Attribution to a player is
    -- required before anything is deleted.
    deleteBlacklistedVehicles = true,
    -- Only enforce when the entity owner is a connected player. Entities owned
    -- by the server or by another resource are left alone.
    requireKnownOwner = true,
    -- Attached-object scan cadence.
    attachScanIntervalMs = 5000,
    -- Objects within this radius of a player ped that look like a cage.
    cageScanRadius = 2.0,
    pointsPerEntityFlood = 20,
    pointsPerCage = 15,
}

-- ---------------------------------------------------------------------------
-- WORLD EVENT GUARDS
-- ---------------------------------------------------------------------------
AC_Config.worldEvents = {
    explosionsPer10s = 3,
    -- An explosion further than this from the sender's last verified position
    -- did not come from that player.
    maxExplosionDistance = 100.0,
    -- Explosion types a player may never create directly.
    blockAllPlayerExplosions = false,
    ptFxPer5s = 20,
    firesPer10s = 5,
    -- Extra explosions beyond the per-10s budget.
    pointsPerExtraExplosion = 30,
    remoteExplosionPoints = 60,
    ptFxFloodPoints = 50,
    fireFloodPoints = 25,
    clearTasksPoints = 35,
    requestControlPoints = 40,
    giveWeaponPoints = 30,
}

-- ---------------------------------------------------------------------------
-- EVIDENCE ENGINE
-- ---------------------------------------------------------------------------
AC_Config.evidence = {
    enabled = true,
    screenshot = true,
    -- Screenshot compression. 0.6 keeps the upload small enough for Discord.
    screenshotQuality = 0.6,
    -- Screenshot upload target. Leave empty to reuse webhooks.detections.
    screenshotWebhook = '',
    -- Minimum milliseconds between two screenshots of the same player.
    screenshotCooldownMs = 45000,
    -- Evidence is only collected at or above the alert threshold.
    threshold = 50,
    -- Discord embed colours per severity bucket.
    colors = {
        low = 16761095,      -- #ffc247 yellow
        medium = 16745216,   -- #ff8c00 orange
        high = 16724787,     -- #ff3b3b red
        critical = 8323072,  -- #7f0000 dark red
    },
}

-- ---------------------------------------------------------------------------
-- DISCORD WEBHOOKS
-- ---------------------------------------------------------------------------
AC_Config.webhooks = {
    username = '101 Hub Anti-Cheat',
    avatarUrl = '',
    -- Main detection feed (required for alerts to appear in Discord).
    detections = '',
    -- Ban and unban audit trail.
    bans = '',
    -- Connect/disconnect trail. Optional.
    connections = '',
    -- Admin actions taken from the dashboard.
    admin = '',
    -- Server-side diagnostic errors. Optional but recommended.
    errors = '',
}

-- ---------------------------------------------------------------------------
-- BANS
-- ---------------------------------------------------------------------------
AC_Config.bans = {
    -- Duration presets, in seconds. 0 means permanent.
    durations = {
        soft = 3600,
        standard = 86400,
        permanent = 0,
    },
    -- Prefix of the generated ban id: 101H-XXXXXXXX
    idPrefix = '101H',
    -- Identifiers that, on their own, are enough to match an existing ban.
    -- Tokens are also matched (see below) because they survive an IP change.
    strongIdentifiers = { 'license', 'license2', 'steam', 'xbl', 'live', 'discord' },
    -- Matching on IP alone is disabled: shared NAT and mobile carriers would
    -- ban innocent players.
    matchIp = false,
    -- Matching on hardware tokens. These are per-install and are the closest
    -- thing FiveM offers to an HWID.
    matchTokens = true,
    -- Show the ban reason to the banned player on the card.
    showReason = true,
}

-- ---------------------------------------------------------------------------
-- BYPASS SYSTEM
-- ---------------------------------------------------------------------------
AC_Config.bypass = {
    -- Default lifetime of a bypass granted through the export.
    defaultDurationSeconds = 10,
    -- Hard ceiling. A bypass longer than this is clamped, so a compromised
    -- framework cannot hand out permanent immunity.
    maxDurationSeconds = 3600,
    -- Console notice whenever a bypass is issued.
    log = true,
}

-- ---------------------------------------------------------------------------
-- ADMIN DASHBOARD
-- ---------------------------------------------------------------------------
AC_Config.admin = {
    command = '101hub',
    -- Key bind to open the dashboard (FiveM control index: 166 = F5, 167 = F6,
    -- 168 = F7, 56 = F9). 56 is F9 as specified.
    keybindControl = 56,
    -- Player list refresh cadence pushed to the dashboard.
    refreshMs = 2000,
    -- Maximum rows sent per refresh.
    maxPlayers = 128,
    -- Maximum bans returned by a search.
    maxBans = 100,
    -- Maximum entries kept in the live detection feed.
    maxFeed = 200,
}

-- ---------------------------------------------------------------------------
-- BLACKLISTS
-- ---------------------------------------------------------------------------
AC_Config.blacklists = {
    -- Vehicles that must never appear on a roleplay server. Hashed at load.
    vehicles = {
        'oppressor', 'oppressor2', 'hydra', 'lazer', 'rhino', 'valkyrie', 'apc',
        'barracks', 'barracks2', 'minitank', 'barrage', 'chernobog', 'halftrack',
        'khanjali', 'scarab', 'scarab2', 'scarab3', 'deluxo', 'thruster',
        'trailersmall2', 'deathbike', 'deathbike2', 'deathbike3', 'dominator4',
        'dominator5', 'dominator6', 'slamtruck', 'monster', 'monster2',
        'monster3', 'monster4', 'monster5', 'insurgent3', 'technical3',
        'veto', 'veto2', 'bruiser', 'bruiser2', 'bruiser3', 'brutus',
        'brutus2', 'brutus3', 'cerberus', 'cerberus2', 'cerberus3',
        'impaler4', 'imperator', 'imperator2', 'imperator3', 'issi7',
        'zhaba', 'rcbandito', 'minitank',
    },

    -- Objects used for cages, map destruction and crash attempts.
    objects = {
        'prop_doghouse_01', 'prop_ld_ferris_wheel', 'prop_windmill_01',
        'prop_carjack', 'p_spinning_anus_s', 'prop_gold_cont_01',
        'p_cablecar_s', 'prop_fnclink_05crnr1', 'hei_prop_carrier_jet',
        'prop_air_bigradar', 'prop_container_01a', 'prop_contnr_pile_01a',
        'prop_trailer_01_new', 'prop_start_gate_01', 'p_tram_crash_s',
        'ce_xr_ctr2', 'prop_cj_big_boat', 'prop_parking_hut_2',
        'stt_prop_stunt_track_start', 'stt_prop_stunt_track_slope45',
        'stt_prop_stunt_track_slope30', 'stt_prop_stunt_track_slope15',
        'stt_prop_stunt_track_short', 'stt_prop_stunt_track_sh45',
        'stt_prop_stunt_track_sh30', 'stt_prop_stunt_track_sh15',
        'stt_prop_stunt_track_otake', 'stt_prop_stunt_track_link',
        'stt_prop_stunt_track_jump', 'stt_prop_stunt_track_hill',
        'stt_prop_stunt_track_funnel', 'stt_prop_stunt_track_fork',
        'stt_prop_stunt_track_cutout', 'stt_prop_stunt_track_bumps',
        'stt_prop_stunt_track_dwuturn', 'stt_prop_stunt_track_dwturn',
        'stt_prop_stunt_track_dwlink', 'stt_prop_stunt_track_dwlink_02',
        'stt_prop_stunt_track_dwslope45', 'stt_prop_stunt_track_dwslope30',
        'stt_prop_stunt_track_dwslope15', 'stt_prop_stunt_track_dwsh15',
        'stt_prop_stunt_track_dwshort', 'stt_prop_stunt_track_exshort',
        'stt_prop_stunt_track_uturn', 'stt_prop_stunt_track_turnice',
        'stt_prop_stunt_track_hill2', 'stt_prop_stunt_track_funlng',
        'stt_prop_stunt_ramp', 'stt_prop_stunt_jump_loop',
        'stt_prop_stunt_jump45', 'stt_prop_stunt_jump30',
        'stt_prop_stunt_jump15', 'stt_prop_stunt_target',
        'stt_prop_stunt_target_small', 'stt_prop_stunt_domino',
        'stt_prop_stunt_soccer_ball', 'stt_prop_stunt_soccer_goal',
        'sr_prop_sr_track_block_01', 'as_prop_as_dwslope30',
        'stt_prop_ramp_adj_flip_m', 'stt_prop_ramp_adj_hloop',
        'stt_prop_ramp_adj_loop', 'stt_prop_ramp_spiral_l',
        'stt_prop_ramp_spiral_m', 'stt_prop_ramp_spiral_s',
        'stt_prop_ramp_spiral_xxl', 'stt_prop_stunt_tube_l',
        'sr_prop_spec_tube_xxs_01a', 'sr_prop_spec_tube_xxs_04a',
        'xs_prop_hamburgher_wl', 'xs_prop_plastic_bottle_wl',
        'p_tram_crash_s',
    },

    -- Ped models used to grief or crash clients.
    peds = {
        'a_c_dolphin', 'a_c_killerwhale', 'a_c_sharktiger', 'a_c_humpback',
        'mp_m_niko_01', 's_m_y_swat_01', 'u_m_y_pogo_01', 'u_m_y_pogo_0',
        'player_one', 'player_two', 'u_m_m_jesus_01', 'u_m_y_babyd',
        'u_m_y_zombie_01', 's_m_y_clown_01', 'mp_f_cocaine_01', 'a_c_chimp',
        'u_m_y_juggernaut_01',
    },

    -- Weapons that must never be obtainable. Anything here is blacklisted for
    -- spawning AND for damage: shooting with one is a ledger violation too.
    weapons = {
        'weapon_heavysniper', 'weapon_heavysniper_mk2', 'weapon_marksmanrifle',
        'weapon_marksmanrifle_mk2', 'weapon_railgun', 'weapon_rayminigun',
        'weapon_raycarbine', 'weapon_raypistol', 'weapon_minigun',
        'weapon_rpg', 'weapon_rpg_2', 'weapon_grenadelauncher',
        'weapon_grenadelauncher_smoke', 'weapon_hominglauncher',
        'weapon_compactlauncher', 'weapon_firework', 'weapon_emplauncher',
        'weapon_orbitalcannon', 'weapon_programmablear',
    },

    -- Explosion types that a player may never create. Values are the GTA V
    -- explosion tag ids used by the explosionEvent payload.
    explosions = {
        [0] = 'GRENADE',
        [1] = 'GRENADELAUNCHER',
        [2] = 'STICKYBOMB',
        [3] = 'MOLOTOV',
        [4] = 'ROCKET',
        [5] = 'TANKSHELL',
        [6] = 'HI_OCTANE',
        [19] = 'SMOKEGRENADELAUNCHER',
        [21] = 'BZGAS',
        [25] = 'PROGRAMMABLEAR',
        [36] = 'RAILGUN',
        [38] = 'FIREWORK',
        [40] = 'PROXMINE',
        [41] = 'VALKYRIE_CANNON',
        [42] = 'AIR_DEFENSE',
        [43] = 'PIPEBOMB',
        [44] = 'VEHICLEMINE',
        [45] = 'EXPLOSIVEAMMO',
        [46] = 'APCSHELL',
        [47] = 'BOMB_CLUSTER',
        [48] = 'BOMB_GAS',
        [49] = 'BOMB_INCENDIARY',
        [50] = 'BOMB_STANDARD',
        [51] = 'TORPEDO',
        [52] = 'TORPEDO_UNDERWATER',
        [53] = 'BOMBUSHKA_CANNON',
        [54] = 'BOMB_CLUSTER_SECONDARY',
        [55] = 'HUNTER_BARRAGE',
        [56] = 'HUNTER_CANNON',
        [57] = 'ROGUE_CANNON',
        [58] = 'MINE_UNDERWATER',
        [59] = 'ORBITAL_CANNON',
        [60] = 'BOMB_STANDARD_WIDE',
        [61] = 'EXPLOSIVEAMMO_SHOTGUN',
        [62] = 'OPPRESSOR2_CANNON',
        [63] = 'MORTAR_KINETIC',
        [70] = 'RAYGUN',
        [72] = 'SCRIPT_MISSILE',
        [73] = 'SCRIPT_MISSILE_LARGE',
        [82] = 'EXP_TAG_SUBMARINE_BIG',
    },

    -- Particle effects used to crash clients or blind players.
    particles = {
        'scr_firework_xmas_burst_rgw',
        'exp_grd_petrol_pump',
        'scr_clown_bul',
        'scr_mich4_firework_trailburst_spawn',
        'blood_shark_attack',
        'td_blood_shotgun',
        'td_blood_throat',
        'blood_melee_punch',
        'blood_exit',
        'blood_chopper',
        'trail_splash_blood',
        'td_blood_stab',
        'blood_armour_heavy',
        'blood_mist',
        'blood_nose',
        'blood_entry_head_sniper',
        'scr_ba_bomb_destroy',
        'scr_clown_appears',
    },

    -- Client event names that only a cheat menu fires. These are added as
    -- client-side tripwires: firing one is reported, never banned on its own.
    cheatEvents = {
        'esx:spawnVehicle',
        'esx:setgroup',
        'bank:deposit',
        'bank:withdraw',
        'AdminMenu:giveCash',
        'NB:recruterplayer',
        'paramedic:revive',
        'esx-qalle-jail:jailPlayer',
        'esx_jobs:caution',
    },

    -- Streamed texture dictionaries used by cheat overlays.
    -- DISABLED by default: this list needs to be curated for YOUR server.
    -- The detection mechanism is complete and tested; the list is data.
    -- Every name you add is checked with HasStreamedTextureDictLoaded.
    textures = {},
    texturesEnabled = false,

    -- Strings that appear in a hooked function's source name once an executor
    -- has replaced a native. Matched case-insensitively against
    -- debug.getinfo(fn, 'S').source / .short_src of the reference natives.
    cheatSignatures = {
        'susano', 'redengine', 'red engine', 'lynx', 'skript', 'eulen',
        'cherax', '2take1', 'stand ', 'hxcheat', 'hx_menu', 'desudo',
        'chocohax', 'impulse', 'fallen', 'n3nye', 'tapatio', 'maestro',
        'hammafia', 'hamhaxia', 'dopameme', 'gamesense', 'fivesense',
        'swagamine', 'lumia', 'lummia', 'quantum', 'oxigen', 's0matic',
    },
}

-- ---------------------------------------------------------------------------
-- DERIVED DATA (do not edit)
-- ---------------------------------------------------------------------------
-- Model name lists are converted to hash keys once, at load, because the
-- server events that report entities give model hashes, not names.

local function toHashSet(list)
    local set = {}
    for _, name in ipairs(list) do
        local hash = GetHashKey(name)
        if hash then
            set[hash] = name
        end
    end
    return set
end

AC_Config.hashes = {
    vehicles = toHashSet(AC_Config.blacklists.vehicles),
    objects = toHashSet(AC_Config.blacklists.objects),
    peds = toHashSet(AC_Config.blacklists.peds),
    weapons = toHashSet(AC_Config.blacklists.weapons),
}

AC_Config.particleHashes = {}
for _, name in ipairs(AC_Config.blacklists.particles) do
    local hash = GetHashKey(name)
    if hash then
        AC_Config.particleHashes[hash] = name
    end
end

-- The hard floor is non-negotiable: nothing in this resource may ban below 85.
if AC_Config.scores.minimumBanScore < 85 then
    AC_Config.scores.minimumBanScore = 85
end
if AC_Config.scores.softBanThreshold < AC_Config.scores.minimumBanScore then
    AC_Config.scores.softBanThreshold = AC_Config.scores.minimumBanScore
end
if AC_Config.scores.permanentBanThreshold < 100 then
    AC_Config.scores.permanentBanThreshold = 100
end
if AC_Config.scores.permanentBanThreshold <= AC_Config.scores.softBanThreshold then
    AC_Config.scores.permanentBanThreshold = AC_Config.scores.softBanThreshold + 1
end
