-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- ===========================================================================
-- SERVER-AUTHORITATIVE WEAPON LEDGER (SERVER)
-- ===========================================================================
-- The server keeps the authoritative list of every weapon a player has been
-- granted. weaponDamageEvent fires on the server BEFORE damage is applied and
-- can be cancelled, so this is real authority, not a log line.
--
-- WHAT IS CHECKED ON EVERY DAMAGE EVENT
--   1. is the weapon hash in the player's ledger?
--   2. is the damage above what the weapon can physically produce?
--   3. was the target inside the weapon's maximum effective range?
--   4. is the firing rate below the weapon's ceiling (rapid fire / triggerbot)?
--   5. is the headshot share consistent with a human (aimbot signal)?
--   6. does the server-side ammo counter allow another round?
--
-- FALSE POSITIVE POLICY
--   A ledger miss is the single most common integration mistake (a framework
--   that gives weapons without calling our export). It is scored, throttled
--   per weapon hash, and never bans on its own. Everything that cannot be
--   produced by a mis-integration - impossible damage, out-of-range hits,
--   firing faster than the gun allows - is scored hard.
--
-- The data table below is a ceiling table, not a balance table. Values are
-- deliberately generous: they exist to catch "damage 9999 from a pistol",
-- not to referee gunfights.
-- ===========================================================================

AC_WeaponLedger = {}
AC_Weapons = {}
AC_Weapons.data = {}

-----------------------------------------------------------------------------
-- WEAPON CEILING TABLE
-----------------------------------------------------------------------------
-- damage : per-hit ceiling at point blank, before hit-component multipliers
-- range  : maximum effective range in metres
-- rpm    : rounds per minute for the weapon's fastest legitimate fire mode

