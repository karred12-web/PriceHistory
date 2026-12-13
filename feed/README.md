# PriceHistory price feed

Fetches WoW: Forever auction prices from Umbral Market and renders them into the addon. It runs on this PC only, inside the tray app in `app/` (see `app/README.md`), which imports `pricefeed.py` and writes straight into the addon folder.

```
Umbral Market API ◄─(poll 1-5 min)──── PriceHistoryFeed.exe (tray app, this PC)
  /houses  (~1 kB: newest scan time)  pricefeed.py poll: only when a new scan is published →
  /items   x3 (latest scan, hourly)   fetch → SQLite (keeps history past Umbral's 90 days)
  /history x3 (Horde hourly, others 3 h), /recipes (daily)
                                    → AddOns\PriceHistory\Data.lua + DataExtra.lua → /reload
```

The feed covers the three auction houses of EU set A (PvP): Alliance 110, Horde 113 (the main house) and Blackwater 116. To follow a different ruleset or main house, change it in the app's settings.

It used to run on the homeserver (CT 103) with a PC task copying the files over; that setup is retired.

## Timing

1. Blizzard publishes each auction house about once an hour, at a minute that drifts (lately around :33 to :38 UTC). The scan is labelled with the hour it belongs to.
2. Umbral checks Blizzard every 5 min and stores the scan when it changes. `/houses` gives the scan hour as `updated` and when Umbral stored it as `scanned`. It caches `/houses` for 60 s and `/history` for up to 15 min.
3. The app runs `pricefeed.py poll` every minute, and poll asks `/houses` only when it is due: every 5 min, and every minute from 15 min before the next scan is expected (Umbral's `scanned` + 1 h) until it arrives or is 30 min late. When `/houses` reports a newer scan, the engine fetches it and renders. If an answer still serves the older scan, poll fetches only what is behind, 2 min later.

New prices usually reach the addon folder 1 to 2 min after Umbral stores them, about 35 to 45 min after the scan hour. WoW only loads them on `/reload` or relog.

## Data.lua format

Both files are Lua code the game runs, so `render()` writes nothing from Umbral's answers as given: strings go through `lua_str` (escaped, control characters made spaces), numbers through `num` or `whole` (anything that isn't a finite number becomes empty or 0, or the row is dropped), and bonus keys and icon names must be plain tokens. House ids that aren't numbers stop the fetch, and an answer over 200 MB (before or after unzipping) isn't read. The two files are swapped in together: if `DataExtra.lua` can't be replaced, `Data.lua` goes back to its previous copy. `tools/test_feed.py` checks all of this with hostile answers.

The addon reads all four fields (older two-field files still work):

- `base`, `n`: day numbers counted from 2020-01-01, the same numbering Auctionator uses.
- `d[itemID] = "lows;mkt;qty;med"`, with one value per day and 0 for no data:
  - lows: the day's lowest buyout, in copper. Can be a single cheap unit, so the addon flags it when far below mkt.
  - mkt: Umbral's market value, the average of the cheapest 15% of units. The addon's main price.
  - qty: units listed.
  - med: median listing price.
- `names[itemID]`, `house`, `label`, `ts` (render time), `src`.
- `scanned`: Blizzard publish time of the newest scan.
- `every`: 3600, the publish interval.
- `next`: estimated arrival of the next scan on the PC. It is scanned + every + the delay the last scan took + 120 s.

All times are unix seconds. `status.json` carries `scanned`, `next` and `every` too.

## DataExtra.lua format

The global is `PriceHistory_Extra`. It must be listed in `PriceHistory.toc` after `Data.lua`.

| Field | Contents |
| --- | --- |
| `ts`, `scanned`, `main`, `base`, `n`, `region`, `ruleset`, `src`, `tsm_ts` | Header. `base`/`n` are the same as in Data.lua |
| `houses[house]` | `faction`, `label`, `scanned` for 110, 113 and 116 |
| `hd[house][id]` | Daily history of the two non-main houses, `"lows;mkt;qty;med"`, the same as Data.lua `d` |
| `snap[house][id]`, `snap[house]["id:bkey"]` | Latest scan, every item and variant: `"minp,mkt,med,qty,n,chg24"`. `n` is the number of auctions; `chg24` is the % change of mkt over 24 h |
| `sfx[bkey]` | Variant suffix ("of the Eagle") |
| `info[id]` | `"q,ilvl,req,cls,sub,inv,icon"` |
| `names[id]` | Names of items that appear in Data.lua `names` |
| `tsm[id]` | TSM region values `"sold_per_day,sale_rate,avg_sale"` |
| `hourly` | Main house, the 48 h up to our newest scan. Header `house, base, step, n, scans`, `hours` (indexes of the hours we scanned, `"0,1,5"`) and `fill` (`{[id]=index}`: the item is known up to that hour from its backfill); per item `"mkt;qty;minp"`, 0 = not listed or no data. Hours we didn't scan come from Umbral's per-item hourly history for the items the addon asks for (below); the addon draws the day's value in the rest |
| `vd["id:bkey"]` | Main-house variants, sparse daily `"day:lows:mkt:qty,..."`, last 30 days |
| `professions`, `recipes` | All 2,494 recipes: `name, prof, reagents{[id]=count}, taught{ids}, recipe, spell, product, qty, skill, yellow, grey` |

Not included, because they need one request per item (Umbral asks for whole-house requests instead):
- TSM `market`/`historical`
- Umbral's 7-day hourly backfill for every item. The feed backfills the hours it didn't scan (the PC was off) only for the items the addon saves as `PriceHistoryDB.hourlyWant` at logout (watchlist, recent items, top flips; at most 60), one `/history/{id}?period=7d` request each, 0.4 s apart, after the first render that follows a gap. An item is fetched again only when a newer hour is missing than its last backfill covered. It reads the list from every account's `WTF\Account\*\SavedVariables\PriceHistory.lua` under the game folder; `PF_WANT` adds ids
- Variant history from before the feed started

## Files

| File | What it is |
| --- | --- |
| `pricefeed.py` | The engine. The tray app imports it and sets its settings with `configure()`; run on its own, it reads the `PF_*` environment variables |

## Umbral Market terms

- Free and keyless, on one condition: show "Data by Umbral Market" with a link to https://umbralmarket.com/forever wherever the prices appear.
- Don't resell the data or republish it as a feed.
- The developer docs allow one request per house per hour. The site ToS (section 4) asks for written permission before any "automated bulk access". The feed makes about 600 tiny `/houses` checks a day (about 26 an hour, most of them in the minutes before a scan is due). For each new hourly scan it downloads 3 `/items` and 1 to 3 `/history`, about 5 MB gzipped, plus 1 `/recipes` a day. After the PC was off, up to 60 small per-item `/history/{id}` requests fill the missed hours.
