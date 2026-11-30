// One-line previews of every entry in one coding system, for the library page's picker:
// { "<slug>": { en, zh? } }. zh only where the line is words rather than codes.
import type { APIRoute } from "astro";
import { PHENOTYPES, CODE_SYSTEMS } from "../../../../data/phenotypes";

const slugOf = (name: string) =>
  name.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
const clip = (t: string) => (t.length > 160 ? t.slice(0, 159) + "…" : t);

export function getStaticPaths() {
  return CODE_SYSTEMS.flatMap((g) => g.items).map((s) => ({ params: { sys: s.id } }));
}

export const GET: APIRoute = ({ params }) => {
  const out: Record<string, { en: string; zh?: string }> = {};
  for (const p of Object.values(PHENOTYPES).flat()) {
    const c = p.systems?.[params.sys as string];
    if (!c) continue;
    out[slugOf(p.name)] = c.codes
      ? { en: clip(c.codes) }
      : { en: clip(c.n ? `${c.n} codes (linked list)` : c.label), zh: clip(c.n ? `${c.n} 個代碼（見連結）` : c.labelZh) };
  }
  return new Response(JSON.stringify(out), { headers: { "Content-Type": "application/json" } });
};
