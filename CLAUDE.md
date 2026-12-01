# Pachinko Descent

Godot 4.7.2, GDScript only, Compatibility renderer (the web export is the product).
`web/` is a Cloudflare Worker (static assets + D1 ingest) deployed to pachinko.twinspear.com.
The GitHub repo is `theoestudio/pachinko-descent` (renamed from `space-invaders` on 2026-11-29);
the 2016 version is tag `v0-web-classic`, served from the `github.io` branch.

## Rules for changes

- `scripts/core/` is pure data and must stay deterministic: the daily run relies on the
  same seed producing the same board, formations and reel draws on every platform.
  Use the Sim's own RandomNumberGenerators, never the global `randi()`.
- Balance lives in `scripts/core/tune.gd`. After changing it, run `make selfplay` and
  compare the cash-out table (survival and mean payout per wave) with the previous one.
- Telemetry rows must stay unlinkable: no ids, timestamps or seeds. The Worker rejects
  any payload shape it does not expect (`web/src/run_row.ts`); its key list must match
  `Telemetry.row()` and `ROW_KEYS` in `tests/run_tests.gd`.
- The leaderboard (`web/src/board.ts`) is anonymous: it serves back only payouts and waves,
  and a run learns its own rank only in the reply to the row it sent.
- "More from Twinspear" (`scripts/core/more_games.gd`) reads the blog's games list,
  `https://nathanielinman.com/games/index.json` (from `data/games.yaml` in ~/Sites/blog),
  with `data/more_games.json` as the bundled fallback. Its click row is exactly
  `{to, where}`: `web/src/promo.ts`, `Telemetry.promo_row()` and `PROMO_KEYS` in
  `tests/run_tests.gd` must agree, and it stays unlinkable like the run rows. The
  `promo` table is migration 0003 (`npm run db:migrate`).
- Long audio (music, ambience beds, room tone, loop layers) is served by the site and
  fetched when it is about to play, never packed into the .pck: beds go in `web/ambient`
  as `<name>.<10-hex sha256>.ogg`, listed per set in `data/ambient.json` and played with
  `Sfx.ambient(set)` (music: `web/music` + `data/music.json`). Only one-shot effects sit
  in `assets/audio`, and `make test` fails on packed audio over 6 s.
- Verify visuals with `make shots` / `make shots-wide` (virtual display, opens no
  window), not by launching the game on the desktop.
- Use the standard `godot` binary, not `godot-mono`.

## Deploy

`make deploy` (tests, export, stage, `wrangler deploy` via broker). The wasm is
stored gzipped because it is over the 25 MiB per-asset limit; the Worker serves it
with `Content-Encoding: gzip`. Check after a deploy:

```bash
curl -sI https://pachinko.twinspear.com/ | head -1                 # 200
curl -s -H "Accept-Encoding: gzip" -D - -o /dev/null https://pachinko.twinspear.com/index.wasm | grep -i encod # gzip (a GET: HEAD omits it; without the header Cloudflare unzips it)
```

pachinko.twinspear.com must stay in the twinspear.com zone's redirect-rule exclusion
set, or it 301s to nathanielinman.com. The studio dashboard (internal.twinspear.com,
repo twinspear-internal) reads the `pachinko` D1 database directly for its panel.
