// RWE Studio — synthetic NHIRD database generator. SIMULATED DATA ONLY.
//
// Produces a seeded, reproducible population in the HWDC/NHIRD layout (enrolment,
// outpatient claims and orders, inpatient claims and orders, cause of death), with
// a planted active-comparator new-user scenario whose true hazard ratio is known,
// and the same population in OMOP CDM v5.4. Field names, types and lengths come
// from the NHIRD data dictionary and drug codes from its /drugs data, both frozen
// in nhird-spec.js (scripts/build-synth-spec.mjs).
//
// Runs in a Web Worker (nhird-synth-worker.js) and in Node for testing.
// Calibration idea taken from the team's SAS simulation (AP CV death/sim): latent
// factors drive correlated comorbidities, and intercepts are solved so the
// marginal prevalences land on stated targets.
(function (g) {
  "use strict";
  const SPEC = g.NHIRD_SPEC;
  const DAY = 86400000;
  const VERSION = "1.0";

  // ── Random numbers: sfc32, one independent stream per person ─────────────
  // lowbias32: a bijection on 32-bit integers, so distinct inputs never collide
  function mix32(x) { x = (x ^ (x >>> 16)) >>> 0; x = Math.imul(x, 0x7feb352d); x = (x ^ (x >>> 15)) >>> 0; x = Math.imul(x, 0x846ca68b); return (x ^ (x >>> 16)) >>> 0; }
  // IDs: an affine permutation of 0..999,999,999 (7654321 is coprime with 10^9),
  // so every person gets a distinct ID
  const permId = (seed, i) => "SIM" + String((i * 7654321 + (mix32(seed) % 1000000000)) % 1000000000).padStart(9, "0");
  function rngFor(seed, stream) {
    let a = mix32(seed ^ 0x9E3779B9), b = mix32(a ^ mix32(stream + 0x1234567)), c = mix32(b + 0x85EBCA6B), d = mix32(c ^ mix32(stream * 7 + 3));
    const f = () => { a >>>= 0; b >>>= 0; c >>>= 0; d >>>= 0; let t = (a + b) | 0; a = b ^ (b >>> 9); b = (c + (c << 3)) | 0; c = (c << 21) | (c >>> 11); d = (d + 1) | 0; t = (t + d) | 0; c = (c + t) | 0; return ((t >>> 0) + 0.5) / 4294967296; };
    for (let k = 0; k < 15; k++) f();
    return f;
  }
  const rnorm = (r) => Math.sqrt(-2 * Math.log(r())) * Math.cos(2 * Math.PI * r());
  const rexp = (r, rate) => -Math.log(r()) / rate;
  const pick = (r, a) => a[Math.floor(r() * a.length)];
  const wpick = (r, w) => { let s = 0; for (const x of w) s += x; let u = r() * s; for (let i = 0; i < w.length; i++) { u -= w[i]; if (u < 0) return i; } return w.length - 1; };
  const expit = (x) => 1 / (1 + Math.exp(-x));
  const pad = (n, w) => String(n).padStart(w, "0");

  // ── Calendar ─────────────────────────────────────────────────────────────
  const dn = (y, m, d) => Math.round(Date.UTC(y, m - 1, d) / DAY);
  const ICD10_FROM = dn(2016, 1, 1);           // NHI claims switch to ICD-10-CM on 2016-01-01
  const SGLT2_FROM = dn(2016, 5, 1);           // dapagliflozin / empagliflozin listed May 2016
  let DCACHE = null, DBASE = 0;
  function initDates(y0, y1) {
    DBASE = dn(y0 - 12, 1, 1); const n = dn(y1 + 2, 12, 31) - DBASE + 1;
    DCACHE = new Array(n);
    for (let i = 0; i < n; i++) DCACHE[i] = new Date((DBASE + i) * DAY).toISOString().slice(0, 10).replace(/-/g, "");
  }
  const ymd = (d) => DCACHE[d - DBASE];
  const ymOf = (d) => ymd(d).slice(0, 6);
  const yearOf = (d) => +ymd(d).slice(0, 4);
  const monthEnd = (d) => { const s = ymd(d); const y = +s.slice(0, 4), m = +s.slice(4, 6); return dn(y, m + 1, 1) - 1; };
  const nextMonthDay = (ym, day) => { let y = +ym.slice(0, 4), m = +ym.slice(4, 6) + 1; if (m > 12) { m = 1; y++; } return "" + y + pad(m, 2) + pad(day, 2); };

  // ── Code lists. Kept to codes of five characters or fewer so the legacy
  //    ICD9CM_n fields (Char 5) never truncate. No dots, as in the claims. ──
  const DX = {
    t2d: { i9: ["25000", "25002", "25060", "25080"], i10: ["E119", "E1165", "E1140", "E118"] },
    t1d: { i9: ["25001", "25003"], i10: ["E109", "E1065"] },
    htn: { i9: ["4019", "4011"], i10: ["I10"] },
    hld: { i9: ["2724", "2720", "2722"], i10: ["E785", "E780", "E782"] },
    ckd: { i9: ["5853", "5859", "5854"], i10: ["N183", "N189", "N184"] },
    ihd: { i9: ["41401", "4139", "412", "4140"], i10: ["I2510", "I209", "I252", "I251"] },
    hf: { i9: ["4280", "4289", "42830", "42832"], i10: ["I509", "I5020", "I5022", "I5030", "I5032"] },
    af: { i9: ["42731"], i10: ["I480", "I4891", "I482"] },
    stroke: { i9: ["43491", "4349", "43301"], i10: ["I639", "I634", "I635"] },
  };
  const ACUTE = [
    { i9: "4659", i10: "J069", f: "02" }, { i9: "7242", i10: "M545", f: "06" }, { i9: "5368", i10: "K30", f: "AA" },
    { i9: "5990", i10: "N390", f: "08" }, { i9: "7804", i10: "R42", f: "12" }, { i9: "5589", i10: "K529", f: "AA" },
    { i9: "7862", i10: "R05", f: "AC" }, { i9: "6929", i10: "L309", f: "11" }, { i9: "3729", i10: "H109", f: "10" },
  ];
  const ADMIT = [
    { i9: "486", i10: "J189", f: "AC" }, { i9: "5990", i10: "N390", f: "02" }, { i9: "6826", i10: "L0390", f: "03" },
    { i9: "2512", i10: "E162", f: "AG" }, { i9: "5589", i10: "K529", f: "AA" }, { i9: "78650", i10: "R079", f: "AB" },
  ];
  const HF_I10_DEATH = "I509";
  const DEATH_CAUSE = ["E119", "I219", "J189", "C349", "I639", "N189", "C220", "I251", "J449"];

  // OMOP CDM v5.4. Condition concepts are the SNOMED parents of the codes above,
  // each checked against OHDSI concept sets (LEGEND-T2DM, OHDSI PhenotypeLibrary).
  // A real ETL through Athena "Maps to" can return a more specific descendant.
  const OMOP_COND = { t2d: 201826, t1d: 201254, htn: 320128, hld: 432867, ckd: 46271022, ihd: 315286, hf: 316139, af: 313217, stroke: 443454 };
  // RxNorm ingredient concepts, from LEGEND-T2DM's ExposuresOfInterest/baseCohort.
  const OMOP_ING = { A10BK01: 44785829, A10BK02: 43526465, A10BK03: 45774751, A10BK04: 793293, A10BH01: 1580747, A10BH02: 19122137, A10BH03: 40166035, A10BH04: 43013884, A10BH05: 40239216, A10BA02: 1503297, A10BB12: 1597756, A10BB09: 19059796, A10BG03: 1525215, A10AE04: 1502905 };
  const T_CLAIM = 32810, T_DEATHCERT = 32815;

  // ── Drugs: real NHI codes from the dictionary snapshot ──────────────────
  let DRUGS = null;   // atc → [{code, ing, mg, route, first, last, prices}]
  function initDrugs() {
    if (DRUGS) return;
    DRUGS = {};
    for (const d of SPEC.drugs) (DRUGS[d[1]] = DRUGS[d[1]] || []).push({ code: d[0], atc: d[1], ing: d[2], mg: d[3], route: d[4], first: d[5], last: d[6], prices: d[7] });
  }
  // Within-class market shares (ingredient ATC → weight). Ingredients only count
  // once at least one of their codes is listed on the day.
  const CLASS = {
    SGLT2: { A10BK01: 45, A10BK03: 45, A10BK02: 8, A10BK04: 4 },
    DPP4: { A10BH01: 40, A10BH05: 25, A10BH02: 15, A10BH03: 10, A10BH04: 10 },
    MET: { A10BA02: 1 }, SU: { A10BB12: 55, A10BB09: 45 }, TZD: { A10BG03: 1 }, INS: { A10AE04: 1 },
    STATIN: { C10AA05: 55, C10AA07: 45 }, ARB: { C09CA01: 1 }, CCB: { C08CA01: 1 }, ASA: { B01AC06: 1 },
    LOOP: { C03CA01: 1 }, APAP: { N02BE01: 1 },
  };
  // tablets per dose × doses per day, frequency code (NHI DRUG_FRE codebook)
  const DOSING = {
    A10BA02: [[2, 2, "BID"], [1, 2, "BID"], [1, 3, "TID"]], A10BB12: [[1, 1, "QD"], [2, 1, "QD"]], A10BB09: [[1, 2, "BID"], [1, 1, "QD"]],
    A10BG03: [[1, 1, "QD"]], A10BH02: [[1, 2, "BID"]], STD: [[1, 1, "QD"]], N02BE01: [[1, 3, "TID"]],
  };
  const validCodes = (atc, ym, route) => (DRUGS[atc] || []).filter((c) => c.first <= ym && ym <= c.last && (!route || c.route === route));
  function priceAt(c, d8) { for (const p of c.prices) if (p[0] <= d8 && d8 <= p[1]) return p[2]; return c.prices.length ? c.prices[c.prices.length - 1][2] : 0; }

  // ── Comorbidity model, calibrated to target prevalences at database start ──
  // [target prevalence, loading on cardiometabolic factor, on frailty factor,
  //  per 10 years of age, annual incidence multiplier]
  const COMORB = {
    htn: [0.58, 0.8, 0.1, 0.45, 0.030], hld: [0.52, 0.6, 0.0, 0.10, 0.030], ckd: [0.14, 0.5, 0.4, 0.45, 0.012],
    ihd: [0.15, 0.7, 0.2, 0.40, 0.010], hf: [0.05, 0.6, 0.5, 0.50, 0.006], af: [0.04, 0.3, 0.2, 0.60, 0.004],
    stroke: [0.08, 0.5, 0.4, 0.50, 0.006],
  };
  const CONDS = Object.keys(COMORB);
  let INTERCEPT = null;
  function calibrate() {
    if (INTERCEPT) return INTERCEPT;
    const r = rngFor(20260802, 99), N = 20000, sample = [];
    for (let i = 0; i < N; i++) sample.push([rnorm(r), rnorm(r), Math.min(90, Math.max(25, 58 + 11 * rnorm(r)))]);
    INTERCEPT = {};
    for (const c of CONDS) {
      const [p, l1, l2, la] = COMORB[c];
      let lo = -12, hi = 6;
      for (let it = 0; it < 50; it++) {
        const mid = (lo + hi) / 2; let s = 0;
        for (const x of sample) s += expit(mid + l1 * x[0] + l2 * x[1] + la * (x[2] - 60) / 10);
        if (s / N > p) hi = mid; else lo = mid;
      }
      INTERCEPT[c] = (lo + hi) / 2;
    }
    return INTERCEPT;
  }

  // ── The planted scenario ─────────────────────────────────────────────────
  // Outcome: first hospitalisation with heart failure as principal diagnosis.
  // Its hazard depends ONLY on these recorded covariates (so there is no
  // unmeasured confounding) and on the index drug, from the index date onward.
  const OUT_COEF = { age10: 0.45, male: 0.15, prior_hf: 1.20, ckd: 0.60, ihd: 0.40, af: 0.50, prior_hosp: 0.50, op10: 0.15 };
  const OUT_BASE = 0.022;          // per person-year at the reference covariate values
  // Who starts the SGLT2 inhibitor rather than the DPP-4 inhibitor (logit scale).
  // Calendar intercepts track the uptake curve; the rest is scaled by the
  // confounding setting (0 none, 1 moderate, 2 strong).
  const PS_YEAR = { 2016: -1.1, 2017: -0.7, 2018: -0.3, 2019: 0.0, 2020: 0.3, 2021: 0.5, 2022: 0.7, 2023: 0.8, 2024: 0.9, 2025: 1.0 };
  const PS_COEF = { age10: -0.45, male: 0.10, prior_hf: -0.30, ckd: -0.90, ihd: 0.25, af: 0.0, prior_hosp: -0.45, op10: -0.20 };

  const DEFAULTS = { n: 5000, startYear: 2014, endYear: 2021, seed: 20261130, trueHR: 0.70, confounding: 1, layout: "legacy", omop: true };

  function covariates(p, t) {
    // Exactly the definitions written into the README: diagnoses from CD
    // (ICD9CM_1-3) and DD (ICD9CM_1-5, dated by IN_DATE) in [t-365, t-1].
    const a = t - 365, x = { prior_hf: 0, ckd: 0, ihd: 0, af: 0, prior_hosp: 0, op_visit_days: 0 };
    const days = new Set();
    const scan = (codes) => { for (const c of codes) { if (!c) continue; if (/^(428|I50)/.test(c)) x.prior_hf = 1; if (/^(585|N18)/.test(c)) x.ckd = 1; if (/^(41[0-4]|I2[0-5])/.test(c)) x.ihd = 1; if (/^(42731|I48)/.test(c)) x.af = 1; } };
    for (const v of p.visits) if (v.d >= a && v.d < t) { days.add(v.d); scan(v.dx); }
    for (const v of p.acute) if (v.d >= a && v.d < t) { days.add(v.d); scan(v.dx); }
    for (const h of p.adms) if (h.din >= a && h.din < t) { x.prior_hosp = 1; scan(h.dx); }
    x.op_visit_days = days.size;
    x.age = yearOf(t) - p.birthY;
    x.male = p.sex === "1" ? 1 : 0;
    return x;
  }
  const lpOf = (x, coef) => coef.age10 * (x.age - 60) / 10 + coef.male * x.male + coef.prior_hf * x.prior_hf + coef.ckd * x.ckd + coef.ihd * x.ihd + coef.af * x.af + coef.prior_hosp * x.prior_hosp + coef.op10 * (x.op_visit_days - 12) / 10;

  // ── Generator ────────────────────────────────────────────────────────────
  function create(opts0) {
    const o = Object.assign({}, DEFAULTS, opts0 || {});
    o.n = Math.max(100, Math.min(100000, Math.round(+o.n || DEFAULTS.n)));
    o.startYear = Math.round(+o.startYear); o.endYear = Math.round(+o.endYear); o.seed = Math.round(+o.seed) >>> 0;
    o.trueHR = +o.trueHR; o.confounding = +o.confounding;
    const problems = [];
    if (!(o.startYear >= 2008)) problems.push("start year must be 2008 or later (the drug-code snapshot starts there)");
    if (!(o.endYear <= 2025)) problems.push("end year must be 2025 or earlier");
    if (!(o.endYear >= 2017)) problems.push("end year must be 2017 or later: SGLT2 inhibitors reached the NHI in May 2016");
    if (!(o.endYear - o.startYear >= 2)) problems.push("need at least three calendar years (one year of look-back before any index date)");
    if (!(o.trueHR > 0.05 && o.trueHR < 20)) problems.push("true HR must be between 0.05 and 20");
    if (problems.length) throw new Error(problems.join("; "));
    initDates(o.startYear, o.endYear); initDrugs(); const ICPT = calibrate();
    const S = dn(o.startYear, 1, 1), E = dn(o.endYear, 12, 31);
    const k = o.confounding;
    const fields = {};
    for (const key of Object.keys(SPEC.files)) {
      const f = SPEC.files[key], L = o.layout === "post20250624" ? f.post20250624 : f.legacy;
      fields[key] = { names: L.fields.map((x) => x[0]), src: L.fields.map((x) => (L.from ? L.from[x[0]] : x[0])) };
    }
    // Hospitals: a fixed pool per seed.
    const hr = rngFor(o.seed, 0x7fffff01), HOSP = [];
    const LEVEL = [{ hos: ["4", "11", "13"], diag: 412, w: 12 }, { hos: ["1", "2", "9", "11", "12"], diag: 344, w: 30 }, { hos: ["2", "9", "15"], diag: 290, w: 40 }, { hos: ["15"], diag: 228, w: 80 }];
    LEVEL.forEach((lv, li) => { for (let j = 0; j < lv.w; j++) HOSP.push({ n: HOSP.length, id: "SIMH" + pad(HOSP.length + 1, 5), city: pick(hr, SPEC.city), hos: pick(hr, lv.hos), diag: lv.diag, level: li, appl: 1 + Math.floor(hr() * 20) }); });
    const DOCS = []; for (let j = 0; j < 600; j++) DOCS.push({ id: "SIMD" + pad(j + 1, 8), s: hr() < 0.7 ? "1" : "2" });
    const seqCounter = new Map();
    const ids = { visit: 0, cond: 0, drug: 0, op: 0 };
    const stats = { persons: 0, rows: {} };
    const cohort = [];

    function simulate(i) {
      const r = rngFor(o.seed, i + 1);
      const p = { i, visits: [], acute: [], adms: [], slots: [], idx: null };
      p.id = permId(o.seed, i);
      p.sex = r() < 0.53 ? "1" : "2";
      const age0 = Math.min(90, Math.max(25, Math.round(58 + 11 * rnorm(r))));
      p.birthY = o.startYear - age0; p.birthM = 1 + Math.floor(r() * 12);
      const z1 = rnorm(r), z2 = rnorm(r);
      p.dm = r() < 0.90 ? "t2d" : r() < 0.4 ? "t1d" : "rule";
      p.home = pick(r, SPEC.city);
      p.dependent = r() < 0.35;
      p.insured = p.dependent ? permId(o.seed, 500000000 + i) : p.id;
      p.amt = pick(r, [23800, 25200, 27600, 30300, 33300, 36300, 40100, 43900, 50600, 60800]);
      // enrolment
      p.entry = r() < 0.05 ? dn(o.startYear + Math.floor(r() * Math.max(1, o.endYear - o.startYear - 1)), 1 + Math.floor(r() * 12), 1) : S;
      const wd = p.entry + rexp(r, 0.006 / 365.25);
      p.wEnd = wd < E ? monthEnd(Math.floor(wd)) : Infinity;
      // comorbidities: onset day (S - 1 = present at database start)
      p.onset = {};
      for (const c of CONDS) {
        const [, l1, l2, la, inc] = COMORB[c], lpc = l1 * z1 + l2 * z2 + la * (age0 - 60) / 10;
        if (r() < expit(ICPT[c] + lpc)) p.onset[c] = S - 1 - Math.floor(r() * 1500);
        else { const t = S + rexp(r, inc * Math.exp(0.7 * lpc) / 365.25); if (t < E) p.onset[c] = Math.floor(t); }
      }
      const has = (c, d) => p.onset[c] !== undefined && p.onset[c] <= d;
      // background death (ageing ignored), memoryless
      const dRate = 0.011 * Math.exp(0.085 * (age0 - 60) + 0.45 * z2 + 0.6 * (has("hf", S) ? 1 : 0) + 0.4 * (has("ckd", S) ? 1 : 0)) / 365.25;
      p.death = Math.floor(S + rexp(r, dRate));
      if (p.death < p.entry) p.death = p.entry + Math.floor(rexp(r, dRate));
      p.endObs = Math.min(p.death, p.wEnd, E);     // last day with records
      // diabetes course
      p.dmDx = p.dm === "rule" ? null : r() < 0.8 ? S - 1 - Math.floor(r() * 3650) : Math.floor(S + r() * Math.max(30, (E - S) * 0.7));
      p.ruleDay = p.dm === "rule" ? p.entry + Math.floor(r() * Math.max(1, p.endObs - p.entry)) : null;
      // personal code choices (a clinic tends to reuse the same codes)
      p.code = {}; for (const c of Object.keys(DX)) p.code[c] = [pick(r, DX[c].i9), pick(r, DX[c].i10)];
      p.home_h = HOSP[wpick(r, HOSP.map((h) => [3, 4, 3, 5][h.level]))];
      p.doc = DOCS[Math.floor(r() * DOCS.length)];
      p.func = pick(r, ["02", "AG", "01", "02", "AG"]);
      p.slipP = 0.35 + 0.4 * r();
      p.prefCode = {};

      const dmStart = p.dmDx === null ? Infinity : Math.max(p.dmDx, p.entry);
      const addSlot = (cls, start, stop, extra) => { const atc = classIng(r, cls, start); if (atc) p.slots.push(Object.assign({ cls, atc, start, stop: stop === undefined ? Infinity : stop, dose: pick(r, DOSING[atc] || DOSING.STD) }, extra || {})); };
      // background regimens
      if (p.dm === "t2d") {
        if (r() < 0.9) addSlot("MET", dmStart); else addSlot("SU", dmStart);
        if (r() < 0.06) addSlot("INS", dmStart);
        if (p.dmDx < S && r() < 0.18) { addSlot("DPP4", S - 200); p.prevalentDpp = true; }
      } else if (p.dm === "t1d") addSlot("INS", dmStart);
      if (p.onset.htn !== undefined) { const t = Math.max(p.onset.htn, p.entry); if (r() < 0.65) addSlot("ARB", t); if (r() < 0.5) addSlot("CCB", t); }
      if (p.onset.hld !== undefined && r() < 0.7) addSlot("STATIN", Math.max(p.onset.hld, p.entry));
      if ((p.onset.ihd !== undefined || p.onset.stroke !== undefined) && r() < 0.8) addSlot("ASA", Math.max(Math.min(p.onset.ihd ?? Infinity, p.onset.stroke ?? Infinity), p.entry));
      if (p.onset.hf !== undefined && r() < 0.6) addSlot("LOOP", Math.max(p.onset.hf, p.entry));
      // when a second-line agent is added
      // Intensification: slow before SGLT2 inhibitors were listed, faster after
      // (piecewise-exponential), as second-line prescribing picked up in 2016.
      if (p.dm === "t2d" && !p.prevalentDpp) {
        const t0 = Math.max(dmStart, S), pre = 1 / (6 * 365.25), post = 1 / (2.5 * 365.25);
        let tt = t0 + rexp(r, pre);
        if (tt > SGLT2_FROM) tt = Math.max(t0, SGLT2_FROM) + rexp(r, post);
        p.tInt = Math.floor(tt);
      } else p.tInt = Infinity;
      if (p.dm === "t2d" && p.prevalentDpp && r() < 0.5) p.tAddS = Math.floor(Math.max(SGLT2_FROM, S) + rexp(r, 1 / (3 * 365.25)));

      // Background admissions and acute visits: Poisson, independent of treatment.
      const aRate = 0.05 * Math.exp(0.6 * z2 + 0.3 * (has("hf", S) ? 1 : 0) + 0.3 * (has("ckd", S) ? 1 : 0)) / 365.25;
      for (let t = p.entry + rexp(r, aRate); t < p.endObs; t += rexp(r, aRate)) {
        const a = pick(r, ADMIT); p.adms.push(mkAdm(r, p, Math.floor(t), a, false));
      }
      if (p.onset.hf !== undefined) {
        const hRate = 0.12 / 365.25;
        for (let t = Math.max(p.entry, p.onset.hf) + rexp(r, hRate); t < p.endObs; t += rexp(r, hRate)) p.adms.push(mkAdm(r, p, Math.floor(t), null, true));
      }
      p.adms.sort((a, b) => a.din - b.din);
      const inAdm = (d) => { for (const h of p.adms) if (d >= h.din && d <= h.din + h.los) return h.din + h.los + 1; return 0; };
      const acRate = 3.0 * Math.exp(0.35 * z2 + 0.1 * z1) / 365.25, erRate = 0.12 * Math.exp(0.5 * z2) / 365.25;
      for (let t = p.entry + rexp(r, acRate); t < p.endObs; t += rexp(r, acRate)) { const d = Math.floor(t); if (!inAdm(d)) p.acute.push(mkAcute(r, p, d, false)); }
      for (let t = p.entry + rexp(r, erRate); t < p.endObs; t += rexp(r, erRate)) { const d = Math.floor(t); if (!inAdm(d)) p.acute.push(mkAcute(r, p, d, true)); }
      if (p.ruleDay !== null && !inAdm(p.ruleDay)) { const v = mkAcute(r, p, p.ruleDay, false); v.dx = [p.ruleDay >= ICD10_FROM ? "E119" : "25000", v.dx[0]]; p.acute.push(v); }
      p.acute.sort((a, b) => a.d - b.d);

      // Chronic care: prescribing visits, refill slips, gaps and the index event.
      const chronicFrom = Math.max(p.entry, Math.min(dmStart, ...CONDS.map((c) => p.onset[c] ?? Infinity)));
      let t = Number.isFinite(chronicFrom) ? chronicFrom + Math.floor(r() * 25) : Infinity;
      while (t <= p.endObs) {
        const after = inAdm(t); if (after) { t = after; continue; }
        // second-line decision: at the first prescribing visit on or after tInt
        if (t >= p.tInt && !p.idx) startSecondLine(r, p, t);
        if (p.tAddS && t >= p.tAddS && !p.addedS) { p.addedS = true; addSlot("SGLT2", t); }
        if (p.idx && t > p.idx.day) postIndexChanges(r, p, t, addSlot);
        const active = p.slots.filter((s) => s.start <= t && t < s.stop);
        const slip = active.length > 0 && r() < p.slipP;
        const dd = r() < 0.5 ? 28 : 30;
        const dx = chronicDx(p, t);
        const lab = p.dm === "t2d" && r() < 0.5;
        p.visits.push({ d: t, ct: "04", func: p.func, hosp: p.home_h, doc: p.doc, dx, active, days: active.length ? dd : 0, chr: slip ? dd * 3 : 0, lab, slip });
        if (slip) {
          for (let j = 1; j <= 2; j++) {
            const rd = t + j * dd - Math.floor(r() * 8);
            if (rd > p.endObs || inAdm(rd)) break;
            p.visits.push({ d: rd, ct: "08", func: p.func, hosp: p.home_h, doc: p.doc, dx: dx.slice(0, 1), active, days: dd, chr: dd * 3, lab: false, slip: true, refill: true });
          }
        }
        const gap = r() < 0.05 ? 20 + Math.floor(r() * 130) : Math.floor(r() * 6);
        t += (slip ? 3 * dd : dd) + gap;
      }
      // Truncate everything to the (possibly shortened) observation window.
      if (!p.idx) nonIndexOutcome(r, p);
      const cut = p.endObs;
      p.visits = p.visits.filter((v) => v.d <= cut);
      p.acute = p.acute.filter((v) => v.d <= cut);
      p.adms = p.adms.filter((h) => h.din <= cut);
      for (const h of p.adms) if (h.din + h.los >= p.death) { h.los = Math.max(0, p.death - h.din); h.died = true; }
      return p;
    }

    function classIng(r, cls, day) {
      const ym = +ymOf(Math.max(day, DBASE));
      const w = CLASS[cls]; const ings = Object.keys(w).filter((a) => validCodes(a, ym).length || (day < S && validCodes(a, +ymOf(S)).length));
      if (!ings.length) return null;
      return ings[wpick(r, ings.map((a) => w[a]))];
    }
    function chronicDx(p, t) {
      const sys = t >= ICD10_FROM ? 1 : 0, out = [];
      if (p.dm === "t2d" && p.dmDx <= t) out.push(p.code.t2d[sys]); else if (p.dm === "t1d" && p.dmDx <= t) out.push(p.code.t1d[sys]);
      const present = CONDS.filter((c) => p.onset[c] !== undefined && p.onset[c] <= t);
      // rotate so every condition is coded at least every few visits
      for (let j = 0; j < present.length && out.length < 3; j++) { const c = present[(p.visits.length + j) % present.length]; out.push(p.code[c][sys]); }
      return out;
    }
    function mkAcute(r, p, d, er) {
      const a = pick(r, ACUTE), sys = d >= ICD10_FROM ? 1 : 0;
      const dx = [sys ? a.i10 : a.i9];
      if (p.dm === "t2d" && p.dmDx <= d && r() < 0.3) dx.push(p.code.t2d[sys]);
      const h = r() < 0.6 ? p.home_h : HOSP[Math.floor(r() * HOSP.length)];
      return { d, ct: er ? "02" : "01", func: er ? "22" : a.f, hosp: h, doc: DOCS[Math.floor(r() * DOCS.length)], dx, active: [], days: r() < 0.7 ? 3 : 0, chr: 0, lab: false, acute: true, apap: true };
    }
    function mkAdm(r, p, din, a, hfPrincipal) {
      const sys = din >= ICD10_FROM ? 1 : 0, dx = [];
      if (hfPrincipal) dx.push(p.code.hf[sys]); else dx.push(sys ? a.i10 : a.i9);
      if (p.dm === "t2d" && p.dmDx <= din) dx.push(p.code.t2d[sys]);
      for (const c of CONDS) if (dx.length < 5 && p.onset[c] !== undefined && p.onset[c] <= din && r() < 0.5 && !(hfPrincipal && c === "hf")) dx.push(p.code[c][sys]);
      const h = r() < 0.7 ? p.home_h : HOSP[Math.floor(r() * 52)];
      return { din, los: 2 + Math.floor(rexp(r, 1 / 5)), dx, hosp: h, doc: DOCS[Math.floor(r() * DOCS.length)], func: hfPrincipal ? "AB" : (a ? a.f : "02"), hf: hfPrincipal, bgHF: hfPrincipal, er: r() < 0.5 };
    }
    function startSecondLine(r, p, t) {
      const x = covariates(p, t);
      let cls;
      if (t < SGLT2_FROM) cls = r() < 0.7 ? "DPP4" : "SU";
      else if (r() < 0.12) cls = "SU";
      else cls = r() < expit((PS_YEAR[yearOf(t)] ?? 1.0) + k * lpOf(x, PS_COEF)) ? "SGLT2" : "DPP4";
      const atc = classIng(r, cls, t);
      if (!atc) return;
      p.slots.push({ cls, atc, start: t, stop: Infinity, dose: pick(r, DOSING[atc] || DOSING.STD), index: true });
      const A = cls === "SGLT2" ? 1 : 0;
      p.idx = { day: t, cls, atc, x, A };
      // Background heart-failure admissions stop at the index date: from here on,
      // the only principal-HF admissions are the planted outcome.
      p.adms = p.adms.filter((h) => !(h.bgHF && h.din >= t));
      plantOutcome(r, p, t, x, A);
    }
    function plantOutcome(r, p, t, x, A) {
      const lam = OUT_BASE * Math.exp(lpOf(x, OUT_COEF) + (A ? Math.log(o.trueHR) : 0)) / 365.25;
      const ev = t + Math.max(1, Math.ceil(rexp(r, lam)));
      p.idx.lam = lam;
      if (ev <= p.endObs) {
        p.idx.event = ev;
        p.adms.push(mkAdm(r, p, ev, null, true)); p.adms[p.adms.length - 1].bgHF = false; p.adms[p.adms.length - 1].outcome = true;
        // Heart failure raises later mortality; it can only shorten life.
        const nd = ev + Math.floor(rexp(r, 0.10 / 365.25));
        if (r() < 0.05) p.death = ev + 2 + Math.floor(r() * 8); else p.death = Math.min(p.death, nd);
        p.endObs = Math.min(p.death, p.wEnd, E);
        p.onset.hf = p.onset.hf !== undefined ? Math.min(p.onset.hf, ev) : ev;
        const ev2 = ev + 30 + Math.ceil(rexp(r, lam * 1.5));
        if (ev2 <= p.endObs) { const h = mkAdm(r, p, ev2, null, true); h.bgHF = false; p.adms.push(h); }
        if (!p.slots.some((s) => s.cls === "LOOP" && s.stop > ev)) p.slots.push({ cls: "LOOP", atc: "C03CA01", start: ev + 1, stop: Infinity, dose: DOSING.STD[0] });
        p.adms.sort((a, b) => a.din - b.din);
      }
    }
    function nonIndexOutcome(r, p) {
      // People outside the cohort still have heart-failure admissions; they follow
      // the same hazard from one year after entry, with no drug term.
      const t = Math.max(p.entry, S) + 365;
      if (t >= p.endObs) return;
      p.adms = p.adms.filter((h) => !(h.bgHF && h.din >= t));
      const x = covariates(p, t);
      const lam = OUT_BASE * Math.exp(lpOf(x, OUT_COEF)) / 365.25;
      const ev = t + Math.max(1, Math.ceil(rexp(r, lam)));
      if (ev <= p.endObs) {
        p.adms.push(mkAdm(r, p, ev, null, true));
        const nd = ev + Math.floor(rexp(r, 0.10 / 365.25));
        p.death = Math.min(p.death, nd); p.endObs = Math.min(p.death, p.wEnd, E);
        p.adms.sort((a, b) => a.din - b.din);
      }
    }
    function postIndexChanges(r, p, t, addSlot) {
      // Discontinuation, switching and add-on: random, so censoring at them is
      // non-informative by construction.
      if (p.idx.cls !== "SGLT2" && p.idx.cls !== "DPP4") return;
      const idx = p.slots.find((s) => s.index && s.stop === Infinity);
      if (idx && r() < 0.07) {
        idx.stop = t;
        if (r() < 0.35) { const other = idx.cls === "SGLT2" ? "DPP4" : "SGLT2"; addSlot(other, t, undefined, { switched: true }); }
        else if (r() < 0.25) p.slots.push({ cls: idx.cls, atc: idx.atc, start: t + 60 + Math.floor(r() * 120), stop: Infinity, dose: idx.dose, restart: true });
      } else if (idx && r() < 0.015) {
        const other = idx.cls === "SGLT2" ? "DPP4" : "SGLT2";
        if (!p.slots.some((s) => s.cls === other && s.stop > t)) addSlot(other, t, undefined, { added: true });
      }
    }

    // ── Rows ───────────────────────────────────────────────────────────────
    function claimKey(h, d) {
      const fee = ymOf(d), key = h.n * 1000000 + +fee;
      const n = (seqCounter.get(key) || 0) + 1; seqCounter.set(key, n);
      return { FEE_YM: fee, APPL_TYPE: "1", APPL_DATE: nextMonthDay(fee, h.appl), SEQ_NO: pad(n, 8) };
    }
    function drugOrder(p, s, d, days, slip) {
      const ym = +ymOf(d);
      let codes = validCodes(s.atc, ym, s.cls === "LOOP" ? "PO" : null);
      if (!codes.length) codes = (DRUGS[s.atc] || []).filter((c) => c.route !== "IV");
      if (!codes.length) return null;
      const key = s.atc;
      let c = p.prefCode[key] && codes.find((x) => x.code === p.prefCode[key]);
      if (!c) { c = codes[mix32(p.i * 31 + ym) % codes.length]; p.prefCode[key] = c.code; }
      const [use, per, fre] = s.atc === "A10AE04" ? [20, 1, "QD"] : s.dose;
      const qty = s.atc === "A10AE04" ? Math.max(1, Math.ceil(days / 30)) : use * per * days;
      const price = priceAt(c, +ymd(d));
      return { code: c.code, atc: s.atc, use, fre, qty, price, dot: Math.round(qty * price), path: c.route, days, chr: slip ? "1" : "4" };
    }
    function emitPerson(p, sink) {
      const om = o.omop, pid = p.i + 1;
      const sexS = p.sex, ageAt = (d) => String(yearOf(d) - p.birthY);
      const all = p.visits.concat(p.acute).sort((a, b) => a.d - b.d || (a.ct < b.ct ? -1 : 1));
      const sink2 = (k, row) => { sink(k, row); stats.rows[k] = (stats.rows[k] || 0) + 1; };
      for (const v of all) {
        const h = v.hosp, ck = claimKey(h, v.d), ct = v.ct;
        const orders = [];
        if (v.days) {
          if (v.apap) { const o2 = drugOrder(p, { atc: "N02BE01", cls: "APAP", dose: DOSING.N02BE01[0] }, v.d, v.days, false); if (o2) orders.push(o2); }
          else for (const s of v.active) { const o2 = drugOrder(p, s, v.d, v.days, v.slip); if (o2) orders.push(o2); }
        }
        const drugDot = orders.reduce((a, x) => a + x.dot, 0);
        const treat = v.lab ? 200 : 0, diag = ct === "08" ? 0 : (ct === "02" ? 550 : h.diag), dsvc = orders.length ? (ct === "08" ? 48 : 54) : 0;
        const tdot = drugDot + treat + diag + dsvc, part = ct === "08" ? 0 : ct === "02" ? 450 : (h.level === 3 ? 50 : 240);
        const row = {
          FEE_YM: ck.FEE_YM, APPL_TYPE: "1", APPL_DATE: ck.APPL_DATE, SEQ_NO: ck.SEQ_NO, CASE_TYPE: ct, FUNC_TYPE: v.func, FUNC_DATE: ymd(v.d), AGE: ageAt(v.d), CARD_SEQ_NO: ct === "08" ? "" : pad(1 + ((v.d * 7 + p.i) % 300), 4),
          ICD9CM_1: v.dx[0] || "", ICD9CM_2: v.dx[1] || "", ICD9CM_3: v.dx[2] || "",
          DRUG_DAY: String(v.days), MED_TYPE: orders.length ? "0" : "2", DRUG_DOT: String(drugDot), TREAT_DOT: String(treat), DIAG_DOT: String(diag), DSVC_DOT: String(dsvc),
          T_DOT: String(tdot), PART_DOT: String(Math.min(part, tdot)), T_APPL_DOT: String(Math.max(0, tdot - part)),
          ID: p.id, ID_ROC: "0", ID_S: sexS, PRSN_ID: v.doc.id, PRSN_ROC: "0", PRSN_S: v.doc.s,
          PHAR_ID: orders.length ? "SIMP" + pad(1 + (mix32(h.id.length + p.i) % 900), 8) : "", PHAR_ROC: orders.length ? "0" : "", PHAR_S: orders.length ? "2" : "",
          HOSP_ID: h.id, CITY: h.city, HOS: h.hos, CHR_DAYS: String(v.chr), PAT_TRAN_OUT: "N",
          TRAN_IN_HOSP_ID: ct === "08" ? h.id : "", TRAN_IN_CITY: ct === "08" ? h.city : "", TRAN_IN_HOS: ct === "08" ? h.hos : "", TRAN_IN_NHOSP_ID: "N",
        };
        sink2("OPDTE", row);
        let seqo = 0;
        const oo = (type, code, use, fre, price, qty, dot, chr, path, days) => ({ FEE_YM: ck.FEE_YM, APPL_TYPE: "1", APPL_DATE: ck.APPL_DATE, CASE_TYPE: ct, SEQ_NO: ck.SEQ_NO, ORDER_TYPE: type, DRUG_NO: code, DRUG_USE: use, DRUG_FRE: fre, UNIT_P: price, TOTAL_Q: qty, TOTAL_DOT: dot, HOSP_ID: h.id, CITY: h.city, HOS: h.hos, ORDER_SEQ_NO: ++seqo, REL_MODE: "0", CHR_MARK: chr, DRUG_PATH: path, CURE_PATH: "", PAY_RATE: "1", DRUG_DAY: days });
        for (const x of orders) sink2("OPDTO", oo("1", x.code, x.use, x.fre, x.price, x.qty, x.dot, x.chr, x.path, x.days));
        if (v.lab) sink2("OPDTO", oo("2", "09006C", "", "", 200, 1, 200, "4", "", 0));
        if (om) {
          const vid = ++ids.visit;
          sink2("visit_occurrence", { visit_occurrence_id: vid, person_id: pid, visit_concept_id: ct === "02" ? 9203 : 9202, visit_start_date: iso(v.d), visit_end_date: iso(v.d), visit_type_concept_id: T_CLAIM, care_site_id: "", visit_source_value: "CD:CASE_TYPE=" + ct });
          v.dx.forEach((c) => c && sink2("condition_occurrence", condRow(pid, vid, v.d, c)));
          for (const x of orders) sink2("drug_exposure", drugRow(pid, vid, v.d, x));
        }
      }
      for (const a of p.adms) {
        const h = a.hosp, dout = a.din + a.los, ck = claimKey(h, dout);
        const active = p.slots.filter((s) => s.start <= a.din && a.din < s.stop);
        const orders = [];
        if (a.hf) { const iv = validCodes("C03CA01", +ymOf(a.din), "IV")[0] || (DRUGS.C03CA01 || []).find((c) => c.route === "IV"); if (iv) { const pr = priceAt(iv, +ymd(a.din)), q = Math.max(1, a.los) * 2; orders.push({ code: iv.code, atc: "C03CA01", use: 1, fre: "BID", qty: q, price: pr, dot: Math.round(q * pr), path: "IV", days: Math.max(1, a.los) }); } }
        else { const x = drugOrder(p, { atc: "N02BE01", cls: "APAP", dose: DOSING.N02BE01[0] }, a.din, Math.max(1, a.los), false); if (x) { x.chr = ""; orders.push(x); } }
        for (const s of active) { if (s.cls === "LOOP" && a.hf) continue; const x = drugOrder(p, s, a.din, Math.max(1, a.los), false); if (x) orders.push(x); }
        const drugDot = orders.reduce((s, x) => s + x.dot, 0), room = 1200 * Math.max(1, a.los), diagD = 400 * Math.max(1, a.los), exam = 1500 + 300 * a.los;
        const med = drugDot + room + diagD + exam + 300, part = Math.round(med * 0.1);
        const ip = {
          FEE_YM: ck.FEE_YM, APPL_TYPE: "1", APPL_DATE: ck.APPL_DATE, SEQ_NO: ck.SEQ_NO, CASE_TYPE: "1", TRAC_EVEN: yearOf(dout) < 2019 ? "N" : "", CARD_SEQ_NO: pad(1 + ((a.din + p.i) % 300), 4), FUNC_TYPE: a.func, IN_DATE: ymd(a.din),
          IN_AGE: ageAt(a.din), OUT_AGE: ageAt(dout), E_BED_DAY: String(a.los), S_BED_DAY: "0", TRAN_CODE: a.died ? "4" : "1",
          ICD9CM_1: a.dx[0] || "", ICD9CM_2: a.dx[1] || "", ICD9CM_3: a.dx[2] || "", ICD9CM_4: a.dx[3] || "", ICD9CM_5: a.dx[4] || "",
          DIAG_DOT: String(diagD), ROOM_DOT: String(room), MEAL_DOT: "0", AMIN_DOT: String(exam), RADO_DOT: "300", THRP_DOT: "0", SGRY_DOT: "0", PHSC_DOT: "0", BLOD_DOT: "0", HD_DOT: "0", ANE_DOT: "0", METR_DOT: "0",
          DRUG_DOT: String(drugDot), DSVC_DOT: "0", NRTP_DOT: "0", INJT_DOT: "0", BABY_DOT: "0", MED_DOT: String(med), PART_DOT: String(part), APPL_DOT: String(med - part),
          EB_APPL30_DOT: String(med - part), EB_PART30_DOT: String(part), PART_NO: "", ID: p.id, ID_S: sexS, ID_ROC: "0", PRSN_ID: a.doc.id, PRSN_S: a.doc.s, PRSN_ROC: "0",
          HOSP_ID: h.id, CITY: h.city, HOS: h.hos, PAT_SOURCE: a.er ? "2" : "1", ORDER_NUM: String(orders.length),
        };
        sink2("IPDTE", ip);
        let seqo = 0;
        for (const x of orders) sink2("IPDTO", { FEE_YM: ck.FEE_YM, APPL_TYPE: "1", APPL_DATE: ck.APPL_DATE, CASE_TYPE: "1", SEQ_NO: ck.SEQ_NO, HOSP_ID: h.id, CITY: h.city, HOS: h.hos, ORDER_SEQ_NO: String(++seqo), ORDER_TYPE: "1", ORDER_CODE: x.code, RATE_TYPE: "1", ORDER_Q: String(x.qty), ORDER_P: String(x.price), ORDER_DOT: String(x.dot), DRUG_USE: String(x.use), DRUG_FRE: x.fre, DRUG_PATH: x.path });
        if (om) {
          const vid = ++ids.visit;
          sink2("visit_occurrence", { visit_occurrence_id: vid, person_id: pid, visit_concept_id: 9201, visit_start_date: iso(a.din), visit_end_date: iso(dout), visit_type_concept_id: T_CLAIM, care_site_id: "", visit_source_value: "DD:TRAN_CODE=" + (a.died ? "4" : "1") });
          a.dx.forEach((c) => c && sink2("condition_occurrence", condRow(pid, vid, a.din, c)));
          for (const x of orders) sink2("drug_exposure", drugRow(pid, vid, a.din, Object.assign({}, x, { days: Math.max(1, a.los) })));
        }
      }
      // enrolment, one row per covered month
      const last = Math.min(p.endObs, E);
      for (let d = p.entry; d <= last; d = monthEnd(d) + 1) {
        const ym = ymOf(d), final = monthEnd(d) >= last && last < E;
        const status = final ? (p.death <= last ? "5" : "4") : "1";
        const ins = Math.round(p.amt * 0.0517 * 0.3), unit = Math.round(p.amt * 0.0517 * 0.6), sbi = Math.round(p.amt * 0.0517 * 0.1);
        sink2("ENROL", {
          ID1_DIVISION: String(1 + (parseInt(p.home.slice(0, 2), 10) % 6)), ID1_UNIT: "13", ID1_CITY: p.home, ID: p.id, ID_ROC: "0", ID_S: sexS,
          ID1: p.insured, ID1_ROC: "0", ID1_S: p.dependent ? (sexS === "1" ? "2" : "1") : sexS, ID_BIRTH_Y: String(p.birthY), ID1_TYPE: "2",
          ID_RELATION: p.dependent ? "1" : "", ID1_AMT: String(p.amt), ID1_IDENT: "", PREM_YM: ym, ID_STATUS: status, ID1_MARK: p.dependent ? "N" : "Y",
          FAM_CONT_Y: p.dependent ? "1" : "0", FAM_CONT_N: "0", HOME_CITY: p.home, REMOTE_MARK: "0", UNIT_ID: "SIMU" + pad(p.i % 9973, 4),
          UNIT_PREM: String(unit), INS_PREM: String(ins), DE_PREM: "0", SBI_PREM: String(sbi), TOT_INS_PREM: String(ins * (p.dependent ? 2 : 1)),
          TOT_UNIT_PREM: String(unit), TOT_SBI_PREM: String(sbi), BAN: "SIMB" + pad(p.i % 9973, 4),
        });
      }
      const died = p.death <= Math.min(p.wEnd, E);
      if (died) {
        const hfDeath = p.idx && p.idx.event && p.death - p.idx.event < 120;
        const cause = hfDeath && (p.i % 10) < 6 ? HF_I10_DEATH : DEATH_CAUSE[mix32(p.i + 9) % DEATH_CAUSE.length];
        sink2("DEATH", { ID: p.id, ID_ROC: "0", SEX: sexS, COUNTY: p.home, BIRTH_YM: p.birthY + pad(p.birthM, 2), D_DATE: ymd(p.death), D_LOCA: "", D_LOCA_CODE: p.home, D_PLACE: "", D_TYPE: "", MARRIAGE: "", D_CODE: "", TRAUMA: "", ICD10: cause, DIAGNOSE: "", NB_DAGE: "88", S_NUM: "", AGE: pad(yearOf(p.death) - p.birthY, 3), BIRTH_Y: String(p.birthY) });
        if (om) sink2("death", { person_id: pid, death_date: iso(p.death), death_datetime: "", death_type_concept_id: T_DEATHCERT, cause_concept_id: 0, cause_source_value: cause, cause_source_concept_id: 0 });
      }
      if (om) {
        sink2("person", { person_id: pid, gender_concept_id: sexS === "1" ? 8507 : 8532, year_of_birth: p.birthY, month_of_birth: p.birthM, day_of_birth: "", birth_datetime: "", race_concept_id: 0, ethnicity_concept_id: 0, location_id: "", provider_id: "", care_site_id: "", person_source_value: p.id, gender_source_value: sexS, gender_source_concept_id: 0, race_source_value: "", race_source_concept_id: 0, ethnicity_source_value: "", ethnicity_source_concept_id: 0 });
        sink2("observation_period", { observation_period_id: pid, person_id: pid, observation_period_start_date: iso(p.entry), observation_period_end_date: iso(last), period_type_concept_id: T_CLAIM });
      }
    }
    const iso = (d) => { const s = ymd(d); return s.slice(0, 4) + "-" + s.slice(4, 6) + "-" + s.slice(6, 8); };
    function condConcept(c) {
      if (/^(250.[02]|E11)/.test(c)) return OMOP_COND.t2d; if (/^(250.[13]|E10)/.test(c)) return OMOP_COND.t1d;
      if (/^(401|I10)/.test(c)) return OMOP_COND.htn; if (/^(272|E78)/.test(c)) return OMOP_COND.hld; if (/^(585|N18)/.test(c)) return OMOP_COND.ckd;
      if (/^(41[0-4]|I2[0-5])/.test(c)) return OMOP_COND.ihd; if (/^(428|I50)/.test(c)) return OMOP_COND.hf; if (/^(42731|I48)/.test(c)) return OMOP_COND.af;
      if (/^(43[34]|I63)/.test(c)) return OMOP_COND.stroke; return 0;
    }
    const condRow = (pid, vid, d, c) => ({ condition_occurrence_id: ++ids.cond, person_id: pid, condition_concept_id: condConcept(c), condition_start_date: iso(d), condition_end_date: "", condition_type_concept_id: T_CLAIM, visit_occurrence_id: vid, condition_source_value: c, condition_source_concept_id: 0 });
    const drugRow = (pid, vid, d, x) => ({ drug_exposure_id: ++ids.drug, person_id: pid, drug_concept_id: OMOP_ING[x.atc] || 0, drug_exposure_start_date: iso(d), drug_exposure_end_date: iso(d + Math.max(1, x.days) - 1), drug_type_concept_id: T_CLAIM, quantity: x.qty, days_supply: x.days, route_source_value: x.path, visit_occurrence_id: vid, drug_source_value: x.code, drug_source_concept_id: 0 });

    function cohortRow(p) {
      // The answer key: what a correct ACNU derivation from the claims should give.
      const ix = p.idx;
      if (!ix || (ix.cls !== "SGLT2" && ix.cls !== "DPP4") || ix.day < SGLT2_FROM) return null;
      if (p.entry > ix.day - 365 || ix.day > p.endObs) return null;
      const t2d = (v) => v.dx.some((c) => /^(250[0-9][02]|E11)/.test(c));
      if (!p.visits.some((v) => v.d < ix.day && t2d(v)) && !p.acute.some((v) => v.d < ix.day && t2d(v)) && !p.adms.some((h) => h.din < ix.day && t2d(h))) return null;
      const end = Math.min(ix.event || Infinity, p.death, p.wEnd, E);
      const ev = ix.event && ix.event <= end ? 1 : 0;
      return {
        patient_id: p.id, index_date: iso(ix.day), drug: ix.cls === "SGLT2" ? "SGLT2i" : "DPP-4i", index_atc: ix.atc, sglt2i: ix.A,
        age: ix.x.age, male: ix.x.male, prior_hf: ix.x.prior_hf, ckd: ix.x.ckd, ihd: ix.x.ihd, af: ix.x.af, prior_hosp: ix.x.prior_hosp, op_visit_days: ix.x.op_visit_days,
        followup_days: end - ix.day, hhf: ev, event_date: ev ? iso(ix.event) : "", end_reason: ev ? "hhf" : end === p.death ? "death" : end === p.wEnd ? "disenrolled" : "study_end",
      };
    }

    return {
      opts: o, fields,
      person(i, sink) {
        const p = simulate(i);
        if (sink) emitPerson(p, sink);
        const c = cohortRow(p); if (c) cohort.push(c);
        stats.persons++;
      },
      cohort, stats,
      truth: () => ({ trueHR: o.trueHR, outcome: OUT_COEF, outcomeBase: OUT_BASE, ps: PS_COEF, psYear: PS_YEAR, confounding: k, comorbidity: COMORB, intercept: INTERCEPT }),
    };
  }

  // ── CSV / zip ────────────────────────────────────────────────────────────
  const CRC = (() => { const t = new Int32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1; t[n] = c; } return t; })();
  function crc32(crc, b) { let c = crc ^ -1; for (let i = 0; i < b.length; i++) c = CRC[(c ^ b[i]) & 0xff] ^ (c >>> 8); return c ^ -1; }
  const ENC = new TextEncoder();
  // One zip member, deflated as it is written (CompressionStream), so memory
  // holds compressed bytes only.
  class Member {
    constructor(name) { this.name = name; this.crc = 0; this.size = 0; this.csize = 0; this.chunks = []; this.buf = []; this.blen = 0; this.cs = new CompressionStream("deflate-raw"); this.w = this.cs.writable.getWriter(); this.last = Promise.resolve();
      const rd = this.cs.readable.getReader(); this.done = (async () => { for (;;) { const { value, done } = await rd.read(); if (done) break; this.chunks.push(value); this.csize += value.length; } })(); }
    add(s) { this.buf.push(s); this.blen += s.length; if (this.blen > 262144) this.flush(); }
    flush() { if (!this.blen) return; const b = ENC.encode(this.buf.join("")); this.buf = []; this.blen = 0; this.crc = crc32(this.crc, b); this.size += b.length; this.last = this.w.write(b); }
    async close() { this.flush(); await this.w.close(); await this.done; }
  }
  function zipBlobParts(members) {
    const parts = [], central = []; let off = 0;
    const t = new Date(), dtime = (t.getHours() << 11) | (t.getMinutes() << 5) | (t.getSeconds() >> 1), ddate = ((t.getFullYear() - 1980) << 9) | ((t.getMonth() + 1) << 5) | t.getDate();
    for (const m of members) {
      if (m.size >= 0xFFFFFFFF || off >= 0xFFFFFFFF) throw new Error("archive too large (over 4 GB); use fewer people or years");
      const nm = ENC.encode(m.name), h = new DataView(new ArrayBuffer(30));
      h.setUint32(0, 0x04034b50, true); h.setUint16(4, 20, true); h.setUint16(6, 0x0800, true); h.setUint16(8, 8, true); h.setUint16(10, dtime, true); h.setUint16(12, ddate, true);
      h.setUint32(14, m.crc >>> 0, true); h.setUint32(18, m.csize, true); h.setUint32(22, m.size, true); h.setUint16(26, nm.length, true); h.setUint16(28, 0, true);
      parts.push(h.buffer, nm, ...m.chunks);
      const c = new DataView(new ArrayBuffer(46));
      c.setUint32(0, 0x02014b50, true); c.setUint16(4, 20, true); c.setUint16(6, 20, true); c.setUint16(8, 0x0800, true); c.setUint16(10, 8, true); c.setUint16(12, dtime, true); c.setUint16(14, ddate, true);
      c.setUint32(16, m.crc >>> 0, true); c.setUint32(20, m.csize, true); c.setUint32(24, m.size, true); c.setUint16(28, nm.length, true); c.setUint32(42, off, true);
      central.push(c.buffer, nm);
      off += 30 + nm.length + m.csize;
    }
    const csz = central.reduce((s, x) => s + x.byteLength, 0);
    const e = new DataView(new ArrayBuffer(22));
    e.setUint32(0, 0x06054b50, true); e.setUint16(8, members.length, true); e.setUint16(10, members.length, true); e.setUint32(12, csz, true); e.setUint32(16, off, true);
    return parts.concat(central, [e.buffer]);
  }

  const OMOP_COLS = {
    person: ["person_id", "gender_concept_id", "year_of_birth", "month_of_birth", "day_of_birth", "birth_datetime", "race_concept_id", "ethnicity_concept_id", "location_id", "provider_id", "care_site_id", "person_source_value", "gender_source_value", "gender_source_concept_id", "race_source_value", "race_source_concept_id", "ethnicity_source_value", "ethnicity_source_concept_id"],
    observation_period: ["observation_period_id", "person_id", "observation_period_start_date", "observation_period_end_date", "period_type_concept_id"],
    visit_occurrence: ["visit_occurrence_id", "person_id", "visit_concept_id", "visit_start_date", "visit_start_datetime", "visit_end_date", "visit_end_datetime", "visit_type_concept_id", "provider_id", "care_site_id", "visit_source_value", "visit_source_concept_id", "admitted_from_concept_id", "admitted_from_source_value", "discharged_to_concept_id", "discharged_to_source_value", "preceding_visit_occurrence_id"],
    condition_occurrence: ["condition_occurrence_id", "person_id", "condition_concept_id", "condition_start_date", "condition_start_datetime", "condition_end_date", "condition_end_datetime", "condition_type_concept_id", "condition_status_concept_id", "stop_reason", "provider_id", "visit_occurrence_id", "visit_detail_id", "condition_source_value", "condition_source_concept_id", "condition_status_source_value"],
    drug_exposure: ["drug_exposure_id", "person_id", "drug_concept_id", "drug_exposure_start_date", "drug_exposure_start_datetime", "drug_exposure_end_date", "drug_exposure_end_datetime", "verbatim_end_date", "drug_type_concept_id", "stop_reason", "refills", "quantity", "days_supply", "sig", "route_concept_id", "lot_number", "provider_id", "visit_occurrence_id", "visit_detail_id", "drug_source_value", "drug_source_concept_id", "route_source_value", "dose_unit_source_value"],
    death: ["person_id", "death_date", "death_datetime", "death_type_concept_id", "cause_concept_id", "cause_source_value", "cause_source_concept_id"],
  };
  const NHIRD_KEYS = ["ENROL", "OPDTE", "OPDTO", "IPDTE", "IPDTO", "DEATH"];
  const COHORT_COLS = ["patient_id", "index_date", "drug", "index_atc", "sglt2i", "age", "male", "prior_hf", "ckd", "ihd", "af", "prior_hosp", "op_visit_days", "followup_days", "hhf", "event_date", "end_reason"];

  // Run the whole thing and return { parts, summary, cohort }. `progress(done, n)`
  // is called every batch. Without `zip`, only the cohort is built (fast path for
  // loading into RWE Studio).
  async function run(opts, progress, zip) {
    const gen = create(opts), o = gen.opts, folder = "SIMULATED_NHIRD_seed" + o.seed;
    const mem = {}, order = [];
    const fileName = (k) => NHIRD_KEYS.includes(k) ? folder + "/nhird/" + SPEC.files[k].table + "_SIMULATED.csv" : folder + "/omop/" + k + "_SIMULATED.csv";
    let sink = null;
    if (zip) {
      const open = (k, cols) => { const m = new Member(fileName(k)); m.add(cols.join(",") + "\n"); mem[k] = { m, cols }; order.push(k); };
      NHIRD_KEYS.forEach((k) => open(k, gen.fields[k].names));
      if (o.omop) Object.keys(OMOP_COLS).forEach((k) => open(k, OMOP_COLS[k]));
      for (const k of order) {
        const src = NHIRD_KEYS.includes(k) ? gen.fields[k].src : mem[k].cols;
        // one compiled serialiser per file: monomorphic property reads are what
        // keeps a million rows from costing a minute
        mem[k].ser = new Function("r", "return " + src.map((c) => "(r." + c + " ?? '')").join(" + ',' + ") + " + '\\n';");
      }
      sink = (k, row) => { const e = mem[k]; if (e) e.m.add(e.ser(row)); };
    }
    const B = 250;
    for (let i = 0; i < o.n; i += B) {
      for (let j = i; j < Math.min(o.n, i + B); j++) gen.person(j, sink);
      if (zip) await Promise.all(order.map((k) => mem[k].m.last));
      if (progress) progress(Math.min(o.n, i + B), o.n);
      if (!zip && i % 2000 === 0) await new Promise((res) => setTimeout(res, 0));
    }
    const summary = summarise(gen);
    if (!zip) return { summary, cohort: gen.cohort };
    const extra = [
      [folder + "/README_SIMULATED.txt", readme(gen, summary, folder)],
      [folder + "/sas/import_nhird_SIMULATED.sas", sasImport(gen)],
      [folder + "/check/answer_key_cohort_SIMULATED.csv", COHORT_COLS.join(",") + "\n" + gen.cohort.map((c) => COHORT_COLS.map((k) => c[k]).join(",")).join("\n") + "\n"],
      [folder + "/check/check_truth_SIMULATED.R", rCheck(gen)],
      [folder + "/check/ref_nhi_drug_codes_used.csv", "DRUG_NO,ATC,INGREDIENT,STRENGTH,ROUTE,LISTED_FROM,LISTED_TO\n" + SPEC.drugs.map((d) => [d[0], d[1], d[2], d[3] ?? "", d[4], d[5], d[6] === 999912 ? "" : d[6]].join(",")).join("\n") + "\n"],
      [folder + "/settings_SIMULATED.json", JSON.stringify({ simulated: true, generator: "RWE Studio synthetic NHIRD " + VERSION, options: o, truth: gen.truth(), spec: SPEC.source }, null, 2)],
    ];
    const members = [];
    for (const [nm, txt] of extra.slice(0, 1)) { const m = new Member(nm); m.add(txt); await m.close(); members.push(m); }
    for (const k of order) { await mem[k].m.close(); members.push(mem[k].m); }
    for (const [nm, txt] of extra.slice(1)) { const m = new Member(nm); m.add(txt); await m.close(); members.push(m); }
    summary.files = members.map((m) => ({ name: m.name, bytes: m.size, zipped: m.csize }));
    return { parts: zipBlobParts(members), summary, cohort: gen.cohort, name: folder + ".zip" };
  }

  function summarise(gen) {
    const c = gen.cohort, arm = (a) => c.filter((x) => x.sglt2i === a);
    const one = (rows) => { const ev = rows.reduce((s, x) => s + x.hhf, 0), py = rows.reduce((s, x) => s + x.followup_days, 0) / 365.25; return { n: rows.length, events: ev, py: Math.round(py), rate: py ? Math.round(ev / py * 100000) / 1000 : 0 }; };
    const s = one(arm(1)), d = one(arm(0));
    return { opts: gen.opts, persons: gen.stats.persons, rows: gen.stats.rows, sglt2i: s, dpp4i: d, crudeIRR: d.rate ? Math.round(s.rate / d.rate * 100) / 100 : null };
  }

  // ── Text members ─────────────────────────────────────────────────────────
  function readme(gen, sm, folder) {
    const o = gen.opts, L = o.layout === "post20250624" ? "HWDC layout in force from 2025-06-24" : "HWDC legacy layout";
    const conf = ["none", "moderate", "strong"][o.confounding] || String(o.confounding);
    const f = (k) => SPEC.files[k];
    const lines = [
      "*** SIMULATED DATA - NOT REAL PATIENTS - NOT FOR PUBLICATION ***",
      "",
      "RWE Studio synthetic NHIRD database " + VERSION + " (https://danielhttsai.github.io/tools/rwe-studio)",
      "Every file, table and ID here is fabricated. IDs start with SIM.",
      "",
      "SETTINGS",
      "  people " + o.n + ", years " + o.startYear + "-" + o.endYear + ", seed " + o.seed + ", layout: " + L + ".",
      "  The same settings always give byte-identical CSV files.",
      "",
      "PLANTED TRUTH",
      "  Active-comparator new-user cohort: SGLT2 inhibitor (ATC A10BK) vs DPP-4 inhibitor (A10BH)",
      "  in type 2 diabetes. Outcome: hospitalised heart failure.",
      "  TRUE HAZARD RATIO (SGLT2i vs DPP-4i) = " + o.trueHR.toFixed(2) + ", constant from the index date,",
      "  whatever happens to the drug afterwards. Intention-to-treat and on-treatment analyses",
      "  therefore target the same HR: discontinuation, switching and add-on are random.",
      "  The HR is conditional on the confounders below; a marginal (IPTW) estimate lands slightly",
      "  closer to 1 because a hazard ratio is not collapsible.",
      "",
      "  Confounding (" + conf + "): treatment choice and outcome both depend on",
      "    age, sex, prior heart failure, CKD, ischaemic heart disease, atrial fibrillation,",
      "    any hospitalisation and the number of outpatient visit days in the year before index.",
      "  Outcome log-hazard per unit: age per 10 y " + OUT_COEF.age10 + ", male " + OUT_COEF.male + ", prior HF " + OUT_COEF.prior_hf + ", CKD " + OUT_COEF.ckd + ", IHD " + OUT_COEF.ihd + ",",
      "    AF " + OUT_COEF.af + ", prior hospitalisation " + OUT_COEF.prior_hosp + ", per 10 outpatient visit days " + OUT_COEF.op10 + ".",
      "  Choice of SGLT2i (log-odds, times the confounding setting): age per 10 y " + PS_COEF.age10 + ", male " + PS_COEF.male + ", prior HF " + PS_COEF.prior_hf + ",",
      "    CKD " + PS_COEF.ckd + ", IHD " + PS_COEF.ihd + ", prior hospitalisation " + PS_COEF.prior_hosp + ", per 10 visit days " + PS_COEF.op10 + "; plus a calendar-year uptake curve.",
      "  The outcome depends on nothing else, so there is no unmeasured confounding.",
      "",
      "DEFINITIONS THE TRUTH WAS PLANTED WITH (derive these and you should recover the HR)",
      "  Index: first outpatient dispensing (OPDTO DRUG_NO, joined to OPDTE on",
      "    FEE_YM+APPL_TYPE+HOSP_ID+APPL_DATE+CASE_TYPE+SEQ_NO) of an A10BK or A10BH drug,",
      "    on or after 2016-05-01, with no A10BK or A10BH in any earlier claim (OPDTO or IPDTO).",
      "  Eligible: >= 365 days of enrolment before index; type 2 diabetes codes (250.x0/250.x2, E11) before index.",
      "  Look-back: [index-365, index-1]. Diagnoses from OPDTE ICD9CM_1-3 (dated FUNC_DATE) and",
      "    IPDTE ICD9CM_1-5 (dated IN_DATE). Prior HF 428 / I50; CKD 585 / N18; IHD 410-414 / I20-I25;",
      "    AF 42731 / I48. Prior hospitalisation: any IPDTE with IN_DATE in the window.",
      "    Outpatient visit days: distinct FUNC_DATE in OPDTE in the window (any CASE_TYPE).",
      "    Age: index year - ID_BIRTH_Y. Sex: ID_S.",
      "  Outcome: first IPDTE with ICD9CM_1 = 428 / I50 and IN_DATE after the index date.",
      "  Censoring: death (H_OST_DEATH D_DATE), end of the last enrolled month (H_NHI_ENROL PREM_YM),",
      "    " + o.endYear + "-12-31.",
      "  ICD-9-CM before 2016-01-01, ICD-10-CM from then on, no dots, as in the claims.",
      "",
      "THIS DRAW",
      "  Cohort: SGLT2i " + sm.sglt2i.n + " (" + sm.sglt2i.events + " events, " + sm.sglt2i.py + " PY), DPP-4i " + sm.dpp4i.n + " (" + sm.dpp4i.events + " events, " + sm.dpp4i.py + " PY).",
      "  Crude rate ratio " + sm.crudeIRR + " - deliberately not the truth; adjust for the confounders above.",
      "  check/answer_key_cohort_SIMULATED.csv is the cohort these definitions give; check/check_truth_SIMULATED.R",
      "  rebuilds it from the claims and fits the Cox model (needs R and the survival package).",
      "",
      "FILES (field names, types and lengths from the NHIRD data dictionary,",
      "       https://danielhttsai.github.io/nhird-data-dictionary/)",
      ...NHIRD_KEYS.map((k) => "  nhird/" + f(k).table + "_SIMULATED.csv  " + f(k).dict + " " + f(k).name_zh + "  (" + gen.fields[k].names.length + " fields, " + (sm.rows[k] || 0) + " rows)"),
      "  Drug codes are real NHI codes (dictionary /drugs snapshot " + SPEC.source.drug_snapshot + "), used only in months they were listed,",
      "  with the listed price of the day; check/ref_nhi_drug_codes_used.csv lists them with ATC.",
      "  sas/import_nhird_SIMULATED.sas reads the CSVs with the dictionary's types and lengths and",
      "  splits them into HWDC-style period datasets (h_nhi_opdte10501_10, h_nhi_ipdte105, h_nhi_enrol10501, ...).",
      "",
    ];
    if (o.omop) lines.push(
      "OMOP CDM v5.4 (omop/): person, observation_period, visit_occurrence, condition_occurrence, drug_exposure, death.",
      "  Standard concepts: gender 8507/8532; visits 9202 outpatient, 9203 emergency, 9201 inpatient;",
      "  type 32810 Claim, death 32815 Death Certificate. drug_concept_id: RxNorm ingredient for",
      "  antidiabetics (concept IDs from OHDSI LEGEND-T2DM). condition_concept_id: SNOMED parent concept",
      "  for diabetes, hypertension, hyperlipidaemia, CKD, IHD, heart failure, AF and stroke codes.",
      "  SOURCE CODES ONLY (concept_id 0, code in *_source_value): every other condition, every non-diabetes",
      "  drug, death cause. Map those with the Athena vocabularies before using them as concepts.",
      "");
    lines.push("*** SIMULATED DATA - NOT REAL PATIENTS - NOT FOR PUBLICATION ***", "");
    return lines.join("\r\n");
  }

  function sasImport(gen) {
    const o = gen.opts, post = o.layout === "post20250624";
    const ds = { ENROL: "enrol", OPDTE: "opdte", OPDTO: "opdto", IPDTE: "ipdte", IPDTO: "ipdto", DEATH: "death" };
    const out = [
      "/* SIMULATED DATA - NOT REAL PATIENTS. RWE Studio synthetic NHIRD " + VERSION + ", seed " + o.seed + ".",
      "   Reads the CSVs with the NHIRD data dictionary's types and lengths, then splits them into",
      "   HWDC-style period datasets so code written for the real files runs unchanged.",
      "   Set the two paths, then submit. SAS 9.4. */",
      "%let csv = C:\\path\\to\\SIMULATED_NHIRD_seed" + o.seed + "\\nhird;",
      "%let out = C:\\path\\to\\sasdata;",
      "%let split = Y;   /* N = keep one dataset per file */",
      "libname sim \"&out\";",
      "",
    ];
    for (const k of NHIRD_KEYS) {
      const F = SPEC.files[k], L = post ? F.post20250624 : F.legacy;
      const len = L.fields.map((x) => x[0] + (x[1] === "Num" ? " 8" : " $" + Math.max(1, x[2]))).join(" ");
      out.push("data sim." + ds[k] + "_all (label=\"SIMULATED " + F.table + " (" + F.dict + ")\");",
        "  infile \"&csv\\" + F.table + "_SIMULATED.csv\" dsd firstobs=2 lrecl=32767 truncover;",
        "  length " + wrap(len) + ";",
        "  input " + wrap(L.fields.map((x) => x[0]).join(" ")) + ";",
        "run;", "");
    }
    // Period split, HWDC naming: opdte/opdto monthly with _10 (western medicine),
    // ipdte yearly, ipdto and enrol monthly, death yearly; ROC years. The periods
    // are read from the data rather than from the settings: an admission that
    // starts in late December is billed (FEE_YM) the following January, so the
    // inpatient files run one period past the last study year. In the legacy
    // layout FEE_YM, SEQ_NO and PREM_YM are text and become numeric from ROC 107
    // (2018), as the dictionary notes say; the 2025-06-24 layout has them numeric.
    const ym = (v) => (post ? "put(" + v + ",6.)" : "substr(" + v + ",1,6)");
    const yy = (v) => (post ? "substr(put(" + v + ",6.),1,4)" : "substr(" + v + ",1,4)");
    const n1 = post ? "" : "FEE_YM SEQ_NO", n2 = post ? "" : "PREM_YM";
    out.push(
      "%macro _one(src=, name=, where=, num=);",
      "  %local _order _i;",
      "  %if %length(&num) %then %do;",
      "    data _sub / view=_sub; set sim.&src (where=(%unquote(&where))); run;",
      "    proc sql noprint; select name into :_order separated by ' ' from dictionary.columns",
      "      where libname='SIM' and memname=%upcase(\"&src\") order by varnum; quit;",
      "    data sim.&name (label=\"SIMULATED &name\");",
      "      retain &_order;",
      "      set _sub (rename=(%do _i=1 %to %sysfunc(countw(&num)); %scan(&num,&_i)=_c&_i %end;));",
      "      %do _i=1 %to %sysfunc(countw(&num)); %scan(&num,&_i) = input(_c&_i, 8.); drop _c&_i; %end;",
      "    run;",
      "  %end;",
      "  %else %do; data sim.&name (label=\"SIMULATED &name\"); set sim.&src (where=(%unquote(&where))); run; %end;",
      "%mend;",
      "%macro _per(src=, stem=, suffix=, expr=, unit=, num=);",
      "  %local plist k p y nm n;",
      "  proc sql noprint; select distinct &expr into :plist separated by ' ' from sim.&src where not missing(&expr); quit;",
      "  %do k=1 %to %sysfunc(countw(&plist, %str( )));",
      "    %let p=%scan(&plist, &k, %str( )); %let y=%substr(&p,1,4);",
      "    %if &unit=M %then %let nm=&stem.%eval(&y-1911)%substr(&p,5,2)&suffix; %else %let nm=&stem.%eval(&y-1911)&suffix;",
      "    %let n=; %if &y >= 2018 %then %let n=&num;",
      "    %_one(src=&src, name=&nm, where=%bquote(&expr=\"&p\"), num=&n);",
      "  %end;",
      "%mend;",
      "%macro _split;",
      "  %if %upcase(&split) ne Y %then %return;",
      "  %_per(src=ipdte_all, stem=h_nhi_ipdte, suffix=, expr=%str(" + yy("FEE_YM") + "), unit=Y, num=" + n1 + ");",
      "  %_per(src=death_all, stem=h_ost_death, suffix=, expr=%str(substr(D_DATE,1,4)), unit=Y, num=);",
      "  %_per(src=opdte_all, stem=h_nhi_opdte, suffix=_10, expr=%str(" + ym("FEE_YM") + "), unit=M, num=" + n1 + ");",
      "  %_per(src=opdto_all, stem=h_nhi_opdto, suffix=_10, expr=%str(" + ym("FEE_YM") + "), unit=M, num=" + n1 + ");",
      "  %_per(src=ipdto_all, stem=h_nhi_ipdto, suffix=, expr=%str(" + ym("FEE_YM") + "), unit=M, num=" + n1 + ");",
      "  %_per(src=enrol_all, stem=h_nhi_enrol, suffix=, expr=%str(" + ym("PREM_YM") + "), unit=M, num=" + n2 + ");",
      "%mend;",
      "%_split;",
      "",
      "/* SIMULATED DATA - NOT REAL PATIENTS */", "");
    return out.join("\r\n");
  }
  function wrap(s) { const w = s.split(" "), out = []; let line = ""; for (const t of w) { if ((line + " " + t).length > 100) { out.push(line); line = t; } else line = line ? line + " " + t : t; } out.push(line); return out.join("\r\n    "); }

  function rCheck(gen) {
    const o = gen.opts, post = o.layout === "post20250624", F = (k) => SPEC.files[k].table + "_SIMULATED.csv";
    const n = (leg, neu) => (post ? neu : leg);
    return [
      "# SIMULATED DATA - NOT REAL PATIENTS. Rebuilds the planted SGLT2i vs DPP-4i cohort from the",
      "# NHIRD-format claims and fits the Cox model. Run from the folder that holds nhird/ and check/.",
      "# R >= 4.1 with the survival package (ships with R).",
      "library(survival)",
      "rd <- function(f) read.csv(file.path('nhird', f), colClasses = 'character', na.strings = character(0))",
      "en <- rd('" + F("ENROL") + "'); cd <- rd('" + F("OPDTE") + "'); oo <- rd('" + F("OPDTO") + "')",
      "dd <- rd('" + F("IPDTE") + "'); do <- rd('" + F("IPDTO") + "'); de <- rd('" + F("DEATH") + "')",
      "ref <- read.csv('check/ref_nhi_drug_codes_used.csv', colClasses = 'character')",
      "D <- function(x) as.Date(x, '%Y%m%d')",
      "key <- function(x) paste(x$FEE_YM, x$APPL_TYPE, x$HOSP_ID, x$APPL_DATE, x$CASE_TYPE, x$SEQ_NO)",
      "cls <- function(code) { a <- ref$ATC[match(code, ref$DRUG_NO)]; ifelse(grepl('^A10BK', a), 'SGLT2i', ifelse(grepl('^A10BH', a), 'DPP-4i', NA)) }",
      "cd$date <- D(cd$FUNC_DATE); dd$date <- D(dd$IN_DATE)",
      "oo$cls <- cls(oo$" + n("DRUG_NO", "ORDER_CODE") + "); oo <- oo[!is.na(oo$cls), ]",
      "m <- match(key(oo), key(cd)); oo$ID <- cd$ID[m]; oo$date <- cd$date[m]",
      "do$cls <- cls(do$ORDER_CODE); do <- do[!is.na(do$cls), ]",
      "m <- match(key(do), key(dd)); do$ID <- dd$ID[m]; do$date <- dd$date[m]",
      "rx <- rbind(oo[, c('ID', 'date', 'cls')], do[, c('ID', 'date', 'cls')]); rx <- rx[order(rx$ID, rx$date), ]",
      "first <- rx[!duplicated(rx$ID), ]",
      "op_first <- oo[order(oo$ID, oo$date), ]; op_first <- op_first[!duplicated(op_first$ID), ]",
      "first <- merge(first, op_first[, c('ID', 'date', 'cls')], by = 'ID', suffixes = c('', '.op'))",
      "first <- first[first$date == first$date.op & first$cls == first$cls.op, ]          # index is outpatient",
      "both <- aggregate(cls ~ ID + date, rx, function(z) length(unique(z)))",
      "first <- first[is.na(match(paste(first$ID, first$date), paste(both$ID, both$date)[both$cls > 1])), ]",
      "first <- first[first$date >= as.Date('2016-05-01'), ]",
      "en$ym <- en$PREM_YM; e1 <- aggregate(ym ~ ID, en, min); e2 <- aggregate(ym ~ ID, en, max)",
      "first$enr0 <- as.Date(paste0(e1$ym[match(first$ID, e1$ID)], '01'), '%Y%m%d')",
      "lastm <- as.Date(paste0(e2$ym[match(first$ID, e2$ID)], '01'), '%Y%m%d'); first$enr1 <- as.Date(format(lastm + 32, '%Y-%m-01')) - 1",
      "first <- first[first$enr0 <= first$date - 365, ]",
      "t2d <- function(x) grepl('^(250[0-9][02]|E11)', x)",
      "dx_cd <- data.frame(ID = rep(cd$ID, 3), date = rep(cd$date, 3), code = c(cd$" + n("ICD9CM_1", "ICD9CM_CODE") + ", cd$" + n("ICD9CM_2", "ICD9CM_CODE1") + ", cd$" + n("ICD9CM_3", "ICD9CM_CODE2") + "))",
      "dx_dd <- data.frame(ID = rep(dd$ID, 5), date = rep(dd$date, 5), code = c(dd$" + n("ICD9CM_1", "ICD9CM_CODE") + ", dd$" + n("ICD9CM_2", "ICD9CM_CODE1") + ", dd$" + n("ICD9CM_3", "ICD9CM_CODE2") + ", dd$" + n("ICD9CM_4", "ICD9CM_CODE3") + ", dd$" + n("ICD9CM_5", "ICD9CM_CODE4") + "))",
      "dx <- rbind(dx_cd, dx_dd); dx <- dx[dx$code != '' & dx$ID %in% first$ID, ]",
      "dx$idx <- first$date[match(dx$ID, first$ID)]",
      "pre <- dx[dx$date < dx$idx, ]; first <- first[first$ID %in% pre$ID[t2d(pre$code)], ]",
      "lb <- dx[dx$date >= dx$idx - 365 & dx$date < dx$idx, ]",
      "flag <- function(re) as.integer(first$ID %in% lb$ID[grepl(re, lb$code)])",
      "first$prior_hf <- flag('^(428|I50)'); first$ckd <- flag('^(585|N18)'); first$ihd <- flag('^(41[0-4]|I2[0-5])'); first$af <- flag('^(42731|I48)')",
      "ddi <- dd[dd$ID %in% first$ID, ]; ddi$idx <- first$date[match(ddi$ID, first$ID)]",
      "first$prior_hosp <- as.integer(first$ID %in% ddi$ID[ddi$date >= ddi$idx - 365 & ddi$date < ddi$idx])",
      "cdi <- unique(cd[cd$ID %in% first$ID, c('ID', 'date')]); cdi$idx <- first$date[match(cdi$ID, first$ID)]",
      "cdi <- cdi[cdi$date >= cdi$idx - 365 & cdi$date < cdi$idx, ]",
      "first$op_visit_days <- as.integer(table(factor(cdi$ID, levels = first$ID)))",
      "first$age <- as.integer(format(first$date, '%Y')) - as.integer(en$ID_BIRTH_Y[match(first$ID, en$ID)])",
      "first$male <- as.integer(en$ID_S[match(first$ID, en$ID)] == '1')",
      "hf <- ddi[grepl('^(428|I50)', ddi$" + n("ICD9CM_1", "ICD9CM_CODE") + ") & ddi$date > ddi$idx, ]; hf <- hf[order(hf$ID, hf$date), ]; hf <- hf[!duplicated(hf$ID), ]",
      "first$ev_date <- hf$date[match(first$ID, hf$ID)]",
      "first$death <- D(de$D_DATE[match(first$ID, de$ID)])",
      "end <- pmin(first$ev_date, first$death, first$enr1, as.Date('" + o.endYear + "-12-31'), na.rm = TRUE)",
      "first$hhf <- as.integer(!is.na(first$ev_date) & first$ev_date <= end); first$fu <- as.numeric(end - first$date)",
      "first$sglt2i <- as.integer(first$cls == 'SGLT2i')",
      "cat('Cohort:', nrow(first), ' SGLT2i:', sum(first$sglt2i), ' events:', sum(first$hhf), '\\n')",
      "key_ <- read.csv('check/answer_key_cohort_SIMULATED.csv')",
      "cat('Matches the answer key:', nrow(key_) == nrow(first) && all(sort(key_$patient_id) == sort(first$ID)), '\\n')",
      "crude <- coxph(Surv(fu, hhf) ~ sglt2i, first)",
      "adj <- coxph(Surv(fu, hhf) ~ sglt2i + I(age / 10) + male + prior_hf + ckd + ihd + af + prior_hosp + I(op_visit_days / 10), first)",
      "hr <- function(f) sprintf('%.3f (%.3f-%.3f)', exp(coef(f)[1]), exp(confint(f)[1, 1]), exp(confint(f)[1, 2]))",
      "cat('Crude HR   ', hr(crude), '\\n'); cat('Adjusted HR', hr(adj), '\\n'); cat('Planted HR  " + o.trueHR.toFixed(3) + "\\n')",
      "",
    ].join("\n");
  }

  g.NHIRDSynth = { VERSION, DEFAULTS, create, run, COHORT_COLS, OMOP_COLS, _internal: { rngFor, calibrate } };
})(typeof self !== "undefined" ? self : globalThis);
