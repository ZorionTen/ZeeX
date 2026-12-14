# ZX build notes (private)

## Naming rule (important)
The NVIDIA driver keeps its compiled-pipeline cache **per program path**. A broken
or experimental build run under a given exe name poisons the driver cache for that
path (symptom: 0x8007000E pipeline OOM failures on every launch, dead ~2 fps /
500 ms ticks even after the layer's own caches are cleared).

Rule: **each toolchain experiment runs under a fresh exe name.** Current good name:
`ZX2.exe` (MSVC, release). `ZX.exe` is burnt (gnu cross-build experiment, 2026-11-29).

## Build
- WSL: `cargo build --release -p victory` (toolchain pinned 1.98.1, msvc target via
  Windows-hosted builds) — cross x86_64-pc-windows-gnu **does not work** for this
  codebase: D3D12 pipeline creation OOMs en masse (2,848 failures) and the frame
  loop deadlocks at 500 ms ticks. Keep the MSVC path.
- Deploy: `cp target/release/ZX.exe  D:\...\GTA6.Xbox.v1.0.2.1-CYBERLEEK\ZX2.exe`

## Data caches (two trees, both matter)
- `%LOCALAPPDATA%\victory\cache`      (lowercase: translated images, shaders)
- `%LOCALAPPDATA%\VIctory\cache`      (capital: pipelines) — miss this one and
  poisoning survives the cleanup.

## Settings gotcha
The launcher's menu state ignores the `victory-settings.txt` DLSS line at launch
(file says performance, launcher applied quality twice). Set DLSS in the F1 menu,
not the file.

## Known-follow-ups
- #2436 (filed): MNK=1 makes the physical pad invisible; regression vs 2026.11.28.03.
- Borrow candidates: Kelvaroq submission/sync patches (CPU wall ~30-40 ms preparing),
  victory-fork meshlet culling; perf data contributed to #2415.

---

# 2026-11-30 / 12-01 — the sync wall measured, and three experiments

Machine: RTX 3060 12 GB, Ryzen 7 9700X (8C/16T, one CCD, uniform L3), 1080p.
Series S profile, DLSS performance, mips 1024/512. Dense scene = traffic and
pedestrians. Every number below is a diagnostics build unless said otherwise.

## How a diagnostic run is made

```
cargo build --profile diag -p victory --features diagnostics      # target/diag/ZX.exe
set VICTORY_LOG=info
set VICTORY_TIMELINE=180+240+300+360,45,<folder>\TL.json          # from-second+from-second..., frames, file
set VICTORY_TIMELINE_STALL=25
```
- `<file>` alone: one recording, `VICTORY_TIMELINE_AT` (60 s default),
  `VICTORY_TIMELINE_FRAMES` (3 default, clamped 1..60). `a+b+c,45,file` makes one
  file per window, named `file.180.json`, `file.240.json`, …
- `VICTORY_TIMELINE_AT` counts from **process start**, and loading takes >2 min
  here, so windows must start at 180 s or later.
- What it wraps (16 imports, `victory-gpu/src/timeline/hooks.rs`):
  `WaitForSingleObject(Ex)`, `Sleep(Ex)`, `SetEvent`, `ReleaseSemaphore/Mutex`,
  `Enter/LeaveCriticalSection`, `Acquire/ReleaseSRWLock*`, `WaitOnAddress`,
  `WakeByAddress*`, condvar wait/wake, `WaitForMultipleObjects`, `GetWriteWatch`,
  `VirtualProtect/Alloc/Free/Query`, `ReadProcessMemory`, `_Mtx_lock/unlock`.
  Plus stack samples of the title's threads.
- Output: `<file>` (Chrome trace) and `<file>.txt` (summary). Sections of the
  text, in order: per-frame cause chains, chain over all frames, by thread,
  oldest-first chain, the card, threads running/waiting, spans per frame,
  waits ≥50 µs (who/what/who ended them), list calls ≥50 µs.
- **Gotcha that cost a run**: `play.rs`'s stale-switch sweep clears every
  `VICTORY_*` not in `KEPT`, so the timeline never began. The instrumentation
  switches are now in `KEPT` (`20de1091`, `8d84c832`, `5cb2f090`).

## Measurement 1 — where the wall is

60 frames of the dense scene, 5664 ms → 94.4 ms a frame, 853,885 events.

- **Every thread ran 3–15 ms of the 94.4 ms frame and waited 78–91 ms.**
  One or two threads work at a time; the rest are parked.
- Wait kinds: `WaitForSingleObject` 73 rows, `WaitOnAddress` 73, `Sleep` 4.
  **Zero CriticalSection, zero SRWLock rows** — the XMem page-guard locks and the
  SRW/CS fast paths I suspected are *not* on the path. That hypothesis is dead.
- `woken, not running yet`: in 60/60 frames, 221 ms total (3.7 ms a frame).
- Card: running submissions 13 ms a frame, **idle 29 ms between them** → the GPU
  is not the limiter.
- Longest single gaps in the whole recording: `submit: the sweep` 100.7, 76.4 and
  48.0 ms; single `streaming: a request` 199 ms.

So the wall is a **convoy**: the frame is serialized and everything else waits on
it, with periodic full-pipeline stalls on top.

## Measurement 2 — the sweep (found, and half-cured)

`Host::sweep_every_ms` (`host.rs:15602`): every 15,000 ms normally, **every
1,500 ms while memory is pressed** (residency thresholds or card use at the
texture room line). Pressed is the normal state here, so the sweep came every
1.0–1.5 s, and each one **settles every flight in the air first** — the code's own
words: *"That settle stood the submitting thread until the card had run all it was
given."*

`VICTORY_SWEEP_AHEAD=1` runs the sweep with flights in the air instead:

| | off (`175030`) | on (`182350`) |
|---|---|---|
| frame median | 82.4 ms | 78.1 ms |
| frame p90 | 105.7 | 106.2 |
| frame **max** | **327.6** | **156.4** |

Scenes differ run to run, so read the median as noise — **the tail halved**, which
is what the switch is for. Keep it.

## Measurement 3 — the copy composition (`VICTORY_CALL_STATS=1`)

`copystat` prints the ten ranges the bridge moves most bytes of, per second.

- **One allocation dominates: `0x1dcd0000+0xae00000` = 174 MB, `memory 0x40000`
  (MEM_MAPPED), copied 12.7× per frame, ~7.6 ms of the 27–34 ms copy time.**
- Everything else is diffuse: dozens of ranges at 0.00–0.6 ms each, the largest
  other being a 64 MB `MEM_PRIVATE` block at 62 MB/frame.
- **Read `MB/frame` in this log as nominal, not physical**: 12.7 × 174 MB = 2.3 GB
  a frame, impossible at 7.6 ms. The counter attributes the whole allocation while
  only dirty pieces move. Use it to identify *which* allocation, not how many bytes.
- Frame line, dense scene: `copies` **59 MB at 27 ms → ~2.2 GB/s**. PCIe 4.0 x16 is
  ~20 GB/s, so the copy is **CPU-bound staging**, not bandwidth. Halving the bytes
  would barely help.
- `textures` is 23–38 MB of that. One session uploaded **16.9 GB** of texture data,
  placed 4.97M slots, passed over 370k unmapped → slot/material churn worth a look.
- **`copying back`: 1.2–1.5 MB costing 18–19 ms, every frame, every scene.** Not
  bandwidth (15 MB/s), not load-dependent: a fixed round trip.

## Experiment — `VICTORY_RELAY_COPY=1`: no effect, dropped

The fetch of read-back pieces rides the draw queue by default and is then waited
for (`relay_card_back`, `host.rs:7843-7898`). The switch moves it to the copy
queue. Measured: **copy-back 18.0 → 18.5 ms median.** No change, so the wait is
not the draw queue's depth — the copy queue has its own backlog (the texture
uploads above) plus the round trip. Line removed from the launcher.

