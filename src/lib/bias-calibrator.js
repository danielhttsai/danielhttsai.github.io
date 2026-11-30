// Bias Calibrator: the arithmetic behind /tools/bias-calibrator. Plain ES
// module, no dependencies, so the page bundles it and
// scripts/bias-calibrator-check.mjs runs the same code in Node against R.
//
// Part 1, outcome misclassification (quantitative bias analysis, matrix
// method; Lash, Fox & Fink; Fox, MacLehose & Lash 2021). The probabilistic
// version follows episensr::probsens(type = "outcome") step for step: Se/Sp
// drawn, summary-level correction (systematic error), record-level
// resampling through PPV/NPV, then conventional random error.
//
// Part 2, empirical calibration with negative (and optionally positive)
// controls, as in EmpiricalCalibration (Schuemie et al. Stat Med 2014;
// PNAS 2018): fitNull, calibrateP, fitSystematicErrorModel,
// convertNullToErrorModel and calibrateConfidenceInterval.

// ---------------------------------------------------------------------------
// Distributions

const SQRT2PI = Math.sqrt(2 * Math.PI);
const LN_SQRT_PI = 0.5 * Math.log(Math.PI);

const LANCZOS = [0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
  -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7];
export function lgamma(x) {
  if (x < 0.5) return Math.log(Math.PI / Math.abs(Math.sin(Math.PI * x))) - lgamma(1 - x);
  x -= 1;
  let a = LANCZOS[0];
  const t = x + 7.5;
  for (let i = 1; i < 9; i++) a += LANCZOS[i] / (x + i);
  return 0.5 * Math.log(2 * Math.PI) + (x + 0.5) * Math.log(t) - t + Math.log(a);
}

// erfc(z) = Q(1/2, z^2): series for small z, Lentz continued fraction otherwise,
// so far-tail probabilities keep their relative precision.
function erfc(z) {
  if (z < 0) return 2 - erfc(-z);
  if (z === 0) return 1;
  const x = z * z;
  if (x < 1.5) {
    // P(1/2, x) by series
    let sum = 1 / 0.5, del = sum, ap = 0.5;
    for (let n = 0; n < 500; n++) {
      ap += 1; del *= x / ap; sum += del;
      if (Math.abs(del) < Math.abs(sum) * 1e-17) break;
    }
    const p = sum * Math.exp(-x + 0.5 * Math.log(x) - LN_SQRT_PI);
    return 1 - p;
  }
  // Q(1/2, x) by continued fraction
  const a = 0.5, FPMIN = 1e-300;
  let b = x + 1 - a, c = 1 / FPMIN, d = 1 / b, h = d;
  for (let i = 1; i < 500; i++) {
    const an = -i * (i - a);
    b += 2;
    d = an * d + b; if (Math.abs(d) < FPMIN) d = FPMIN;
    c = b + an / c; if (Math.abs(c) < FPMIN) c = FPMIN;
    d = 1 / d;
    const del = d * c;
    h *= del;
    if (Math.abs(del - 1) < 1e-16) break;
  }
  return Math.exp(-x + 0.5 * Math.log(x) - LN_SQRT_PI) * h;
}

export const pnorm = (x, mu = 0, sd = 1) => 0.5 * erfc(-(x - mu) / sd / Math.SQRT2);
export const dnorm = (x, mu = 0, sd = 1) => Math.exp(-0.5 * ((x - mu) / sd) ** 2) / (SQRT2PI * sd);

// Acklam's rational approximation (relative error 1e-9); qnorm adds one Halley step.
const QA = [-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02, 1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00];
const QB = [-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02, 6.680131188771972e+01, -1.328068155288572e+01];
const QC = [-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00, -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00];
const QD = [7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00, 3.754408661907416e+00];
function qnormFast(p) {
  if (p <= 0) return -Infinity;
  if (p >= 1) return Infinity;
  const pl = 0.02425;
  if (p < pl) {
    const q = Math.sqrt(-2 * Math.log(p));
    return (((((QC[0] * q + QC[1]) * q + QC[2]) * q + QC[3]) * q + QC[4]) * q + QC[5]) / ((((QD[0] * q + QD[1]) * q + QD[2]) * q + QD[3]) * q + 1);
  }
  if (p > 1 - pl) {
    const q = Math.sqrt(-2 * Math.log(1 - p));
    return -(((((QC[0] * q + QC[1]) * q + QC[2]) * q + QC[3]) * q + QC[4]) * q + QC[5]) / ((((QD[0] * q + QD[1]) * q + QD[2]) * q + QD[3]) * q + 1);
  }
  const q = p - 0.5, r = q * q;
  return (((((QA[0] * r + QA[1]) * r + QA[2]) * r + QA[3]) * r + QA[4]) * r + QA[5]) * q / (((((QB[0] * r + QB[1]) * r + QB[2]) * r + QB[3]) * r + QB[4]) * r + 1);
}
export function qnorm(p) {
  let x = qnormFast(p);
  if (!isFinite(x)) return x;
  const e = pnorm(x) - p;
  const u = e * SQRT2PI * Math.exp(x * x / 2);
  x -= u / (1 + x * u / 2);
  return x;
}
const Z975 = qnorm(0.975);

