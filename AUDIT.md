# AUDIT — Original `FiveM-anticheat-WX` codebase

**Auditor:** Black Demon
**Subject:** `aspirinoo/FiveM-anticheat-WX` (shipped as "WX AntiCheat", author `wx / woox`)
**Date:** 2026
**Verdict:** the original is a *client-authoritative* reporter with a large static
blacklist. It is not an anti-cheat in the security sense: the decision to ban is
made on the machine of the player being banned, all of its configuration is
downloadable by that player, and several of its checks are provably dead code.
Every weakness below was reproduced by reading the shipped source; each entry
names the file and line.

This document is the audit half of the rewrite. The replacement —
`101hub-fivem-ac` — is in the same repository.

---

## 1. The fatal ones

### 1.1 The client holds the entire configuration — and can fetch it over NUI

`client/nui/anticheat_nui.lua:324-327`

```lua
RegisterNUICallback("getConfig", function(_, cb)
  local configContent = LoadResourceFile(GetCurrentResourceName(), "configs/anticheat_config.lua")
  cb(configContent)
end)
```

`configs/anticheat_config.lua` is loaded through `shared_scripts`
(original `fxmanifest.lua:25-28`), so it is already in the client's Lua state,
and this callback additionally serves the raw file over NUI.

**Consequence.** Any client-side script — including a cheat menu's scripting
engine — can read every threshold, every blacklist, every webhook URL and every
detection toggle. There is no "detection" happening at all from that point on:
the cheater reads the list of things that are detected and simply does not do
those things, or patches the specific functions that do them.

**How a cheat bypasses it.** Trivial and unconditional. Nothing is guessed.

**Fixed in the rewrite.** Zero shared scripts. `config/sv_config.lua` is a
server script only; the client receives exactly two things at handshake —
randomised event names and a session key — plus the *names* of the texture
dictionaries the server owner chose to scan. No thresholds, no blacklists, no
webhook URLs (the original also leaked `Webhooks.ScreenshotOCR` to every client
via `GlobalState`, see 1.4).

### 1.2 Bans are decided on the cheater's own machine

`client/anticheat_client.lua:71-86`

```lua
function BanPlayer(reason, config)
  local screenshotUrl = nil
  exports[wx.screenshotModule].requestScreenshotUpload(GlobalState.OCRWebhook, "files[]", function(response)
    ...
      TriggerServerEvent(string.format("wx_anticheat:detect:client:%s", GlobalState.clientKey), reason, screenshotUrl, config)
```

Every detection module calls `BanPlayer()` **on the client**. The client then
tells the server "ban me, here is the reason". The server applies it.

**Consequence.** `if false then BanPlayer(...) end` is a complete bypass of every
client-side detection the resource has. There is no server-side corroboration of
any kind: no weapon ledger, no physics validation, no entity authority.

**Fixed in the rewrite.** Client code cannot punish. The only punishment entry
point on the server is `AC_AddScore()` (`server/sv_behavioral.lua`), and it is
driven by server events (`weaponDamageEvent`, `explosionEvent`,
`entityCreating`, signed physics samples) — all of which continue to fire even
if the client's copy of the anti-cheat is deleted.

### 1.3 The detection channel name is guessable and shared

`server/core/ac_server.lua:33-41`

```lua
function RandomKey(length)
  math.randomseed(os.time())
  ...
```

`math.randomseed(os.time())` has one-second resolution: the entire keyspace for
a given minute is a handful of candidates. The result is written to
`GlobalState.clientKey`, which FiveM replicates to **every** connected client.

**Consequence.** Anyone can compute or read the "secret" event name and fire
`wx_anticheat:detect:client:<key>` themselves — with a *negative* payload of
their choosing. The heartbeat has the same problem from the other direction
(`client/heartbeat/heartbeat.lua:74-88`): the "proof" is a random string with a
shared key spliced into it at a random index, so the server only proves that
*some* string contained *some* key it once handed out.