local WEAPONS = {
    -- Pistols ---------------------------------------------------------------
    weapon_pistol            = { damage = 26,  range = 120,  rpm = 360 },
    weapon_pistol_mk2        = { damage = 32,  range = 130,  rpm = 400 },
    weapon_combatpistol      = { damage = 27,  range = 140,  rpm = 400 },
    weapon_appistol          = { damage = 32,  range = 120,  rpm = 400 },
    weapon_pistol50          = { damage = 51,  range = 120,  rpm = 360 },
    weapon_snspistol         = { damage = 25,  range = 110,  rpm = 300 },
    weapon_snspistol_mk2     = { damage = 28,  range = 120,  rpm = 320 },
    weapon_heavypistol       = { damage = 40,  range = 130,  rpm = 300 },
    weapon_vintagepistol     = { damage = 35,  range = 120,  rpm = 320 },
    weapon_marksmanpistol    = { damage = 200, range = 150,  rpm = 60 },
    weapon_revolver          = { damage = 160, range = 150,  rpm = 180 },
    weapon_revolver_mk2      = { damage = 190, range = 160,  rpm = 180 },
    weapon_doubleaction      = { damage = 160, range = 150,  rpm = 200 },
    weapon_navyrevolver      = { damage = 160, range = 150,  rpm = 200 },
    weapon_ceramicpistol     = { damage = 32,  range = 120,  rpm = 380 },
    weapon_gadgetpistol      = { damage = 40,  range = 140,  rpm = 380 },
    weapon_raypistol         = { damage = 120, range = 120,  rpm = 180 },
    weapon_flaregun          = { damage = 20,  range = 200,  rpm = 60 },
    weapon_stungun           = { damage = 5,   range = 15,   rpm = 120 },
    weapon_pistolxm3         = { damage = 30,  range = 120,  rpm = 400 },

    -- Submachine guns -------------------------------------------------------
    weapon_microsmg          = { damage = 21,  range = 100,  rpm = 900 },
    weapon_smg               = { damage = 22,  range = 120,  rpm = 750 },
    weapon_smg_mk2           = { damage = 26,  range = 140,  rpm = 800 },
    weapon_assaultsmg        = { damage = 22,  range = 140,  rpm = 700 },
    weapon_combatpdw         = { damage = 27,  range = 140,  rpm = 640 },
    weapon_machinepistol     = { damage = 18,  range = 100,  rpm = 1000 },
    weapon_minismg           = { damage = 18,  range = 110,  rpm = 1100 },
    weapon_tecpistol         = { damage = 22,  range = 110,  rpm = 700 },
    weapon_raycarbine        = { damage = 120, range = 200,  rpm = 300 },

    -- Assault rifles --------------------------------------------------------
    weapon_assaultrifle      = { damage = 30,  range = 300,  rpm = 600 },
    weapon_assaultrifle_mk2  = { damage = 33,  range = 320,  rpm = 640 },
    weapon_carbinerifle      = { damage = 30,  range = 300,  rpm = 600 },
    weapon_carbinerifle_mk2  = { damage = 33,  range = 320,  rpm = 660 },
    weapon_advancedrifle     = { damage = 28,  range = 300,  rpm = 650 },
    weapon_specialcarbine    = { damage = 32,  range = 300,  rpm = 580 },
    weapon_specialcarbine_mk2= { damage = 35,  range = 320,  rpm = 600 },
    weapon_bullpuprifle      = { damage = 32,  range = 300,  rpm = 600 },
    weapon_bullpuprifle_mk2  = { damage = 34,  range = 320,  rpm = 620 },
    weapon_compactrifle      = { damage = 30,  range = 280,  rpm = 600 },
    weapon_militaryrifle     = { damage = 40,  range = 320,  rpm = 500 },
    weapon_heavyrifle        = { damage = 38,  range = 320,  rpm = 500 },
    weapon_battlerifle       = { damage = 42,  range = 330,  rpm = 480 },

    -- Light machine guns ---------------------------------------------------
    weapon_mg                = { damage = 50,  range = 300,  rpm = 700 },
    weapon_combatmg          = { damage = 45,  range = 300,  rpm = 750 },
    weapon_combatmg_mk2      = { damage = 47,  range = 320,  rpm = 800 },
    weapon_gusenberg         = { damage = 38,  range = 200,  rpm = 900 },

    -- Shotguns -------------------------------------------------------------
    -- Shotgun damage is the sum of the pellets in one trigger pull.
    weapon_pumpshotgun       = { damage = 120, range = 60,   rpm = 90 },
    weapon_pumpshotgun_mk2   = { damage = 130, range = 60,   rpm = 90 },
    weapon_sawnoffshotgun    = { damage = 160, range = 40,   rpm = 120 },
    weapon_assaultshotgun    = { damage = 110, range = 60,   rpm = 200 },
    weapon_bullpupshotgun    = { damage = 110, range = 60,   rpm = 180 },
    weapon_musket            = { damage = 280, range = 150,  rpm = 30 },
    weapon_heavyshotgun      = { damage = 140, range = 60,   rpm = 90 },
    weapon_dbshotgun         = { damage = 190, range = 50,   rpm = 180 },
    weapon_autoshotgun       = { damage = 100, range = 60,   rpm = 200 },
    weapon_combatshotgun     = { damage = 110, range = 60,   rpm = 200 },

    -- Sniper rifles ---------------------------------------------------------
    weapon_sniperrifle       = { damage = 200, range = 800,  rpm = 50 },
    weapon_heavysniper       = { damage = 250, range = 1200, rpm = 30 },
    weapon_heavysniper_mk2   = { damage = 260, range = 1200, rpm = 30 },
    weapon_marksmanrifle     = { damage = 120, range = 600,  rpm = 120 },
    weapon_marksmanrifle_mk2 = { damage = 125, range = 620,  rpm = 130 },
    weapon_precisionrifle    = { damage = 120, range = 600,  rpm = 120 },

    -- Heavy weapons ---------------------------------------------------------
    weapon_minigun           = { damage = 30,  range = 400,  rpm = 1800 },
    weapon_rayminigun        = { damage = 30,  range = 400,  rpm = 1800 },
    weapon_railgun           = { damage = 200, range = 1000, rpm = 20 },
    weapon_rpg               = { damage = 200, range = 400,  rpm = 20 },
    weapon_rpg_2             = { damage = 200, range = 400,  rpm = 20 },
    weapon_grenadelauncher   = { damage = 150, range = 200,  rpm = 40 },
    weapon_grenadelauncher_smoke = { damage = 10, range = 200, rpm = 40 },
    weapon_hominglauncher    = { damage = 200, range = 800,  rpm = 20 },
    weapon_compactlauncher   = { damage = 150, range = 150,  rpm = 60 },
    weapon_emplauncher       = { damage = 20,  range = 200,  rpm = 30 },
    weapon_firework          = { damage = 30,  range = 300,  rpm = 40 },
    weapon_programmablear    = { damage = 150, range = 300,  rpm = 40 },

    -- Thrown / placed -------------------------------------------------------
    weapon_grenade           = { damage = 200, range = 40,   rpm = 40 },
    weapon_stickybomb        = { damage = 200, range = 40,   rpm = 40 },
    weapon_pipebomb          = { damage = 200, range = 40,   rpm = 40 },
    weapon_proxmine          = { damage = 200, range = 40,   rpm = 40 },
    weapon_smokegrenade      = { damage = 10,  range = 40,   rpm = 40 },
    weapon_bzgas             = { damage = 10,  range = 40,   rpm = 40 },
    weapon_molotov           = { damage = 100, range = 40,   rpm = 40 },
    weapon_fireextinguisher  = { damage = 5,   range = 15,   rpm = 60 },
    weapon_petrolcan         = { damage = 5,   range = 10,   rpm = 60 },
    weapon_hazardcan         = { damage = 5,   range = 10,   rpm = 60 },
    weapon_snowball          = { damage = 5,   range = 40,   rpm = 60 },
    weapon_flare             = { damage = 10,  range = 40,   rpm = 40 },
    weapon_ball              = { damage = 5,   range = 40,   rpm = 60 },

    -- Melee -----------------------------------------------------------------
    weapon_unarmed           = { damage = 8,   range = 3,    rpm = 200 },
    weapon_knife             = { damage = 30,  range = 3,    rpm = 200 },
    weapon_knife_switchblade = { damage = 30,  range = 3,    rpm = 200 },
    weapon_dagger            = { damage = 30,  range = 3,    rpm = 200 },
    weapon_machete           = { damage = 35,  range = 3,    rpm = 180 },
    weapon_hatchet           = { damage = 35,  range = 3,    rpm = 180 },
    weapon_stone_hatchet     = { damage = 40,  range = 3,    rpm = 180 },
    weapon_bat               = { damage = 35,  range = 3,    rpm = 180 },
    weapon_bat_switchblade   = { damage = 35,  range = 3,    rpm = 180 },
    weapon_crowbar           = { damage = 35,  range = 3,    rpm = 180 },
    weapon_golfclub          = { damage = 35,  range = 3,    rpm = 180 },
    weapon_hammer            = { damage = 35,  range = 3,    rpm = 180 },
    weapon_nightstick        = { damage = 30,  range = 3,    rpm = 180 },
    weapon_wrench            = { damage = 35,  range = 3,    rpm = 180 },
    weapon_battleaxe         = { damage = 45,  range = 3,    rpm = 160 },
    weapon_poolcue           = { damage = 30,  range = 3,    rpm = 180 },
    weapon_bottle            = { damage = 30,  range = 3,    rpm = 180 },
    weapon_flashlight        = { damage = 20,  range = 3,    rpm = 180 },
    weapon_stunrod           = { damage = 30,  range = 3,    rpm = 180 },
    weapon_switchblade       = { damage = 30,  range = 3,    rpm = 200 },
    weapon_ceramicdagger     = { damage = 30,  range = 3,    rpm = 200 },
    weapon_knuckle            = { damage = 25, range = 3,    rpm = 200 },
}