## What this leaves, in order of value

1. **Copy-back, 18–19 ms a frame** — the only *fixed*, scene-independent cost we
   own. No cross-frame deferral exists today: the results the title reads are
   produced and published inside the frame that made them (`host.rs:8083-8108`),
   and a title read blocks on `relay_wait(WHY_READ)` / `settle`. Deferring the
   read-back one frame is the candidate change.
2. **The 12.7×/frame copy of that 174 MB mapped heap** — first candidate range
   class for placed/BAR memory, i.e. the first slice of the direct-memory
   architecture, chosen because it is measured rather than guessed.
3. **Texture slot churn** (16.9 GB uploaded, 370k unmapped passes) — a policy fix,
   not an architecture change.
4. **The convoy itself** — 90 of 94 ms parked with 221 ms of "woken, not running
   yet" across 60 frames. Layer workers and title threads share all 16 LPs; the
   process is never placed (`no larger cache on a part of 16 logical processors`),
   so `VICTORY_CACHE_CORES` does nothing on this CPU. An SMT-sibling split (title
   on the first thread of each core, layer on the siblings) is the experiment.

## Direct memory: why the staging cost is the argument

81 MB in 33 ms is 2.4 GB/s — 8× below PCIe. The cost is per byte *on the CPU*
(memcpy + page-guard bookkeeping), so no amount of batching, mip capping or
thread pinning removes it. Moving the title's memory into GPU-visible pages from
birth removes the staging *and* the copy-back by construction. Against a 78 ms
dense frame: staging 27 + copy-back 18 = 45 ms of the 78, i.e. that is the
difference between ~13 fps and ~30 fps in the same scene.

## Crash seen twice

`a host command list did not close (0x80070057)` — 2026-11-30 22:14 (diag build)
and 2026-12-01 00:05 (release build, `SWEEP_AHEAD` + `RELAY_COPY`), both about 11
minutes into play, both immediately after a dense stretch. Not attributable to a
single switch. Next occurrence: run with `VICTORY_D3D12_DEBUG=1`, which names the
offending command.

---

# 2026-12-01 (night) — why the copy-back costs 18 ms, and three follow-ups

Work done without a build to test: the anatomy of the copy-back, the texture
re-upload churn, and the crash correlation. No behaviour changed, nothing deployed.

## The copy-back is two round trips, not one

`relay_card_back` (`host.rs:7690`) does not queue behind the frame's lists: it is
called *after* the frame's fence has completed (`relay_worker` `host.rs:6039-6062`).
The 18 ms is the price of a two-hop protocol:

1. **Hop 1 — the compare.** The frame's own submission carries the compare dispatch
   *after* its lists (`host.rs:9137-9177`, `8548-8550`). Its shader writes one dword
   per piece, odd where the piece differs (`host.rs:3545`).
2. **The CPU reads those dwords** from mapped memory at landing (`host.rs:7699-7717`)
   and builds the fetch list from them (`plan.picked_found`, `plan.lazy_found`,
   `collect_flagged_range`).
3. **Hop 2 — the fetch.** That small list is executed (`host.rs:7886`), a fence is
   signalled, and the thread blocks: `WaitForSingleObject(event, INFINITE)`
   (`host.rs:7853`). Only then do the bytes land in title memory.

So ~2 × GPU round-trip per frame, plus the CPU marshalling in between. Moving the
fetch to the copy queue (`VICTORY_RELAY_COPY=1`) changes neither hop and measured
18.5 against 18.0 ms.

**The candidate change**: remove hop 1's serialisation by having the compare pass
*compact* the differing pieces into a linear read-back buffer on the card in the same
submission (an append counter plus a gather copy), so landing is a single copy of a
packed buffer instead of "read the dwords, build a list, submit, wait". This is the
GPU-driven-readback pattern; it needs a shader change, a persistent read-back ring,
and the merge path to accept packed pieces. Not attempted tonight — it is a
correctness-risky change and wants a `reviewer` pass and a playtest.

**Or defer a frame**: `texback.rs:20-23` already documents the console-faithful
answer for texture read-backs — *"a title read in between sees the frame before, as
it would before the console's GPU has run"*. Doing the same for buffer read-backs
would remove the wait entirely, at the cost of one frame of staleness. This one is a
decision, not a discovery: it is what the console does.

## Why textures re-upload 16.9 GB in one session

`uploaded` counts upload *events*, and a slot is queued again whenever any of five
things happens (`draw.rs:4230-4711`):

1. **Fingerprint recheck** — the title writes a texture's memory after its view
   (no descriptor write), so the heap pass re-looks at 4/12/40/120/400 frames and
   re-uploads when the print changed (`draw.rs:4289-4330`, `VICTORY_HEAP_RECHECK`).
2. **Partial mapping** — the upload was short of the mapping, re-queued when the
   rest arrives (`draw.rs:4357-4367`, `TextureQueue::partly`).
3. **Slot rewritten with another view** — `note_buffer_inner` makes overlapping
   views stale (`descriptor/host.rs:4743-4765`); 352k such rewrites in one session
   in the release run.
4. **Mapping events under a live view** — `texture_slots_remapped` (`draw.rs:4099`).
5. **Eviction** — `VICTORY_SLOT_EVICT=1` lets host copies go under pressure and the
   next draw re-uploads (`resource.rs:3485`), and unmapped placed memory makes a
   slot go neutral for `VICTORY_TEXTURE_AWAY_MS` (default 3000).

In the release run just before the crash: **“a texture already on the card is
brought up to date although the card has no room for new ones” — 188,000 times**,
with 11,048 MB of an 11,164 MB budget in use. So under pressure the layer is
re-uploading into a full card: the churn and the pressure are the same problem.

## The crash correlates with the card being full

| | diag run | release run |
|---|---|---|
| VRAM at failure | 8,874 / 11,120 MB (80%) | **11,048 / 11,164 MB (99%)** |
| committed | 25.6 GB | 28.4 GB |
| last activity | decoration-bake refresh, frame 3656 | texture “no room”, 18 ms before |
| `replacement stream` in the last 60 s | 0 | 0 |
| lines after the error | none | none |

`VICTORY_REPLACE_STREAMS` is **not** implicated: the substituted bytes live in a
`LazyLock` static that is never re-mapped or freed and are only `copy_from_slice`d
into title memory (`dstorage.rs:2108-2228`); no `CopyBufferRegion` or view creation
sees that pointer.

The pattern instead: a command list fails to close with an invalid command while the
card is at ~99% and the layer is re-uploading into it, i.e. suspiciously like a
resource that failed to be made and reached a recorded command. Two runs, two
builds, same shape. To pin it: `VICTORY_D3D12_DEBUG=1` (names the command), and an
A/B with the card kept away from 99% (lower `VICTORY_TEXTURE_ROOM_PERCENT`,
`VICTORY_CARD_ROOM_FOR_TARGETS_MB`, or `VICTORY_SLOT_EVICT=0`).

## Order for tomorrow

1. Crash run with `VICTORY_D3D12_DEBUG=1` (launcher line prepared, commented).
2. Crash A/B with the card kept to ~90% (same launcher block).
3. Then the copy-back decision: GPU-side compaction (correct, expensive) or the
   console's one-frame-old read-back (cheap, faithful, changes what the title sees).

---

# 2026-12-01 (small hours) — the deferred read-back, built but untested

