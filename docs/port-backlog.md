# Port backlog — VODKA 0.9.2 + PengVIn 0.3.2 (2026-12-25)

Current ZeeX state: branch `vodka-opt` at `9ad8117c`, clean 2-lap
**41.1 ms / 24.3 fps / ~6,882 draws**, 0 pipeline refusals, 0 dropped draws.
Target: VODKA **34.8 ms**, goal **≤33.3 ms**. GPU is **98–99% busy**, so
GPU-work and VRAM-residency cuts come before CPU-only work.

References checked:

- VODKA **0.9.2**, commit `330ec304` — GTA Hub mirrors (`QinXin121899/...`,
  `Vietcong/...`) still point here; no newer commit exists.
- PengVIn **0.3.2 hotfix**, commit `d3d6687c` — GTA Hub mirror
  `Panzanella/PengVIn` matches Radicle head.
- ZeeX `vodka-opt` `9ad8117c` includes the complete VODKA generic DXIL
  optimizer and the block-local legacy-f16 REUSE fix.

Ghosting is a separate paused issue and is not part of this backlog.

## Tier 1 — GPU work / VRAM (do first)

1. **Early-Z recovery — `LARP_EARLY_DEPTH_RECOVER` — DONE 2026-12-25**
   - Ported from VODKA `shader.rs` (`can_recover_early_depth` + post-optimizer usage check).
   - Added Shader `quad_mask`, unit test, cache switch; build `2026.12.25.01`
     (`/tmp/opencode/ZX-2026.12.25.01.exe`, sha256 `03a75908108afd04…`),
     commit `7aa95993`. Linux tests 308 passed. Automated diagrun validated:
     cold rebuild 84,969 pipelines, 0 refusals, 0 dropped draws, clean hair
     screenshot; gameplay windows ~34.5–35.3 ms at ~8,100 draws (not a lap).

2. **Native f16 narrowing — `LARP_F16_NATIVE` — DEFERRED (1–2 days)**
   - VODKA `larp-shader/src/emit/f16native.rs` (+ hooks).
   - ZeeX already has a 17-op RNE path (`f16_bits_rne`); VODKA Live would
     replace it with 19–24-op `f16_short`. Layer short form only for RTZ
     (43 → ~22 ops), keep ZeeX RNE, default Off/report initially; do not adopt
     VODKA Live default without re-recording goldens. **Low FPS impact / medium risk.**

