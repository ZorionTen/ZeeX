# Performance history

One row per measurement that matters, newest last. The `config` column matters:
the scene size changed on 2026-12-06 (360p → 720p), so compare rows **within a
config**, not across it. The table is plain Markdown on purpose — a site can parse
it as-is; a JSON mirror of the same rows follows at the end.

Rig: RTX 3060 12 GB (driver 610.88, ReBAR on from 2026-12-05), Ryzen 7 9700X,
32 GB @ 5200, 1080p panel. Method: fixed route (Home → across the ocean and
back), 2 laps, gameplay ticks only (draws ≥ 1000), medians from the 5 s frame
lines. `prep`, `copies`, `copy-back`, `gpu` are the per-frame medians from the
same lines.

## How much a row means

Repeat runs of the same build on the same day differ by **up to ~1.5 ms**: on
2026-12-08 the default measured 55.2 in the early evening, 55.5 an hour earlier
and 56.9 an hour later with nothing changed, and the morning copy of the same
build read 59.4. The card's clock and the box's background state move the median
by ~3 % either way.

So: a change has to beat ~2 ms to be worth a row, and A/B candidates are only
comparable to a **control run in the same session** (`scripts/zx-ab.sh control`
pins the default and changes nothing). Three candidates measured that evening —
4 pipeline workers, 8 recording threads, 6 streaming workers — all landed within
±1 ms of the control, i.e. no effect.

| date | build | config | median ms | fps | p90 ms | p99 ms | draws | prep ms | copies ms | copies MB | copy-back ms | gpu ms | note |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 2026-12-04 | victory (pre-rebase) | S / 1080p out / DLSS ultra perf / 30 / FG off | 77.4 | 12.9 | 108.2 | 285.0 | 5779 | 61.2 | 31.4 | 60.3 | 23.5 | 4.0 | the old tree, copies dominate |
| 2026-12-05 | darner, no ReBAR | S / 1080p / DLSS ultra perf / 30 / off | 69.3 | 14.4 | 85.2 | 176.1 | 7126 | 45.7 | 16.8 | 53.3 | 14.6 | 1.1 | announcement of the rebase; BAR 256 MiB |
| 2026-12-05 | darner, ReBAR | S / 1080p / DLSS ultra perf / 30 / off | 61.9 | 16.2 | 70.8 | 104.5 | 7290 | 26.8 | 10.9 | 38.4 | 9.0 | 7.9 | ReBAR + heap twin: the copy wall halves |
| 2026-12-06 | darner, ReBAR | S / 1080p / DLSS quality / 30 / off (720p scene) | 70.0 | 14.3 | 84.3 | 112.7 | 7193 | 33.0 | 6.7 | 43.4 | 9.6 | 9.7 | 4× the pixels costs ~11–20 % |
| 2026-12-07 | larp eval | S / 1080p / DLSS quality / 30 / off (720p scene) | 58.3 | 17.1 | 69.3 | 83.2 | 7223 | 7.2 | 0.1 | 0.3 | 0.1 | 1.3 | heapfeed/UMA: copies gone |
| 2026-12-08 | larp promoted | S / 1080p / DLSS quality / 30 / off (720p scene) | 59.4 | 16.8 | 64.8 | 77.5 | 6995 | 8.6 | 0.1 | 0.3 | 0.1 | 1.3 | shipped paths, fullscreen, clean 2 laps |

## What changed, and what it bought

| date | change | effect |
|---|---|---|
| 2026-12-05 | Resizable BAR + Above 4G on | 69.3 → 61.9 ms, p99 176 → 104 |
| 2026-12-06 | 360p → 720p scene (fidelity) | +11–20 % frame time for 4× the pixels; the card becomes the busiest part |
| 2026-12-07 | re-base onto larp (heapfeed, sparse, texheap, new present path) | 70.0 → 58.3 ms at the same picture; copies 6.7 → 0.1 ms, copy-back 9.6 → 0.1 |
| 2026-12-08 | promotion cleaned (no skip list, fullscreen, GPU profile) | holds at 59.4 ms; missing textures gone with the skip list |

## Adding a row

Run the fixed route, then:

```sh
source scripts/zx-paths.sh
scripts/zx-perf-log.py "$(ls -t $LOGS/larp-play-*.log | head -1)" \
  --build "larp promoted" --label shipped \
  --config "S/1080p/quality/30/fg0 (720p scene)" --note "shipped paths, fullscreen" \
  [--change "what changed" --effect "what it bought"]
```

The logger refuses a run that is not the measurement picture: it reads the
log's `launch` line and compares it with `scripts/zx-bench-picture.txt` (the
Series S scene, DLSS quality, frame generation off, sharpening as the file says),
and writes nothing when they differ — so a session played on other settings can
never reach this table or the site's JSON. `--allow-any-config` is the deliberate
exception.

It writes the row above the marker in this file, the same row into the site's
`docs/perf-data.json` (in the launcher repo, `$ZEEX_LAUNCHER_REPO` or the sibling
`ZeeX-Launcher`), and prints both. Keep the `config` description exact; a row
without its config cannot be compared to anything. One run writes both files —
a row in one and not the other is a bug.

| 2026-12-08 | larp promoted | S/1080p/quality/30/fg0 (720p scene) | 55.5 | 18.0 | 63.7 | 69.8 | 6738 | 7.4 | 0.1 | 0.3 | 0.1 | 1.1 | second clean 2 laps, same binary; draws 3.7 % lower |

