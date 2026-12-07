"""Read Not Shit Hitlist's SavedVariables straight from the WoW folder.

WoW writes SavedVariables on /reload and on logout, so: do the thing in game,
/reload, then run this.

Usage:
  .venv/Scripts/python tools/nshlog.py                 summary + log of the last session
  .venv/Scripts/python tools/nshlog.py --sessions 3    last 3 sessions
  .venv/Scripts/python tools/nshlog.py --all           whole log
  .venv/Scripts/python tools/nshlog.py --grep sync     only lines containing "sync"
  .venv/Scripts/python tools/nshlog.py --records       list every record per guild
  .venv/Scripts/python tools/nshlog.py --file PATH     a SavedVariables file someone sent you
"""
import argparse
import glob
import os
import sys
import time

import lupa.lua51 as L

WOW = r"D:\Program Files (x86)\World of Warcraft\_forever_\WTF\Account"


def find_files():
    return sorted(glob.glob(os.path.join(WOW, "*", "SavedVariables", "NotShitHitlist.lua")))


def load(path):
    lua = L.LuaRuntime(unpack_returned_tuples=True, encoding=None)
    lua.execute(b'os.setlocale("C")')
    lua.execute(open(path, "rb").read())
    return lua


def s(v):
    if isinstance(v, bytes):
        return v.decode("utf-8", "replace")
    return v


def pairs(t):
    return [(s(k), v) for k, v in t.items()] if t is not None else []


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--file")
    ap.add_argument("--sessions", type=int, default=1)
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--grep")
    ap.add_argument("--records", action="store_true")
    args = ap.parse_args()

    files = [args.file] if args.file else find_files()
    if not files:
        print("No NotShitHitlist.lua SavedVariables found yet. Log in with the addon and /reload once.")
        sys.exit(1)
    for path in files:
        mtime = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(os.path.getmtime(path)))
        print(f"== {path}\n   written {mtime}")
        lua = load(path)
        g = lua.globals()
        db, log = g.NotShitHitlistDB, g.NotShitHitlistLog

        if db is not None:
            st = db[b"settings"]
            print("   settings:", " ".join(f"{k}={s(v)}" for k, v in sorted(pairs(st))))
            for gkey, c in pairs(db[b"guilds"]):
                recs = c[b"records"]
                kinds = {}
                for _, r in pairs(recs):
                    kinds[s(r[b"kind"])] = kinds.get(s(r[b"kind"]), 0) + 1
                seen = len(list(pairs(c[b"seen"])))
                print(f"   guild <{gkey}>: {sum(kinds.values())} records {kinds}, {seen} sightings")
                if args.records:
                    for rid, r in sorted(pairs(recs)):
                        fields = " ".join(f"{s(k)}={s(v)}" for k, v in sorted(pairs(r)) if s(k) not in ("id", "kind"))
                        print(f"      {rid}: {fields}")
            m = db[b"mutes"]
            if m is not None:
                parts = [f"{kind}:{','.join(k for k, _ in pairs(m[kind.encode()]))}" for kind in ("authors", "targets", "guilds")]
                print("   mutes:", " ".join(parts), "allGuild=" + str(m[b"allGuild"]))
            if db[b"pendingImport"] is not None:
                print("   PENDING IMPORT still waiting")

        if log is None or log[b"lines"] is None:
            print("   (no log yet)")
            continue
        lines = [s(log[b"lines"][i]) for i in range(1, len(log[b"lines"]) + 1)]
        if not args.all:
            starts = [i for i, l in enumerate(lines) if "[session] ===" in l]
            if starts:
                lines = lines[starts[-min(args.sessions, len(starts))]:]
        if args.grep:
            lines = [l for l in lines if args.grep.lower() in l.lower()]
        errors = [l for l in lines if "[ERROR]" in l or "[WARN]" in l]
        print(f"   log: {len(lines)} lines shown, {len(errors)} errors/warnings\n")
        for l in lines:
            print(l)


if __name__ == "__main__":
    main()
