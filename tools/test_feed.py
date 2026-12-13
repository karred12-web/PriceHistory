"""Test feed/pricefeed.py's rendering against hostile or broken Umbral answers.

Data.lua and DataExtra.lua are Lua code the game runs, built from Umbral's JSON. This feeds
pricefeed made-up answers (no network) with strings where numbers belong, quotes and control
characters in names, a crafted bonus key and icon, then loads both files under Lua 5.1 (lupa's
bundled runtime, the game's version) and checks that they load, that nothing from the answers ran,
and that the real values still came through.

Usage: python tools/test_feed.py      (needs: python -m pip install lupa)
"""
import json
import os
import sys
import tempfile
import time

from lupa import lua51

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "feed"))
import pricefeed as pf  # noqa: E402

FAILS = 0


def check(ok, what):
    global FAILS
    print(f"  {'pass' if ok else 'FAIL'}: {what}")
    FAILS += 0 if ok else 1


NOW = int(time.time())
HOUR = NOW - NOW % 3600
DAYS = [HOUR - 86400 * k for k in (2, 1, 0)]
RUN = "(function() PWNED = (PWNED or '') .. '%s ' end)()"    # code that marks where it ran
HOUSES = {"alliance": 110, "horde": 113, "neutral": 116}
ITEM_FIELDS = ["id", "bkey", "minp", "mkt", "med", "qty", "n", "chg24", "sfx", "name", "q", "ilvl", "req",
               "cls", "sub", "inv", "icon", "sold_per_day", "sale_rate", "avg_sale"]


def item_row(**kw):
    row = dict(id=13463, bkey=None, minp=5000, mkt=5200, med=5300, qty=40, n=6, chg24=1.5, sfx=None,
               name="Dreamfoil", q=1, ilvl=57, req=0, cls=7, sub=9, inv=0, icon="inv_misc_herb_dreamfoil",
               sold_per_day=120.5, sale_rate=0.4, avg_sale=5100)
    row.update(kw)
    return [row[f] for f in ITEM_FIELDS]


ROWS = [
    item_row(),
    # A name with a quote, a carriage return and a newline; an icon that tries to end its string.
    item_row(id=13464, name='Sungrass "Fresh"\r\nPWNED=1', icon=f'x",{RUN % "icon"},--'),
    # A variant whose bonus key tries to end the key and add one of its own.
    item_row(id=13465, bkey=f'1"]=1,[{RUN % "bkey"} or 1]=1,--', sfx="of the Eagle\r", minp=900),
    # Numbers that arrive as strings or booleans.
    item_row(id=13466, minp=f"1,{RUN % 'minp'}", mkt="12", qty=True, sold_per_day=f"1\",{RUN % 'tsm'},--"),
]
RECIPES = {
    "professions": {"alchemy": 'Alchemy\r"', "x": "y"},
    "recipes": [
        {"name": "Hostile", "profession": "alchemy", "spell": f"1, p = {RUN % 'spell'}",
         "reagents": [[f"1]=1,[{RUN % 'reagent'} or 2", 1], [7078, f"8,x={RUN % 'count'}"]],
         "taught_by": [f"1}},{RUN % 'taught'},{{"], "qty": True, "skill": [1, 2]},
        {"name": "Alchemist's Stone", "profession": "alchemy", "reagents": [[7078, 8], [7076, 8]],
         "taught_by": [13517], "recipe": 9976, "spell": 17632, "product": 13503, "qty": 1, "skill": 275,
         "yellow": 315, "grey": 330},
    ],
}


def answers(path):
    """What the fake Umbral sends for each request."""
    if path.startswith("/houses"):
        return {"sets": [{"set": "A", "label": "PvP\r", "updated": HOUR, "scanned": {"horde": HOUR},
                          "houses": HOUSES}]}
    if path.startswith("/history"):
        return {"fields": ["minp", "mkt", "med", "qty"], "days": DAYS, "ts": HOUR, "items": {
            "13463": [[5000, 5200, 5300, 40], [5100, 5300, 5400, 38], [5000, 5250, 5300, 41]],
            "13466": [[f"1\",{RUN % 'history'},--", "x", None, 3], None, [700, 800.5, 750, 2]]}}
    if path.startswith("/items"):
        return {"fields": ITEM_FIELDS, "rows": ROWS, "ts": HOUR, "scanned": HOUR, "tsm_ts": HOUR}
    if path == "/recipes":
        return RECIPES
    raise AssertionError(f"unexpected request {path}")


