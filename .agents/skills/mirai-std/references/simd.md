# `std/simd`

The engine runs nvol's SIMD kernels (<https://github.com/mirai-engine/nvol>) through one door: this
package, the only one that imports `third_party/nvol`, which nvol generates
([UPSTREAM](../../../../third_party/nvol/UPSTREAM.md)). Callers hand it the engine's data (f32,
interleaved complex, grids) and the kind to run.

| Kind | Runs | Bits |
|---|---|---|
| `Scalar` | the engine's own loop (`std/math`, the caller's) | the reference |
| `Float` | nvol's f32 lanes | the scalar's, on every CPU |
| `Integer` | nvol's fixed point (Q15 products, i32 sums) | its own, the same on every CPU |

The kinds are a measured tradeoff (AGENTS.md, "No legacy"): Float costs nothing in bits and is
faster where the work fits the lanes; Integer is the fastest on the kernel and slower on short
FFTs, at an error the tests bound (Results).

## Kinds

`Kind :: enum u32 {Scalar, Float, Integer}`, a parameter of every algorithm, so one binary compares
them. Scalar is the engine's loop; Float nvol's f32 lanes, **the scalar's bits on every CPU**;
Integer nvol's fixed point, its own bits, the same on every CPU, near the scalar. What a world runs
is a field of its components (`Fluid_Waves.simd`), never the machine's choice: rollback compares
hashes across machines. `path()` names the vector path of this CPU, for logs.

## Same bits on every machine

Rollback compares the hashes of the worlds of different machines, so nothing a world computes may
depend on the CPU it runs on. A kind never does:

- **Float** gives the scalar's bits by construction. Each vector lane is one sequence (one
  transform, one output of the kernel) and runs the scalar's operations on it in the scalar's
  order, each one IEEE operation rounded once. Nothing is fused (no FMA: nvol's C forbids GCC's
  contraction, LLVM does not contract without asking), nothing reassociates, no subnormal is
  flushed. The vector width (4 in SSE2 and NEON, 8 in AVX2) is how many sequences go at once, never
  how one is computed. The tests check it on every path nvol can take (`nvol_test_set_avx2`).
- **Integer** rounds only where its primitives say, the same way everywhere: integers have no FMA,
  no denormals and no order of sums to keep. It is an approximation of the scalar, with an error
  the tests bound.
- NaN is the one value whose bits differ between ISAs; the world keeps it out of its data.

## Batched FFT (`Fft_Batch`)

- `fft_batch_init(b, m, most, allocator)` / `fft_batch_destroy`: up to `most` sequences of `m`
  complex f32 (rounded up to 16 and to a power of two).
- `fft_batch_use(b, count) -> n`: the next transform holds `count` sequences; `n` (count rounded up
  to 16, the extra ones zeros) is the stride of the planar layout: element `e` of sequence `t` is
  `b.planar[2*e*n + t]` (real) and `b.planar[(2*e+1)*n + t]` (imaginary), `planar_re`/`planar_im`.
- `fft_batch(kind, b, sign)`: every sequence as `math.fft_complex` would (sign -1 forward, 1
  inverse, unscaled). Integer converts each sequence to Q15 by its own largest part and back.

Gather what the scalar would transform, exactly that (a column of zeros transformed can come out
with zeros of the other sign: Float equals the scalar only on the same inputs), transform, scatter.

## 13 x 13 correlation (`Conv13`)

`conv13(kind, c, out, src, taps)`: `out[y][x]` the sum over dy, then dx of `taps[dy][dx] *
src[y+dy][x+dx]` from +0, src padded 6 cells each side; `conv13_init(c, w, h)` (w a multiple of 16)
holds Integer's scratch. Integer scales the data to +-32767 and the taps so that no i32 sum
overflows.

## Results

(Filled from the benchmark run: `benchmarks/2026-12-03_simd-on-ripples_odin-dev-2026-12`.)

## Adopting a kernel

1. In nvol: the kernel, its oracle (the scalar loop it must equal), its tests on every path, its
   benchmark against the scalar loop (nvol's `docs/DESIGN.md`).
2. Regenerate `third_party/nvol` with the kernel in `--kernels` (UPSTREAM).
3. Here: a procedure that takes `Kind` and the engine's data, Scalar the engine's loop; a case of
   each shared test in `std/simd/simd_test.odin` (Float the scalar's bits on every path, Integer the
   same on every path and near the exact result).
4. The caller takes the kind from the component that asks, makes the scratch with what it belongs
   to (never in a step), and runs its determinism tests with each kind.

## Candidates

Measured where they stand; none is migrated yet.

| Where | What | Now |
|---|---|---|
| `audio/hrtf.odin`, `audio/binaural.odin` | the real FFT of the HRTF convolution, voice by voice | scalar `std/math`; a batch across voices fits `Fft_Batch` |
| `std/pcg/field_eval.odin` | evaluation of the generators' fields | `core:simd` already, 4 or 8 points at once |
| `std/blake3` | the hash of the assets and the store | `core:simd` already; nvol's BLAKE3 would share its tests across languages |
| physics contact solver | the rows of the contacts | scalar; a batch of contacts across lanes, the FFT's shape |
| `std/anim` | pose blending, skinning on the CPU | scalar per bone |

## Verification

`mirai test std/simd --no-gpu`: Float the scalar's bits and Integer one result on every path nvol
can take (its test hook; the tests that force it take turns), Integer near the exact result. A new
algorithm adds a case of each.