3. **Mesh-exact counts — `LARP_MESH_EXACT` — ALREADY PRESENT (no FPS delta)**
   - ZeeX's `MeshAllocPlan`/`find_mesh_alloc`/`emit_mesh_alloc` already
     extracts actual `(verts, prims)` from `GS_ALLOC_REQ`, hoists, clamps and
     guards exports (VODKA's `Live` mode plus extras). Only report/verify
     counters and the kill switch are missing. Downgraded to diagnostic only.

4. **Barrier coalescing — `LARP_TRANSITION_RUNS`, `LARP_COALESCE_LIST_BARRIERS`, `LARP_BARRIER_MERGE`, `LARP_COALESCE_MIXED_BARRIERS` — IMPLEMENTED (not yet game-lap-verified)**
   - Ported from VODKA `larp-gpu/src/barriers.rs`: adjacent transition runs,
     global merge/subsumption with `NO_ACCESS`/split-barrier guards, mixed
     texture/global prefix batches, per-list barrier queueing with flush
     discipline, and the four runtime switches (all default on, `0`/`off`
     kill switches). Unit tests cover merge/runs/batch rules; not yet checked
     on a game lap. **Medium-high / medium-high risk.**

5. **Ray-tracing VRAM compaction and slabs — `LARP_RT_COMPACT_PREBUILT`, `LARP_RT_COMPACT_MOST`, `LARP_RT_SLAB_HEAPS`, `LARP_RT_TRANSIENT_POOL`**
   - VODKA `rt.rs` / `rt/`; changelog 0.7.7: peak RT **391 vs 729 MB**,
     card median −917 MB, 0 VRAM-pressure events vs 11; 0.9.0 adds dedicated
     4 MiB RT slabs and stale-table release.
   - **Stage 1 implemented (not yet game-lap-verified):**
     `LARP_RT_SLAB_HEAPS` (4 MiB fixed card heap for RT slabs/tile chunks,
     with committed own slabs and disabled fallback to `Kind::Card`),
     `LARP_RT_TRANSIENT_POOL` (per-kind decoded/instances/scratch reuse
     with pressure draining), the dedicated bounded `larp-release` queue
     with `ReleaseScope` fallback, and slab-size policy for cards under
     10 GiB dedicated VRAM. Unit tests cover switch parsing, heap kind
     selection, spare reuse/caps, pressure drain, and release queue bounds.
   - **Stage 2 implemented (not yet game-lap-verified):**
     `LARP_RT_COMPACT_PREBUILT` auto-compacts eligible, non-updatable,
     `ALLOW_COMPACTION`-flagged rehydrated bottom levels into a fresh,
     smaller lease once their card-written compacted size clears a 10%
     savings threshold and an 8-frame age gate (the latter a no-op in
     ZeeX today — it only applies to VODKA's title-oversized-build Lease
     fallback, which ZeeX's Lease path does not yet exercise, kept for
     parity), hooked into `record_jobs` right before a top-level build's
     own passes. `LARP_RT_COMPACT_MOST` bounds candidates per call (64,
     256 under pressure) and a 64/128 MiB per-frame byte budget (always
     admitting one oversized candidate). `LARP_RT_COMPACT_SEGREGATE`
     keeps compacted and ordinary rehydrated leases in separate,
     busiest-filled-first slabs. Default on only for discrete,
     non-Blackwell NVIDIA not under Wine; explicit AMD opt-in warns once
     (RDNA 4 device loss was observed upstream before this gating).
     **Adapted, not a verbatim port:** VODKA's `CopyAccess`/`Versions`/
     `Generation` machinery exists because VODKA defers a structure's map
     write to its *list's submission* (supporting command-list replay and
     out-of-order submission at that layer); ZeeX instead commits a
     structure's map entry synchronously, under the map's write lock,
     in the very same critical section that encodes its native command(s)
     (true already of ZeeX's existing build/copy paths). That lock is
     this port's whole safety argument instead: auto-compaction re-samples
     and re-validates a candidate's generation (a new monotonic
     `Structure::build` counter, the equivalent of VODKA's
     `Generation::build`) under the same write-lock acquisition that
     encodes its compacting copy and swaps the map entry, so a concurrent
     free, rebuild, title copy or second compaction of the same name
     either lands first (and this one safely abandons) or lands after (and
     sees this one's result). `spill_query` (giving an unread clone its own
     post-build query so it can later auto-compact) was not ported: in
     ZeeX, `copied()` never produces a Lease-backed structure (only
     `rehydrated()` does), so a title-initiated clone/compact is
     categorically ineligible for auto-compaction regardless of its query
     state, making `spill_query` a no-op here. Pure-function unit tests
     cover the policy default/env matrix, `rehydrate_flags`, eligibility,
     age gating, the savings threshold, disjointness, the segregated
     slab choice, the compaction budget (64/128 MiB + always-one-oversized),
     and candidate prioritization; `candidates`/`compact_prebuilt`
     themselves (map/Lease/GPU-command integration) are untested without
     hardware, same boundary as the rest of this module's device-dependent
     paths. **Medium-high / medium.**

6. **Paired shadow lanes — `LARP_PAIRED_SHADOWS`**
   - VODKA `larp-shader/src/emit/widen_tests.rs:169`,
     `emit/by_hash/whole.rs:36`; lane-pair classifier/shadows.
   - Shadow-shader wave efficiency; verify NVIDIA Wave32 behavior and visuals.
     **Medium / small-medium.**

7. **Promoted bindings / native root promotion — `LARP_PROMOTE_BINDINGS`**
   - VODKA `larp-gpu/src/pipeline/host.rs`, `draw.rs`, `shader_replace.rs`,
     etc.; binds eligible resources as root CBV/SRV/UAV instead of descriptor
     tables. VODKA 0.7.2 "GPU and shader performance"; 0.9.0 "batched promoted
     descriptor reads".
   - ZeeX has none of `promoted_cbvs/srvs/table_*` sidecars or root-binding
     runtime. Needs the 4 promoted compute replacement shaders
     (`2dc364df5d3278b8`, `34fb51b8a0312e82`, `940c2635dc1312f4`,
     `f0c91b4d2578f5bf`), their sidecars, and the **lean-HB0 guard**
     (`2f03a2df10503cef` = `CS_DepthProcessingHBO`, `9991e29feaa26e3e`).
   - Largest strategic port; highest layout/cache/stability risk. Keep
     `LARP_PROMOTE_BINDINGS=0` kill switch. **High potential / high effort; separate epic.**

