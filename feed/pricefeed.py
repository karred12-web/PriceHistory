#!/usr/bin/env python3
"""Price feed engine for the PriceHistory addon (WoW: Forever).

Pulls daily auction prices for one auction house from Umbral Market
(https://umbralmarket.com/forever), keeps them in SQLite so history outlives
Umbral's 90-day window, and renders Data.lua in the format PriceHistory.lua
reads as its seed snapshot.

Standard library only. Usage:
    pricefeed.py poll      # cheap check of /houses; fetch + render only when Umbral
                           # has published a newer scan (what the timer calls)
    pricefeed.py fetch     # pull history (+ item names once a day) into the DB
    pricefeed.py render    # write OUT_DIR/Data.lua and OUT_DIR/status.json
    pricefeed.py run       # fetch, then render, unconditionally

Settings come from environment variables (see pricefeed.env).
"""
import datetime
import gzip
import json
import os
import sqlite3
import sys
import time
import urllib.request

API = "https://umbralmarket.com/api/forever/v1"
USER_AGENT = "PriceHistory-addon-feed/1.0 (personal use)"

REGION = os.environ.get("PF_REGION", "eu")
SET = os.environ.get("PF_SET", "A")            # A=PvP B=PvE D=RP E=RP-PvP
FACTION = os.environ.get("PF_FACTION", "horde")  # alliance | horde | neutral
DB_PATH = os.environ.get("PF_DB", "/var/lib/pricefeed/prices.db")
OUT_DIR = os.environ.get("PF_OUT", "/srv/pricefeed")
KEEP_DAYS = int(os.environ.get("PF_KEEP_DAYS", "120"))  # days written to Data.lua
NAMES_EVERY = int(os.environ.get("PF_NAMES_EVERY", "86400"))
PC_SYNC_SECS = 120  # how often Sync-PriceFeed.ps1 checks status.json on the PC