// Regularised incomplete beta I_x(a, b) (Lentz continued fraction).
function betacf(x, a, b) {
  const FPMIN = 1e-300;
  const qab = a + b, qap = a + 1, qam = a - 1;
  let c = 1, d = 1 - qab * x / qap;
  if (Math.abs(d) < FPMIN) d = FPMIN;
  d = 1 / d;
  let h = d;
  for (let m = 1; m <= 20000; m++) {
    const m2 = 2 * m;
    let aa = m * (b - m) * x / ((qam + m2) * (a + m2));
    d = 1 + aa * d; if (Math.abs(d) < FPMIN) d = FPMIN;
    c = 1 + aa / c; if (Math.abs(c) < FPMIN) c = FPMIN;
    d = 1 / d; h *= d * c;
    aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2));
    d = 1 + aa * d; if (Math.abs(d) < FPMIN) d = FPMIN;
    c = 1 + aa / c; if (Math.abs(c) < FPMIN) c = FPMIN;
    d = 1 / d;
    const del = d * c;
    h *= del;
    if (Math.abs(del - 1) < 1e-15) break;
  }
  return h;
}
const lbeta = (a, b) => lgamma(a) + lgamma(b) - lgamma(a + b);
export function pbeta(x, a, b) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  const front = Math.exp(a * Math.log(x) + b * Math.log1p(-x) - lbeta(a, b));
  if (x < (a + 1) / (a + b + 2)) return front * betacf(x, a, b) / a;
  return 1 - front * betacf(1 - x, b, a) / b;
}
export function qbeta(p, a, b) {
  if (p <= 0) return 0;
  if (p >= 1) return 1;
  const lb = lbeta(a, b);
  let lo = 0, hi = 1;
  // start from the normal approximation, clamped inside (0, 1)
  const m = a / (a + b), s = Math.sqrt(a * b / ((a + b) ** 2 * (a + b + 1)));
  let x = Math.min(1 - 1e-12, Math.max(1e-12, m + s * qnormFast(p)));
  for (let it = 0; it < 200; it++) {
    const f = pbeta(x, a, b) - p;
    if (f > 0) hi = x; else lo = x;
    const pdf = Math.exp((a - 1) * Math.log(x) + (b - 1) * Math.log1p(-x) - lb);
    let nx = pdf > 0 && isFinite(pdf) ? x - f / pdf : NaN;
    if (!(nx > lo && nx < hi)) nx = (lo + hi) / 2;
    if (Math.abs(nx - x) < 1e-14 * Math.max(1e-3, x)) return nx;
    x = nx;
  }
  return x;
}

// Trapezoidal distribution on [min, max], flat between mode1 and mode2.
export function qtrap(u, [a, b, c, d]) {
  if (d <= a) return a;
  const h = 2 / (d + c - b - a);
  const f1 = h * (b - a) / 2, f2 = f1 + h * (c - b);
  if (u <= f1) return a + Math.sqrt(2 * u * (b - a) / h);
  if (u <= f2) return b + (u - f1) / h;
  return d - Math.sqrt(2 * (1 - u) * (d - c) / h);
}

/** Beta(alpha, beta) with the given mean and SD (method of moments); null if impossible. */
export function betaFromMeanSd(m, s) {
  if (!(m > 0 && m < 1 && s > 0)) return null;
  const k = m * (1 - m) / (s * s) - 1;
  if (!(k > 0)) return null;
  return [m * k, (1 - m) * k];
}

// ---------------------------------------------------------------------------
// Seeded RNG: xoshiro128** seeded through splitmix32; 53-bit uniforms in (0, 1).