`VICTORY_READBACK_LATE=1` (`f8a078a2`) is in the tree and deployed in `ZX.exe`,
**off by default**, waiting on a playtest.

What it changes: `LateReadback` (`host.rs:4732`) holds what a landing took and did
not do — the flights, their read-backs, the bottom-of-pipe writes and signals. The
landing after applies it first (`relay_land`, `host.rs:8090-8112`), so the fetch of
the pieces a flight's shaders wrote leaves the landing's hot path. A title read sees
that data one landing later, which is the console's own behaviour (`texback.rs:20-23`).

Guards that make it safe to try:
- off: every new branch is a constant (`readback_settled` is `true`, `deferred` is
  never set, `flying()` unchanged) — no behaviour change.
- the worker never parks with a batch pending (`flush`, `host.rs:6076-6130`), so
  `settle`, `settle_now` and the value waits are always woken.
- `late_met_known` and `land_before_remap` both scan a deferred batch's writes, so a
  title write that is about to land is "met", not "missed".
- fences are still only signalled once the bytes are in title memory, uniformly one
  landing later (`card_done`, `Late::Signal`, `FINISHED` all from the applied batch).

Known limits, on purpose:
- the "one landing" bound is best-effort: a landing that takes a new batch before the
  old one is applied moves the work on rather than off it. The stat line prints the
  age mean **and the longest**, which is how that gets checked in play.
- the fetch is still executed on the landing after, not overlapped with the card
  running the next frame. A true overlap needs `relay_card_back` split into a submit
  token and a wait/merge; that is the next step if this shows no gain.

Watch in the log: `read-backs done by the landing after ... per frame`, the landed
age, and whether `copying back` in the fps line falls below the 18–19 ms it has sat
at in every run so far.

---

# 2026-12-01 (afternoon) — what ScarlettPort runs, against what we run

ScarlettPort (`ZigZagBoi1/ScarlettPort`, 1.9k stars) is the same upstream rebased onto
v2026.11.29.05, with a launcher and its own default switches. Their measured result:
**16–17 fps standing, 11–13 walking** on an RTX 3060 12 GB + Ryzen 5 5600X, Series S,
processor-bound; 29–32 on screen with FSR 3 frame generation. Ours in the dense scene:
**12.8 fps median, 9.4 p10**. Their own README calls 30 fps the remaining goal, so nobody
has crossed it; their copies are **84 MB a frame** against our **59 MB**, i.e. we are ahead
on the copies and behind on what the frame *waits* for.

**Their 41-switch preset sets 41 switches we set none of.** Our launcher's whole tuning
list is 15 lines. That is the finding: not their code, their configuration.

## The one group that aims at our measured bottleneck

`copying back` costs us 18–19 ms every frame for 1.2–1.5 MB.

| Switch | Theirs | Ours | What it does |
|---|---|---|---|
| `VICTORY_WC_NO_BACK` | 1 | off | leave the shader writes of **big** write-combine copies on the card — no read-back for them at all |
| `VICTORY_WC_NO_BACK_MIN_KB` | 1024 | 0 | the cutoff that makes it safe: copies under 1 MiB still come back |

This is the upstream's own answer to the same bill, and the cutoff exists for a measured
reason (comment at `shadow.rs:3827`): with **every** copy left on the card, "the 4070 SUPER's
cutscenes went near black — small results the title reads back, such as exposure, came back
stale". 1 MiB keeps the small ones. This is the console-faithful deferral in switch form,
written by someone else, already merged — test it before writing any more code.

Alongside, from the same group: `VICTORY_CARD_STEPS=2` (compare and merge stages on the
card, with exact declaring-flight waits), `VICTORY_CARD_REHASH_RUNS=1` (rehash touched
pieces in runs, not a pass per range), `VICTORY_JOIN_COPIES=1` (join consecutive
non-overlapping title copies), `VICTORY_CARD_BUFFERS_MIN_KB=64` (their value; our floor is
512 KiB, so eight times smaller copies go card-side).

## The texture group (our 16.9 GB a session, 370k unmapped passes)

`TEXTURE_STAGE_MS=24` (ours 250 — one staging pass may occupy 250–750 ms of a frame),
`UPLOAD_AHEAD=1`, `PRELUDE_UPLOADS=1`, `TABLED_REREAD=1`, `SHOW_AFTER=1`, `SHOW_NEW_LATER=1`,
`SLOT_EVICT=1`, `SAMPLED_MARKS=1`, `TEXSPK_PASS_MS=8`, `RIPE_BLOCKS=0`, `POOL_SMALL=0`,
`QUEUE_HOST_TEXTURES=0`. Their README is explicit that `SAMPLED_EVICT` stays **0** because
foliage flickered with it, so that one is not a candidate.

## The frame-thread group

`THIN=1` with `JOIN_PARTS=8` (list calls translated by our own threads: our diag run
measured **2,730 calls in 30.6 ms a frame** when it was on, and our launcher does not set it),
`MAP_THREADS=1` + `SOFT_VIEWS=copies` (views kept in books, fewer map/unmap), `PASSES_HOT=1`,
`HELPER_PRIORITY=1`, the five heap-sync switches (`HEAP_SYNC_FIRST`, `SYNC_IN_PLACE`,
`SPANS_QUICK`, `SYNC_FINE`, `HEAP_SYNC_AT_SUBMIT`), `BUDGET_PACK=1`, `ALLOCATOR_TRIM=1`,
`INDIRECT_WINDOW=1` + `INDIRECT_BATCH=2`, `WC_NO_BACK` above.

## What we should not take

- `SAMPLED_EVICT=1`: their own note is flicker on foliage.
- `RELAY_COPY=1`: we A/B'd it, 18.5 against 18.0 ms; their performance audit also flags it
  as only trustworthy with `FETCH_CHECK=1` (the torn-piece checker, `host/torn.rs` in our
  tree, off by default).
