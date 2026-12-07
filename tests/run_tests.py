"""Offline tests for Not Shit Hitlist.

Each simulated client is its own Lua 5.1 state running the real addon files
on top of tests/wowstub.lua. The World moves guild addon messages between
clients, so sync is tested end to end.

Usage:  .venv/Scripts/python tests/run_tests.py [-k name] [-v]
"""
import os
import sys
import traceback

import lupa.lua51 as L

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ADDON = os.path.join(ROOT, "NotShitHitlist")
STUB = open(os.path.join(ROOT, "tests", "wowstub.lua"), encoding="utf-8").read()
# Optional: a real Hitlist SavedVariables file for the import tests.
# Set NSH_HITLIST_SV, or it's looked for in the default WoW Forever folder.
def _find_hitlist_sv():
    import glob
    if os.environ.get("NSH_HITLIST_SV"):
        return os.environ["NSH_HITLIST_SV"]
    found = glob.glob(r"D:\Program Files (x86)\World of Warcraft\_forever_\WTF\Account\*\SavedVariables\Hitlist.lua")
    return found[0] if found else ""


HITLIST_SV = _find_hitlist_sv()
ME = "Tester Person"


def hitlist_guild():
    """The guild in the Hitlist file with the most cached reports."""
    lua = L.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(open(HITLIST_SV, encoding="utf-8").read())
    best, n = None, -1
    guilds = lua.globals().HitlistDB.guilds
    for k, c in (guilds.items() if guilds else []):
        cnt = len(list(c.records.items())) if c and c.records else 0
        if cnt > n:
            best, n = k, cnt
    return best
VERBOSE = "-v" in sys.argv


def toc_files():
    for line in open(os.path.join(ADDON, "NotShitHitlist.toc"), encoding="utf-8"):
        line = line.strip()
        if line and not line.startswith("#"):
            yield line


def lt(lua, obj):
    """Python value -> Lua value (recursive)."""
    if isinstance(obj, dict):
        t = lua.table()
        for k, v in obj.items():
            t[k] = lt(lua, v)
        return t
    if isinstance(obj, (list, tuple)):
        t = lua.table()
        for i, v in enumerate(obj, 1):
            t[i] = lt(lua, v)
        return t
    return obj


class Client:
    def __init__(self, world, name, guid, guild="Test Guild", sv=None, addons=None, faction="Alliance", version="0.1.0"):
        self.world, self.name, self.guid, self.guild = world, name, guid, guild
        self.online = True
        self.lua = L.LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(STUB)
        self.g = self.lua.globals()
        self.S = self.g._STUB
        cfg = self.S.cfg
        cfg.name, cfg.guid, cfg.guild, cfg.faction, cfg.version = name, guid, guild, faction, version
        for k, v in (addons or {}).items():
            cfg.addons[k] = v
        if sv:
            self.lua.execute(sv)
        for f in toc_files():
            self.g._load(open(os.path.join(ADDON, f), encoding="utf-8").read(), f)
        self.NS = self.g.NS_TABLE

    def fire(self, ev, *args):
        return self.g._fire(ev, *args)

    def login(self):
        self.fire("ADDON_LOADED", "NotShitHitlist")
        self.fire("PLAYER_LOGIN")
        self.fire("PLAYER_ENTERING_WORLD")
        self.fire("GUILD_ROSTER_UPDATE")
        return self

    def run(self, code):
        """Run Lua with NS bound; returns the result."""
        fn = self.lua.eval("function(NS) " + code + " end")
        return fn(self.NS)

    def set_unit(self, unit, info):
        self.S.cfg.units[unit] = lt(self.lua, info)
        if info and info.get("guid"):
            self.S.cfg.byGuid[info["guid"]] = self.S.cfg.units[unit]

    def log_lines(self):
        log = self.g.NotShitHitlistLog
        if not log or not log.lines:
            return []
        return [log.lines[i] for i in range(1, len(log.lines) + 1)]

    def log_has(self, text):
        return any(text in line for line in self.log_lines())

    def errors(self):
        errs = [self.S.errors[i] for i in range(1, len(self.S.errors) + 1)]
        errs += [l for l in self.log_lines() if "[ERROR]" in l]
        return errs

    def entry(self, key):
        return self.run(f"return NS.DB:Index().byKey['{key}']")

    def count(self, kind=None):
        cond = f"r.kind == '{kind}'" if kind else "true"
        return self.run(f"local n = 0 for _, r in pairs(NS.DB:Records()) do if {cond} then n = n + 1 end end return n")

    def dump_sv(self):
        return self.g._dumpSV("NotShitHitlistDB", "NotShitHitlistLog")


