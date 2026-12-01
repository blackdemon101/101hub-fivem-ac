# 101 Hub FiveM Anti-Cheat

**Developed by Black Demon** | [github.com/blackdemon101](https://github.com/blackdemon101/101hub-fivem-ac)

> Behavioural-baseline anti-cheat with server-side authority, cryptographic event
> transport and a confidence-score system that cannot ban below 85 points.

- **Resource name:** `101hub-fivem-ac`
- **License:** MIT — Copyright (c) 2026 101 Hub | Developed by Black Demon

---

## Table of contents

1. [Prerequisites](#prerequisites)
2. [Step 1 — Download & place](#step-1--download--place)
3. [Step 2 — Database setup](#step-2--database-setup)
4. [Step 3 — server.cfg](#step-3--servercfg)
5. [Step 4 — Configure sv_config.lua](#step-4--configure-sv_configlua)
6. [Step 5 — Admin ACE permissions](#step-5--admin-ace-permissions)
7. [Step 6 — Framework integration](#step-6--framework-integration)
8. [Step 7 — Opening the dashboard](#step-7--opening-the-dashboard)
9. [Step 8 — Admin commands](#step-8--admin-commands)
10. [Threat model — what this can and cannot do](#threat-model--what-this-can-and-cannot-do)
11. [How the twelve layers work](#how-the-twelve-layers-work)
12. [Troubleshooting](#troubleshooting)

---

## Prerequisites

| Requirement | Notes |
|---|---|
| **FiveM server artifacts build 7290 or newer** | `weaponDamageEvent`, `entityCreating`, `ptFxEvent` and `GetPlayerTokens` are all required. Older builds silently lose layers. |
| **OneSync Infinity enabled** | `set onesync on` in `server.cfg`. The entity sandbox and physics validator need server-side entity ownership. |
| **[oxmysql](https://github.com/overextended/oxmysql)** | `ensure oxmysql` **before** this resource. Provides the ban vault. |
| **[screenshot-basic](https://github.com/citizenfx/screenshot-basic)** | `ensure screenshot-basic` before this resource. Provides evidence screenshots. |
| **MySQL 5.7+ or MariaDB 10.4+** | For the ban vault and session log. |
| **Lua 5.4** | Declared in `fxmanifest.lua` (`lua54 'yes'`). |

> **Both dependencies are declared in `fxmanifest.lua`.** If either is missing
> the resource refuses to start — that is deliberate: an anti-cheat that boots
> while its ban vault is absent is worse than one that does not boot at all.

---

## Step 1 — Download & place

```bash
cd resources/[security]
git clone https://github.com/blackdemon101/101hub-fivem-ac.git
```

Your tree must look exactly like this:

```
resources/
└── [security]/
    └── 101hub-fivem-ac/
        ├── fxmanifest.lua
        ├── config/sv_config.lua
        ├── server/*.lua
        ├── client/*.lua
        ├── sql/101hub_ac.sql
        └── web/dist/*
```

The folder name **must** be `101hub-fivem-ac`. Several exports are addressed as
`exports['101hub-fivem-ac']:...`.

---

## Step 2 — Database setup

### Option A — phpMyAdmin

1. Open phpMyAdmin and select your server's database in the left sidebar.
2. Open the **Import** tab.
3. Choose `sql/101hub_ac.sql` from the resource folder.
4. Leave the character set on `utf8mb4` and press **Go**.
5. You should see three new tables: `101hub_bans`, `101hub_sessions`,
   `101hub_fingerprints`.

### Option B — HeidiSQL

1. Connect to your MySQL server and select the database.
2. **File → Run SQL file…**, choose `sql/101hub_ac.sql`.
3. Press **F9** to execute. Refresh the table list.

### Option C — command line

```bash
mysql -u root -p your_database_name < sql/101hub_ac.sql
```

Verify:

```sql
SHOW TABLES LIKE '101hub_%';
```

You should get three rows.

> The vault also creates these tables itself on first start (idempotent
> `CREATE TABLE IF NOT EXISTS`). Importing manually is still recommended, so the
> indices exist before the first ban is written.

---

## Step 3 — server.cfg

Copy this block. Order matters.

```cfg
# --- 101 Hub Anti-Cheat -------------------------------------------
set onesync on

ensure oxmysql
ensure screenshot-basic

# Load the anti-cheat BEFORE all gameplay resources so its entity and damage
# hooks are registered first.
ensure 101hub-fivem-ac
# -------------------------------------------------------------------------
```

```cfg
# Admin group (see Step 5)
add_ace group.admin 101hub.admin allow
add_ace group.admin 101hub.bypass allow

# Replace with YOUR license identifier.
add_principal identifier.license:xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx group.admin
```

> **Why before everything else:** `entityCreating` and `weaponDamageEvent` are
> delivered to handlers in load order. Loading last means the anti-cheat sees the
> entity *after* other resources have already reacted to it.

---

## Step 4 — Configure `sv_config.lua`

Everything tunable lives in `config/sv_config.lua`, which is loaded as a
**server script**. The client never receives any of these values.

### 4.1 Branding — `AC_Config.brand`

| Key | Meaning |
|---|---|
| `name` | Shown in the console banner. |
| `appealUrl` | Printed on the ban card and in the ban embed. **Set this to your Discord invite.** |
| `consolePrefix` | Colourised console prefix. |

### 4.2 Master switches

| Key | Meaning |
|---|---|
| `AC_Config.debug` | Verbose console output. `false` in production. Ban/kick/error lines always print. |
| `AC_Config.enabled` | `false` idles every detector but keeps the connect ban gate running. |
| `AC_Config.requireIdentifiers` | Identifiers a player must present to join. Default: `license` + `fivem`. |

### 4.3 Discord webhooks — `AC_Config.webhooks`

| Key | What it receives |
|---|---|
| `detections` | **Required for alerts.** Detection embeds with screenshots, plus fingerprint-match reviews. |
| `bans` | Ban and unban audit trail. |
| `connections` | Connect/refuse log. |
| `admin` | Dashboard actions (ban, kick, bypass, unban, score reset). |
| `errors` | Server-side diagnostics. |

Leave a webhook as `''` to disable that channel. The anti-cheat never crashes on
a missing webhook; it simply does not send.

### 4.4 Confidence score — `AC_Config.scores`

This is the heart of the false-positive policy.

| Key | Default | Meaning |
|---|---|---|
| `weights.minor` | 3 | Slight anomaly. |
| `weights.moderate` | 10 | Clearly outside the player's baseline. |
| `weights.severe` | 25 | Physically implausible but not impossible. |
| `weights.impossible` | 50 | Physics violation (noclip, invincibility). |
| `weights.crypto` | 100 | Bad HMAC. Instant permanent ban. |
| `alertThreshold` | 50 | Log + Discord alert with screenshot. |
| `kickThreshold` | 75 | Kick with warning. |
| `softBanThreshold` | 85 | Temporary ban. **Cannot be set below 85.** |
| `permanentBanThreshold` | 100 | Permanent. Cannot be set below 100. |
| `decayIntervalMs` / `decayAmount` | 60000 / 2 | −2 points per minute with no violation. |
| `minimumBanScore` | 85 | Hard floor; clamped at load no matter what is written. |
| `softBanDurationSeconds` | 3600 | Length of a score-triggered ban. |

> **Never lower `softBanThreshold`.** It is clamped in code for a reason: below
> 85 you are banning on a single unlucky minute.

### 4.5 Calibration — `AC_Config.calibration`

| Key | Default | Meaning |
|---|---|---|
| `enabled` | `true` | Calibrate before judging. |
| `durationMs` | 90000 | 90 seconds of sample collection with **zero punishment**. |
| `minSamples` | 20 | Below this the baseline is not trusted and conservative hard limits apply instead. |
| `sigma` | 2.5 | Threshold = mean + `sigma` × stdDev, per player, per metric. |

### 4.6 Behavioural / physics ceilings — `AC_Config.behavioral`, `AC_Config.physics`

| Key | Meaning |
|---|---|
| `hardMaxSpeedOnFoot` | Absolute sanity ceiling (40 m/s). Used before a baseline exists. |
| `hardMaxSpeedVehicle` | Same, in a vehicle (130 m/s). |
| `parachuteMaxSpeed` | 70 m/s. |
| `explosionGraceMs` | Speed checks pause after a blast (2 s). |
| `minTeleportDistance` | Never flag a jump under this many metres (25 m) — respawns and garages. |
| `sampleGapToleranceMs` | Alt-tab / loading screen tolerance (4 s). |
| `invisibleAlpha` | Alpha below which a ped counts as invisible (50). |

### 4.7 Weapon ledger — `AC_Config.weapons`

| Key | Meaning |
|---|---|
| `enforceLedger` | `true` scores weapons that were never granted. Set `false` while you are still integrating a framework. |
| `rangeTolerance` | 1.18 → 18 % slop on the range table (positions are sampled twice a second). |
| `rpmMultiplier` | 2.5 → only flag fire rates a weapon physically cannot reach. |
| `damageTolerance` | 1.25 on top of the per-component multiplier. |
| `ammoPoints` | 60 → score for firing past the server-side ammo count. |

The weapon ceiling table itself (`server/sv_weapons.lua` → `WEAPONS`) covers
every GTA V weapon: damage, effective range in metres, and rounds per minute.
Values are **ceilings**, not balance numbers.

### 4.8 Entity sandbox — `AC_Config.entity`

| Key | Meaning |
|---|---|
| `maxEntitiesPer10s` / `maxEntitiesPer60s` | 8 / 20. Exceeding cancels the entity and scores. |
| `cancelBlacklistedObjects` | Cancel before replication — this is what stops cages. |
| `deleteBlacklistedVehicles` | Delete instead of cancel, so garages do not desync. |
| `cageScanRadius` | 2.0 m. |
| `attachScanIntervalMs` | 5000 ms. |

### 4.9 Blacklists — `AC_Config.blacklists`

| Key | Content |
|---|---|
| `vehicles` | Weaponised / griefing vehicles. Hashed at load. |
| `objects` | Cage and map-destruction props. |
| `peds` | Models used to crash clients. |
| `weapons` | Weapons that may never be obtained; damage with one is also rejected. |
| `explosions` | Explosion tag ids that a player may never create. |
| `particles` | Crash/blind particle effects. |
| `cheatEvents` | Event names only cheat menus fire. |
| `textures` | **Empty by default.** Streamed dictionary names used by cheat overlays. Fill in the ones you actually see, then set `texturesEnabled = true`. |
| `cheatSignatures` | Substrings matched against hooked function sources. |

> **On `textures`:** this list is data, not a threshold, and shipping a guessed
> list would produce noise. The scanning mechanism is complete; the names must
> come from your own server. An empty list means that one check is idle, and the
> startup banner says so explicitly.

### 4.10 Bans — `AC_Config.bans`

| Key | Meaning |
|---|---|
| `durations.soft` / `standard` / `permanent` | 3600 / 86400 / 0 seconds. |
| `strongIdentifiers` | Identifiers that alone match a ban: `license`, `license2`, `steam`, `xbl`, `live`, `discord`. |
| `matchTokens` | `true` — per-install tokens survive an IP change. |
| `matchIp` | **`false`** — shared NAT would ban innocent players. Leave it off. |
| `showReason` | Show the reason on the ban card. |

### 4.11 Evidence — `AC_Config.evidence`

| Key | Meaning |
|---|---|
| `screenshot` | Attach a client screenshot to detections. |
| `screenshotQuality` | 0.6 keeps uploads inside Discord's limits. |
| `screenshotCooldownMs` | 45000 — one screenshot per player per 45 s. |
| `threshold` | 50 — evidence is only collected at or above the alert threshold. |

### 4.12 Framework mode

There is no `framework = 'esx'|'qb'` switch, deliberately. The anti-cheat does
not guess at framework internals; it exposes four exports (see Step 6) and the
framework calls them. That works identically on ESX, QBCore, qbox or a custom
stack.

---

## Step 5 — Admin ACE permissions

### Plain server.cfg

```cfg
add_ace group.admin 101hub.admin allow
add_ace group.admin 101hub.bypass allow
add_principal identifier.license:xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx group.admin
add_principal identifier.discord:123456789012345678 group.admin
```

* `101hub.admin` — opens the dashboard and authorises every action.
* `101hub.bypass` — the holder is never scored. **Grant this only to staff**,
  and remember it is a permanent immunity, unlike a bypass token.

Get a player's identifiers by typing `101hub status` in the server console (it
prints the layer table) or by using `txAdmin → Players`.

### txAdmin

1. txAdmin → **Settings → Admins**: add the admin, pick a role.
2. txAdmin → **Settings → Permissions**: in the ACE permissions box add:

   ```cfg
   add_ace group.admin 101hub.admin allow
   add_ace group.admin 101hub.bypass allow
   add_principal identifier.license:<admin license> group.admin
   ```

3. Alternative: give the txAdmin admin group a principal once, and every txAdmin
   admin inherits `101hub.admin`:

   ```cfg
   add_principal group.txadmin group.admin
   ```

**The check is `IsPlayerAceAllowed`, evaluated on the server, on every request.**
A player without the ACE gets no dashboard data at all — not an empty panel.

---

## Step 6 — Framework integration

Four exports. Call them or the corresponding detectors will (correctly) treat
framework-granted weapons and framework teleports as anomalies.

### ESX

```lua
-- In esx_ambulancejob (revive) — declare intent before moving the player:
exports['101hub-fivem-ac']:BypassPlayer(source, 10, 'ambulance_revive')

-- In esx_policejob (armoury):
exports['101hub-fivem-ac']:GiveWeapon(source, 'WEAPON_PISTOL', 50)

-- When the officer hands the weapon back:
exports['101hub-fivem-ac']:RemoveWeapon(source, 'WEAPON_PISTOL')

-- Housing / garage / any script that teleports:
exports['101hub-fivem-ac']:BypassPlayer(source, 5, 'garage_teleport')
```

### QBCore

```lua
-- qb-ambulancejob
exports['101hub-fivem-ac']:BypassPlayer(src, 10, 'qb_revive')

-- qb-weapons / qb-policejob
exports['101hub-fivem-ac']:GiveWeapon(src, 'WEAPON_CARBINERIFLE', 120)
exports['101hub-fivem-ac']:RemoveWeapon(src, 'WEAPON_CARBINERIFLE')
```

### Export reference

| Export | Signature | Effect |
|---|---|---|
| `BypassPlayer` | `(source, durationSeconds, reason)` | Suppresses every detection for that player. Clamped to `bypass.maxDurationSeconds` (3600). Logged. Returns `boolean`. |
| `IsPlayerBypassed` | `(source)` | `boolean` — ACE bypass or active token. |
| `GiveWeapon` | `(source, weaponName, ammo)` | Adds the weapon to the server ledger. Any weapon *not* in the ledger is unauthorised. |
| `RemoveWeapon` | `(source, weaponName)` | Removes it from the ledger. |
| `BanPlayer` | `(source, reason, durationSeconds)` | Manual ban. `0` = permanent. |
| `UnbanPlayer` | `(banId)` | Removes a ban by its `101H-XXXXXXXX` id. |
| `GetPlayerScore` | `(source)` | Current confidence score 0–100. |
| `GetSessionInfo` | `(source)` | Handshake/sequence/bypass state, or `nil`. |
| `GetBanCount` | `()` | Total ban rows. |
| `AddScore` | `(source, points, category, detail)` | Feeds your own detections into the score system. |

### Bypass duration guidance

| Situation | Duration |
|---|---|
| Revive / respawn | 10 s |
| Garage or housing teleport | 5 s |
| Admin noclip / spectate | 30 s (or give the ACE) |
| Cutscene | 15 s |

A bypass does **not** disable the ban list, the connect gate, or the weapon
blacklist-adjacent cancellations. It only suppresses scoring.

---

## Step 7 — Opening the dashboard

1. Join the server with an account that has `101hub.admin`.
2. Press **F9** (rebindable in FiveM → Settings → Key Bindings → FiveM).
3. Or type `/101hub` in chat.

**You are not an admin?** The server refuses to send data and the client shows
`You do not have the 101hub.admin ACE permission.` The panel opens *on data
arrival*, never before.

The dashboard has four panels:

* **Live Players** — id, name, ping, colour-coded confidence score, bypass and
  calibration badges, license, and per-player buttons: Shot, Spectate, Freeze,
  Kick, Ban 1h / 24h / Perm.
* **Detection Feed** — every scored violation as it happens, with severity
  colour, category, detail, points and resulting score.
* **Ban Management** — search by name / license / ban ID / token, one-click
  unban, export the current result set as JSON.
* **System Status** — all twelve layers with live detail, plus watchdog,
  transport, evidence and local-client diagnostics.

---

## Step 8 — Admin commands

All commands require `101hub.admin`. The console (source 0) is always trusted.

| Command | Description |
|---|---|
| `/101hub ban [id] [seconds] [reason]` | Ban a player. `0` seconds = permanent. |
| `/101hub unban [banId]` | Remove a ban by `101H-XXXXXXXX` id. |
| `/101hub kick [id] [reason]` | Kick with your reason. |
| `/101hub score [id]` | Print score, violation count and calibration state. |
| `/101hub bypass [id] [seconds] [reason]` | Grant a bypass token. |
| `/101hub screenshot [id]` | Capture a screenshot and open it in the panel. |
| `/101hub players` | List connected players with scores. |
| `/101hub feed` | Last ten violations in the console/chat. |
| `/101hub reload` | Refresh the ban cache and clear every bypass. |
| `/101hub status` | The twelve-layer status table. |

Console-only: `101hub_status` (alias for `/101hub status`).

---

## Threat model — what this can and cannot do

This section exists because an anti-cheat that overstates its guarantees is a
liability. Read it before you trust a ban.

**What is genuinely enforced on the server:**

* Weapon damage from a weapon the server never granted, out of range, above the
  weapon's damage ceiling, or faster than the weapon can fire.
* Explosions, particle effects, fires, ped-task clearing, vehicle-control
  requests and client-side weapon grants — all cancellable, all attributed.
* Entity creation: blacklisted objects are cancelled **before** they replicate.
* Movement: implied speed against the player's own baseline, with grace windows
  for blasts, damage, alt-tab and loading screens.
* Ban enforcement on connect, by identifiers, per-install tokens, and
  behavioural fingerprint.

**What is a tripwire only (scored, never a lone ban):**

* Native hook detection, `_G` metatable, `load`/`loadstring`, texture
  dictionaries, cheat event names. These run on the client and a determined
  attacker can disable them. Their value is that they catch the common case
  cheaply.

**What is impossible in FiveM, stated plainly:**

1. **A secret that survives a local attacker.** The session key must live in the
   client's Lua VM to sign messages. HMAC-SHA256, a monotonic nonce and a
   rotating challenge sequence stop *remote* injection, replay and forgery by a
   third-party resource. They do not stop a menu that reads our VM. Nothing can.
2. **A true hardware ID.** FiveM exposes `GetPlayerTokens` (per-install values)
   to server scripts, and that is what the vault stores. Anything else calling
   itself "HWID" in a FiveM resource is a token with a different name.
3. **`__cfx_internal:serverEventFired`.** It does not exist. The brief asked for
   it; binding to a non-existent event would be a defence that reports nothing.
   The replacement instead requires a valid signature on every protected action,
   which achieves the same goal through a mechanism that exists.
4. **Server-side weapon inventory enumeration.** `HasPedGotWeapon` is a client
   native. The ledger is exact when you call `GiveWeapon` and reconciled when you
   do not.
5. **Server-side vehicle occupancy.** Blacklisted vehicles are removed using the
   owner recorded at `entityCreating`, never by guessing who is inside.

---

## How the twelve layers work

| # | Layer | File | What it does |
|---|---|---|---|
| 01 | Cryptographic transport | `sv_transport.lua` / `cl_transport.lua` | HMAC-SHA256, two-stage key, monotonic nonce, per-restart event names, challenge-bound messages, constant-time digest compare. |
| 02 | Behavioural baseline | `sv_behavioral.lua` | 90 s calibration, mean + 2.5σ per player, confidence score with decay and escalation, behavioural fingerprint. |
| 03 | Weapon ledger | `sv_weapons.lua` | Server-owned weapon inventory; `weaponDamageEvent` validates ledger, damage ceiling, range, rate of fire, headshot share and ammo. |
| 04 | Entity sandbox | `sv_entity.lua` | Cancels blacklisted objects at `entityCreating`, attributes by `NetworkGetEntityOwner`, rate limits, attachment/cage sweep. |
| 05 | Multi-watchdog | `cl_watchdog.lua` / `sv_watchdog.lua` / `worker.js` | Three co-prime Lua counters + a NUI Web Worker, challenged every 15–20 s with random seeds. |
| 06 | Lua integrity | `cl_integrity.lua` | Reference natives re-checked with `debug.getinfo`, `_G` metatable, `load`/`loadstring` traps, texture dictionaries, cheat event names. |
| 07 | Physics validator | `sv_physics.lua` | Implied-speed teleport detection, noclip, hover, godmode, silent heal, invisibility. |
| 08 | Ban vault | `sv_banvault.lua` | Identifiers + tokens + fingerprint, deferral-based connect gate, `101H-XXXXXXXX` ids, appeal status. |
| 09 | Evidence engine | `sv_evidence.lua` | `screenshot-basic` capture, Discord embed with identifiers, tokens, position and recent violations. |
| 10 | Bypass system | `sv_bypass.lua` | ACE bypass plus time-limited, clamped, logged tokens. |
| 11 | Dashboard | `cl_admin.lua` / `web/dist` | Four panels, ban card, screenshot viewer, live layer status. |
| 12 | Fingerprint engine | `sv_behavioral.lua` + `sv_banvault.lua` | Stores the vector at disconnect, cosine-compares at connect, review-only by default. |

### Score escalation

```
+3   minor          0-49    log only
+10  moderate       50-74   log + Discord alert + screenshot
+25  severe         75-84   kick with warning
+50  impossible     85-99   temporary ban (default 1 h)
+100 cryptographic  100     permanent ban
−2 / minute with no violations
+10 extra when the same category trips 3 times in 3 minutes
```

---

## Troubleshooting

### `oxmysql connection errors` / bans are not saved

* The console banner reports `oxmysql: missing (memory vault)` when the global
  `MySQL` table is absent.
* Ensure `ensure oxmysql` appears **before** `ensure 101hub-fivem-ac`.
* Check `oxmysql`'s own connection string in `server.cfg`.
* Without a database the vault still bans for the lifetime of the process and
  prints one warning — bans just do not survive a restart.
* Import `sql/101hub_ac.sql` manually if the automatic `CREATE TABLE` fails
  because the MySQL user lacks DDL rights.

### `screenshot-basic not installed` / evidence has no image

* The resource declares `screenshot-basic` as a dependency, so it will not start
  without it. Check the folder name matches exactly.
* With screenshots disabled the embed still carries identifiers, tokens,
  coordinates and the violation list.
* If uploads fail, `webhooks.detections` is probably empty or the webhook was
  deleted — the console prints the HTTP status.

### `Events not registering` / nothing ever happens

* The client must complete the handshake. Press F8 and look for
  `101 Hub` errors, or run `101hub status` in the console and check
  `Cryptographic Event Transport` reports a session count.
* If `AC_Config.enabled = false`, every detector idles by design. The banner says
  so.
* A resource restarted *after* the player connected must be re-handshook: the
  client repeats the handshake every 10 s while it has no session.
* If you changed the two handshake event names in
  `server/sv_transport.lua` / `client/cl_transport.lua`, change both. They are
  constants on purpose.

### `False positives` (players complaining)

1. Run `/101hub score [id]` and check `calibrating=true` — nothing is punished
   during calibration.
2. `/101hub feed` shows the exact category.
3. Use `/101hub bypass [id] 600 framework_test` while you isolate the cause.
4. Common real causes:
   * A framework teleport → call `BypassPlayer` before it.
   * A framework weapon → call `GiveWeapon` (or set
     `AC_Config.weapons.enforceLedger = false` temporarily).
   * A fast vehicle on a boosted server → raise
     `AC_Config.behavioral.hardMaxSpeedVehicle`.
   * A healing script → call `BypassPlayer`, or have it send the signed heal
     declaration the physics layer exposes.
5. Remember the decay: 2 points per minute. A player at 60 who stops cheating
   is clean in half an hour and is never banned.

### `Admin panel not opening`

* The ACE must be granted **and** the player must have reconnected after the
  grant.
* Verify in the console: `101hub status` then `/101hub players`.
* `IsPlayerAceAllowed` needs the exact principal form
  `identifier.license:<hash>` — a trailing space or a missing prefix silently
  fails.
* The panel opens when the server sends data. If you see nothing at all, the
  server never answered: check for `admin.unauthorised_action` in the detection
  feed, which means the ACE is missing.

### `Resource won't start: dependency`

```
Could not find dependency oxmysql
```

Install [oxmysql](https://github.com/overextended/oxmysql) and
[screenshot-basic](https://github.com/citizenfx/screenshot-basic), then make
sure both are `ensure`d before this resource. If you genuinely do not want
screenshots, you must still keep the dependency line or edit `fxmanifest.lua`.

### Dashboard shows `nui worker: not seen`

The NUI Web Worker did not start. Counter D stays at 0, the client reports
`nui = 0`, and the server skips **only that one** counter check after 60 s with a
+3 signal. The other three counters are still enforced, so nothing is lost except
one redundant layer. Usually caused by a client-side CEF failure or a server
forced `-disableNui`.

---

## Credits

**101 Hub Anti-Cheat** — Developed by Black Demon.
MIT — Copyright (c) 2026 101 Hub | Developed by Black Demon.

See `AUDIT.md` for the full analysis of the codebase this replaces.
