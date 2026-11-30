// The RWE tools listed on /tools. The page renders this list, and the home
// page's stats count it, so a tool added here shows up in both.
// Order, read left to right in the three-column grid:
//   Phenotype library, Protocol Generator, Protocol Checker
//   Study Lock-in, RWE Studio, NHIRD Data Dictionary
//   Bias Calibrator, PHDc RWE Toolbox, ACB Calculator
export const toolsList = (base: string) => [
  {
    name: "Phenotype library",
    blurb: "Code sets for conditions, drugs and outcomes, with their validation studies.",
    note: "ICD-10 first",
    href: `${base}/tools/phenotypes`,
    cta: "Open the library",
    blurbZh: "疾病、藥物與 outcome 的代碼定義，附驗證研究。",
    noteZh: "以 ICD-10 為主",
    ctaZh: "打開 phenotype library",
  },
  {
    name: "Protocol Generator",
    blurb: "Draft a study protocol for nine pharmacoepidemiology designs.",
    note: "Word or Markdown export",
    href: `${base}/tools/protocol-generator`,
    cta: "Open the generator",
    blurbZh: "九種藥物流行病學設計，一步步草擬研究計畫書。",
    noteZh: "可匯出 Word 或 Markdown",
    ctaZh: "打開 Generator",
  },
  {
    name: "Protocol Checker",
    blurb: "Check a protocol against HARPER or TARGET, item by item.",
    note: "AI-assisted",
    href: `${base}/tools/protocol-checker`,
    cta: "Open the checker",
    blurbZh: "逐項檢查計畫書是否符合 HARPER 或 TARGET。",
    noteZh: "AI 輔助",
    ctaZh: "打開 Checker",
  },
  // Study Lock-in goes here (row 2, first).
  {
    name: "RWE Studio",
    blurb: "Clean a small hospital dataset and run the analysis in R.",
    note: "Experimental · data stays on your device",
    href: `${base}/tools/rwe-studio`,
    cta: "Open RWE Studio",
    blurbZh: "清理小型醫院資料，直接用 R 跑分析。",
    noteZh: "實驗性 · 資料不離開你的裝置",
    ctaZh: "打開 RWE Studio",
  },
  {
    name: "NHIRD Data Dictionary",
    blurb: "Every NHIRD and HWDC file, variable and codebook, searchable.",
    note: "With an NHI drug code lookup",
    href: "https://danielhttsai.github.io/nhird-data-dictionary/",
    cta: "Open the dictionary",
    blurbZh: "NHIRD 與衛福部資料科學中心的檔案、變項與譯碼簿，一站查詢。",
    noteZh: "含健保藥品代碼查詢",
    ctaZh: "打開資料字典",
  },
  {
    name: "Bias Calibrator",
    blurb: "Correct an estimate for outcome misclassification and residual confounding.",
    note: "QBA and negative controls",
    href: `${base}/tools/bias-calibrator`,
    cta: "Open the calibrator",
    blurbZh: "校正結果誤分類與殘餘干擾。",
    noteZh: "QBA 與 negative control",
    ctaZh: "打開 Calibrator",
  },
  {
    name: "PHDc RWE Toolbox",
    blurb: "Claims-based study designs, explained and ready to use.",
    note: "From PHDc, NCKU",
    href: `${base}/tools/phdc-rwe-tool`,
    cta: "Launch the toolbox",
    blurbZh: "以申報資料為基礎的研究設計，說明與實作。",
    noteZh: "成大群體健康數據中心",
    ctaZh: "打開工具箱",
  },
  {
    name: "ACB Calculator",
    blurb: "Anticholinergic and sedative burden, fall-risk drugs and polypharmacy for one medication list.",
    note: "Type, photograph or dictate the drugs",
    href: `${base}/tools/acb-calculator`,
    cta: "Open the calculator",
    blurbZh: "一份用藥清單，算出抗膽鹼與鎮靜負擔、跌倒風險藥物與多重用藥。",
    noteZh: "可打字、拍照或口述輸入",
    ctaZh: "打開計算機",
  },
];
