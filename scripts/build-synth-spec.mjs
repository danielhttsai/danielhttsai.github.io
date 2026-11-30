// Builds public/tools/synth/nhird-spec.js, the frozen reference data the RWE Studio
// synthetic-database generator reads:
//   - field lists (name, type, length) for six HWDC/NHIRD files, both the legacy
//     layout and the layout in force from 2025-06-24, copied from the NHIRD data
//     dictionary's extracted/ JSON (repo danielhttsai/nhird-data-dictionary);
//   - a subset of real NHI drug codes (ATC, strength, listing dates, price history)
//     from that repo's drug_codes/nhi_drug_codes.json and nhi_drug_prices.json;
//   - the CITY codebook.
// It is a snapshot on purpose: the dictionary refreshes weekly, and a seed has to
// give the same database next year as it does today.
//
//   node scripts/build-synth-spec.mjs <path-to-nhird-data-dictionary-clone>

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const repo = process.argv[2];
if (!repo || !fs.existsSync(path.join(repo, "extracted"))) {
  console.error("usage: node scripts/build-synth-spec.mjs <nhird-data-dictionary clone>");
  process.exit(1);
}
const rd = (p) => JSON.parse(fs.readFileSync(path.join(repo, p), "utf8"));

// file key → dictionary code. Keys are the short names the generator uses.
const FILES = {
  ENROL: "Health07", OPDTE: "Health01", OPDTO: "Health04",
  IPDTE: "Health02", IPDTO: "Health05", DEATH: "Health10",
};
const norm = (s) => String(s || "").replace(/[\s（）()]/g, "").replace(/葯/g, "藥");
// Where the Chinese field name does not carry over between layouts.
const RENAME_FIX = {
  OPDTO: { DRUG_NUM: "DRUG_USE" },
  IPDTE: { DRUG_DOT: "DRUG_DOT", DSVC_DOT: "DSVC_DOT" },
  DEATH: { D_CODE: "D_CODE", ICD10: "ICD10", BIRTH_Y: "BIRTH_Y" },
};

const spec = { files: {}, layouts: {} };
for (const [key, code] of Object.entries(FILES)) {
  const leg = rd(`extracted/${code}/legacy.json`);
  const neu = rd(`extracted/${code}/post-20250624.json`);
  const zh = new Map(leg.fields.map((f) => [norm(f.name_zh), f.name_en]));
  const fl = (j) => j.fields.map((f) => [f.name_en, f.type, f.length]);
  const rename = {};
  for (const f of neu.fields) {
    const fix = (RENAME_FIX[key] || {})[f.name_en];
    rename[f.name_en] = fix || zh.get(norm(f.name_zh)) || f.name_en;
  }
  spec.files[key] = {
    dict: code, table: leg.code_short, name_zh: leg.name_zh,
    legacy: { fields: fl(leg), updated: leg.doc_last_updated },
    post20250624: { fields: fl(neu), updated: neu.doc_last_updated, from: rename },
  };
}
const h01 = rd("extracted/Health01/legacy.json");
spec.city = h01.codebooks.CITY.entries.map((e) => e.code).filter((c) => /^\d{4}$/.test(c));

