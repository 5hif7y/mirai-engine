# Plan: spectral ocean (inverse FFT)

Active work. Every formula cites its source: **[T]** is Tessendorf, *Simulating Ocean Water*,
SIGGRAPH 2004 course notes, by equation number. **[E]** marks an engineering choice that no cited
source makes; each says why. Sources still missing are listed at the end; nothing here is taken
from memory in their place.

The mathematics as the code now evaluates it, with every switch, is in
[docs/oceanography](oceanography/README.md).

## 1. Models

`Fluid_Waves.model` chooses how a plane's surface is made:

- `Gerstner`: a sum of trochoidal waves, [T] eq. 26-30, as now (8 waves, `fluid_waves.odin`).
- `Fourier`: a random field built in the frequency domain and taken to space by an inverse FFT,
  [T] §4.3-4.6. This plan is about it.

`Fluid_Waves.spectrum` chooses `P_h(k)`: `Phillips` ([T] eq. 40-41), `JONSWAP` and `TMA` (§4).

## 2. The field

Grid of N x N points over a square patch of side L ([T] eq. 36):

    k = (kx, kz) = (2 pi n / L, 2 pi m / L),   -N/2 <= n, m < N/2
    h(x, t) = sum_k  h~(k, t) exp(i k.x)                                    [T] 36

Initial amplitudes, xi_r and xi_i independent standard gaussians ([T] eq. 42):

    h~0(k) = (xi_r + i xi_i) sqrt(P_h(k)) / sqrt(2)                          [T] 42

Evolution; the second term keeps h~(-k, t) = conj(h~(k, t)), so h is real ([T] eq. 43):

    h~(k, t) = h~0(k) exp(i w(k) t) + conj(h~0(-k)) exp(-i w(k) t)            [T] 43

A test checks that the field comes out real (imaginary part of the inverse ~ 0).

## 3. Dispersion

    w^2 = g k                     deep water                                [T] 31
    w^2 = g k tanh(k D)           bottom at depth D                         [T] 32
    w^2 = g k (1 + k^2 L_s^2)     surface tension, L_s ~ 1 cm               [T] 33

[E] Implemented as `w^2 = g k tanh(k D) (1 + k^2 L_s^2)`, with `D = 0` meaning deep water and
`L_s = 0` no surface tension: each limit is exactly one of [T] 31-33; the product of the two
corrections is not in [T].

Quantized so the animation repeats after T seconds ([T] eq. 34-35):

    w0 = 2 pi / T                                                           [T] 34
    w_(k) = floor(w(k) / w0) w0                                             [T] 35

[E] Quantizing also solves precision: the phase is `2 pi frac(q s)` with `q = floor(w/w0)` an
integer and `s = frac(t / T)` reduced in f64 on the CPU, so f32 GPUs keep the phase exact far
into a session. Default T = 200 s.

## 4. Phillips spectrum

    P_h(k) = A exp(-1 / (k L_w)^2) / k^4 |k^ . w^|^p                         [T] 40
    L_w = V^2 / g     (largest wave of a wind of speed V)
    P_h(k) *= exp(-k^2 l^2)        small-wave cutoff l                      [T] 41

`p = 2` in [T] eq. 40; [T] §4.5 (fig. 11) uses `p = 6` for waves more aligned to the wind, so
`p` is a parameter. `P_h(0) = 0`. V and w^ come from the `Wind` of the world where the plane is,
as for Gerstner now. [T] §4.5 uses l = 1 m for one patch (L = 1000 m, N = 512, V = 31 m/s); [E]
with cascades down to a patch of 5 m that would remove the finest cascades, so the default is
l = 0.02 m (`Fluid_Waves.cutoff`).

### JONSWAP and TMA

`Fluid_Waves.spectrum` = `JONSWAP` or `TMA` builds the modes from a frequency spectrum of a wind
`U` (the `Wind` of the world) that blew over a fetch `F` (`Fluid_Waves.fetch`). The sheet
`jonswap_tma_equations.md`, next to the papers and outside the repository, transcribes them and
derives the conversion. [H] is Hasselmann et al. 1973; [B] is Bouws et al. 1985; [B2] Bouws et al.
1987 (part 2); [Ho] Horvath 2015; [M] Mitsuyasu et al. 1975; [H80] Hasselmann et al. 1980; [D]
Donelan et al. 1985; [Ba] Banner 1990.

    E(w) = alpha g^2 w^-5 exp(-5/4 (w_p / w)^4) gamma^exp(-(w - w_p)^2 / 2 s^2 w_p^2)     [H] 2.4.1
    x~ = g F / U^2,  alpha = 0.076 x~^-0.22,  w_p = 2 pi 3.5 (g / U) x~^-0.33           [H] 2.4.3-4
    gamma = 3.3, s = 0.07 (w <= w_p) or 0.09                                            [H] 2.4.5
    TMA: E(w) phi_K(w_H),  phi_K = [k^-3 dk/dw]_depth / [k^-3 dk/dw]_deep (exact)        [B] 7, 10
    P(k) = 1/2 E(w) D(theta) (dw/dk) / k  dk_c^2,  so that sum E|h~|^2 = int E dw = m0   (sheet, 4)

- **Amplitude.** A = 1 is the sea the wind raises: the measured sigma^2 holds m0 within 5 %
  (`a_jonswap_sea_holds_the_energy_of_its_spectrum`). Each cascade's modes stand for its own
  dk_c^2, so no area factor applies as it does for Phillips.
