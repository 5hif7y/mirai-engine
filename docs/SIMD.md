# SIMD

The engine runs nvol's SIMD kernels (<https://github.com/mirai-engine/nvol>) through one door,
`std/simd`: the only package that imports `third_party/nvol`, which nvol generates
([UPSTREAM](../third_party/nvol/UPSTREAM.md)). Callers hand it the engine's data (f32, interleaved
complex, grids) and the kind to run:

| Kind | Runs | Bits |
|---|---|---|
| `Scalar` | the engine's own loop (`std/math`, the caller's) | the reference |
| `Float` | nvol's f32 lanes | the scalar's, on every CPU |
| `Integer` | nvol's fixed point (Q15 products, i32 sums) | its own, the same on every CPU |

## Same bits on every machine

Rollback compares the hashes of the worlds of different machines, so nothing a world computes may
depend on the CPU it runs on. A kind never does:

- **Float** gives the scalar's bits by construction. Each vector lane is one sequence (one
  transform, one output of the kernel), and runs the scalar's operations on it in the scalar's
  order, each one IEEE operation rounded once. Nothing is fused (no FMA: nvol's C forbids GCC's
  contraction, LLVM does not contract without asking), nothing reassociates, no subnormal is
  flushed. The vector width (4 in SSE2 and NEON, 8 in AVX2) is how many sequences go at once, never
  how one is computed. The tests check it on every path nvol can take (`nvol_test_set_avx2`).
- **Integer** rounds only where its primitives say, the same way everywhere: integers have no FMA,
  no denormals and no order of sums to keep. It is an approximation of the scalar, with an error
  the tests bound.
- NaN is the one value whose bits differ between ISAs (x86 and A64 make different ones); the world
  keeps it out of its data.

Which kind runs is the world's choice, never the machine's: it is a field of the component that
asks (`Fluid_Waves.simd`), so two machines with the same scene run the same kind.

## The water

`Fluid_Waves.simd` picks what runs the FFTs of the spectrum (the fields of a Fourier sea) and of the
ripples (the Exact operator), and the 13 x 13 kernel of the ripples' Appendix operator. The
oceanography lab switches it live ("FFT and kernel").

- Scalar is the code before, unchanged.
- Float gathers what the scalar transformed (the same columns of the spectrum, the zeros too, since
  a zero transformed can come out with the other sign) into nvol's batch layout, transforms every
  sequence at once and scatters back.
- Integer does the same with each sequence in Q15 by its own exponent, and the kernel's input by
  its largest value.

Results: [docs/benchmarks](#results) below.

## Adopting a kernel

1. In nvol: the kernel, its oracle (the scalar loop it must equal), its tests on every path, its
   benchmark against the scalar loop (nvol's `docs/DESIGN.md`).
2. Regenerate `third_party/nvol` with the kernel in `--kernels`
   ([UPSTREAM](../third_party/nvol/UPSTREAM.md)).
3. In `std/simd`: a procedure that takes `Kind` and the engine's data, with Scalar the engine's
   loop; a case of each shared test in `std/simd/simd_test.odin` (Float the scalar's bits on every
   path; Integer the same on every path and near the exact result).
4. The caller takes the kind from the component that asks, and its determinism tests run with
   each.

## Results

(Filled from the benchmark run: `benchmarks/2026-12-xx_simd_odin-dev-2026-12`.)

## Candidates

Measured where they stand now; none is migrated yet.

| Where | What | Now |
|---|---|---|
| `audio/hrtf.odin`, `audio/binaural.odin` | the real FFT of the HRTF convolution, voice by voice | scalar `std/math` (the complex FFT of half the size); a batch across voices fits `nvol_fft_complex_batch` |
| `std/pcg/field_eval.odin` | evaluation of the fields of the generators | `core:simd` already, 4 or 8 points at once |
| `std/blake3` | the hash of the assets and the store | `core:simd` already; nvol's own BLAKE3 would share its tests across languages |
| `plugins/physics/runtime/sim` contact solver | the rows of the contacts | scalar; a batch of contacts across lanes, in the same shape as the FFT's |
| `std/anim` | pose blending, skinning on the CPU | scalar per bone |
