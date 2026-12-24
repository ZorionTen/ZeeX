# Plan — bringing VODKA's DXIL optimizer into ZeeX

Goal: close the GPU gap measured on the RTX 3060 at the bench picture
(Series S, 1920x1080 output, DLSS Quality 1280x720, 30 cap, FG off, ~7 200
draws): **ZeeX 45.8 ms median / 42.2 ms graphics queue vs VODKA 34.8 ms /
31.2 ms**. VODKA's own changelog attributes a large part of that to its
translator optimizer (Sprints 1–8: strips >28 000 static DXIL instructions).
Target: a clean picture at **≤33.3 ms** median (solid 30), or the largest
clean subset the optimizer can give.

> **Status 2026-12-24 — optimizer port completed; ghosting paused.**
> The full VODKA default mask is now in source: `ALL` exact module passes plus
> `FAST_MUL_LEGACY`, `FAST_FP` and `CLASS_CONE_MUL` on non-AMD hosts; AMD
> defaults to exact passes and opts fast-math in with `LARP_AMD_FAST_FP=1`.
> Missing lower hooks are ported (`legacy_product`/`legacy_mul`, float-class
> lowering and `note_class_*`, fast-fp lowering shortcuts). VODKA 0.9.2
> gtahub updates were reviewed and the applicable generic optimizer pieces
> ported: derivative lane-dependence (`1b022a53`), AMD plain-branch rewrite
> across AMD shaders, and AMD shared-value placement (`values.rs`, plus
> `LARP_PLACE_VALUES`, RDNA2 host detection and `by_hash::local_lane_masks`).
> VODKA-fork-only pieces were not ported (`road_normal_gradients`, RR raw,
> promoted-CBV/lean HB0 changes, ping-pong exchange, ultrawide/RR rules).
> Visual cleanliness and two-lap performance of the new full default are
> **unverified**; ghosting is documented in `docs/optimizer-debug-status.md`
> and paused. The historical notes below describe the earlier bisect phase,
> not the current default.

## State at plan time (2026-12-19)

- Branch `vodka-opt` (uncommitted, in `/mnt/d/Projects/ZeeX`):
  - `larp-shader/src/emit/bitcode/opt.rs` is VODKA's (19 395 lines) plus
    `opt/amd_branches.rs` + `opt/guarded.rs`; old `opt/guarded_facts.rs`
    removed.
  - Glue ported so the tree compiles: `bitcode.rs` (+689: fields
    `fast_fp`, `pixel_stage`, `strict_outputs`, `whole_quad`,
    `class_products`, `class_inputs`, `abi_wide`, `gfx_reg`,
    `wave_uniform`, methods `f32_value`/range proofs/cone/`strict_fp_insts`),
    `emit/mod.rs` (+157: `shader_opt` masks `DEAD..DOM_LOADS`,
    `FAST_MUL_LEGACY`, `FAST_FP`, `CLASS_CONE_MUL`, parser, AMD defaults),
    `lower.rs` (+216: `env_switch_on`, `host_max_wave`, `host_is_amd`,
    `mark_whole_quad`), `shader.rs` (+24), `by_hash.rs` (+227:
    `OptProfile`/`PROFILES`, tag 18 in rules digest), `lib.rs`
    (`sources()`/`manifest_sources()`/`SWITCHES`), `larp-gpu/host.rs`
    (+2 `set_host_rx_9000`).
  - Working tree currently has the conservative test edit: default mask
    `bitcode::opt::ALL` without FAST bits and `guard_material_work` forced
    off.
  - `cargo test -p larp-shader`: 372 passed, 7 ignored; tests updated where
    new passes legitimately change instruction counts/goldens
    (`lower.rs` exact-count pins, `buffer_tests.rs` strict mask,
    `perf_parity.rs` 7/9 goldens).
