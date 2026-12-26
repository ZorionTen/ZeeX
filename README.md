# ZeeX

ZeeX is a Windows compatibility layer that runs the Xbox Series title's
x86-64 executable natively (no CPU emulation), with shader translation and
optimization plus a D3D12 host. It is a fork in the LarpCity / VIctory lineage.

**This repository contains no game files, code or assets.** You need your own
copy of the game. ZeeX is not affiliated with or endorsed by the game's
developer or publisher.

**Official way to use ZeeX:** install and launch it through the
[**ZeeX Launcher**](https://github.com/ZorionTen/ZeeX-Launcher) (download the
latest build from its [releases](https://github.com/ZorionTen/ZeeX-Launcher/releases)).
The launcher is the supported path for setup, settings and Play; direct
`PLAY - keep saves.cmd` runs are for development/fallback.

## Links

| What | Where |
|---|---|
| Engine source and releases | [github.com/ZorionTen/ZeeX](https://github.com/ZorionTen/ZeeX) |
| Engine mirror | [git.gtahub.st/zorionten/ZeeX](https://git.gtahub.st/zorionten/ZeeX) |
| Launcher source | [github.com/ZorionTen/ZeeX-Launcher](https://github.com/ZorionTen/ZeeX-Launcher) |
| Launcher releases | [ZeeX-Launcher releases](https://github.com/ZorionTen/ZeeX-Launcher/releases) |

## Quick start

1. Download ZeeX Launcher from its releases (installer or portable) and point it
   at your game folder. The folder must contain `game_scarlett_master.exe`.
2. The engine lives at `<game>\zx\ZX.exe` and must stay in `zx\`: the game ships
   `msvcp140.dll` 14.29, which Windows would load ahead of the system runtime if
   the engine sat in the game root. See [docs/paths.md](docs/paths.md).
3. Keep the runtime folders `<game>\shader-replace` and `<game>\cache` in place.
4. Play through the launcher, or use `PLAY - keep saves.cmd` for normal play.
5. Safe Mode is explicit only: the launcher toggle under **Advanced → Startup**
   starts a conservative session and is never turned on automatically after a
   crash. Turn it off for normal play.

## Data and saves

| What | Where |
|---|---|
| Launcher state | `%LOCALAPPDATA%\darner\launcher.json` |
| Live engine data, settings and saves | `%LOCALAPPDATA%\larp\data\7952987A` |
| Logs | `%LOCALAPPDATA%\larp\logs` |

Never treat benchmark or test data as live saves. See
[docs/paths.md](docs/paths.md) for the full path reference.

## Build and deploy

Requirements: Windows 10/11 x64, the Rust toolchain pinned in
[rust-toolchain.toml](rust-toolchain.toml), Visual Studio 2022 C++ Build Tools,
and the Windows SDK (including `dxc.exe`).

```powershell
cargo test --workspace
cargo build --release -p larp
```

Repository scripts wrap build and deployment:

- `scripts/zx-build.sh` — release build (halves jobs while a game run is active).
- `scripts/zx-deploy.sh` — installs `target\release\larp.exe` as
  `<game>\zx\ZX.exe` (stages `zx\ZX-pending.exe` if a run is active).

For environment switches and deployment details, see
[docs/upstream-larp/environment-variables.md](docs/upstream-larp/environment-variables.md)
and [docs/paths.md](docs/paths.md).

## Documentation

| Guide | Covers |
|---|---|
| [docs/paths.md](docs/paths.md) | Repository, game, engine, launcher, data and log paths |
| [docs/upstream-larp/environment-variables.md](docs/upstream-larp/environment-variables.md) | CLI and `LARP_*` environment variables |
| [docs/controls.example.ini](docs/controls.example.ini) | Example controls/bindings configuration |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Troubleshooting and crash diagnostics |
| [docs/architecture.md](docs/architecture.md) | Architecture overview |

## Credits and license

ZeeX builds on upstream foundations: CNF's `larp`, VIctory, Darner, VODKA, XCL,
LarpCity and contributors. Full history and credit lists are preserved in
[README.larpcity.md](README.larpcity.md), [README.darner.md](README.darner.md)
and [README.larp.md](README.larp.md).

Licensed under **GPL-3.0-or-later**. See [LICENSE](LICENSE).