export function makeRng(seed = 20140101) {
  let x = seed >>> 0;
  const sm = () => {
    x = (x + 0x9e3779b9) >>> 0;
    let z = x;
    z = Math.imul(z ^ (z >>> 16), 0x85ebca6b) >>> 0;
    z = Math.imul(z ^ (z >>> 13), 0xc2b2ae35) >>> 0;
    return (z ^ (z >>> 16)) >>> 0;
  };
  let s0 = sm(), s1 = sm(), s2 = sm(), s3 = sm();
  const next = () => {
    const r = Math.imul(((Math.imul(s1, 5) << 7) | (Math.imul(s1, 5) >>> 25)), 9) >>> 0;
    const t = s1 << 9;
    s2 ^= s0; s3 ^= s1; s1 ^= s2; s0 ^= s3; s2 ^= t;
    s3 = (s3 << 11) | (s3 >>> 21);
    return r;
  };
  const unif = () => ((next() >>> 5) * 67108864 + (next() >>> 6) + 0.5) / 9007199254740992;
  const norm = () => qnormFast(unif());
  function gamma(k) {
    if (k < 1) return gamma(k + 1) * Math.pow(unif(), 1 / k);
    const d = k - 1 / 3, c = 1 / Math.sqrt(9 * d);
    for (;;) {
      let z, v;
      do { z = norm(); v = 1 + c * z; } while (v <= 0);
      v = v * v * v;
      const u = unif();
      if (u < 1 - 0.0331 * z ** 4) return d * v;
      if (Math.log(u) < 0.5 * z * z + d * (1 - v + Math.log(v))) return d * v;
    }
  }
  function beta(a, b) {
    if (!(a > 0 && b > 0)) return NaN;
    const g1 = gamma(a), g2 = gamma(b);
    return g1 / (g1 + g2);
  }
  // Binomial: inversion for a small mean, Hormann's BTRS otherwise.
  function binom(n, p) {
    if (!(n >= 0) || !(p >= 0 && p <= 1)) return NaN;
    n = Math.round(n);
    if (n === 0 || p === 0) return 0;
    if (p === 1) return n;
    if (p > 0.5) return n - binom(n, 1 - p);
    const q = 1 - p;
    if (n * p < 10) {
      const s = p / q, a = (n + 1) * s;
      let r = Math.pow(q, n), u = unif(), k = 0;
      while (u > r) {
        u -= r; k++;
        if (k > n) return n;
        r *= a / k - s;
      }
      return k;
    }
    const spq = Math.sqrt(n * p * q);
    const b = 1.15 + 2.53 * spq, a = -0.0873 + 0.0248 * b + 0.01 * p, c = n * p + 0.5, vr = 0.92 - 4.2 / b;
    const alpha = (2.83 + 5.1 / b) * spq, lpq = Math.log(p / q), m = Math.floor((n + 1) * p);
    const h = lgamma(m + 1) + lgamma(n - m + 1);
    for (;;) {
      const u = unif() - 0.5, us = 0.5 - Math.abs(u);
      let v = unif();
      const k = Math.floor((2 * a / us + b) * u + c);
      if (k < 0 || k > n) continue;
      if (us >= 0.07 && v <= vr) return k;
      v = Math.log(v * alpha / (a / (us * us) + b));
      if (v <= h - lgamma(k + 1) - lgamma(n - k + 1) + (k - m) * lpq) return k;
    }
  }
  return { unif, norm, gamma, beta, binom };
}

/** R's default quantile (type 7). `s` must be sorted. */
export function quantile7(s, p) {
  if (!s.length) return NaN;
  const h = (s.length - 1) * p, lo = Math.floor(h);
  return lo + 1 < s.length ? s[lo] + (h - lo) * (s[lo + 1] - s[lo]) : s[lo];
}
const summarise = (arr) => {
  const s = Float64Array.from(arr.filter((v) => isFinite(v))).sort();
  return { median: quantile7(s, 0.5), lo: quantile7(s, 0.025), hi: quantile7(s, 0.975), n: s.length };
};

// ---------------------------------------------------------------------------
// Part 1: outcome misclassification

/** Corrected number of true cases from observed cases, group size, Se and Sp. */
export const correctCases = (cases, n, se, sp) => (cases - (1 - sp) * n) / (se - (1 - sp));

const rr = (A, n1, B, n0) => (A / n1) / (B / n0);
const or = (A, n1, B, n0) => (A / (n1 - A)) / (B / (n0 - B));
const irr = (A, t1, B, t0) => (A / t1) / (B / t0);
const seLogRr = (a, n1, b, n0) => Math.sqrt(1 / a - 1 / n1 + 1 / b - 1 / n0);
const seLogOr = (a, n1, b, n0) => Math.sqrt(1 / a + 1 / (n1 - a) + 1 / b + 1 / (n0 - b));
const seLogIrr = (a, b) => Math.sqrt(1 / a + 1 / b);

/**
 * Deterministic (simple) bias analysis.
 * d: { a1, n1, a0, n0, t1?, t0? }  cases, persons (and person-time) in the exposed (1) and reference (0) arms
 * p: { se1, sp1, se0, sp0 }
 * obs (optional): { measure: "RR" | "OR" | "HR", est, lo, hi }  the study's own (adjusted) estimate
 */
