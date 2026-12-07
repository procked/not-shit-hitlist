# Not Shit Hitlist

WoW Forever addon (client folder `_forever_`, `## Interface: 16001`). It keeps a guild kill-on-sight list (gankers, KOS players, KOS guilds) synced automatically over guild addon messages. It replaces the "Hitlist (Forever)" addon by gmed and won't run while Hitlist is enabled.

## Working with the user
- Bug reports come second-hand: the user relays what friends say, sometimes with `/nsh report` text pasted in. Expect vague descriptions. Read the report or log before guessing.
- Put explanations and plans in the chat reply. Don't write docs the user has to open.
- Player-facing text must be short and make sense without context. No references to "a window" or "above", and no developer or Claude wording.
- Nobody here can test in game except the user and friends. Be explicit about what's verified offline and what still needs an in-game check.

## Bug loop
1. **Get the facts.**
   - Pasted `/nsh report` text: read it directly. It holds the version, settings, sync status and the last 150 log lines.
   - The user's own client: have them `/reload` (WoW only writes SavedVariables on reload or logout), then run `.venv/Scripts/python tools/nshlog.py`. Options: `--sessions N`, `--grep X`, `--records`, `--file PATH` for a SavedVariables file someone sent.
   - In-game markers: `/nsh note <text>`. API checks: `/nsh probe`.
2. **Reproduce it** as a test in `tests/run_tests.py` (simulated clients, `World`/`Client`), then fix.
3. **Run** `.venv/Scripts/python tests/run_tests.py`. Every test must pass.
4. **Ship.** Before pushing or tagging, tell the user what's going out and get their go-ahead. To release:
   - Bump `## Version` in `NotShitHitlist/NotShitHitlist.toc`.
   - Commit, push `main`, then push tag `vX.Y.Z`.
   - `.github/workflows/release.yml` builds `NotShitHitlist-vX.Y.Z-forever.zip` and `release.json` (flavor `forever`). WowUp's GitHub provider needs one of them to install on Forever.
   - Friends get the update through WowUp. Check it with `gh run list` and `gh release view`.

The user's own install is a junction: `<WoW>\_forever_\Interface\AddOns\NotShitHitlist` → `NotShitHitlist/` here. Edits are live on `/reload`. **Never** install the addon through WowUp on the user's machine: it would replace the junction and could delete source files through it.

## Game constraints (Midnight-family client)
- **The combat log is closed to addons.** Kills come from `PARTY_KILL`, deaths from `C_DeathRecap`, and spotting from nameplate, target, mouseover and focus events.
- **Secret values exist.** Read every game value through `NS.Read` / `NS.Clean`, which return nil for secrets.
- **`SetRaidTarget` is protected,** so there's no auto skull. The addon uses a nameplate skull and a target-frame tag that only the local player sees.
- **Addon messages:**
  - 255 bytes per message, prefix `NSHit`, GUILD channel only.
  - About 10 messages per burst, then about 1 per second.
  - Result codes 3 and 8 mean throttled, 10 means not in a guild, 11 means lockdown (instances, battlegrounds, encounters). The send queue holds messages and resumes on release events.
  - Never use custom channels: accounts get channel-banned.
- **Names are realmless "First Surname".** Sender names arrive with a space.
- **A disabled addon's SavedVariables aren't loaded.** That's why importing from Hitlist enables Hitlist for one reload (`Import:StartHandoff`).

## Code map (`NotShitHitlist/`, load order as in the .toc)
- **`Core.lua`:**
  - Namespace, secret-safe reads, the event dispatcher and modules (`NS:NewModule`, `OnInit`, `OnLogin`).
  - Diagnostic log (`NS:Log`, saved in `NotShitHitlistLog`) and `NS.Safe` error wrapper.
  - Hitlist guard (`NS.blocked`), pause logic, helpers, `/nsh` commands and `NS:Probe`.
- **`Data.lua`:** settings defaults, name keys (`MakeKey`, `AuthorKey`, `NormalizeName`), record schema and validation, per-guild store, pruning, the merged index, mutes, leaderboard queries and every list action.
- **`Comm.lua`:** serialization, UTF-8-safe chunking, a 3-lane send queue (urgent, normal, bulk), reassembly and per-sender rate limits.
- **`Sync.lua`:**
  - Records are author-owned; the newest `updated` wins. Kinds: P report, G guild mark, K kill stats.
  - Own changes are sent at once.
  - Catch-up: a hello with 32 bucket digests every 120 ± 20 s, skipped if a guildmate's matching hello arrived within 110 s. Then S summaries, Q requests and R relays.
  - Live events (E: k kill, s spot, g gank) go on the urgent lane.
- **`Detect.lua`:**
  - Reads units and spots enemies; adds by target or by name.
  - Deaths come from the death recap, with retries and a targeting fallback.
  - Kills: own or pet kills of listed players and KOS-guild members only.
- **`Alerts.lua`:** nearby banner, toast popups, nameplate skull pool, target tag, tooltip line and `/nsh test` previews.
- **`Import.lua`:** Hitlist import, either from live `HitlistDB` (the guard window or the handoff) or from a pasted `HITLIST1:` backup. The pending import is applied after login.
- **`UI.lua`:** main window (Hitlist, Leaderboard and Settings tabs), death prompt, add-by-name, guard, import, diagnostic report, minimap button and the Blizzard options entry.

## Tests
- `tests/wowstub.lua` is a WoW API stand-in: frames, events, timers via `_advance`, units, roster, a SendAddonMessage throttle and lockdown, and `C_AddOns`.
- `tests/run_tests.py` runs it in lupa (Lua 5.1) with a message bus between clients. Setup: `python -m venv .venv`, then `.venv/Scripts/pip install lupa`.
- The Hitlist import tests use a real `Hitlist.lua` SavedVariables file from the WoW folder, or `NSH_HITLIST_SV`. They're skipped if none is found.
- When a new game API is used, add it to the stub.
- Keep personal details (account folder, character or guild names) out of the repo. It's public.
