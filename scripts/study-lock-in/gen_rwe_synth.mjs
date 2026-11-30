// Runs the RWE Studio synthetic NHIRD generator (public/tools/synth) in Node and
// unpacks its zip into <dir>: nhird/*.csv, omop/*.csv, sas/, check/.
//   node gen_rwe_synth.mjs <dir> [n=30000] [seed=20261130] [layout=legacy]
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";
import { readZip } from "../../public/study-lock-in/lockin-core.js";

const here = dirname(fileURLToPath(import.meta.url));
const synth = join(here, "../../public/tools/synth");
for (const f of ["nhird-spec.js", "nhird-synth.js"]) vm.runInThisContext(readFileSync(join(synth, f), "utf8"), { filename: f });
const [dir, n = "30000", seed = "20261130", layout = "legacy"] = process.argv.slice(2);
const res = await globalThis.NHIRDSynth.run({ n: +n, seed: +seed, layout }, null, true);
const zip = new Uint8Array(await new Blob(res.parts).arrayBuffer());
const files = await readZip(zip);
for (const f of files) {
  const p = join(dir, f.path.split("/").slice(1).join("/"));
  mkdirSync(dirname(p), { recursive: true });
  writeFileSync(p, f.data);
}
console.log(JSON.stringify({ files: files.length, sglt2i: res.summary.sglt2i, dpp4i: res.summary.dpp4i, crudeIRR: res.summary.crudeIRR }));