export function qbaDeterministic(d, p, obs) {
  const { a1, n1, a0, n0, t1, t0 } = d;
  const A = correctCases(a1, n1, p.se1, p.sp1);
  const B = correctCases(a0, n0, p.se0, p.sp0);
  const ok = A > 0 && B > 0 && n1 - A > 0 && n0 - B > 0;
  const hasT = t1 > 0 && t0 > 0;
  const ci = (est, se) => [est * Math.exp(-Z975 * se), est * Math.exp(Z975 * se)];
  const observed = {
    RR: { est: rr(a1, n1, a0, n0), ci: ci(rr(a1, n1, a0, n0), seLogRr(a1, n1, a0, n0)) },
    OR: { est: or(a1, n1, a0, n0), ci: ci(or(a1, n1, a0, n0), seLogOr(a1, n1, a0, n0)) },
  };
  if (hasT) observed.HR = { est: irr(a1, t1, a0, t0), ci: ci(irr(a1, t1, a0, t0), seLogIrr(a1, a0)) };
  else observed.HR = observed.RR;
  const corrected = ok ? { RR: rr(A, n1, B, n0), OR: or(A, n1, B, n0) } : null;
  if (corrected) corrected.HR = hasT ? irr(A, t1, B, t0) : corrected.RR;
  let adjusted = null;
  if (corrected && obs && obs.est > 0) {
    const bf = corrected[obs.measure] / observed[obs.measure].est;
    adjusted = { biasFactor: bf, est: obs.est * bf, lo: obs.lo > 0 ? obs.lo * bf : NaN, hi: obs.hi > 0 ? obs.hi * bf : NaN };
  }
  return { ok, hasT, counts: { A, B, C: n1 - A, D: n0 - B }, observed, corrected, adjusted };
}

/**
 * Draw `iter` values from one Se/Sp distribution given uniforms.
 * dist: { type: "fixed", value } | { type: "beta", a, b } | { type: "trap", v: [min, mode1, mode2, max] }
 */
function fromUniform(dist, u) {
  if (dist.type === "fixed") return dist.value;
  if (dist.type === "beta") return qbeta(u, dist.a, dist.b);
  return qtrap(u, dist.v);
}

/**
 * Probabilistic bias analysis, after episensr::probsens(type = "outcome"),
 * extended with person-time (rate ratio) and with the study's own estimate.
 * dist: { se1, sp1, se0?, sp0? }  se0/sp0 given = differential, drawn correlated (corrSe, corrSp) by NORTA
 */
export function qbaProbabilistic(d, dist, opts = {}) {
  const { iter = 10000, seed = 1, corrSe = 0.8, corrSp = 0.8, obs = null } = opts;
  const { a1, n1, a0, n0, t1, t0 } = d;
  const hasT = t1 > 0 && t0 > 0;
  const differential = !!(dist.se0 && dist.sp0);
  const rng = makeRng(seed);
  const crude = { RR: rr(a1, n1, a0, n0), OR: or(a1, n1, a0, n0), HR: hasT ? irr(a1, t1, a0, t0) : rr(a1, n1, a0, n0) };
  const seObs = obs && obs.lo > 0 && obs.hi > obs.lo ? (Math.log(obs.hi) - Math.log(obs.lo)) / (2 * Z975) : NaN;
  const out = { sysRR: [], sysOR: [], sysHR: [], totRR: [], totOR: [], totHR: [], sysAdj: [], totAdj: [], se1: [], sp1: [] };
  let dropped = 0;
  const r1 = Math.sqrt(1 - corrSe * corrSe), r2 = Math.sqrt(1 - corrSp * corrSp);
  for (let i = 0; i < iter; i++) {
    let se1, se0, sp1, sp0;
    if (differential) {
      const z1 = rng.norm(), z2 = corrSe * z1 + r1 * rng.norm();
      const z3 = rng.norm(), z4 = corrSp * z3 + r2 * rng.norm();
      se1 = fromUniform(dist.se1, pnorm(z1)); se0 = fromUniform(dist.se0, pnorm(z2));
      sp1 = fromUniform(dist.sp1, pnorm(z3)); sp0 = fromUniform(dist.sp0, pnorm(z4));
    } else {
      se1 = se0 = fromUniform(dist.se1, rng.unif());
      sp1 = sp0 = fromUniform(dist.sp1, rng.unif());
    }
    // summary-level correction
    const A = correctCases(a1, n1, se1, sp1), B = correctCases(a0, n0, se0, sp0);
    const C = n1 - A, D = n0 - B;
    // record-level: true prevalence, PPV/NPV, resampled true cases
    const p1 = rng.beta(A, C), p0 = rng.beta(B, D);
    const ppv1 = se1 * p1 / (se1 * p1 + (1 - sp1) * (1 - p1));
    const ppv0 = se0 * p0 / (se0 * p0 + (1 - sp0) * (1 - p0));
    const npv1 = sp1 * (1 - p1) / ((1 - se1) * p1 + sp1 * (1 - p1));
    const npv0 = sp0 * (1 - p0) / ((1 - se0) * p0 + sp0 * (1 - p0));
    const Ab = rng.binom(a1, ppv1) + rng.binom(n1 - a1, 1 - npv1);
    const Bb = rng.binom(a0, ppv0) + rng.binom(n0 - a0, 1 - npv0);
    const z = rng.norm();
    if (!(A > 0 && B > 0 && C > 0 && D > 0 && Ab > 0 && Bb > 0 && n1 - Ab > 0 && n0 - Bb > 0)) { dropped++; continue; }
    const sRR = rr(A, n1, B, n0), sOR = or(A, n1, B, n0), sHR = hasT ? irr(A, t1, B, t0) : sRR;
    out.sysRR.push(sRR); out.sysOR.push(sOR); out.sysHR.push(sHR);
    out.totRR.push(rr(Ab, n1, Bb, n0) * Math.exp(-z * seLogRr(Ab, n1, Bb, n0)));
    out.totOR.push(or(Ab, n1, Bb, n0) * Math.exp(-z * seLogOr(Ab, n1, Bb, n0)));
    out.totHR.push(hasT ? irr(Ab, t1, Bb, t0) * Math.exp(-z * seLogIrr(Ab, Bb)) : out.totRR[out.totRR.length - 1]);
    if (obs && obs.est > 0) {
      const sys = obs.est * ({ RR: sRR, OR: sOR, HR: sHR }[obs.measure] / crude[obs.measure]);
      out.sysAdj.push(sys);
      if (isFinite(seObs)) out.totAdj.push(sys * Math.exp(-z * seObs));
    }
    out.se1.push(se1); out.sp1.push(sp1);
  }
  const res = { iter, dropped, kept: iter - dropped, hasT, differential };
  for (const k of ["sysRR", "sysOR", "sysHR", "totRR", "totOR", "totHR", "sysAdj", "totAdj"]) res[k] = out[k].length ? summarise(out[k]) : null;
  res.draws = out;
  return res;
}