**Fixed in the rewrite.** `HMAC-SHA256` over `name|nonce|challengeSeq|body`,
with a 32-byte key drawn from a re-hashed entropy pool
(`server/sv_transport.lua`), a strictly monotonic nonce, and a challenge
sequence that changes every 15-20 s. A replayed packet fails the nonce check; a
forged packet fails the digest. The honest limit of this is documented in
`README.md` ("Threat model") and in section 5 below — the key lives in the
client VM, so a local attacker who reads that VM can extract it. What HMAC does
buy is that a menu which merely sits on the machine cannot inject anything.

### 1.4 Webhook URLs are replicated to every client

`server/core/ac_server.lua:41`

```lua
GlobalState.OCRWebhook = Webhooks.ScreenshotOCR
```

**Consequence.** Every player learns the Discord webhook URL and can post
arbitrary content to it, or spam it until Discord rate-limits the server's own
alerts into silence — which is itself a way to blind the evidence engine.

**Fixed in the rewrite.** Webhook URLs exist only inside the server-side config
table and are read only by `server/sv_evidence.lua`.

---

## 2. Detections that cannot fire

### 2.1 The spoofed-shot check compares the length of a stringified subtraction

`client/anticheat_client.lua:103`

```lua
if victim == playerPed and not IsPedInAnyVehicle(playerPed, false) and IsPedStill(playerPed) and #tostring(attacker - victim) >= 10.0 then
```

`attacker` and `victim` are entity handles (small integers). `tostring(a - b)`
is at most a few characters, so `#... >= 10.0` is **always false**. The check
has never fired. It also reads `GetSelectedPedWeapon(victim)` — the *victim's*
weapon — to decide whether the attacker spoofed a shot.

### 2.2 A player-list sync that can never sync

`client/nui/anticheat_nui.lua:233-239`

```lua
RegisterNetEvent("wx_anticheat:syncPlayers")
AddEventHandler("wx_anticheat:syncPlayers", function(players)
  if players == players then -- redundant check, can be removed
    return
  end
  players = players
end)
```

`x == x` is always true, so the handler always returns. Even if it did not,
`players = players` assigns to the parameter, not to any captured local. The
dashboard's player list is permanently empty in this build.

### 2.3 The admin menu is generated from decompiled bytecode

`server/nui/ac_nui.txt:1-2`

```lua
local L0_1, L1_1, L2_1, L3_1, L4_1, L5_1
...
wx.AdminStatus = wx.AdminStatus
```

These are artifacts of a decompiler. `L5_1` is referenced later as if it were
the admin table. This file is a `.txt` and is never loaded by the manifest, so
the shipped admin NUI server has no server half at all — the panel's actions are
authorised by whichever fragment happened to load.

### 2.4 The ESP render loop draws nothing

`client/nui/anticheat_nui.lua` (main loop)

```lua
if espToggles.boxes then
  -- DrawBoxes()
end
```

Three toggles, three empty branches, and `StopFreecam()` is called for
`objects` even though no freecam exists in the file.

---

## 3. Fail-open authorisation

`server/core/ac_server.lua:101-118`

```lua
function wx.AdminStatus(playerId)
  if not playerId or type(playerId) ~= "string" or #playerId == 0 then
    return true
  end
```

An admin check that returns **true** when it is handed a number, a nil, or an
empty string. `source` in a FiveM event handler is a *number*, so the common
call path `wx.AdminStatus(source)` returns `true` for everybody. This is used as
the gate for the admin panel, for bans, and for `wx_anticheat:logAdminMenu`
(`server/nui/ac_nui.txt`), which bans non-admins who reach it — i.e. the
fail-open check can also be turned into a ban weapon.

**Fixed in the rewrite.** `AC_IsAdmin()` is a single expression:
`IsPlayerAceAllowed(src, '101hub.admin')` with an explicit `type(src) ~= 'number'`
guard that returns **false**. Every dashboard action is re-authorised
server-side inside the protected handler (`server/sv_admin.lua`), not just at
menu-open time.