class World:
    def __init__(self):
        self.clients = []
        self.delivered = 0

    def add(self, name, guid, login=True, **kw):
        c = Client(self, name, guid, **kw)
        self.clients.append(c)
        self.update_rosters()
        if login:
            c.login()
        return c

    def update_rosters(self):
        for c in self.clients:
            mates = [{"name": o.name, "guid": o.guid} for o in self.clients if o.guild == c.guild]
            c.S.cfg.roster = lt(c.lua, mates)

    def deliver(self):
        moved = 0
        for c in self.clients:
            out = c.S.outbox
            msgs = [(out[i].prefix, out[i].msg, out[i].chan) for i in range(1, len(out) + 1)]
            c.lua.execute("_STUB.outbox = {}")
            if not c.online:
                continue
            for prefix, msg, chan in msgs:
                for r in self.clients:
                    if r.online and r.guild == c.guild:
                        r.fire("CHAT_MSG_ADDON", prefix, msg, chan, c.name)
                        moved += 1
        self.delivered += moved
        return moved

    def advance(self, seconds, dt=0.25):
        t = 0.0
        while t < seconds:
            for c in self.clients:
                if c.online:
                    c.g._advance(dt)
            self.deliver()
            t += dt

    def errors(self):
        out = []
        for c in self.clients:
            out += [f"{c.name}: {e}" for e in c.errors()]
        return out


ENEMY = {"name": "Shadowblade", "surname": "Nightbane", "guid": "Player-9-000000AA", "faction": "Horde",
         "race": "Orc", "class": "Rogue", "classFile": "ROGUE", "level": 60, "guild": "No Mercy"}
ENEMY_KEY = "shadowblade-nightbane"
ENEMY2 = {"name": "Brightfang", "surname": "Howl", "guid": "Player-9-000000BB", "faction": "Horde",
          "race": "Troll", "class": "Hunter", "classFile": "HUNTER", "level": 58, "guild": "No Mercy"}


def two_clients():
    w = World()
    a = w.add("Alice Ashford", "Player-1-0000000A")
    b = w.add("Bob Brightwood", "Player-1-0000000B")
    w.advance(20)
    return w, a, b


# ---------------------------------------------------------------- tests
TESTS = []


def test(fn):
    TESTS.append(fn)
    return fn


@test
def loads_cleanly():
    w = World()
    a = w.add("Alice Ashford", "Player-1-0000000A")
    w.advance(30)
    assert not a.NS.blocked, "should not be blocked"
    assert a.log_has("register prefix NSHit"), "prefix not registered"
    assert a.log_has("guild ready"), "guild never became ready"
    assert not w.errors(), w.errors()


@test
def add_target_syncs():
    w, a, b = two_clients()
    a.set_unit("target", ENEMY)
    a.run("NS.Detect:AddTarget()")
    w.advance(5)
    e = b.entry(ENEMY_KEY)
    assert e is not None, "Bob never got Alice's report"
    assert e.reporters == 1 and e.guild == "No Mercy", (e.reporters, e.guild)
    assert not w.errors(), w.errors()