// ---------------------------------------------------------------------------
// Part 2: empirical calibration

// R's optim(method = "Nelder-Mead") (nmmin in src/appl/optim.c), ported line
// for line so fitNull lands where EmpiricalCalibration::fitNull lands.
export function nelderMead(fn, start, { reltol = 1.490116119384765625e-8, abstol = -Infinity, maxit = 500 } = {}) {
  const BIG = 1.0e35, alpha = 1, bet = 0.5, gamm = 2;
  const n = start.length, n1 = n + 1, C = n + 2;
  const Bvec = start.slice();
  const P = Array.from({ length: n1 }, () => new Float64Array(n + 2));
  let f = fn(Bvec);
  if (!isFinite(f)) throw new Error("function cannot be evaluated at initial parameters");
  let funcount = 1;
  const convtol = reltol * (Math.abs(f) + reltol);
  P[n1 - 1][0] = f;
  for (let i = 0; i < n; i++) P[i][0] = Bvec[i];
  let L = 1, size = 0, step = 0;
  for (let i = 0; i < n; i++) if (0.1 * Math.abs(Bvec[i]) > step) step = 0.1 * Math.abs(Bvec[i]);
  if (step === 0) step = 0.1;
  for (let j = 2; j <= n1; j++) {
    for (let i = 0; i < n; i++) P[i][j - 1] = Bvec[i];
    let trystep = step;
    while (P[j - 2][j - 1] === Bvec[j - 2]) { P[j - 2][j - 1] = Bvec[j - 2] + trystep; trystep *= 10; }
    size += trystep;
  }
  let oldsize = size, calcvert = true, fail = 0;
  const ev = () => { let v = fn(Bvec); if (!isFinite(v)) v = BIG; funcount++; return v; };
  do {
    if (calcvert) {
      for (let j = 0; j < n1; j++) if (j + 1 !== L) {
        for (let i = 0; i < n; i++) Bvec[i] = P[i][j];
        P[n1 - 1][j] = ev();
      }
      calcvert = false;
    }
    let VL = P[n1 - 1][L - 1], VH = VL, H = L;
    for (let j = 1; j <= n1; j++) if (j !== L) {
      const v = P[n1 - 1][j - 1];
      if (v < VL) { L = j; VL = v; }
      if (v > VH) { H = j; VH = v; }
    }
    if (VH <= VL + convtol || VL <= abstol) break;
    for (let i = 0; i < n; i++) {
      let temp = -P[i][H - 1];
      for (let j = 0; j < n1; j++) temp += P[i][j];
      P[i][C - 1] = temp / n;
    }
    for (let i = 0; i < n; i++) Bvec[i] = (1 + alpha) * P[i][C - 1] - alpha * P[i][H - 1];
    const VR = ev();
    if (VR < VL) {
      P[n1 - 1][C - 1] = VR;
      for (let i = 0; i < n; i++) { const t = gamm * Bvec[i] + (1 - gamm) * P[i][C - 1]; P[i][C - 1] = Bvec[i]; Bvec[i] = t; }
      const fe = ev();
      if (fe < VR) { for (let i = 0; i < n; i++) P[i][H - 1] = Bvec[i]; P[n1 - 1][H - 1] = fe; }
      else { for (let i = 0; i < n; i++) P[i][H - 1] = P[i][C - 1]; P[n1 - 1][H - 1] = VR; }
    } else {
      if (VR < VH) { for (let i = 0; i < n; i++) P[i][H - 1] = Bvec[i]; P[n1 - 1][H - 1] = VR; }
      for (let i = 0; i < n; i++) Bvec[i] = (1 - bet) * P[i][H - 1] + bet * P[i][C - 1];
      const fc = ev();
      if (fc < P[n1 - 1][H - 1]) { for (let i = 0; i < n; i++) P[i][H - 1] = Bvec[i]; P[n1 - 1][H - 1] = fc; }
      else if (VR >= VH) {
        calcvert = true; size = 0;
        for (let j = 0; j < n1; j++) if (j + 1 !== L) for (let i = 0; i < n; i++) {
          P[i][j] = bet * (P[i][j] - P[i][L - 1]) + P[i][L - 1];
          size += Math.abs(P[i][j] - P[i][L - 1]);
        }
        if (size < oldsize) oldsize = size; else { fail = 10; break; }
      }
    }
  } while (funcount <= maxit);
  const par = []; for (let i = 0; i < n; i++) par.push(P[i][L - 1]);
  return { par, value: P[n1 - 1][L - 1], fail: funcount > maxit ? 1 : fail, funcount };
}

