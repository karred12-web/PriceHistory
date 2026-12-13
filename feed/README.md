# PriceHistory price feed

Fetches WoW: Forever auction prices from Umbral Market and renders them as the addon's `Data.lua` and `DataExtra.lua`. `pricefeed.py` is the engine; the Windows tray app in `app/` (see `app/README.md`) imports it and writes both files straight into the addon folder.

```
Umbral Market API ◄─(poll 1-5 min)──── PriceHistoryFeed.exe (tray app on the PC)
  /houses  (~1 kB: newest scan time)  pricefeed.poll: only when a new scan is published →
  /items   x3 (latest scan, hourly)   fetch → SQLite (keeps history past Umbral's 90 days)
  /history x3 (Horde hourly, others 3 h), /recipes (daily)
                                    → AddOns\PriceHistory\Data.lua + DataExtra.lua → /reload
```

The feed covers the three auction houses of EU set A (PvP): Alliance 110, Horde 113 (the main house) and Blackwater 116. To follow a different ruleset or main house, change it in the tray app's settings.

## Timing

1. Blizzard publishes each auction house about once an hour, at a minute that drifts (lately around :33 to :38 UTC). The scan is labelled with the hour it belongs to.
2. Umbral checks Blizzard every 5 min and stores the scan when it changes. `/houses` gives the scan hour as `updated` and when Umbral stored it as `scanned`. It caches `/houses` for 60 s and `/history` for up to 15 min.
3. The app polls every minute, and poll asks `/houses` only when it is due: every 5 min, and every minute from 15 min before the next scan is expected (Umbral's `scanned` + 1 h) until it arrives or is 30 min late. When `/houses` reports a newer scan, the engine fetches it and renders. If an answer still serves the older scan, poll fetches only what is behind, 2 min later.
New prices usually reach the addon folder 1 to 3 min after Umbral stores them, about 35 to 45 min after the scan hour. WoW only loads them on `/reload` or relog.

## Data.lua format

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
- `next`: estimated arrival of the next scan on the PC. It is scanned + every + the delay the last scan took (+ `PF_SYNC_SECS` when something copies the files over afterwards; the tray app sets it to 0).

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
| `hourly` | Main house, last 48 h from our own hourly scans. Header `house, base, step, n, scans`; per item `"mkt;qty;minp"` |
| `vd["id:bkey"]` | Main-house variants, sparse daily `"day:lows:mkt:qty,..."`, last 30 days |
| `professions`, `recipes` | All 2,494 recipes: `name, prof, reagents{[id]=count}, taught{ids}, recipe, spell, product, qty, skill, yellow, grey` |

Not included, because they need one request per item (Umbral asks for whole-house requests instead):
- TSM `market`/`historical`
- Umbral's 7-day hourly backfill
- Variant history from before the feed started

## Running it without the tray app

`pricefeed.py` is standard library only and still reads its settings from environment variables (`PF_REGION`, `PF_SET`, `PF_FACTION`, `PF_DB`, `PF_OUT`, `PF_EXTRA_SKIP`, ...; see the top of the file), so `python pricefeed.py poll` works on any machine with Python 3. The homeserver container that used to run it this way (CT 103, with systemd units and a PC sync task) was removed on 2026-12-13; its last backup is `vzdump-lxc-103-2026_12_13-01_35_12.tar.zst` on the homeserver's `local` storage, and the deploy files are in git history before that date.

## Umbral Market terms

- Free and keyless, on one condition: show "Data by Umbral Market" with a link to https://umbralmarket.com/forever wherever the prices appear.
- Don't resell the data or republish it as a feed.
- The developer docs allow one request per house per hour. The site ToS (section 4) asks for written permission before any "automated bulk access". The feed makes about 600 tiny `/houses` checks a day (about 26 an hour, most of them in the minutes before a scan is due). For each new hourly scan it downloads 3 `/items` and 1 to 3 `/history`, about 5 MB gzipped, plus 1 `/recipes` a day.
