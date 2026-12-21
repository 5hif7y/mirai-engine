# Resident animation storage

`std/anim` keeps editable documents as `Keyframe`s; `library_compress` builds an immutable
ACL-style compressed stream per clip (`sampled.odin`) during load/cook (rejects `clip_add` or a
second compression afterward). Any bitstream change must bump `COMPRESS_VERSION` so
[project caches](../../mirai-core/references/host.md#content) invalidate.

## Error

- `Compress_Config.precision` bounds bone origin and `shell`-point error in entity space
  (`COMPRESS_DEFAULT`: 0.1 mm at 3 cm). `skeletons` supply rest poses for unanimated bones (so
  scaled roots stay in scene units); non-skeleton tracks chain via `parents`
  (`asset.animation_parents`). `Float`/`Vector` tracks check `float_precision`/`vector_precision`.
- Error is verified at samples and three intermediate points using the exact runtime decoder (so
  inter-sample error stays within budget); worst errors are reported in `Compress_Stats`.
- **Base variants (`bases`):** an optional handle to an earlier independent clip with identical
  track layout stores local deltas (`pos - base`, `scale / base`, `inv(base) * rot`) reconstructed
  against the **decoded** base during search and validation. Singular scales, over-budget
  transforms and curves fall back to absolute storage. Variants also pay to sample their base.

## Sampling

- Samples at the dominant key interval (`COMPRESS_RATE` fallback), aligned to the longest uniform
  track; non-multiple durations shorten the final interval.
- Rotations pack `(x, y, z)` with `w >= 0` and slerp at constant speed. Tracks that samples cannot
  match (off-grid keys, cubic tangents, easing, steps) or where keys are smaller keep
  `Stream_Kind.Keys` (linear keys pack into the stream; others stay `Keyframe`). Tracks matching
  rest stay `Constant` so streams play without needing the skeleton.

## Stream

- 4 bits/track encode kind (`Default`, `Constant`, `Animated`, `Keys`) and width (`Default` =
  `STREAM_DEFAULTS`, zero payload; no per-track header).
- Animated tracks group by block (rotations, positions/scales, curves) in `order`, each with clip
  range and segments of 16..31 samples with 8-bit segment sub-ranges (omitted for single-segment
  clips). Per-segment bit widths are `0`, `1..STREAM_MAX_BITS`, or raw `f32`. `stream_check`
  validates all streams entering `clip_add` and `asset.animation_check`.
- **Segment streaming (`segment_database_build`):** called once after cooking/joining with cache
  slot count and max tier (`Endpoints`, `Quarter`, `Half`, `Full`). Library owns compact heads
  (metadata, ranges, keys, constants, segment endpoints) and slot cache; caller owns and frees
  bulk pages. Loop variants share pages.
- Look up segments via `segment_at`/`segment_slot` (missing = `-1`) for both clip and `clip_base`,
  read `segment_page`, and call `segment_load` (verifies size + hash before swap) or
  `segment_evict` between sampling jobs (O(1)). Readers interpolate nearest resident samples; only
  `Full` guarantees configured precision. `segment_database_bytes` / `library_resident_bytes`
  report resident vs total payload (excluding caller-owned bulk).

## Bit rates

Per-segment ACL search:

1. Propagate rigid shells bottom-up so parent error covers farthest descendants; decide `Default` /
   `Constant` tracks over full clip.
2. Pick cheapest per-bone `(rot, pos, scale)` bit combinations within precision with exact parents.
3. Top-down, step bone chain rates along ACL plans until object-space shell error meets precision.
4. Validate full runtime decode across segment boundaries and raise the worst-error track's rate.

## Access & errors

- `clip_evaluate` serves keyed and streamed tracks identically; `clip_reader`/`clip_reader_next`
  and `clip_sample` decode a whole clip in one allocation-free pass (constants/keys first, then
  animated blocks, blending 4 rotations at a time) validating all stream reads before skipping
  bounds checks. Motion matching reuses one scratch buffer sized for the widest compressed
  clip while sampling the database, decoding each pose in stream order.
- Compression validates all inputs/parents/config before publishing; any error (including OOM)
  leaves the library intact.
