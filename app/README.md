# PriceHistory Feed (Windows tray app)

Keeps the Price History addon's `Data.lua` and `DataExtra.lua` current from your PC, and installs the addon itself. It runs the same engine as the homeserver (`feed/pricefeed.py`). It checks Umbral Market every 5 minutes, and every minute while a scan is due (see `feed/README.md`). When a new hourly scan is out, it fetches the scan into a local SQLite database and writes both Lua files straight into the addon folder. `/reload` in game to load them.

```
Umbral Market API ◄─(check 1-5 min)────── PriceHistoryFeed.exe (tray)
                                            → %LOCALAPPDATA%\PriceHistoryFeed\prices.db
                                            → <WoW>\_forever_\Interface\AddOns\PriceHistory\Data.lua + DataExtra.lua
```

## Installing

Run `PriceHistoryFeed-Setup-<version>.exe`.
- It installs for the current Windows user, in `%LOCALAPPDATA%\Programs\PriceHistory Feed`, without an admin prompt. Its first page offers an install for all users instead, in Program Files.
- It adds a Start menu entry, an optional desktop shortcut, and an uninstaller in **Settings > Apps**.
- The **Start PriceHistory Feed when I sign in to Windows** box (on by default) adds a per-user Run entry. A tray app needs a signed-in desktop to show its icon, so it starts at sign-in rather than at boot.

Windows SmartScreen may warn about an unknown publisher, because the installer isn't code-signed. Choose **More info > Run anyway**.

On first start, the app:
1. Finds WoW: Forever from Blizzard's registry entries and the usual install folders on every fixed drive, and fills in its `Interface\AddOns\PriceHistory` folder.
2. Opens **Settings** to pick the region, ruleset and main auction house.
3. Offers to install the Price History addon that ships with it, if the addon isn't in that folder yet. A later version that carries a newer addon offers to update it. It never replaces a newer addon with an older one, and it never touches `Data.lua` or `DataExtra.lua`.
4. Downloads everything (about 5 MB) and writes both data files. Restart WoW fully after a first addon install; `/reload` after that.

Installing a newer Setup over an installed copy upgrades it in place. The installer asks the running app to quit, then starts the new one. Uninstalling also closes the app and removes its Run entry, then asks whether to delete the settings and price database too.

## Using it

- An icon sits in the tray. Its dot shows the state:
  - green: everything's fine
  - blue: checking
  - yellow: not set up yet
  - red: the last check failed

  Hover over it for the newest scan time. Starting the app again from the Start menu while it runs opens its Status window.
- Click the icon to open **Status**: newest scan, when the files were written, when the next scan is due, item counts, the addon version, and the last error.
- In the right-click menu:
  - **Install the Price History addon** / **Update the addon to x.y** (shown only when it applies)
  - **Check for new prices now**
  - **Download everything again** (about 5 MB from Umbral)
  - **Settings**
  - **Open log**, **Open addon folder**, **Open data folder**
  - **Start with Windows**
  - **Data by Umbral Market**
  - **Quit**
- **Settings**:
  - region, ruleset and main auction house
  - addon folder: a list of the WoW: Forever installs found, or **Browse**. The AddOns folder, `_forever_` or the World of Warcraft folder are all fine; the app works out the PriceHistory folder from them.
  - days of history
  - `DataExtra.lua` sections to leave out (same as `PF_EXTRA_SKIP`)
  - notifications on failure (on by default) and on new prices (off)

  Changing the folder, house, ruleset, days or sections downloads everything again.
- If the old homeserver sync task (`PriceHistory feed sync`) is still enabled, the app logs a warning and the menu offers to turn it off. Otherwise that task keeps overwriting the files every 2 minutes.

Run only one feed at a time: the app or the homeserver plus its sync task. Two feeds double the requests to Umbral.

## Files

The program folder only holds the program. Data lives per Windows user in `%LOCALAPPDATA%\PriceHistoryFeed` (or `--data-dir`):

| File | What it is |
| --- | --- |
| `settings.json` | The settings above |
| `prices.db` | SQLite: daily prices, hourly scans (14 days), variant days, item info, recipes. Same schema as the homeserver's |
| `status.json` | Summary of the last render; the Status window reads it at startup |
| `feed.log` | One line per fetch and render, plus errors. Rotates at 1 MB |
| `backup-<time>\` | The `Data.lua` and `DataExtra.lua` that were in the addon folder before the app first wrote there |
| `addon-backup-<time>\` | The addon files an install or update replaced |

Both Lua files are written to temporary files first, then swapped in back to back, so the addon never loads a mismatched pair.

**Portable use:** put an empty `portable.txt` next to `PriceHistoryFeed.exe` (the folder build in `dist\PriceHistoryFeed\`), and the data stays in that folder instead. Version 1.0 kept its data next to the exe too, so a folder with a `settings.json` counts as portable.

**Coming from 1.0:** if the old copy started with Windows, the installer's first start imports its settings and database. Otherwise quit the old copy and import by hand:

```powershell
& "$env:LOCALAPPDATA\Programs\PriceHistory Feed\PriceHistoryFeed.exe" --import-from "C:\path\to\old\folder"
```

## Starting fresh vs. the homeserver's database

A new `prices.db` gets everything Umbral serves: about 33 days of daily history today (Umbral keeps up to 90). Compared with a database that has been running for a while, it is missing these until they build up:

- **Items that aren't listed right now.** Umbral's `/history` only covers items in the current scan. Each one comes back, with its full history, the next time it's listed.
- **Hourly series** (48 h) and **variant daily values** (30 days). These come only from the app's own hourly scans, so they fill up while the PC is on. Hours when the PC is off stay empty.

To carry history over instead, quit the app, copy the homeserver's `/var/lib/pricefeed/prices.db` to a folder next to a `settings.json`, and run `--import-from` on that folder.

## Command line

```
PriceHistoryFeed.exe                    the tray app
PriceHistoryFeed.exe --once             one check (poll), no tray; exit code 0 = ok
PriceHistoryFeed.exe --once --full      fetch everything and render
PriceHistoryFeed.exe --quit             ask the running tray app to quit, and wait for it
PriceHistoryFeed.exe --autostart on|off start with Windows (at sign-in), or not
PriceHistoryFeed.exe --import-from DIR  copy settings.json, prices.db and status.json from an older copy
PriceHistoryFeed.exe --version
  --data-dir DIR                        settings, database and log (default: see Files)
  --addon-dir DIR                       write the Lua files here for this run only
```

With `--once`, the log goes to `feed.log` (the exe has no console). From source (`python app\feedapp.py --once`), the log also prints, and the data goes to `app\data\`.

## Building

```powershell
powershell -ExecutionPolicy Bypass -File app\build.ps1
```

This needs Python 3.10+ on PATH and Inno Setup 6 (`winget install JRSoftware.InnoSetup`). The script:
1. Creates `app\.venv` and installs `pystray`, `pillow` and `pyinstaller` there.
2. Builds the folder version in `app\dist\PriceHistoryFeed\`. That version needs no Python, and carries the addon files from the repository root in `_internal\addon\`.
3. Packs it with `app\installer.iss` into `app\dist\PriceHistoryFeed-Setup-<version>.exe`.

The app version is `APP_VERSION` in `feedapp.py`; the bundled addon version is `## Version` in `PriceHistory.toc`. Raise `APP_VERSION` for every release, and raise the toc version whenever the addon changes, or installed copies won't be offered the update. Rebuild after any change to `feedapp.py`, `feed/pricefeed.py` or the addon files.

Before publishing it, check Umbral's terms: the site asks for written permission before automated bulk access. Every installed copy makes about 600 small checks a day.
