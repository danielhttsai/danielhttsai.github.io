STUDY LOCK-IN ANALYSIS PACKAGE
==============================

This folder is a sealed analysis package. Do not edit, add or remove files in
config/, protocol/, designs/, dq/, sas/ or r/: the gatekeeper re-hashes every
file and refuses to run if anything differs from LOCK.json and MANIFEST.sha256.

1. Copy site/site.cfg.template to a folder OUTSIDE this package, name it
   site.cfg and fill in: site_id, data_model (NHIRD or OMOP), where the data
   are, output_dir, and expected_lock_sha256 (the registered hash of LOCK.json
   for this study, from the coordinating centre or the public registration).

2. Run in batch:

   SAS   sas -sysin "<package>\sas\run_gatekeeper.sas" -sysparm "<path>\site.cfg"
         (Windows: "C:\Program Files\SASHome\SASFoundation\9.4\sas.exe" -sysin ... -nosplash)
   R     Rscript "<package>/r/run_gatekeeper.R" "<path>/site.cfg"

3. Send back only the release folder written under output_dir:
   result_set.json, dq_report.json and execution_log.json on success;
   failure_report.json (system messages only) when the run stops.
   Everything in it is aggregate. Counts from 1 to min_cell - 1 are suppressed.

Check a package, or read any of these JSON files, at
https://danielhttsai.github.io/tools/study-lock-in
