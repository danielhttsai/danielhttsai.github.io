// Runs src/lib/bias-calibrator.js on the inputs in bias-calibrator-reference.json
// (written by bias-calibrator-check.R from EmpiricalCalibration and episensr) and
// compares. Exit code 1 if anything is outside tolerance.
//
//   Rscript scripts/bias-calibrator-check.R   # refresh the reference (needs R)
//   node scripts/bias-calibrator-check.mjs
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import * as BC from "../src/lib/bias-calibrator.js";

const ref = JSON.parse(readFileSync(fileURLToPath(new URL("./bias-calibrator-reference.json", import.meta.url)), "utf8"));
let fails = 0, checks = 0;
const worst = {};
function cmp(group, label, js, r, tol, rel = false) {
  checks++;
  const d = rel ? Math.abs(js / r - 1) : Math.abs(js - r);
  worst[group] = Math.max(worst[group] ?? 0, d);
  const ok = d <= tol || (Number.isNaN(js) && Number.isNaN(r));
  if (!ok) { fails++; console.log(`  FAIL ${group} | ${label}: js ${js} vs R ${r} (diff ${d.toExponential(2)}, tol ${tol})`); }
}
const col = (x) => (Array.isArray(x) ? x : [x]);
const rows = (df) => Array.isArray(df) ? df : col(df.logRr).map((_, i) => Object.fromEntries(Object.keys(df).map((k) => [k, col(df[k])[i]])));

console.log(`Reference: ${ref.R}; EmpiricalCalibration ${ref.EmpiricalCalibration}; episensr ${ref.episensr} (${ref.generated})\n`);

// ---- distribution functions
for (let i = 0; i < ref.dist.pnorm.x.length; i++) cmp("pnorm/qnorm/pbeta/qbeta", `pnorm(${ref.dist.pnorm.x[i]})`, BC.pnorm(ref.dist.pnorm.x[i]), ref.dist.pnorm.v[i], 1e-12, true);
for (let i = 0; i < ref.dist.qnorm.p.length; i++) cmp("pnorm/qnorm/pbeta/qbeta", `qnorm(${ref.dist.qnorm.p[i]})`, BC.qnorm(ref.dist.qnorm.p[i]), ref.dist.qnorm.v[i], 1e-10);
for (const q of ref.dist.qbeta) q.p.forEach((p, i) => cmp("pnorm/qnorm/pbeta/qbeta", `qbeta(${p}, ${q.a}, ${q.b})`, BC.qbeta(p, q.a, q.b), q.v[i], 1e-9));
for (const q of ref.dist.pbeta) q.x.forEach((x, i) => cmp("pnorm/qnorm/pbeta/qbeta", `pbeta(${x}, ${q.a}, ${q.b})`, BC.pbeta(x, q.a, q.b), q.v[i], 1e-9));

// ---- empirical calibration
console.log("Empirical calibration vs EmpiricalCalibration (absolute differences; CI on the log scale)");
console.log("  dataset".padEnd(66) + "mu        sigma     max|calP|  max|CI|");
for (const c of ref.ec) {
  const controls = rows(c.controls).map((r) => ({ logRr: r.logRr, se: r.seLogRr, trueLogRr: r.trueLogRr }));
  const prim = rows(c.primary);
  const fit = BC.empiricalCalibration(controls, null);
  cmp("EC mu, sigma", `${c.name} mu`, fit.null.mean, c.mu, 5e-4);
  cmp("EC mu, sigma", `${c.name} sigma`, fit.null.sd, c.sigma, 5e-4);
  cmp("EC EASE", `${c.name} EASE`, fit.ease, c.ease, 5e-4);
  let dp = 0, dci = 0;
  prim.forEach((p, i) => {
    const calP = BC.calibrateP(fit.null, p.logRr, p.seLogRr);
    const ci = BC.calibrateCI(p.logRr, p.seLogRr, fit.model);
    cmp("EC calibrated p", `${c.name} p[${i}]`, calP, col(c.calP)[i], 5e-4);
    for (const [k, rk] of [["logRr", "ciLogRr"], ["lo", "ciLo"], ["hi", "ciHi"]]) {
      cmp("EC calibrated CI", `${c.name} ${k}[${i}]`, ci[k], col(c[rk])[i], 5e-4);
      dci = Math.max(dci, Math.abs(ci[k] - col(c[rk])[i]));
    }
    dp = Math.max(dp, Math.abs(calP - col(c.calP)[i]));
  });
  if (fit.nPos) c.model.forEach((m, i) => cmp("EC error model", `${c.name} model[${i}]`, fit.model[i], m, 2e-3));
  console.log(`  ${c.name.padEnd(64)}${Math.abs(fit.null.mean - c.mu).toExponential(1).padEnd(10)}${Math.abs(fit.null.sd - c.sigma).toExponential(1).padEnd(10)}${dp.toExponential(1).padEnd(11)}${dci.toExponential(1)}  (n=${controls.length}, ${prim.length} estimates)`);
}