---

## 4. Missing layers (why this loses to Eagle / Electron / FiveGuard)

| Layer | Eagle / Electron / FiveGuard | Original WX | 101 Hub |
|---|---|---|---|
| Server-side weapon authority | yes | **absent** — no `weaponDamageEvent` hook anywhere in the repo | full ledger + damage/range/ROF/ammo validation |
| Server-side entity cancellation | yes | `entityCreating` never used; spawning counted after the fact | `entityCreating` cancels blacklisted objects before replication |
| Physics validation | yes | `wx.antiTeleport = false` by default; when enabled it is a client-side distance check | server-side implied-speed + per-vehicle baseline + noclip/hover/godmode |
| Event integrity | signed | unsalted, unsiged, replicated key | HMAC-SHA256, nonce chain, per-restart wire names |
| Behavioural baseline | partial | none — fixed numbers only | 90 s calibration, mean + 2.5σ per player, decay |
| Session replay protection | yes | none | monotonic nonce + rotating challenge sequence |
| Ban evasion | HWID + tokens | columns named `HWID`…`HWID5` exist in `0 SQL/INSERT-THIS.sql` but **no code ever writes them** | real per-install tokens + behavioural fingerprint |
| Evidence | screenshot + embed | screenshot upload only, no embed, to a leaked webhook | screenshot + structured embed + DB violation log |
| Config isolation | yes | **no** (`shared_scripts`) | **yes** |
| Multi-watchdog | yes | single heartbeat, trivially forged | 3 Lua threads + NUI worker + challenge/response |

Two structural notes:

* **`0 SQL/INSERT-THIS.sql`** defines `HWID VARCHAR(130) NOT NULL` ×5 and
  `banID VARCHAR(9)`. No code inserts a HWID; `BanIds` in
  `server/core/ac_server.lua:20` is only used to count bans. The HWID promise is
  decorative.
* **`configs/anticheat_config.lua`** ships `wx.Debug = true` and
  `wx.punishType = 'LOG'` with a comment saying admins can be detected in debug
  mode. Neither default is safe for a live server, and `punishType` is not
  honoured consistently: `BanPlayer()` bypasses it.

### 4.1 Supply chain and maintenance

* `web/dist/index.html:11` loads `tesseract.js` from **cdnjs** at runtime. If
  Cloudflare serves a different file, arbitrary JS runs inside the game's NUI —
  which has access to every NUI callback in the resource. It also means OCR
  silently stops working on a machine without internet access.
* `web/dist/assets/index-d247bde2.js` is a minified bundle with no source. The
  dashboard cannot be audited or patched.
* `server/core/ac_logs.txt` hardcodes a third-party avatar URL and an author URL
  pointing at a Tebex store, inside the *logging* path.
* `configs/anticheat_config.lua` contains a `wx.Plates` list of slurs. It is
  cosmetic, it is not a detection, and it cannot be removed by the server owner
  without editing a file that the anti-cheat's own `getConfig` callback serves.

### 4.2 False-positive generators

| Location | Problem |
|---|---|
| `client/anticheat_client.lua:136-152` | Pressing INSERT while standing still for 15 ms triggers `Overlay` → `BanPlayer`. Any player with a keyboard macro is banned. |
| `configs/anticheat_config.lua` `wx.antiBlacklistedWeapons` + `wx.Weapons` | Marks `weapon_marksmanrifle`, `weapon_heavysniper`, `weapon_rpg` blacklisted — on a server whose police job issues marksman rifles, every officer is banned on first shot. |
| `configs/anticheat_config.lua` `wx.antiRamPlayer`, `wx.antiBlacklistedVehiclesSpawn` | The file's own comment warns that it "counts environmental vehicles that spawned around him (like blimp)". |
| `client/anticheat_client.lua` `antiFastRun` | Pure client-side speed rule with no baseline; a lag spike trips it. |
| Any detection | No confidence score, no accumulation, no decay, no grace window. One frame decides a ban. |

