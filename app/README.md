# PriceHistory Feed (Windows tray app)

Keeps the addon's `Data.lua` and `DataExtra.lua` current from this PC, without the homeserver. It runs the same engine as the homeserver (`feed/pricefeed.py`): it checks Umbral Market every 5 minutes (every minute while a scan is due, see `feed/README.md`), and when a new hourly scan is out, it fetches the scan into a local SQLite database and writes both Lua files straight into the addon folder. `/reload` in game to load them.

```
Umbral Market API ◄─(check 1-5 min)────── PriceHistoryFeed.exe (tray)
                                            → prices.db (next to the exe)
                                            → AddOns\PriceHistory\Data.lua + DataExtra.lua
```

## Using it

- Run `PriceHistoryFeed.exe`. An icon appears in the tray. Its dot is green when everything's fine, blue while checking, and red after a failed check. Hover over it for the newest scan time.
- Click the icon to open **Status**: newest scan, when the files were written, when the next scan is due, item counts, and the last error.
- In the right-click menu:
  - **Check for new prices now**
  - **Download everything again** (about 5 MB from Umbral)
  - **Settings**
  - **Open log**, **Open addon folder**, **Open data folder**
  - **Start with Windows**: a per-user Run entry in the registry
  - **Data by Umbral Market**
  - **Quit**
- **Settings**:
  - addon folder
  - region, ruleset and main auction house
  - days of history
  - `DataExtra.lua` sections to leave out (same as `PF_EXTRA_SKIP`)
  - notifications on failure (on by default) and on new prices (off)

  Changing the folder, house, ruleset, days or sections downloads everything again.
- If the old homeserver sync task (`PriceHistory feed sync`) is still enabled, the app logs a warning and the menu offers to turn it off. Otherwise that task keeps overwriting the files every 2 minutes.

Run only one feed at a time: the app or the homeserver plus its sync task. Two feeds double the requests to Umbral, which asks for one per house per hour.

## Files

Everything sits next to the exe (or in `--data-dir`):

| File | What it is |
| --- | --- |
| `settings.json` | The settings above |
| `prices.db` | SQLite: daily prices, hourly scans (14 days), variant days, item info, recipes. Same schema as the homeserver's |
| `status.json` | Summary of the last render; the Status window reads it at startup |
| `feed.log` | One line per fetch and render, plus errors. Rotates at 1 MB |
| `backup-<time>\` | The `Data.lua` and `DataExtra.lua` that were in the addon folder before the app first wrote there |

Both Lua files are written to temporary files first, then swapped in back to back, so the addon never loads a mismatched pair.

## Starting fresh vs. the homeserver's database

A new `prices.db` gets everything Umbral serves: about 33 days of daily history today (Umbral keeps up to 90). Compared with a database that has been running for a while, it is missing these until they build up:

- **Items that aren't listed right now.** Umbral's `/history` only covers items in the current scan. Each one comes back, with its full history, the next time it's listed.
- **Hourly series** (48 h) and **variant daily values** (30 days). These come only from the app's own hourly scans, so they fill up while the PC is on. Hours when the PC is off stay empty.

To carry history over instead, quit the app and put a copy of the homeserver's `/var/lib/pricefeed/prices.db` next to the exe as `prices.db`.

## Command line

```
PriceHistoryFeed.exe --once            one check (poll), no tray; exit code 0 = ok
PriceHistoryFeed.exe --once --full     fetch everything and render
  --data-dir DIR                       settings, database and log (default: the exe's folder)
  --addon-dir DIR                      write the Lua files here for this run only
```

With `--once`, the log goes to `feed.log` (the exe has no console). From source (`python app\feedapp.py --once`), the log also prints.

## Building

```powershell
powershell -ExecutionPolicy Bypass -File app\build.ps1
```

This needs Python 3.10+ on PATH. The script creates `app\.venv` and installs `pystray`, `pillow` and `pyinstaller` there. It then builds `app\dist\PriceHistoryFeed.exe`, one file with no Python needed to run it. Rebuild after any change to `feedapp.py` or `feed/pricefeed.py`, then quit the running copy and replace the exe.

PyInstaller one-file exes are sometimes flagged by antivirus heuristics. If that happens, allow the exe or build a folder version (replace `--onefile` with `--onedir` in `build.ps1`).
