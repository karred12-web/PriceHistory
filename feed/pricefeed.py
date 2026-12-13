#!/usr/bin/env python3
"""Price feed engine for the PriceHistory addon (WoW: Forever).

Pulls auction data for the three auction houses (Alliance, Horde, Blackwater) of one
ruleset from Umbral Market (https://umbralmarket.com/forever), keeps it in SQLite so
history outlives Umbral's 90-day window, and renders two Lua files for the addon:

  Data.lua       daily history of the main house (PF_FACTION) + names; the format
                 PriceHistory.lua reads as its seed snapshot. Unchanged layout.
  DataExtra.lua  everything else (global PriceHistory_Extra): daily history of the
                 other two houses, the latest scan of all three houses including
                 variants, item info, TSM sales values, hourly series of the main
                 house (built from Umbral's hourly scans), and all recipes.

Hours the feed did not scan itself (the PC was off) are backfilled from Umbral's hourly
history for the few items the addon asks for (watchlist, recent items, top flips), one
request per item; the addon draws the day's value for the rest.

Standard library only. Usage:
    pricefeed.py poll      # cheap check of /houses; fetch + render only when Umbral
                           # has published a newer scan (what the app calls)
    pricefeed.py fetch     # fetch everything now
    pricefeed.py render    # write the Lua files and status.json from the DB
    pricefeed.py run       # fetch, then render, unconditionally

Settings come from configure(), which the Windows tray app in app/ calls when it imports
this module, or from the PF_* environment variables when it runs on its own.
"""
import datetime
import glob
import json
import os
import re
import shutil
import sqlite3
import sys
import time
import urllib.request
import zlib

API = "https://umbralmarket.com/api/forever/v1"
USER_AGENT = "PriceHistory-addon-feed/1.0 (personal use)"
FACTIONS = ("alliance", "horde", "neutral")

REGION = os.environ.get("PF_REGION", "eu")
SET = os.environ.get("PF_SET", "A")              # A=PvP B=PvE D=RP E=RP-PvP
FACTION = os.environ.get("PF_FACTION", "horde")  # main house: alliance | horde | neutral
DB_PATH = os.environ.get("PF_DB", "/var/lib/pricefeed/prices.db")
OUT_DIR = os.environ.get("PF_OUT", "/srv/pricefeed")
STATUS_DIR = os.environ.get("PF_STATUS_DIR", "") or OUT_DIR    # where status.json goes
KEEP_DAYS = int(os.environ.get("PF_KEEP_DAYS", "120"))          # days of daily history in the Lua files
HOURLY_HOURS = int(os.environ.get("PF_HOURLY_HOURS", "48"))     # hours of hourly series in DataExtra.lua
SNAP_KEEP_DAYS = int(os.environ.get("PF_SNAP_KEEP_DAYS", "14"))  # hourly scans kept in the DB
BACKFILL_MAX = int(os.environ.get("PF_BACKFILL_MAX", "60"))     # items backfilled per pass (one request each)
BACKFILL_PAUSE = 0.4                                             # seconds between those requests
# Items whose missing hours are backfilled: the addon's PriceHistoryDB.hourlyWant in these
# SavedVariables files (None: every account under the game folder OUT_DIR is in), plus PF_WANT.
SV_FILES = None
WANT = [int(v) for v in os.environ.get("PF_WANT", "").split(",") if v.strip().isdigit()]
VDAY_KEEP_DAYS = int(os.environ.get("PF_VDAY_KEEP_DAYS", "120"))  # daily variant values kept in the DB
VD_DAYS = int(os.environ.get("PF_VD_DAYS", "30"))                # days of variant values in DataExtra.lua
# DataExtra.lua sections to leave out, comma separated: hd, snap, sfx, info, names, tsm, hourly,
# vd, recipes (with professions), or one house of hd/snap as "hd:110" / "snap:110". The DB keeps everything.
EXTRA_SKIP = {p.strip() for p in os.environ.get("PF_EXTRA_SKIP", "").split(",") if p.strip()}
OTHER_HISTORY_EVERY = 3 * 3600   # daily history of the non-main houses changes slowly
RECIPES_EVERY = 86400
PC_SYNC_SECS = int(os.environ.get("PF_SYNC_SECS", "0"))  # extra delay for a copy step; 0 when writing straight into the addon
EVERY = 3600                     # Blizzard publishes each house hourly
# How often poll() really asks /houses. The timer (and the tray app) call it every minute.
SLOW_POLL = 300    # while no scan is due
FAST_POLL = 60     # while one is due; Umbral caches /houses for 60 s
RETRY_POLL = 120   # a scan is announced but some answers still serve the older one
DUE_EARLY = 900    # fast checks start this long before the next scan is expected
DUE_LATE = 1800    # and stop when it is this late (Umbral or Blizzard outage)