@test
def verified_gank_autologs_and_syncs():
    w, a, b = two_clients()
    a.set_unit("target", ENEMY)
    a.run("NS.Detect:AddTarget()")
    w.advance(5)
    # Bob dies to the (listed) enemy
    b.S.cfg.recap = lt(b.lua, [
        {"sourceGUID": ENEMY["guid"], "sourceName": "Shadowblade Nightbane", "amount": 900, "overkill": -1, "timestamp": 1, "spellName": "Sinister Strike"},
        {"sourceGUID": ENEMY["guid"], "sourceName": "Shadowblade Nightbane", "amount": 1200, "overkill": 300, "timestamp": 2, "spellName": "Eviscerate"},
    ])
    b.fire("PLAYER_DEAD")
    w.advance(5)
    eb, ea = b.entry(ENEMY_KEY), a.entry(ENEMY_KEY)
    assert eb.ganks == 1 and eb.verified == 1, (eb.ganks, eb.verified)
    assert ea.ganks == 1 and ea.reporters == 2, (ea.ganks, ea.reporters)
    assert a.log_has("got g shadowblade-nightbane"), "gank event not received"
    assert not w.errors(), w.errors()


@test
def unlisted_killer_prompts_instead():
    w, a, b = two_clients()
    b.S.cfg.recap = lt(b.lua, [
        {"sourceGUID": ENEMY2["guid"], "sourceName": "Brightfang Howl", "amount": 2000, "overkill": 100, "timestamp": 2},
    ])
    b.S.cfg.byGuid[ENEMY2["guid"]] = lt(b.lua, ENEMY2)
    b.fire("PLAYER_DEAD")
    w.advance(3)
    assert b.entry("brightfang-howl") is None, "unlisted killer should not be auto-added"
    assert b.log_has("death prompt: Killed by"), "death prompt not shown"
    # clicking Add
    b.run("NS.Detect:RecordGank({name='Brightfang', surname='Howl', key='brightfang-howl', guid='%s', classFile='HUNTER'}, {verified=true, killingBlow=true})" % ENEMY2["guid"])
    w.advance(3)
    assert a.entry("brightfang-howl") is not None, "added killer didn't sync"
    assert not w.errors(), w.errors()


@test
def kill_counts_and_popup():
    w, a, b = two_clients()
    a.set_unit("target", ENEMY)
    a.run("NS.Detect:AddTarget()")
    w.advance(3)
    a.fire("PARTY_KILL", a.guid, ENEMY["guid"])
    w.advance(3)
    ea, eb = a.entry(ENEMY_KEY), b.entry(ENEMY_KEY)
    assert ea.kills == 1 and eb.kills == 1, (ea.kills, eb.kills)
    assert b.log_has("toast: |cffffd100Alice Ashford killed|r"), "Bob saw no kill popup"
    hunters = b.run("local h = NS.DB:Hunters(true) return h[1] and (h[1].author .. '=' .. h[1].week) or 'none'")
    assert hunters == "Alice Ashford=1", hunters
    # a kill on someone NOT on the list is ignored
    a.S.cfg.byGuid["Player-9-000000CC"] = lt(a.lua, {"name": "Random", "surname": "Dude", "faction": "Horde", "classFile": "MAGE"})
    a.fire("PARTY_KILL", a.guid, "Player-9-000000CC")
    w.advance(2)
    assert a.entry("random-dude") is None, "unlisted kill should be ignored"
    assert not w.errors(), w.errors()


@test
def late_joiner_catches_up():
    w, a, b = two_clients()
    for i in range(30):
        a.run(f"NS.DB:AddPlayer({{name='Enemy{i}', surname='Test', faction='Horde', classFile='MAGE'}})")
    b.run("NS.DB:SetGuildKOS('No Mercy', true, 'campers')")
    w.advance(60)
    c = w.add("Carol Cole", "Player-1-0000000C")
    w.advance(120)
    assert c.count("P") == 30, c.count("P")
    assert c.count("G") == 1, c.count("G")
    assert a.count() == b.count() == c.count(), (a.count(), b.count(), c.count())
    assert not w.errors(), w.errors()


