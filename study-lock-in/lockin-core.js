// Study Lock-in core: configuration, code resolution, package building and
// verification. Plain ES module with no dependencies, so the same file runs in
// the browser (the tool page) and in Node (the end-to-end test harness).
// SHA-256 comes from Web Crypto; the zip format is written and read here.

export const LIB_VERSION = "1.0.2";
export const TOOL = "Study Lock-in";
export const SEALED_DIRS = ["config", "protocol", "designs", "dq", "sas", "r"];
const enc = new TextEncoder();
const dec = new TextDecoder();

// ---------------------------------------------------------------- hashing
export async function sha256Hex(data) {
  const bytes = typeof data === "string" ? enc.encode(data) : data;
  const h = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(h)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// ---------------------------------------------------------------- zip
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();
export function crc32(b) {
  let c = 0xffffffff;
  for (let i = 0; i < b.length; i++) c = CRC_TABLE[(c ^ b[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
// Stored (uncompressed) zip: every byte of every file is exactly what was hashed.
export function makeZip(files, date = new Date()) {
  const dosTime = (date.getUTCHours() << 11) | (date.getUTCMinutes() << 5) | (date.getUTCSeconds() >> 1);
  const dosDate = ((date.getUTCFullYear() - 1980) << 9) | ((date.getUTCMonth() + 1) << 5) | date.getUTCDate();
  const parts = [], central = [];
  let off = 0;
  for (const f of files) {
    const name = enc.encode(f.path);
    const data = f.data;
    const crc = crc32(data);
    const lh = new DataView(new ArrayBuffer(30));
    lh.setUint32(0, 0x04034b50, true); lh.setUint16(4, 20, true); lh.setUint16(6, 0x0800, true);
    lh.setUint16(8, 0, true); lh.setUint16(10, dosTime, true); lh.setUint16(12, dosDate, true);
    lh.setUint32(14, crc, true); lh.setUint32(18, data.length, true); lh.setUint32(22, data.length, true);
    lh.setUint16(26, name.length, true); lh.setUint16(28, 0, true);
    parts.push(new Uint8Array(lh.buffer), name, data);
    const ch = new DataView(new ArrayBuffer(46));
    ch.setUint32(0, 0x02014b50, true); ch.setUint16(4, 20, true); ch.setUint16(6, 20, true);
    ch.setUint16(8, 0x0800, true); ch.setUint16(10, 0, true); ch.setUint16(12, dosTime, true);
    ch.setUint16(14, dosDate, true); ch.setUint32(16, crc, true); ch.setUint32(20, data.length, true);
    ch.setUint32(24, data.length, true); ch.setUint16(28, name.length, true);
    ch.setUint32(42, off, true);
    central.push(new Uint8Array(ch.buffer), name);
    off += 30 + name.length + data.length;
  }
  const csize = central.reduce((s, p) => s + p.length, 0);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true); end.setUint16(8, files.length, true); end.setUint16(10, files.length, true);
  end.setUint32(12, csize, true); end.setUint32(16, off, true);
  const all = [...parts, ...central, new Uint8Array(end.buffer)];
  const out = new Uint8Array(all.reduce((s, p) => s + p.length, 0));
  let p = 0;
  for (const a of all) { out.set(a, p); p += a.length; }
  return out;
}
async function inflateRaw(bytes) {
  const ds = new DecompressionStream("deflate-raw");
  const stream = new Blob([bytes]).stream().pipeThrough(ds);
  return new Uint8Array(await new Response(stream).arrayBuffer());
}
export async function readZip(buf) {
  const b = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  const v = new DataView(b.buffer, b.byteOffset, b.byteLength);
  let e = -1;
  for (let i = b.length - 22; i >= Math.max(0, b.length - 65557); i--) if (v.getUint32(i, true) === 0x06054b50) { e = i; break; }
  if (e < 0) throw new Error("not a zip file");
  const n = v.getUint16(e + 10, true);
  let p = v.getUint32(e + 16, true);
  const files = [];
  for (let k = 0; k < n; k++) {
    if (v.getUint32(p, true) !== 0x02014b50) throw new Error("zip central directory is damaged");
    const method = v.getUint16(p + 10, true), csz = v.getUint32(p + 20, true);
    const nl = v.getUint16(p + 28, true), xl = v.getUint16(p + 30, true), cl = v.getUint16(p + 32, true);
    const lo = v.getUint32(p + 42, true);
    const path = dec.decode(b.subarray(p + 46, p + 46 + nl));
    p += 46 + nl + xl + cl;
    if (path.endsWith("/")) continue;
    const ds = lo + 30 + v.getUint16(lo + 26, true) + v.getUint16(lo + 28, true);
    const raw = b.subarray(ds, ds + csz);
    let data;
    if (method === 0) data = raw.slice();
    else if (method === 8) data = await inflateRaw(raw);
    else throw new Error(`${path}: unsupported zip compression`);
    files.push({ path, data });
  }
  return files;
}

// ---------------------------------------------------------------- config
export function parseCfg(text) {
  const out = {};
  text.replace(/\r/g, "").split("\n").forEach((ln, i) => {
    const s = ln.trim();
    if (!s || s.startsWith("#")) return;
    const eq = s.indexOf("=");
    if (eq < 1) throw new Error(`line ${i + 1} is not key = value`);
    const k = s.slice(0, eq).trim().toLowerCase();
    if (k in out) throw new Error(`key ${k} appears twice`);
    out[k] = s.slice(eq + 1).trim();
  });
  return out;
}
const words = (s) => (s || "").trim().split(/\s+/).filter(Boolean);

// Canonical key order; families are written after the key that lists them.
const ORDER = [
  ["# Study", ["cfg_format", "design", "study_id", "version", "title"]],
  ["# Calendar window. Index dates fall in [study_start, study_end]; follow-up ends by data_end.", ["study_start", "study_end", "data_end"]],
  ["# Eligibility", ["age_min", "age_max", "sex", "washout_days", "min_enroll_days", "indication.label", "indication.dx", "indication.dx9", "indication.window"]],
  ["# Treatment strategies. nhi = NHI drug codes (NHIRD); atc = ATC prefixes (OMOP vocabulary).", ["exposure.label", "exposure.atc", "exposure.nhi", "comparator.label", "comparator.atc", "comparator.nhi", "grace_days"]],
  ["# Exclusions. window = days relative to index, both ends included.", ["exclusions", "@excl"]],
  ["# Outcome", ["outcome.label", "outcome.dx", "outcome.dx9", "outcome.setting", "outcome.position", "outcome.death_icd10", "outcome.exclude_prior_days", "competing_risk", "followup_max_days", "estimands"]],
  ["# Baseline covariates for the propensity score", ["covariates", "@cov"]],
  ["# Confounding control", ["ps.methods", "ps.match_ratio", "ps.caliper_sd", "ps.iptw_weights", "ps.iptw_stabilize", "ps.iptw_truncate_pct", "smd_threshold", "km_days"]],
  ["# Release and data quality. min_cell: counts 1..min_cell-1 are suppressed.", ["min_cell", "dq.fail_pct"]],
];
const FAM = {
  "@excl": { list: "exclusions", prefix: "excl", keys: ["label", "dx", "dx9", "window"] },
  "@cov": { list: "covariates", prefix: "cov", keys: ["label", "type", "dx", "dx9", "atc", "nhi", "window"] },
};
export function cfgText(cfg) {
  const lines = ["# Study Lock-in analysis configuration (one key = value per line; lists are space-separated).",
    "# The frozen SAS and R macros read nothing else. Locked files must not be edited.", ""];
  for (const [comment, keys] of ORDER) {
    lines.push(comment);
    for (const k of keys) {
      if (FAM[k]) {
        const f = FAM[k];
        for (const m of words(cfg[f.list])) for (const sub of f.keys) {
          const key = `${f.prefix}.${m}.${sub}`;
          if (cfg[key] !== undefined && (sub === "label" || sub === "type" || String(cfg[key]).trim() !== "" || sub === "window"))
            lines.push(`${key} = ${String(cfg[key]).trim()}`);
        }
      } else lines.push(`${k} = ${cfg[k] === undefined ? "" : String(cfg[k]).trim()}`);
    }
    lines.push("");
  }
  return lines.join("\n");
}

/** The checks r/lk_util.R and sas/lk_config.sas make, so the page never seals a
 *  configuration the gatekeeper would refuse. Returns a list of problems. */
export function validateCfg(cfg, keysText) {
  const errs = [];
  const spec = keysText.replace(/\r/g, "").split("\n").filter((l) => l.trim() && !l.startsWith("#")).map((l) => l.split("|"));
  const ok = (v, t) => {
    if (t === "int") return /^-?\d+$/.test(v);
    if (t === "num") return v !== "" && !isNaN(+v);
    if (t === "date") return /^\d{4}-\d{2}-\d{2}$/.test(v) && !isNaN(Date.parse(v));
    if (t === "id") return /^[A-Za-z0-9._-]+$/.test(v);
    if (t === "yesno") return v === "yes" || v === "no";
    if (t === "window") { const m = /^(-?\d+)\s+(-?\d+)$/.exec(v); return !!m && +m[1] <= +m[2]; }
    if (t === "codes") return /^[A-Za-z0-9. -]+$/.test(v);
    if (t === "list") return /^[A-Za-z0-9_ ]+$/.test(v);
    if (t.startsWith("enum:")) return t.slice(5).split(",").includes(v);
    return true;
  };
  const known = new Set();
  for (const [k, t] of spec) {
    if (k.includes("<x>")) continue;
    known.add(k);
    const v = cfg[k];
    if (v === undefined) { errs.push(`${k} is missing`); continue; }
    if (String(v).trim() === "" && !["text", "codes", "list"].includes(t)) { errs.push(`${k} is empty`); continue; }
    if (String(v).trim() !== "" && !ok(String(v).trim(), t)) errs.push(`${k}: "${v}" is not a valid ${t.replace("enum:", "choice of ")}`);
  }
  for (const [fam, list] of [["excl", "exclusions"], ["cov", "covariates"]]) {
    for (const m of words(cfg[list])) {
      if (!/^[a-z][a-z0-9_]{0,15}$/.test(m)) errs.push(`name "${m}" must be lower case, up to 16 characters`);
      for (const [k, t] of spec.filter(([k]) => k.startsWith(fam + ".<x>."))) {
        const key = k.replace("<x>", m);
        known.add(key);
        const v = cfg[key];
        if (v !== undefined && String(v).trim() !== "" && !ok(String(v).trim(), t)) errs.push(`${key}: "${v}" is not valid`);
      }
      const g = (s) => words(cfg[`${fam}.${m}.${s}`]).length;
      if (fam === "excl") {
        if (cfg[`excl.${m}.window`] === undefined) errs.push(`exclusion ${m} has no window`);
        if (!g("dx") && !g("dx9")) errs.push(`exclusion ${m} has no codes`);
      } else {
        const ty = cfg[`cov.${m}.type`];
        if (!ty) errs.push(`covariate ${m} has no type`);
        if (["dx", "drug", "n_op_visits", "n_ip_admissions", "any_ip_admission"].includes(ty) && cfg[`cov.${m}.window`] === undefined) errs.push(`covariate ${m} has no window`);
        if (ty === "dx" && !g("dx") && !g("dx9")) errs.push(`covariate ${m} has no diagnosis codes`);
        if (ty === "drug" && !g("atc") && !g("nhi")) errs.push(`covariate ${m} has no drug codes`);
      }
    }
  }
  for (const k of Object.keys(cfg)) if (!known.has(k)) errs.push(`unknown key ${k}`);
  if (words(cfg.estimands).some((x) => !["ITT", "PP"].includes(x)) || !words(cfg.estimands).length) errs.push("estimands must be ITT and/or PP");
  if (words(cfg["ps.methods"]).some((x) => !["match", "iptw"].includes(x)) || !words(cfg["ps.methods"]).length) errs.push("ps.methods must be match and/or iptw");
  if (cfg.study_start > cfg.study_end) errs.push("study_start is after study_end");
  if (cfg.study_end > cfg.data_end) errs.push("study_end is after data_end");
  if (+cfg.min_cell < 1) errs.push("min_cell must be at least 1");
  const balanceLimit = String(cfg.smd_threshold ?? "").trim();
  if (!/^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$/.test(balanceLimit) ||
      !Number.isFinite(Number(balanceLimit)) || Number(balanceLimit) < 0)
    errs.push("smd_threshold must be a finite non-negative number");
  return errs;
}

// ---------------------------------------------------------------- codes
const stripVocab = (s) => s.replace(/ICD[- ]?(?:9|10)(?:[- ]?CM)?/gi, " ").replace(/ATC/g, " ");
function expandRange(a, b) {
  const m1 = /^([A-Z])(\d{2})$/.exec(a), m2 = /^([A-Z])?(\d{2})$/.exec(b);
  if (!m1 || !m2 || (m2[1] && m2[1] !== m1[1])) return [a];
  const out = [];
  for (let i = +m1[2]; i <= +m2[2]; i++) out.push(m1[1] + String(i).padStart(2, "0"));
  return out;
}
function compress(codes) {
  let set = new Set(codes);
  const byDecade = {};
  for (const c of set) if (/^[A-Z]\d{2}$/.test(c)) (byDecade[c.slice(0, 2)] ||= []).push(c);
  for (const [d, list] of Object.entries(byDecade)) if (list.length === 10) { list.forEach((c) => set.delete(c)); set.add(d); }
  const byLetter = {};
  for (const c of set) if (/^[A-Z]\d$/.test(c)) (byLetter[c[0]] ||= []).push(c);
  for (const [l, list] of Object.entries(byLetter)) if (list.length === 10) { list.forEach((c) => set.delete(c)); set.add(l); }
  // drop codes already covered by a shorter prefix
  const arr = [...set].sort();
  return arr.filter((c) => !arr.some((p) => p !== c && c.startsWith(p)));
}
/** ICD-10 prefixes from free text: "ICD-10 I21.*, I63.*; I00-I99" -> I21 I63 I0..I9 compressed. */
export function icd10Codes(text) {
  const s = stripVocab(String(text || "").toUpperCase()).replace(/\.(?:X|\*)+/g, "");
  const out = [];
  // A plain code list may hold chapter or internal decade prefixes ("I", "I2").
  // Accept abbreviated prefixes only when every token is code-like, including
  // compressed output reloaded from study.cfg. Keep free-text extraction unchanged.
  const toks = s.split(/[\s,;]+/).filter(Boolean);
  if (toks.length && toks.every((t) => /^[A-Z]\d\*?$/.test(t) || /^[A-Z](\d{2}[0-9A-Z.]*)?(\*)?([-–][A-Z]?\d{2}[0-9A-Z.]*)?$/.test(t)))
    for (const t of toks) if (/^[A-Z]\d?\*?$/.test(t)) out.push(t.replace(/\*$/, ""));
  const re = /([A-Z]\d{2}(?:\.?[0-9A-Z]{1,4})?)\s*(?:[-–]\s*([A-Z]?\d{2}(?:\.?[0-9A-Z]{1,4})?))?/g;
  let m;
  while ((m = re.exec(s))) {
    const a = m[1].replace(/\./g, "");
    if (m[2]) out.push(...expandRange(a.slice(0, 3), m[2].replace(/\./g, "").slice(0, 3)));
    else out.push(a);
  }
  return compress(out);
}
/** ICD-9-CM prefixes: "250.*0, 410" -> 250 410 (wildcards cut the code). */
export function icd9Codes(text) {
  const s = stripVocab(String(text || "").toUpperCase());
  const out = [];
  for (const m of s.matchAll(/\b([VE]?\d{3})(?:\.(\d{1,2}))?/g)) out.push(m[1] + (m[2] || ""));
  return compress(out);
}
export function atcCodes(text) {
  const s = String(text || "").toUpperCase().replace(/ATC/g, " ");
  return [...new Set([...s.matchAll(/\b([A-Z]\d{2}[A-Z]{0,2}\d{0,2})\*?/g)].map((m) => m[1]))];
}

// NHI drug codes for ATC prefixes, from the NHIRD data dictionary's drug table
// (columns: code, name, ingredient, strength, form, mfr, cls, atc, compound,
// first, last_priced, set, ...). A code belongs to the class when its own ATC
// starts with a prefix, or when it contains an ingredient that is sold alone
// under such an ATC: a fixed-dose combination with metformin is still SGLT2i.
export const DRUG_DB_URL = "https://raw.githubusercontent.com/danielhttsai/nhird-data-dictionary/main/drug_codes/nhi_drug_codes.json";
export function resolveAtc(db, prefixes) {
  if (!prefixes.length) return [];
  const cols = db.meta.columns;
  const iC = cols.indexOf("code"), iA = cols.indexOf("atc"), iS = cols.indexOf("set");
  const atcOf = (r) => (typeof r[iA] === "number" ? db.atc[r[iA]] : "") || "";
  const comps = (r) => (typeof r[iS] === "number" && db.sets[r[iS]] ? db.sets[r[iS]][0] : []);
  const hit = (a) => prefixes.some((p) => a.startsWith(p));
  const ing = new Set();
  for (const r of db.rows) { const c = comps(r); if (c.length === 1 && hit(atcOf(r))) ing.add(c[0]); }
  const out = new Set();
  for (const r of db.rows) if (hit(atcOf(r)) || comps(r).some((c) => ing.has(c))) out.add(String(r[iC]).toUpperCase());
  return [...out].sort();
}

// ---------------------------------------------------------------- example study
// The proposal's worked example: SGLT2 inhibitors vs DPP-4 inhibitors and MACE.
export const EXAMPLE = {
  cfg_format: "1", design: "ACNU", study_id: "SGLT2i-DPP4i-MACE", version: "1.0.0",
  title: "SGLT2 inhibitors vs DPP-4 inhibitors and major adverse cardiovascular events",
  study_start: "2017-01-01", study_end: "2021-12-31", data_end: "2022-12-31",
  age_min: "40", age_max: "120", sex: "both", washout_days: "365", min_enroll_days: "365",
  "indication.label": "Type 2 diabetes", "indication.dx": "E11", "indication.dx9": "250", "indication.window": "-365 0",
  "exposure.label": "SGLT2 inhibitors", "exposure.atc": "A10BK", "exposure.nhi": "",
  "comparator.label": "DPP-4 inhibitors", "comparator.atc": "A10BH", "comparator.nhi": "",
  grace_days: "30",
  exclusions: "t1d esrd",
  "excl.t1d.label": "Type 1 diabetes", "excl.t1d.dx": "E10", "excl.t1d.window": "-99999 0",
  "excl.esrd.label": "End-stage kidney disease or dialysis", "excl.esrd.dx": "N186 Z992", "excl.esrd.window": "-99999 0",
  "outcome.label": "MACE", "outcome.dx": "I21 I22 I63", "outcome.dx9": "", "outcome.setting": "inpatient",
  "outcome.position": "primary", "outcome.death_icd10": "I", "outcome.exclude_prior_days": "0",
  competing_risk: "death", followup_max_days: "1825", estimands: "ITT PP",
  covariates: "age male index_year hf ckd mi stroke af htn lipid metformin su insulin statin raas n_op n_ip",
  ...cov("age", "Age", "age"), ...cov("male", "Male sex", "male"), ...cov("index_year", "Index year", "index_year"),
  ...cov("hf", "Heart failure", "dx", { dx: "I50" }), ...cov("ckd", "Chronic kidney disease", "dx", { dx: "N18" }),
  ...cov("mi", "Prior myocardial infarction", "dx", { dx: "I21 I22 I252" }),
  ...cov("stroke", "Prior stroke or TIA", "dx", { dx: "I63 I64 G45" }), ...cov("af", "Atrial fibrillation", "dx", { dx: "I48" }),
  ...cov("htn", "Hypertension", "dx", { dx: "I10 I11 I12 I13 I15" }), ...cov("lipid", "Dyslipidaemia", "dx", { dx: "E78" }),
  ...cov("metformin", "Metformin", "drug", { atc: "A10BA02" }), ...cov("su", "Sulfonylureas", "drug", { atc: "A10BB" }),
  ...cov("insulin", "Insulin", "drug", { atc: "A10A" }), ...cov("statin", "Statins", "drug", { atc: "C10AA" }),
  ...cov("raas", "ACE inhibitors or ARBs", "drug", { atc: "C09" }),
  ...cov("n_op", "Outpatient visits", "n_op_visits"), ...cov("n_ip", "Hospital admissions", "n_ip_admissions"),
  "ps.methods": "match iptw", "ps.match_ratio": "1", "ps.caliper_sd": "0.2", "ps.iptw_weights": "ate",
  "ps.iptw_stabilize": "yes", "ps.iptw_truncate_pct": "0", smd_threshold: "0.1",
  km_days: "180 365 730 1095 1460 1825", min_cell: "3", "dq.fail_pct": "5",
};
function cov(name, label, type, c = {}) {
  const o = { [`cov.${name}.label`]: label, [`cov.${name}.type`]: type };
  if (type === "dx") { o[`cov.${name}.dx`] = c.dx || ""; o[`cov.${name}.dx9`] = c.dx9 || ""; }
  if (type === "drug") { o[`cov.${name}.atc`] = c.atc || ""; o[`cov.${name}.nhi`] = ""; }
  if (["dx", "drug", "n_op_visits", "n_ip_admissions", "any_ip_admission"].includes(type)) o[`cov.${name}.window`] = c.window || "-365 -1";
  return o;
}
export const covEntry = cov;

/** Fill every *.nhi key from its *.atc key. */
export function fillNhi(cfg, db) {
  const out = { ...cfg };
  for (const k of Object.keys(out)) if (k.endsWith(".atc")) {
    const nk = k.slice(0, -4) + ".nhi";
    out[nk] = resolveAtc(db, words(out[k])).join(" ");
  }
  return out;
}

// ---------------------------------------------------------------- ACNU builder import
// Reads the ACNU protocol builder's saved draft (same site, localStorage) and
// returns a config, a list of what could not be carried over, and the keys the
// protocol actually set (every other key still holds the worked example's
// default, which the page must say).
// cfg key -> the builder fields it is read from
const FROM_FIELD = {
  study_id: ["shortId"], version: ["version"], title: ["title"],
  study_start: ["studyStart"], study_end: ["studyEnd"], data_end: ["dataEnd"],
  age_min: ["ageRangeChoice", "ageRangeCustom"], age_max: ["ageRangeChoice", "ageRangeCustom"], sex: ["sex"],
  washout_days: ["washout"], min_enroll_days: ["lookback"], grace_days: ["grace"],
  "indication.label": ["indication"], "indication.dx": ["indication"], "indication.dx9": ["indication"], "indication.window": ["lookback"],
  "exposure.label": ["exposureName"], "exposure.atc": ["exposureCodes"], "comparator.label": ["comparatorName"], "comparator.atc": ["comparatorCodes"],
  "outcome.label": ["picoO"], "outcome.dx": ["outcomeCodes"], "outcome.death_icd10": ["outcomeCodes"],
  estimands: ["primaryAnalysisType"], followup_max_days: ["maxFollowupChoice", "maxFollowupCustom"],
  "ps.methods": ["psMethod"], "ps.match_ratio": ["psMethod"], "ps.iptw_weights": ["psMethod"],
  covariates: ["covariatesPick"], exclusions: ["exclusionPick"],
};
const COV_MAP = {
  "Age (continuous)": ["age", "Age", "age"], "Sex": ["male", "Male sex", "male"], "Year of index": ["index_year", "Index year", "index_year"],
  "Hypertension": ["htn", "Hypertension", "dx", { dx: "I10 I11 I12 I13 I15" }], "Dyslipidaemia": ["lipid", "Dyslipidaemia", "dx", { dx: "E78" }],
  "Chronic kidney disease": ["ckd", "Chronic kidney disease", "dx", { dx: "N18" }],
  "Prior myocardial infarction": ["mi", "Prior myocardial infarction", "dx", { dx: "I21 I22 I252" }],
  "Prior stroke / TIA": ["stroke", "Prior stroke or TIA", "dx", { dx: "I63 I64 G45" }], "Heart failure": ["hf", "Heart failure", "dx", { dx: "I50" }],
  "Atrial fibrillation": ["af", "Atrial fibrillation", "dx", { dx: "I48" }], "COPD": ["copd", "COPD", "dx", { dx: "J44" }],
  "Depression": ["depr", "Depression", "dx", { dx: "F32 F33" }], "Active cancer": ["cancer", "Active cancer", "dx", { dx: "C" }],
  "Liver disease": ["liver", "Liver disease", "dx", { dx: "K70 K71 K72 K73 K74 K76" }],
  "Peripheral artery disease": ["pad", "Peripheral artery disease", "dx", { dx: "I70 I739" }],
  "ACEi / ARB": ["raas", "ACE inhibitors or ARBs", "drug", { atc: "C09" }], "Beta-blockers": ["bb", "Beta-blockers", "drug", { atc: "C07" }],
  "Calcium channel blockers": ["ccb", "Calcium channel blockers", "drug", { atc: "C08" }], "Diuretics": ["diur", "Diuretics", "drug", { atc: "C03" }],
  "Statins": ["statin", "Statins", "drug", { atc: "C10AA" }], "Antiplatelets": ["apl", "Antiplatelets", "drug", { atc: "B01AC" }],
  "Anticoagulants": ["acoag", "Anticoagulants", "drug", { atc: "B01AA B01AE B01AF" }], "NSAIDs": ["nsaid", "NSAIDs", "drug", { atc: "M01A" }],
  "Glucocorticoids": ["gc", "Systemic glucocorticoids", "drug", { atc: "H02AB" }], "Metformin": ["metformin", "Metformin", "drug", { atc: "A10BA02" }],
  "Sulfonylureas": ["su", "Sulfonylureas", "drug", { atc: "A10BB" }], "TZDs": ["tzd", "Thiazolidinediones", "drug", { atc: "A10BG" }],
  "Insulin": ["insulin", "Insulin", "drug", { atc: "A10A" }], "GLP-1 receptor agonists": ["glp1", "GLP-1 receptor agonists", "drug", { atc: "A10BJ" }],
  "Outpatient visit count": ["n_op", "Outpatient visits", "n_op_visits"], "Inpatient admission count": ["n_ip", "Hospital admissions", "n_ip_admissions"],
};
const EXCL_MAP = [
  [/type 1 diabetes/i, ["t1d", "Type 1 diabetes", "E10", "-99999 0"]],
  [/end-stage renal|dialysis/i, ["esrd", "End-stage kidney disease or dialysis", "N186 Z992", "-99999 0"]],
  [/active cancer/i, ["cancer", "Active cancer", "C", "-365 0"]],
  [/pregnan/i, ["preg", "Pregnancy", "O Z33", "-90 0"]],
  [/liver disease/i, ["liver", "Severe liver disease", "K704 K72 K766 K767 I85", "-99999 0"]],
];
export function fromAcnuDraft(s) {
  const cfg = { ...EXAMPLE };
  const skipped = [];
  const idOf = (x) => String(x || "").replace(/[^A-Za-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "");
  if (s.title) cfg.title = s.title.replace(/[\r\n]+/g, " ");
  if (s.shortId) cfg.study_id = idOf(s.shortId) || cfg.study_id;
  const v = /(\d+(?:\.\d+){0,2})/.exec(s.version || "");
  if (v) cfg.version = v[1];
  const num = (x) => (/^\d+$/.test(String(x || "").trim()) ? String(x).trim() : null);
  if (num(s.washout)) cfg.washout_days = num(s.washout);
  if (num(s.grace)) cfg.grace_days = num(s.grace);
  if (num(s.lookback)) {
    cfg.min_enroll_days = num(s.lookback);
    cfg["indication.window"] = `-${num(s.lookback)} 0`;
  }
  const age = s.ageRangeChoice === "custom" ? s.ageRangeCustom : s.ageRangeChoice;
  const nums = String(age || "").match(/\d+/g) || [];
  if (nums.length) { cfg.age_min = nums[0]; cfg.age_max = nums[1] || "120"; }
  if (["both", "male", "female"].includes(s.sex)) cfg.sex = s.sex;
  if (s.indication) { const c = icd10Codes(s.indication); if (c.length) cfg["indication.dx"] = c.join(" "); cfg["indication.dx9"] = icd9Codes(s.indication.split(/ICD-?9/i)[1] || "").join(" "); cfg["indication.label"] = s.indication.split(/[(;,]/)[0].trim() || cfg["indication.label"]; }
  if (s.exposureName) cfg["exposure.label"] = s.exposureName;
  if (s.comparatorName) cfg["comparator.label"] = s.comparatorName;
  if (s.exposureCodes && atcCodes(s.exposureCodes).length) cfg["exposure.atc"] = atcCodes(s.exposureCodes).join(" ");
  if (s.comparatorCodes && atcCodes(s.comparatorCodes).length) cfg["comparator.atc"] = atcCodes(s.comparatorCodes).join(" ");
  if (s.picoO) cfg["outcome.label"] = s.picoO.split(/[(]/)[0].trim();
  const iso = (x) => (/^\d{4}-\d{2}-\d{2}$/.test(String(x || "")) ? String(x) : null);
  if (iso(s.studyStart)) cfg.study_start = iso(s.studyStart);
  if (iso(s.studyEnd)) cfg.study_end = iso(s.studyEnd);
  if (iso(s.dataEnd)) cfg.data_end = iso(s.dataEnd);
  if (s.outcomeCodes) {
    const seg = s.outcomeCodes.split(/;/);
    const death = seg.filter((x) => /death/i.test(x)), rest = seg.filter((x) => !/death/i.test(x));
    const dx = icd10Codes(rest.join(" "));
    if (dx.length) cfg["outcome.dx"] = dx.join(" ");
    cfg["outcome.death_icd10"] = icd10Codes(death.join(" ")).join(" ");
  }
  const at = s.primaryAnalysisType;
  if (at === "ITT") cfg.estimands = "ITT"; else if (at === "OT") cfg.estimands = "PP"; else if (at === "both") cfg.estimands = "ITT PP";
  else if (at) skipped.push(`primary analysis "${at}" (ITT and PP used)`);
  const fu = s.maxFollowupChoice === "custom" ? s.maxFollowupCustom : s.maxFollowupChoice;
  const yr = /(\d+)\s*year/i.exec(fu || "");
  if (yr) cfg.followup_max_days = String(Math.round(+yr[1] * 365.25));
  else if (/no cap|end of database/i.test(fu || "")) cfg.followup_max_days = "36500";
  const pm = s.psMethod;
  if (pm === "iptw") Object.assign(cfg, { "ps.methods": "iptw match", "ps.iptw_weights": "ate" });
  else if (pm === "iptw-overlap") Object.assign(cfg, { "ps.methods": "iptw match", "ps.iptw_weights": "overlap" });
  else if (pm === "match-1to1" || pm === "match-greedy") Object.assign(cfg, { "ps.methods": "match iptw", "ps.match_ratio": "1" });
  else if (pm === "match-1ton") Object.assign(cfg, { "ps.methods": "match iptw", "ps.match_ratio": "4" });
  else if (pm) skipped.push(`confounding method "${pm}" has no frozen macro yet (PS matching and IPTW used)`);
  if (Array.isArray(s.covariatesPick) && s.covariatesPick.length) {
    const names = [];
    for (const k of Object.keys(cfg)) if (k.startsWith("cov.")) delete cfg[k];
    for (const lab of s.covariatesPick) {
      const m = COV_MAP[lab];
      if (!m) { skipped.push(`covariate "${lab}" (not in claims)`); continue; }
      if (names.includes(m[0])) continue;
      names.push(m[0]);
      Object.assign(cfg, cov(m[0], m[1], m[2], m[3] || {}));
    }
    cfg.covariates = names.join(" ");
  }
  if (Array.isArray(s.exclusionPick)) {
    for (const k of Object.keys(cfg)) if (k.startsWith("excl.")) delete cfg[k];
    const names = [];
    for (const lab of s.exclusionPick) {
      if (/prior dispensing of either/i.test(lab)) continue; // the washout rule
      const hit = EXCL_MAP.find(([re]) => re.test(lab));
      if (!hit) { skipped.push(`exclusion "${lab}" (needs data beyond claims)`); continue; }
      const [n, label, dx, w] = hit[1];
      if (names.includes(n)) continue;
      names.push(n);
      Object.assign(cfg, { [`excl.${n}.label`]: label, [`excl.${n}.dx`]: dx, [`excl.${n}.window`]: w });
    }
    cfg.exclusions = names.join(" ");
  }
  const filled = (f) => (Array.isArray(s[f]) ? s[f].length > 0 : String(s[f] ?? "").trim() !== "");
  const fromProtocol = Object.keys(FROM_FIELD).filter((k) => FROM_FIELD[k].some(filled) &&
    !(k.startsWith("ps.") && skipped.some((x) => x.startsWith("confounding"))) &&
    !(k === "estimands" && skipped.some((x) => x.startsWith("primary analysis"))));
  for (const k of ["study_start", "study_end", "data_end"]) if (fromProtocol.includes(k) && cfg[k] === EXAMPLE[k] && !iso(s[FROM_FIELD[k][0]])) fromProtocol.splice(fromProtocol.indexOf(k), 1);
  return { cfg, skipped, fromProtocol };
}

// ---------------------------------------------------------------- package
const safeName = (s) => String(s).replace(/[^A-Za-z0-9._-]+/g, "_");
export function annexText(cfg, cfgSha) {
  const long = (v) => { const w = words(v); return w.length > 12 ? `${w.slice(0, 12).join(" ")} … (${w.length} codes)` : v; };
  const rows = Object.keys(cfg).sort().map((k) => `| ${k} | ${long(String(cfg[k])).replace(/\|/g, "/") || "(none)"} |`);
  return [
    `# Analysis parameters: ${cfg.title}`, "",
    `Study ${cfg.study_id}, version ${cfg.version}, design ${cfg.design}.`,
    "This annex is part of the protocol. The gatekeeper refuses to run unless the configuration it is given hashes to the value below.", "",
    `config/study.cfg SHA-256: ${cfgSha}`, "",
    "| Parameter | Value |", "|---|---|", ...rows, "",
  ].join("\n");
}

/**
 * libFiles: [{path, data}] with paths as in the package (sas/..., r/...).
 * protocol: optional {name, data} (the HARPER protocol document).
 */
export async function buildPackage({ cfg, libFiles, protocol = null, now = new Date() }) {
  const lf = (s) => enc.encode(String(s).replace(/\r\n?/g, "\n"));
  const text = cfgText(cfg);
  const parsed = parseCfg(text);
  const kf = libFiles.find((f) => f.path === `designs/${String(parsed.design || "").toLowerCase()}.keys`);
  if (!kf) throw new Error(`design ${parsed.design} is not in the library`);
  const errs = validateCfg(parsed, kf.text !== undefined ? kf.text : dec.decode(kf.data));
  if (errs.length) { const e = new Error(errs.join("; ")); e.problems = errs; throw e; }
  const cfgBytes = lf(text);
  const cfgSha = await sha256Hex(cfgBytes);
  const files = [];
  for (const f of libFiles) files.push({ path: f.path, data: f.text !== undefined ? lf(f.text) : f.data });
  files.push({ path: "config/study.cfg", data: cfgBytes });
  const annex = lf(annexText(parsed, cfgSha));
  files.push({ path: "protocol/analysis_parameters.md", data: annex });
  let protocolPath = "protocol/analysis_parameters.md";
  if (protocol) {
    protocolPath = "protocol/" + safeName(protocol.name || "protocol.md");
    if (protocolPath === "protocol/analysis_parameters.md") protocolPath = "protocol/protocol_" + safeName(protocol.name);
    files.push({ path: protocolPath, data: protocol.data });
  }
  files.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  const hashes = {};
  for (const f of files) hashes[f.path] = await sha256Hex(f.data);
  const manifest = files.map((f) => `${hashes[f.path]}  ${f.path}`).join("\n") + "\n";
  const manBytes = lf(manifest);
  const iso = now.toISOString().replace(/\.\d{3}Z$/, "Z");
  const lockId = `${parsed.study_id}-v${parsed.version}-${iso.replace(/[-:]/g, "")}`;
  const lock = {
    kind: "study-lockin-lock", lock_format: 1, lock_id: lockId, study_id: parsed.study_id, version: parsed.version,
    design: parsed.design, created_utc: iso, library_version: LIB_VERSION, tool: "https://danielhttsai.github.io/tools/study-lock-in",
    manifest_sha256: await sha256Hex(manBytes), config_sha256: cfgSha,
    protocol_file: protocolPath, protocol_sha256: hashes[protocolPath], n_files: files.length,
  };
  const lockText = "{\n" + Object.entries(lock).map(([k, v]) => `  "${k}": ${JSON.stringify(v)}`).join(",\n") + "\n}\n";
  const lockBytes = lf(lockText);
  const lockSha = await sha256Hex(lockBytes);
  const root = `${parsed.study_id}_v${parsed.version}`;
  const all = [...files, { path: "MANIFEST.sha256", data: manBytes }, { path: "LOCK.json", data: lockBytes }];
  const zip = makeZip(all.map((f) => ({ path: `${root}/${f.path}`, data: f.data })), now);
  return { zip, root, lock, lockText, lockSha, manifest, cfgText: text, cfgSha, files: all };
}

/** Re-hash an uploaded package exactly as the gatekeeper does. */
export async function verifyPackage(zipBytes, expectedLockSha = "") {
  const checks = [];
  const add = (ok, item, detail = "") => checks.push({ ok, item, detail });
  let entries;
  try { entries = await readZip(zipBytes); } catch (e) { add(false, "zip", e.message); return { ok: false, checks }; }
  const lockEntry = entries.find((e) => /(^|\/)LOCK\.json$/.test(e.path));
  if (!lockEntry) { add(false, "LOCK.json", "missing"); return { ok: false, checks }; }
  const prefix = lockEntry.path.slice(0, -"LOCK.json".length);
  const byPath = new Map(entries.filter((e) => e.path.startsWith(prefix)).map((e) => [e.path.slice(prefix.length), e.data]));
  const lockSha = await sha256Hex(byPath.get("LOCK.json"));
  let lock = {};
  try { lock = JSON.parse(dec.decode(byPath.get("LOCK.json"))); } catch { add(false, "LOCK.json", "not valid JSON"); }
  if (expectedLockSha) add(lockSha === expectedLockSha.trim().toLowerCase(), "Lock record matches the registered hash", lockSha);
  const man = byPath.get("MANIFEST.sha256");
  if (!man) { add(false, "MANIFEST.sha256", "missing"); return { ok: false, checks, lock, lockSha }; }
  const manSha = await sha256Hex(man);
  add(manSha === lock.manifest_sha256, "Manifest matches the lock record", manSha);
  const listed = new Set();
  for (const ln of dec.decode(man).split("\n").filter(Boolean)) {
    const h = ln.slice(0, 64), p = ln.slice(66);
    listed.add(p);
    const d = byPath.get(p);
    if (!d) { add(false, p, "missing"); continue; }
    const got = await sha256Hex(d);
    add(got === h, p, got === h ? h : `expected ${h}, found ${got}`);
  }
  for (const p of byPath.keys()) {
    if (p === "LOCK.json" || p === "MANIFEST.sha256" || listed.has(p)) continue;
    if (SEALED_DIRS.includes(p.split("/")[0])) add(false, p, "not in the lock");
  }
  const cfgB = byPath.get("config/study.cfg");
  if (cfgB) {
    const cs = await sha256Hex(cfgB);
    add(cs === lock.config_sha256, "Configuration matches the lock record", cs);
    const annex = byPath.get("protocol/analysis_parameters.md");
    add(!!annex && dec.decode(annex).includes(`config/study.cfg SHA-256: ${cs}`), "Protocol annex cites this configuration");
  }
  const pf = byPath.get(lock.protocol_file || "");
  add(!!pf && (await sha256Hex(pf)) === lock.protocol_sha256, "Protocol matches the lock record", lock.protocol_file || "");
  return { ok: checks.every((c) => c.ok), checks, lock, lockSha, cfgText: cfgB ? dec.decode(cfgB) : "" };
}

/** Library file list served next to this module. */
export async function fetchLibrary(base) {
  const idx = await (await fetch(`${base}/lib/index.json`, { cache: "no-cache" })).json();
  const out = [];
  for (const p of idx.files) {
    const r = await fetch(`${base}/lib/${p}`, { cache: "no-cache" });
    if (!r.ok) throw new Error(`${p}: ${r.status}`);
    out.push({ path: p, text: await r.text() });
  }
  return { version: idx.version, files: out };
}
