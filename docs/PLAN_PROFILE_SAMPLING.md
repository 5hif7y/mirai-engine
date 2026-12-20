# Plan: sampling stacks inside the engine

Proposal for naming the time the zones of a capture leave anonymous, by sampling the stacks of the
engine's own threads while a capture records. Facts about the current code are cited by file; the
rest is design to agree on before it grows past its first slice.

## Why

Zones say where time goes only as far as someone wrote a zone:

- Every job is `"job"` and every range of `parallel_for` is `"range"`
  (`std/jobs/jobs.odin:383,440`): the workers' time has no names below that.
- The self time of a large zone (a step that calls a hundred procedures) is one number.
- An agent that reads `profile.summary` sees the slow zone, not the slow function inside it.

A sampler of the engine's threads, joined with the zones open at each sample, splits that self
time into functions without new zones in the code.

## What exists to build on

- Rings per thread with OS ids: `Profile.thread_ids` (`std/base/profile.odin:54`), bound by the job
  system (`std/jobs/jobs.odin:179`) and the host (`host/profile.odin:537`).
- One clock for zones and samples: `base.profile_clock`, converted to ns as zones are
  (`(clock - epoch) * scale`, `profile_read_since`).
- Symbols: the crash handler already resolves addresses to procedure, file and line with DbgHelp
  (`platform/crash_windows.odin`: `SymInitialize`, `SymFromAddrW`, `SymGetLineFromAddrW64`).
- Captures build their reading once (`editor/profile.odin`, `profile_read`): samples join there.

## Design

### The sampler (`platform/sampler*.odin`)

A thread of its own, started with a capture that asks for samples and stopped with it:

1. Every period (1 ms by default) for each bound thread: `SuspendThread`, `GetThreadContext`
   (`CONTEXT_CONTROL | CONTEXT_INTEGER`), copy the used stack from `Rsp` up to a bound (1 MiB,
   the whole default stack), `ResumeThread`. Nothing that can take a lock the suspended thread
   may hold runs while it is suspended: no allocation, no unwinder, no DbgHelp.
2. After resuming, unwind offline: `RtlLookupFunctionEntry` + `RtlVirtualUnwind` with `Rsp` (and
   `Rbp` when it points into the copied range) moved into the copy, so the unwinder reads the
   copy instead of the live stack. LLVM emits `.pdata`/`.xdata` for Odin code on Windows.
3. A sample is `{clock, ring, depth, frames[SAMPLE_FRAMES]}` written to a preallocated buffer the
   capture owns; a full buffer counts lost samples, as the rings count lost zones.

Linux on x86-64 (`platform/sampler_linux.odin`; ARM64 and macOS have no sampler yet,
`SAMPLER_SUPPORTED`): the same interface over `perf_event_open` on each bound
tid, as the Luke Stackwalker port does. The kernel samples a thread on the time it runs
(`TASK_CLOCK`) and copies rbp, rsp, rip and the top 32 KiB of its stack into a ring the sampler
thread drains; no thread is ever stopped. The copies are unwound with the `.eh_frame` of their
modules, read by `platform/cfi.odin` (no libunwind or libdw), and named from the `.symtab` of
their ELF files, with lines from `.debug_line` when they have them. The list of modules is read
again when the loader's counts of loads and unloads change. macOS: `thread_suspend` +
`thread_get_state`, later.

### Joining samples and zones

When a capture is read, each sample finds the innermost zone of its ring that was open at its
time (zones are sorted by thread and start, as `profile.export` folded does). The sample counts:

- in a **function** (its top frame, symbolized once per address),
- under the **zone** it fell in, and
- along its **stack** (inclusive, once per function per sample).

### Answers

- `profile.samples {id, zone?, thread?, top}`: the functions with their self and inclusive
  samples and ms (samples times the period), overall or inside one zone or thread, with file and
  line: on Windows from the PDB; on Linux the names from the ELF symbols and the lines from
  `.debug_line` (`platform/dwarf_line.odin`, DWARF 2 to 5) when the module has them (`-g`,
  `-debug`); sections the linker compressed are not read.
- `profile.capture {samples:true}` records them; captures without samples answer none.
- `profile.export format=Folded` takes the sampled stacks under their zones when present.
- The Profiler panel: a "Functions" list under CPU Zones for the whole capture, with the same
  rows. A function opens to its hottest instructions (`profile.instructions`): offset, ms and
  share, and its line in the tooltip.

### Cost and limits

- A sample suspends a thread for the time of a context read and a copy of its used stack; at
  1 kHz over 17 threads that is on the order of 1-2% of one core, to measure with
  `mirai bench compare` with sampling on and off before anything else.
- Measured in the demo (`profile.samples` answers `stopped_us` and `unwind_us` per sample): a
  thread stands still 27-34 us a sample, about 3% of its time while it runs at 1 kHz, and the
  sampler unwinds each in 7-15 us after it runs again. The frame times of sampled and plain
  captures were not compared: the machine was building another project, and `mirai bench compare`
  measures two builds, not a switch of one capture.
- Measured again on an idle machine, 4 pairs of 300-frame captures alternating plain and sampled
  in the demo: the frame time did not move (6.8-7.0 ms both), CPU time per frame 3.33 ms plain and
  3.38 ms sampled, inside the spread between captures of one kind; a thread stood still 12 us a
  sample and the sampler unwound each in 3 us.
- Linux stops no thread: `stopped_us` is 0 there, and `repeated` counts only on Windows.
- Windows stops a thread only once it runs, so with more busy threads than cores a stop waits
  for the thread to get one. A thread that ran nothing since its last sample (`QueryThreadCycleTime`
  moved less than a stop itself costs) repeats that sample without being stopped: a thread that
  waits, for a core or for work, costs no stop. `Sampler.repeated` counts them.
- What a sample measures differs: Windows samples each thread every period whatever it does, so a
  thread that waits inside a zone has samples there; Linux samples the time a thread runs
  (`TASK_CLOCK`), so a waiting thread has none.
- Sampling is off unless a capture asks for it, and never in a shipped game unless asked.
- Frames of procedures without unwind data end the stack; the sample keeps what it has.

## Slices

1. `platform` sampler on Windows with a test: a thread that spins in a known procedure is sampled
   and that procedure is in its stacks, the sampled thread keeps running, stop joins cleanly.
2. Capture integration: samples in `Profile_Capture`, the join with zones, `profile.samples`, tests
   with a fixture of zones and samples.
3. Symbolization shared with the crash handler (one DbgHelp session per capture, not per address).
4. Panel "Functions" and the folded export (both done; `profile.instructions` and `std/x86` too).
5. Linux backend (done: a spinning thread's stacks unwind whole, 0 samples lost at 1 kHz).

## Open questions for the maintainers

1. Is suspending the engine's threads acceptable in a capture, given the measurement cost, or
   should sampling be its own kind of capture so its timing is never compared with plain ones?
2. DbgHelp is not thread-safe: one session per capture on the reading thread, or a lock shared
   with the crash handler?
3. Should `"job"` zones carry the job procedure's address in their tag, so that even without
   sampling a job is named (see `PLAN_PROFILE_LOCATIONS.md`, step 3)?