// The package's gaussianProduct and R::dnorm(log = TRUE), evaluated in the
// same order as its C++ so that Nelder-Mead walks the same path.
const gaussianProduct = (mu1, mu2, sd1, sd2) => {
  const v = sd1 * sd1 + sd2 * sd2;
  return (1 / (Math.sqrt(2 * Math.PI) * Math.sqrt(v))) * Math.exp(-((mu1 - mu2) * (mu1 - mu2)) / (2 * v));
};
const M_LN_SQRT_2PI = 0.918938533204672741780329736406;
const dnormLog = (x, mu, sigma) => { const z = (x - mu) / sigma; return -(M_LN_SQRT_2PI + 0.5 * z * z + Math.log(sigma)); };

function logLikelihoodNull(theta, logRr, se) {
  if (theta[1] <= 0) return Infinity;
  const sd = 1 / Math.sqrt(theta[1]);
  let r = 0;
  if (sd < 1e-6) for (let i = 0; i < logRr.length; i++) r -= dnormLog(theta[0], logRr[i], se[i]);
  else for (let i = 0; i < logRr.length; i++) r -= Math.log(gaussianProduct(logRr[i], theta[0], se[i], sd));
  return r === 0 ? Infinity : r;
}

const usable = (logRr, se, extra) => {
  const idx = [];
  for (let i = 0; i < logRr.length; i++) if (isFinite(logRr[i]) && isFinite(se[i]) && se[i] > 0 && (!extra || isFinite(extra[i]))) idx.push(i);
  return idx;
};

/** EmpiricalCalibration::fitNull (3.1.4): { mean, sd } of the systematic-error null N(mean, sd^2).
 *  As in the package, estimates beyond a relative risk of 0.01 or 100 are left out. */
export function fitNull(logRr, se) {
  const idx = usable(logRr, se).filter((i) => Math.abs(logRr[i]) <= Math.log(100));
  if (!idx.length) return { mean: NaN, sd: NaN, n: 0 };
  const x = idx.map((i) => logRr[i]), s = idx.map((i) => se[i]);
  const fit = nelderMead((t) => logLikelihoodNull(t, x, s), [0, 1]);
  return { mean: fit.par[0], sd: 1 / Math.sqrt(fit.par[1]), n: idx.length, ll: -fit.value };
}

/** EmpiricalCalibration::calibrateP (asymptotic null). */
export function calibrateP(nul, logRr, se, twoSided = true, upper = true) {
  const v = Math.sqrt(nul.sd ** 2 + se ** 2);
  const pUpper = pnorm((nul.mean - logRr) / v), pLower = pnorm((logRr - nul.mean) / v);
  return twoSided ? 2 * Math.min(pUpper, pLower) : upper ? pUpper : pLower;
}
export function traditionalP(logRr, se) {
  const z = logRr / se;
  return 2 * Math.min(pnorm(-z), pnorm(z));
}

/** computeExpectedAbsoluteSystematicError: E|X| for X ~ N(mean, sd^2). */
export function ease(nul) {
  const { mean: mu, sd: s } = nul;
  if (mu === 0 && s === 0) return 0;
  if (s === 0) return Math.abs(mu);
  return mu * (1 - 2 * pnorm(-mu / s)) + 2 * s * dnorm(mu / s);
}

/** convertNullToErrorModel: constant mean and SD of systematic error. */
export const nullToModel = (nul) => [nul.mean, 1, nul.sd, 0];

function minLogLikErrorModel(theta, logRr, se, trueLogRr) {
  let r = 0;
  for (let i = 0; i < logRr.length; i++) {
    const mean = theta[0] + theta[1] * trueLogRr[i];
    const sd = theta[2] + theta[3] * Math.abs(trueLogRr[i]);
    if (sd < 0) return 99999;
    r += sd < 1e-6 ? -dnormLog(logRr[i], mean, se[i]) : -Math.log(gaussianProduct(logRr[i], mean, se[i], sd));
  }
  return isFinite(r) ? r : 99999;
}