- **Spreading** (`Fluid_Waves.spreading`, all of integral 1;
  `the_spreadings_are_those_of_their_papers` holds each to a point its paper prints):
  - `Cos2`: (2 / pi) cos^2 theta on the half-plane, [H] §2.5, [Ho] 32.
  - `Mitsuyasu`: Q(s) cos^2s(theta / 2), Q of [M] 28 ([Ho] 34), s = s_m (w / w_p)^5 under the peak
    and s_m (w / w_p)^-2.5 over it, s_m = 11.5 (w_p U / g)^-2.5 ([M] 22, 29-30).
  - `Hasselmann`: the same form, s = 6.97 (f / f_m)^4.06 up to 1.05 f_m and 9.77 (f / f_m)^mu past
    it, mu = -2.33 - 1.45 (U / c_m - 1.17) ([H80] 4.6-4.7; fitted for U >= c_m and with no swell).
  - `Donelan_Banner`: beta / (2 tanh(beta pi)) sech^2(beta theta), beta = 2.61 (w / w_p)^1.3 from
    0.56 to 0.95 of the peak, 2.28 (w / w_p)^-1.3 to 1.6, 1.24 under 0.56 ([D] 9.2), past 1.6
    10^(-0.4 + 0.8393 exp(-0.567 ln(k / k_p))) ([Ba] 2.9b), of the wavenumbers in the depth, k_p
    that of gravity waves of w_p (`banner_spreads_by_the_wavenumbers_in_the_depth`; (w / w_p)^2 only
    in deep water). [Ba] 3.1 gives the integral the normalization divides by.
  - `Power`: the |k^.w^|^align of [T] 40. `Flat`: 1 / (2 pi) ([Ho] 39).
  - `spread_blend` mixes `Cos2` into the one chosen ([Ho] 40).
  - **Swell** ([Ho] 42-45): times cos^2s(theta / 2) of s = 16 tanh(w_p / w) xi^2, made of integral 1
    again: the powers add for `Mitsuyasu` and `Hasselmann` alone ([Ho] 44), else by the integral at
    128 midpoints of the circle. Long waves elongate most. That integral depends on the frequency
    alone, so the modes of one n^2 + m^2 of a cascade share it (`Spectrum_Sums`): the modes of the
    CPU grid of a swell over Donelan-Banner went from 316 to 39 ms, its measure from 1.4 s to 0.16 s
    (`the_shared_sums_of_a_swell_give_the_same_modes`). Every part of a mode but D(theta) depends on
    |k| alone too (E(w), dw/dk, the cutoff, the shapes of the spreading with their lgamma), so each
    ring keeps them (`Spectrum_Ring`, of the n^2 + m^2 a grid has): measuring a sea went from 93 ms
    on average to 49 ms, the worst (a swell over a blend) from 247 to 161 ms, the same numbers.
- **TMA** evaluates [B] 7 exactly from the dispersion of gravity waves of the depth. The repo's
  piecewise approximation (that of [Ho] after Thompson and Vincent) is within 0.02 of it. Its alpha
  and peak are [H]'s. `TMA_1987` takes alpha of the growth of the sea in the depth: [B2] eq. 7, 10
  and table 3 (all its data), alpha = 0.86e-2 (kappa / 10^0.090)^0.49 of kappa = k_m U^2 / g, k_m
  the wavenumber of the peak in the depth (`a_tma_of_1987_takes_alpha_of_the_peak_in_the_depth`).
  [B2] gives no fetch law of the peak, which stays [H]'s, and finds gamma independent of kappa (51 %
  scatter), so it stays 3.3 as sigma_a and sigma_b.
- **The range of the data.** [H] could not follow the step from a sea of a fetch to one fully
  developed within its fetches (§3); the fully developed sea of Pierson-Moskowitz is their limit.
  Its peak, (4 beta / 5)^(1/4) g / U_19.5 = 0.855 g / U_10, is that of [H] 2.4.3 at x~ = 1.88e4
  (`spectrum_developed`): about 190 km at 10 m/s. A longer fetch raises the sea of that one.
  [H80]'s mu is fitted for U >= c_m (x~ <= 1.2e4): under it, the mu of U = c_m.
  `Fluid_Waves.extrapolate` takes both laws on past their data, to compare
  (`a_sea_of_the_wind_holds_to_the_fetches_of_its_data`). At x~ = 1.88e4 [H]'s alpha is 0.0087,
  not Pierson-Moskowitz's 0.0081: the laws are fits, and meet only in the peak.
- **Pierson-Moskowitz** ([Ho] 18, [H] 2.4.2): E(w) = alpha g^2 w^-5 exp(-beta (w_0 / w)^4),
  alpha = 8.1e-3, beta = 0.74, w_0 = g / U_19.5, U_19.5 = 1.026 U_10 ([Ho] after Ochi 1998); no
  fetch, spread as the others (`a_pierson_moskowitz_sea_holds_its_energy`: m0 = alpha g^2 /
  (4 beta w_0^4)). The wind of the world is that of 10 m, as [H]'s. The Gerstner sea of the wind
  takes the same constants.
- **Donelan** ([D] §5.3-5.4): E(w) = alpha g^2 w^-4 w_p^-1 exp(-(w_p / w)^4) gamma^Gamma (5.1), the
  w^-4 rear face of their lake; of U / c_p = 11.6 x~^-0.23 (5.5): alpha = 0.006 (U / c_p)^0.55
  (5.2), gamma = 1.7 under 1 and 1.7 + 6.0 lg(U / c_p) over (5.3), sigma = 0.08 [1 + 4 / (U /
  c_p)^3] (5.4), c_p = g / w_p. Held to 0.83 < U / c_p < 5, their fits; 0.83 is their sea fully
  developed (x~ = 9.6e4). `a_donelan_sea_holds_the_variance_of_its_paper`: the modes hold m0 of 5.1,
  which is their 5.7, 0.00274 (U / c_p)^-3.3 U^4 / g^2, within 5.1 % (they claim 4 %).
- **Two seas.** `Fluid_Spectrum.distant` adds a second JONSWAP of its own wind and fetch, by its
  share of A, as the repo draws two spectra a cascade (FC 155-161); the energies add
  (`a_distant_sea_adds_its_energy`), as [Ho] adds two initial states (6.1).
- **Wallops (Liu 1985)** takes the measured energy, peak and depth, none of which the wind gives.
  It is not implemented.
