"""Run tools/test.lua on this PC under Lua 5.1 (lupa's bundled runtime, the game's Lua version).

Usage: python tools/test.py [Data.lua DataExtra.lua]
Without arguments it tests the feed files in the installed addon folder.
Needs: python -m pip install --user lupa
"""
import os
import sys

from lupa import lua51

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ADDON = r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\PriceHistory"

args = sys.argv[1:] or [os.path.join(ADDON, "Data.lua"), os.path.join(ADDON, "DataExtra.lua")]
for p in args:
    if not os.path.isfile(p):
        sys.exit(f"missing {p}")

# Day numbers count from local midnight, so this uses the PC's own time zone (Copenhagen time, like the
# game's). Don't set TZ: the Windows C runtime misreads names like Europe/Copenhagen and falls back to UTC.
lua = lua51.LuaRuntime()
script = os.path.join(ROOT, "tools", "test.lua").replace("\\", "/")
lua.execute("arg = { [0] = select(1, ...), select(2, ...) }", script, ROOT.replace("\\", "/"),
            *[p.replace("\\", "/") for p in args])
# test.lua prints OK, or calls os.exit(1) when the addon reported errors; a Lua error raises here.
lua.execute("dofile((...))", script)
