# Waves: models of a moving water surface

Summary of every water wave model, its parameters, ownership, and sources. Full equations, spectra
derivations, optical formulas, and measurements live in
[docs/oceanography](../../../../docs/oceanography/oceanography.md)
([waves](../../../../docs/oceanography/ocean-waves.md),
[spectra](../../../../docs/oceanography/ocean-spectra.md),
[optics](../../../../docs/oceanography/ocean-optics.md),
[ripples](../../../../docs/oceanography/ocean-ripples.md)).
**[T]** = Tessendorf, *Simulating Ocean Water* (SIGGRAPH 2004).

## Overview

| Model | Where | Feeds physics | Source |
| --- | --- | --- | --- |
| [Gerstner sum](#gerstner-sum) | `sim/fluid_waves.odin`, `water_waves.slang` | yes | [T] 26–30 |
| [Wind sea](#wind-sea-pierson-moskowitz) | `fluids.odin` `fluid_waves_of` | yes (as Gerstner) | Horvath 2015 eq. 18 |
| [Spectral ocean](#spectral-ocean) | `sim/fluid_spectrum.odin`, `water/runtime/ocean.odin` | yes | [T] 31–47 + spectra papers |
| [Ripples (iWave)](#ripples-of-bodies-iwave) | `sim/fluid_ripples.odin`, `water_waves.slang` | yes | [T] §5 eq. 50–52 |
| [Detail trains](#detail-trains-and-caustics) | `water.slang` | no (normals, caustics) | [T] 31, §7.2.1 |
| [Demo ripples](#demo-ripples) | `demo/shaders/ocean.slang` | no (normals) | none |
| [Deform kinds](#deform-ripple-and-wave) | `plugins/deform` | no (any mesh) | none |

Physics buoyancy reads `fluid_spot` ([physics](../../mirai-physics/references/physics.md#fluids));
`water` draws the matching surface ([water](water.md#appearance)).

## Gerstner sum

`Fluid_Waves.model = Gerstner`: up to `FLUID_WAVES` (8) `Fluid_Wave` trains + global `steepness`.

- `wave_terms` reduces phases in f64 from pass origin and caps horizontal amplitude by
  `WAVE_FOLD = 0.9` so the summed Jacobian never folds.
- `wave_surface` inverts `p + D(p) = x` via 3 Newton steps (`WAVE_ITERATIONS`), keeping the best
  iterate. `water_waves.slang` mirrors Odin line-for-line using the CPU's `wave_terms`; sheets fade
  waves shorter than 4 ring cells.

## Wind sea (Pierson-Moskowitz)

`fluid_waves_of` fills remaining Gerstner slots past explicit `Wave_Train`s from local `Wind`
(`|Wind| >= 0.1` m/s and `Fluid_Waves.wind > 0`) using Horvath 2015 eq. 18 (10 m wind scaled to
19.5 m, log-spaced bands in `0.8..4 w_p`, normalized to `Hs = 0.209 (1.026 U)^2 / g * wind`).

## Spectral ocean

`Fluid_Waves.model = Fourier` (planes only; refused on prisms/rivers). One deterministic CPU
generator (`spectrum_mode`) feeds both physics and GPU across 4 cascades (1024, 173, 29.3, 4.96 m):

- **Displacement sign**: uses `+i k^ h~` (sharpening crests like Gerstner; negative `choppiness`
  recovers [T] eq. 44's printed `-i`).
- **CPU vs GPU**: GPU transforms 256² per cascade (`water_ocean_*.comp`); physics steps 128² grids
  (modes `|n|, |m| < 36`) lazily on demand and inverts `x0 + lambda D(x0) = x` via Newton.
- **Amplitude & wind**: modes generate at `A = 1` and scale by `sqrt(A)`, so changing `amplitude`
  or `choppiness` never rebuilds modes; wind changes rebuild modes smoothly from the same gaussians.
- **Spectra** ([spectra details](../../../../docs/oceanography/ocean-spectra.md#jonswap-h-241245)):
  - `Phillips`: self-similar (`A ~ 3.3e-8` matches Pierson-Moskowitz height; `A = 1e-7`, wind
    15–20 m/s, `lambda = 1.3..1.6` for storm breaking crests; at 31 m/s peak hits the 1024 m patch).
  - `JONSWAP` (`amplitude = 1`, physical `fetch`, `peak_enhancement` 3.3), `Pierson_Moskowitz`
    (fully developed, no fetch), `TMA` / `TMA_1987` (finite `depth`), `Donelan` (`w^-4`).
  - Spreading: `Cos2`, `Mitsuyasu`, `Hasselmann`, `Donelan_Banner`, `Power`, `Flat`, plus
    `spread_blend`, `swell`, and optional crossing swell (`distant_share`, `distant_speed`,
    `distant_yaw`, `distant_fetch`).

## Detail trains and caustics

`water.slang`: 8 fixed deep-water trains on an 8 m lattice (`w = sqrt(9.81 |k|)`, non-looping time)
providing normal perturbation (advected on rivers) and 5-depth refracted caustics
(`water_caustics.comp` at 1.5, 3, 6, 12, 24 m). Uncoupled from physics.

## Demo ripples

`demo/shaders/ocean.slang` (`Ocean` material): 6 golden-angle sine octaves (3 in rays), shading
only, with footprint fade and missing-slope variance added to roughness `alpha^2`.

## Deform ripple and wave

`plugins/deform` `Ripple` and `Wave`: decorative vertex motion on arbitrary meshes; no dispersion or
fluid coupling.

## Ripples of bodies (iWave)

`Fluid_Waves.ripple_cell >= 0.05` m enables Tessendorf iWave (`sim/fluid_ripples.odin`) on planes,
prisms, and rivers (state copied in snapshots):

- 64² (`RIPPLE_CELLS`) height grid centered on `ripple_follow` (or fluid center), damped by
  `ripple_damping` (0.3), with `ripple_operator` = `Exact` (default 2x FFT dispersion) or `Appendix`
  (paper 13x13 kernel).
- Prisms reflect at `Sheet.loop` shores; rivers reflect at banks with semi-Lagrangian current
  advection and allow ripples only (other waves report `physics.fluid_waves`).
- Bodies displace rings outside their waterline and obstruct half their waterline; games inject
  impulses via `physics.push_ripples(requests, fluid, place, radius, volume)` (off-grid or disabled
  reports a problem).
- `fluid_spot` adds ripple height/slope (bodies ignore own ripples; wakes sleepers). Sheets displace
  vertices; ocean/river programs tilt normals per pixel; `water_light.comp` and fog shafts refract
  and focus sunlight through them (`Water_Settings.light_unrippled` toggles).

## Demo

- `demo/assets/raft_oceanography/`: Gerstner, JONSWAP, spectral, `raft_swell.scene`, and
  `raft_storm_study.scene`.
- Water lab (`demo/game/water_lab.odin`, `water_lab.ui`, **L** / `Action.Water_Lab` in Play) live-
  edits wave model, spectrum, spreading, wind, choppiness, iWave, Atlas, and `Water_Settings` in
  English and Spanish (`water_lab.*` in `demo/assets/texts.strings`).
- Editor **Create > Water** recipes (`water_ocean`, `water_swell`, `water_storm`,
  `water_shallow_sea`) are `Fourier` seas driven by scene `Wind`
  ([testbed](../../../../docs/oceanography/oceanography.md#testbed)).

## Not implemented

- Floating-body wakes/foam grids live in external catalog plugin `fluids`
  ([water](water.md#what-physics-shows)).
- Wallops spectrum (Liu 1985): requires measured energy/peak not derivable from wind.
