# PriceHistory Feed (Windows app)

Keeps the Price History addon's `Data.lua` and `DataExtra.lua` current from your PC, and installs, updates and uninstalls the addon itself. Its engine is `feed/pricefeed.py`. It checks Umbral Market every 5 minutes, and every minute while a scan is due (see `feed/README.md`). When a new hourly scan is out, it fetches the scan into a local SQLite database and writes both Lua files straight into the addon folder. `/reload` in game to load them.

```
Umbral Market API ◄─(check 1-5 min)────── PriceHistoryFeed.exe (tray)
GitHub releases   ◄─(check every 6 h)───┘   → %LOCALAPPDATA%\PriceHistoryFeed\prices.db
                                            → <WoW>\_forever_\Interface\AddOns\PriceHistory\  (addon, Data.lua, DataExtra.lua)
```

## Installing

Run `PriceHistoryFeed-Setup-<version>.exe`.
- It installs for the current Windows user, in `%LOCALAPPDATA%\Programs\PriceHistory Feed`, without an admin prompt. Its first page offers an install for all users instead, in Program Files.
- It adds a Start menu entry, an optional desktop shortcut, and an uninstaller in **Settings > Apps**.
- The **Start PriceHistory Feed when I sign in to Windows** box (on by default) adds a per-user Run entry. A tray app needs a signed-in desktop to show its icon, so it starts at sign-in rather than at boot, in the tray without a window.

Windows SmartScreen may warn about an unknown publisher, because the installer isn't code-signed. Choose **More info > Run anyway**.

### The setup wizard

