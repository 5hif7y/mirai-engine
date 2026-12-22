# Waves: models of a moving water surface

Which model to use and where it is. Equations, spectra and sources:
[docs/oceanography](../../../../docs/oceanography/oceanography.md)
([waves](../../../../docs/oceanography/ocean-waves.md),
[spectra](../../../../docs/oceanography/ocean-spectra.md),
[optics](../../../../docs/oceanography/ocean-optics.md),
[ripples](../../../../docs/oceanography/ocean-ripples.md)).

## Overview

| Model | Where | Physics | For |
| --- | --- | --- | --- |
| [Gerstner sum](#gerstner-sum) | `sim/fluid_waves.odin`, `water_waves.slang` | yes | Pools, lakes, chosen waves |
| [Wind sea](#wind-sea-pierson-moskowitz) | `fluid_waves_of` in `fluids.odin` | yes | The same, by the `Wind` |
| [Spectral ocean](#spectral-ocean) | `sim/fluid_spectrum.odin`, `water/runtime/ocean.odin` | yes | Open sea and storms |
| [Ripples](#ripples-of-bodies-iwave) | `sim/fluid_ripples.odin` | yes | What bodies push |
| Detail trains | `water.slang` | no | Normals and caustics |
| `demo/shaders/ocean.slang` | demo | no | Shading of a plane |
| `Ripple` and `Wave` | `plugins/deform` | no | Decoration of any mesh |

## Gerstner sum

Up to 8 trains. Their horizontal amplitude is capped so the surface never folds. Physics finds the
point under a body by Newton, and the shader copies the Odin line by line: change both.

## Wind sea (Pierson-Moskowitz)

Fills the trains that are left from the local `Wind`, by `Fluid_Waves.wind`.

## Spectral ocean

`Fluid_Waves.model=Fourier`, only on planes. One generator (`spectrum_mode`) gives the waves to CPU
and GPU.

- `choppiness` sharpens crests; its sign is the opposite of the one printed in the paper.
- One law: the sea the `Wind` raises over `fetch` meters, lower and slower in a `depth`. A storm is
  a strong wind (20 m/s and more) and more `choppiness`; `wind` scales its height.
- Changing `wind` or `choppiness` is cheap; changing the speed of the `Wind` makes the modes again,
  smoothly.
- `swell` and the `distant_*` fields add a sea that comes from far.

## Ripples of bodies (iWave)

`Fluid_Waves.ripple_cell` from 0.05 m turns them on, on any fluid. They are state of physics: they
roll back, and floaters feel them. The grid is around `ripple_follow`. The game adds its own with
`physics.push_ripples`. A river takes only these. A body that moves at the surface leaves a wake in
the same grid (`wakes_step`, drawing only): foam as wide as its hull, in the pattern of the crests
on a spectral sea, that breaks up over `Water.foam_decay`.

## Demo

`demo/assets/raft_oceanography` has a scene per model, and **L** in Play opens the lab
(`demo/game/water_lab.odin`) that changes everything live. In the editor, **Create > Water** makes
seas driven by the `Wind` ([testbed](../../../../docs/oceanography/oceanography.md#testbed)).

## Not implemented

The spectra left out and why:
[laws left out](../../../../docs/oceanography/ocean-spectra.md#laws-left-out).
