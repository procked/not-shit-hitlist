# Not Shit Hitlist

A guild kill-on-sight list for WoW Forever. Gankers and KOS players/guilds you add are shared with your guild automatically.

## Install (WowUp)
Get Addons → Install from URL → `https://github.com/procked/not-shit-hitlist`

Hitlist must be disabled. To bring your Hitlist list over: Settings → Import from Hitlist.

## Bugs
`/nsh note <what happened>`, then `/nsh report` and send the text.

## Development
- `tests/run_tests.py` runs simulated clients offline (needs `pip install lupa`).
- `tools/nshlog.py` reads the in-game log from SavedVariables.
- Release: push a tag `vX.Y.Z`; GitHub Actions builds the WowUp zip.

## Credits
Detection, death recap and sync code is based on [Hitlist (Forever)](https://www.curseforge.com/wow/addons/hitlist-forever) by gmed.