@test
def kos_guild_spot_shares():
    w, a, b = two_clients()
    a.run("NS.DB:SetGuildKOS('No Mercy', true)")
    w.advance(3)
    b.set_unit("nameplate1", ENEMY2)  # not on anyone's list, but in a KOS guild
    b.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    w.advance(3)
    assert b.log_has("banner brightfang-howl"), "no banner for KOS guild member"
    assert a.log_has("toast: |cffff2020KOS GUILD SPOTTED|r"), "Alice didn't get the sighting"
    # the same sighting isn't re-shared within 5 minutes
    sent = b.run("return NS.Sync.stats.events")
    b.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    a.set_unit("nameplate2", ENEMY2)
    a.fire("NAME_PLATE_UNIT_ADDED", "nameplate2")
    w.advance(3)
    assert b.run("return NS.Sync.stats.events") == sent, "sighting re-shared too soon"
    assert a.run("return NS.Sync.stats.events") == 0, "Alice re-shared a sighting Bob just shared"
    assert not w.errors(), w.errors()


@test
def mutes_hide_popups():
    w, a, b = two_clients()
    a.set_unit("target", ENEMY)
    a.run("NS.DB:AddPlayer(NS.Detect:ReadUnit('target'))")
    w.advance(3)
    b.run("NS.DB:SetMute('authors', NS.DB.AuthorKey('Alice Ashford'), true)")
    a.fire("PARTY_KILL", a.guid, ENEMY["guid"])
    w.advance(3)
    assert not b.log_has("killed|r"), "muted guildmate's kill still popped up"
    assert b.entry(ENEMY_KEY) is None, "muted guildmate's report still listed"
    b.run("NS.DB:SetMute('authors', NS.DB.AuthorKey('Alice Ashford'), false)")
    assert b.entry(ENEMY_KEY) is not None, "unmute didn't restore the entry"
    b.run("NS.db.settings.alertsOn = false")
    a.fire("PARTY_KILL", a.guid, ENEMY["guid"])  # deduped within 3s; advance first
    w.advance(5)
    a.fire("PARTY_KILL", a.guid, ENEMY["guid"])
    w.advance(3)
    assert not b.log_has("killed|r"), "alerts master switch didn't silence popups"
    assert not w.errors(), w.errors()


@test
def tampered_records_rejected():
    w, a, b = two_clients()
    # Bob claims to send a record authored by Alice as his own push (D)
    fake = a.run("""
      local r = { kind='P', author='Alice Ashford', updated=NS.Now(), key='evil-guy', name='Evil', surname='Guy',
                  ganks=99, verified=0, kills=0, kos=true, status='active' }
      return NS.Comm.Serialize(r)""")
    parts = b.run(f"return NS.Comm.Encode('D', {repr_lua(fake)})")
    for i in range(1, len(parts) + 1):
        a.fire("CHAT_MSG_ADDON", "NSHit", parts[i], "GUILD", "Bob Brightwood")
    assert a.entry("evil-guy") is None, "forged push was accepted"
    assert a.log_has("is not the sender"), "no rejection logged"
    # garbage
    a.fire("CHAT_MSG_ADDON", "NSHit", "1Dzzzz:1/1:\x1fbroken", "GUILD", "Bob Brightwood")
    a.fire("CHAT_MSG_ADDON", "NSHit", "hello", "GUILD", "Bob Brightwood")
    assert not w.errors(), w.errors()


def repr_lua(s):
    return '"' + "".join(ch if ch.isalnum() or ch in " .:-_" else "\\%03d" % ord(ch) for ch in s) + '"'