# PriceHistory/Auctionator count days from local midnight 2020-01-01. Umbral days
# start 00:00 UTC; for European time zones both land on the same day number.
EPOCH_2020 = 1577836800


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def get_json(path):
    req = urllib.request.Request(API + path, headers={
        "User-Agent": USER_AGENT, "Accept-Encoding": "gzip", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        body = r.read()
        if r.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
    return json.loads(body)


def db():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    con = sqlite3.connect(DB_PATH)
    con.executescript("""
        CREATE TABLE IF NOT EXISTS price (
            house INTEGER, day INTEGER, item INTEGER,
            minp INTEGER, mkt INTEGER, med INTEGER, qty INTEGER,
            PRIMARY KEY (house, day, item)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS item (id INTEGER PRIMARY KEY, name TEXT);
        CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
    """)
    return con


def meta_get(con, k, default=None):
    row = con.execute("SELECT v FROM meta WHERE k=?", (k,)).fetchone()
    return row[0] if row else default


def meta_set(con, k, v):
    con.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (k, str(v)))


def house_info():
    """(house id, set label, Blizzard publish time of the latest scan) from /houses (~1 kB)."""
    houses = get_json(f"/houses?region={REGION}")
    for s in houses["sets"]:
        if s["set"] == SET:
            return s["houses"][FACTION], s["label"], int(s.get("updated") or 0)
    raise SystemExit(f"set {SET} not found in region {REGION}")


def fetch(info=None):
    """Store the house's daily history. Returns the Blizzard publish time it reflects."""
    con = db()
    house, label, _ = info or house_info()
    meta_set(con, "house", house)
    meta_set(con, "label", f"{REGION.upper()} {label} {FACTION.capitalize()}")

    h = get_json(f"/history?region={REGION}&house={house}")
    fields = h["fields"]
    idx = [fields.index(f) for f in ("minp", "mkt", "med", "qty")]
    days = [(ts - EPOCH_2020) // 86400 for ts in h["days"]]
    rows = []
    for item, series in h["items"].items():
        for day, v in zip(days, series):
            if v and v[idx[0]]:
                rows.append((house, day, int(item), *(v[i] for i in idx)))
    with con:
        con.executemany("INSERT OR REPLACE INTO price VALUES (?,?,?,?,?,?,?)", rows)
        meta_set(con, "fetched", int(time.time()))
        meta_set(con, "source_ts", int(h.get("ts") or 0))
    log(f"history: house {house}, {len(h['items'])} items, {len(days)} days, {len(rows)} rows, "
        f"scan {time.strftime('%H:%M', time.gmtime(int(h.get('ts') or 0)))} UTC")

    if time.time() - int(meta_get(con, "names_at", 0)) >= NAMES_EVERY:
        it = get_json(f"/items?region={REGION}&set={SET}&faction={FACTION}")
        fi, fn, fb = it["fields"].index("id"), it["fields"].index("name"), it["fields"].index("bkey")
        names = {}
        for row in it["rows"]:
            if not row[fb] and row[fn]:  # base items only, no variants
                names[row[fi]] = row[fn]
        with con:
            con.executemany("INSERT OR REPLACE INTO item VALUES (?,?)", names.items())
            meta_set(con, "names_at", int(time.time()))
        log(f"names: {len(names)} items")
    ts = int(meta_get(con, "source_ts", 0))
    con.close()
    return ts


def poll():
    """Fetch and render only when Umbral has a scan newer than the one we last rendered.
    Umbral caches /history for up to 15 min, so if it still serves the older scan we
    leave the marker alone and the next poll tries again."""
    con = db()
    seen = int(meta_get(con, "rendered_scan", 0))
    con.close()
    info = house_info()
    if info[2] <= seen:
        return
    got = fetch(info)
    if got < info[2]:
        log(f"new scan {info[2]} announced, history still at {got}; retrying next poll")
        if got <= seen:
            return
    render()
    con = db()
    with con:
        meta_set(con, "rendered_scan", got)
    con.close()


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ") + '"'


def render():
    con = db()
    house = int(meta_get(con, "house", 0))
    last = con.execute("SELECT MAX(day) FROM price WHERE house=?", (house,)).fetchone()[0]
    if last is None:
        raise SystemExit("no data yet, run fetch first")
    first = con.execute("SELECT MIN(day) FROM price WHERE house=?", (house,)).fetchone()[0]
    base = max(first, last - KEEP_DAYS + 1)
    n = last - base + 1

    series = {}
    for item, day, minp, mkt, qty, med in con.execute(
            "SELECT item, day, minp, mkt, qty, med FROM price WHERE house=? AND day>=? ORDER BY item",
            (house, base)):
        s = series.get(item)
        if s is None:
            s = series[item] = ([0] * n, [0] * n, [0] * n, [0] * n)
        i = day - base
        s[0][i], s[1][i], s[2][i], s[3][i] = minp, max(mkt or 0, minp), qty or 0, max(med or 0, minp)
    names = dict(con.execute("SELECT id, name FROM item"))

    ts = int(time.time())
    scanned = int(meta_get(con, "source_ts", 0))  # Blizzard publish time of the newest scan
    # Blizzard publishes each house hourly. Data reaches the PC some time later (Umbral's own
    # scan, its 15-min cache, our 5-min poll, the PC's 2-min sync). That delay was ts - scanned
    # this time, so assume the next scan arrives the same amount after the next publish.
    every = 3600
    delay = min(max(ts - scanned, 0), every) if scanned else 0
    nxt = scanned + every + delay + PC_SYNC_SECS if scanned else 0
    label = meta_get(con, "label", "")
    out = [f"PriceHistory_Data={{base={base},n={n},house={house},label={lua_str(label)},"
           f"ts={ts},scanned={scanned},next={nxt},every={every},src=\"Data by Umbral Market (umbralmarket.com/forever)\",\nd={{"]
    # Segments: daily lowest buyout ; market value (avg cheapest 15%) ; units listed ; median listing.
    for item in sorted(series):
        lo, hi, q, md = series[item]
        out.append(f'[{item}]="{",".join(map(str, lo))};{",".join(map(str, hi))};{",".join(map(str, q))};{",".join(map(str, md))}",')
    out.append("},\nnames={")
    for item in sorted(series):
        if item in names:
            out.append(f"[{item}]={lua_str(names[item])},")
    out.append("}}\n")
    con.close()

    os.makedirs(OUT_DIR, exist_ok=True)
    tmp = os.path.join(OUT_DIR, ".Data.lua.tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(out))
    os.replace(tmp, os.path.join(OUT_DIR, "Data.lua"))

    day0 = datetime.date(2020, 1, 1)
    status = {"house": house, "label": label, "items": len(series), "days": n,
              "from": str(day0 + datetime.timedelta(days=base)),
              "to": str(day0 + datetime.timedelta(days=last)),
              "rendered": ts, "scanned": scanned, "next": nxt, "every": every, "credit": "Data by Umbral Market", "home": "https://umbralmarket.com/forever"}
    tmp = os.path.join(OUT_DIR, ".status.json.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(status, f, indent=1)
    os.replace(tmp, os.path.join(OUT_DIR, "status.json"))
    log(f"render: {len(series)} items, {n} days ({status['from']} .. {status['to']})")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "run"
    if cmd == "poll":
        poll()
    if cmd in ("fetch", "run"):
        fetch()
    if cmd in ("render", "run"):
        render()
    if cmd not in ("poll", "fetch", "render", "run"):
        raise SystemExit(__doc__)
