// Unit checks for lockin-core.js: validation, code parsing, ACNU-builder import,
// zip round trip, tamper detection. node scripts/study-lock-in/core-check.mjs
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import * as c from "../../public/study-lock-in/lockin-core.js";

const keys = readFileSync(new URL("../../public/study-lock-in/lib/designs/acnu.keys", import.meta.url), "utf8");
const p = c.parseCfg(c.cfgText(c.EXAMPLE));
assert.deepEqual(c.validateCfg(p, keys), []);
const bad = c.validateCfg({ ...p, washout_days: "abc", covariates: p.covariates + " Bad" }, keys);
assert.ok(bad.some((e) => e.startsWith("washout_days")) && bad.some((e) => e.includes('"Bad"')), bad.join("; "));
assert.deepEqual(c.icd10Codes("ICD-10 I21.*, I63.*; cause-of-death I00-I99"), ["I"]);
assert.deepEqual(c.icd10Codes("ICD-10 I21.*, I63.*"), ["I21", "I63"]);
assert.deepEqual(c.icd10Codes("T2DM (ICD-10 E11.x)"), ["E11"]);
assert.deepEqual(c.icd10Codes("I10-I15"), ["I10", "I11", "I12", "I13", "I14", "I15"]);
assert.deepEqual(c.atcCodes("ATC A10BK*"), ["A10BK"]);
assert.deepEqual(c.icd10Codes("I"), ["I"]);
assert.deepEqual(c.icd10Codes("O Z33"), ["O", "Z33"]);
assert.deepEqual(c.icd10Codes("C"), ["C"]);
assert.deepEqual(c.icd10Codes("a stroke or MI (I21)"), ["I21"]);
const d = c.fromAcnuDraft({
  title: "x", shortId: "AsPEN SGLT2", version: "v0.2 draft", washout: "180", exposureCodes: "ATC A10BK*",
  outcomeCodes: "ICD-10 I21.*, I63.*; cause-of-death I00-I99", covariatesPick: ["Age (continuous)", "HbA1c", "Statins"],
  exclusionPick: ["Prior dispensing of EITHER exposure or comparator within the washout window", "Type 1 diabetes (ICD-10 E10.x) ever before index", "eGFR <30 ml/min"],
  primaryAnalysisType: "OT", psMethod: "hdps",
});
assert.equal(d.cfg.study_id, "AsPEN-SGLT2"); assert.equal(d.cfg.version, "0.2"); assert.equal(d.cfg.washout_days, "180");
assert.equal(d.cfg["outcome.dx"], "I21 I63"); assert.equal(d.cfg["outcome.death_icd10"], "I");
assert.equal(d.cfg.covariates, "age statin"); assert.equal(d.cfg.exclusions, "t1d"); assert.equal(d.cfg.estimands, "PP");
assert.equal(d.skipped.length, 3, d.skipped.join("; "));
assert.deepEqual(c.validateCfg(c.parseCfg(c.cfgText(d.cfg)), keys), []);
assert.ok(!d.fromProtocol.includes("study_start") && d.fromProtocol.includes("washout_days") && !d.fromProtocol.includes("ps.methods"));
const d2 = c.fromAcnuDraft({ studyStart: "2016-05-01", studyEnd: "2021-06-30", dataEnd: "2022-12-31" });
assert.equal(d2.cfg.study_start, "2016-05-01"); assert.equal(d2.cfg.data_end, "2022-12-31");
assert.ok(d2.fromProtocol.includes("study_start") && d2.fromProtocol.includes("data_end") && !d2.fromProtocol.includes("washout_days"));
// package round trip and tamper
const idx = JSON.parse(readFileSync(new URL("../../public/study-lock-in/lib/index.json", import.meta.url), "utf8"));
const libFiles = idx.files.map((f) => ({ path: f, text: readFileSync(new URL("../../public/study-lock-in/lib/" + f, import.meta.url), "utf8") }));
const pkg = await c.buildPackage({ cfg: c.EXAMPLE, libFiles });
let v = await c.verifyPackage(pkg.zip, pkg.lockSha);
assert.ok(v.ok, JSON.stringify(v.checks.filter((x) => !x.ok)));
const files = await c.readZip(pkg.zip);
const sas = files.find((f) => f.path.endsWith("sas/designs/acnu.sas"));
sas.data = new Uint8Array([...sas.data, 32]);
v = await c.verifyPackage(c.makeZip(files), pkg.lockSha);
assert.ok(!v.ok && v.checks.some((x) => !x.ok && x.item.endsWith("acnu.sas")));
await assert.rejects(c.buildPackage({ cfg: { ...c.EXAMPLE, grace_days: "x" }, libFiles }), /grace_days/);
console.log("core checks passed");
