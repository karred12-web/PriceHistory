# Price History

A World of Warcraft: Forever addon for auction house price history, built on Auctionator and an optional Umbral Market price feed.

## What it does

- **Window** (`/ph` or a keybind) with a price graph, 48H/7D/30D/90D/1Y/All ranges, stats, a six-line insight panel, and Watch, Recent, Flips, Craft and Latest tabs.
- **Robust prices.** With feed data it uses Umbral's market value, the average of the cheapest 15% of units. One-off cheap or overpriced listings are flagged and left out of medians and flips.
- **Data source toggle.** Umbral Market is preferred; Auctionator uses your own scans only.
- **Flips.** Buy and repost ideas, scored on liquidity, item category and demand outlook, plus cross-house flips between your house and the neutral house.
- **Liquidity from real sales.** TSM region sales and sale rate where available.
- **Crafting margins.** Profitable recipes, filtered to your professions, with reagent costs and "reagent in N recipes" usage.
- **Random-suffix variants.** Exact prices per variant, read from the item link.
- **Item usage.** Pre-raid BiS lists for all 27 specs, plus raid consumables and materials.
- **Auction house docking.** The window docks next to the auction house and follows the item you pick in Auctionator.
- **Long-term archive.** It keeps Auctionator's days after Auctionator prunes them.
- **Feed status.** A countdown to the next feed update, a reload button, and timestamped prices in tooltips.

## Layout

| Path | What |
| --- | --- |
| `PriceHistory.toc`, `PriceHistory.lua`, `Market.lua`, `Utility.lua`, `Bindings.xml` | The addon |
| `Extra.lua` | Reads `DataExtra.lua` (other houses, TSM, item info, variants, hourly prices, recipes) |
| `Data.lua` | Seed data. In game it is replaced by the homeserver feed's `Data.lua`, and `DataExtra.lua` is added; neither feed file is committed (Umbral's terms forbid republishing their data) |
| `feed/` | Homeserver price feed: fetches Umbral Market, renders `Data.lua`, syncs it to the PC. See `feed/README.md` |
| `tools/gen_utility.py`, `tools/bis_raw.txt` | Rebuild `Utility.lua` from the raw pre-BiS lists |
| `tools/test.lua` | Headless Lua 5.1 test with a mocked WoW API: `lua5.1 tools/test.lua . path/to/Data.lua [path/to/DataExtra.lua]` |

## Install

Copy the addon files into `World of Warcraft\_forever_\Interface\AddOns\PriceHistory\`. Auctionator is optional but recommended.

Price data in game: "Data by Umbral Market" (https://umbralmarket.com/forever). Pre-raid BiS lists from timesaver.gg.
