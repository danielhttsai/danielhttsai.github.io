// Lists the frozen library files the Study Lock-in page bundles into a package.
// Run after changing anything under public/study-lock-in/lib/:
//   node scripts/study-lock-in/build-lib-index.mjs
import { readdirSync, statSync, writeFileSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const lib = fileURLToPath(new URL("../../public/study-lock-in/lib/", import.meta.url));
const walk = (d) => readdirSync(d).flatMap((f) => (statSync(join(d, f)).isDirectory() ? walk(join(d, f)) : [join(d, f)]));
const files = walk(lib).map((f) => relative(lib, f).split("\\").join("/")).filter((f) => f !== "index.json").sort();
for (const f of files) {
  const t = readFileSync(join(lib, f), "latin1");
  if (/[^\x00-\x7f]/.test(t)) throw new Error(`${f} has non-ASCII bytes; SAS sessions in DBCS encodings would mangle it`);
  if (t.includes("\r")) throw new Error(`${f} has CR line endings`);
}
const core = readFileSync(fileURLToPath(new URL("../../public/study-lock-in/lockin-core.js", import.meta.url)), "utf8");
const version = /LIB_VERSION = "([^"]+)"/.exec(core)[1];
writeFileSync(join(lib, "index.json"), JSON.stringify({ version, files }, null, 2) + "\n");
console.log(`index.json: ${files.length} files, library ${version}`);