// ---- deterministic QBA
console.log("\nOutcome misclassification, deterministic, vs episensr::misclass (relative differences)");
for (const c of ref.det) {
  const r = BC.qbaDeterministic(c, c);
  cmp("QBA deterministic", `${c.name} A`, r.counts.A, c.A, 1e-10, true);
  cmp("QBA deterministic", `${c.name} B`, r.counts.B, c.B, 1e-10, true);
  cmp("QBA deterministic", `${c.name} RR`, r.corrected.RR, c.RR, 1e-10, true);
  cmp("QBA deterministic", `${c.name} OR`, r.corrected.OR, c.OR, 1e-10, true);
  cmp("QBA deterministic", `${c.name} obs RR CI`, r.observed.RR.ci[0], c.obsRR[1], 1e-9, true);
  cmp("QBA deterministic", `${c.name} obs OR CI`, r.observed.OR.ci[1], c.obsOR[2], 1e-9, true);
  console.log(`  ${c.name.padEnd(56)} RR ${r.corrected.RR.toFixed(6)} (R ${c.RR.toFixed(6)})  OR ${r.corrected.OR.toFixed(6)} (R ${c.OR.toFixed(6)})`);
}

// ---- probabilistic QBA: different random streams, so agreement is up to Monte Carlo error
const toDist = (x) => {
  if (!x) return null;
  const [t, v] = x;
  if (t === "beta") return { type: "beta", a: v[0], b: v[1] };
  if (t === "trapezoidal") return { type: "trap", v };
  return { type: "fixed", value: v };
};
console.log(`\nOutcome misclassification, probabilistic, vs episensr::probsens (median, 2.5th, 97.5th; relative differences; ${ref.prob[0].reps} draws each)`);
for (const c of ref.prob) {
  const dist = { se1: toDist(c.seca), sp1: toDist(c.spca), se0: toDist(c.seexp), sp0: toDist(c.spexp) };
  const r = BC.qbaProbabilistic(c, dist, { iter: c.reps, seed: 11, corrSe: c.corr_se ?? 0.8, corrSp: c.corr_sp ?? 0.8 });
  const line = [];
  for (const k of ["sysRR", "totRR", "sysOR", "totOR"]) {
    const js = [r[k].median, r[k].lo, r[k].hi];
    // Compare on the probability scale: the share of our draws below R's median,
    // 2.5th and 97.5th percentiles should be 0.5, 0.025 and 0.975 up to Monte
    // Carlo error (4 SD of the difference of two independent estimates).
    const draws = r.draws[k];
    [0.5, 0.025, 0.975].forEach((p, i) => {
      const F = draws.filter((v) => v <= c[k][i]).length / draws.length;
      const sd = Math.sqrt(p * (1 - p) * (1 / draws.length + 1 / c.kept));
      cmp("QBA probabilistic (prob. scale)", `${c.name} ${k} F(R q${p})`, F, p, 4 * sd);
      worst["QBA probabilistic (relative)"] = Math.max(worst["QBA probabilistic (relative)"] ?? 0, Math.abs(js[i] / c[k][i] - 1));
    });
    line.push(`${k} ${js.map((v) => v.toFixed(3)).join("/")} (R ${c[k].map((v) => v.toFixed(3)).join("/")})`);
  }
  const keptJs = r.kept / r.iter, keptR = c.kept / c.reps;
  cmp("QBA kept draws", `${c.name} kept share`, keptJs, keptR, 0.005);
  console.log(`  ${c.name}\n    ${line.join("\n    ")}\n    kept ${(100 * keptJs).toFixed(2)}% (R ${(100 * keptR).toFixed(2)}%)`);
}

// ---- pasted tables: the package example as the page loads it, and the same
// controls typed as "name HR (lower-upper)", must give the same null
{
  const { SCCS_EXAMPLE } = await import("../src/lib/bias-calibrator-example.js");
  const p = BC.parseControls(SCCS_EXAMPLE);
  cmp("table parsing", "sccs example: controls read", p.controls.length, 45, 0);
  cmp("table parsing", "sccs example: estimate row", p.primaries.length, 1, 0);
  const z = BC.qnorm(0.975);
  const asHr = p.controls.map((c) => `${c.name} ${Math.exp(c.logRr)} (${Math.exp(c.logRr - z * c.se)}-${Math.exp(c.logRr + z * c.se)})`).join("\n");
  const q = BC.parseControls(asHr);
  const n1 = BC.fitNull(p.controls.map((c) => c.logRr), p.controls.map((c) => c.se));
  const n2 = BC.fitNull(q.controls.map((c) => c.logRr), q.controls.map((c) => c.se));
  cmp("table parsing", "HR (CI) rows give the same mu", n2.mean, n1.mean, 1e-6);
  cmp("table parsing", "HR (CI) rows give the same sigma", n2.sd, n1.sd, 1e-6);
}

// ---- reproducibility: same seed, same answer
const d = ref.prob[0];
const a = BC.qbaProbabilistic(d, { se1: toDist(d.seca), sp1: toDist(d.spca) }, { iter: 10000, seed: 5 });
const b = BC.qbaProbabilistic(d, { se1: toDist(d.seca), sp1: toDist(d.spca) }, { iter: 10000, seed: 5 });
cmp("seeded RNG", "same seed twice", a.totRR.median, b.totRR.median, 0);

console.log("\nLargest difference per group:");
for (const [k, v] of Object.entries(worst)) console.log(`  ${k.padEnd(26)} ${v.toExponential(2)}`);
console.log(`\n${checks - fails} of ${checks} checks within tolerance.`);
process.exit(fails ? 1 : 0);
