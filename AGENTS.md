# Working on Price History

A WoW: Forever addon (Lua 5.1, interface 16001) plus its price feed, which runs either on the homeserver or as a Windows tray app on the PC. `README.md` covers what it does for players; this file covers how to change it safely.

## Making a change

1. **Locate.** Find the owning file in *Architecture* below, and read the code you'll touch. Done when you can name every function your change affects.
2. **Edit.** Follow the *Invariants*. Keep load order and the `ns` sharing intact. Done when the change is complete in every file it touches, including tooltip, insight and list text that describes the behaviour.
3. **Test headlessly.** Extend `tools/test.lua` so it exercises the new behaviour, then run it on the pricefeed container (see *Headless test*). Done when it prints `OK`, the output for your feature shows real values from the live feed, and nothing else in the output changed unexpectedly.
4. **Install.** Back up the installed copies of the files you changed, then copy the addon files into the game folder (see *Install*). Done when `cmp` shows each installed file is identical to the project copy.
5. **Report.** Tell the user what changed, what the test showed, and what still needs checking in the real client (layout, docking, anything the mock fakes). Commit and push only when the user asks.

## Architecture

Load order (`PriceHistory.toc`): `Data.lua` → `DataExtra.lua` → `Utility.lua` → `PriceHistory.lua` → `Extra.lua` → `Market.lua`. The files share one addon table, `ns` (`local ADDON, ns = ...`). Later files read earlier exports at runtime, never at load time.

| File | Owns | Exports |
| --- | --- | --- |
| `PriceHistory.lua` | Data sources, `Series` (robust daily prices), outlier flags, Auctionator archive, window, graph, tooltips, auction house docking, slash commands, events | `ns.Series`, `Summary`, `Median`, `Money`, `Short`, `Pct`, `AucDB`, `KeyID`, `UseFeed`, `Stamp`, `Data`, `SeedNames`, `GetDB`, `DAY0`, `Today` |
| `Extra.lua` | Everything read from `DataExtra.lua`: houses, snap, TSM, info, variants, hourly, recipes, professions | `ns.Extra` |
| `Market.lua` | Category, liquidity, demand outlook, flips, cross-house flips, crafting, snapshot, insight lines | `ns.Market` |
| `Utility.lua` | Generated: pre-BiS lists by lowercase name, consumable tags | `ns.PrebisByName`, `PrebisIDs`, `TagsByName`, `TagIDs` |

Item keys are strings: `"12345"` (item), `"gr:12345:7"` (Auctionator random-suffix key), `"12345:12718"` (Umbral variant `id:bkey`). `KeyID` gets the item ID from any of them.

`Utility.lua` is generated. Edit `tools/bis_raw.txt` or the tables in `tools/gen_utility.py`, then run `python tools/gen_utility.py Data.lua tools/bis_raw.txt Utility.lua`.

## Invariants

- **Day numbers** count from local midnight on 2020-01-01 (`DAY0`), as Auctionator does. Umbral days start at 00:00 UTC; allow one day either way when matching timestamps.
- **One source per day.** `Series` builds Auctionator days, then feed days replace them when the Umbral source is on. Merging two sources' values within one day is what let a 0.11g single listing pass as Dreamfoil's price.
- **Robust price.** `e.price` drives every median, trend, flip and stat; `e.low` is display only. Thin and odd flags (`THIN = 0.5`, `ODD_HIGH = 3`) keep one-off listings out. New calculations use `e.price` and skip `e.odd`.
- **The data source toggle covers all external data.** Everything from `ns.Extra` that's price data checks `E.Active()`; item names, icons and quality are metadata and work in both modes.
- **Umbral credit.** Every place that shows Umbral prices carries "Data by Umbral Market". The feed's `Data.lua` and `DataExtra.lua` stay out of git (Umbral's terms forbid republishing).
- **No server lookups in bulk passes.** Loops over thousands of items check `Cached(id)` (`C_Item.IsItemDataCachedByID`) before `GetItemInfo` or name and quality lookups. Uncached lookups queue server requests.
- **Bulk work is spread over frames** with `C_Timer.NewTicker` in chunks of 150 to 400 items, and calls `Series(key, true)` (no cache) to keep memory flat.
- **Auctionator is optional.** Every Auctionator call is guarded or wrapped in `pcall`, and an event listener never raises into Auctionator's loop.

## Headless test

There's no Lua on the PC. The pricefeed container has `lua5.1` and the live feed files:

```sh
tar -cf - PriceHistory.lua Market.lua Utility.lua Extra.lua -C tools test.lua | ssh homeserver "pct exec 103 -- sh -c 'rm -rf /tmp/phtest && mkdir -p /tmp/phtest && tar --no-same-owner -xf - -C /tmp/phtest && cd /tmp/phtest && TZ=Europe/Copenhagen lua5.1 test.lua /tmp/phtest /srv/pricefeed/Data.lua /srv/pricefeed/DataExtra.lua'"
```

When the PC tray app is the feed, `/srv/pricefeed` goes stale. Send the installed files along and test those instead:

```sh
A="/c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns/PriceHistory"
tar -cf - PriceHistory.lua Market.lua Utility.lua Extra.lua -C tools test.lua -C "$A" Data.lua DataExtra.lua | ssh homeserver "pct exec 103 -- sh -c 'rm -rf /tmp/phtest && mkdir -p /tmp/phtest && tar --no-same-owner -xf - -C /tmp/phtest && cd /tmp/phtest && TZ=Europe/Copenhagen lua5.1 test.lua /tmp/phtest /tmp/phtest/Data.lua /tmp/phtest/DataExtra.lua'"
```

`tools/test.lua` mocks the WoW API:
- Widget methods (capitalized names) are no-ops unless the mock defines them, so the addon's own lowercase fields read as `nil`.
- `C_Timer` runs synchronously.
- A mock Auctionator database holds Dreamfoil with a planted thin day and odd day.
- Frames get their `OnUpdate`, `OnEnter` and `OnClick` scripts called directly, to test hovers and buttons.

Add the mock function (in the style of the others) whenever the addon starts using a new WoW API.

## Install

The game copy lives in `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\PriceHistory\`:
- Copy the addon files there, after saving the installed versions to a backup folder.
- Leave `Data.lua` and `DataExtra.lua` in that folder alone; the feed owns them (the tray app, or the homeserver sync task).
- WoW reads data files only when the UI loads (`/reload`). A new `.toc` entry needs a full client restart.

## The feed

`feed/pricefeed.py` fetches Umbral Market and renders both Lua files. It runs in one of two places, never both at once:
- **PC tray app** (`app/`, see `app/README.md`): `PriceHistoryFeed.exe` imports `pricefeed.py` and writes straight into the addon folder. It also carries the addon files and installs or updates them. `app/build.ps1` builds `PriceHistoryFeed-Setup-<version>.exe` (PyInstaller folder build plus Inno Setup); rebuild after changing `feedapp.py`, `pricefeed.py` or the addon files. Raise `APP_VERSION` in `feedapp.py` for each build, and the toc `## Version` when the addon changes, so installed copies get offered the update. The installed app keeps its data in `%LOCALAPPDATA%\PriceHistoryFeed`.
- **Homeserver**: CT 103 (`ssh homeserver`, then `pct exec 103`) renders to `/srv/pricefeed`, and the PC's `PriceHistory feed sync` task copies the files every 2 minutes.

Before reading or changing the `Data.lua` or `DataExtra.lua` formats, read `feed/README.md`. `pricefeed.py` stays standard-library only and keeps working from environment variables on the server; the tray app sets the same settings with `pricefeed.configure()`.

- Format changes stay backward compatible with the installed addon. Deploy a feed change only after the addon that reads it is installed.
- Field names are stable. `next` and `every` live in `Data.lua`, and the header countdown reads them.
- Unused `DataExtra.lua` sections are dropped with `PF_EXTRA_SKIP` in `/etc/pricefeed.env`, or the tray app's "Leave out of DataExtra.lua" setting (both currently `hd:110`). Before using a section, check it isn't skipped there.
- When another Claude session is working on `feed/`, it owns those files: coordinate with it through messages and leave its edits to it.

## Auctionator internals used

- `Auctionator.Database.db[key]`: `h` (highest lowest price per day), `l` (lowest, only when below `h`) and `a` (quantity). Day keys are strings.
- `Auctionator.State.CurrentRealm` keys the archive.
- `Auctionator.SavedState.TimeOfLastGetAllScan` is the last full scan time.
- `Auctionator.EventBus:Register(listener, events)` calls `listener:ReceiveEvent(eventName, payload)`. `payload.itemLink` carries the item for `Selling.Events.BagItemClicked`, `Buying.Events.ShowForShopping` and `Buying.Events.AuctionFocussed`.
- Forever uses the legacy auction house (`AuctionFrame`), and Auctionator's source for it is in `Source_LegacyAH`. Auctionator's own code is in the game's `Interface\AddOns\Auctionator` folder; read it before relying on another internal.