@test
def lockdown_holds_then_sends():
    w, a, b = two_clients()
    a.S.cfg.instance = True
    a.set_unit("target", ENEMY)
    a.run("NS.DB:AddPlayer(NS.Detect:ReadUnit('target'))")
    w.advance(10)
    assert b.entry(ENEMY_KEY) is None, "message got through during lockdown"
    assert a.log_has("addon message lockdown"), "lockdown not detected"
    a.S.cfg.instance = False
    a.fire("ZONE_CHANGED_NEW_AREA")
    w.advance(5)
    assert b.entry(ENEMY_KEY) is not None, "held message never sent after lockdown"
    assert not w.errors(), w.errors()


@test
def unknown_send_error_retries():
    """An unrecognised send result (e.g. 9 GeneralError) must not drop messages or blame trial accounts."""
    w, a, b = two_clients()
    a.S.cfg.sendError = 9
    a.set_unit("target", ENEMY)
    a.run("NS.DB:AddPlayer(NS.Detect:ReadUnit('target'))")
    w.advance(30)
    assert b.entry(ENEMY_KEY) is None
    assert a.log_has("send failed: code 9"), a.log_lines()[-5:]
    a.S.cfg.sendError = None
    w.advance(150)
    assert b.entry(ENEMY_KEY) is not None, "message lost after transient send errors"
    assert not any("Trial" in l for l in a.log_lines())
    assert not w.errors(), w.errors()


@test
def newcomer_served_once():
    """Two veterans serving one newcomer must not each send every record (GUILD reaches everyone)."""
    w = World()
    a = w.add("Alice Ashford", "Player-1-0000000A")
    b = w.add("Bob Brightwood", "Player-1-0000000B")
    for i in range(60):
        a.run(f"NS.DB:AddPlayer({{name='Foe{i}', surname='Num{i}', faction='Horde'}})")
    w.advance(300)
    assert b.count("P") == 60
    sa, sb = a.S.sent, b.S.sent
    c = w.add("Cal Newman", "Player-1-0000000C")
    w.advance(400)
    assert c.count("P") == 60, c.count("P")
    sent = (a.S.sent - sa) + (b.S.sent - sb)
    print(f"      newcomer got 60 records; veterans sent {sent} parts")
    assert sent < 60, sent
    assert not w.errors(), w.errors()


@test
def steady_state_traffic_is_small():
    w = World()
    cs = [w.add(f"Mate{i} Test", f"Player-1-000001{i:02d}") for i in range(6)]
    cs[0].run("NS.DB:AddPlayer({name='Some', surname='Enemy', faction='Horde'})")
    w.advance(60)
    sent_before = sum(c.S.sent for c in cs)
    w.advance(20 * 60, dt=1.0)
    sent = sum(c.S.sent for c in cs) - sent_before
    hellos = sum(c.run("return NS.Sync.stats.hellos") for c in cs)
    print(f"      6 clients in sync for 20 min: {sent} parts sent ({sent / 20:.1f}/min guild-wide), {hellos} hellos total")
    assert sent < 6 * 10, f"too chatty: {sent} parts in 20 minutes"
    assert all(c.count() == 1 for c in cs)
    assert not w.errors(), w.errors()


@test
def big_catch_up():
    w = World()
    a = w.add("Alice Ashford", "Player-1-0000000A")
    w.advance(10)
    a.run("""for i = 1, 400 do
      NS.Sync:Publish({ kind='P', key=NS.DB.MakeKey('Enemy'..i, 'Bulk'), name='Enemy'..i, surname='Bulk', faction='Horde',
        classFile='MAGE', guild='Some Guild', race='Orc', ganks=i % 5, verified=0, kills=i % 3, kos=(i % 7 == 0),
        reason='reason number '..i, zone='Hillsbrad Foothills', subzone='Tarren Mill', x=50.5, y=40.1, lastSeen=NS.Now(),
        status='active' }, true)
    end""")
    b = w.add("Bob Brightwood", "Player-1-0000000B")
    t = 0
    while b.count() < 400 and t < 1800:
        w.advance(30, dt=0.5)
        t += 30
    print(f"      400 records reached a new client in ~{t}s ({a.S.sent} parts sent by Alice)")
    assert b.count() == 400, b.count()
    assert not w.errors(), w.errors()


