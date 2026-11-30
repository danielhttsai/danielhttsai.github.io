// Study Lock-in end-to-end harness. Uses the same lockin-core.js as the page.
//   node e2e.mjs codes <dir>                 drug code table for the synthetic generator
//   node e2e.mjs build <dir> [key=value ...] build and lock a package (EXAMPLE config, overrides applied)
//   node e2e.mjs verify <zip> [sha]          re-hash a package the way the page does
//   node e2e.mjs compare <a.json> <b.json>   compare two result sets (SAS vs R, NHIRD vs OMOP)
import { readFileSync, writeFileSync, mkdirSync, existsSync, readdirSync, statSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import * as core from "../../public/study-lock-in/lockin-core.js";

const here = dirname(fileURLToPath(import.meta.url));
const lib = join(here, "../../public/study-lock-in/lib");
const [cmd, dir, ...rest] = process.argv.slice(2);

async function drugDb(cacheDir) {
  const f = join(cacheDir, "nhi_drug_codes.json");
  if (!existsSync(f)) {
    const r = await fetch(core.DRUG_DB_URL);
    if (!r.ok) throw new Error("drug table " + r.status);
    writeFileSync(f, Buffer.from(await r.arrayBuffer()));
  }
  return JSON.parse(readFileSync(f, "utf8"));
}

if (cmd === "codes") {
  mkdirSync(dir, { recursive: true });
  const db = await drugDb(dir);
  const cols = db.meta.columns, iC = cols.indexOf("code"), iA = cols.indexOf("atc"), iS = cols.indexOf("set");
  const atcOf = (r) => (typeof r[iA] === "number" ? db.atc[r[iA]] : "") || "";
  const comps = (r) => (typeof r[iS] === "number" && db.sets[r[iS]] ? db.sets[r[iS]][0] : []);
  const single = new Map();
  for (const r of db.rows) { const c = comps(r); if (c.length === 1 && atcOf(r)) single.set(c[0], atcOf(r)); }
  const classes = { sglt2: ["A10BK"], dpp4: ["A10BH"], metformin: ["A10BA02"], su: ["A10BB"], insulin: ["A10A"], statin: ["C10AA"], raas: ["C09"] };
  const sets = Object.fromEntries(Object.entries(classes).map(([k, p]) => [k, new Set(core.resolveAtc(db, p))]));
  const rows = ["code,class,atc,comp_atcs"];
  const seen = new Set();
  for (const r of db.rows) {
    const code = String(r[iC]).toUpperCase();
    const inS = sets.sglt2.has(code), inD = sets.dpp4.has(code);
    let cls = inS && inD ? "both" : inS ? "sglt2" : inD ? "dpp4" : null;
    if (!cls) for (const k of ["metformin", "su", "insulin", "statin", "raas"]) if (sets[k].has(code)) { cls = k; break; }
    if (!cls || seen.has(code)) continue;
    seen.add(code);
    const ca = [...new Set([atcOf(r), ...comps(r).map((c) => single.get(c)).filter(Boolean)])].filter(Boolean);
    rows.push([code, cls, atcOf(r), ca.join("|")].join(","));
  }
  writeFileSync(join(dir, "codes.csv"), rows.join("\n") + "\n");
  console.log(`codes.csv: ${rows.length - 1} codes`);
} else if (cmd === "build") {
  mkdirSync(dir, { recursive: true });
  const db = await drugDb(join(dir, ".."));
  let cfg = core.fillNhi({ ...core.EXAMPLE }, db);
  for (const kv of rest) { const i = kv.indexOf("="); cfg[kv.slice(0, i)] = kv.slice(i + 1); }
  const idx = JSON.parse(readFileSync(join(lib, "index.json"), "utf8"));
  const libFiles = idx.files.map((p) => ({ path: p, text: readFileSync(join(lib, p), "utf8") }));
  const protocol = { name: "protocol.md", data: new TextEncoder().encode("# SGLT2i vs DPP-4i and MACE: HARPER protocol (synthetic test)\n") };
  const pkg = await core.buildPackage({ cfg, libFiles, protocol, now: new Date() });
  writeFileSync(join(dir, `${pkg.root}.zip`), pkg.zip);
  for (const f of pkg.files) {
    const p = join(dir, pkg.root, f.path);
    mkdirSync(dirname(p), { recursive: true });
    writeFileSync(p, f.data);
  }
  writeFileSync(join(dir, "lock_sha256.txt"), pkg.lockSha + "\n");
  console.log(JSON.stringify({ root: join(dir, pkg.root), zip: join(dir, `${pkg.root}.zip`), lock_sha256: pkg.lockSha, lock_id: pkg.lock.lock_id, files: pkg.files.length }));
} else if (cmd === "verify") {
  const r = await core.verifyPackage(readFileSync(dir), rest[0] || "");
  for (const c of r.checks.filter((c) => !c.ok)) console.log("FAIL", c.item, c.detail);
  console.log(JSON.stringify({ ok: r.ok, checks: r.checks.length, lock_sha256: r.lockSha }));
} else if (cmd === "compare") {
  const a = JSON.parse(readFileSync(dir, "utf8")), b = JSON.parse(readFileSync(rest[0], "utf8"));
  const key = (e) => `${e.analysis}/${e.method}`;
  const bm = new Map(b.estimates.map((e) => [key(e), e]));
  let worst = 0;
  for (const e of a.estimates) {
    const f = bm.get(key(e));
    const d = e.hr == null || f?.hr == null ? (e.hr === f?.hr ? 0 : Infinity) : Math.abs(e.hr - f.hr);
    worst = Math.max(worst, d);
    console.log(`${key(e).padEnd(14)} ${a.language}: ${fmt(e)}   ${b.language}: ${fmt(f)}   |dHR| ${d.toExponential(2)}`);
  }
  const att = (x) => x.attrition.map((s) => s.n).join(" ");
  console.log(`attrition ${a.language}: ${att(a)}\nattrition ${b.language}: ${att(b)}`);
  console.log(JSON.stringify({ max_abs_hr_diff: worst, same_to_3dp: worst < 5e-4, attrition_equal: att(a) === att(b) }));
} else {
  console.log("usage: codes|build|verify|compare");
  process.exit(2);
}
function fmt(e) { return e && e.hr != null ? `${e.hr.toFixed(4)} (${e.lcl.toFixed(4)}-${e.ucl.toFixed(4)})` : "suppressed"; }
