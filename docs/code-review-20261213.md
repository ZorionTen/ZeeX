# Code review — 2026-12-13

Read-only review of the whole engine tree (`apps/larp`, `larp-core`, `larp-loader`,
`larp-pe`, `larp-pipeline`, `larp-gpu`, `larp-hle`, `larp-game`, `larp-formats`,
`larp-shader`), judged as **code**, not as a frame-time exercise: comments, dead
code, naming, error handling, duplication, module size, tests. Four passes over
the crates, sampling the largest and most central files rather than every line —
`larp-gpu` alone is 189 k lines.

Nothing was changed to produce this. Line numbers are where the problem was seen,
not necessarily where a fix belongs.

## The four things that matter

**1. Size concentration, and one crate that disagrees with the rest.** Every other
crate in this tree favours many small single-purpose files. `larp-shader` does not:

| file | lines |
|---|---|
| `larp-shader/src/emit/lower.rs` | 23 941 |
| `larp-gpu/src/host.rs` | 24 512 |
| `larp-shader/src/emit/bitcode/opt.rs` | 10 768 |
| `larp-gpu/src/draw.rs` | 9 498 |
| `larp-gpu/src/shadow.rs` | 6 833 |
| `apps/larp/src/hooks.rs` | 4 112 |
| `larp-shader/src/structure.rs` | 2 705 |

Each of those is several concerns in one file, and each already has a precedent
for splitting inside its own crate (`larp-gpu/host/{sendprep,scopes}.rs`,
`bitcode/opt/guarded_facts`, `dstorage/{stats,store,destinations}`). The three with
the best return are `hooks.rs` (91 functions, no subsystem boundaries),
`emit/lower.rs` (a general dataflow solver sitting inside "one instruction at a
time" lowering) and `structure.rs` (a generic ROBDD library fused into shader
lane analysis).

**2. Comments that restate — or quietly drift from — the code.** The house style is
narrative prose explaining *why*, and it usually earns its keep. Where it fails is
where the prose duplicates a fact that lives elsewhere and can change:

- `larp-gpu/src/texheap.rs:1-32` — cites "171 774 textures in 150 s at 0.31 ms" and
  a 6 GB card's 820 MB as permanent facts; it is one profiling snapshot with no date.
- `apps/larp/src/main.rs:63` — 16-line doc on the allocator explaining mimalloc
  internals pinned in `Cargo.lock`; will drift on the next bump.
- `larp-shader/src/emit/shader.rs:1-3` — "validator 1.6" as prose, no constant.
- `apps/larp/src/main.rs:826` — restates `larp_core::config::pipelines_override`'s rules.
- `larp-shader/src/emit/sites.rs:1-58` — 58 lines of bit layout with invariants that
  are enforced in code elsewhere, without pointing at the checker.
- `larp-shader/src/emit/mod.rs:1026-1039` — a three-sentence historical justification
  for a retry, citing one program hash, inline in the control flow.

**3. Hand-rolled idioms repeated where one helper would do.**

| idiom | where | cost |
|---|---|---|
| `lock().unwrap_or_else(\|e\| e.into_inner())` | dozens of sites across `larp-hle` (`dstorage`, `xmem`, `apu`) | untraceable in a grep for poison handling |
| "look up hook → verify bytes → install → log" | `apps/larp/src/hooks.rs` (91 functions, 150–400 lines each) | the same four steps rewritten per hook |
| `let _ = (x, y);` to silence diagnostics-only bindings | `larp-gpu/src/host.rs` ×4+ | no single place to change the idiom |
| address-space walks (`VirtualQueryEx` loops) | `larp-hle/src/modules/xmem.rs:605` and `:199` | ~40 duplicated lines |
| `names_all`/`names_none`, `text()`/`display_text()` | `larp-shader/emit/mod.rs:725`, `larp-hle/src/settings.rs:120` | two copies that must be edited together |
| the `how & 3` decode block | `larp-gpu/src/texheap.rs:191` and `:406` | same fix needed twice |

**4. Numbers and indices with no name, and hand-maintained counts.**

- `larp-gpu/src/poolheap.rs:579` — `kind()` returns bare `0/1/2`, matched again by
  position in `lay_out`; reordering one array silently breaks the other.
- `larp-gpu/src/poolheap.rs:216` — `LAID_OUT`, `PLACED_TEXTURES`, … are indices into
  a flat array; adding one without updating `COUNTS` is a silent off-by-one.
- `larp-gpu/src/askwhy.rs:67` — `WHOS = 17` mirrors the variant count of `Who` by hand.
- `larp-hle/src/modules/dstorage.rs:596` — RAM tiers (16/24/32/64 GiB → 4/6/12/16/24
  workers) as inline match arms.
- `larp-hle/src/vehicle.rs:38-96` — ~15 standalone RVA constants, no struct grouping
  the layout of one build.
