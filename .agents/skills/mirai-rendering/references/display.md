# Units, exposure and display

## Units

Photometric units matching `KHR_lights_punctual`:

- **Sun:** illuminance in lux (`Sun.illuminance`).
- **Point / Spot:** luminous intensity in candelas (`intensity`).
- **Rectangle:** face luminance in nits (`Rect_Light.luminance`).
- **Sky, background, emission:** luminance in nits (except
  [exposure-relative emission](#exposure-relative-emission)).

**Render units:** luminance in nits x scene `light_scale` (power of 2 bringing peak light near 1
with hysteresis so fp16 targets preserve day and night equally; irradiance stored as lux/pi,
[BRDF](materials.md#brdf)). Conversion happens in one place: `scene_light_update` (local lights),
`view_begin` (sun/sky/background), and `render_units` in shaders (emission). Light-scale changes
rescale histories/probes via `history_scale.comp` without resetting. `light_cutoff` measures in
exposed units so a bright distant sun never cuts a dim indoor lamp. Without GI, ambient is sky
only (zero constant floor).

## Exposure

`View_Volume.exposure` (`render.Exposure`): every view exposes `EXPOSURE_BIAS` EV
above its meter/camera so PBR Neutral (less `DISPLAY_NEUTRAL_OFFSET`) maps a mid-gray 0.18 card to
`DISPLAY_GRAY`. Never alter `EXPOSURE_BIAS`; adjust scene brightness via `View_Volume`
`compensation` (not the one of a camera, which is for views differing from their scene).

- **Manual:** Fixed `ev100` (from `aperture`/`shutter`/`iso` via `ev100_of`, or
  `engine/render.ev100_for_gain`), exact frame-to-frame even across light-scale changes (no
  histogram/adaptation). Recommended (or narrow `min_ev100`/`max_ev100`) for night scenes with
  isolated lamp pools.
- **Auto:** Before TAA, `exposure_histogram.comp` reads scene color and depth. Opaque shading
  supplies a gray-card correction in scene alpha from reflectance and physical emission.
  Replacement surfaces with unit alpha meter their displayed luminance. Zero and non-finite
  values are skipped. Sky pixels meter a horizontal gray card under sky+sun (`sky_card`, crossing
  `frame_eye_medium` underwater; skipped in ortho and with a backdrop). `exposure_adapt.comp`
  takes the geometric mean between the 10th and 90th percentiles. No pixel counts more than
  `EXPOSURE_WHITE` (a white card) over that mean, solved exactly per histogram (`exposure_metered`).
  Highlights, lamps, glints and physical glows pull at most like a white card. A view
  of one value meters it as mid-gray. The result is clamped to `range` and converges exponentially:
  95 % of any change in `adaptation` seconds, half that to more light (0: at once).
- **Discontinuities & captures:** Cuts, `scene_world`, view-count changes, and scene shader reloads
  snap exposure immediately (`exposure_generation`). Captures wait while
  `renderer_exposure_settling` exceeds `EXPOSURE_SETTLED` (within `CAPTURE_LIGHT_MAX`).
- **Precedence:** the [`View_Volume`](../../mirai-gameplay/references/libraries.md#render) rows that
  hold the view, by priority, then the smaller. One without a `Volume` holds the whole world, or, on
  a `Camera` entity, only the views whose `core.View.look` is that camera, and is the smallest
  (`volume.gather_view`). `View_Exposure.tint` multiplies post-exposure in tonemap.
- **GPU flow:** `exposure` pass runs at start of `Output`; `Gpu_Frame.exposure` lags 1 frame for
  relative emission while adapting (CPU-written on manual/discontinuity). HDR PostProcess sees
  exposed mid-gray (0.18 + bias); debug views are unexposed.

### Exposure-relative emission

`Material_Info.emission_mode = Relative` (default for unlit and glTF): `emission / frame.exposure`
in render units (`GBUFFER_EMISSION_RELATIVE`). Value `1` matches a white card before bias; does not
illuminate GI (`hit_emission` = 0). Opaque shading excludes relative emission from its meter
correction. A replacement pixel with unit alpha counts its displayed luminance.
Opaque shading applies the previous exposure to relative emission in registers.
Decals arrive in render units and blend in the receiving surface's units.

## Temporal reconstruction

TAA reconstructs a 3x3 Gaussian in one dispatch. At native size the only sample offset is
the projection jitter. A stationary history sample can reuse the point read for depth when
its luma already rules out a gap. Fractional reprojection uses the five-tap Catmull-Rom filter.
The sharpening mask uses half precision. Keep variance, history blending and HDR expansion in
float because the inverse compression amplifies small errors near saturation.

## Display transform

Computed analytically in every encoding pass (no LUT) via `display_encode_as` (`View_Volume.display`
in `Gpu_Frame.tint.w`). The final pass adds triangular dither of up to one 8-bit step using a fixed
screen pattern and the inverse triangular CDF. Black and white stay exact. Both curves match
`DISPLAY_GRAY` on the gray card.

- **PBR Neutral** (`pbr_neutral`, default): preserves authored material colors up to 0.76 and rolls
  highlights toward white (bleaches bright saturated emitters). Always used by previews, thumbnails,
  and UI studio (`display_encode`).
- **AgX** (`agx`): Blender's default AgX in Godot's SDR form (Rec.2020 inset, allenwp curve with
  contrast 1.25 and white 6.5 stops over gray, outset with its purity restored). Highlights roll
  off over more stops and bright saturated lights (fire, neon, magic, sunsets) keep their hue
  toward white, with slightly darker/desaturated midtones. The card enters the curve as
  `AGX_CARD`.
- **Grading & HDR:** Built-in PostProcess `ColorGrade` grades shadows/midtones/highlights over
  either transform. Swapchain is SDR sRGB (HDR PQ/scRGB pending, issue #53).