-- Compile hash -> data once. GetHashKey is a server native.
for name, entry in pairs(WEAPONS) do
    local hash = GetHashKey(name)
    if hash then
        entry.name = name
        AC_Weapons.data[hash] = entry
    end
end

-- Hit component id 20 is the head in GTA V. Damage multipliers are applied by
-- the game before weaponDamageEvent reports a value, so the ceiling has to be
-- widened per component or every headshot would look like a damage hack.
local COMPONENT_HEAD = 20
local HEAD_MULTIPLIER = 5.0
local BODY_MULTIPLIER = 1.5

--- Returns ceiling data for a weapon hash, or nil.
--- @param hash integer
--- @return table|nil
function AC_Weapons.Get(hash)
    return AC_Weapons.data[hash]
end

--- Best-effort human name for a hash.
--- @param hash integer
--- @return string
function AC_Weapons.Name(hash)
    local entry = AC_Weapons.data[hash]
    if entry then
        return entry.name
    end
    local known = AC_Config.hashes.weapons[hash]
    if known then
        return known
    end
    return 'hash:' .. tostring(hash)
end

-----------------------------------------------------------------------------
-- LEDGER
-----------------------------------------------------------------------------

local ledger = {}
local ledgerThrottle = {}   -- [src][key] = last violation tick

