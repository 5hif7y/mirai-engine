# Comparing images (`mirai image`)

Measures PNG captures (and linear OpenEXRs, with FLIP) without an editor and writes JSON. Code in
`cook/image`. [`mirai capture`](api.md#mirai-capture) uses the same measures and `capture` the same
crop ([region](methods.md#editor-and-viewport)). Bad usage or an unreadable image exits with 2.

- **`diff <a> <b>`** needs images of the same size.
  - `luma` is Rec. 709 linear luminance in 0..255; its `excess` is how much brighter the first image
    is on average. `channels` are stored values and alpha is ignored. `psnr` is `null` when they are
    equal.
  - `--out` writes the error map. With `--threshold` it exits 1 if the metric fails (lower for ssim
    and psnr, higher for mae, rmse and flip). A typical criterion of done:
    `--metric ssim --threshold 0.95` over the adjusted region.
  - **`--metric flip`** is NVIDIA's FLIP, the difference a person sees flipping between the two; the
    first image is the reference. Its value is `mean`, from 0 (same) to 1. Two PNGs give LDR-FLIP
    and two `.exr` (`mirai capture --hdr`) HDR-FLIP over the exposures of the reference. It refuses
    NaN and very large images: compare a `--region`.
- **`mottle <moving> <settled>`** measures the light blotches the first has against the second, of
  one view. A change of exposure or of the whole light does not count, nor do edges and textures.
  `area_percent` is the smooth surface with blotches one can see. Two still captures of a settled
  view give its floor.
- **`stats <a>`** gives mean, percentiles, black and saturated share. With several frames it adds
  `delta_luma` per frame and `max_delta`: high in a still scene means flicker or exposure that does
  not settle.
- **`montage <a> <b>... --out`** puts them side by side.
- **To look closely,** in pixels from the top left: `crop <a> <x> <y> <w> <h> --out`, `zoom ...
  [--factor N]` (each pixel a square, capped) and `pick <a> <x> <y>... ` (stored values and linear
  luma).
