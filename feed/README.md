# PriceHistory price feed

Fetches WoW: Forever auction prices from Umbral Market on the homeserver, then copies them into the addon on this PC.

The same engine also runs on the PC alone, as the tray app in `app/` (see `app/README.md`). Run only one of the two.

```
Umbral Market API ◄─(poll 1-5 min)──── CT 103 "pricefeed" (192.168.1.13)
  /houses  (~1 kB: newest scan time)  pricefeed.py poll: only when a new scan is published →
  /items   x3 (latest scan, hourly)   fetch → SQLite (keeps history past Umbral's 90 days)
  /history x3 (Horde hourly, others 3 h), /recipes (daily)
                                    → /srv/pricefeed/Data.lua + DataExtra.lua + status.json
                                    → python http.server :8080 (LAN only)
                                          │
PC: Sync-PriceFeed.ps1 (every 2 min)    ◄─┘  → AddOns\PriceHistory\Data.lua + DataExtra.lua → /reload
```

The feed covers the three auction houses of EU set A (PvP): Alliance 110, Horde 113 (the main house) and Blackwater 116. To follow a different ruleset or main house, change `/etc/pricefeed.env`.

## Timing

1. Blizzard publishes each auction house about once an hour, at a minute that drifts (lately around :33 to :38 UTC). The scan is labelled with the hour it belongs to.
2. Umbral checks Blizzard every 5 min and stores the scan when it changes. `/houses` gives the scan hour as `updated` and when Umbral stored it as `scanned`. It caches `/houses` for 60 s and `/history` for up to 15 min.
3. The timer runs `pricefeed.py poll` every minute, and poll asks `/houses` only when it is due: every 5 min, and every minute from 15 min before the next scan is expected (Umbral's `scanned` + 1 h) until it arrives or is 30 min late. When `/houses` reports a newer scan, the engine fetches it and renders. If an answer still serves the older scan, poll fetches only what is behind, 2 min later.
4. The PC checks `status.json` every 2 min and downloads `Data.lua` only when `rendered` changes.

New prices usually reach the addon folder 1 to 4 min after Umbral stores them, about 35 to 45 min after the scan hour. WoW only loads them on `/reload` or relog.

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
| `hourly` | Main house, last 48 h from our own hourly scans. Header `house, base, step, n, scans`; per item `"mkt;qty;minp"` |
| `vd["id:bkey"]` | Main-house variants, sparse daily `"day:lows:mkt:qty,..."`, last 30 days |
| `professions`, `recipes` | All 2,494 recipes: `name, prof, reagents{[id]=count}, taught{ids}, recipe, spell, product, qty, skill, yellow, grey` |

Not included, because they need one request per item (Umbral asks for whole-house requests instead):
- TSM `market`/`historical`
- Umbral's 7-day hourly backfill
- Variant history from before the feed started

## Files

| File | Where it goes |
| --- | --- |
| `pricefeed.py` | `/opt/pricefeed/` on the container |
| `deploy/pricefeed.env` | `/etc/pricefeed.env` |
| `deploy/*.service`, `deploy/*.timer` | `/etc/systemd/system/` |
| `deploy/install.sh` | Run once as root on the container; it installs all of the above |
| `Sync-PriceFeed.ps1` | Downloads both Lua files and replaces them together. Copied to `C:\Users\Alexander\PriceFeed\`. The Task Scheduler entry "PriceHistory feed sync" runs it every 2 minutes and at logon. It logs updates and failures to `sync.log` next to itself, keeps the last rendered stamp in `last-rendered.txt`, and the original `Data.lua` is saved as `Data.lua.bak` in the addon folder |

## Umbral Market terms

- Free and keyless, on one condition: show "Data by Umbral Market" with a link to https://umbralmarket.com/forever wherever the prices appear.
- Don't resell the data or republish it as a feed.
- The developer docs allow one request per house per hour. The site ToS (section 4) asks for written permission before any "automated bulk access". The feed makes about 600 tiny `/houses` checks a day (about 26 an hour, most of them in the minutes before a scan is due). For each new hourly scan it downloads 3 `/items` and 1 to 3 `/history`, about 5 MB gzipped, plus 1 `/recipes` a day.