def load(lua, path):
    try:
        with open(path, encoding="utf-8") as f:
            lua.execute(f.read())
        return True
    except Exception as e:  # a Lua syntax or runtime error
        print(f"    {os.path.basename(path)}: {str(e)[:200]}")
        return False


def main():
    with tempfile.TemporaryDirectory(prefix="phfeed-", ignore_cleanup_errors=True) as out:
        pf.configure(REGION="eu", SET="A", FACTION="horde", DB_PATH=os.path.join(out, "prices.db"),
                     OUT_DIR=out, STATUS_DIR=out, EXTRA_SKIP=set())
        pf.log = lambda msg: None
        pf.get_json = answers

        print("== Hostile Umbral answers")
        pf.fetch(force_all=True)
        status = pf.render()
        check(status["items"] >= 1, "render() finishes")

        lua = lua51.LuaRuntime()
        check(load(lua, os.path.join(out, "Data.lua")), "Data.lua loads under Lua 5.1")
        check(load(lua, os.path.join(out, "DataExtra.lua")), "DataExtra.lua loads under Lua 5.1")
        g = lua.globals()
        check(g.PWNED is None, f"nothing from Umbral's answers ran (ran: {g.PWNED})")
        D, X = g.PriceHistory_Data, g.PriceHistory_Extra
        if D is None or X is None:
            check(False, "both files define their table")
            return

        # The real values still come through.
        day = (DAYS[-1] - pf.EPOCH_2020) // 86400
        check(D.d[13463] is not None and D.d[13463].startswith("5000,5100,5000;"), "Dreamfoil's daily prices kept")
        check(D.names[13463] == "Dreamfoil" and D.base + D.n - 1 == day, "names and day range kept")
        check(X.names[13464] == 'Sungrass "Fresh"  PWNED=1' or D.names[13464] == 'Sungrass "Fresh"  PWNED=1',
              "a name with quotes and line breaks stays one string")
        check(X.snap[113][13463] == "5000,5200,5300,40,6,1.5", "latest scan of Dreamfoil kept")
        check(X.info[13464].endswith(","), "an icon name that isn't one is left out")
        check(X.info[13463].endswith(",inv_misc_herb_dreamfoil"), "a real icon name is kept")
        bad_keys = [k for k in X.snap[113].keys() if isinstance(k, str) and k.startswith("13465")]
        check(not bad_keys, "a variant with a crafted bonus key is left out")
        snap = X.snap[113][13466]
        print("    13466 (minp code, mkt \"12\", qty true):", snap)
        check(snap == ",12,5300,1,6,1.5", "a number sent as code is left empty (SQLite keeps \"12\" as 12 and true as 1)")
        check(X.tsm[13463] == "120.5,0.4,5100" and X.tsm[13466] == ",0.4,5100", "TSM values: numbers only")
        check(X.ruleset == "PvP " and X.professions.alchemy == 'Alchemy "', "labels lose control characters")

        recipes = list(X.recipes.values())
        hostile = next((r for r in recipes if r.name == "Hostile"), None)
        stone = next((r for r in recipes if r.name == "Alchemist's Stone"), None)
        check(hostile is not None and hostile.spell is None and hostile.qty is None and hostile.skill is None,
              "recipe fields that aren't numbers are left out")
        check(hostile is not None and list(hostile.reagents.items()) == [] and list(hostile.taught.values()) == [],
              "reagents and trainers that aren't numbers are left out")
        check(stone is not None and stone.spell == 17632 and stone.reagents[7078] == 8 and stone.taught[1] == 13517
              and stone.skill == 275, "a real recipe is unchanged")

        print("== A house id that isn't a number")

        def bad_houses(path):
            a = answers(path)
            if path.startswith("/houses"):
                a["sets"][0]["houses"] = dict(HOUSES, horde=f"113]={RUN % 'house'}")
            return a
        pf.get_json = bad_houses
        try:
            pf.house_set()
            check(False, "house_set() refuses it")
        except pf.FeedError:
            check(True, "house_set() refuses it")

    if FAILS:
        print(f"{FAILS} check(s) failed")
        sys.exit(1)
    print("OK")


if __name__ == "__main__":
    main()