// ── Drug codes ────────────────────────────────────────────────────────────
const D = rd("drug_codes/nhi_drug_codes.json");
const P = rd("drug_codes/nhi_drug_prices.json");
const cols = D.meta.columns;
const pick = (arr, v) => (typeof v === "number" ? arr[v] : v);
// ATC → how many codes to keep. Classes the scenario needs, plus the background
// drugs a type 2 diabetes population actually fills.
const WANT = {
  A10BK01: 4, A10BK02: 4, A10BK03: 4, A10BK04: 4,
  A10BH01: 8, A10BH02: 4, A10BH03: 4, A10BH04: 4, A10BH05: 4,
  A10BA02: 10, A10BB12: 6, A10BB09: 6, A10BG03: 4, A10AE04: 4,
  C03CA01: 6, C10AA05: 6, C10AA07: 6, C09CA01: 6, C08CA01: 6, B01AC06: 6, N02BE01: 6,
};
const ym = (s) => (s && s !== "open" ? Number(s.replace("-", "")) : 999912);
const byAtc = {};
for (const r of D.rows) {
  const o = Object.fromEntries(cols.map((c, i) => [c, r[i]]));
  const atc = pick(D.atc, o.atc);
  if (!WANT[atc]) continue;
  if (o.compound && atc !== "A10BH02") continue;          // single-ingredient products only
  const form = pick(D.form, o.form) || "";
  const inj = /注射/.test(form);
  if (inj && !/^(C03CA01|A10AE04)$/.test(atc)) continue;
  if (!inj && !/錠|膠囊/.test(form)) continue;
  const first = ym(o.first), last = ym(o.last_priced);
  if (last < 200801) continue;
  const hist = P[o.code] || [];
  const prices = [];
  for (let i = 0; i + 2 < hist.length; i += 3) {
    if (hist[i + 1] && hist[i + 1] < 20080101) continue;
    if (hist[i + 2] > 0) prices.push([hist[i], hist[i + 1] || 99991231, hist[i + 2]]);
  }
  if (!prices.length) continue;
  const st = String(pick(D.strength, o.strength) || "");
  const m = st.match(/([\d.]+)\s*(MG|IU|U|MCG)/i);
  (byAtc[atc] = byAtc[atc] || []).push({
    code: o.code, atc, ing: String(pick(D.ingredient, o.ingredient) || "").split(" + ")[0],
    mg: m ? Number(m[1]) : null, route: inj ? (atc === "A10AE04" ? "SC" : "IV") : "PO",
    first, last, prices, name: o.name,
  });
}
const drugs = [];
for (const [atc, n] of Object.entries(WANT)) {
  const lst = (byAtc[atc] || []).sort((a, b) =>
    // longest listed inside 2008-2025 first, then code order, so the pick is stable
    (Math.min(b.last, 202512) - Math.max(b.first, 200801)) - (Math.min(a.last, 202512) - Math.max(a.first, 200801)) || (a.code < b.code ? -1 : 1));
  // keep injections for furosemide even if oral codes are longer-lived
  const keep = lst.slice(0, n);
  if (atc === "C03CA01" && !keep.some((x) => x.route === "IV")) { const iv = lst.find((x) => x.route === "IV"); if (iv) keep[keep.length - 1] = iv; }
  if (!keep.length) console.warn("no codes for", atc);
  keep.forEach((x) => drugs.push([x.code, x.atc, x.ing, x.mg, x.route, x.first, x.last, x.prices]));
}
spec.drugs = drugs;
spec.drugCols = ["code", "atc", "ingredient", "strength", "route", "first_ym", "last_ym", "prices"];
spec.source = {
  dictionary: "https://danielhttsai.github.io/nhird-data-dictionary/",
  drug_snapshot: D.meta.snapshot,
  built: new Date().toISOString().slice(0, 10),
};

const out = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "public", "tools", "synth", "nhird-spec.js");
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out,
  "// GENERATED by scripts/build-synth-spec.mjs - do not edit by hand.\n" +
  "// Field lists from the NHIRD data dictionary; drug codes from its /drugs data (snapshot " + D.meta.snapshot + ").\n" +
  "(function (g) { g.NHIRD_SPEC = " + JSON.stringify(spec) + "; })(typeof self !== 'undefined' ? self : globalThis);\n");
console.log("wrote", out, drugs.length, "drug codes,", Object.keys(spec.files).length, "files");
for (const [atc] of Object.entries(WANT)) console.log(" ", atc, drugs.filter((d) => d[1] === atc).map((d) => d[0] + "(" + d[5] + "-" + d[6] + ")").join(" "));