- `LEVELS_ON_DEMAND`: our tree already turns it off at 12 GB, same as their explicit 0.
- Their `landed lists reset aside` (PR #587, +20 lines, 15–22% shorter frames) is **already
  in ours**: `host.rs:8611-8614`, "Published: the helper thread does it, poked by every
  landing". That is one of the reasons we are ahead on copies.

## Order of experiments, when there is a machine free

1. `WC_NO_BACK=1` + `WC_NO_BACK_MIN_KB=1024` alone. Watch `copying back` (18–19 ms) and the
   picture: stale exposure or a black cutscene means the cutoff is too low, 2048 next.
2. Same run plus `CARD_STEPS=2` + `CARD_REHASH_RUNS=1` + `JOIN_COPIES=1`.
3. The texture group, with the queue line and MB/frame watched, one at a time.
4. `THIN=1` + `JOIN_PARTS=8` (+ `MAP_THREADS=1`, `SOFT_VIEWS=copies`).

## Correction (2026-12-01 13:30): the preset is already ours

The table above was written from the launcher script alone and it is **wrong**: the launcher's
15 lines are extra overrides, and the engine's own `play` mode sets a 48-switch preset from
`apps/victory/src/play.rs:55` (`SETTINGS`). The run header prints the effective set, and there
it is — `THIN=1 JOIN_PARTS=8 RELAY=2 RELAY_COPY=1 WIDE_BACK=1 CARD_REHASH_RUNS=1 JOIN_COPIES=1
CARD_STEPS=2 CARD_BUFFERS_MIN_KB=64 INDIRECT_WINDOW=1 INDIRECT_BATCH=2 UPLOAD_AHEAD=1
SHOW_AFTER=1 MAP_THREADS=1 TEXSPK_PASS_MS=8 PASSES_HOT=1 HELPER_PRIORITY=1 WC_NO_BACK=1
WC_NO_BACK_MIN_KB=1024 SOFT_VIEWS=copies TEXTURE_POOL=1 RIPE_BLOCKS=0 TEXTURE_NO_WAIT=1
TEXTURE_CATCHUP=1 TEXTURE_STAGE_MS=24 LEVELS_ON_DEMAND=0 PRELUDE_UPLOADS=1 SHOW_NEW_LATER=1
POOL_SMALL=0 TABLED_REREAD=1 QUEUE_HOST_TEXTURES=0 HEAP_SYNC_FIRST=1 SYNC_IN_PLACE=1
SPANS_QUICK=1 SYNC_FINE=1 HEAP_SYNC_AT_SUBMIT=1 SLOT_EVICT=1 SAMPLED_MARKS=1 SAMPLED_EVICT=0
ALLOCATOR_TRIM=1 BUDGET_PACK=1`.

That is ScarlettPort's whole preset, value for value. There was never a configuration gap to
close, and the three experiment groups written into the launcher were therefore no-ops (they
are commented out again). What remains different between the two projects is not switches:
their rebase is newer than our last merge, their docs measure **core-seconds a frame**
(0.53, of which 0.16 is the title's own code — a metric worth adopting because it does not
move with the scene), their launcher has an F2 "what limits fps" panel, and they carry a few
patches we do not (a fair texture queue that the rebase dropped, BVH input skip, a D3D12
out-of-memory retry).

Consequence for the measurements: `WC_NO_BACK=1` with a 1 MiB cutoff **was on in every run
above**, which is why `copying back` sits at ~1.2–1.5 MB and 18–19 ms — that residue is the
small copies the cutoff deliberately keeps faithful, not something a switch can remove.

## The debug-layer switch, and why the crash run measured nothing (2026-12-01 13:50)

`VICTORY_D3D12_DEBUG` only enables the layer in a **diagnostics** build
(`host.rs:1359`, `cfg!(feature = "diagnostics") && switch`) and the info queue that prints the
messages is made beside it (`host.rs:1512`), read on failure by `fail()` (`host.rs:1243-1248`).
Two reasons the 13:14 run produced nothing:

1. it ran the **release** binary, where the switch is compiled out;
2. the switch was not in `play.rs`'s `KEPT`, so the stale-switch sweep removed it before the
   title started — the same trap the timeline switches hit on 2026-11-30.

Both fixed: `VICTORY_D3D12_DEBUG` is in `KEPT`, and `target/diag/ZX.exe` is deployed as
`ZX.exe` with the release build kept as `ZX-release.exe`. `VICTORY_D3D12_GBV=1` (GPU-based
validation, `host.rs:1367-1376`) is the follow-up if the layer names nothing.

## Prompts: one tile, both devices (2026-12-01 14:30)

The prompt atlas is a static file: `VICTORY_REPLACE_STREAMS=data.rpf@293433344=<user>\input_icons_kbm.gfx`
serves it in place of the retail `input_icons` movie. Nothing about it is dynamic, so the title
cannot switch icon sets with the device. Two things were therefore fixed in the atlas itself.

**Labels now come from the player's bindings.** They used to come from a hard-coded stand-in pad
map (`BUTTONS`, mirroring `victory-hle`'s emulated gamepad), which is why eight prompts were
wrong: A showed ENTER (bindings: Shift, Enter), B showed BACKSPACE (R), X showed X (Space),
Y showed TAB (F), LB showed Q (Tab), LT showed E (right mouse), RB showed Z (Q), RT showed C
(left mouse). `--bindings <bindings.ini>` takes the first key listed for each pad control.

**Both halves on one tile.** Keeping the retail pad art is impossible: the stream is exactly
28148 bytes, and the retail art alone is 15226 of them (131 DefineShape3 + 38 DefineSprite) with
12922 of non-art tags — zero spare. So `--both` replaces the art as the default mode does and
composes badge (pad) + key art inside the 64x64 slot: badge at x 1..27, key art fitted to 34x56
at x 29..63. Shapes are shared across sprites (64 distinct for 38 prompts), which pays for the
badges: 23607 unpadded, 4541 under the cap.

Regenerate (default = keyboard only, `--both` = both, always add `--bindings`):

    python3 -I tools/gfx_input_icons.py <game>\data.rpf <out>.gfx \
        --font BarlowCondensed-SemiBold.ttf --bindings <user>\bindings.ini [--both]

Kept for a one-file revert: `input_icons_kbm.prev.gfx` (before this change, wrong labels),
`input_icons_kbm.kbdonly.gfx` (correct labels, keyboard only).

## Prompts: why they cannot resize themselves, and the diagonal tile (2026-12-04 22:10)

The prompt icons are not a texture atlas but a **static Scaleform movie** (GFX v42,
28148 bytes, `data.rpf@293433344`). Each exported sprite draws its art at geometry baked
into the movie: a 64-unit slot per prompt, a row that leaves 33 units before a slot and
50 after it, and the prompt's text after the spare units (x 114 for this layout). The
layer's `VICTORY_REPLACE_STREAMS` reads the replacement **once at boot** (`dstorage.rs`,
`LazyLock` + `served`) and serves those bytes for that stream, so nothing can resize or
swap icons at runtime — not with this hook, and not by editing the atlas, because the
drawn size is a placement matrix in the movie, not the artwork's pixels. Anything that
changes per device or per label has to be composed at build time.

So the composite is sized at build time instead. `tools/gfx_input_icons.py
--both-diagonal` stacks the pad badge over the key art instead of sharing the 64 units
side by side.

The first attempt used the spare units after the slot (badge 48x48 at the slot's
upper-left, key art 60x60 ending at x 112, before the x 114 the row was thought to leave
for the text). That is wrong for **list** prompts: their label starts at the slot's own
right edge, x 64, not after the spare units, and one sprite is used by both list and
action prompts. The keycap covered the label's first letter. So x 64 is a hard ceiling
and the diagonal is now slot-safe: nothing is drawn at x >= 62.

| layout | badge | key art | span | clear of x 64 |
|---|---|---|---|---|
| `--both` | 26x26 | 34x34 | 1..63 | 1 u |
| `--both-wide` | 36x36 | 54x54 | 0..94 | overlaps |
| `--both-diagonal` (slot-safe) | 22x22 | 42x42 | 0..62 | 2 u |

The badge box is the slot's upper-left 22x22 (x 0..22, y 1..23, circle r 11 at (11,12)),
the key box its lower-right 42x42 (x 20..62, y 21..63). The boxes overlap in x 20..22 and
y 21..23, but the badge's ink there is outside its circle, so the shapes stay apart:
measured over all 38 prompts, the closest badge/key ink is 3.6 px (the Menu bars against
the ESC keycap's rounded corner) and the badge's deepest ink in the shared y 21..23 band
ends at x 17.9 against key ink starting at x 23.0. 23547 unpadded, 4601 under the cap;
the size ladder (key 42 -> 40 -> 38, then badge 22 -> 20, then shoulder letters/centre
dots) is not reached. The same ladder is why the 64-unit height is not the limit either.

Deployed as `%LOCALAPPDATA%\victory\input_icons_kbm.gfx` (the previous file kept as
`input_icons_kbm.bothwide-prev.gfx`).

### The tile that replaced the two-glyph prompts (2026-12-05)

At prompt size a keycap plus a separate pad badge cannot both be read: the badge was
22 units in a 64-unit slot, about 8 px on screen. The composite is now one white keycap
tile (54x54, 10 units clear of the label at x 64) with the pad control as a short
abbreviation in its top-left (`A B X Y LB RB LT RT LS RS DP MENU VIEW`) and the keyboard
key, mouse icon or arrow in its bottom-right. Measured honestly at true prompt height:
clear at 30 px, readable only as shapes at 22 px, and no text at all at 18 px - the list
prompts are that small, so the pad hint there is decorative. `--both-tile` in
`tools/gfx_input_icons.py`; 20 707 unpadded of the 28 148-byte stream.

## 2026-12-02: the merge, and the hair

Merged `upstream/main` (550 commits, 16 files of conflicts) into the ZX fork. It is
93% on-goal upstream work (GPU memory/copy 31%, other GPU correctness 22%, shader/JIT
19%), and it independently merged several forks we had ported, so it was taken whole
rather than as ~10 cherry-picks. What we kept by hand: the `listtrace` ring and every
record site, the twin-copy bounds guard, `JOIN_BARRIERS`, `LAND_BATCH`, the SIMD
detiler, `READBACK_LATE`, the WDDM pressure guard, PSO crash survival, and
`bindings.ini` driving the stand-in pad. `victory-gpu` went from 928 to 1106 tests.

### Named and fixed after the merge

- **Pipeline compiles that never return.** A run froze 6+ minutes: seven
  `CreatePipelineState` calls never came back (`compiles: 7 running, 1613 started,
  1606 finished`), fifteen more crashed the driver's compiler (pattern: hair/strand
  pipelines). `Pending::make_with` built inline on the title's own thread, so the
  per-frame budgets could not help. Now: a watchdog abandons a build past
  `VICTORY_PIPELINE_GIVE_UP_MS` (10 s), the key goes to `pipelines/gave-up.txt`, a key
  seen twice is skipped from the start, `made` always beats a give-up, inline builds
  are capped at one and refused once the pool is stuck. Three reviewer passes found
  four real defects in the first version.
- **Prompts.** The merge switched on the hook that redraws the icon movie with
  keyboard-only caps, painting over the both-device replacement atlas. It now stands
  down when a replacement stream serves that movie (`dstorage::replaces`).
- **One key table.** The title was also given the raw key device and applied its own
  stock keyboard table, so F1/tooltip (`bindings.ini`) and the working key disagreed.
  With a bindings file set, it now gets the pad only.
- **Sprint.** `mnk::key("SHIFT")` is the generic 16, the input path only ever reports
  sided codes (0xA0/0xA1). Fixed with `same_vk`/`same_key`; `LSHIFT`/`RSHIFT` etc. are
  names too.

### Hair and beards: long spikes (open)

After the merge, every character's hair and beard render as long spikes fanning out
from the skull. Ruled out by run: `WC_NO_BACK=0`, `UAV_FOLD=0`, `CARD_ALL=0`,
`MESH_TEST=skip` (streaks stayed, characters vanished - hair is mesh-drawn). The
landing/shadow audit (`land.rs`, `shadow.rs`, `host.rs`, `watch.rs`) came back sound.
The **pre-merge binary renders hair clean** (`0 - PLAY GTA6 (ZX) PREMERGE.cmd`, its own
`VICTORY_CACHE_DIR`), so the merge caused it.

Prime suspect: `44219270` *(Shaders: multiply all three PSV0 thread dimensions and keep
output maxima in mesh_stride)*. It is the only mesh-shader change in the merge, and it
changes the stride multiplying `SV_GroupID.x` for the console's `v5` input from the
first PSV0 dimension to `X*Y*Z`. Hair is the title's 2D-group mesh work: with a larger
stride, `groupId * stride` lands past the group's own count and the shader writes
vertices into the wrong slots. `VICTORY_MESH_STRIDE_X=1` restores the pre-merge rule
(keyed, so a cached translation cannot answer for the other rule). One run decides it.

If that is not it, the next candidates in the same file pair, in order:
`844200e9` (dword scalar/buffer accesses dropping two low address bits - a wrong
address is a wrong vertex), `171c1023` (packed Z offsets in 3D shader samples),
`033c372c` (packed word to all four channels stored as an integer).

### Hair spikes: `VICTORY_MESH_STRIDE_X` tested and ruled out

`VICTORY_MESH_STRIDE_X=1` (the pre-merge stride rule) did **not** change the spikes, so
`44219270` is not the cause — either the title's mesh programs run 1D groups (where the
rule is identical) or the fault is elsewhere. That leaves the merge's draw path
(+1397 lines in `draw.rs`) and the rest of the shader translation.

