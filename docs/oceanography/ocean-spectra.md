# Spectra: how much energy each wave carries

Sources and conventions: [oceanography](oceanography.md#conventions). The random field the
spectrum feeds: [waves](ocean-waves.md#the-random-field-t-36-4243).

The code is `fluid_spectrum.odin`. There is one sea: JONSWAP of the wind over a fetch, times TMA in
a depth, spread as [H80]. The laws it was chosen over are [at the end](#laws-left-out).

## From a frequency spectrum to the modes of a grid

This derivation is our own; no source here gives it. The wind gives a frequency spectrum
$E(\omega)$ and a directional spreading $D(\theta)$ with $\int D\,d\theta = 1$. With
$d^2k = k\,dk\,d\theta$, the density in wavenumber is

$$
F(\mathbf k) = E\big(\omega(k)\big)\,D(\theta)\,\frac{d\omega}{dk}\,\frac1k,\qquad
\int F\,d^2k = \int E\,d\omega = m_0 .
$$

Each mode of a cascade of side $L_c$ stands for $\Delta k_c^2 = (2\pi/L_c)^2$, and
$\langle h^2\rangle = 2\sum P$ ([waves.md](ocean-waves.md#the-random-field-t-36-4243)). So
$\langle h^2\rangle = m_0$ requires

$$
P(\mathbf k) = \tfrac12\,F(\mathbf k)\,\Delta k_c^2\;e^{-k^2\ell^2}\;A .
$$

- **Gain.** $A$ = `wind`$^2$: with `wind` 1 the sea is the physical one, $H_s = 4\sqrt{m_0}$, and
  it goes with `wind`.
- **Cutoff.** $\ell$ = `cutoff` (0.02 m), the small-wave cutoff of [T] 41. **[E]** [T] uses 1 m for
  a single 1000 m patch, which would erase the fine cascades.
- **Test.** A test measures $\sigma^2$ of the modes against $\int E\,d\omega$, within 5 %.
- **Erratum of [A].** The repository stores $\sqrt{2S|d\omega/dk|/k\,\Delta k^2}$ per component,
  which is 8 times the variance.

## JONSWAP ([H] 2.4.1–2.4.5)

$$
E(\omega) = \alpha g^2\omega^{-5}\exp\!\Big[-\tfrac54\Big(\frac{\omega_p}{\omega}\Big)^4\Big]
\,\gamma^{\,r},\qquad
r = \exp\!\Big[-\frac{(\omega-\omega_p)^2}{2\sigma^2\omega_p^2}\Big]
$$

$$
\tilde x = \frac{gF}{U^2},\qquad \alpha = 0.076\,\tilde x^{-0.22},\qquad
\omega_p = 2\pi\cdot3.5\,\frac gU\,\tilde x^{-0.33},\qquad
\sigma = \begin{cases}0.07 & \omega\le\omega_p\\0.09 & \omega>\omega_p\end{cases}
$$

with $\gamma$ = `peak_enhancement` (3.3) and $F$ = `fetch` (100 km).

**Where the data stop.** [H] could not follow the passage from a fetch-limited sea to a fully
developed one, whose limit is Pierson-Moskowitz. The peak of Pierson-Moskowitz,
$(4\beta/5)^{1/4}g/U_{19.5}$, meets that of [H] 2.4.3 at

$$
\tilde x_{dev} = \Big(\frac{2\pi\cdot3.5\cdot1.026}{(0.8\,\beta)^{1/4}}\Big)^{1/0.33}
\approx 1.88\times10^4 ,
$$

which is about 190 km at 10 m/s.

- **Clamp.** The code uses $\tilde x\leftarrow\min(\tilde x,\tilde x_{dev})$: the laws are fits,
  and are not carried past their data.

## Pierson-Moskowitz

The sea fully developed, which limits the fetch above and which the
[bands of Gerstner](ocean-waves.md) take. Sources: [Ho] 18 and [H] 2.4.2.

$$
E(\omega) = \alpha g^2\omega^{-5}\exp\!\Big[-\beta\Big(\frac{\omega_0}{\omega}\Big)^4\Big],\qquad
\alpha = 8.1\times10^{-3},\quad \beta = 0.74,\quad \omega_0 = \frac{g}{U_{19.5}},\quad
U_{19.5} = 1.026\,U_{10}
$$

Its peak is at $\omega_p = (4\beta/5)^{1/4}\omega_0$.

## TMA, finite depth ([B] 7, 10)

$$
E_{TMA}(\omega) = E_{JONSWAP}(\omega)\,\phi_K(\omega, D),\qquad
\phi_K = \frac{\big[k^{-3}\,dk/d\omega\big]_{D}}{\big[k^{-3}\,dk/d\omega\big]_{\infty}} =
\frac{k^{-3}\big(d\omega/dk\big)^{-1}}{2g^2\omega_g^{-5}}
$$

- **Evaluation.** $\phi_K$ is evaluated exactly with the gravity dispersion at the depth:

$$
\omega_g^2 = gk\tanh(kD),\qquad
\frac{d\omega_g}{dk} = \frac{g}{2\omega_g}\big[\tanh kD + kD\,\mathrm{sech}^2kD\big] .
$$

- **Kitaigorodskii.** [A] uses the piecewise approximation of Kitaigorodskii, taken from [Ho].
  It is within 0.02 of this.
- **Parameters.** $\alpha$ and $\omega_p$ are those of [H].
- **Depth.** `depth` decides: with 0, deep water, $\phi_K$ is 1.

## Two seas ([Ho] §6.1, [A])

`distant_*` adds a second wind sea with its own wind, fetch and swell, weighted by
$s_d$ = `distant_share`:

$$
P = A\,\big(P_{sea} + s_d\,P_{distant}\big) .
$$

The energies add, and a test checks that they do.

## Directional spreading

The code is `spectrum_fan`. $D(\theta)$ is the cos-2s of [H80] 4.6–4.7, which integrates to 1 over
$(-\pi,\pi]$. With $\rho = \omega/\omega_p$ and $c_m = g/\omega_p$:

$$
D(\theta) = Q(s)\,\Big|\cos\frac\theta2\Big|^{2s},\qquad
s = \begin{cases}6.97\,\rho^{4.06} & \rho\le1.05\\ 9.77\,\rho^{\mu} & \rho>1.05\end{cases},\qquad
\mu = -2.33-1.45\,\Big(\frac{U}{c_m}-1.17\Big)
$$

The fit holds for $U\ge c_m$: below it, $U/c_m = 1$ is used. $Q$ is exact, through the duplication
formula, and evaluated with $\ln\Gamma$:

$$
Q(s) = \frac{2^{2s-1}\Gamma(s+1)^2}{\pi\,\Gamma(2s+1)} =
\frac{\Gamma(s+1)}{2\sqrt\pi\,\Gamma(s+\frac12)}
$$

### Swell ([Ho] 42–45)

$\xi$ = `swell` $\in[0,1]$ multiplies by a cos-2s that lengthens the long waves. Of two cos-2s the
powers add ([Ho] 44), so $D$ stays in closed form:

$$
s\leftarrow s+s_\xi,\qquad s_\xi = 16\tanh\!\Big(\frac{\omega_p}{\omega}\Big)\xi^2 .
$$

**Shared per ring.** Everything in a mode except $D(\theta)$ depends only on $|\mathbf k|$:
$E(\omega)$, $d\omega/dk$, the cutoff, and $s$ and $Q$ with their $\ln\Gamma$. The modes of one ring
$n^2+m^2$ of a cascade share it (`Spectrum_Ring`), so
$P(\mathbf k) = \mathrm{radial}(|\mathbf k|)\,D(\theta)$. The output is bit-identical, and a test
checks it.

### Errata of [A] corrected here

- It evaluates $\frac2\pi\cos^2$ over the whole circle, so it integrates to 2.
- It mixes the coefficients of [H80] with the exponents of Mitsuyasu.
- Its swell uses $\tanh(\omega/\omega_p)$ instead of $\tanh(\omega_p/\omega)$, which lengthened
  the short waves.

## Laws left out

Implemented to compare them and then removed: no game used them, and the wind, the fetch, the depth
and the swell of the one sea give the looks they were tried for.

- **Phillips** ([T] 40): its amplitude is not physical, and each wind needs its constant.
- **Pierson-Moskowitz** as a sea of its own: it is this one with a long fetch.
- **TMA of 1987** (Bouws et al., Part 2) and **Donelan** (1985): other fits of alpha,
  the peak and the tail.
- **Wallops** (Liu 1985): it takes measured energy, peak and depth, which no wind gives.
- **Spreadings** cos², Mitsuyasu, Donelan-Banner, a power of the cosine, and flat.