- **Errata of the repo:**
  - its peak `22 (U F / g^2)^-0.33` is [H] 2.4.3 only when the exponent is exactly -1/3; Mirai
    takes [H]'s nondimensional form;
  - it evaluates `2/pi cos^2` over the whole circle, which counts the energy twice;
  - its modes, `sqrt(2 S dw/dk / k dk^2)` per component, hold 8 times the variance of the
    spectrum, before its artistic scale;
  - its cos-2s takes the coefficients of [H80] (6.97, 9.77) with the exponents of [M] (5, -2.5), and
    leaves out both s_m of [M] and the U / c_m of [H80];
  - its swell is 16 tanh(w / w_p) xi^2, where [Ho] 45 has tanh(w_p / w): it elongated the short
    waves the most, not the long, and it added to the cos-2s alone;
  - its Donelan-Banner takes 2.61 (w / w_p)^1.3 under 0.56 of the peak, where [D] has 1.24 ([Ho]
    says it keeps it for its look).
- **Errata of the papers, as read:** [Ho] 28 prints gamma^4 for gamma^r, the exponent of alpha as
  `0.22` and w_p = 22 (g^2 / U F) without its exponent of 1/3; [H] gives them. [Ba] 2.9 is of
  wavenumber, which [Ho] writes of frequency squared.

## 5. Slopes, choppy displacement, Jacobian

Slope by FFT, exact for every wavelength ([T] eq. 37, preferred over finite differences, eq. 38):

    grad h(x, t) = sum_k  i k h~(k, t) exp(i k.x)                            [T] 37

Horizontal displacement and the displaced point ([T] eq. 44 and the text after it), with the sign of
Gerstner (26), not that of (44) as printed:

    D(x, t) = sum_k  +i (k / |k|) h~(k, t) exp(i k.x)                [T] 44, sign of 26
    point(x) = (x + lambda D(x, t), h(x, t))

[T] prints `-i`. For one mode `h = A cos(k.x)` that gives `D = +k^ A sin(k.x)`: the water moves
away from the crests and the troughs sharpen, while the text of §4.6 says the displacement "sharpens
peaks" and Gerstner (26) has `x0 - k^ A sin`. With `-i`, measured on the engine's spectrum, the
least Jacobians lay 3.5 sigma under the mean height: foam and spray gathered in the troughs. With
`+i` (`spectrum_packed`, `water_ocean_spectrum.comp`) they stand on the crests
(`the_water_folds_on_its_crests`). A negative lambda gives the printed sign, to compare.

Jacobian of `x -> x + lambda D` ([T] eq. 45, with lambda in every term):

    Jxx = 1 + lambda dDx/dx,  Jzz = 1 + lambda dDz/dz,  Jxz = Jzx = lambda dDx/dz
    J = Jxx Jzz - Jxz Jzx                                                   [T] 45
    J- , J+ = (Jxx + Jzz)/2 -+ sqrt((Jxx - Jzz)^2 + 4 Jxz^2) / 2             [T] 47

J < 0 where the surface folds over itself ([T] §4.6, fig. 16); J- < 0 is the onset and e^- the
horizontal direction of the fold ([T] eq. 46-49).

The derivative spectra follow from eq. 44 by `d/dx -> i kx`:

    dDx/dx ~ -(kx^2 / k) h~,   dDz/dz ~ -(kz^2 / k) h~,   dDx/dz ~ -(kx kz / k) h~

The surface normal of the displaced surface, by its tangents along x and z of the rest point:

    T_x = (Jxx, dh/dx, Jzx),   T_z = (Jxz, dh/dz, Jzz),   n = normalize(T_z x T_x)

## 6. Eight real fields in four complex transforms

[E] Each field `f` above is real, so `f~(-k) = conj(f~(k))`. For two real fields a and b,
`IFFT(a~ + i b~) = a + i b`: the real part is a and the imaginary part b. The eight fields go as

    P0 = h~      + i Dx~         P1 = Dz~     + i (dh/dx)~
    P2 = (dh/dz)~ + i (dDx/dx)~  P3 = (dDz/dz)~ + i (dDx/dz)~

A 2D inverse is N row transforms and N column transforms of size N ([T] §4.4 gives the sizes).
The index `n` is stored at `n mod N`, so no shift of the origin is needed.

## 7. Cascades

[E] Not in [T], which uses one patch and notes its periodicity (§4.3). One patch cannot hold the
longest waves and the finest at once; C patches of sides `L_0 > L_1 > ... ` overlap in space and
each takes a band of wavenumbers so no k is counted twice:

    cascade c keeps |k| in [b_c, b_(c+1)),   b_0 = 0,   b_C = infinity,
    b_c = B 2 pi / L_c  for c >= 1

with B whole steps of the finer patch (`SPECTRUM_BAND` = 6, so every band has at least that much
resolution). The surface is the sum of the cascades; each field is the sum of its cascades.
Sides are 1024, 173, 29.3, 4.96 m (`SPECTRUM_SIDES`: ratios near 6 and not whole, so the repeats do
not line up).

## 8. Engine data flow

- **One spectrum, one generator.** `h~0`, `w_` of every mode come from one CPU procedure
  (`physics`, deterministic from the seed, the cascade and (n, m)): the GPU gets them uploaded,
  the physics evaluates the same modes.
- **Physics (CPU).** Each step, after time advances (and after a snapshot is restored), the
  physics takes the inverse FFT of the modes `|n|, |m| < 36` of every cascade on a grid
  of N_cpu = 128 (§9): every band but the last whole. A height query inverts
  `x0 + lambda D(x0) = x` by Newton with the Jacobian (eq. 45), as the Gerstner query does now,
  sampling the grids bilinearly. [E] Newton keeps the unfolded iterate that misses least (§9).
- **GPU, `Geometry` stage, once a frame.** `water_ocean_spectrum.comp` writes P0..P3 at the frame
  time; `water_ocean_fft.comp` transforms rows then columns in group memory;
  `water_ocean_resolve.comp` adds lambda and writes maps A and B of each cascade, copied to dynamic
  RGBA16F textures; `water_ocean_foam.comp` accumulates foam (§9).