Three candidate binaries are built and deployed, each reverting exactly one upstream
commit, each with its own cache folder (switching between them would otherwise
retranslate everything every time). Test in this order:

| launcher | reverts | why it is a candidate |
|---|---|---|
| `0 - PLAY GTA6 (ZX) HAIR CAND A.cmd` | `63e48587` lower `ds_permute_b32` and `ds_nop` | strand hair gathers across lanes; a wrong permute is a wrong vertex |
| `0 - PLAY GTA6 (ZX) HAIR CAND B.cmd` | `844200e9` dword scalar/buffer accesses drop two low address bits | a wrong address is a wrong vertex |
| `0 - PLAY GTA6 (ZX) HAIR CAND C.cmd` | `171c1023` packed Z offsets in 3D shader samples | positions read from 3D textures |

Each start pays its own one-off warm-up. **Clean hair on any of them = that commit is
the bug.** If all three are still spiky, the next step is the draw path, not the
translator: compare `draw.rs`'s mesh/vertex submission against
`git show zx/backup-pre-rebase:crates/victory-gpu/src/draw.rs` (the pre-merge binary
renders hair clean, so the fault is inside this merge).

Branches kept: `zx/r-63e4`, `zx/r-8442`, `zx/r-171c` (one commit each on top of `main`).

### 2026-12-02 (evening): a repeatable start, the cap, and the offline shader diff

**One starting spot.** The title keeps a versioned file per save slot
(`SARC0000` manual, `SARC0015` autosave) and auto-loads the newest: every run
ended in a different place, so no two measurements were comparable. It has no
quit, so it is always terminated. Now `scripts/zx-save-reset.sh capture` freezes
the save tree and the launcher mirrors it over the live saves before each start
(`robocopy /MIR`), with the **autosave slot removed**: the only save left is the
manual one, so the game always resumes the same spot. Any autosave a run writes
is deleted at the next start. Backups live in `<profile>/save-backups`.

