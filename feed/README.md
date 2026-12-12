# PriceHistory price feed

Fetches WoW: Forever auction prices from Umbral Market on the homeserver, then copies them into the addon on this PC.

```
Umbral Market API ◄─(poll every 5 min)── CT 103 "pricefeed" (192.168.1.13)
  /houses  (~1 kB: newest scan time)  pricefeed.py poll: only when a new scan is published →
  /history?region=eu&house=113        fetch → SQLite (keeps history past Umbral's 90 days)
  /items  (names, once a day)       → /srv/pricefeed/Data.lua + status.json
                                    → python http.server :8080 (LAN only)
                                          │
PC: Sync-PriceFeed.ps1 (every 2 min)    ◄─┘  → AddOns\PriceHistory\Data.lua → /reload in game
```

The followed house is EU, set A (PvP), Horde. To follow a different house, change `/etc/pricefeed.env`.

## Timing

1. Blizzard publishes each auction house hourly, on the hour (UTC).
2. Umbral reads it around :37 and caches `/history` for up to 15 min.
3. `pricefeed.py poll` checks `/houses` every 5 min. When it reports a newer scan, the engine fetches the history and renders. If `/history` still serves the older scan, the next poll tries again.
4. The PC checks `status.json` every 2 min and downloads `Data.lua` only when `rendered` changes.

New prices usually reach the addon folder 40 to 60 min after each hour. WoW only loads them on `/reload` or relog.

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

## Files

| File | Where it goes |
| --- | --- |
| `pricefeed.py` | `/opt/pricefeed/` on the container |
| `deploy/pricefeed.env` | `/etc/pricefeed.env` |
| `deploy/*.service`, `deploy/*.timer` | `/etc/systemd/system/` |
| `deploy/install.sh` | Run once as root on the container; it installs all of the above |
| `Sync-PriceFeed.ps1` | Copied to `C:\Users\Alexander\PriceFeed\`. The Task Scheduler entry "PriceHistory feed sync" runs it every 2 minutes and at logon. It logs updates and failures to `sync.log` next to itself, keeps the last rendered stamp in `last-rendered.txt`, and the original `Data.lua` is saved as `Data.lua.bak` in the addon folder |

## Umbral Market terms

- Free and keyless, on one condition: show "Data by Umbral Market" with a link to https://umbralmarket.com/forever wherever the prices appear.
- Don't resell the data or republish it as a feed.
- The developer docs allow one request per house per hour. The site ToS (section 4) asks for written permission before any "automated bulk access". The feed makes about 290 tiny `/houses` checks a day, 24 to 48 `/history` downloads, and one `/items` download.
