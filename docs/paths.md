# The paths, in one place

Stop searching for these. `source scripts/zx-paths.sh` in a shell and use the
variables (`$GAME`, `$LARP_HOME`, `$ATLAS`, `$LARP_EXE`, …).

## Repositories

| what | path |
|---|---|
| engine source | `/mnt/d/Projects/ZeeX` (Windows `D:\Projects\ZeeX`), branch `main` — the larpcity tree at `9b3d8db` (the 55.0 ms build). `main-darner` is the **previous** tree (larpcity `5807999`, the 55.5 ms build) — its name says Darner but its contents are the older larp; the Darner engine itself is the tag `darner-final` |
| launcher source | `/mnt/d/Projects/ZeeX-Launcher` (Windows `D:\Projects\ZeeX-Launcher`) |
| upstream clone (read-only reference) | `/tmp/opencode/dn` (Gitea `git.gtahub.st/TrustNo1/Darner`) |
| other fork clone (read-only) | `/tmp/opencode/larp` (`github.com/gamingwithhomie/larp`) |

## Game

| what | path |
|---|---|
| game folder | `/mnt/d/Installed_Games/GTA6/GTA6.Xbox.v1.0.2.1-CYBERLEEK` |
| the game itself | `<game>\game_scarlett_master.exe` |
| our engine (deployed) | `<game>\zx\ZX.exe` (= `target\release\larp.exe`) — in its own folder because the game's `msvcp140.dll` is 14.29 and kills any exe loaded beside it (see below) |
| pending/deployed build | `<game>\zx\ZX-pending.exe`, `<game>\zx\ZX.exe.bak` |
| Darner build (rollback, `darner-final` tag) | `<game>\ZX-darner-final.exe` |
| previous-tree build (rollback) | `<game>\ZX-darner-final.exe` |
| launcher (portable) | `<game>\ZLauncher.exe` |
| launcher (installer) | `<game>\ZeeX-Launcher-Setup-*.exe` (latest release) |
| editable launcher layout | `<game>\layout.json` |
| bench launcher (mirrors golden) | `<game>\ZZZ - play.cmd` |
| normal play launcher | `<game>\PLAY - keep saves.cmd` |
| manual trial launcher | `<game>\TEST - zx.cmd` |

