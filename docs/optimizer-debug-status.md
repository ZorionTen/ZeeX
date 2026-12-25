# Optimizer ghosting investigation — paused (2026-12-24)

Status: **paused by request; ghosting is not fixed or fully explained.**
The complete VODKA-inspired optimizer port was finished in source separately;
its visual result is **unverified** because the ghosting work is paused.

## Hair artifact fixed (2026-12-24, build 2026.12.24.03)

The separate hair / strand corruption and the 40 compute host-pipeline refusals
were traced to cross-block `REUSE` merging `dx.op.legacyF16ToF32` and
`dx.op.legacyF32ToF16` conversions. The optimizer now keeps those two legacy
conversion intrinsics block-local (local CSE still applies); all other pure
values keep cross-block reuse. Isolated D3D12 creation: 40/40 refused pipelines
now compile. The build renders hair clean with zero pipeline refusals and zero
dropped draws. Ghosting is still present and remains the open issue below.

## Confirmed observations

- Known-good pre-optimizer build `2026.12.14.01` (`zx\ZX.exe.bak` dump
  `fd8611d2…`) is visually clean on the golden save in matched frames.
- Optimizer builds (`2026.12.21.03`, `2026.12.23.01`,
  `2026.12.24.01`) ghost: a dark character-shaped silhouette/halo appears on
  shaded walls, especially while the character moves. Sunlit areas hide it.
- Runtime screenshots remain pose-confounded:
  - The golden save loads into at least three camera poses (doorway, window
    pose 1, window pose 2); W movement timing also varies.
  - `waitgame2.ps1` full-pink wait and `LARP_MOUSE_CAMERA=stick` did not make
    the pose deterministic.
  - Only comparisons within the same pose cluster are meaningful, and k4
    movement still shifts the camera between runs.

## Ruled out or retracted

- **HB0 `CS_DepthProcessingHBO` (`2f03a2df10503cef`) mask-0 replacement is
  not proven clean.** It was called clean repeatedly, but zoomed matched
  doorway comparisons still show the halo. Same for old HB0 memory-fill
  confusion around `shader-replace-hboexact`.
- **Mask 19 / `LOADS` is not a ghosting fix.** A zoomed check of `hbox19b`
  and `hbonew` showed the silhouette still present; the earlier “clean”
  verdict came from downscaled contact sheets and small controls.
- **Narrow same-block `waveGetLaneIndex` CSE is not a fix.** `hbonew`
  (25016-byte HB0) still ghosted in the matched doorway comparison. That
  experiment was removed from the tree.
- **FOLD sub-pass isolation was unreliable.** Earlier single-skip results
  (`bit 1/2/5/9`) were confounded by pose/timing and do not name a culprit.
- **`FMax`/`FMin` idempotent `same_op` absorption** was a real latent
  strict-math bug (now gated behind `fast_fp`), but it does not affect HB0's
  translation and is not the ghost cause.
- **`collapse_invariant_wave_waterfalls`** remains disabled in ZeeX: it was
  shown earlier to miscompile three compute shaders on this fork's lowering
  (dark/ghost patches under FOLD alone).

## What is in the tree now

- The VODKA-inspired optimizer completion is in source (see
  `docs/optimizer-port-plan.md`), including the VODKA 0.9.2 updates checked
  on gtahub: complete default mask, `FAST_MUL_LEGACY`/`CLASS_CONE_MUL`
  lowering hooks, float-class/fast-fp lowering, derivative lane-dependence
  fix, AMD plain-branch rewrite, and AMD shared-value placement.
- No claim is made that this full default is ghost-free. It has not been
  game-verified since the pause.
- `zx\ZX.exe` is test build `2026.12.25.02` (complete VODKA default +
  block-local legacy f16 conversions + early-depth recovery + peak-busy
  staging retention); `.bak` holds `2026.12.24.03` (hair/pipeline fix,
  released). Pre-optimizer known-good `2026.12.14.01` copy is at
  `/tmp/opencode/ZX-known-good-12.14.01.exe` (`fd8611d2f1aa5c18…`).
- Builds: `2026.12.25.02` at `/tmp/opencode/ZX-2026.12.25.02.exe`
  (`ea066283d928a9e4`); `2026.12.25.01` at `/tmp/opencode/ZX-2026.12.25.01.exe`
  (`03a75908108afd04`); `2026.12.24.03` at
  `/tmp/opencode/ZX-2026.12.24.03.exe` (`55944378e861d309`).

## If resumed

1. Build a deterministic matched-view oracle (fixed pose/camera or
   frame-aligned capture with pose clustering before any A/B).
2. Compare known-good `2026.12.14.01` against the current full-default
   build at the same pose, with full-resolution wall crops.
3. Use real 1-shader replacements only after equal-pose screenshots are
   available; earlier HB0/LOADS conclusions must not be reused without
   re-checking.