/**
 * fitSystematicErrorModel (negative and positive controls): returns
 * [meanIntercept, meanSlope, sdIntercept, sdSlope]. R uses BFGS from
 * (0, 1, 0.1, 0); here Nelder-Mead is restarted from its own optimum until
 * it stops improving, which reaches the same maximum.
 */
export function fitSystematicErrorModel(logRr, se, trueLogRr) {
  const idx = usable(logRr, se, trueLogRr);
  const x = idx.map((i) => logRr[i]), s = idx.map((i) => se[i]), t = idx.map((i) => trueLogRr[i]);
  const fn = (th) => minLogLikErrorModel(th, x, s, t);
  let fit = nelderMead(fn, [0, 1, 0.1, 0], { reltol: 1e-14, maxit: 20000 });
  for (let k = 0; k < 50; k++) {
    const again = nelderMead(fn, fit.par, { reltol: 1e-14, maxit: 20000 });
    const better = fit.value - again.value > 1e-12;
    fit = again.value <= fit.value ? again : fit;
    if (!better) break;
  }
  return fit.par;
}

/** calibrateConfidenceInterval for one estimate: { logRr, lo, hi, se } on the log scale. */
export function calibrateCI(logRr, se, model, ciWidth = 0.95) {
  const [a, b, c, d] = model;
  const z0 = qnorm((1 - ciWidth) / 2);
  const opt = (x, z) => {
    const mean = a + b * x, sd = c + d * Math.abs(x);
    return z + (mean - logRr) / Math.sqrt(sd * sd + se * se);
  };
  const root = (z) => {
    let lo = -100, hi = 100, flo = opt(lo, z), fhi = opt(hi, z);
    if ((flo < 0 && fhi < 0) || (flo > 0 && fhi > 0)) return NaN;
    for (let i = 0; i < 200; i++) {
      const mid = (lo + hi) / 2, fm = opt(mid, z);
      if (fm === 0) return mid;
      if ((fm < 0) === (flo < 0)) { lo = mid; flo = fm; } else hi = mid;
      if (hi - lo < 1e-13) break;
    }
    return (lo + hi) / 2;
  };
  const est = root(0), lb = root(-z0), ub = root(z0);
  return { logRr: est, lo: lb, hi: ub, se: (lb - ub) / (2 * z0) };
}

/**
 * Everything the page shows for one primary estimate.
 * controls: [{ logRr, se, trueLogRr }] (trueLogRr 0 = negative control)
 */