@test
def remove_and_kos_toggle():
    w, a, b = two_clients()
    a.set_unit("target", ENEMY)
    a.run("NS.DB:AddPlayer(NS.Detect:ReadUnit('target'))")
    a.run(f"NS.DB:SetKOS(NS.DB:Index().byKey['{ENEMY_KEY}'], true)")
    w.advance(3)
    assert b.entry(ENEMY_KEY).kos, "KOS didn't sync"
    a.run(f"NS.DB:RemoveMine('{ENEMY_KEY}')")
    w.advance(3)
    assert b.entry(ENEMY_KEY) is None, "removal didn't sync"
    assert not w.errors(), w.errors()


@test
def hitlist_guard_and_import():
    if not os.path.exists(HITLIST_SV):
        print("      (skipped: no Hitlist SavedVariables on this machine)")
        return
    sv = open(HITLIST_SV, encoding="utf-8").read()
    G = hitlist_guild()
    w = World()
    # A real guild name from the saved file so the guildmates' reports apply.
    a = w.add(ME, "Player-1-0000000A", guild=G, sv=sv, addons={"Hitlist": True})
    w.advance(5)
    assert a.NS.blocked, "should be blocked while Hitlist is loaded"
    assert a.count() == 0
    assert not any("NSHit" in str(m) for m in [a.S.sent]) or a.S.sent == 0, "blocked client sent messages"
    a.run("NS.Import:ImportAndDisableHitlist(true)")
    assert a.S.reloaded and a.S.disabled["Hitlist"], "didn't disable Hitlist and reload"
    saved = a.dump_sv()
    # "reload": a new client with the saved data, Hitlist now disabled
    w.clients.remove(a)
    a2 = w.add(ME, "Player-1-0000000A", guild=G, sv=saved)
    b = w.add("Bob Brightwood", "Player-1-0000000B", guild=G)
    w.advance(240, dt=0.5)
    mine = a2.run("local n=0 for _, r in pairs(NS.DB:Records()) do if r.kind=='P' and NS.DB:IsMine(r) then n=n+1 end end return n")
    total = a2.count("P")
    print(f"      imported {mine} own entries, {total - mine} guildmates' reports; Bob has {b.count('P')}")
    assert mine >= 20, mine
    assert total > mine, "guildmates' Hitlist reports weren't imported"
    assert b.count() == a2.count(), (b.count(), a2.count())
    assert a2.g.NotShitHitlistDB.pendingImport is None, "pending import not cleared"
    assert not w.errors(), w.errors()


@test
def import_after_hitlist_disabled():
    """Hitlist already off: Settings > Import turns it on for one reload, imports, turns it off."""
    if not os.path.exists(HITLIST_SV):
        print("      (skipped: no Hitlist SavedVariables on this machine)")
        return
    hsv = open(HITLIST_SV, encoding="utf-8").read()
    G = hitlist_guild()
    w = World()
    a = w.add(ME, "Player-1-0000000A", guild=G)
    a.S.cfg.installed["Hitlist"] = True
    w.advance(5)
    assert not a.NS.blocked
    a.run("NS.Import:StartHandoff()")
    assert a.S.reloaded and a.S.enabled["Hitlist"], "didn't enable Hitlist and reload"
    saved = a.dump_sv()
    w.clients.remove(a)
    # reload 1: both addons load
    a2 = w.add(ME, "Player-1-0000000A", guild=G, sv=saved + chr(10) + hsv, addons={"Hitlist": True})
    w.advance(5)
    assert a2.NS.blocked
    assert a2.S.reloaded and a2.S.disabled["Hitlist"], "handoff didn't import+disable"
    assert a2.g.NotShitHitlistDB.importHandoff is None
    saved = a2.dump_sv()
    w.clients.remove(a2)
    # reload 2: Hitlist off, import applied
    a3 = w.add(ME, "Player-1-0000000A", guild=G, sv=saved)
    w.advance(30)
    assert a3.count("P") >= 20, a3.count("P")
    assert not w.errors(), w.errors()