# PriceHistory/Auctionator count days from local midnight 2020-01-01. Umbral days
# start 00:00 UTC; for European time zones both land on the same day number.
EPOCH_2020 = 1577836800
DAY0 = datetime.date(2020, 1, 1)
CREDIT = "Data by Umbral Market (umbralmarket.com/forever)"
MAX_BODY = 200_000_000   # the largest answer taken, before and after unzipping (the biggest is ~20 MB)


class FeedError(Exception):
    """A problem a caller can report and retry later (bad settings, no data yet)."""


def configure(**settings):
    """Override module settings by name (REGION, SET, FACTION, DB_PATH, OUT_DIR, STATUS_DIR,
    KEEP_DAYS, EXTRA_SKIP, PC_SYNC_SECS, ...). For programs that import this module."""
    g = globals()
    for k, v in settings.items():
        if k not in g or not k.isupper():
            raise KeyError(k)
        g[k] = set(v) if k == "EXTRA_SKIP" else v
    if "OUT_DIR" in settings and "STATUS_DIR" not in settings:
        g["STATUS_DIR"] = settings["OUT_DIR"]


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def get_json(path):
    req = urllib.request.Request(API + path, headers={
        "User-Agent": USER_AGENT, "Accept-Encoding": "gzip", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=90) as r:
        body = r.read(MAX_BODY + 1)
        gz = r.headers.get("Content-Encoding") == "gzip"
    too_big = FeedError(f"Umbral's answer to {path.split('?')[0]} is over {MAX_BODY // 1_000_000} MB; not read")
    if len(body) > MAX_BODY:
        raise too_big
    if gz:   # unzipped with a cap, so a small download can't unpack to gigabytes
        z = zlib.decompressobj(16 + zlib.MAX_WBITS)
        body = z.decompress(body, MAX_BODY + 1)
        if len(body) > MAX_BODY or z.unconsumed_tail:
            raise too_big
    return json.loads(body)


# --- storage -----------------------------------------------------------------
def db():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    con = sqlite3.connect(DB_PATH)
    con.executescript("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS price (          -- daily, base items (Umbral /history)
            house INTEGER, day INTEGER, item INTEGER,
            minp INTEGER, mkt INTEGER, med INTEGER, qty INTEGER,
            PRIMARY KEY (house, day, item)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS item (id INTEGER PRIMARY KEY, name TEXT);
        CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
        CREATE TABLE IF NOT EXISTS latest (         -- latest scan per house, base items and variants
            house INTEGER, item INTEGER, bkey TEXT,
            minp INTEGER, mkt INTEGER, med INTEGER, qty INTEGER, n INTEGER, chg24 REAL,
            PRIMARY KEY (house, item, bkey)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS snap (           -- hourly scans, base items
            house INTEGER, hour INTEGER, item INTEGER,
            minp INTEGER, mkt INTEGER, med INTEGER, qty INTEGER, n INTEGER,
            PRIMARY KEY (house, hour, item)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS vday (           -- daily values of variants, from hourly scans
            house INTEGER, day INTEGER, item INTEGER, bkey TEXT,
            minp INTEGER, mkt_sum INTEGER, qty_sum INTEGER, scans INTEGER,
            PRIMARY KEY (house, day, item, bkey)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS hfill (          -- hourly points from Umbral's per-item history,
            house INTEGER, hour INTEGER, item INTEGER,  -- for hours the feed didn't scan itself
            minp INTEGER, mkt INTEGER, med INTEGER, qty INTEGER,
            PRIMARY KEY (house, hour, item)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS hfill_at (       -- newest scan hour each item's backfill covers
            house INTEGER, item INTEGER, hour INTEGER,
            PRIMARY KEY (house, item)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS sfx (bkey TEXT PRIMARY KEY, sfx TEXT);
        CREATE TABLE IF NOT EXISTS tsm (id INTEGER PRIMARY KEY, spd REAL, rate REAL, avg INTEGER);
    """)
    cols = {r[1] for r in con.execute("PRAGMA table_info(item)")}
    for c, t in (("q", "INTEGER"), ("ilvl", "INTEGER"), ("req", "INTEGER"), ("cls", "INTEGER"),
                 ("sub", "INTEGER"), ("inv", "INTEGER"), ("icon", "TEXT")):
        if c not in cols:
            con.execute(f"ALTER TABLE item ADD COLUMN {c} {t}")
    return con


def meta_get(con, k, default=None):
    row = con.execute("SELECT v FROM meta WHERE k=?", (k,)).fetchone()
    return row[0] if row else default


def meta_set(con, k, v):
    con.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (k, str(v)))


# --- fetching ----------------------------------------------------------------
def house_set():
    """{faction: house id}, set label, the hour of the latest scan, and when Umbral stored
    the main house's latest scan (~1 kB call). Blizzard's publish minute drifts, so the
    stored time says when the next scan is likely: about an hour later."""
    houses = get_json(f"/houses?region={REGION}")
    for s in houses["sets"]:
        if s["set"] == SET:
            updated = int(s.get("updated") or 0)
            stored = int((s.get("scanned") or {}).get(FACTION) or 0)
            houses = {f: whole(s["houses"][f], None) for f in FACTIONS}
            if None in houses.values():
                raise FeedError(f"Umbral sent a house id that isn't a number: {s['houses']}")
            return houses, s["label"], updated, stored
    raise FeedError(f"set {SET} not found in region {REGION}")


def fetch_history(con, house):
    h = get_json(f"/history?region={REGION}&house={house}")
    fields = h["fields"]
    idx = [fields.index(f) for f in ("minp", "mkt", "med", "qty")]
    days = [(ts - EPOCH_2020) // 86400 for ts in h["days"]]
    rows = []
    for item, series in h["items"].items():
        for day, v in zip(days, series):
            if v and v[idx[0]]:
                rows.append((house, day, int(item), *(v[i] for i in idx)))
    ts = int(h.get("ts") or 0)
    with con:
        con.executemany("INSERT OR REPLACE INTO price VALUES (?,?,?,?,?,?,?)", rows)
        meta_set(con, f"hist_ts:{house}", ts)
        meta_set(con, f"hist_at:{house}", int(time.time()))
    log(f"history {house}: {len(h['items'])} items, {len(days)} days, scan {hhmm(ts)} UTC")
    return ts


def fetch_items(con, house, faction, main):
    """Latest scan of one house: prices of every item and variant, plus item info and TSM."""
    it = get_json(f"/items?region={REGION}&set={SET}&faction={faction}")
    F = {name: i for i, name in enumerate(it["fields"])}
    ts = int(it.get("ts") or 0)
    hour = ts - ts % 3600
    day = (ts - EPOCH_2020) // 86400
    new_scan = ts > int(meta_get(con, f"items_ts:{house}", 0))
    latest, snap, vday, info, sfx, tsm = [], [], [], {}, {}, {}
    for r in it["rows"]:
        iid, bkey = r[F["id"]], r[F["bkey"]] or ""
        minp, mkt, med, qty, n = (r[F[k]] for k in ("minp", "mkt", "med", "qty", "n"))
        latest.append((house, iid, bkey, minp, mkt, med, qty, n, r[F["chg24"]]))
        if bkey:
            if r[F["sfx"]]:
                sfx[bkey] = r[F["sfx"]]
            if new_scan and minp:
                vday.append((house, day, iid, bkey, minp, mkt or 0, qty or 0))
        else:
            info[iid] = (r[F["name"]], r[F["q"]], r[F["ilvl"]], r[F["req"]], r[F["cls"]],
                         r[F["sub"]], r[F["inv"]], r[F["icon"]])
            if new_scan and minp:
                snap.append((house, hour, iid, minp, mkt, med, qty, n))
        if main and r[F["sold_per_day"]] is not None:
            tsm[iid] = (r[F["sold_per_day"]], r[F["sale_rate"]], r[F["avg_sale"]])
    with con:
        con.execute("DELETE FROM latest WHERE house=?", (house,))
        con.executemany("INSERT OR REPLACE INTO latest VALUES (?,?,?,?,?,?,?,?,?)", latest)
        con.executemany("INSERT OR REPLACE INTO snap VALUES (?,?,?,?,?,?,?,?)", snap)
        con.executemany("""INSERT INTO vday VALUES (?,?,?,?,?,?,?,1)
            ON CONFLICT (house, day, item, bkey) DO UPDATE SET
              minp=MIN(minp, excluded.minp), mkt_sum=mkt_sum+excluded.mkt_sum,
              qty_sum=qty_sum+excluded.qty_sum, scans=scans+1""", vday)
        con.executemany("""INSERT INTO item (id, name, q, ilvl, req, cls, sub, inv, icon)
            VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT (id) DO UPDATE SET
              name=excluded.name, q=excluded.q, ilvl=excluded.ilvl, req=excluded.req,
              cls=excluded.cls, sub=excluded.sub, inv=excluded.inv, icon=excluded.icon""",
                        [(k, *v) for k, v in info.items()])
        con.executemany("INSERT OR REPLACE INTO sfx VALUES (?,?)", sfx.items())
        if tsm:
            con.executemany("INSERT OR REPLACE INTO tsm VALUES (?,?,?,?)", [(k, *v) for k, v in tsm.items()])
            meta_set(con, "tsm_ts", int(it.get("tsm_ts") or 0))
        if new_scan:
            meta_set(con, f"items_ts:{house}", ts)
        meta_set(con, f"scanned:{house}", int(it.get("scanned") or 0))
    log(f"items {house}: {len(latest)} rows ({len(latest) - len(info)} variants), scan {hhmm(ts)} UTC"
        + ("" if new_scan else " (already stored)"))
    return ts


def fetch_recipes(con):
    r = get_json("/recipes")
    with con:
        meta_set(con, "recipes_json", json.dumps({"recipes": r["recipes"], "professions": r["professions"]}))
        meta_set(con, "recipes_at", int(time.time()))
    log(f"recipes: {len(r['recipes'])}")


def prune(con):
    now = int(time.time())
    with con:
        con.execute("DELETE FROM snap WHERE hour < ?", (now - SNAP_KEEP_DAYS * 86400,))
        con.execute("DELETE FROM hfill WHERE hour < ?", (now - SNAP_KEEP_DAYS * 86400,))
        con.execute("DELETE FROM vday WHERE day < ?", ((now - EPOCH_2020) // 86400 - VDAY_KEEP_DAYS,))


def sv_files():
    """The addon's SavedVariables files: SV_FILES, or every account's under the game folder
    (OUT_DIR is .../_forever_/Interface/AddOns/PriceHistory)."""
    if SV_FILES is not None:
        return list(SV_FILES)
    game = os.path.normpath(os.path.join(OUT_DIR, "..", "..", ".."))
    return glob.glob(os.path.join(game, "WTF", "Account", "*", "SavedVariables", "PriceHistory.lua"))


def wanted_items():
    """Item ids to backfill, in the addon's order (it writes PriceHistoryDB.hourlyWant as
    "id,id,..." at logout), then PF_WANT; at most BACKFILL_MAX."""
    out = []
    for path in sv_files():
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                m = re.search(r'\["hourlyWant"\]\s*=\s*"([0-9,]*)"', f.read())
        except OSError:
            continue
        if m:
            out += [int(v) for v in m.group(1).split(",") if v]
    out += WANT
    seen = set()
    return [i for i in out if not (i in seen or seen.add(i))][:BACKFILL_MAX]


def backfill():
    """Fill the hours of the hourly window the feed didn't scan (the PC was off) from Umbral's
    per-item hourly history, for wanted_items() only: Umbral serves past hours one item per
    request and asks for whole-house requests, so this stays a few dozen calls after a gap.
    An item is fetched again only when a newer hour is missing than its last backfill covered.
    Returns the number of items fetched."""
    con = db()
    main = int(meta_get(con, "house", 0))
    hlast = con.execute("SELECT MAX(hour) FROM snap WHERE house=?", (main,)).fetchone()[0]
    if not (main and hlast):
        con.close()
        return 0
    hbase = hlast - (HOURLY_HOURS - 1) * 3600
    own = {h for (h,) in con.execute("SELECT DISTINCT hour FROM snap WHERE house=? AND hour>=?", (main, hbase))}
    missing = [h for h in range(hbase, hlast, 3600) if h not in own]
    if not missing:
        con.close()
        return 0
    done = dict(con.execute("SELECT item, hour FROM hfill_at WHERE house=?", (main,)))
    todo = [i for i in wanted_items() if done.get(i, 0) < missing[-1]]
    got = 0
    for k, item in enumerate(todo):
        if k:
            time.sleep(BACKFILL_PAUSE)
        try:
            h = get_json(f"/history/{item}?region={REGION}&house={main}&period=7d")
        except Exception as e:  # network trouble or the rate limit: try again after the next scan
            log(f"backfill: stopped at item {item} ({e})")
            break
        F = {name: i for i, name in enumerate(h.get("fields") or [])}
        rows = []
        if h.get("res") == "1h" and all(f in F for f in ("ts", "minp", "mkt", "med", "qty")):
            for p in h.get("points") or []:
                if p[F["minp"]]:
                    rows.append((main, p[F["ts"]] - p[F["ts"]] % 3600, item,
                                 p[F["minp"]], p[F["mkt"]], p[F["med"]], p[F["qty"]]))
        with con:
            con.executemany("INSERT OR REPLACE INTO hfill VALUES (?,?,?,?,?,?,?)", rows)
            con.execute("INSERT OR REPLACE INTO hfill_at VALUES (?,?,?)", (main, item, hlast))
        got += 1
    con.close()
    if todo:
        log(f"backfill: {got} of {len(todo)} items, {len(missing)} hours the feed didn't scan")
    return got


def backfill_and_render(status):
    """After a render: backfill missing hours and render again if anything came in. A failure
    here never costs the fresh prices just written."""
    try:
        if backfill():
            return render()
    except Exception as e:
        log(f"backfill failed: {e}")
    return status


def hhmm(ts):
    return time.strftime("%H:%M", time.gmtime(ts)) if ts else "--:--"


def fetch(hs=None, force_all=False, want=0):
    """Fetch what is due. Returns the oldest scan time among the data the main view needs.
    With want (a scan hour), skip the answers already stored at that scan: a retry while
    Umbral's cache still serves the older scan downloads only what is still behind."""
    houses, label = (hs or house_set())[:2]
    con = db()
    main = houses[FACTION]
    with con:
        meta_set(con, "house", main)
        meta_set(con, "label", f"{REGION.upper()} {label} {FACTION.capitalize()}")
        meta_set(con, "set_label", label)
        meta_set(con, "houses", json.dumps(houses))
    got = []
    for f, h in houses.items():
        have = int(meta_get(con, f"items_ts:{h}", 0))
        got.append(have if want and have >= want else fetch_items(con, h, f, h == main))
        if want and h == main and int(meta_get(con, f"hist_ts:{h}", 0)) >= want:
            got.append(int(meta_get(con, f"hist_ts:{h}", 0)))
            continue
        due = force_all or h == main or \
            time.time() - int(meta_get(con, f"hist_at:{h}", 0)) >= OTHER_HISTORY_EVERY
        if due:
            ts = fetch_history(con, h)
            if h == main:
                got.append(ts)
    if force_all or time.time() - int(meta_get(con, "recipes_at", 0)) >= RECIPES_EVERY:
        fetch_recipes(con)
    prune(con)
    con.close()
    return min(got)


def poll(now_ok=False):
    """Fetch and render only when Umbral has a scan newer than the one we last rendered.
    Umbral caches its answers for 5-15 min, so if it still serves the older scan we keep
    the marker below the announced scan and the next poll tries again.
    Call it every minute: it asks /houses only once next_check() is due (now_ok: ask anyway).
    Returns render()'s status when new files were written, else None."""
    now = int(time.time())
    if now < next_check() and not now_ok:
        return None
    con = db()
    seen = int(meta_get(con, "rendered_scan", 0))
    con.close()
    hs = house_set()
    status, behind = None, False
    if hs[2] > seen:
        got = fetch(hs, want=hs[2])
        behind = got < hs[2]
        if behind:
            log(f"new scan {hhmm(hs[2])} announced, some answers still at {hhmm(got)}; retrying in {RETRY_POLL // 60} min")
        if got > seen:
            status = backfill_and_render(render())
            seen = got
    con = db()
    with con:
        meta_set(con, "rendered_scan", seen)
        meta_set(con, "next_check", now + poll_wait(now, hs[3] or hs[2], behind))
    con.close()
    return status


def poll_wait(now, stored, behind):
    """Seconds until poll() should ask /houses again. stored: when Umbral stored the latest
    scan; the next one is expected about EVERY later, give or take Blizzard's drift."""
    if behind:
        return RETRY_POLL
    fast_from = stored + EVERY - DUE_EARLY
    if now < fast_from:
        return max(FAST_POLL, min(SLOW_POLL, fast_from - now))
    return FAST_POLL if now < stored + EVERY + DUE_LATE else SLOW_POLL


def next_check():
    """When poll() next asks /houses (unix seconds; 0 = now)."""
    con = db()
    t = int(meta_get(con, "next_check", 0))
    con.close()
    return t


def run():
    """Fetch everything and render, unconditionally. Returns render()'s status."""
    got = fetch(force_all=True)
    status = backfill_and_render(render())
    con = db()
    with con:
        meta_set(con, "rendered_scan", got)
    con.close()
    return status


# --- rendering ---------------------------------------------------------------
# The Lua files are code the game runs, and everything in them comes from Umbral's answers. So
# nothing reaches them as written: strings go through lua_str, numbers through num/whole (anything
# that isn't a finite number becomes empty or 0, or the row is left out), and the few bare tokens
# (bonus keys, icon file names) must match TOKEN or ICON.
CONTROL = re.compile(r"[\x00-\x1f\x7f]")
TOKEN = re.compile(r"[0-9A-Za-z_.:\-]+")
ICON = re.compile(r"[0-9A-Za-z_.\- ]+")   # a few of Umbral's icon names have spaces


def lua_str(s):
    """A Lua string literal. Control characters (a carriage return ends a Lua string with an
    error, which would cost the whole file) become spaces."""
    return '"' + CONTROL.sub(" ", str(s)).replace("\\", "\\\\").replace('"', '\\"') + '"'


def number(v):
    """v when it is a finite int or float, else None (strings, booleans, lists, NaN...)."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    if isinstance(v, float) and (v != v or v in (float("inf"), float("-inf"))):
        return None
    return v


def whole(v, default=0):
    """v as an int (floats truncated), or default when it isn't a number."""
    n = number(v)
    return int(n) if n is not None else default


def token(v, pattern=TOKEN):
    """v when it is a plain token (digits, letters, _ . : -), else ''."""
    return v if isinstance(v, str) and pattern.fullmatch(v) else ""


def num(v):
    """Compact number for comma lists: ints as is, floats to 3 decimals, anything else empty."""
    v = number(v)
    if v is None:
        return ""
    if isinstance(v, float):
        return ("%.3f" % v).rstrip("0").rstrip(".") if v != int(v) else str(int(v))
    return str(v)


def daily_series(con, house, base, n):
    """{item: (lows, mkt, qty, med)} lists of n days from base."""
    series = {}
    for item, day, minp, mkt, qty, med in con.execute(
            "SELECT item, day, minp, mkt, qty, med FROM price WHERE house=? AND day>=? ORDER BY item",
            (house, base)):
        item, day, minp = whole(item, None), whole(day, None), whole(minp)
        if item is None or day is None:
            continue
        s = series.get(item)
        if s is None:
            s = series[item] = ([0] * n, [0] * n, [0] * n, [0] * n)
        i = day - base
        if 0 <= i < n:
            s[0][i], s[1][i], s[2][i], s[3][i] = minp, max(whole(mkt), minp), whole(qty), max(whole(med), minp)
    return series


def series_line(key, s):
    return f'[{int(key)}]="' + ";".join(",".join(str(whole(v)) for v in part) for part in s) + '",'


def replace(tmp, dst):
    """os.replace, retried: on Windows a reader (antivirus, the game at /reload) can hold
    the target open for a moment."""
    for attempt in range(10):
        try:
            return os.replace(tmp, dst)
        except PermissionError:
            if attempt == 9:
                raise
            time.sleep(0.5)


def stage(name, text):
    """Write OUT_DIR/.name.tmp; commit() moves it into place. Returns its size."""
    os.makedirs(OUT_DIR, exist_ok=True)
    tmp = os.path.join(OUT_DIR, f".{name}.tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    return os.path.getsize(tmp)


def commit(*names):
    """Replace the files staged under these names, back to back, so the addon never
    loads a Data.lua and a DataExtra.lua from different renders. If one can't be replaced,
    the ones already replaced go back to their previous copies (kept as .name.prev, a hard
    link where the disk allows) and the error is raised."""
    prev, done = {}, []
    try:
        for name in names:
            dst, keep = os.path.join(OUT_DIR, name), os.path.join(OUT_DIR, f".{name}.prev")
            if os.path.exists(keep):
                os.remove(keep)
            if os.path.exists(dst):
                try:
                    os.link(dst, keep)
                except OSError:
                    shutil.copy2(dst, keep)
                prev[dst] = keep
        for name in names:
            dst = os.path.join(OUT_DIR, name)
            replace(os.path.join(OUT_DIR, f".{name}.tmp"), dst)
            done.append(dst)
    except OSError:
        for dst in done:
            if dst in prev:
                os.replace(prev.pop(dst), dst)
        raise
    finally:
        for keep in prev.values():
            try:
                os.remove(keep)
            except OSError:
                pass


def render():
    con = db()
    main = int(meta_get(con, "house", 0))
    houses = {f: whole(h, None) for f, h in json.loads(meta_get(con, "houses", "{}")).items() if f in FACTIONS}
    houses = {f: h for f, h in houses.items() if h is not None}
    set_label = meta_get(con, "set_label", "")
    last = whole(con.execute("SELECT MAX(day) FROM price WHERE house=?", (main,)).fetchone()[0], None)
    if last is None:
        raise FeedError("no data yet, run fetch first")
    first = whole(con.execute("SELECT MIN(day) FROM price WHERE house=?", (main,)).fetchone()[0], last)
    base = max(first, last - KEEP_DAYS + 1)
    n = last - base + 1
    names = dict(con.execute("SELECT id, name FROM item"))

    ts = int(time.time())
    scanned = int(meta_get(con, f"hist_ts:{main}", 0)) or int(meta_get(con, "source_ts", 0))
    # Data reaches the PC some time after the scan hour (Blizzard's drifting publish minute,
    # Umbral's own 5-min check, our poll, the PC's 2-min sync). That delay was ts - scanned this time, so assume
    # the next scan arrives the same amount after the next publish.
    delay = min(max(ts - scanned, 0), EVERY) if scanned else 0
    nxt = scanned + EVERY + delay + PC_SYNC_SECS if scanned else 0
    label = meta_get(con, "label", "")

    # Data.lua: main house daily history + names (layout the addon already reads).
    series = daily_series(con, main, base, n)
    out = [f"PriceHistory_Data={{base={base},n={n},house={main},label={lua_str(label)},"
           f"ts={ts},scanned={scanned},next={nxt},every={EVERY},src={lua_str(CREDIT)},\nd={{"]
    # Segments: daily lowest buyout ; market value (avg cheapest 15%) ; units listed ; median listing.
    out += [series_line(item, series[item]) for item in sorted(series)]
    out.append("},\nnames={")
    out += [f"[{item}]={lua_str(names[item])}," for item in sorted(series) if item in names]
    out.append("}}\n")
    size_main = stage("Data.lua", "\n".join(out))

    # DataExtra.lua: everything else.
    x = [f"PriceHistory_Extra={{ts={ts},scanned={scanned},main={main},base={base},n={n},"
         f"region={lua_str(REGION)},ruleset={lua_str(set_label)},src={lua_str(CREDIT)},"
         f"tsm_ts={int(meta_get(con, 'tsm_ts', 0))},"]
    sec = {}
    # Houses of this ruleset.
    x.append("houses={")
    for f, h in houses.items():
        fl = "Blackwater" if f == "neutral" else f.capitalize()
        x.append(f"[{h}]={{faction={lua_str(f)},label={lua_str(f'{REGION.upper()} {set_label} {fl}')},"
                 f"scanned={int(meta_get(con, f'items_ts:{h}', 0))}}},")
    x.append("},")
    # Daily history of the other houses, same base/n as Data.lua, same 4 segments.
    sec["hd"] = len(x)
    x.append("hd={")
    for f, h in houses.items():
        if h == main or f"hd:{h}" in EXTRA_SKIP:
            continue
        x.append(f"[{h}]={{")
        s = daily_series(con, h, base, n)
        x += [series_line(item, s[item]) for item in sorted(s)]
        x.append("},")
    x.append("},")
    # Latest scan of every house: base items keyed by id, variants by "id:bkey".
    # Value: "minp,mkt,med,qty,n,chg24" (chg24 = % change of mkt vs 24 h ago, may be empty).
    sec["snap"] = len(x)
    x.append("snap={")
    for f, h in houses.items():
        if f"snap:{h}" in EXTRA_SKIP:
            continue
        x.append(f"[{h}]={{")
        for item, bkey, minp, mkt, med, qty, nn, chg in con.execute(
                "SELECT item, bkey, minp, mkt, med, qty, n, chg24 FROM latest WHERE house=? ORDER BY item, bkey", (h,)):
            item = whole(item, None)
            if item is None or (bkey and not token(bkey)):
                continue
            key = f'["{item}:{bkey}"]' if bkey else f"[{item}]"
            x.append(f'{key}="{num(minp)},{num(mkt)},{num(med)},{num(qty)},{num(nn)},{num(chg)}",')
        x.append("},")
    x.append("},")
    # Variant suffix names by bonus key: "id:bkey" -> name .. " " .. sfx[bkey].
    sec["sfx"] = len(x)
    x.append("sfx={")
    x += [f"[{lua_str(k)}]={lua_str(v)}," for k, v in con.execute("SELECT bkey, sfx FROM sfx ORDER BY bkey")]
    x.append("},")
    # Item info: "q,ilvl,req,cls,sub,inv,icon".
    sec["info"] = len(x)
    x.append("info={")
    for iid, q, ilvl, req, cls, sub, inv, icon in con.execute(
            "SELECT id, q, ilvl, req, cls, sub, inv, icon FROM item WHERE q IS NOT NULL ORDER BY id"):
        x.append(f'[{iid}]="{num(q)},{num(ilvl)},{num(req)},{num(cls)},{num(sub)},{num(inv)},{token(icon, ICON)}",')
    x.append("},")
    # Item names not in Data.lua (items listed only in the other houses).
    sec["names"] = len(x)
    x.append("names={")
    x += [f"[{iid}]={lua_str(nm)}," for iid, nm in sorted(names.items()) if iid not in series and nm]
    x.append("},")
    # TSM region sales values: "sold_per_day,sale_rate,avg_sale".
    sec["tsm"] = len(x)
    x.append("tsm={")
    for iid, spd, rate, avg in con.execute("SELECT id, spd, rate, avg FROM tsm ORDER BY id"):
        x.append(f'[{iid}]="{num(spd)},{num(rate)},{num(avg)}",')
    x.append("},")
    # Hourly series of the main house, last HOURLY_HOURS hours up to our newest scan: our own
    # hourly scans, and for the hours we didn't scan, Umbral's per-item history where backfill()
    # fetched it. Per item "mkt;qty;minp", one value per hour from hbase, 0 = not listed / no data.
    # hours: indexes of the hours we scanned (every item known); fill[item]: the item is known
    # up to that index from its backfill. The addon fills other hours from the daily values.
    hlast = con.execute("SELECT MAX(hour) FROM snap WHERE house=?", (main,)).fetchone()[0]
    hs = {}
    sec["hourly"] = len(x)
    if hlast:
        hbase = hlast - (HOURLY_HOURS - 1) * 3600
        hn = HOURLY_HOURS
        hours = sorted(h for (h,) in con.execute(
            "SELECT DISTINCT hour FROM snap WHERE house=? AND hour>=?", (main, hbase)))
        x.append(f"hourly={{house={main},base={hbase},step=3600,n={hn},scans={len(hours)},"
                 f'hours="{",".join(str((h - hbase) // 3600) for h in hours)}",')
        fill = {whole(item): (whole(h) - hbase) // 3600 for item, h in con.execute(
            "SELECT item, hour FROM hfill_at WHERE house=? AND hour>=?", (main, hbase))}
        if fill:
            x.append("fill={" + ",".join(f"[{i}]={v}" for i, v in sorted(fill.items())) + "},")
        # Backfilled points first, so our own scans win where both have the hour.
        for table in ("hfill", "snap"):
            for item, hour, mkt, qty, minp in con.execute(
                    f"SELECT item, hour, mkt, qty, minp FROM {table} WHERE house=? AND hour>=? AND hour<=?",
                    (main, hbase, hlast)):
                item, i = whole(item, None), (whole(hour) - hbase) // 3600
                if item is None or not 0 <= i < hn:
                    continue
                s = hs.get(item)
                if s is None:
                    s = hs[item] = ([0] * hn, [0] * hn, [0] * hn)
                s[0][i], s[1][i], s[2][i] = whole(mkt), whole(qty), whole(minp)
        x += [series_line(item, hs[item]) for item in sorted(hs)]
        x.append("},")
    # Daily variant values of the main house, from our hourly scans, last VD_DAYS days.
    # Variants are listed sporadically, so this one is sparse: per "id:bkey"
    # "day:lows:mkt:qty,day:lows:mkt:qty,..." (day numbers as in Data.lua; mkt and qty
    # averaged over the day's scans).
    sec["vd"] = len(x)
    x.append(f"vd={{house={main},")
    vs = {}
    for item, bkey, day, minp, ms, qs, sc in con.execute(
            "SELECT item, bkey, day, minp, mkt_sum, qty_sum, scans FROM vday WHERE house=? AND day>? "
            "ORDER BY item, bkey, day", (main, last - VD_DAYS)):
        item, day, minp, sc = whole(item, None), whole(day, None), whole(minp), max(whole(sc), 1)
        if item is None or day is None or not token(bkey):
            continue
        vs.setdefault(f"{item}:{bkey}", []).append(
            f"{day}:{minp}:{max(round(whole(ms) / sc), minp)}:{round(whole(qs) / sc)}")
    x += [f'[{lua_str(k)}]="{",".join(v)}",' for k, v in sorted(vs.items())]
    x.append("},")
    # Recipes of every profession.
    rj = json.loads(meta_get(con, "recipes_json", '{"recipes":[],"professions":{}}'))
    sec["recipes"] = len(x)
    profs = rj.get("professions") if isinstance(rj.get("professions"), dict) else {}
    x.append("professions={" + ",".join(f"[{lua_str(k)}]={lua_str(v)}" for k, v in profs.items()) + "},")
    x.append("recipes={")
    for r in rj.get("recipes") if isinstance(rj.get("recipes"), list) else []:
        if not isinstance(r, dict):
            continue
        pairs = [p for p in (r.get("reagents") or []) if isinstance(p, (list, tuple)) and len(p) == 2]
        reag = ",".join(f"[{whole(a)}]={num(b)}" for a, b in pairs if whole(a, None) is not None and num(b))
        taught = ",".join(str(whole(t)) for t in (r.get("taught_by") or []) if whole(t, None) is not None)
        fields = [f"name={lua_str(r.get('name') or '')}", f"prof={lua_str(r.get('profession') or '')}",
                  f"reagents={{{reag}}}", f"taught={{{taught}}}"]
        for k, lk in (("recipe", "recipe"), ("spell", "spell"), ("product", "product"), ("qty", "qty"),
                      ("skill", "skill"), ("yellow", "yellow"), ("grey", "grey")):
            if num(r.get(k)):
                fields.append(f"{lk}={num(r[k])}")
        x.append("{" + ",".join(fields) + "},")
    x.append("},")
    sec["end"] = len(x)
    # Drop skipped sections (each is a contiguous run of lines), last first so indexes hold.
    order = sorted((i, k) for k, i in sec.items())
    for (i, k), (j, _) in reversed(list(zip(order, order[1:]))):
        if k in EXTRA_SKIP:
            del x[i:j]
    x.append("}\n")
    size_extra = stage("DataExtra.lua", "\n".join(x))
    con.close()
    commit("Data.lua", "DataExtra.lua")

    status = {"house": main, "label": label, "items": len(series), "days": n,
              "from": str(DAY0 + datetime.timedelta(days=base)), "to": str(DAY0 + datetime.timedelta(days=last)),
              "rendered": ts, "scanned": scanned, "next": nxt, "every": EVERY,
              "files": {"Data.lua": size_main, "DataExtra.lua": size_extra},
              "houses": houses, "variants": len(vs), "hourly_items": len(hs),
              "recipes": len(rj["recipes"]), "extra_skip": sorted(EXTRA_SKIP),
              "credit": "Data by Umbral Market", "home": "https://umbralmarket.com/forever"}
    os.makedirs(STATUS_DIR, exist_ok=True)
    tmp = os.path.join(STATUS_DIR, ".status.json.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(status, f, indent=1)
    replace(tmp, os.path.join(STATUS_DIR, "status.json"))
    log(f"render: Data.lua {size_main / 1e6:.1f} MB ({len(series)} items, {n} days), "
        f"DataExtra.lua {size_extra / 1e6:.1f} MB")
    return status


def main(cmd):
    if cmd == "poll":
        poll()
    elif cmd == "fetch":
        fetch(force_all=True)
    elif cmd == "run":
        run()
    elif cmd == "render":
        render()
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    try:
        main(sys.argv[1] if len(sys.argv) > 1 else "run")
    except FeedError as e:
        raise SystemExit(str(e))
