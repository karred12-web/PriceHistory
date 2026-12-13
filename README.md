# Price History

A World of Warcraft: Forever addon that shows long-term auction house price history and suggests buy-and-repost, cross-faction and crafting deals. It combines your own Auctionator scans with an optional market feed from Umbral Market, run from a homeserver.

Price data in game: "Data by Umbral Market" (https://umbralmarket.com/forever). Pre-raid BiS lists: timesaver.gg.

## Features

**Window and graph** (`/ph` or a keybind)
- Price graph with 48H, 7D, 30D, 90D, 1Y and All ranges, gridlines, a median line and hover details for every day or hour.
- Stats: lowest, median and highest price, units listed, and the number of days with data.
- A six-line insight panel per item:
  - what the item is (category, liquidity and demand outlook)
  - who uses it
  - how it sells
  - its price on the other auction houses
  - the best recipe that makes it
  - a verdict
- Five list tabs: **Watch** (your watchlist), **Recent**, **Flips**, **Craft** and **Latest**. Plus search by name or item ID; shift-click an item into the search box to open it.

**Prices you can trust**
- The main price is a robust price: Umbral's market value, the average of the cheapest 15% of units, or your Auctionator low with one-off listings filtered out.
- A few odd cheap units are drawn as an orange tick (thin). Days far off the days around them, in either direction, are greyed out and left out of medians, trends and flips (odd).
- Data source toggle: **Umbral** (preferred) or **Auctionator** (only your own scans). Sources are never mixed within one day.

**Deal finding**
- **Flips:** buy below the usual price, repost just under it. Every idea shows the price to buy at or under, the repost price and the profit after the auction house cut.
- **Cross-house flips** between your auction house and the neutral one (Blackwater), only where the neutral house visibly trades the item.
- **Vendor flips:** items listed below what a vendor pays for them.
- **Crafting margins:** profitable recipes ranked by profit and liquidity, filtered to your professions at your skill. Hovering a recipe shows the cost of every reagent.
- **Latest:** a snapshot of the newest scan, sorted by biggest move, highest value or most units listed.

**Item knowledge**
- Pre-raid BiS usage for all 27 specs, including recipes for that gear.
- Raid consumables and materials tagged with a demand outlook.
- "Reagent in N recipes" for crafting materials.
- Sales rates from TSM's region-wide data, which drive the liquidity ratings.
- Prices for random-suffix variants ("of the Eagle"), read exactly from the item link.

**Auction house and feed**
- The window docks next to the auction house and follows the item you pick in Auctionator's Selling, Buying or Shopping views.
- Item tooltips show the current price with its source and time, for example "Umbral · today 23:00". They also show the 14-day median, sales rate, other houses' prices and a flip hint.
- The header shows a countdown to the next feed update and a reload button that turns gold when new data is probably waiting.
- A long-term archive keeps Auctionator's daily prices after Auctionator prunes them. It keeps daily points for 120 days, then one point per week.

## Requirements

- WoW: Forever client (interface 16001).
- [Auctionator](https://www.curseforge.com/wow/addons/auctionator). Optional, but needed for docking, your own scans and the archive.
- Optional: a price feed: the PriceHistory Feed app on Windows (`app/`), or the feed in `feed/` on a Linux box with a scheduled sync on the PC.

## Install

**With the PriceHistory Feed app (Windows):** run `PriceHistoryFeed-Setup-<version>.exe` from the release. The app finds WoW: Forever, installs the addon, and keeps its prices current from then on. Restart the game client fully after the first install. See `app/README.md`.

**By hand:**
1. Copy `PriceHistory.toc`, `PriceHistory.lua`, `Extra.lua`, `Market.lua`, `Utility.lua` and `Bindings.xml` into `World of Warcraft\_forever_\Interface\AddOns\PriceHistory\` (the release's `PriceHistory-<version>.zip` holds them in that folder).
2. Optional: a feed writes `Data.lua` and `DataExtra.lua` into the addon folder: the app above, or the homeserver feed in `feed/README.md`.
3. Restart the game client fully. WoW reads a new `.toc` file list only on a full restart; `/reload` is enough for new data afterwards.

Without a feed, the addon runs on Auctionator scans (and `Data.lua`, if one is there). The cross-house, TSM, crafting, variant and hourly features need `DataExtra.lua`.

## Using it

| Command | What it does |
| --- | --- |
| `/ph` | Toggle the window, or open the item under your mouse |
| `/ph <name, id or link>` | Open an item, or search when several match |
| `/ph flips`, `/ph craft`, `/ph latest` | Open those tabs |
| `/ph source [external\|auctionator]` | Switch the data source (no argument toggles) |
| `/ph reload` | Reload the UI to load new feed data |
| `/ph dock` | Turn auction house docking on or off |
| `/ph tooltip` | Turn the tooltip lines on or off |
| `/ph sync` | Archive Auctionator's data now (it also runs at login and when the auction house closes) |
| `/ph help` | List the commands |

Keybind: *Key Bindings → Price History → Toggle window (opens the hovered item)*.

In any list, right-click a row to add or remove it from your watchlist, and shift-click to link the item in chat. The Flips and Craft tabs have filter buttons; click one to cycle through its values:
- **Value:** ignore items usually worth less than 50s, 1g, 5g, 20g or 100g. On the Craft tab this button becomes **Mine only / All profs**.
- **Profit:** the minimum profit per flip or craft.
- **Liquidity:** low+, med+ or high.

## How prices are worked out

- **Days** are counted from local midnight on 2020-01-01, the same numbering Auctionator uses.
- **Umbral days** use the market value as the price. The day's cheapest buyout is shown as a tick, and it's flagged thin when it's under half the price.
- **Auctionator days** use the lowest buyout. When a cheap listing appeared in some of the day's scans but not others, the normal low for that day is used instead and the day is flagged thin.
- **Odd days:** a day whose price is under half, or over three times, the median of the surrounding days (up to 3 on each side, within 10 days) is flagged odd. Odd days are drawn grey and ignored for medians, trends and flips.
- **Sources:** with Umbral selected, the feed's day wins, and Auctionator only fills days the feed doesn't have, such as a scan from the last hour.

## How ideas are scored

- **Fair price:** the median price over the 14 days before the latest one.
- **Repost price:** the fair price × the demand factor × 0.99. Proceeds are the repost price minus the 5% auction house cut.
- **Flip:** proceeds minus the buy price must reach your minimum profit and a 15% return.
- **Liquidity:** from TSM region sales:
  - High at 30 or more sold per day, Medium at 3 or more, Low at 0.3 or more, otherwise Dead.
  - One level lower when under 10% of auctions sell.
  - Without TSM data, it falls back to the item's category and quality, how often it's listed, and how much is listed.
- **Demand outlook:** pre-raid gear is steady for 4 weeks after the first raids opened (10 Dec 2026 in Europe), then softening, then falling. Raid consumables and their materials are rising.
- **Cross-house:**
  - **Buying on the neutral house and selling on yours** uses your house's fair price.
  - **Selling on the neutral house** pays its 15% cut. It's only suggested when the item was listed there on at least 7 of the last 14 days, has at least 3 auctions up now, and its quantity dropped on at least 3 of the last 7 days. The target is the median cheapest buyout there.
- **Crafting:** reagents cost their current market price. For vendor-sold reagents, the addon estimates the vendor price as 4× what a vendor pays for the item and uses that when it's cheaper. A craft must make your minimum profit, a 10% return and your liquidity floor.

## Data sources

| Source | What it gives |
| --- | --- |
| Auctionator price database | Your scans: daily lowest price, highest lowest price and quantity (21 days) |
| `PriceHistoryDB` (saved variables) | The long-term archive of Auctionator days, your watchlist, recent items and settings |
| `Data.lua` | The main house's daily history from the feed: lowest buyout, market value, quantity and median. The shipped copy is an older Auctionator snapshot |
| `DataExtra.lua` | Other houses, latest scans, TSM sales, item info, variants, hourly prices and recipes (feed only) |
| `Utility.lua` | Pre-raid BiS lists for all 27 specs, and raid consumable and material tags |

Umbral Market's data is free on two conditions: credit "Data by Umbral Market" wherever its prices appear, and never resell or republish it. That's why the feed's `Data.lua` and `DataExtra.lua` aren't in this repo.

## Project layout

| Path | What |
| --- | --- |
| `PriceHistory.lua` | Data access, robust prices, archive, window, tooltips, docking and slash commands |
| `Extra.lua` | Reads `DataExtra.lua` |
| `Market.lua` | Categories, liquidity, demand outlook, flips, cross-house flips, crafting and insight text |
| `Utility.lua` | Generated pre-BiS and consumable tables; see `tools/` |
| `Data.lua` | Seed snapshot |
| `feed/` | The homeserver price feed. See `feed/README.md` |
| `tools/gen_utility.py`, `tools/bis_raw.txt` | Rebuild `Utility.lua` from the raw pre-BiS lists |
| `tools/test.lua` | Headless Lua 5.1 test with a mocked WoW API |
| `AGENTS.md` | How to work on this project, including with AI agents |

## Development

See `AGENTS.md` for the change workflow, the headless test, install steps and the rules that keep prices honest.

## Limitations

- The layout has been checked with a mocked WoW API only, not in the real client.
- TSM sales are region-wide, not per realm.
- Umbral's prices are what's listed, not what sold.
- The demand outlook is a dated estimate. The dates for the spring and summer 2027 content aren't public yet.
- Crafting doesn't know which recipes you've learned (only your skill level) or recipe cooldowns, such as transmutes and Mooncloth.
- Hourly prices start with the feed's first hourly scan and keep up to 48 hours.