On first start (and from **About > Run setup again**) a wizard walks through:
1. **Welcome**: what the app does.
2. **Game**: the WoW: Forever installs found on this PC (Blizzard's registry entries and the usual folders on every fixed drive), each marked with whether the addon is already there, or **Browse**. The World of Warcraft folder, `_forever_` or its AddOns folder are all fine.
3. **Auction house**: region, ruleset and main house.
4. **Addon**: install the newest version from GitHub, the copy bundled with the app (works offline), or keep the installed one. The newest is recommended. If GitHub can't be reached, the bundled copy is installed instead.
5. **Options**: start with Windows, check GitHub for updates, install addon updates automatically, notify on failures, and turn off the old homeserver sync task if it's still scheduled.
6. **Finish**: does all of that with a checklist, then downloads the prices (about 5 MB). Restart WoW fully after a first addon install; `/reload` after that.

Closing the wizard early leaves the app in the tray; it can't write prices until setup is done.

## Using it

The tray icon's dot shows the state: green fine, blue checking, yellow not set up, red failing (or prices more than 3 hours old). Hover for the newest scan. Click it, or start the app again from the Start menu, to open the window. Closing the window keeps the app running in the tray; **Quit** is in the tray menu.

The window has five pages:
- **Home**: whether prices are current, with **Check now**, and **Update now**, which asks GitHub right away and installs a newer addon and app in one go; newest scan, next scan, items and file sizes; the addon (with **Install** or **Update** when there's one) and the auction house. Banners appear for an app update, a failed update check, or the homeserver sync task still overwriting the files.
- **Addon**: the installed version, where it came from, its folder, and whether the game is running.
  - **Updates from GitHub**: the newest version on GitHub, **Update now** (check and install a newer addon in one click), **Check now**, **What's new**, and switches to check every few hours and to install addon updates automatically.
  - **Other versions**: install the bundled copy, or **Restore a backup** (the app saves the addon before every install, update and uninstall; the last 8 are kept).
  - **Uninstall the addon**: removes `AddOns\PriceHistory`, prices included, optionally with its saved settings (`WTF\Account\*\SavedVariables\PriceHistory.lua`). Both go to a backup first. The app stops writing prices until the addon is back.
- **Settings**: everything below, saved together with **Save** (or **Undo changes**). The bar at the bottom says when saving downloads everything again.
  - auction house: region, ruleset and main house
  - WoW: Forever's folder (found installs, or **Browse**)
  - start with Windows, notifications (failures, every new scan, updates), appearance (same as Windows, light or dark)
  - updates: automatic checks and installs, releases or the newest commit on `main`, the GitHub repository, and an access token
  - price data: days of history, the `DataExtra.lua` sections to include (the same as `PF_EXTRA_SKIP`), and single houses to leave out (`hd:110`)

  Changing the folder, house, ruleset, days or sections downloads everything again.
- **Activity**: the log, live, with **Copy**, **Open log file** and **Open data folder**.
- **About**: the app version and app updates (**Update now** checks GitHub and installs a newer app in one click; **Install update** appears once a check has found one. Either downloads the new Setup from the release and runs it silently; the app closes, updates and starts again in the tray. A Setup without GitHub's SHA-256 checksum isn't run), plus tools: run setup again, download all prices again, import from an older copy, turn off the homeserver sync; the data, addon and program folders; **Uninstall PriceHistory Feed**.

The tray menu keeps the quick actions: open the window, the status, **Check for new prices now**, **Update the addon and app now**, install an addon or app update when there's one, turn off the homeserver sync, **Settings**, **Data by Umbral Market** and **Quit**.

The app is the only feed; the old homeserver feed is retired. If the old sync task is still scheduled, turn it off: two feeds double the requests to Umbral.

## Addon updates from GitHub

The app looks at the repository in **Settings > Updates** (`karred12-web/PriceHistory` by default) every 6 hours, and when asked:
- **Releases** (the default): the latest release. Its `PriceHistory-<version>.zip` asset is the addon; without one, the app takes the addon files from the source of the release's tag. A `PriceHistoryFeed-Setup-<version>.exe` asset newer than the running app is offered as an app update.
- **Newest commit on main**: the addon at the head of `main`, for testing before a release. App updates still come from releases.

An addon is "newer" when its `.toc` `## Version` is higher; the app compares GitHub's, the bundled copy's and the installed one. From a download it copies only the `.toc`, `Bindings.xml` and the files the `.toc` lists, never `Data.lua` or `DataExtra.lua`, and checks the release asset against GitHub's SHA-256. Files an update no longer lists are removed (they're in the backup).

While the repository is private, GitHub only answers with an access token: a fine-grained token with read-only **Contents** access to the repository, set in **Settings > Updates**. It's stored in `settings.json` encrypted with Windows DPAPI, so it only works for the Windows account that saved it. Without a token (or with a public repository) updates use GitHub's anonymous limit of 60 requests an hour, plenty for a check every 6 hours.

To publish an update: raise `## Version` in `PriceHistory.toc` (and `APP_VERSION` in `core.py` for an app update), build, and attach `PriceHistory-<version>.zip` (the addon folder) and the Setup to a new GitHub release.

## Uninstalling

**About > Uninstall PriceHistory Feed** or **Settings > Apps** runs the uninstaller. It closes the app, then asks what else should go: the addon (prices included), the addon's saved settings, and the app's own settings, database and backups. Anything unticked stays, and a later install picks it up again. It always removes the Start with Windows entry. A silent uninstall (`/SILENT`) keeps everything.

## Files

The program folder only holds the program. Data lives per Windows user in `%LOCALAPPDATA%\PriceHistoryFeed` (or `--data-dir`):

| File | What it is |
| --- | --- |
| `settings.json` | The settings above, the last update check, and the encrypted GitHub token |
| `prices.db` | SQLite: daily prices, hourly scans (14 days), variant days, item info, recipes. Same schema as the homeserver's |
| `status.json` | Summary of the last render; the window reads it at startup |
| `feed.log` | One line per fetch, render, update check and install, plus errors. Rotates at 1 MB |
| `backup-<time>\` | The `Data.lua` and `DataExtra.lua` that were in the addon folder before the app first wrote there |
| `addon-backup-<time>-<version>-<why>\` | The addon files an install, update or uninstall replaced (and, after an uninstall that removed them, the saved settings). The newest 8 are kept |
| `addon-backup-<time>-saved-settings\` | The addon's saved settings, when the uninstaller removed them but kept the addon |
| `updates\` | The last downloaded app Setup |

Both Lua files are written to temporary files first, then swapped in back to back, so the addon never loads a mismatched pair.

**Portable use:** put an empty `portable.txt` next to `PriceHistoryFeed.exe` (the folder build in `dist\PriceHistoryFeed\`), and the data stays in that folder instead. Version 1.0 kept its data next to the exe too, so a folder with a `settings.json` counts as portable. A portable copy has no uninstaller and no app updates.

**Coming from 1.0 or 1.1:** 1.1's settings carry over, and the wizard is skipped. If a 1.0 copy started with Windows, the installer's first start imports its settings and database. Otherwise use **About > Import from an older copy**, or quit the app and run:

```powershell
& "$env:LOCALAPPDATA\Programs\PriceHistory Feed\PriceHistoryFeed.exe" --import-from "C:\path\to\old\folder"
```

## Starting fresh vs. the homeserver's database

A new `prices.db` gets everything Umbral serves: about 33 days of daily history today (Umbral keeps up to 90). Compared with a database that has been running for a while, it is missing these until they build up:

- **Items that aren't listed right now.** Umbral's `/history` only covers items in the current scan. Each one comes back, with its full history, the next time it's listed.
- **Hourly series** (48 h) and **variant daily values** (30 days). These come only from the app's own hourly scans, so they fill up while the PC is on. Hours when the PC is off stay empty.

To carry history over instead, copy the homeserver's `/var/lib/pricefeed/prices.db` to a folder next to a `settings.json`, and import that folder.

## Command line

```
PriceHistoryFeed.exe                    open the app (the setup wizard on first start)
PriceHistoryFeed.exe --background       start in the tray without a window (what Start with Windows runs)
PriceHistoryFeed.exe --once             one check (poll), no tray; exit code 0 = ok
PriceHistoryFeed.exe --once --full      fetch everything and render
PriceHistoryFeed.exe --check-updates    ask GitHub for a newer addon and app, print the result
PriceHistoryFeed.exe --update-addon     install the newest addon (GitHub, or the bundled copy)
PriceHistoryFeed.exe --quit             ask the running app to quit, and wait for it
PriceHistoryFeed.exe --autostart on|off start with Windows (at sign-in), or not
PriceHistoryFeed.exe --import-from DIR  copy settings.json, prices.db and status.json from an older copy
PriceHistoryFeed.exe --version
  --data-dir DIR                        settings, database and log (default: see Files)
  --addon-dir DIR                       write the Lua files here for this run only
```

The uninstaller runs `--uninstall-prompt` itself. With `--once`, the log goes to `feed.log` (the exe has no console). From source (`python app\feedapp.py --once`), the log also prints, and the data goes to `app\data\`. Set `PHFEED_DRY_RUN=1` to have Start with Windows and the homeserver task changes logged instead of made (for testing next to an installed copy).

## Code

| File | What it is |
| --- | --- |
| `feedapp.py` | Entry point: command line |
| `core.py` | Settings, finding WoW: Forever, the feed worker around `pricefeed.py`, Windows integration (single instance, autostart, uninstaller entry, game running), `APP_VERSION` |
| `addon.py` | The addon on disk (status, install, backups, restore, uninstall), GitHub (releases, commits, downloads), the DPAPI token, app updates |
| `gui.py` | Tkinter with the Sun Valley theme: tray, main window, setup wizard, dialogs, uninstall prompt |

## Building

```powershell
powershell -ExecutionPolicy Bypass -File app\build.ps1
```

This needs Python 3.10+ on PATH and Inno Setup 6 (`winget install JRSoftware.InnoSetup`). The script:
1. Creates `app\.venv` and installs `pystray`, `pillow`, `sv-ttk` and `pyinstaller` there, at the versions pinned in `requirements.txt` (dependencies included, so every build bundles the same code; change them there on purpose).
2. Builds the folder version in `app\dist\PriceHistoryFeed\`. That version needs no Python, and carries the addon files from the repository root in `_internal\addon\`.
3. Packs it with `app\installer.iss` into `app\dist\PriceHistoryFeed-Setup-<version>.exe`.

The app version is `APP_VERSION` in `core.py`; the bundled addon version is `## Version` in `PriceHistory.toc`. Raise `APP_VERSION` for every release, and raise the toc version whenever the addon changes, or installed copies won't be offered the update. Rebuild after any change to the app, `feed/pricefeed.py` or the addon files.

Before publishing it, check Umbral's terms: the site asks for written permission before automated bulk access. Every installed copy makes about 600 small checks a day.
