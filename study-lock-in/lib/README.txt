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

   Library 1.0.2: the R balance and linked-count disclosure functions were
   regression-tested with synthetic inputs; the mirrored SAS source was
   checked using SQL-expression surrogate tests, NOT executed in SAS.
   Run the synthetic SAS regressions before site use.

3. Review the local candidate folder under output_dir:
   result_set.json, dq_report.json and execution_log.json on success;
   failure_report.json when the run stops.
   These are candidate aggregates, NOT approved exports. The filter checks
   specified count relationships for ACNU (including linked outcome,
   time-window, covariate and PS diagnostics); missing values can represent
   complementary withholding or inability to estimate, not just a small
   count. It is not an exhaustive disclosure-control guarantee, especially
   across repeated analyses or with outside information.
   Before sharing any output, follow the data site's disclosure review and
   export approval requirements. Keep local batch logs and diagnostics at
   the data site; never include patient-level inputs or raw logs in an export.
   Old sealed packages retain their original code and hashes; create a new
   lock for a different library version.

Check a package, or read any of these JSON files, at
https://danielhttsai.github.io/tools/study-lock-in