- **Readers.** `water_sheet.comp` moves each vertex of the grid from its rest point x0 to
  `x0 + lambda D(x0)`, height `h(x0)`. The surface program `Water_Ocean` reads slopes, Jacobian
  and foam at x0 (the rest point is the vertex UV plus the grid middle). `water_surface_at` in
  the shaders inverts the map as the physics does.
- **Reach.** [E] The fields are gaussian, so the reach of the waves is `6 sigma max(1, |lambda|)`
  (`spectrum_reach`), the same up, down and sideways (D has the sigma of h), with sigma^2 the sum of
  `|h~0|^2` of the modes: exceeded with probability ~2e-9 per point.

## 9. Decisions made while implementing

- [E] **Per-mode power across cascades.** [T] 39-40 give P_h per mode for one patch, so A
  absorbs the area of k a mode stands for. With cascades, cascade c multiplies by
  `(L_0 / L_c)^2` (its modes stand for that much more area of k): the spectral density is
  continuous across cascades and cascade 0 is exactly [T] 40 with A.
- [E] **Nyquist mode.** On a grid of N the mode n = -N/2 has no partner n = +N/2, so [T] 43
  cannot keep h real; it is zero on the GPU grid. The CPU grid keeps |n| < 36 of 128 and never
  reaches it.
- **Foam** from the Jacobian of the whole map `x -> x + lambda D`, every cascade summed ([T] 45). A
  first version took each cascade's own Jacobian: measured on the GPU, no cascade alone goes under J
  = 0.6 even in a storm (each holds one band), so it never made foam. The combined J is a field of
  the world (the patches do not share a period), so foam is kept in a grid of the world around the
  camera, 1024^2 texels of 0.25 m, texel w at w mod 1024, cleared as it enters: [E] `foam <- foam
  exp(-dt / decay) + rate max(0, bias - J) dt`, clamped to [0, 1] (accumulation and the bias from
  the video, not [T]). The surface program shows everywhere the greater of the steady state of that
  equation, `rate decay max(0, bias - J)`, and of what the grid kept spread by 1 / J. Foam lies as
  fuzz over the glass (glass diffuses nothing). `bias`, `rate` and `decay` are of `Water` (defaults
  0.4, 20 /s, 2.5 s).