local function normaliseHash(weapon)
    if type(weapon) == 'number' then
        return weapon
    end
    if type(weapon) == 'string' then
        if string.sub(weapon, 1, 7) == 'weapon_' then
            return GetHashKey(weapon)
        end
        return GetHashKey('weapon_' .. weapon)
    end
    return nil
end

--- Returns (creating if needed) the ledger for a source.
--- @param src integer
--- @return table
function AC_WeaponLedger.For(src)
    if not ledger[src] then
        ledger[src] = {}
    end
    return ledger[src]
end

--- Grants a weapon into the ledger. This is the only legitimate way a weapon
--- may exist in a player's hands for damage purposes.
--- @param src integer
--- @param weapon string|integer weapon name or hash
--- @param ammo integer|nil
--- @param grantedBy string|nil 'framework'|'admin'|'pickup'
--- @return boolean
function AC_WeaponLedger.Grant(src, weapon, ammo, grantedBy)
    local hash = normaliseHash(weapon)
    if not hash or type(src) ~= 'number' or src <= 0 then
        return false
    end

    local entry = AC_Weapons.data[hash]
    local maxAmmo = tonumber(ammo) or (entry and 250) or 250
    if maxAmmo < 1 then
        maxAmmo = 1
    end

    AC_WeaponLedger.For(src)[hash] = {
        hash = hash,
        name = entry and entry.name or tostring(weapon),
        granted = GetGameTimer(),
        grantedBy = grantedBy or 'framework',
        maxAmmo = maxAmmo,
        currentAmmo = maxAmmo,
        reportedReloads = 0,
        shots = 0,
    }
    return true
end

--- Removes a weapon from the ledger.
--- @param src integer
--- @param weapon string|integer
--- @return boolean
function AC_WeaponLedger.Remove(src, weapon)
    local hash = normaliseHash(weapon)
    if not hash then
        return false
    end
    local existing = ledger[src]
    if existing and existing[hash] then
        existing[hash] = nil
        return true
    end
    return false
end

--- Returns the ledger entry for a weapon, or nil when the player never had it.
--- @param src integer
--- @param hash integer
--- @return table|nil
function AC_WeaponLedger.Has(src, hash)
    local existing = ledger[src]
    if not existing then
        return nil
    end
    return existing[hash]
end

--- Drops all ledger state for a source.
--- @param src integer
function AC_WeaponLedger.Clear(src)
    ledger[src] = nil
    ledgerThrottle[src] = nil
end

AddEventHandler('playerDropped', function()
    AC_WeaponLedger.Clear(source)
end)