| 2026-12-09 | larp 9b3d8db | S/1080p/quality/30/fg0 (720p scene) | 55.0 | 18.2 | 61.3 | 65.2 | 7077 | 7.4 | 0.1 | 0.3 | 0.1 | 0.4 | 216 upstream commits re-imported: submission + state dedupe, SSR shader fix |

| 2026-12-09 | larp v1.3.0 | S/1080p/quality/30/fg0 (720p scene) | 54.5 | 18.3 | 60.1 | 67.6 | 6816 | 6.8 | 0.1 | 0.3 | 0.1 | 0.2 | v1.3.0; first start retranslated everything: 29 min to the world |

| 2026-12-13 | larp main 49df53a | S/1080p/quality/30/fg0 (720p scene) | 47.5 | 21.1 | 52.2 | 55.1 | 7451 | 5.9 | 0.1 | 0.3 | 0.1 | 0.0 | 4-day upstream sync: BCPack AVX2 decode, dstorage lengths, prompt live switching |

| 2026-12-14 | 2026.12.14.01 | Series S, 1080p, DLSS quality, 30 cap, FG off | 46.0 | 21.7 | 51.6 | 56.8 | 7217 | 5.6 | 0.1 | 0.3 | 0.1 | 0.1 | staged views retired when their object is invalidated (the destroyed-descriptor fix); parity with the review-pass build, not a gain |

<!-- rows added by scripts/zx-perf-log.py go above this line -->

## JSON mirror

```json
[
  {"date":"2026-12-04","build":"victory","config":"S/1080p/ultraperf/30/fg0","median_ms":77.4,"fps":12.9,"p90_ms":108.2,"p99_ms":285.0,"draws":5779,"prep_ms":61.2,"copies_ms":31.4,"copies_mb":60.3,"copyback_ms":23.5,"gpu_ms":4.0},
  {"date":"2026-12-05","build":"darner-norebar","config":"S/1080p/ultraperf/30/fg0","median_ms":69.3,"fps":14.4,"p90_ms":85.2,"p99_ms":176.1,"draws":7126,"prep_ms":45.7,"copies_ms":16.8,"copies_mb":53.3,"copyback_ms":14.6,"gpu_ms":1.1},
  {"date":"2026-12-05","build":"darner-rebar","config":"S/1080p/ultraperf/30/fg0","median_ms":61.9,"fps":16.2,"p90_ms":70.8,"p99_ms":104.5,"draws":7290,"prep_ms":26.8,"copies_ms":10.9,"copies_mb":38.4,"copyback_ms":9.0,"gpu_ms":7.9},
  {"date":"2026-12-06","build":"darner-rebar-720p","config":"S/1080p/quality/30/fg0","median_ms":70.0,"fps":14.3,"p90_ms":84.3,"p99_ms":112.7,"draws":7193,"prep_ms":33.0,"copies_ms":6.7,"copies_mb":43.4,"copyback_ms":9.6,"gpu_ms":9.7},
  {"date":"2026-12-07","build":"larp-eval","config":"S/1080p/quality/30/fg0","median_ms":58.3,"fps":17.1,"p90_ms":69.3,"p99_ms":83.2,"draws":7223,"prep_ms":7.2,"copies_ms":0.1,"copies_mb":0.3,"copyback_ms":0.1,"gpu_ms":1.3},
  {"date":"2026-12-08","build":"larp-promoted","config":"S/1080p/quality/30/fg0","median_ms":59.4,"fps":16.8,"p90_ms":64.8,"p99_ms":77.5,"draws":6995,"prep_ms":8.6,"copies_ms":0.1,"copies_mb":0.3,"copyback_ms":0.1,"gpu_ms":1.3},
  {"date": "2026-12-08", "build": "larp promoted", "config": "S/1080p/quality/30/fg0", "median_ms": 55.5, "fps": 18.0, "p90_ms": 63.7, "p99_ms": 69.8, "draws": 6738, "prep_ms": 7.4, "copies_ms": 0.1, "copies_mb": 0.3, "copyback_ms": 0.1, "gpu_ms": 1.1},
  {"date": "2026-12-09", "build": "larp 9b3d8db", "config": "S/1080p/quality/30/fg0", "median_ms": 55.0, "fps": 18.2, "p90_ms": 61.3, "p99_ms": 65.2, "draws": 7077, "prep_ms": 7.4, "copies_ms": 0.1, "copies_mb": 0.3, "copyback_ms": 0.1, "gpu_ms": 0.4},
  {"date": "2026-12-09", "build": "larp v1.3.0", "config": "S/1080p/quality/30/fg0", "median_ms": 54.5, "fps": 18.3, "p90_ms": 60.1, "p99_ms": 67.6, "draws": 6816, "prep_ms": 6.8, "copies_ms": 0.1, "copies_mb": 0.3, "copyback_ms": 0.1, "gpu_ms": 0.2},
  {"date": "2026-12-13", "build": "larp main 49df53a", "config": "S/1080p/quality/30/fg0", "median_ms": 47.5, "fps": 21.1, "p90_ms": 52.2, "p99_ms": 55.1, "draws": 7451, "prep_ms": 5.9, "copies_ms": 0.1, "copies_mb": 0.3, "copyback_ms": 0.1, "gpu_ms": 0.0},
  {"date": "2026-12-14", "build": "2026.12.14.01", "config": "Series S, 1080p, DLSS quality, 30 cap, FG off", "median_ms": 46.0, "fps": 21.7, "p90_ms": 51.6, "p99_ms": 56.8, "draws": 7217, "prep_ms": 5.6, "copies_ms": 0.1, "copies_mb": 0.3, "copyback_ms": 0.1, "gpu_ms": 0.1}
]
```
