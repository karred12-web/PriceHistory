# Working on Price History

A WoW: Forever addon (Lua 5.1, interface 16001) plus its price feed, which runs on this PC as a Windows tray app. Everything runs locally: nothing in this project runs on the homeserver any more, so don't use it for tests, feeds or builds. `README.md` covers what it does for players; this file covers how to change it safely.

## Making a change

Work happens on GitHub (`karred12-web/PriceHistory`), not only on this PC. Every change lives on a branch pushed to GitHub and lands through a pull request:
- Start from `origin/main`, on a `claude/<topic>` branch. Never commit to `main` locally, never merge branches locally, and never leave work on a branch that exists only on this PC.
- Commit and push to the branch as you go; open a draft PR once the first commit is pushed, and mark it ready when the steps below are done. The PR body says what changed, what the tests showed and what still needs checking in the real client.
- The `Test` workflow (`.github/workflows/test.yml`) is the headless test (step 3). It runs on every PR and push to `main` and must be green.
- The user merges PRs on GitHub. Don't merge them yourself or enable auto-merge unless asked. After a merge, delete the branch and its worktree.
- Step 4 needs this PC (the game folder). A cloud session can do every other step and says in the PR that the install is still to do.

1. **Locate.** Find the owning file in *Architecture* below, and read the code you'll touch. Done when you can name every function your change affects.
2. **Edit.** Follow the *Invariants*. Keep load order and the `ns` sharing intact. Done when the change is complete in every file it touches, including tooltip, list, item page and settings text that describes the behaviour.
3. **Test headlessly.** Extend `tools/test.lua` so it exercises the new behaviour (and `tools/test_feed.py` for a change to how `pricefeed.py` renders), run it locally against the live feed, then push and read the `Test` run (see *Headless test*). Done when the local run prints `OK` with real values from the live feed for your feature, the `Test` run is green, and nothing else in the output changed unexpectedly.
4. **Install.** Back up the installed copies of the files you changed, then copy the addon files into the game folder (see *Install*). Done when `cmp` shows each installed file is identical to the project copy.
5. **Report.** Push the last commits and update the PR, then tell the user what changed, what the test showed, and what still needs checking in the real client (layout, docking, anything the mock fakes), with the PR link.

## Architecture

Load order (`PriceHistory.toc`): `Data.lua` → `DataExtra.lua` → `Utility.lua` → `PriceHistory.lua` → `Extra.lua` → `Market.lua` → `Craft.lua` → `Raid.lua` → `UI\*.lua` (in the order the `.toc` lists them). The files share one addon table, `ns` (`local ADDON, ns = ...`). Later files read earlier exports at runtime, never at load time.

The data layer (`PriceHistory.lua`, `Extra.lua`, `Market.lua`, `Craft.lua`) has no interface. It talks to the interface through an event bus: `ns.On(event, fn)` and `ns.Fire(event, ...)`. Events: `READY`, `LOGIN`, `SOURCE_CHANGED`, `ARCHIVE_SYNCED`, `AH_SHOW`, `AH_CLOSED`, `AUCTIONATOR_ITEM` (link) and `ITEM_INFO`.

