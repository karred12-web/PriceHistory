# Price History

A World of Warcraft: Forever addon that shows long-term auction house price history and suggests buy-and-repost, cross-faction and crafting deals, and prices enchants. It combines your own Auctionator scans with an optional market feed from Umbral Market, run by the PriceHistory Feed app on your PC.

Price data in game: "Data by Umbral Market" (https://umbralmarket.com/forever). Pre-raid BiS lists: timesaver.gg.

## Features

**One interface, three places** (`/ph`, a keybind or the minimap button)
- A standalone window you can move, resize (from the corner grip) and scale.
- Docked beside the auction house, at its height, opening and closing with it.
- A **Price History** tab inside the auction house, next to Auctionator's tabs, with the whole interface in it. Switching to another tab docks the window beside the auction house again.
- The layout adapts to the space: under 900 pixels wide the navigation shows icons only.

**Lists** (the left pane)
- **Watchlist**, **Recent** and search (by name or item ID; shift-click an item into the search box to open it).
- **Flips**, with filters for the kind (repost, cross-house, vendor), minimum value, minimum profit and liquidity.
- **Crafting**, filtered to your recipes or all, and to one profession. Show **Profitable** crafts, or what's **Cheaper to craft** or **Cheaper to buy** right now: what one item costs to craft against its auction house price, most gold saved first.
- **Enchants**: every enchant with what its reagents cost now and usually (14-day median), and the price to charge: the reagents plus your enchanting fee, or the fee alone when the customer brings the reagents. Filter by slot or your skill, sort by cost. Click one for its recipe page; right-click to search its reagents or send them to an Auctionator shopping list. `/ph enchants`.
- **Raid**: the consumables a spec brings to Barrow Deeps, Hyjal Summit or Onyxia's Lair, as essentials or a full min-max kit, with how many to buy for the raid's length and boss count and what the kit costs today. Opens on your class; send the kit to an Auctionator shopping list. `/ph raid`.
- **Market**: the newest scan as biggest moves, risers, fallers, most valuable or most listed.
- **Bags**: what the tradeable items in your bags are worth at market price.
- Rows show the item, a detail line (buy and repost prices, the recipe's cost, units listed) and the profit or price with its change. Hover for the full breakdown; right-click to watch, link, or search the auction house.
- Send the Flips list or your watchlist to an Auctionator shopping list, with each flip capped at its buy-under price.

**Price checks (`!ph`)**
- Guild members type `!ph` and an item (a name, an item ID or a shift-clicked link) in guild chat and Price History answers with the price, the usual (14-day median) price and its change, units listed, TSM sales and when the price was scanned, for example `[PH] [Dreamfoil] 68.5s (usual 64s, +7%) · 10700 listed · as of 13 Dec 21:25 (40m ago)`. Answers leave out the Umbral credit to stay short; prices from your own Auctionator scans end with "Auctionator scans".
- Answers go by whisper to the asker (the default) or into guild chat: pick under Settings > Price checks, or with `/ph guild whisper`, `/ph guild guild` or `/ph guild off`. Your own questions are answered in your chat window (or in guild chat).
- `!ph <item>` whispered to you, or said in `/say` near you, is answered by whisper (addons can't speak in `/say` outside instances). Each has its own setting; both are on by default.
- At most 10 answers go out a minute, however many people ask; answers never repeat what was asked, so nobody can make you say something in guild chat.
- If several members run Price History, their copies agree over hidden addon messages so only one answers; the asker's own copy goes first. Players outside your guild don't see those messages, so a nearby one with Price History might answer a `/say` too.

**Item page** (the right pane)
- Header with the price, change against the 14-day median, data source and time, a Watch star and a Search AH button at the auction house.
- **Overview:** the chart, a stats strip (now, median, low, high, listed, data points) and an advice bar with the verdict and the auction house prices: post at, buy under, the usual price and what a vendor pays.
- **Chart:** 12H, 24H and 48H hourly ranges, and 7D, 30D, 90D, 1Y and All daily ranges; the market price as a line (or bars), cheapest buyouts as ticks, the period median, the other auction houses as coloured lines and units listed as a volume strip. Hover any day or hour for the details. Hours the feed app didn't scan (the PC was off) are filled: your watchlist, recent items and top flips get the real hourly prices from Umbral, every other item shows that day's price, dimmed.
- **Market tab:** category, liquidity and demand with the reasons, who uses the item, TSM sales, every auction house's price and listings, and the full flip analysis.
- **Crafting tab:** craft or buy: what one costs to craft from the cheapest recipe against the auction house price, today and usually, with the verdict (craft and sell, craft it for yourself, or buy it). Then each reagent's cost now and usually, reagents you could craft for less, the item that teaches the recipe and its price, other recipes for the item, and the recipes that use it.
- **Recipe page** (enchants, which make no item): the price to charge, the reagents now and usually, the slot and the formula that teaches it.

**Settings page:** data source, tooltips, docking, the auction house tab, following Auctionator's selection, the enchanting fee, scale, minimap button, chart defaults, and the archive and feed status.

**Prices you can trust**
- The main price is a robust price: Umbral's market value, the average of the cheapest 15% of units, or your Auctionator low with one-off listings filtered out.
- A few odd cheap units are drawn as an orange tick (thin). Days far off the days around them, in either direction, are greyed out and left out of medians, trends and flips (odd).
- Data source toggle: **Umbral** (preferred) or **Auctionator** (only your own scans). Sources are never mixed within one day.

**Deal finding**
- **Flips:** buy below the usual price, repost just under it. Every idea shows the price to buy at or under, the repost price and the profit after the auction house cut.
- **Cross-house flips** between your auction house and the neutral one (Blackwater), only where the neutral house visibly trades the item. Needs Blackwater shown in the settings (off by default).
- **Vendor flips:** items listed below what a vendor pays for them (the item's sell price from the game).
- **Crafting margins:** profitable recipes ranked by profit and liquidity, filtered to your professions at your skill. Hovering a recipe shows the cost of every reagent.
- **Craft or buy:** every recipe's cost per item against the item's auction house price, for anything you need or could sell.
- **Enchant prices:** what to charge for every enchant, and whether its reagents are cheap or dear against their usual price.
- **Latest:** a snapshot of the newest scan, sorted by biggest move, highest value or most units listed.

**Item knowledge**
- Pre-raid BiS usage for all 27 specs, including recipes for that gear.
- Raid consumables and materials tagged with a demand outlook.
- "Reagent in N recipes" for crafting materials.
- Sales rates from TSM's region-wide data, which drive the liquidity ratings.
- Prices for random-suffix variants ("of the Eagle"), read exactly from the item link.

**Auction house and feed**
- The item you pick in Auctionator's Selling, Buying or Shopping views opens in Price History.
- Item tooltips show per-unit prices in the same size and coin style as Auctionator's lines, with the time of the data, followed by "(outdated)" once the feed's next scan should have arrived (a `/reload` loads it): the market price (with the feed, the average of the cheapest 15% of listings; with Auctionator only, the lowest buyout), the 14-day median and how far the price is from it, the cheapest few units when they sit far below the market, units listed, units sold per day, each other house's market price, and one flip (with its profit per unit) or usage hint.
- The header shows a countdown to the next feed update and a reload button that turns gold when new data is probably waiting.
- A long-term archive keeps Auctionator's daily prices after Auctionator prunes them. It keeps daily points for 120 days, then one point per week.

## Requirements

- WoW: Forever client (interface 16001).
- [Auctionator](https://www.curseforge.com/wow/addons/auctionator). Optional, but needed for docking, your own scans and the archive.
- Optional: a price feed: the PriceHistory Feed app on Windows (`app/`).

## Install

**With the PriceHistory Feed app (Windows):** run `PriceHistoryFeed-Setup-<version>.exe` from the release. The app finds WoW: Forever, installs the addon, and keeps its prices current from then on. Restart the game client fully after the first install. See `app/README.md`.

**By hand:**
1. Copy `PriceHistory.toc`, `PriceHistory.lua`, `Extra.lua`, `Market.lua`, `Craft.lua`, `Raid.lua`, `Utility.lua`, `Bindings.xml` and the `UI` folder into `World of Warcraft\_forever_\Interface\AddOns\PriceHistory\` (the release's `PriceHistory-<version>.zip` holds them in that folder).
2. Optional: a feed writes `Data.lua` and `DataExtra.lua` into the addon folder: the app above (see `feed/README.md` for the formats).
3. Restart the game client fully. WoW reads a new `.toc` file list only on a full restart; `/reload` is enough for new data afterwards.

Without a feed, the addon runs on Auctionator scans (and `Data.lua`, if one is there). The cross-house, TSM, crafting, variant and hourly features need `DataExtra.lua`.

Only your own faction's auction house shows at first. To see another one (the other faction's, or Blackwater, the neutral house), tick **Show the … auction house** under Data in the settings. Its prices then appear in tooltips, as a line on the chart and on the Market tab. Cross-house flips need Blackwater shown.

## Using it

| Command | What it does |
| --- | --- |
| `/ph` | Toggle the window, or open the item under your mouse |
| `/ph <name, id or link>` | Open an item, or search when several match |
| `/ph watch`, `recent`, `flips`, `craft`, `market`, `bags`, `settings` | Open a page |
| `/ph source [external\|auctionator]` | Switch the data source (no argument toggles) |
| `/ph reload` | Reload the UI to load new feed data |
| `/ph dock` | Turn docking at the auction house on or off |
| `/ph ahtab` | Turn the auction house tab on or off (after `/reload`) |
| `/ph tooltip` | Turn the tooltip lines on or off |
| `/ph guild [whisper\|guild\|off]` | Answer `!ph <item>` from guild chat by whisper, in guild chat, or not at all (no argument turns it on or off) |
| `/ph guild status` | What the price checks can do right now: settings, your name as others see it, and the game's chat restrictions |
| `/ph minimap` | Show or hide the minimap button |
| `/ph reset` | Reset the window's position, size and scale |
| `/ph sync` | Archive Auctionator's data now (it also runs at login and when the auction house closes) |
| `/ph help` | List the commands |

Keybind: *Key Bindings → Price History → Toggle window (opens the hovered item)*. Minimap button: left-click opens or closes the window, right-click opens settings, drag to move it.

The list filters are dropdowns above each list:
- **Value:** ignore items usually worth less than 50s, 1g, 5g, 20g or 100g.
- **Profit:** the minimum profit per flip or craft.
- **Sells:** the liquidity floor, low+, medium+ or high.

## How prices are worked out

- **Days** are counted from local midnight on 2020-01-01, the same numbering Auctionator uses.
- **Umbral days** use the market value as the price. The day's cheapest buyout is shown as a tick, and it's flagged thin when it's under half the price.
- **Auctionator days** use the lowest buyout. When a cheap listing appeared in some of the day's scans but not others, the normal low for that day is used instead and the day is flagged thin.
- **Odd days:** a day whose price is under half, or over three times, the median of the surrounding days (up to 3 on each side, within 10 days) is flagged odd. Odd days are drawn grey and ignored for medians, trends and flips.
- **Sources:** with Umbral selected, the feed's day wins, and Auctionator only fills days the feed doesn't have, such as a scan from the last hour.

## How ideas are scored

- **Fair price:** the median price over the 14 days before the latest one.
- **Repost price:** the fair price × the demand factor × 0.99. Proceeds are the repost price minus the 5% auction house cut.
- **Post at** (advice bar): today's price × 0.99, or the fair price × 0.99 when today's price is an outlier. It says "below usual" when today's price is more than 15% under the fair price.
- **Flip:** proceeds minus the buy price must reach your minimum profit and a 15% return.
- **Liquidity:** from TSM region sales:
  - High at 30 or more sold per day, Medium at 3 or more, Low at 0.3 or more, otherwise Dead.
  - One level lower when under 10% of auctions sell.
  - Without TSM data, it falls back to the item's category and quality, how often it's listed, and how much is listed.
- **Demand outlook:** pre-raid gear is steady for 4 weeks after the first raids opened (10 Dec 2026 in Europe), then softening, then falling. Raid consumables and their materials are rising.
- **Cross-house:**
  - **Buying on the neutral house and selling on yours** uses your house's fair price.
  - **Selling on the neutral house** pays its 15% cut. It's only suggested when the item was listed there on at least 7 of the last 14 days, has at least 3 auctions up now, and its quantity dropped on at least 3 of the last 7 days. The target is the median cheapest buyout there.
- **Crafting:** reagents cost their current market price, or a merchant's price when that's cheaper. Merchant prices come from Auctionator, which records them when you open a vendor. A reagent that isn't on the auction house is estimated at 4× what a vendor pays for it. A craft must make your minimum profit, a 10% return and your liquidity floor.
- **Craft or buy and enchants** (`Craft.lua`): each reagent costs its current price as above, and its usual price is the median of the 14 days before the latest one (a vendor's price is the same both ways). One item costs the reagents ÷ the number a craft makes; it's compared with the item's auction house price:
  - **Craft and sell** when selling it at 0.99 × that price, minus the 5% cut, returns at least 10% over the reagents.
  - **Craft it if you need one** when crafting is cheaper than buying but there's no margin to sell.
  - **Buy it** when the auction house is cheaper than the reagents.
  - An item whose price today is over 3× or under half its usual price is judged on its usual price, and left out of the Cheaper to craft and Cheaper to buy lists.
  - A reagent that another recipe makes for at least 5% less than it costs to buy is pointed out, with the total using it.
- **Enchant price:** the reagents at today's prices plus your enchanting fee (10% by default; none, 5%, 15%, 20% or 25% in the settings), rounded up to whole gold over 10g and to 10s over 1g. The fee alone is the price when the customer brings the reagents.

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
| `PriceHistory.lua` | Data access, robust prices, names and search, archive and game events (no interface) |
| `Extra.lua` | Reads `DataExtra.lua` |
| `Market.lua` | Categories, liquidity, demand outlook, flips, cross-house flips, crafting and posting advice |
| `Craft.lua` | Craft estimates: reagent costs now and usually, enchant prices and craft-or-buy verdicts |
| `UI/` | The interface: window and hosts, lists, item page, chart, settings, auction house, tooltips, minimap button, commands, guild chat answers |
| `Utility.lua` | Generated pre-BiS and consumable tables; see `tools/` |
| `Data.lua` | Seed snapshot |
| `feed/` | The price feed engine the app runs. See `feed/README.md` |
| `tools/gen_utility.py`, `tools/bis_raw.txt` | Rebuild `Utility.lua` from the raw pre-BiS lists |
| `tools/test.lua`, `tools/test.py` | Headless Lua 5.1 test with a mocked WoW API, and its local runner |
| `tools/test_feed.py` | Feed rendering test: hostile Umbral answers must render to Lua files that load and run nothing |
| `tools/test_app.py` | The tray app's update and uninstall logic against a fake GitHub |
| `AGENTS.md` | How to work on this project, including with AI agents |

## Development

See `AGENTS.md` for the change workflow, the headless test, install steps and the rules that keep prices honest.

## Limitations

- The 5.0 interface has been checked with a mocked WoW API only, not in the real client. The auction house tab's placement inside the auction house frame is the most likely to need adjusting.
- TSM sales are region-wide, not per realm.
- Umbral's prices are what's listed, not what sold.
- The demand outlook is a dated estimate. The dates for the spring and summer 2027 content aren't public yet.
- Crafting and enchants don't know which recipes you've learned (only your skill level) or recipe cooldowns, such as transmutes and Mooncloth.
- Enchant prices are what the reagents cost plus your fee, not what enchanters charge: there's no market data for enchanting services.
- Hourly prices cover the last 48 hours. Hours the feed app missed are backfilled for up to 60 items (watchlist, recent, top flips, saved when you log out or /reload) and drawn from the daily price for the rest.
