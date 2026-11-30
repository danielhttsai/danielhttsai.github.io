// One phenotype's codes for OHDSI tools, as static JSON: per vocabulary, the source
// codes (ICD-10-CM and ICD-9-CM expanded to billable codes against the 2018 CMS code
// sets), ready for ATLAS's "import source codes", plus any matching OHDSI Phenotype
// Library cohort definitions (Circe JSON). Standard concept IDs need the Athena
// vocabularies, so they are not resolved here.
import type { APIRoute } from "astro";
import OHDSI from "../../../../data/phenotype-ohdsi.json";

type Entry = { name: string; concept_sets: { vocabulary_id: string; source: string; concept_codes: string[] }[]; ohdsi_phenotype_library: unknown[] };
const DATA = OHDSI as Record<string, Entry>;

export function getStaticPaths() {
  return Object.keys(DATA).map((slug) => ({ params: { slug } }));
}

export const GET: APIRoute = ({ params }) => {
  const e = DATA[params.slug as string];
  const body = {
    phenotype: e.name,
    source: "https://danielhttsai.github.io/tools/phenotypes#" + params.slug,
    note: "Source codes per vocabulary for ATLAS 'import source codes'; map them to standard concepts with your Athena vocabulary. Codes come from validation studies, published lists or official maps, as labelled.",
    concept_sets: e.concept_sets,
    ohdsi_phenotype_library: e.ohdsi_phenotype_library,
  };
  return new Response(JSON.stringify(body, null, 1), { headers: { "Content-Type": "application/json" } });
};
