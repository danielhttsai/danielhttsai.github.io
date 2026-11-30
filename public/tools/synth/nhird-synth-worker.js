// Web Worker for RWE Studio's synthetic NHIRD database. SIMULATED DATA ONLY.
// Generation and compression run here so the page stays responsive.
const v = self.location.search || "";
importScripts("nhird-spec.js" + v, "nhird-synth.js" + v);
self.onmessage = async (e) => {
  const { opts, zip } = e.data || {};
  try {
    let last = 0;
    const res = await NHIRDSynth.run(opts, (done, total) => {
      const now = Date.now();
      if (now - last > 150 || done === total) { last = now; self.postMessage({ type: "progress", done, total }); }
    }, !!zip);
    const blob = zip ? new Blob(res.parts, { type: "application/zip" }) : null;
    self.postMessage({ type: "done", blob, name: res.name || "", summary: res.summary, cohort: res.cohort, cols: NHIRDSynth.COHORT_COLS });
  } catch (err) {
    self.postMessage({ type: "error", message: String((err && err.message) || err) });
  }
};