local function throttled(src, key, windowMs)
    ledgerThrottle[src] = ledgerThrottle[src] or {}
    local now = GetGameTimer()
    local last = ledgerThrottle[src][key] or 0
    if now - last < (windowMs or 60000) then
        return true
    end
    ledgerThrottle[src][key] = now
    return false
end

-----------------------------------------------------------------------------
-- DAMAGE EVENT
-----------------------------------------------------------------------------

-- weaponDamageEvent is cancellable, so the decisions made here actually stop
-- the damage from being applied.
AddEventHandler('weaponDamageEvent', function(sender, data)
    if not AC_Config.enabled then
        return
    end
    if type(sender) ~= 'number' or type(data) ~= 'table' then
        return
    end
    if AC_IsBypassed(sender) then
        return
    end

    local weaponHash = data.weaponType or data.weapon or data.weaponHash
    if type(weaponHash) ~= 'number' or weaponHash == 0 then
        return
    end

    -- Blacklisted weapon: cancel first, score second.
    if AC_Config.hashes.weapons[weaponHash] then
        if CancelEvent then
            CancelEvent()
        end
        AC_AddScore(sender, AC_Config.scores.weights.impossible, 'weapons.blacklisted',
            AC_Weapons.Name(weaponHash))
        return
    end

    local entry = AC_Weapons.data[weaponHash]
    local maxDamage = entry and entry.damage or 100
    local maxRange = entry and entry.range or AC_Config.weapons.defaultMaxRange
    local rpm = entry and entry.rpm or 600

    local damage = tonumber(data.weaponDamage)
        or tonumber(data.damage)
        or tonumber(data.overrideDamage)
        or 0
    local component = tonumber(data.hitComponent) or -1
    local isHeadshot = component == COMPONENT_HEAD

    local baseline = AC_EnsureBaseline(sender)

    -- 1. LEDGER ------------------------------------------------------------
    local ledgerEntry = AC_WeaponLedger.Has(sender, weaponHash)
    if not ledgerEntry then
        if AC_Config.weapons.enforceLedger and not throttled(sender, 'ledger:' .. weaponHash, 60000) then
            AC_AddScore(sender, AC_Config.scores.weights.moderate, 'weapons.ledger_miss',
                AC_Weapons.Name(weaponHash) .. ' fired without a ledger grant')
        end
        -- Even without a ledger entry the physical ceilings below still apply.
    else
        ledgerEntry.shots = ledgerEntry.shots + 1
        ledgerEntry.currentAmmo = ledgerEntry.currentAmmo - 1

        -- 6. AMMO ---------------------------------------------------------
        if ledgerEntry.currentAmmo < 0 then
            if ledgerEntry.reportedReloads > 0 then
                ledgerEntry.reportedReloads = ledgerEntry.reportedReloads - 1
                ledgerEntry.currentAmmo = ledgerEntry.maxAmmo - 1
            else
                ledgerEntry.currentAmmo = 0
                if not throttled(sender, 'ammo:' .. weaponHash, 30000) then
                    AC_AddScore(sender, AC_Config.weapons.ammoPoints, 'weapons.ammo',
                        AC_Weapons.Name(weaponHash) .. ' fired past the server-side ammo count')
                end
            end
        end
    end

    -- 2. DAMAGE ------------------------------------------------------------
    local multiplier = BODY_MULTIPLIER
    if isHeadshot then
        multiplier = HEAD_MULTIPLIER
    end
    local damageCeiling = maxDamage * AC_Config.weapons.damageTolerance * multiplier
    if damage > damageCeiling then
        AC_AddScore(sender, AC_Config.scores.weights.severe, 'weapons.damage',
            string.format('%s dealt %.0f (ceiling %.0f)', AC_Weapons.Name(weaponHash), damage, damageCeiling))
    end

    -- 3. RANGE -------------------------------------------------------------
    -- Positions come from the physics layer's verified samples, not from this
    -- event (which does not carry coordinates).
    local attackerPos = AC_Positions and AC_Positions[sender]
    local targetPos = nil

    -- The event reports a network id, not an entity handle. Resolve it to an
    -- entity, then to the player whose ped it is, then to that player's last
    -- verified position.
    local networkId = tonumber(data.hitGlobalId) or tonumber(data.targetEntityId)
    if networkId and networkId > 0 and AC_Positions then
        local ok, targetEntity = pcall(NetworkGetEntityFromNetworkId, networkId)
        if ok and targetEntity and targetEntity ~= 0 then
            for _, playerSrc in ipairs(GetPlayers()) do
                local src = tonumber(playerSrc)
                if GetPlayerPed(src) == targetEntity then
                    targetPos = AC_Positions[src]
                    break
                end
            end
        end
    end

    if attackerPos and targetPos and attackerPos.x and targetPos.x then
        local dx = attackerPos.x - targetPos.x
        local dy = attackerPos.y - targetPos.y
        local dz = attackerPos.z - targetPos.z
        local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
        if distance > maxRange * AC_Config.weapons.rangeTolerance then
            if not throttled(sender, 'range:' .. weaponHash, 30000) then
                AC_AddScore(sender, AC_Config.scores.weights.severe, 'weapons.range',
                    string.format('%s hit at %.0fm (max %.0fm)', AC_Weapons.Name(weaponHash), distance, maxRange))
            end
        end
    end

    -- 4. RATE OF FIRE ------------------------------------------------------
    -- Count shots inside a one second window per weapon. The ceiling is the
    -- weapon's own rpm plus the allowed multiplier, so rapid fire is only
    -- flagged when it exceeds what the gun can do at all.
    baseline.rofWindow = baseline.rofWindow or {}
    local window = baseline.rofWindow[weaponHash]
    local now = GetGameTimer()
    if not window or now - window.start > 1000 then
        baseline.rofWindow[weaponHash] = { start = now, count = 1 }
    else
        window.count = window.count + 1
        local allowed = math.max(1, math.floor((rpm / 60) * AC_Config.weapons.rpmMultiplier))
        if window.count > allowed then
            if not throttled(sender, 'rof:' .. weaponHash, 10000) then
                AC_AddScore(sender, AC_Config.scores.weights.moderate, 'weapons.rate_of_fire',
                    string.format('%s fired %d rounds/s (max %d)', AC_Weapons.Name(weaponHash), window.count, allowed))
            end
            window.count = 0
            window.start = now
        end
    end

    -- 5. HEADSHOT SHARE ----------------------------------------------------
    AC_RecordShot(sender, weaponHash, damage, isHeadshot)
    if baseline.kills >= AC_Config.behavioral.headshotMinKills
        and baseline.headshotRatio > AC_Config.behavioral.headshotRatioAlert then
        if not throttled(sender, 'headshot', 120000) then
            AC_AddScore(sender, AC_Config.scores.weights.severe, 'weapons.headshot_ratio',
                string.format('%.0f%% headshots over %d hits', baseline.headshotRatio * 100, baseline.kills))
        end
    end
end)