@test
def stale_handoff_flag_cleared():
    w = World()
    a = w.add("Alice Ashford", "Player-1-0000000A", sv="NotShitHitlistDB = { importHandoff = 1 }")
    w.advance(5)
    assert a.g.NotShitHitlistDB.importHandoff is None
    assert not w.errors(), w.errors()


@test
def backup_string_import():
    w = World()
    a = w.add("Alice Ashford", "Player-1-0000000A")
    w.advance(5)
    # build a HITLIST1 backup the way Hitlist does (hex strings)
    def h(s):
        return "s" + s.encode().hex() + ";"
    prof = "{" + h("name") + h("Gerald") + h("surname") + h("Smith") + h("count") + "n3;" + h("verified") + "n2;" + h("kos") + "T" + h("kills") + "n1;" + "}"
    backup = "HITLIST1:{" + h("personal") + "{n1;" + prof + "}" + h("schema") + "n5;}"
    ok = a.run(f"return (NS.Import:FromBackupText({repr_lua(backup)}))")
    assert ok, "backup import failed"
    e = a.entry("gerald-smith")
    assert e and e.ganks == 3 and e.verified == 2 and e.kos and e.kills == 1, e
    bad = a.run("return select(2, NS.Import:FromBackupText('nope'))")
    assert "HITLIST1" in bad, bad
    assert not w.errors(), w.errors()


@test
def ui_smoke():
    w, a, b = two_clients()
    a.set_unit("target", ENEMY)
    a.run("NS.Detect:AddTarget()")
    a.run("NS.DB:SetGuildKOS('No Mercy', true)")
    a.fire("PARTY_KILL", a.guid, ENEMY["guid"])
    w.advance(3)
    a.run(f"""
      NS.UI:Show('list'); NS.UI.selected = '{ENEMY_KEY}'; NS.UI:Refresh()
      NS.UI.filter = 'guilds'; NS.UI.selected = 'guild:no mercy'; NS.UI:Refresh()
      NS.UI.filter = 'kos'; NS.UI:Refresh(); NS.UI.filter = 'mine'; NS.UI:Refresh()
      NS.UI:Show('leaderboard'); NS.UI.boardWeek = false; NS.UI:Refresh()
      NS.UI:Show('settings')
      NS.UI:ShowAddByName(); NS.UI:ShowReport(); NS.UI:ShowImport(); NS.UI:ShowHitlistGuard()
      for _, t in ipairs({{'banner','kill','spot','gank','death','guard','nonsense'}}) do NS.Alerts:Test(t) end
      NS.UI:MinimapMenu(UIParent)
      NS.Alerts:RefreshSkulls(); NS.Alerts:UpdateTargetTag()
      SlashCmdList.NOTSHITHITLIST('status'); SlashCmdList.NOTSHITHITLIST('probe'); SlashCmdList.NOTSHITHITLIST('help')
      SlashCmdList.NOTSHITHITLIST('note something looked off'); SlashCmdList.NOTSHITHITLIST('alerts')
      SlashCmdList.NOTSHITHITLIST('alerts'); SlashCmdList.NOTSHITHITLIST('pause'); SlashCmdList.NOTSHITHITLIST('pause')
    """)
    w.advance(3)
    assert a.log_has("[NOTE] something looked off")
    assert not w.errors(), w.errors()


def main():
    only = None
    if "-k" in sys.argv:
        only = sys.argv[sys.argv.index("-k") + 1]
    passed = failed = 0
    for fn in TESTS:
        if only and only not in fn.__name__:
            continue
        try:
            fn()
            print(f"PASS  {fn.__name__}")
            passed += 1
        except Exception as e:  # noqa
            failed += 1
            print(f"FAIL  {fn.__name__}: {e}")
            if VERBOSE:
                traceback.print_exc()
    print(f"\n{passed} passed, {failed} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