**Why the engine sits in `<game>\zx\`:** the game ships `msvcp140.dll` 14.29 and
Windows resolves a DLL from the exe's own folder before System32, so an engine in
the game root loads 14.29 and crashes at `MSVCP140.dll+0x12f70` (`0xc0000005`) in
larp's D3D12MA on the first frames. From `zx\` there is no `msvcp140.dll` beside
it, so System32's 14.51 — the runtime the eval ran on — is used. Never copy an
MSVC runtime into the game folder; keep the engine in `zx\`. The working
directory stays the game folder (the launchers `cd /d "%~dp0"`, pass the title
path, and `data.rpf` is found from it).

## Our data (`%LOCALAPPDATA%\larp`)

larp's `LARP_CACHE_DIR` / `LARP_DATA_DIR` default to `cache\` / `data\` under
this home; the launchers set no home variable. The golden saves are still under
`victory` (below).

| what | path |
|---|---|
| home | `%LOCALAPPDATA%\larp` = `/mnt/c/Users/ZorionTen/AppData/Local/larp` |
| settings file (panel + F1 share it) | `<home>\data\<title id>\settings.ini` (`...\data\7952987A\settings.ini`) |
| saves | `<home>\data\7952987A\saves` |
| per-title storage | `<home>\data\7952987A\storage` |
| shader/pipeline/dstorage cache | `<home>\cache` (pipelines, shaders, dstorage) |
| play logs | `<home>\logs\larp-play-*.log` (`larp-play-current.log` is the latest) |
| crash log | `<home>\data\7952987A\crashes.log` |
| replacement shaders the tree loads | `<home>\bin\shader-replace` |
| DLSS/FSR files the launcher names | `%LOCALAPPDATA%\victory\nvidia-sdk` (`LARP_DLSS_PATH` = `...\victory\nvidia-sdk\Streamline\bin\x64`) |
| the build that deploys as `zx\ZX.exe` | `/mnt/d/Projects/ZeeX/target/release/larp.exe` |
| the Darner tree's home (rollback build only) | `%LOCALAPPDATA%\darner` |

## Golden saves and old data

| what | path |
|---|---|
| golden save tree (bench mirrors it) | `%LOCALAPPDATA%\victory\save-golden` |
| the player's own snapshots (owner only) | `%LOCALAPPDATA%\victory\save-safe\<UTC timestamp>\` |
| its backup before the 2026-12-06 capture | `...\victory\save-golden.prev-20261206` |
| the old victory home (pre-rebase) | `%LOCALAPPDATA%\victory` — still holds the golden saves, the prompt atlas and the DLSS models the launcher names |
| bench picture (gate compares it) | `/mnt/d/Projects/ZeeX/scripts/zx-bench-picture.txt` |
| reviewer stamp | `/tmp/opencode/zx/review-stamp` |

## Prompt atlas

| what | path |
|---|---|
| generator | `/mnt/d/Projects/ZeeX/tools/gfx_input_icons.py` |
| font | `/mnt/d/Projects/ZeeX/BarlowCondensed-SemiBold.ttf` |
| bindings (labels come from here) | `/mnt/c/Users/ZorionTen/AppData/Local/darner/bindings.ini` |
| deployed atlas (the game reads this) | `%LOCALAPPDATA%\victory\input_icons_kbm.gfx` |
| older variants | `...\input_icons_kbm.prev.gfx`, `...\.kbdonly.gfx`, `...\.bothwide-prev.gfx` |
| build command | `python3 -I tools/gfx_input_icons.py <game>/data.rpf <out>.gfx --font BarlowCondensed-SemiBold.ttf --bindings <bindings> --sheet` |
| player's design sheet | `/mnt/x/zx-prompts/sheet-custom-FULL.png` |
| extracted icons, previews, scripts | `/mnt/x/zx-prompts/` (`buttons.tsv`, `current/`, `custom/`, `make_custom*.py`) |
| latest atlas + previews | `/tmp/opencode/atlas-preview/` (`sheet.gfx`, `sheet.png`, `sheet-strip.png`) |

## Scripts that matter

| what | path |
|---|---|
| build (halves jobs while a run is up) | `/mnt/d/Projects/ZeeX/scripts/zx-build.sh` |
| deploy (stages `zx\ZX-pending.exe` if running) | `/mnt/d/Projects/ZeeX/scripts/zx-deploy.sh` |
| pre-run gate + reviewer stamp | `/mnt/d/Projects/ZeeX/scripts/zx-arm-check.sh` (`stamp`) |
| log miner (all metrics) | `/mnt/d/Projects/ZeeX/scripts/zx-perf-mine.sh` |
| one-lap A/B harness | `/mnt/d/Projects/ZeeX/scripts/zx-ab.sh <candidate>` |
| golden save capture/restore | `/mnt/d/Projects/ZeeX/scripts/zx-save-reset.sh capture\|restore` |
| the player's own save snapshots | `/mnt/d/Projects/ZeeX/scripts/zx-save-safe.sh save\|restore [name]\|list\|status` |
| shader diff helper | `/mnt/d/Projects/ZeeX/scripts/zx-shader-diff.sh` |
| shader parts | `/mnt/d/Projects/ZeeX/tools/zx_shader_parts.py` |
| launcher build | `/mnt/d/Projects/ZeeX-Launcher/package.json` (`npm run dist`) |

## Releases and web

| what | where |
|---|---|
| engine repo / releases | `ZorionTen/ZeeX` — `https://github.com/ZorionTen/ZeeX/releases` |
| launcher repo / releases | `ZorionTen/ZeeX-Launcher` — `https://github.com/ZorionTen/ZeeX-Launcher/releases` |
| latest engine release | `ZX.exe` on the latest release (no version pinned here) |
| latest launcher release | latest release (installer + portable) |
| PortWatch stats (CNF) | `https://portwatch-vi.xyz/lab/#stats/cnf` (API `https://portwatch-vi.xyz/api/lab/stats/cnf`) |
| upstream (read-only) | `https://git.gtahub.st/TrustNo1/Darner` |
| other fork (read-only) | `https://github.com/gamingwithhomie/larp` |

## Machine

| what | value |
|---|---|
| GPU | RTX 3060 12 GB, driver 610.88, BAR1 16 384 MiB (ReBAR on) |
| CPU | Ryzen 7 9700X |
| RAM | 32 GB, XMP 5200 MT/s |
| panel | 1080p |