Two mistakes worth remembering: fabricating an autosave version (copying the
manual save's files under the autosave slot) makes the loader refuse the slot
("COULDN'T LOAD"); and restoring the player directory's *contents* over `saves/`
flattens the `saves/<slot>/<player>/…` level, after which the game reports no
saved games and prunes the slot. `capture` now refuses a tree without a slot
directory.

**`VICTORY_TEXTURE_MAX_DIM=512` is final.** Same route, same start, only the cap
changed: frame median 77.3 → **72.5 ms**, fps 12.9 → **13.8**, copy-back 25.2 →
**20.0 ms**, copies unchanged (29 → 28 ms), card 50.1 → 53.5 ms. The gain is in
the copy-back wait, not the copies; the card pays ~3.4 ms of it back.

**Copy traffic is the wall, and it is fragmented.** ~68 MB a frame in ~7 500
ranges (≈3 KB each) for 28 ms — per-range cost, not bandwidth. To decide whether
that is *first* copies (placement/DirectStorage removes them) or *re-copies*
(eviction/mip policy), `VICTORY_COPY_CLASS=1` logs, in the diagnostics build:
first vs re-copy bytes and counts, plus how many destinations were copied once,
2-9, 10-99, 100+ times.

**Hair, offline.** `VICTORY_SHADER_SAVE=<dir>` writes every console shader and
its translation; `crates/victory-shader/examples/translate` translates a
directory offline; `scripts/zx-shader-diff.sh <dump> [<premerge worktree>]` feeds
the same bytes to the pre-merge translator (worktree at `f06a4897^1`) and the
merged one and lists the shaders whose output differs. That names the faulty
lowering without a single run — reverting whole translator commits is dead
(each revert made the driver's compiler hang on 28-47 compute pipelines).

### Saves the owner keeps: `save-safe` (2026-12-14)

Mirroring the golden tree at every start is right for benchmarking and fatal for
playing: the run overwrites the live tree, so a session of the real game loses
its progress. `scripts/zx-save-safe.sh save` therefore copies the live saves to
`%LOCALAPPDATA%\victory\save-safe\<UTC timestamp>\`, `restore [name|latest]`
puts one back, and `list`/`status` show what is stored and whether the live tree
still matches the newest snapshot.

The store is the owner's: `save` and `restore` are its only writers, and only
when he asks for it. The bench harness, the launchers and `ZZZ` neither read nor
write it, and it never touches `save-golden*`. A snapshot is finished only when
its `manifest.txt` (source, timestamp, file count, bytes, per-file `sha256`) is
written last, so a half-written one never appears; `restore` refuses a snapshot
whose manifest or hashes do not check out, and first keeps a
`<timestamp>-prerestore` copy of the live tree, so a restore can itself be undone.

**Shared with the launcher.** `ZeeX-Launcher`'s Save manager writes the same store and reads the
same `manifest.txt` (`source`, `created`, `files`, `bytes`, optional `title`, then per-file
`sha256`), so either tool lists the other's snapshots; the launcher's whole-tree backups carry a
`title:` line and this script prints it in `list`. The verifier treats any `key: value` header
line as metadata and requires every other line to match `^[0-9a-f]{64}  `. The lock is
`<store>/.lock` as a directory (`mkdir` succeeds or it is held, a `pid` file inside names the
holder, and one older than ten minutes is stale and broken), because the launcher's runtime has
no `flock`. Legacy per-container snapshots from the previous launcher build carry
`scope: container=<dir>` and this script refuses to restore one, since a partial snapshot
restored over the whole tree would wipe every other container. A snapshot with no scope line is
a whole tree and either tool restores it.

### The copy wall is re-copies, not first copies (run 20261202-132044)

`VICTORY_COPY_CLASS=1`, diagnostics build, same fixed start:

```
2.0-4.7 MB in 3-6 first copies,  45-51 MB in 586-660 re-copies;
destinations copied once 421-481, 2-9 times 71-80, 10-99 times 0, 100+ times 0;
~500-560 destinations, 1.2 ranges a copy
```

So **~95% of the 28 ms copy cost is re-copying host copies that already
exist**, and almost every destination is copied once or a few times a frame —
not a handful of churners. Placement/DirectStorage would only remove the
3-6 first copies (2-5 MB), so that is not the fix. The question becomes why
45-51 MB is considered written every frame: the write tracking (write watch,
`VICTORY_RANGE_MEMO`, the held-level bookkeeping) is the place to look, not
the allocation policy.

The same run dumped 3909 console shaders: 32 `InterpolateStrands`, 7
`HairStrand` and 1 `VisHair` carry the strand-hair pipeline's names (see
`docs/hair-shaders.txt`). 3681 of the 3909 differ between the pre-merge and
merged translators, so a byte-level diff cannot point at the spikes; the
comparison has to be at IR level on those 40.

### Hair, offline: what actually differs (no runs)

`tools/zx_shader_parts.py` compares two translators' DXIL for the same console
shader **part by part** instead of byte by byte, because a byte diff said 3681 of
3909 differ and that says nothing. A DXIL container is a set of named parts
(`DXIL` bitcode, `ISG1`/`OSG1`/`PSG1` signatures, `PSV0` state, `STAT`, …).

Across all 3909 shaders translated by both the pre-merge and the merged
translator:

```
3544  DXIL            (instruction selection only)
 137  DXIL,PSV0
 228  identical
```

and across the **40 strand-hair shaders** (`docs/hair-shaders.txt`: 33 compute,
5 vertex, 2 pixel):

```
  40  DXIL            (no signature and no PSV0 change at all)
```

So the merge did not change the shader's **signatures, interpolation modes, PSV
thread-group dims or PSV runtime flags** for hair. It says nothing yet about
resource bindings that live as metadata *inside* the `DXIL` bitcode
(`!dx.resources`/`createHandle`, which a reflection-less SM6 container keeps out
of `PSV0` — the reviewer caught that overclaim), nor about host-side pipeline
state in `pipeline/host.rs`. The honest statement: the artefact is not a
signature/PSV problem, and the remaining candidates are (a) binding metadata in
the bitcode, (b) instruction selection, (c) something outside the shader.

Next, offline, before any IR text diff: compare the `dx.resources`/`createHandle`
metadata of the two `DXIL` blobs for one strand shader (e.g. `VisHair`,
`b6df66af105d8b2d`) — if that is identical too, instruction selection is earned.

Next, offline: disassemble the two DXIL of one strand shader (e.g. the `VisHair`
compute `b6df66af105d8b2d`) and diff the IR. `llvm-dis` from
`rustup component add llvm-tools-preview` reads LLVM bitcode; if it refuses the
DXIL container, the fallback is a small IR text dump inside `victory-shader`
(both trees carry the same example, `crates/victory-shader/examples/translate`).

### The strand shaders, disassembled (offline)

`scripts/zx-ir-diff.sh <stem>` turns the two translations of one shader into LLVM
IR with `dxc -dumpbin` (Windows SDK, 10.0.26100.0) and compares an opcode
histogram, because the raw IR diff is drowned in label renumbering.

First results, all three strand programs sampled:

| shader | what changed |
|---|---|
| `b6df66af105d8b2d.compute` (VisHair) | `and` +11, `bitcast` −19, `br` −10 |
| `1df91ec81a678fd0.vertex` (HairStrand) | `and` +22, `bitcast` −14 |
| `006d583a371f22ec.compute` (InterpolateStrands) | `and` +102, `fsub` −7, `xor` +7 |

No `dx.op` is added or lost. Spot-checking the handle-producing chains behind
the three largest deltas shows the same resource in both builds (same heap
index, same `ResourceProperties`), so for those sites the merge changed only how
the arithmetic leading into the load is written — not which buffer is read. (The
histogram alone could not prove that: it counts calls by name, so a changed heap
index literal would be invisible.) The
added instructions in the vertex shader are dominated by masks:

```
24 ×  and i32 %n, -4        (align an address down to 4 bytes)
 9 ×  and i32 %n, 255       (a byte out of a packed word)
 3 ×  and i32 %n, 65535,  13 × lshr 16, 9 × shl 16
```

The `and …, -4` family is the shape of upstream `844200e9` ("dword scalar and
buffer accesses drop the two low address bits, as the console does"). Reverting
that commit hung 47 compute pipelines, so a blunt revert is out — but the
question is now narrow and answerable offline: which buffer/offset do those
masks apply to in the HairStrand vertex program, and does the console apply them
there too? A mask on something byte-granular is exactly how strands get pulled
to the wrong vertex.

### foxhound is the live upstream (and the `and -4` hair lead died)

`readmet3xt-lab/foxhound` (3 298 stars, pushed daily) is **the same codebase**: the
same `victory-*` crates, the same `VICTORY_*` switches, and it ships `victory.exe`.
Its history has no common ancestor with ours (565 squashed commits), so a git
merge is out; porting is file-level. Their `docs/status.md` reports **33.3 ms
median (30 fps) at 1440p DLSS Quality on a 12 GB RTX**, with copies still
costing 17–25 ms a frame — the same wall we have at 28–30 ms, but with a card
time 3–4× smaller than ours (≈15 ms vs our 53–57 ms).

One difference is already visible and is ours, not theirs: our play defaults
carry `VICTORY_CARD_STEPS=2`, `VICTORY_CARD_ALL=1`, `VICTORY_CARD_CPU_FILE=1`
from the merged bench set, while upstream's own comment says the card steps are
"off by default" (`crates/victory-gpu/src/host/card_steps.rs:10`). Those are
GPU-side work items — steps on the card, card-side compares — and our card is
the anomaly, so restoring upstream's defaults is the next test.

**Hair: the `and -4` masks are a dead end.** Traced in
`1df91ec81a678fd0.vertex.main.ll`: the masks apply to `%16 = mul i32 %15, 336`
plus struct fields (88, 84, 96, 100, 104, 108, 124, 128), i.e. `index * 336 +
field` on a `ByteAddressBuffer`. 336 and every field are already multiples of 4,
so `and …, -4` cannot change the address — it is not what displaces strands. The
remaining hair difference is elsewhere: the strand programs differ in packed-field
extraction (`and 255`, `lshr/shl 16`) and in how many `legacyF16ToF32` calls they
make (111 → 107 in `InterpolateStrands`).

### The card-side defaults test (armed), and what foxhound's 30 fps means

Armed: `--set VICTORY_CARD_STEPS=0 --set VICTORY_CARD_ALL=0 --set VICTORY_CARD_CPU_FILE=0`
on the launch line (`--set` lands after `SETTINGS`, so it needs no `KEPT` entry —
the environment route would be swept).

Reviewer notes to read the run with:

- `CARD_CPU_FILE` is **dead in production** (its only readers are inside
  `#[cfg(test)]`), so its flip is a no-op; the run really tests the other two.
- `CARD_STEPS=0` is correctness-neutral (stage 2 is documented as
  value-preserving) but it *trades* GPU copy-engine work — 2 000–5 000 small
  fills a frame through an intermediate buffer — for CPU waits. So judge it by
  median frame time **and** the submitting thread's wait, not by card time.
- If the card's 53–57 ms does not fall, the next suspects are the per-frame
  card compares (8 843 pieces) and the mesh/pipeline counts, not this stage.

foxhound's headline numbers, for calibration: **33.3 ms median, mean 34.4 ms,
97 of 1 175 seconds at 40 ms or more** at 1440p DLSS Quality on a 12 GB RTX —
with the same 17–25 ms of copies we have. Their "100 fps" reports are frame
generation showing 3–6× the rendered frames (`VICTORY_FRAMEGEN_FRAMES` up to 6
on RTX 50), not a 100 fps render. What we have not adopted from them: the
guard-by-page work (`VICTORY_GUARD_PAGES_MOST`/`_HOT_MS`, a write fault opening
4 KiB instead of the whole block), the read-only skip (`VICTORY_GPU_RO_SKIP`
on by default), pass leave-out by hash (`VICTORY_LEAVE_OUT=<16-hex>,…`) and the
title-profile machinery behind it.

### The card-side defaults were right (run 20261203-061337)

Measured with `CARD_STEPS=0 CARD_ALL=0 CARD_CPU_FILE=0` (and, unluckily, 3 957
shaders retranslating because the release binary changed — the pipeline library
loaded, the shader cache did not):

```
frame 85.6 ms   preparing 50.3   copies 29.6 / 76 MB   copy-back 13.8 (was 20.7)
GPU (fence) 26.4 ms (was 6-8)   card 55.3 (was 56.6)   submitting 81.4 (was 63)
```

Three conclusions:

- **`CARD_ALL=1` is load-bearing.** With it at 0 the shaders read title buffers
  over the bus and the card's own work in *our* submissions jumps 6–8 → 26 ms.
  That is exactly the fault the switch exists for.
- **`CARD_STEPS=2` is load-bearing on the CPU side too.** At 0 the submitting
  thread goes 63 → 81 ms; the card work it moves is cheaper than the wait.
- The only gain was copy-back 20.7 → 13.8 ms, i.e. ~7 ms, against ~18 ms lost.

So the merged bench set's card defaults stay. `CARD_CPU_FILE` remains test-only.
The card's 55 ms is therefore not self-inflicted by these switches, and the next
work is not another switch: it is foxhound's guard-by-page / read-only-skip work,
which targets the 28 ms of copies directly.

### Three translators, one shader (offline)

With `dxc -dumpbin` on each translator's output for the same console shader, the
hair generator `InterpolateStrands` (`006d583a371f22ec.compute`) reads:

| op | pre-merge | merged | foxhound |
|---|---|---|---|
| total instructions | 6 696 | 6 795 | **6 530** |
| `and` | 316 | **418** | 300 |
| `legacyF16ToF32` | 111 | 107 | **72** |
| `dx.op.unary.f32` | 176 | 176 | **124** |
| `select` | 687 | 694 | 663 |
| `createHandleFromHeap` | 15 | 15 | 9 |

So the merge added masks and dropped a few f16 conversions, while foxhound's
newer translator goes further in a different direction (half the f16
conversions, a third fewer unary ops, fewer handle creations). The merged
output being *more* masked than both neighbours is the thing that stands out,
but the masks traced so far (`index × 336 + field`) are no-ops on 4-aligned
fields.

Three-way comparison is now reproducible for any shader:
`/mnt/d/tmp/fox` holds foxhound's tree with the same `translate` example added
(their `translate` is public), so `dxc -dumpbin` on `pre` / `main` / `fox`
outputs gives the table above per shader.

### Hair, offline: the f16 half selection moved (and align4 is a no-op)

Two hypotheses tested by reading IR, no runs spent:

**`align4` is a no-op for the strand data.** 132 `and i32 %x, -4` sites in
`InterpolateStrands` exist only in the merged translator (pre-merge 0, foxhound
0). Tracing their operands: the masked values are already 4-aligned by
construction — `index × 336 + field` with 4-aligned fields, and where two
runtime values are added, one of them is itself masked (`and 65532, …`,
`and 524284, …`). So `VICTORY_VMEM_ALIGN4=0` would delete redundant masks and
change no address. Not the bug; the reviewer's warning (check before running)
saved that run.

**The f16 half selection changed.** Grouping each `legacyF16ToF32` call by the
shape of its operand:

| operand shape | pre-merge | merged |
|---|---|---|
| `and %x, 65535` (low half) | 16 | **6** |
| `lshr %x, 16` (high half) | 19 | **25** |
| total conversions | 110 | 106 |

Ten conversions moved from the low half to the high half; four conversions
disappeared. `f16_nearest`, `f16_operand` and `f16_toward_zero` are byte-identical
between the two trees, so the change is upstream of them — in how the packed
pair's halves are selected, which is exactly the kind of off-by-one-half that
would put a strand point on the wrong strand.

Next: read who feeds those conversions in both IRs (the value before the
`and`/`lshr`), and find the emitter that chooses the half; `033c372c` ("a packed
word written to all four channels is stored as an integer") is the commit whose
revert hung 28 compute pipelines, i.e. later commits depend on it — read it
rather than reverting it.

### Now we can read the console shader itself

`crates/victory-shader/examples/disasm.rs` decodes a `.cdxil` with the crate's own
RDNA2 decoder (`gfx10::decode`) and prints each instruction with its `opsel`,
`opsel_hi`, SDWA selectors and sources. On `InterpolateStrands`
(`006d583a371f22ec.compute`, 2 996 instructions):

```
03d0  v_cvt_f32_f16  dst=v48 ... src=[s0]
0504  v_cvt_f32_f16  dst=v56 ... src=[v14]                  low half
0508  v_cvt_f32_f16  dst=v57 ... src=[v14] sdwa_src_sel=[5] high half
0524  v_cvt_f32_f16  dst=v58 ... src=[v15]                  low half
0528  v_cvt_f32_f16  dst=v59 ... src=[v15] sdwa_src_sel=[5] high half
```

So the console deinterleaves a packed f16 pair with **SDWA** (`src_sel` 5 = the
high 16 bits), not with `opsel` — every conversion here is VOP1, where `opsel` is
not even encoded. Only two of the 16 conversions read the high half.

Checks done on the translations since: both trees handle SDWA (15 `sdwa` sites
each); the ordering low-then-high is the same in both IRs; the extra `and -4`
masks are no-ops. The remaining divergence is *which* values reach the
conversions (merged: ten fewer from `and 65535`, six more from `lshr 16`), and
every f16 helper (`f16_operand`, `f16_nearest`, `f16_toward_zero`, `half_fsrc`,
`write_half`, `low_half`, `round_half`) is byte-identical between the trees — so
it is made by another lowering that reaches that code.

Next, offline: bisect the merge's shader-crate changes **by function group**,
using `crates/victory-shader/examples/translate` as the oracle: copy premerge
versions of a function group into our tree, build the example (no game), translate
this one shader, and compare the f16 signature (`and 65535` / `lshr 16` counts,
16/19 vs 6/25). Whichever group flips the signature contains the change.

### The hair spikes are an optimiser pass (found)

`VICTORY_SHADER_OPT=32` — every module pass off, the lowering-time `FIRST`
switch kept exactly as the default build has it — renders **clean hair**. The
default (`447`, every pass but `WIDE`) renders the spikes. So the merge's
translation is fine; a pass over the emitted module corrupts it.

Bits, for the bisect (`emit/bitcode/opt.rs`): `DEAD 1`, `FOLD 2`, `REUSE 4`,
`FACTS 8`, `LOADS 16`, `FIRST 32` (lowering, not a pass), `WIDE 64`,
`LICM 128`, `BARRIERS 256`. Default `447`.

Next: add passes back from `32` until the spikes return. The passes that move
values between places — `REUSE` (one instruction for one value) and `LOADS`
(one read for one place, store-to-load forwarding, non-aliasing read reuse) —
are the ones that could conflate a low-half read with a high-half read of the
same operand, which is the shape of the difference already measured (ten
conversions fed `and 65535` becoming `lshr 16`, four vanishing). Tested first:
`32 | REUSE | LOADS` = `52` — hair **clean**, so those two value passes are
exonerated. Remaining suspects: `DEAD 1`, `FOLD 2`, `FACTS 8`, `LICM 128`,
`BARRIERS 256`; next mask `35` (`FIRST|DEAD|FOLD`).

The 52 run also rebuilt every pipeline (the shader-opt value is in the cache
key): `made=2510`, and for a while the overlay said "39 shaders still compiling,
missing objects" with white blocks over the character — that is the compile
queue, not corruption.

### The blocks in the bisect screenshots are missing objects, not the pass

A `VICTORY_SHADER_OPT` change rekeys the shader cache, so every step rebuilds the
whole pipeline set (~3 000 here). While that runs, the overlay says "shaders
still compiling, missing objects"; and the 10 s give-up limit abandons builds
under the contention, writing them to `pipelines/gave-up.txt` — which had grown to
**155 keys, five of them abandoned ten times**, so those draws are dropped for
good. That is what the black rectangles on the characters are.

Consequences for the bisect, from the reviewer:

- **Hold the blacklist constant.** Clearing it changes how many objects appear,
  which cannot be told apart from a pass fixing the spikes. The 155 entries were
  restored from backup so the run matches the clean-35 picture.
- **Raise the give-up limit for a cold-cache step** (30 s here): otherwise the
  rebuild's contention blacklists more pipelines and the picture degrades for a
  reason that has nothing to do with the mask.
- Judge hair only when the overlay reports nothing compiling and nothing skipped.

Also worth fixing after the bisect: 10 s is too tight while 3 000 pipelines are
compiled at once, so slow-but-fine builds are abandoned and their objects
disappear permanently.

### The hair bisect, done offline: `REUSE` collapses the strand conversions

The mask only changes what the translator emits, so the bisect can run on one
`.cdxil` with no game at all (`VICTORY_SHADER_OPT=...` + the `translate` example,
then `dxc -dumpbin` to count). Conversions (`legacyF16ToF32`) per program:

| mask | passes | vertex | compute |
|---|---|---|---|
| 427 | FIRST+DEAD+FOLD+FACTS+LICM+BARRIERS | **24** | **139** |
| 443 | 427 + REUSE | 24 | 139 |
| 431 | 427 + LOADS | 12 | 107 |
| 447 | everything (default) | 12 | 107 |

So **`REUSE` is the pass that halves the conversions** (`LOADS` changes nothing:
`447 - LOADS` = 431 still shows 12/107). But `REUSE` alone is not enough: at 52
(`FIRST+REUSE+LOADS`, no DEAD/FOLD/FACTS) the picture was clean and the mask
stays at 24/139, so the collapse needs `REUSE` **on top of** the other passes.

Read against the picture — 43/52/35 clean, 447 spiky — the picture flips exactly
where `REUSE` starts collapsing conversions under `FOLD`: two f16 conversions the
console makes on *different* values become one, which is a strand point reading
another strand's data. Next: read `REUSE`'s domination scope (`opt.rs:2000`, the
`key()` at 1744) for where two values of different scopes can be given one key.

### REUSE is correct; the difference it makes is legitimate

Instrumented `opt.rs` (`VICTORY_REUSE_CHECK=1`) and translated the strand programs
offline at the default mask:

- **1 347** `known` reuses, **every one** defined by a *dominating* block — no
  violation of the check the reviewer proposed;
- every `legacyF16ToF32` merge was **key-identical at the same type**, so the
  24→12 halving (vertex) and 139→107 (compute) is CSE of identical conversions,
  not a value substitution;
- the nested-select fold that runs only with FOLD+REUSE was **never taken** on
  these programs.

Mask arithmetic corrected: `431` = `447 − LOADS` reproduces `447` byte for byte,
`443` = `447 − REUSE` reproduces `427`. So REUSE is the pass that changes this
code, but its transformations are sound on this input.

That moves the suspicion from "wrong value" to (a) a REUSE×FOLD/FACTS interaction
that does not show in the IR text, or (b) **driver sensitivity to the optimised
shape** — the optimised module is 831 lines instead of 903 for the vertex program.
Practical consequence: `427` (everything except `REUSE|LOADS`) is the candidate
configuration — most of the optimiser kept, the collapse avoided.

### The "hanging" pipelines are big modules, not hung builds

19 shader hashes were abandoned by the 10 s give-up limit over the bisect runs.
14 of them were in the earlier `VICTORY_SHADER_SAVE` dump; translating all 14
offline takes **1.3 s total**, so our translation is not the problem — but the
modules are enormous: 107 KB, 171 KB, 205 KB and **385 KB** of DXIL for one
compute program, where the strand-hair compute is 55 KB. A driver compile of a
385 KB module can trivially exceed 10 s and often 30 s (the 30 s run still lost
17), which is why raising the limit did not save them.

So the give-up limit cannot fix these: the fix is to shrink those modules (code
size / loop limits, `VICTORY_SHADER_LOOP_LIMIT`), and until then they are
blacklisted and their draws never happen. That is also the "125–2770 draws
skipped, their shaders cannot be converted yet" in the overlay.