- **Measured on the GPU** (`a_storm_folds_its_crests_into_foam_and_a_calm_sea_makes_none`):
  Phillips at 20 m/s and A 1e-8 folds (combined J < 0) only from lambda ~2.5, at the edge (a
  realization folds or not); at 12 m/s and lambda 0.9 the least J is near 0.4. The test's storm is
  the storm of
  [waves](../.agents/skills/mirai-world/references/waves.md#how-violent-a-sea-is):
  15 m/s, A 1e-7, lambda 1.6, about 1 % folding. A point of rest is compressed only about a quarter
  period of the short waves, so `rate` must be high (at 3 /s foam never passed 0.3).
- [E] **Level of detail.** A band holds waves from 6 to ~35.5 steps of its patch, so fading a
  whole cascade by its longest wave (a first version) let waves of 1.35 cells reach the vertices:
  the sheet aliased. Each map has levels, each texel the average of the 2 x 2 under it
  (`water_ocean_mips.comp`, a box filter as mip levels are), and the sheet reads each cascade,
  trilinearly, at the level whose texel is as wide as the cells of its ring. The surface program
  fades a cascade from 2 to 4 texels a pixel and adds the mean square slope it leaves out to the
  roughness (Toksvig).
- **Glass and waves.** The renderer takes the eye to be in a solid while under the top of its box;
  the box of a sheet reaches over its crests (`SPECTRUM_REACH` sigma), so an eye over the water
  but under the crests saw the sky through the water. `render.frame_solid_top` lets the plugin
  that shapes a solid give the surface over the eye, which the glass uses for the box top
  (`glass_medium`, `Glass_Params.medium_top`). It serves Gerstner as well. The surface is that
  drawn, at the time of the frame (between the last two steps, or the clock of the application
  without Play), not the physics' at the time of the world: `wave_surface` on the terms of that
  time, or for the ocean `phys.spectrum_surface_at`, the modes the physics keeps summed at the
  place (only while the eye is within the reach of the waves).
- **Where a texel is.** Value i of an inverse transform is the field at x = i L / N. The physics
  samples its grids that way; the GPU buffer readers do too, and texture readers add half a texel
  (a texel is sampled at its centre). The audit found the GPU half a texel behind the physics (2 m
  on cascade 0), which the texel-by-texel test could not see.
- **Toksvig.** `slopes` is the mean square slope over both axes, `sum |k|^2 E|h~|^2`; `alpha^2`
  grows by that sum (twice the variance of one axis), not twice it.
- **Newton** keeps, among the iterates where the map does not fold, the one that misses least; at a
  place where the map folds already it gives the height of the water that rests there.
- **Measuring sigma** walks every mode (8 ms): the world measures it when a fluid is made or its
  modes change (`fluid_put`), not when a transform moves; what a description gives is not read.
- **A and lambda are not of the modes.** The modes are of A = 1 (`spectrum_mode`) and every field,
  on the CPU and in the spectrum pass of the GPU (`Ocean_Params.gain`), is scaled by `sqrt(A)`; the
  mean square slopes for Toksvig by A. The key of the modes (`spectrum_modes_of`) leaves out A,
  lambda, sigma and the spread at A = 1, of which sigma is `sqrt(A)` times: a storm rising (A and
  lambda changing every frame) makes no mode and measures nothing again
  (`a_storm_rises_without_making_the_sea_again`). Scaling before the transforms keeps the maps,
  which are halves, at their size. Why only A and lambda make a sea violent:
  [waves](../.agents/skills/mirai-world/references/waves.md#how-violent-a-sea-is).
- **Validation.** Finite inputs can still give modes that are not: a tension of 1e20 makes w
  infinite and its phase NaN, an amplitude of 1e35 overflows P. `spectrum_valid` bounds what they
  come to: no mode over `SPECTRUM_LOUDEST` (1e8 m2), lambda up to `SPECTRUM_CHOPPIEST` (64), and the
  quickest mode under `SPECTRUM_TURNS` (2^14) turns a repeat, so its phase `q t / T`, which the
  GPU finds in f32, keeps 1e-3 turn (1502 turns at the default repeat of 200 s).
- **Worlds.** A world drawn offscreen (`app_world_draw`) runs its Render phase and draws its
  whole frame inside the frame of another, so every world keeps an ocean of its own
  (`Water_Gpu.oceans`, `OCEAN_WORLDS` = 4): the modes it uploaded, its grid of foam and its times;
  only the textures the maps are copied into before each frame draws are shared. Its buffers on
  the GPU are of the world; `water_ocean_release` lets them go and empties its place, so a pass
  of it still to record finds no ocean and makes no buffer again.
- **Grids nothing asks.** A query always answers from the grids at the time of the world: the
  first query of a time that finds them elsewhere takes them there (`spectrum_grid_at`, under a
  lock, since the queries of a step run in parallel). Each step takes them there before the
  queries while some body that is not static reaches under the highest crest and `SPECTRUM_NEAR`
  (4 m) more (`spectrum_wanted`), so the parallel queries do not wait on one; a sea nobody draws or
  touches (a server, a world not shown) saves 4.4 ms a step. A first version answered a stale
  grid with the exact sum of its modes (`spectrum_surface_at`), and kept the grids at the time
  while queries had asked within 120 steps: the answer then hung on what asked before, which no
  snapshot holds, so a client whose render asks every frame and a server that does not floated a
  body differently (`the_surface_of_a_sea_does_not_hang_on_what_asked_it_before`).
- **Felt against drawn.** `the_physics_feels_the_surface_that_is_drawn` holds the physics' surface
  (lambda 0.8, between the points of the grids) to every mode the GPU draws summed and inverted:
  0.069 of the rms height off, 0.20 at worst (bounds 0.12 and 0.4); the GPU test of the water
  holds what is drawn to that sum.
- **Where the grid of foam is.** The surface program reads the grid only where it holds the place:
  `ocean_record` writes the grid's lowest texel of the world into a 2 x 1 texture, the program
  finds the texel of the rest point exactly (`origin_lattice`) and fades the grid out over the last
  64 texels to its edge. A first version faded by depth along the view, whose bound failed for
  vertical fields over ~81 degrees; surface programs do not see the eye (`frame` is not theirs: a
  program using it does not compile and draws as the default material, which a test now checks).
- **The physics grid, measured** (`bench_spectrum_fidelity`, 12 m/s, 400 places, against every
  mode the GPU draws summed exactly; shares of the drawn rms):

  | CPU grid | height | slope | sampling alone (h, slope) | a step |
  | --- | --- | --- | --- | --- |
  | 64^2, modes up to 31 (kept) | 0.25 | 0.36 | 0.23, 0.30 | 1.4 ms |
  | 64^2, modes under 16 | 0.50 | 0.65 | 0.10, 0.09 | 1.4 ms |
  | 128^2, modes under 36 | 0.07 | 0.16 | 0.07, 0.10 | 6.9 ms |
  | 128^2, modes under 36, pruned (kept) | 0.07 | 0.16 | 0.07, 0.10 | 4.4 ms |

  Trimming to four cells a wave cuts the sampling error but drops waves the GPU draws (a band runs
  from 6 to ~35 steps of its patch), so the physics strays twice as far: rejected. The physics
  uses the grid of 128 (`SPECTRUM_CPU`) with the modes under 36 (`SPECTRUM_CPU_MODES`): every band
  but the last ends under it (a test holds it), and its shortest wave spans 3.6 points. Pruned
  [E]: columns of modes all zero are not transformed (columns first, then rows), and columns are
  gathered four at a time (4.6 to 4.4 ms over three runs each). Each Fourier fluid keeps 2 MB of
  grids.
- **Scope.** The model Fourier is for planes (a lake or a pool reports `physics.fluid_waves` and
  holds still water). One spectral ocean a frame; another draws flat. Wind changes make the
  modes again, from the same gaussians (each comes from the seed and its mode alone), so the sea
  changes as smoothly as the wind does; each change measures sigma again and uploads the modes.

## 10. Sources

- In the workspace, beside the Tessendorf notes (all read from their pages; the equations of each
  are in `jonswap_tma_equations.md`):
  - Hasselmann et al. 1973 (JONSWAP) and Bouws et al. 1985 and 1987 (TMA, parts 1 and 2).
  - C. J. Horvath, *Empirical directional wave spectra for computer graphics*, DigiPro 2015.
  - D. E. Hasselmann, M. Dunckel, J. A. Ewing, *Directional wave spectra observed during JONSWAP
    1973*, J. Phys. Oceanogr. 10 (1980).
  - H. Mitsuyasu et al., *Observations of the directional spectrum of ocean waves using a cloverleaf
    buoy*, J. Phys. Oceanogr. 5 (1975).
  - M. A. Donelan, J. Hamilton, W. H. Hui, *Directional spectra of wind-generated waves*, Phil.
    Trans. R. Soc. Lond. A 315 (1985); M. L. Banner, *Equilibrium spectra of wind waves*, J. Phys.
    Oceanogr. 20 (1990).
- Foam accumulation and cascades come from the video *I Tried Simulating The Entire Ocean* (Acerola)
  and its repository GarrettGunnell/Water (MIT, © 2023 Garrett Gunnell). Its FFT and JONSWAP credit
  gasgiant/FFT-Ocean (MIT, © 2020 Ivan Pensionerov). The Atlas scatter term is derived from them,
  with the notice in THIRD_PARTY_NOTICES.md; the spreadings, first taken from the repo, are now
  written from their papers.

## 11. Comparative audit

What each source does, read from the source itself: **[T]** the paper; **video** the transcript
of *I Tried Simulating The Entire Ocean* (timestamps); **repo** GarrettGunnell/Water at
`1673a12` (`FFTWater.compute` = FC, `FFTWater.cs` = FCS, the scene `SampleScene.unity`); **Mirai
before** the engine at `715bc56`; **Mirai now** this plan. Every model of the engine is described in
[waves](../.agents/skills/mirai-world/references/waves.md).

| Aspect | [T] | Video | Repo | Mirai before | Mirai now |
| --- | --- | --- | --- | --- | --- |
| Surface | Gerstner 26-30; FFT field 36 | sum of sines (fBM), then FFT | FFT; fBM shader kept, off | 8 Gerstner waves | Gerstner, or FFT (`Fourier`) |
| Spectrum | Phillips 40-41 | Phillips named (8:18), JONSWAP used (8:42) | JONSWAP x TMA, two per cascade | Pierson-Moskowitz bands | Phillips, JONSWAP held to its data, TMA (exact phi_K), TMA of 1987, Pierson-Moskowitz |
| Spreading | `abs(k^.w^)^2`, p = 6 in §4.5 | "directional distribution" | cos-2s + swell, blended with `cos^2` | uniform +-spread 90 deg | `abs(k^.w^)^p`; for a wind sea cos^2, Mitsuyasu, Hasselmann 1980, Donelan-Banner, flat, from their papers, with the swell of Horvath |
| Dispersion | 31-33; quantized 34-35 | `sqrt(g k)` (13:00) | spectrum `tanh(k D)`, time `sqrt(g k)` quantized | `k c`, deep water | 31-33 product, quantized |
| Amplitude | gaussian 42 | "two random numbers" (9:06) | Box-Muller `sqrt(2 S abs(dw/dk) / k dk^2)` | band `sqrt(2 S dw)`, set to Hs | gaussian 42 |
| Evolution | 43 with conjugate | Euler rotation (12:03) | 43 with conjugate | phase `- k c t` | 43 with conjugate |
| Fields | h, slopes 37, D 44 | height, slopes, D | 8 fields, 4 complex | analytic | 8 fields, 4 complex |
| Patches | one, side L | four, tiled at rates (24:11) | four 1024^2, one k band for all (overlap) | none | four 256^2, disjoint bands |
| Choppiness | lambda 44 | "another FFT" (15:16) | lambda (1, 1); slope `/(1 + abs(lambda Dxx))` | `WAVE_FOLD` cap, no folds | lambda; folds allowed |
| Jacobian, foam | J 45, J- 47 | J < 0, bias, decay (21:53) | J, bias, threshold, per-frame decay | J for Newton only | combined J, per-second decay, world grid |
| Height query | none | buoyancy future work (26:45) | one texel of cascade 0, no inversion | Newton, 3 steps | Newton, least miss |
| Level of detail | none | tessellation (16:07) | depth fades, tessellation | wave fade by ring | map levels, Toksvig |

Findings:
- The repo builds spectrum and time with two dispersions (finite depth for `S`, deep water for
  the phase, FC 58-66 vs 199-200): at depth D they disagree. Mirai uses one.
- The repo's cascades share one k band (FC 152), so they double the energy where they overlap,
  and its tiling (`tile`) is set apart from the patch side the spectrum was built for. Mirai keeps
  disjoint bands at the sides the modes were made for.
- The repo's JONSWAP peak is written `22 (U F / g^2)^-0.33` (FCS 353-355). That is [H] 2.4.3 only
  with an exponent of exactly -1/3 (§4).
- The repo's foam decays per frame (`exp(-decay)`, FC 322-332; `_DeltaTime` unused), so it
  depends on the frame rate; Mirai decays per second.
- The video names no source for JONSWAP's formula, TMA, swell or spreading. The repo cites
  gasgiant/FFT-Ocean for its FFT and JONSWAP (FC 44). Mirai takes JONSWAP and TMA from their
  papers (§4).
- Mirai before: the demo `ocean.slang` ripples travel against their direction and their slope lacks
  the wavenumber, and the Pierson-Moskowitz constants had no cited source (now [Ho] 18, of a wind at
  19.5 m)
  ([waves](../.agents/skills/mirai-world/references/waves.md)).

### Light and volume ([T] §6-7, video ch. 6)

| [T] / video | Mirai |
| --- | --- |
| Normal 54, reflection 55, Snell 56-60, R + T = 1 61, critical angle 63 | as written |
| Fresnel 62 (exact) | exact (`fresnel_dielectric`) for glass from outside (the water from above) and inside, the sun at the normal where it crosses, the sky by its hemispherical mean, the shafts; Schlick in the GGX lobe of opaque surfaces |
| §7.1 beam `exp(-c s)`; scatter b = albedo c | as written, the sun first let in by 1 - R (eq. 61); the shafts of the fog scatter b |
| §7.1 K, a < K < c (deep down) | K near the surface: c (1 - s (1 + g) / 2) / 0.8, over c in clear water |
| §7.2.1 caustics, 1 / area | as written, on planes 1.5 to 24 m down, between them by log2 of the depth; the ocean's own cascade 2 |
| §7.2.2 sunbeams modulated by the caustics | the shafts take the pattern where the sun crossed, at their depth (`fog.Sun_Pattern`) |
| §5 iWave, 50-52, appendix §8 | a grid around a body on a plane or in a prism, of eq. 52 exactly by FFT (or the appendix's kernel), felt by the physics, drawn and crossed by the light under the water (`fluid_ripples.odin`) |
| Video: SSS of Atlas, PBR specular, foam as a colour | the Atlas term, off by default (`Water.atlas`), over the volume scatter; GGX; white fuzz |

- A first audit found `Water.shafts` read by nothing: the shafts scatter b = `scatter_color` x c,
  as §7.1 relates them, so the field was removed. It also found the caustics of a spectral ocean
  made of the small detail waves, not of its own: they are now of its cascade 2.
- It took `diffuse_share` passing 1 (K over c) for an error; [T] says a < K < c of the asymptotic
  K deep down, while the engine's K is that of diffuse light near the surface, slanted by its mean
  cosine, which in clear water is a / 0.8 over c. Kept: `the_water_takes_the_light_on_its_way_down`
  measures it.
- Exact Fresnel (eq. 62, `brdf.slang` `fresnel_dielectric`, written by cosines; a GPU test holds it
  to the paper's sines and tangents) for the faces of glass seen from inside (`render` setting
  `glass_fresnel_schlick` keeps Schlick from F0, to compare), the view from above (R of eq. 62 times
  the albedo of the split-sum lobe; only the table of the lobe is built with Schlick), and the sun
  entering the water, `1 - R` at the normal where its way crosses the surface, ripples included
  (`Water_Settings.sun_unreflected` lets it in whole). The audit of 30 Nov found that under a
  spectral ocean the crossing was not refined (the depth and normal were those straight over the
  point, as for a still plane): it now is, for every plane.
- What each switch compares, all off by default:
  - `render` setting `glass_outside_fresnel_schlick` (frame flag): glass from outside reflects by
    Schlick from F0. With the exact Fresnel, the base reflects R(eq. 62) for the index its own F0
    is of, n = (1 + sqrt F0) / (1 - sqrt F0), times the albedo of the lobe. That is exact as the
    lobe narrows to a mirror.
    - A first version took the material's refractive index while F0 came from its specular IOR. R
      then passed 1 at grazing angles, and 1 - R drew a black band at the horizon (caught in a
      capture).
  - `Water_Settings`:
    - `sun_flat_fresnel`: the sun's 1 - R is that of the still surface, not of the normal where it
      crosses.
    - `sky_unreflected`: the probes' sky enters whole, not by 2 int (1 - R) mu dmu. Their rays skip
      glass, so they see the sky through the surface.
    - `caustics_one_plane`: one plane 6 m down, with the old fade.
    - `shafts_unpatterned`: the shafts are not modulated by the pattern.
  - The fog's `Medium.top_ior` takes the 1 - R of the sun into the shafts.
- Atlas (video ch. 6, repo `FFTWater.shader` 293-308): k1 to k4 as the repo writes them.
  - F is the exact Fresnel, where the repo has its own Schlick.
  - The sun reaches the program through `Mirai_Surface_Context.sun_direction` and `sun_color`,
    unshadowed.
  - It counts twice the light the volume already scatters, so `Water.atlas` is 0 by default.
- iWave: the appendix's normalized 13 x 13 kernel (G(0) = 1) and its damped step, with cells of
  `ripple_cell` metres (the appendix is that with 1 m). Choices no source makes, each found by
  measuring:
  - The source is the water a body displaces more than a step before, raised over a ring 4 cells
    wide outside its waterline, evenly over the cells of the ring in the grid (the grid gains just
    the volume displaced, as with `fluid_ripple_push`). The waterline is that of a sphere of radius
    `reach` with the same share of its volume under the surface (the depth f of a cap of share f^2
    (3 - 2f)). The audit of 30 Nov found the share taken as the depth and the ring divided by its
    analytic area: both fixed.
    - Taking the vertical speed instead pumped the swell into the grid (1.5 m peaks).
    - A ring under the hull fed the body back.
  - The body obstructs a disc of half that radius. It feels the grid as drawn, so it does not ride
    its own waves (without the obstruction the grid grew without bound), and it feels the waves of
    others at its sides.
  - A body asleep wakes where the grid moves under it.
  - The grid is 0 past its edge and fades over its last 4 cells.
- The kernel's limits, measured:
  - Truncated at 6 cells, it sums to 2.15, not to the 0 of sqrt(-laplacian) of a constant.
  - Taking that sum out of its middle made the step unstable, so it stays as the appendix has it.
  - It follows eq. 31 only for waves a few cells long: a standing wave of 8 cells misses its
    quarter period by more than 3 %.
- `ripple_operator = Exact` (default) applies |k| tanh(|k| D) by FFT on a grid of 128 holding the
  64 heights and zeros (a wave wraps into none of them): the same wave keeps eq. 31 within 3 %. With
  it a one-cell drop stays mostly in place, as deep water keeps short waves slow; the appendix's
  kernel sped them up. A drop a game pushes (`fluid_ripple_push`) is raised at two steps, so it
  starts still; raised at one, it carried the speed of that step and grew 20 times.
- Prisms take ripples too: the grid is 0 past the shore, fractional over a cell
  (`the_ripples_of_a_pool_stay_inside_its_shore`). So do paths (rivers): 0 past the banks, the
  heights of both steps carried by the current first (semi-Lagrangian), D the depth at the middle of
  the grid; a drop drifts 2 m in 2 s at 1 m/s (`the_ripples_of_a_river_go_with_its_current`). No
  source covers waves on a current: [T] §5 is of still water.
- The ripples are drawn at the time of the frame, between the grid's last two steps.
- On a JONSWAP sea of 12 m/s with four boxes, the RMS ripple is about 7 cm, with peaks of 0.4-0.6
  m beside boxes the swell tosses.
- The caustic planes are the mean of 1/area over a disc at their depth (`caustics_sharp` keeps a
  point sun), once it passes a texel: the sun's, and under a spectral ocean, in quadrature, twice
  the spread of the cascades finer than the pattern's, w (1 - 1/n) sqrt(S / 2) along each axis, w =
  d / |t_y| the length of the refracted way to the plane, with
  S their mean square slope (`Gpu_Body.waves[c].w`). A slope s turns the refracted light by (1 -
  1/n) s for small slopes; the finer slopes are taken as gaussian, as the field is ([T] §4.3).
- Ripples and waves focus together: the light pass lands the light of a patch of half a ripple cell
  by the sum of the pattern's slope and the ripples', and scales the pattern by that focus over the
  focus of the waves alone. A first version multiplied the pattern by the ripples' own focus, exact
  only when the scales are apart. The fog's shafts read the same focus over the grid
  (`water_ripple_caustics.comp`, 128^2 x 5 depths, `fog.Sun_Pattern.local`).
- **Seen from under the water**, the glass refracted the view out through ripples to screen pixels
  of what lies under the surface (the submerged sides of the raft and the boxes, with their
  caustics), a marbled patch under the hull. `scene_refracted` now takes a pixel only where its
  point could lie on the refracted ray: ahead of where the view leaves, and above it when it goes
  up, below when it goes down. What remains there is the caustic light on those submerged sides,
  seen directly.
- `demo/assets/raft_oceanography/raft_swell.scene`: the JONSWAP sea of the raft (12 m/s over 100 km) with a
  distant swell of 10 m/s over 500 km crossing it at a quarter share; sigma goes from 0.60 to 0.85
  m.
- **Cost of the switches**, measured (dev build of the editor, `-o:minimal`; RX 580, 1440 x 900,
  VSync off; 120 frames a run, two runs a switch in alternating order; physics in release, 240
  steps of 16 boxes bobbing, `bench_ripples`):

  | What | Cost |
  | --- | --- |
  | Ripples, `Exact` (FFT of 128^2) | 0.48 ms a step for the grid (0.55 ms the step, 0.07 without ripples) |
  | Ripples, `Appendix` (13 x 13 kernel) | 0.66 ms a step for the grid (0.73 ms the step) |
  | Ripples in the light under the water and the shafts (`light_unrippled` off) | 0.6 ms of `water light` (their focus by landing, and its texture for the fog) |
  | Finer waves on the caustic planes, ocean (`caustics_sharp` off) | 0.05 ms |
  | Shafts by the caustic pattern (`shafts_unpatterned` off) | 0.5 ms of `fog light` (3.2 against 2.65) |
  | Sun disc on the caustics, ocean | 0; a first version blurred from half a texel: 1.0 ms for one plane under a texel |
  | Sun disc on the caustics, detail waves (Gerstner, lakes) | 0.02 ms |
  | `sun_flat_fresnel`, `sky_unreflected`, `caustics_one_plane` | within the noise (0.05 ms) |

  The exact operator is the cheaper and the one that keeps eq. 31: no tradeoff, so it is the
  default; `Appendix` stays to compare with the paper.
- Over a sea, `glass light` (the light of each pixel of the glass layer, render `glass_light.comp`)
  took 26 of 48 ms. Not the light of the back of the water, which it never has (no diffuse
  transmission), but the registers of the code for it: a back lit at run time alone changed
  nothing. The pass compiles without the back (constant `front`) while no glass in sight may
  transmit diffusely (`Translucent.transmits`, of the layers of its material and program): 11 ms,
  the frame 34 ms, the image the same (`mirai render check`: raft views -30 %, main_vitral -32 %).
- The light under the water crosses the ripples: their slope at the crossing tilts the normal of
  the sun's Fresnel, and they focus it: the area a patch of half a cell lands on with the slopes of
  the waves alone over that with the waves and the ripples, by finite differences, capped at 6 (to
  first order 1 / det(I - (1 - 1/n) w H)), times the pattern (`light_unrippled` to compare). A
  capture shows their rings on the floor. The Gerstner program takes them by the sheet's vertex
  normals; the shafts of the fog take their focus from `water_ripple_caustics.comp`.
- The shafts take the sun down as the floor does: refracted by the still surface (Snell, [T]
  56-60), from that surface (`fog.Medium.surface`; the box of a plane keeps under the troughs, and
  went to its top, short by the reach of the waves), and each colour by its own c
  (`fog.Medium.shade` is of red, green and blue). Diffuse light coming down takes K of §7.1
  (`Medium.diffuse_share`), as the floor's. `sun_unreflected` and `sky_unreflected` reach the fog
  as they reach the floor; before, `sun_unreflected` also took the sky's 1 - R off the shafts and
  `sky_unreflected` did not reach them. Their 1 - R stays that of the still surface: the pattern
  already gathers and spreads by the real one. The index outside glass is the one its F0 is of;
  inside, and for the sun and the sky, the material's IOR: the same when the specular color and
  factor are 1.
- The water's lens under the surface sums the modes the physics keeps at the time of the frame.
  On their lattice exp(i k.x) is the product of a factor of n and one of m, each of its own sine
  and cosine (568 a query, not 16 580), and what each mode needs besides is found once a query,
  not at every step of Newton (`Spectrum_Now`): 1.72 to 0.92 ms a query in release, 2.92 to 2.51
  in dev (`bench_spectra`), the same sum.
- Gerstner's Newton keeps the iterate that misses least, on the CPU and on the GPU.
- The ripples' slope where it tilts a normal (the ocean's program and the sun's Fresnel under the
  water) is the derivative of the bilinear surface between the middles of the cells, cells off the
  grid 0, as the physics feels it (they took differences over one or two cells, and dropped the tilt
  on the outer half cell). Their focus keeps a difference over a cell: the derivative of a bilinear
  surface is constant across a cell along its axis, so its landing would focus by cell edges alone.
- The shafts scatter by the phase of the refracted sun (`media_sun` takes the way the light goes),
  and a medium with an index and no absorption still bends and reflects it. Their shadows stay
  those of the maps of the unbent sun.
- `mirai render check`'s raft views played the scene, and Play shows the swimmer's camera, not the
  editor's: the four showed one image above the water. They no longer play (the waves still move by
  the clock of the application), so `raft_under` is under the water
  (`fog_shafts_under_a_surface_bend_fade_by_colour_and_start_at_it` tests the shafts on the GPU).
- Equations of [T] checked against the pages: `tessendorf2004_equations.md` next to the PDF (not in
  the repository: written from the notes). Where the paper is inconsistent with itself: (44) as
  printed sharpens troughs, not the peaks its text names; the engine takes the sign of Gerstner
  (§5). The sign of Gamma in (60) gives no unit vector (the engine uses `refract`); (63)'s 41.1 deg
  is 41.4 and is the critical angle, not Brewster's.
- Spray follows [T] 46-47: `phys.fluid_fold` gives J- and e-, and spray is thrown along e-.
