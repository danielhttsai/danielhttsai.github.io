// EmpiricalCalibration's own example data, data(sccs) (version 3.1.4), to 4
// decimals: a self-controlled case series of GI bleeding. groundTruth 0 marks a
// negative control; Sertraline (groundTruth 1) is the estimate to calibrate.
// /tools/bias-calibrator opens with it and reloads it from "Load the package example".
export const SCCS_EXAMPLE = [
  "# EmpiricalCalibration example data (sccs): 45 negative controls; Sertraline is the estimate to calibrate",
  "drug\tgroundTruth\tlogRr\tseLogRr",
  ...`Thiothixene 0 0.4339 0.7618
Methocarbamol 0 0.6363 0.1840
Phentermine 0 0.9298 0.2980
Disulfiram 0 1.6919 0.5955
Sertraline 1 0.7326 0.0737
Orlistat 0 0.5262 0.1967
Prochlorperazine 0 0.8582 0.1308
Metaxalone 0 0.8010 0.1209
Chlorazepate 0 0.8782 0.3462
Temazepam 0 0.7305 0.1390
Urea 0 0.7762 0.2971
Miconazole 0 0.7345 0.2779
Benzocaine 0 1.2796 0.2621
Oxybutynin 0 0.5313 0.1340
Amylases 0 0.1063 0.3311
Nitrofurantoin 0 0.4642 0.1387
Hyoscyamine 0 1.2434 0.0908
Dicyclomine 0 1.3474 0.1160
Endopeptidases 0 0.1063 0.3311
Propantheline 0 -0.6476 1.3135
Scopolamine 0 0.8561 0.1609
Simethicone 0 1.3079 0.1941
Ketoconazole 0 1.1637 0.1175
Lactulose 0 0.8162 0.3874
Lipase 0 0.1063 0.3311
Sucralfate 0 1.5064 0.1312
Tetrahydrocannabinol 0 0.7376 0.8056
Loratadine 0 0.6878 0.0611
Benzonatate 0 0.6294 0.1016
Salmeterol 0 0.7877 0.0819
Ergotamine 0 0.0896 0.5510
Fluticasone 0 0.7045 0.0726
Epoetin Alfa 0 0.6474 0.2518
Moexipril 0 0.2507 0.2331
Chlorambucil 0 1.9382 0.8050
Ferrous gluconate 0 1.1192 0.1458
Pioglitazone 0 0.3804 0.1311
Acarbose 0 0.5714 0.6765
Rosiglitazone 0 0.5218 0.1267
Itraconazole 0 1.0218 0.3111
Lamivudine 0 0.4737 0.5034
Zidovudine 0 0.7961 0.6476
Penicillin V 0 0.8936 0.3760
Terbinafine 0 1.0294 0.1417
Stavudine 0 -0.8531 0.8100
Vitamin A 0 1.1275 0.5730`.split("\n").map((l) => l.replace(/ (?=-?\d)/g, "\t")),
].join("\n");