8. **Optional pass-skip performance mode (PengVIn trick)**
   - PengVIn `pengvin-gpu/src/d3d12x/pro_shadows.rs` skips selected RT shadow
     passes (lights/LOD/GI/denoise/hair/sun); `pengvin-game/src/hooks.rs`
     bypasses DoF/heat-haze/vignette (DoF/heat-haze save GPU; vignette is tiny).
   - Native RDNA code is not portable; port the *idea* as opt-in ZeeX pass
     gating/replacements. Changes the picture — keep separate from the clean
     benchmark default. **High potential / deliberate visual tradeoff.**

## Tier 2 — submission, memory, build (test after Tier 1)

- **PengVIn background pool stocking** — `apps/pengvin/src/stream_pager/backing.rs:77-150`:
  a background thread pre-makes 64 KiB/block pools; measured 81 ms of every
  100 ms hitch frame in synchronous driver pool creation. Port to ZeeX
  `staging.rs` / `copyheaps.rs` / card-memory growth. Stability/hitches.
- **PengVIn peak-busy staging retention — DONE 2026-12-25**
  - `larp-gpu/src/staging.rs`: 300 s high-water busy-arena retention,
    600 s decay, keeps current + peak spares, releases only expired non-current
    arenas above peak. Windows unit tests 5 passed/1 ignored; build
    `2026.12.25.02` (`ea066283d928a9e4…`) validated warm: 0 refusals, 0 drops.
  - Note: can pin up to peak busiest arenas for 300–600 s after a burst.
- **PengVIn budget-headroom slab growth** — `pager_vram.rs:40-45,279-286`
  (commit `4789c53`): 64 MiB slabs sized from remaining budget.
- **PengVIn history-scored precompile** — `precompile/smart.rs` /
  `lookahead.rs`: phase/run/cost priority; helps load/compile hitches only.
- **`LARP_SEND_AS_PREPARED`, `LARP_PLACE_MOVE`, `LARP_CULL_FIRST`** — VODKA
  `sendprep.rs`, `placed`/`placeline`, `cullfirst.rs`; overlap/shadow
  residency/culling-pipeline completeness. Medium/low; port individually.
- **Fat LTO + PGO** — VODKA `lto = "fat"`, `codegen-units = 1` + PGO;
  changelog reports +4.10 FPS median in CPU-bound runs and +4–7 FPS 1% low
  from sendprep. Cheap build-only test; likely small on a GPU-bound run.
- **Frame pacing / latency** — `LARP_FRAME_PACING`,
  `LARP_FRAME_WAITABLE_TIMER`, `LARP_SWAPCHAIN_BUFFERS` (3 buffers).
  Latency/steadiness, not median FPS; measure separately.
- **Already-present ZeeX checks** — test `LARP_COMMITTED_RT_PLACED_TEST=1`
  (NVIDIA committed RTs measured ~3× placed VRAM) and note
  `LARP_PACK_COPIES=1` is memory-only.

## Tier 3 — do not port for FPS

- `LARP_RR_RAW` — VODKA changelog: **−1.6 FPS / +201 MB** at 1440p Quality.
- Ping-pong exchange — VODKA turned it **off** by default (ghosted reflections
  and `CS_IrradianceCache_Shade` slowdown); ZeeX already lacks it.
- `road_normal_gradients` — visual road-headlight fix; VODKA says no FPS cost
  beyond run-to-run variation. Port only with the missing road replacement
  pack, not as a performance item.
- Ultrawide/RR rules, full-detail reflections, anisotropy — visual/cost.
- PengVIn `fast_shaders` native shader replacements — RDNA/RADV/SPIR-V code;
  only the per-hash allowlist idea transfers (author DXIL/HLSL replacements
  separately).
- PengVIn FSR4/DLSSNR-AMD, Anti-Lag, eBPF scheduler — AMD/Linux only.
- Launcher/controller/UI/translation changes from VODKA/PengVIn.

## Suggested order

1. Quick test: `LARP_COMMITTED_RT_PLACED_TEST=1`; baseline A/B on next clean run.
2. Sprint 1: early-depth recovery, native f16, mesh-exact.
3. Sprint 2: barrier coalescing, RT VRAM compaction/slabs, paired shadows.
4. Sprint 3: promoted-bindings epic; optional visual-pass-skip mode; if needed
   add PengVIn allocator/precompile policies and test Fat LTO/PGO.
5. Every shipped item: unit/validation tests, matched-pose visual check,
   clean 2-lap run with same car, zero refusals/drops.