---

## 5. Honest limits of the replacement

These are stated here rather than discovered later:

1. **The session key is recoverable by a local attacker.** It must exist in the
   client's Lua VM to sign anything. HMAC therefore stops *remote* and *blind*
   injection, replay, and cross-resource forgery — it does not stop a menu that
   reads our VM. There is no way around this in FiveM's sandbox, and claiming
   otherwise would be the security theatre the brief forbids.
2. **No real HWID is available to server scripts.** FiveM exposes
   `GetPlayerTokens`, which are per-install values; that is the strongest
   stable identifier the server can obtain, and it is what the vault stores.
   Anything calling itself "hardware ID" in a FiveM resource is either a token or
   a fabrication.
3. **`__cfx_internal:serverEventFired` does not exist.** The brief asks for a
   raw-injection detector built on it. There is no such server event in FiveM,
   so binding to it would produce a dead handler that looks like a defence. The
   replacement instead makes every protected action require a valid signature,
   which is the same guarantee achieved by a mechanism that actually exists.
4. **Server-side weapon inventory cannot be queried.** `HasPedGotWeapon` is a
   client native. The ledger is fed by the `GiveWeapon` export (exact) and by a
   signed client inventory report (reconciliation). See
   `server/sv_weapons.lua` → `AC_WeaponLedger.Reconcile` for the reasoning.
5. **Vehicle occupancy is not readable server-side.** Blacklisted-vehicle
   removal therefore works from the creation registry (owner known at
   `entityCreating`), never from "who is sitting in it".

---

## 6. File structure produced

```
101hub-fivem-ac/
├── fxmanifest.lua                 server-only config, no shared_scripts
├── LICENSE                        MIT, 101 Hub
├── README.md                      English manual
├── INSTALLATION_AR.md             Arabic manual
├── AUDIT.md                       this file
├── .gitignore
├── sql/101hub_ac.sql              bans + sessions + fingerprints
├── config/sv_config.lua           EVERY threshold, blacklist, webhook
├── server/
│   ├── sv_sha256.lua              SHA-256 + HMAC-SHA256 (verified)
│   ├── sv_transport.lua           signed event transport, sessions
│   ├── sv_behavioral.lua          baselines + confidence score + fingerprint
│   ├── sv_weapons.lua             ledger + weaponDamageEvent
│   ├── sv_entity.lua              entityCreating sandbox + cage defence
│   ├── sv_events.lua              explosion/pfx/fire/cleartasks/control
│   ├── sv_physics.lua             teleport/noclip/godmode/invisible
│   ├── sv_watchdog.lua            challenge/response server
│   ├── sv_banvault.lua            DB, connect gate, unban, fingerprints
│   ├── sv_evidence.lua            screenshots + Discord embeds
│   ├── sv_bypass.lua              bypass tokens + exports
│   ├── sv_admin.lua               commands + dashboard data + actions
│   ├── sv_main.lua                lifecycle, handshake, wiring
│   └── sv_banner.lua              console banner
├── client/
│   ├── cl_sha256.lua              byte-identical copy of the primitive
│   ├── cl_transport.lua           key assembly, signing, verification
│   ├── cl_watchdog.lua            3 Lua threads + NUI worker bridge
│   ├── cl_integrity.lua           native/_G/load/texture tripwires
│   ├── cl_physics.lua             signed physics sampling
│   ├── cl_admin.lua               dashboard bridge, keybind, spectate
│   └── cl_main.lua                client lifecycle
└── web/dist/
    ├── index.html                 4 panels, ban card
    ├── style.css                  101 Hub palette
    ├── app.js                     NUI bridge + rendering
    └── worker.js                  watchdog counter D
```