export function empiricalCalibration(controls, primary) {
  const neg = controls.filter((c) => c.trueLogRr === 0);
  const pos = controls.filter((c) => c.trueLogRr !== 0 && isFinite(c.trueLogRr));
  const nul = fitNull(neg.map((c) => c.logRr), neg.map((c) => c.se));
  const model = pos.length
    ? fitSystematicErrorModel(controls.map((c) => c.logRr), controls.map((c) => c.se), controls.map((c) => c.trueLogRr))
    : nullToModel(nul);
  const out = { null: nul, ease: ease(nul), model, nNeg: neg.length, nPos: pos.length };
  if (primary && isFinite(primary.logRr) && primary.se > 0) {
    out.p = traditionalP(primary.logRr, primary.se);
    out.calP = calibrateP(nul, primary.logRr, primary.se);
    out.ci = calibrateCI(primary.logRr, primary.se, model);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Parsing helpers shared by the page and the check script

/** First number in a validation string such as "89.4% (95% CI 88.2-90.6)" or "0.84 (0.79-0.89)", as a proportion. */
export function parseAccuracy(s) {
  if (!s) return null;
  const str = String(s);
  const m = str.match(/(\d+(?:\.\d+)?)\s*(%?)/);
  if (!m) return null;
  const pct = m[2] === "%" || parseFloat(m[1]) > 1;
  const k = pct ? 100 : 1;
  const v = parseFloat(m[1]) / k;
  if (!(v > 0 && v <= 1)) return null;
  // a confidence interval right after the point estimate: "(95% CI a-b)" or "(a-b)"
  const rest = str.slice(m.index + m[0].length);
  const ci = rest.match(/^\s*\((?:95%\s*CI:?\s*)?(\d+(?:\.\d+)?)\s*%?\s*(?:-|–|to|,)\s*(\d+(?:\.\d+)?)\s*%?\s*\)/i);
  let lo = null, hi = null;
  if (ci) {
    lo = parseFloat(ci[1]) / k; hi = parseFloat(ci[2]) / k;
    if (!(lo <= v && v <= hi && hi <= 1)) lo = hi = null;
  }
  return { value: v, lo, hi };
}

// Pasted control tables, one control per row, no syntax to learn:
//   name  HR  lower  upper          e.g. "Ingrown nail  1.12 (0.91-1.38)"
//   name  logRr  seLogRr
// A header row, when present, names the columns (logRr / seLogRr / HR / lower /
// upper / trueLogRr / true RR / groundTruth, in the usual spellings, from CSV,
// TSV or an R print). A true effect other than 1 marks a positive control; a
// missing true effect (NA), or groundTruth 1, marks the study's own estimate.
const NUM_RE = /^[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?$/;
const isNa = (t) => /^(na|nan|null|-|—|\.)$/i.test(t);
function tokens(line) {
  const out = [];
  for (let t of line.split(/[\s,;|]+/)) {
    t = t.replace(/^[([{]+|[)\]}]+$/g, "");
    if (!t) continue;
    const range = t.match(/^(\d*\.?\d+)(?:-|–|—|~|to)(\d*\.?\d+)$/);
    if (range) { out.push(range[1], range[2]); continue; }
    out.push(t);
  }
  return out;
}
const kindOf = (h) => {
  const k = h.toLowerCase().replace(/[^a-z0-9]/g, "");
  if (!k) return null;
  if (/^(groundtruth|outcometype|controltype|ispositive)$/.test(k)) return "gt";
  if (/true/.test(k)) return /log/.test(k) ? "trueLog" : "trueRatio";
  if (/^(se|sd)$|^se|stderr|standarderror/.test(k)) return "se";
  if (/^(lo|lb|lcl|ll|lci|l95|cil)$|lower|cilow|lb95|lcl95/.test(k)) return "lower";
  if (/^(hi|ub|ucl|ul|uci|u95|ciu)$|upper|ciup|ub95|ucl95/.test(k)) return "upper";
  if (/^(log|ln)|^(beta|coef|b)$/.test(k)) return "log";
  if (/^(hr|rr|or|irr|sir|ratio|estimate|est|point|effect|hazardratio|oddsratio|riskratio|rateratio)$|^(hr|rr|or|irr)(95|adj|adjusted)$/.test(k)) return "ratio";
  return null;
};
const headerCells = (line) => (line.includes("\t") ? line.split("\t") : line.includes(",") ? line.split(",") : line.split(/\s+/)).map((s) => s.trim()).filter(Boolean);
export function parseControls(text) {
  const lines = String(text || "").split(/\r?\n/).map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));
  const res = { controls: [], primaries: [], skipped: [] };
  if (!lines.length) return res;
  let header = null;
  const first = tokens(lines[0]);
  if (!first.some((t) => NUM_RE.test(t))) {
    const kinds = headerCells(lines[0]).map(kindOf).filter(Boolean);
    if (kinds.length >= 2) header = kinds;
    lines.shift();
  }
  for (const line of lines) {
    const toks = tokens(line);
    const numIdx = toks.map((t, i) => (NUM_RE.test(t) || isNa(t) ? i : -1)).filter((i) => i >= 0);
    let row = null;
    if (header) {
      // the data columns are the last numeric (or NA) cells; before them, a row number or a name
      if (numIdx.length >= header.length) {
        const use = numIdx.slice(numIdx.length - header.length);
        const v = {};
        header.forEach((k, j) => { const t = toks[use[j]]; v[k] = isNa(t) ? NaN : parseFloat(t); });
        const name = toks.filter((t, i) => !use.includes(i) && !(i === 0 && NUM_RE.test(t))).join(" ");
        row = { name, trueLogRr: 0 };
        if ("log" in v) { row.logRr = v.log; row.se = v.se; }
        else if ("ratio" in v) {
          row.logRr = Math.log(v.ratio);
          row.se = "se" in v ? v.se : (Math.log(v.upper) - Math.log(v.lower)) / (2 * Z975);
        }
        if ("trueLog" in v) row.trueLogRr = v.trueLog;
        else if ("trueRatio" in v) row.trueLogRr = Math.log(v.trueRatio);
        if ("gt" in v && v.gt === 1) row.trueLogRr = NaN;
      }
    } else {
      const nums = numIdx.filter((i) => !isNa(toks[i])).map((i) => parseFloat(toks[i]));
      const name = toks.filter((t) => !NUM_RE.test(t) && !isNa(t)).join(" ");
      const [e, l, u] = nums.slice(-3);
      if (nums.length >= 3 && l > 0 && l <= e && e <= u && l < u) {
        row = { name, logRr: Math.log(e), se: (Math.log(u) - Math.log(l)) / (2 * Z975), trueLogRr: 0 };
      } else if (nums.length >= 2 && nums[nums.length - 1] > 0) {
        row = { name, logRr: nums[nums.length - 2], se: nums[nums.length - 1], trueLogRr: 0 };
      }
    }
    if (!row || !isFinite(row.logRr) || !(row.se > 0 && isFinite(row.se))) { res.skipped.push(line); continue; }
    if (Number.isNaN(row.trueLogRr)) res.primaries.push(row);
    else res.controls.push(row);
  }
  return res;
}
