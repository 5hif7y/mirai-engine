# Oceanography of the water plugins

The mathematics behind Mirai's water, **as the code evaluates it**. Each formula names the file
that implements it and the source it comes from. Where the code departs from its source, the
text says so. Where no source gives a formula, it is marked **[E]** (an engineering decision)
with the reason. Every method that can be swapped for another names its switch and default, so
that the methods can be compared in benchmarks and in the demo's Oceanography Laboratory
(key **L** in the `raft` scene).

Formulas are written as `$$...$$` blocks (GitHub renders them as display math).

## Map

| File | Covers |
| --- | --- |
| [waves.md](waves.md) | Gerstner and Fourier surfaces, the height query, dispersion, the random field, choppy waves and the Jacobian, cascades, foam, spray and unseen slope |
| [spectra.md](spectra.md) | Phillips, JONSWAP, Pierson-Moskowitz, TMA, Donelan, two seas, directional spreading and swell, and how a frequency spectrum becomes the modes of a grid |
| [ripples.md](ripples.md) | iWave: waves made by floating bodies, felt by the physics and drawn |
| [optics.md](optics.md) | Exact Fresnel, sun and sky entering the water, the water volume, caustics, sun shafts and the Atlas scatter term |

## Sources

- **[T]** J. Tessendorf, *Simulating Ocean Water*, SIGGRAPH 2004 course notes. Cited by equation
  number: [T] 40 is the Phillips spectrum.
- **[H]** K. Hasselmann et al., *Measurements of wind-wave growth and swell decay during the
  Joint North Sea Wave Project (JONSWAP)*, Dt. Hydrogr. Z. A8(12), 1973.
- **[B]** E. Bouws, H. Günther, W. Rosenthal, C. L. Vincent, *Similarity of the wind wave
  spectrum in finite depth water. Part 1*, J. Geophys. Res. 90(C1), 1985 (TMA).
- **[B2]** E. Bouws et al., *Part 2*, Dt. Hydrogr. Z. 40, 1987.
- **[L]** P. C. Liu, *Testing parametric correlations for wind waves in the Great Lakes*,
  J. Great Lakes Res. 11(4), 1985 (Wallops).
- **[D]** M. A. Donelan, J. Hamilton, W. H. Hui, *Directional spectra of wind-generated waves*,
  Phil. Trans. R. Soc. A 315, 1985.
- **[M]** H. Mitsuyasu et al., *Observations of the directional spectrum of ocean waves using a
  cloverleaf buoy*, J. Phys. Oceanogr. 5, 1975.
- **[H80]** D. E. Hasselmann, M. Dunckel, J. A. Ewing, *Directional wave spectra observed during
  JONSWAP 1973*, J. Phys. Oceanogr. 10, 1980.
- **[Ba]** M. L. Banner, *Equilibrium spectra of wind waves*, J. Phys. Oceanogr. 20, 1990.
- **[Ho]** C. J. Horvath, *Empirical directional wave spectra for computer graphics*, DigiPro 2015.
- **[A]** Acerola, *I Tried Simulating The Entire Ocean* (video), and its repository
  GarrettGunnell/Water. The errata of that repository that the code corrects are listed where
  they apply.

## Conventions

- $\mathbf x = (x, z)$ is the horizontal plane and $y$ points up.
- $g = 9.81\ \mathrm{m/s^2}$.
- $k = |\mathbf k|$ and $\hat{\mathbf k} = \mathbf k / k$.
- $\hat{\mathbf w}$ is the direction the wind blows toward, $U$ its speed at 10 m, and $\theta$ the
  angle between $\mathbf k$ and $\hat{\mathbf w}$.
- $\mathrm{sat}(x) = \mathrm{clamp}(x, 0, 1)$.

Every field named here (`Fluid_Waves.spectrum`, `Water_Settings.caustics_sharp`, ...) is a field
of a component or a settings record that a scene or the player sets.
The surface is computed once in Odin for the physics (`plugins/physics/runtime/sim`) and again in
its Slang twins for the renderer (`plugins/water/shaders`). Tests hold the two to the same
numbers.