- Two GPU tests, both **visually broken** (sparkling noise over the
  living-room character/materials):
  - `2026.12.19.01`: default mask incl. FAST_FP/FAST_MUL_LEGACY/CLASS_CONE_MUL
    and `guard_material_work` wave-skip on compute.
  - `2026.12.19.02`: exact module passes only (fast-math/class bits removed
    from default; `guard_material_work` disabled). Still broken → the fault
    is in the **exact passes or the lower/IR contract they assume**, not the
    optional fast/skip features.
- Also in `2026.12.19.02`: 40 `host pipeline: refused … 0x8007000E` (OOM)
  warnings for compute pipelines during the 2 s prewarm burst (0 in old
  builds); `dropped per frame: 0`. Watch during bisect.
- Reviewer findings open: `FAST_MUL_LEGACY` and `CLASS_CONE_MUL` are **dead
  bits** in our lower (VODKA's `legacy_mul`/float-class call sites not
  ported — need `note_class_product`/`note_class_input` hooks in our
  `lower.rs`); `perf_parity` goldens only prove self-consistency.
- Rollback state: `zx\ZX.exe` = 2026.12.14.01 (known good), `ZX.exe.bak`
  same; `shader-replace\` original 157 files; caches were rekeyed by the
  test builds (next launch of an old build retranslates once).
- Speed of iteration: any change to `shader_opt()` mask, sources or
  `SWITCHES` re-keys the shader cache; a partial retranslate per variant is
  needed before the room renders (minutes, not the full 30 min).

## Principles

1. **Never leave a broken build deployed.** Each test is a pending
   `ZX.exe`; on any artifact report, kill the game, roll `zx\ZX.exe` back
   to the escape copy, and record the mask as dirty.
2. **Mask bits, not rebuilds, are the bisect unit.** With the compiled
   `vodka-opt` binary, `LARP_SHADER_OPT=<n>` selects any subset of the new
   passes (parser masks to `all = bitcode::opt::ALL` in the test variant,
   which includes `FIRST=32`). No rebuild needed for isolation; rebuild
   only for fixes.
3. **Two independent gates per candidate**: visual (pixel-diffed
   screenshots of the living room character/materials + a short drive in
   the city) *and* measured (median of **≥2 laps** with card-times vs the
   45.8/42.2 baseline). Unit tests alone do not promote a pass to default.
4. **Our fork's features win.** Live-quad masking (`whole_quad`,
   `-mask` variants), split wave64 + LDS meetings, `by_hash` rules,
   `half_views`/`slot_views`, single-return, waterfall, mesh-edge flags
   must keep their behaviour; a VODKA pass that breaks them stays out or
   gets fixed to respect them.
5. **No new cmd files.** Arm `ZZZ - play.cmd` temporarily (backup
   `/tmp/opencode/ZZZ.play.cmd.orig`), restore it after each run; saves via
   `save-safe` before any restore; no edits to `launcher.json` behind the
   running launcher.
6. Keep `main` clean. Branch `vodka-opt` (or a fresh `optimizer-port` from
   `main`) holds everything; commit only after reviewer `SHIP`; deploy only
   tested builds.
7. **The agent cannot see the live game.** Every launch/screenshot/visual
   verdict is run by the user (or captured with the existing PowerShell
   screenshot script at a fixed angle); each test session is announced with
   exactly what to run, where to stand, and what to report. The plan's
   session count assumes that; the agent prepares/arms/parses/restores.

## Phase 0 — hygiene, static de-risk & tooling (1 day)

- WIP-commit the current `vodka-opt` state so bisect edits are clean;
  confirm the rollback copy of the known-good exe (`ZX.exe.bak`).
- **Cache-key verification first (before any bisect launch)**: confirm the
  shader-cache key includes `shader_opt()`'s mask value (read
  `larp-gpu/src/shader_cache.rs` + `larp-shader` sources list/`rules_for`
  digest), and that a mask change cannot reuse a stale translation. Test:
  a small translation/digest unit check or a launch log showing a
  different cache key between two masks. Fix if missing — Phase 1 depends
  on it.
- **Static de-risk — does the optimizer actually reduce instructions on
  our IR?** Add/compile a small offline `translate` example under our
  branch (no game needed): translate the dumped `.cdxil` shaders
  (`%GAME%\shaders-dump`, 3 753 files) with **old mask** and with
  **new mask**, and compare per-shader DXIL size and (if cheap, from
  DXIL/DXIL container) instruction counts. Deliverable: how many shaders
  shrink and by how much (% bytes/instructions), i.e. is VODKA's 28 000
  static-instruction claim realised on our tree before any visual
  bisect. Abort/redirect if it shrinks nothing.
- Bisect tooling (scripts outside the game folder; no new game cmds):
  - helper to set `LARP_SHADER_OPT=<mask>` + `LARP_CARD_TIMES=1` into
    `ZZZ - play.cmd` from the backup, restore after (checked with grep
    `LARP_CARD_TIMES` = 0);
  - optional distinct `LARP_CACHE_DIR=D:\Projects\zx-bisect-<mask>` per
    variant so translations can never mix (and first-run time is paid
    per variant);
  - screenshot script `D:\Projects\shot.ps1` (exists as `shot2.ps1`)
    saving to `D:\Projects\zx-bisect\<mask>-<view>.png`; fixed two views
    (living-room back view, room side view) + a city view, plus golden
    screenshots from the known-good build for diffing;
  - simple pixel-diff tool (Python/PIL or raw compare) reporting mean/
    max/p99 channel difference against the golden for each view —
    threshold to be set from two known-good runs (noise floor).
- Reproduce known-good baseline once if needed for goldens.
- Confirm explicit masks work in the test build: `LARP_SHADER_OPT=0`
  (all off) must be accepted and logged in the launch line; `=15583`
  (=MODULE) must reproduce the 19.02 artifacts behavior.

## Bisect results so far (2026-12-19/20)

Each mask ran on the 19.02 conservative test build (all masks accept any subset;
`LARP_CARD_TIMES=1` for measured rows). Clean rows are user-reported visually
clean; dirty rows were killed immediately and rolled back.

| test | mask | visual | median | GPU queue | notes |
|---|---:|---|---:|---:|---|
| T−1 | 0 | clean | 47.0 ms | 42.79 ms | baseline, 7 095 draws; glue/IR neutral |
| T0 | 95 | dirty (sparkles) | — | — | core six contains the fault |
| split | 31 | dirty (sparkles) | — | — | 7+24: fault in DEAD/FOLD/REUSE/FACTS/LOADS |
| split | 24 | clean | 44.0 ms | 40.69 ms | FACTS+LOADS clean, ~2 % cheaper/draw |
| split | 7 | dirty (sparkles) | — | — | fault in DEAD/FOLD/REUSE |
| T-REUSE | 4 | clean | 46.0 ms | 41.84 ms | REUSE alone neutral |
| T-DF | 3 | dirty (ghosting/dark) | — | — | fault in DEAD/FOLD |
| T-DEAD | 1 | clean | 46.2 ms | 43.15 ms | 6 788 draws; p90 51.6/p99 56.0; lap 2026-12-20 16:17–16:22 UTC |
| T-FOLD | 2 | dirty (ghosting) | — | — | confirmed `FOLD` alone; terminated and rolled back 2026-12-20 21:5x IST |

## Outcome of the FOLD bisect (2026-12-21, engine 2026.12.21.02/03)

- **`collapse_invariant_wave_waterfalls` is one miscompile.** With only
  that call removed from `opt.rs`, mask 2 gave a clean picture; the pass
  matched loops in 3 compute shaders of the dump. It is now kept out of
  `optimise` and exercised only by its unit tests.
- **A second defect appears when REUSE joins FOLD.** With collapse off:
  mask 3 (`DEAD|FOLD`) and mask 24 (`FACTS|LOADS`) render clean, but
  mask 7 (`DEAD|FOLD|REUSE`), 31, 95 and the old default `ALL` still
  sprinkle gold noise across the character/room. Mask 4 alone is clean;
  note mask 4 has no DEAD, so the DEAD-gated REUSE extras
  (`sink_and_rematerialize`, `relieve_pressure`, `sink_stage_inputs`,
  `local_inputs`) were never exercised by mask 4. The exact culprit
  between FOLD/REUSE interaction and those extras is still open.
- **Shipped default is the clean, fully blob-cached core:** `DEFAULT =
  DEAD | FOLD` (mask 3). Every one of the 84,833 warmed pipelines loaded
  from a blob on disk (`created_without_blob=0`), the harness screenshot
  at the fixed room view is clean (`D:\Projects\zx-final-mask3.png`, `zx-final-mask3-03.png`),
  and `cargo test -p larp-shader` passes. All other passes (and the fast
  bits) stay opt-in through `LARP_SHADER_OPT`; `LARP_AMD_FAST_FP=1`
  still opts the full AMD set in.
- **2026-12-21/22 — global regression under mask 3:** the default
  `DEAD | FOLD` test build (`2026.12.21.03`) ghosted throughout the interior
  as well as exterior water/boat views; manual play on 2026-12-22 showed
  character/wall ghosting everywhere, not only at the boat. The fixed room
  harness screenshot was not sufficient to catch this. Mask 3 is not viable;
  the 2026.12.21.03 build was rolled back and `zx\ZX.exe` again holds the
  proven 2026.12.14.01 engine (`zx\ZX.exe.bak` keeps the optimizer test build).
  Dec 19–21 pipeline blobs were pruned from D:, so any fresh optimizer-mask run
  is cold-compile heavy; do not deploy a new default until the pipeline cache is
  warmed and exterior/boat views are pixel-checked.
- **Next:** isolate which REUSE×FOLD path or DEAD-gated REUSE extra
  breaks the room, fix it so the full module set can return to the
  default, and then run the two-lap measurement against the 45.8 ms
  baseline. Untested default changes re-key the shader cache and need
  fresh pipeline blobs (about 4 GB per full generation; D: cache was
  trimmed of ~23 GB of stale shader translations to make room).

Next after mask 1 verdict: fix/disable the culprit pass, then re-test the
remaining clean passes together, followed by the new passes (INT_RANGE, IDIOMS,
GUARDS, WIDE, DOM_LOADS) and FAST bits. Cache key includes the mask; each
variant's prewarm is one-time (mask 1 cache warm).

## Phase 1 — bisect the exact passes (1–2 days, ~10–12 short sessions, user-run; batch T8 env switches where possible)

New bit meanings: DEAD 1, FOLD 2, REUSE 4, FACTS 8, LOADS 16, FIRST 32,
FIXED 64, INT_RANGE 128, IDIOMS 1024, GUARDS 2048, WIDE 4096,
DOM_LOADS 8192; MODULE = 15583.

| test | mask | purpose |
|---|---:|---|
| T−1 | 0 | **true neutral control**: all VODKA module passes off — only the glue/IR/option changes remain; must be clean to trust any later row |
| T0 | 95 | DEAD|FOLD|REUSE|FACTS|LOADS|FIXED (the old-style set); if T−1 is clean but T0 dirty → one of these 6 passes is the fault, split them individually (1/2/4/8/16/64) |
| T1 | 223 (+INT_RANGE) | isolate range/cast pass |
| T2 | 1119 (+IDIOMS) | isolate idiom peepholes — *gated on class hooks* (see Phase 2); a clean result here is "clean but possibly inert" and must be re-tested after hooks are ported |
| T3 | 2143 (+GUARDS) | isolate redundant-select guarding |
| T4 | 4191 (+WIDE) | isolate raw-load widening |
| T5 | 8287 (+DOM_LOADS) | isolate cross-block load reuse |
| T6 | 127 (95+FIRST) and 15615 (MODULE\|FIRST = ALL) | `FIRST=32` (first-lane lowering bit, not a module pass): isolate it on T0 and with every module pass; state whether FIRST ships in the default mask |
| T7 | T_all_clean (union of clean bits) | combined re-test, explicitly includes internal combination conditions (e.g. opt.rs `passes & (MODULE & !DEAD & !WIDE) != 0`); verify the combination, not just single bits |
| T8 | T_all_clean base, env switches one at a time | `LARP_NEXTGEN_CODEGEN=0`, `LARP_ABI_WIDE_LOADS=0`, `LARP_BINDLESS_WIDE=0`, `LARP_GFX_REG_OPT=0`, `LARP_LOOP_SHAPE=0`, others found in opt.rs; base mask pinned to T_all_clean so results are comparable |

Also record for each mask which internal gated conditions it triggers (read
opt.rs conditionals) so a "clean" row is not clean because a pass was
skipped by a guard check.

**Per-session cleanup checklist (every row):** restore `ZZZ - play.cmd`
from backup; confirm no `LARP_CARD_TIMES`/`LARP_SHADER_OPT` lines remain;
confirm `zx\ZX.exe` is the intended test/rollback build; no `ZX-pending.exe`
left; save live saves via `save-safe` before any golden restore; note the
mask + cache dir + screenshots + log path in the results table; on any
artifact kill the game first, then roll back.

Output: table `test | mask | cache key | visual (diff vs golden) | median
(2 laps if clean) | GPU queue | verdict`. Passes that are clean and
measurably cheaper become candidates for default; clean-but-inert passes
are marked as such.

## Phase 2 — fix or port the contract a dirty pass needs (2–10 days, scope depends on Phase 1 outcome)

For each dirty pass, diff its requirements against VODKA's tree and decide:

1. **Small fix in the pass / our IR**: the pass assumes a Module field or
   invariant our lower sets differently. Audit list, in order:
   - the glue itself (`T−1` dirty) first: `set_fast_fp`,
     `set_strict_outputs`, `set_allow_fmad_contract`, `mark_whole_quad` in
     `shader.rs`/`lower.rs`, `OptProfile` tag 18 in `by_hash.rs` digest,
     `set_host_rx_9000` in `larp-gpu/host.rs`, and the `bitcode.rs`
     setters;
   - float-class tracking (`note_class_input`/`note_class_product`,
     VODKA's `legacy_mul` lowering at `lower.rs:6899-6926` and float-class
     lowering at `:15646`) — required for `FAST_MUL_LEGACY`/
     `CLASS_CONE_MUL` and for some `IDIOMS`/fast folds;
   - `whole_quad` / quad-read marking in our `quad_read` path vs VODKA's
     `mark_whole_quad`;
   - memory model differences: our `half_views`/`slot_views`/`by_hash`
     rules/`BYTES_IN_HEAP` handling vs the pass's aliasing assumptions
     (`WIDE`/`DOM_LOADS`/`LOADS` — prime suspects for wrong replacement,
     visible as sparkles);
   - split-wave64/LDS-meeting code (`lower::split_lds`) vs `GUARDS`/wave
     intrinsics;
   - `strict_outputs`/`fast_fp`/output-flag handling our fork marks
     differently;
   - `OptProfile` selection interplay with our `by_hash` rules (profile
     changes which rules/options the optimiser takes).
2. **Port VODKA's lower hooks** only where the pass cannot work without
   them (list exact functions; preserve our fork's features).
3. **Reject**: if a pass cannot be made clean without forking semantics,
   leave it out of the default mask (document why; keep behind the flag if
   harmless).

Every accepted change: unit tests (translate before/after on representative
IR shapes + the specific miscompile pattern), `cargo test -p larp-shader`
(372+), updated `perf_parity` goldens only with an explanation per fixture.
Any pass whose supporting hook is ported in this phase **must be re-run
through the Phase 1 visual+measured gates**, not just unit tests.

## Phase 3 — integration, defaults, review (2–3 days)

- Set `shader_opt()` defaults to the verified-clean subset only. Keep
  unverified/new passes reachable through `LARP_SHADER_OPT` (documented).
  Decide `FIRST=32` explicitly.
- Resolve the reviewer findings: either port
  `FAST_MUL_LEGACY`/`CLASS_CONE_MUL` call sites or delete the flags and
  mask bits from the public surface; `guard_material_work` stays opt-in
  until separately validated; fast-math default off unless separately
  validated.
- Cache/keys: confirm `sources()`/`manifest_sources()`/`SWITCHES` and
  `shader_opt()` mask are in the shader-cache key; no stale cache reuse;
  `by_hash` profile tag in rules digest (already).
- Fix the `host pipeline: refused 0x8007000E` prewarm burst if it persists
  with the clean mask (retry refused prewarm pipelines, or lower the
  simultaneous prewarm memory; only if still observed).
- Reviewer pass (fresh review of the full branch diff vs `main`), then
  `SHIP` or fix. Commit on the branch, merge `main` only when tested.

## Phase 4 — verification & measurement (1 day + user sessions)

- Lap protocol: backup live saves (`save-safe`), restore golden, ZZZ armed
  with `LARP_CARD_TIMES=1` (then restored), **at least 2 laps per candidate
  mask** (the reported figure is the median of the two; report both laps
  and the spread so noise is visible) — quit. Parse median/p90/p99, draws,
  `graphics queue`, layer/phase split.
- Accept gate: **pixel-diffed clean screenshots** (living room both angles,
  city drive, character close-up) **and** median ≤40 ms (improvement > the
  ±1.5 ms run-to-run spread) — target ≤33.3 ms solid 30. Compare to
  baseline 45.8 ms / 42.2 ms queue and VODKA 34.8 / 31.2.
- If gain is small (<5 ms), re-evaluate at Phase 2/5 with data rather than
  promoting passes on faith.
- Deploy only the tested pending build; leave the old known-good in `.bak`.

## Phase 5 — if the import can't reach ≤33.3 (fallback/decision gate)

- Option A: implement the remaining passes natively against our IR (start
  with `INT_RANGE`; then `DOM_LOADS`/`WIDE`) with our own tests; the
  imported code serves as reference, not a merge.
- Option B: stop on the ZeeX optimizer and keep VODKA for the 30 fps path,
  using ZeeX + `balanced` tier as the solid-30 ZeeX option today.
- Option C: rebase the tree on VODKA lineage (large; only if A proves too
  slow).

## Timeline & effort

- Phase 0–1: 2–3 days (mostly session/game turn-around; ~8–10 launches
  with partial retranslates; static instruction diff first may stop the
  effort cheaply).
- Phase 2: 2–10 working days depending on how many passes are dirty and
  whether VODKA lower hooks must be ported.
- Phase 3–4: 3–4 days + one or two measured sessions.
- Total: ~1.5–3 weeks to solid 30, or a clean partial win sooner if only
  one pass is at fault.

## Risks & mitigations

- **Visual-only bug class**: unit tests pass while the picture sparkles.
  Mitigation: golden screenshots + pixel-diff threshold + two views + city
  drive before promoting a pass; never promote on tests alone.
- **Cache/rekey confusion** during bisect (wrong mask cached): Phase 0
  verifies the mask is in the cache key; use a distinct
  `LARP_CACHE_DIR` per bisect variant; check the launch line's
  `LARP_SHADER_OPT` and a log translation line.
- **Combination bugs** only visible with many passes enabled: T7 combined
  test and internal-condition notes in the table.
- **Memory/OOM prewarm** with fresh caches: watch the 40 refusals; smaller
  prewarm if it reappears.
- **Wrong CLI test**: no new cmd files — ZZZ armed temporarily, backup
  restored every time; verified by `grep` after.
- **License**: VODKA is GPL-3.0-or-later, same family license as larp; keep
  attribution/notice when merging (check root LICENSE/CREDITS).
- **Data loss**: never touch live saves without `save-safe` snapshot; use
  golden restore only through the bench flow.

## Out of scope for this port

VODKA's fast-math defaults, wave-skip gating, RT-host query lowering,
native f16, mesh-exact, native-root promotion, PGO — each is a separate
behaviour change requiring its own engine-side support; disabled by
default here.