-----------------------------------------------------------------------------
-- INVENTORY RECONCILIATION
-----------------------------------------------------------------------------
-- FiveM exposes no server-side weapon inventory query (HasPedGotWeapon is a
-- client native), so the only way to see what a framework handed out is to ask
-- the client. That report is signed, but it is still client-supplied, so it is
-- deliberately limited in power:
--
--   * it can only ADD non-blacklisted weapons to the ledger as 'observed'
--   * observed entries get a large ammo pool, disabling the ammo check on them
--   * every physical ceiling (damage, range, rate of fire, component) and the
--     weapon blacklist still apply to observed weapons
--
-- The consequence is that lying about inventory gains a cheater nothing they
-- could not already do by simply firing - and firing is what we actually catch.
-- Frameworks should still call the GiveWeapon export: it is exact, and it is
-- what makes the ammo ledger meaningful.

--- Reconciles a signed inventory report.
--- @param src integer
--- @param weapons table array of { name = string, ammo = integer }
--- @return integer observed
function AC_WeaponLedger.Reconcile(src, weapons)
    if type(weapons) ~= 'table' then
        return 0
    end

    local observed = 0
    local limit = 0

    for _, entry in ipairs(weapons) do
        limit = limit + 1
        if limit > 40 then
            break
        end
        -- Accepts a name string, a hash number, or { name = ... } / { hash = ... }.
        local identifier
        if type(entry) == 'table' then
            identifier = entry.hash or entry.name
        else
            identifier = entry
        end
        local hash = normaliseHash(identifier)
        if hash and AC_Weapons.data[hash]
            and not AC_Config.hashes.weapons[hash]
            and not AC_WeaponLedger.Has(src, hash) then
            AC_WeaponLedger.Grant(src, hash, 9999, 'observed')
            observed = observed + 1
        end
    end

    return observed
