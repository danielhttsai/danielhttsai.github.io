// Builds public/study-lock-in/lib/dq/nhird_rules.csv from the NHIRD data
// dictionary (github.com/danielhttsai/nhird-data-dictionary, extracted/*.json).
// Field lengths, types and codebook values come from the dictionary's current
// layout; the legacy layout supplies the alias for each renamed field, matched
// on the Chinese field name. Run: node scripts/study-lock-in/build-dq-rules.mjs
import { writeFileSync } from "node:fs";

const RAW = "https://raw.githubusercontent.com/danielhttsai/nhird-data-dictionary/main/extracted/";
// role -> dictionary file, HWDC table name, fields the pipeline reads
const ROLES = [
  { role: "cd", file: "Health01", table: "H_NHI_OPDTE", id: true,
    fields: ["ID", "FUNC_DATE", "ICD9CM_CODE", "ICD9CM_CODE1", "ICD9CM_CODE2", "DRUG_DAYS", "FEE_YM", "APPL_TYPE", "APPL_DATE", "CASE_TYPE", "SEQ_NO", "HOSP_ID", "ID_S"] },
  { role: "oo", file: "Health04", table: "H_NHI_OPDTO",
    fields: ["ORDER_CODE", "ORDER_DRUG_DAY", "ORDER_TYPE", "FEE_YM", "APPL_TYPE", "APPL_DATE", "CASE_TYPE", "SEQ_NO", "HOSP_ID"] },
  { role: "dd", file: "Health02", table: "H_NHI_IPDTE", id: true,
    fields: ["ID", "IN_DATE", "ICD9CM_CODE", "ICD9CM_CODE1", "ICD9CM_CODE2", "ICD9CM_CODE3", "ICD9CM_CODE4", "ID_S", "CASE_TYPE",
             "FEE_YM", "APPL_TYPE", "APPL_DATE", "SEQ_NO", "HOSP_ID"],
    soft: ["FEE_YM", "APPL_TYPE", "APPL_DATE", "SEQ_NO", "HOSP_ID"] },
  { role: "do", file: "Health05", table: "H_NHI_IPDTO", optional: true,
    fields: ["ORDER_CODE", "FEE_YM", "APPL_TYPE", "APPL_DATE", "CASE_TYPE", "SEQ_NO", "HOSP_ID"] },
  { role: "gd", file: "Health03", table: "H_NHI_DRUGE", id: true, optional: true,
    fields: ["ID", "FUNC_DATE", "DRUG_DAYS", "FEE_YM", "APPL_TYPE", "APPL_DATE", "CASE_TYPE", "SEQ_NO", "HOSP_ID"] },
  { role: "go", file: "Health06", table: "H_NHI_DRUGO", optional: true,
    fields: ["ORDER_CODE", "ORDER_TYPE", "FEE_YM", "APPL_TYPE", "APPL_DATE", "CASE_TYPE", "SEQ_NO", "HOSP_ID"] },
  { role: "enrol", file: "Health07", table: "H_NHI_ENROL", id: true, fields: ["ID", "ID_BIRTH_Y", "ID_S", "PREM_YM"] },
  { role: "death", file: "Health10", table: "H_OST_DEATH", id: true, fields: ["ID", "D_DATE", "ICD10"] },
];
const DATES = new Set(["FUNC_DATE", "IN_DATE", "D_DATE"]);
const YMS = new Set(["FEE_YM", "PREM_YM"]);
const CODEBOOK_FIELDS = new Set(["APPL_TYPE", "ORDER_TYPE", "CASE_TYPE"]);
const DAYS = new Set(["DRUG_DAYS", "ORDER_DRUG_DAY"]);

const get = async (f) => {
  const r = await fetch(RAW + f);
  if (!r.ok) throw new Error(f + " " + r.status);
  return r.json();
};
const rows = [["rule_id", "role", "table", "field", "alias", "check", "param", "severity"]];
let n = 0;
const add = (role, table, field, alias, check, param, severity) =>
  rows.push([`${role}-${String(++n).padStart(3, "0")}`, role, table, field, alias, check, param, severity]);
let version = "";
for (const R of ROLES) {
  const cur = await get(`${R.file}/post-20250624.json`);
  const leg = await get(`${R.file}/legacy.json`);
  version = cur.version_id;
  const legByZh = new Map();
  for (const x of leg.fields) if (!legByZh.has(x.name_zh)) legByZh.set(x.name_zh, x.name_en);
  // optional tables (pharmacy dispensing, inpatient orders) may be left out of site.cfg
  add(R.role, R.table, "", "", "table", "", R.optional ? "warn" : "error");
  for (const f of R.fields) {
    const x = cur.fields.find((y) => y.name_en === f);
    if (!x) throw new Error(`${R.file} has no field ${f}`);
    let alias = legByZh.get(x.name_zh) || "";
    if (alias === f || f === "ICD10") alias = "";
    // DD's claim keys are needed only to join inpatient orders
    add(R.role, R.table, f, alias, "exists", "", R.soft?.includes(f) ? "warn" : "error");
    if (x.type === "Char" && !DATES.has(f)) add(R.role, R.table, f, alias, "maxlen", String(x.length), "warn");
    if (f === "ID") add(R.role, R.table, f, alias, "notnull", "", "error");
    if (DATES.has(f)) {
      add(R.role, R.table, f, alias, "date", "", "error");
      add(R.role, R.table, f, alias, "daterange", "1995-01-01|DATA_END", "warn");
    }
    if (YMS.has(f)) add(R.role, R.table, f, alias, "ym", "", "error");
    if (f === "ID_BIRTH_Y") add(R.role, R.table, f, alias, "intrange", "1890|DATA_END_YEAR", "error");
    if (f === "ID_S") add(R.role, R.table, f, alias, "codebook", "1|2|9", "warn");
    if (DAYS.has(f)) add(R.role, R.table, f, alias, "numrange", "0|366", "warn");
    if (f === "ORDER_CODE") add(R.role, R.table, f, alias, "notnull", "", "warn");
    if (CODEBOOK_FIELDS.has(f) && cur.codebooks?.[f]) {
      const codes = [...new Set(cur.codebooks[f].entries.map((e) => String(e.code).trim()))]
        .filter((c) => /^[0-9A-Z]{1,2}$/.test(c));
      if (codes.length) add(R.role, R.table, f, alias, "codebook", codes.join("|"), "warn");
    }
  }
}
const csv = rows.map((r) => r.join(",")).join("\n") + "\n";
const head = `# NHIRD data quality rules for Study Lock-in, built from the NHIRD data dictionary\n# (danielhttsai.github.io/nhird-data-dictionary, layout ${version}; alias = legacy layout field name).\n`;
writeFileSync(new URL("../../public/study-lock-in/lib/dq/nhird_rules.csv", import.meta.url), head + csv);
console.log(`wrote ${rows.length - 1} rules (dictionary layout ${version})`);