| File | Owns | Exports |
| --- | --- | --- |
| `PriceHistory.lua` | Data sources, `Series` (robust daily prices), outlier flags, names and search, Auctionator archive, saved variables, game events | `ns.Series`, `Summary`, `Median`, `Money`, `Short`, `Pct`, `AucDB`, `KeyID`, `UseFeed`, `Stamp`, `DataWhen`, `Data`, `SeedNames`, `GetDB`, `DAY0`, `Today`, `NameOf`, `IconOf`, `LinkOf`, `QualityHex`, `Learn`, `Search`, `KeyFor`, `SetSource`, `Sync`, `NextData`, `When`, `DayDate`, `On`, `Fire` |
| `Extra.lua` | Everything read from `DataExtra.lua`: houses, snap, TSM, info, variants, hourly, recipes, professions | `ns.Extra` |
| `Market.lua` | Category, liquidity, demand outlook, flips, cross-house flips, crafting, snapshot, posting advice | `ns.Market` |
| `Craft.lua` | Craft estimates for every recipe: reagent costs now and usually (14-day median), cheaper crafted reagents, enchant prices (reagents + fee) and craft-or-buy verdicts against the auction house; one pass over all recipes spread over frames | `ns.Craft` |
| `Raid.lua` | Raid consumable kits per spec, role and raid (Barrow Deeps, Hyjal Summit, Onyxia's Lair): which items, how many, priced with `Market.PriceOf` | `ns.Raid` |
| `Utility.lua` | Generated: pre-BiS lists by lowercase name, consumable tags | `ns.PrebisByName`, `PrebisIDs`, `TagsByName`, `TagIDs` |
| `UI\Core.lua` | Theme colours, shared state, the view, detail tab and setting registries | `ns.UI` |
| `UI\Widgets.lua` | Flat controls built from textures: panel, button, segmented, checkbox, dropdown and menu, search box, tab strip, virtual list, sheet | `UI.Button`, `UI.List`, `UI.Sheet`, ... |
| `UI\Chart.lua` | The price chart: line or bars, cheapest-buyout ticks, median, other-house overlays, volume strip, hover | `UI.Chart` |
| `UI\Window.lua` | The app frame: header, navigation rail, list pane, page switching; the window, dock and tab hosts | `UI.Open`, `Toggle`, `Select`, `SetPage`, `Refresh`, `Dock`, `SetHost` |
| `UI\Views.lua` | The lists: Watchlist, Recent, Flips, Crafting (profitable, cheaper to craft, cheaper to buy), Enchants, Raid, Market, Bags | view registrations |
| `UI\Detail.lua` | The item page: header and the Overview, Market and Crafting tabs; the recipe page for enchants (no item) | detail tab registrations |
| `UI\Settings.lua` | The settings page and most settings | setting registrations |
| `UI\AuctionHouse.lua` | Auctionator tab, docking, following Auctionator's selection, AH search, shopping list export | `UI.OpenLink`, `SearchAH`, `ExportShopping` |
| `UI\Tooltip.lua`, `Minimap.lua`, `Commands.lua` | Item tooltip lines, minimap button, slash commands and keybinding | |
| `UI\Guild.lua` | `!ph <item>` price checks from guild chat (answered by whisper or in guild chat), whispers and `/say` (answered by whisper): resolving the item, the reply text with its timestamp, cooldowns, and claims over guild addon messages (prefix `PriceHistory`) so only one copy answers | `UI.Guild` |

The interface is one app frame (`UI.app`) that moves between three hosts: the standalone window (`PriceHistoryFrame`), the same window docked to the auction house's right edge, and Auctionator's auction house tab (`PriceHistoryAHTab`). It's built on first open and lays itself out from its own size, so every host gets the same features; under 900 pixels wide the rail shows icons only.

To add a feature, register it instead of editing the shell:
- a list: `UI.RegisterView{ id, label, icon, order, fetch, filters, actions, tip, empty, badge }` (fields are documented in `UI\Core.lua`). Rows are items by `key`; a row without a key is a recipe row (`recipe`, `nameText`, `iconTex`, `title`), opened with `UI.SelectRecipe`
- an item page tab: `UI.RegisterDetailTab{ id, label, order, build, shown }`; sheet tabs fill a `UI.Sheet` with `Heading`, `Row`, `Text` and `Meter`
- a setting: `UI.RegisterSetting{ section, sectionOrder, kind, label, get, set, choices, run, text }`

Recipes come from `DataExtra.lua`: `taught` lists the items that teach a recipe; `recipe` is Umbral's recipe number, not an item. Enchants have no `product`.

Item keys are strings: `"12345"` (item), `"gr:12345:7"` (Auctionator random-suffix key), `"12345:12718"` (Umbral variant `id:bkey`). `KeyID` gets the item ID from any of them.

`Utility.lua` is generated. Edit `tools/bis_raw.txt` or the tables in `tools/gen_utility.py`, then run `python tools/gen_utility.py Data.lua tools/bis_raw.txt Utility.lua`.

## Invariants

- **Day numbers** count from local midnight on 2020-01-01 (`DAY0`), as Auctionator does. Umbral days start at 00:00 UTC; allow one day either way when matching timestamps.
- **One source per day.** `Series` builds Auctionator days, then feed days replace them when the Umbral source is on. Merging two sources' values within one day is what let a 0.11g single listing pass as Dreamfoil's price.
- **Robust price.** `e.price` drives every median, trend, flip and stat; `e.low` is display only. Thin and odd flags (`THIN = 0.5`, `ODD_HIGH = 3`) keep one-off listings out. New calculations use `e.price` and skip `e.odd`.
- **The data source toggle covers all external data.** Everything from `ns.Extra` that's price data checks `E.Active()`; item names, icons and quality are metadata and work in both modes.
- **Umbral credit.** Every place that shows Umbral prices carries "Data by Umbral Market", except the `!ph` chat answers in `UI\Guild.lua` and the item tooltip lines in `UI\Tooltip.lua`: the owner chose to leave it out of both (13 Dec 2026; the tooltip also leaves out the source name), knowing Umbral's terms ask for it wherever prices appear. Don't add it back unasked, and don't extend the exception elsewhere. The feed's `Data.lua` and `DataExtra.lua` stay out of git (Umbral's terms forbid republishing).
- **No server lookups in bulk passes.** Loops over thousands of items check `Cached(id)` (`C_Item.IsItemDataCachedByID`) before `GetItemInfo` or name and quality lookups. Uncached lookups queue server requests.
- **Bulk work is spread over frames** with `C_Timer.NewTicker` in chunks of 150 to 400 items, and calls `Series(key, true)` (no cache) to keep memory flat.
- **Forever's names and chat.** Character names are "First Surname" with no realm: `UnitName("player")` returns the first name and the surname, and chat senders arrive as "First Surname". Use senders exactly as the game gives them (whisper targets, comparisons); never add a realm. `C_ChatInfo.AreOutgoingAddonChatMessagesRestricted()` is true there while guild addon messages still go out, so try the send and read its result (0 is sent). Guild senders arrive as secret values during fights. Chat goes out through `C_ChatInfo.SendChatMessage`; links use quality-named colours (`|cnIQ1:`).
- **Chat is untrusted.** `!ph` requests come from anyone in guild chat, /say or a whisper. A reply never repeats the request text, and only our own request's link is learnt (`ns.Learn`) or echoed as sent; someone else's link is echoed only when its name is the one we know for the item. At most `G.BUDGET` answers go out a minute, and a "the asker answered" claim counts only from the asker.
- **Auctionator is optional.** Every Auctionator call is guarded or wrapped in `pcall`, and an event listener never raises into Auctionator's loop.

## Headless test

Run it on this PC with `tools/test.py`, which runs `tools/test.lua` under Lua 5.1 (the game's version) through `lupa`'s bundled runtime. Install that once with `python -m pip install --user lupa`. With no arguments it tests against the live feed files in the installed addon folder, which the tray app keeps current:

```sh
python tools/test.py
```

`tools/test_app.py` tests the tray app's update and uninstall logic (`app/addon.py`: **Update now**, the Setup checksum, saved-settings backups) against a fake GitHub, with nothing started. Run it after changing `app/addon.py`: `python tools/test_app.py`.

`tools/test_feed.py` tests the feed side: it gives `pricefeed.py` made-up Umbral answers with code, quotes and control characters where numbers and names belong, renders both files and loads them under Lua 5.1 (no network; also needs `lupa`). Run it after any change to `pricefeed.py`'s rendering:

```sh
python tools/test_feed.py
```

To test other feed files, pass them: `python tools/test.py path/to/Data.lua path/to/DataExtra.lua`. Day numbers use the PC's local time zone (Copenhagen time, like the game's realm); don't set `TZ`, since the Windows C runtime misreads zone names like `Europe/Copenhagen` and falls back to UTC.

The `Test` workflow on GitHub runs the same test under `lua5.1` with `TZ=Europe/Copenhagen`:

```sh
lua5.1 tools/test.lua "$PWD" "$PWD/Data.lua"
```

Read a run's output with `gh run view <run id> --log` (`gh pr checks <PR>` lists the runs).

CI has only the seed `Data.lua`: an old Auctionator snapshot, with no Umbral credit and no `DataExtra.lua`, because the live feed stays out of git. So:
- The external (Umbral) source is off. Feed-only features (cross-house, TSM, crafting recipes, variants, hourly) show nothing or are skipped.
- A check that needs feed data runs only when `EXTRA` (the optional third argument) is given, or when `ns.UseFeed()` is true, like the Crafting tab and header credit checks. When `EXTRA` is given, those checks must still fail if the data is missing.
- Behaviour that depends on live prices is checked in the real client after the install (step 4). Say so in the PR.

`tools/test.lua` loads the addon files in `.toc` order and mocks the WoW API:
- Widget methods (capitalized names) are no-ops unless the mock defines them, so the addon's own lowercase fields read as `nil`. The catch: a check like `if frame.Update then` is always true in the mock, so test for your own fields by kind, not by capitalized name.
- Sizes, parents, `IsVisible`, `OnShow`/`OnHide` and edit box `OnTextChanged` keep state. Frames sized only by anchors report no size, so the interface falls back to default sizes.
- `C_Timer` runs synchronously.
- A mock Auctionator holds Dreamfoil with a planted thin day and odd day, plus `Tabs.Register` and the public API (`MultiSearchExact`, `CreateShoppingList`), which record what the addon asks.
- Chat behaves like Forever's: `UnitName` returns a first name and surname, senders have no realm, the addon-message restricted flag is on, and `C_ChatInfo.SendAddonMessage` returns a result code.
- `C_Container` mocks a bag. `geterrorhandler` counts errors; the test fails if any are reported.
- Frames get their `OnUpdate`, `OnEnter` and `OnClick` scripts called directly, to test hovers and buttons. `check(ok, what)` lines print `pass` or `FAIL`.

Add the mock function (in the style of the others) whenever the addon starts using a new WoW API.

## Install

The game copy lives in `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\PriceHistory\`:
- Copy the addon files there, including the `UI` folder, after saving the installed versions to a backup folder.
- Leave `Data.lua` and `DataExtra.lua` in that folder alone; the tray app owns them.
- WoW reads data files only when the UI loads (`/reload`). A new `.toc` entry needs a full client restart.

## The feed

`feed/pricefeed.py` fetches Umbral Market and renders both Lua files. It runs only on this PC, in the tray app:
- **PC tray app** (`app/`, see `app/README.md`): `PriceHistoryFeed.exe` imports `pricefeed.py` and writes straight into the addon folder. It also carries the addon files and installs or updates them: the `.toc`, `Bindings.xml` and every file the `.toc` lists, so a new addon file needs only its `.toc` entry. Installed copies also update the addon from this repository's GitHub releases (or the newest commit on `main`, if chosen), comparing the toc `## Version`, and offer a newer `PriceHistoryFeed-Setup-*.exe` release asset as an app update; they never copy `Data.lua` or `DataExtra.lua` from GitHub. The app is `feedapp.py` (entry), `core.py` (settings, feed worker, Windows), `addon.py` (install, backups, uninstall, GitHub) and `gui.py` (tray, window, setup wizard). `app/build.ps1` builds `PriceHistoryFeed-Setup-<version>.exe` (PyInstaller folder build plus Inno Setup); rebuild after changing the app, `pricefeed.py` or the addon files. Raise `APP_VERSION` in `core.py` for each build, and the toc `## Version` when the addon changes, so installed copies get offered the update; a release carries `PriceHistory-<version>.zip` and the Setup. Test the app next to an installed copy with `PHFEED_DRY_RUN=1` (no autostart or scheduled-task changes) and `--data-dir`. The installed app keeps its data in `%LOCALAPPDATA%\PriceHistoryFeed`.
- **Homeserver: retired.** The old CT 103 feed and the PC's `PriceHistory feed sync` task are gone. The app's "turn off the homeserver sync" option stays only for PCs that still have the old task.

Before reading or changing the `Data.lua` or `DataExtra.lua` formats, read `feed/README.md`. Both files are Lua code the game runs, built from Umbral's answers: every value reaches them through `lua_str` (strings), `num` or `whole` (numbers) or `token` (bonus keys, icon names), never as written, and `tools/test_feed.py` checks that. `pricefeed.py` stays standard-library only. The tray app sets its settings with `pricefeed.configure()`; the environment variables still work when it's run on its own.

- Format changes stay backward compatible with the installed addon. Deploy a feed change only after the addon that reads it is installed.
- Field names are stable. `next` and `every` live in `Data.lua`, and the header countdown reads them.
- Unused `DataExtra.lua` sections are dropped with the tray app's "Leave out of DataExtra.lua" setting (currently `hd:110`). Before using a section, check it isn't skipped there.
- When another Claude session is working on `feed/`, it owns those files: coordinate with it through messages and leave its edits to it.

## Auctionator internals used

- `Auctionator.Database.db[key]`: `h` (highest lowest price per day), `l` (lowest, only when below `h`) and `a` (quantity). Day keys are strings.
- `Auctionator.State.CurrentRealm` keys the archive.
- `Auctionator.SavedState.TimeOfLastGetAllScan` is the last full scan time.
- `Auctionator.Tabs.Register{ name, textLabel, tabHeader, tabFrameName, tabOrder }` adds an auction house tab. It must run before the auction house first opens (the tabs are built then); the tab frame is created without anchors, so `UI\AuctionHouse.lua` anchors it to its wrapper.
- `Auctionator.API.v1.MultiSearchExact` and `CreateShoppingList` (caller ID `"PriceHistory"`) drive the Search AH button and the shopping list export. `ConvertToSearchString` takes `maxPrice` in copper.
- `Auctionator.EventBus:Register(listener, events)` calls `listener:ReceiveEvent(eventName, payload)`. `payload.itemLink` carries the item for `Selling.Events.BagItemClicked`, `Buying.Events.ShowForShopping` and `Buying.Events.AuctionFocussed`.
- Forever uses the legacy auction house (`AuctionFrame`), and Auctionator's source for it is in `Source_LegacyAH`. Auctionator's own code is in the game's `Interface\AddOns\Auctionator` folder; read it before relying on another internal.