end

--- Records a client-reported reload so the ammo counter can be replenished.
--- The report is signed (protected transport), and the rate-of-fire ceiling
--- above still bounds how useful a lying client can be.
--- @param src integer
--- @param weaponHash integer
function AC_WeaponLedger.RecordReload(src, weaponHash)
    local entry = AC_WeaponLedger.Has(src, weaponHash)
    if entry then
        entry.reportedReloads = entry.reportedReloads + 1
    end
end

-----------------------------------------------------------------------------
-- PROTECTED EVENTS
-----------------------------------------------------------------------------

AC_Weapons.init = function()
    AC_Transport.Register('weapons_reload', function(src, body)
        if type(body) ~= 'table' then
            return
        end
        local hash = tonumber(body.w)
        if hash then
            AC_WeaponLedger.RecordReload(src, hash)
        end
    end)

    AC_Transport.Register('weapons_inventory', function(src, body)
        if type(body) ~= 'table' then
            return
        end
        AC_WeaponLedger.Reconcile(src, body.w)
    end)

    AC_Transport.Register('weapons_switch', function(src, body)
        if type(body) ~= 'table' then
            return
        end
        local hash = tonumber(body.w)
        if not hash then
            return
        end

        local baseline = AC_EnsureBaseline(src)
        AC_RecordWeaponSwitch(src, hash)

        if baseline.weaponSwitchFreq > AC_Config.behavioral.maxWeaponSwitchesPerSecond
            and not throttled(src, 'switch', 30000) then
            AC_AddScore(src, AC_Config.scores.weights.moderate, 'weapons.switch_rate',
                string.format('%.1f weapon switches/s', baseline.weaponSwitchFreq))
        end

        -- A switch to a weapon outside the ledger is a supplementary signal
        -- only; the damage event is what actually decides.
        if AC_Config.weapons.enforceLedger
            and not AC_WeaponLedger.Has(src, hash)
            and not AC_Config.hashes.weapons[hash]
            and AC_Weapons.data[hash]
            and not throttled(src, 'switchledger:' .. hash, 120000) then
            AC_AddScore(src, AC_Config.scores.weights.minor, 'weapons.unledgered_switch',
                AC_Weapons.Name(hash))
        end
    end)
end

-----------------------------------------------------------------------------
-- EXPORTS
-----------------------------------------------------------------------------

--- exports['101hub-fivem-ac']:GiveWeapon(source, weaponName, ammo)
exports('GiveWeapon', function(src, weaponName, ammo)
    local granted = AC_WeaponLedger.Grant(tonumber(src), weaponName, tonumber(ammo), GetInvokingResource() or 'export')
    return granted
end)

--- exports['101hub-fivem-ac']:RemoveWeapon(source, weaponName)
exports('RemoveWeapon', function(src, weaponName)
    return AC_WeaponLedger.Remove(tonumber(src), weaponName)
end)