- `larp-shader/src/structure.rs:142-146` — `MAX_NODES`/`MAX_MEET`/`MAX_MEETS` with no
  recorded basis (21 bits, not 20) and no link to the profiling that chose them.

## Smaller, still worth doing

**Dead and unreachable**
- `larp-gpu/src/texheap.rs:433` — `blocks()` fetches `taken` from the allocator and
  discards it.
- `larp-hle/src/modules/gameinput.rs:535` — three helpers gated
  `any(test, diagnostics)` whose only caller is gated `diagnostics` alone.
- `apps/larp/src/mods.rs:610`, `larp-core/src/i18n.rs:137` — `cfg_attr(not(windows),
  allow(dead_code))` hides dead code instead of gating the item.

**Naming**
- `blake3_hex` vs `hash` vs `original_hash` for one concept (`apps/larp/src/hooks.rs`,
  `run.rs`).
- `Regs`/`hash` reused for both "BLAKE3 digest" and "cache key" in
  `larp-shader/emit/mod.rs`.
- `Rules { unread: &[Unread] }` — field named after its type (`larp-shader/emit/by_hash.rs:95`).
- `same()` as a public descriptor comparison (`larp-gpu/src/poolheap.rs:519`).
- `playstation::playstation`, `nintendo::nintendo` (`larp-game/src/prompts.rs:30`).

**Error handling**
- `let _ =` used for both "cannot fail" (`OnceCell::set`) and "can fail and matters"
  (`send`, `join`) with no distinguishing comment — `apps/larp/src/run.rs:293,881,890,1275`.
- `host_override` gives up silently on three early returns with no log
  (`larp-hle/src/modules/kernel.rs:243`).
- 152 `.unwrap()/.expect()` in one file, nearly all in tests, with no way to
  grep "deliberately infallible" from "unreviewed" (`larp-gpu/src/host.rs`).

**Tests**
- `larp-hle/src/modules/gameinput.rs:303` — round-trips a codec, never the API it is
  named after.
- `larp-gpu/src/texheap.rs:456` — tests a one-line predicate under the name of an
  allocator decision; the real one is `#[ignore]`d and needs a device.
- `larp-pe/src/image.rs:540+` — PE fixtures hardcode offsets that the parser names
  as constants; the two can drift apart.
- `larp-hle/src/modules/apu.rs:619` — bit-exactness requirement stated only in a
  comment and enforced only by a test 200 lines away.

## Conventions

Consistent across `apps/larp`, `larp-gpu`, `larp-hle`, `larp-game`, `larp-formats`:
same narrative doc voice, same poison-recovery idiom, issue numbers in comments
instead of `TODO`, `#[cfg(windows)]`/`not(windows)` stub pairs, `LARP_*` switch
naming. **No `TODO`/`FIXME`/`HACK` anywhere** in those crates — outstanding work is
tracked only by issue number, which is deliberate but means there is no local
"known rough edge" signal. `larp-shader` matches the style but not the module
granularity.

## Clean first

1. `apps/larp/src/hooks.rs` — 4 112 lines, 91 hooks, one repeated skeleton.
2. `larp-gpu/src/host.rs` — 24.5 k lines; its size is what makes every other defect
   in it hard to see.
3. `larp-shader/src/emit/lower.rs` — 23 941 lines with a solver inside it.
4. `larp-gpu/src/poolheap.rs` — `lay_out` buries the packing algorithm in FFI and I/O.
5. `larp-hle/src/modules/{dstorage,xmem,apu}.rs` — three 1–1.4 k-line files mixing FFI,
   a stateful scheduler and inline tests, each with its own lock helper.

## Not reviewed

`larp-gpu` was sampled, not read: ~20 files of 155. `larp-shader` likewise. The
C++ under `larp-gpu/d3d12ma/`, the build scripts (`build.rs` ×N) and the test
trees under `tests/` got only a glance, and `larp-loader`'s two largest files
(`windows.rs`, `console_insn.rs`) were flagged by size but not read line by line.

## Status

**Pass 1 is implemented** on branch `review-pass-1` (commit `4e140e6e`), reviewed
`SHIP` before any compiler saw it: the dead value in `blocks()`, the duplicated
placement decode behind `count_placement`, `HEAP_*` named kind codes, `RAM_TIERS`
as a table, `names_all`/`names_none` over one `classify`, `desc_matches`, and five
comment trims. Two review findings were corrected on the way — the texheap call
cannot be dropped at all (the shim writes both out-pointers) and the "6 GB card"
figures live in `SMALL_CARD_BLOCK`'s doc, not the module doc.

**Deferred, and why:** every file split, the `run()`/`main()` phase extraction,
`lay_out`'s packing extraction, the BDD extraction and the `hooks.rs` skeleton are
structural — they need a compiler and a lap, not a text pass. The `cfg`
asymmetries, the `let _ =` error-handling convention and the test fixes are the
same.

