# Study Lock-in - R library: the gatekeeper
# Runs once, in batch, at a data site:
#   verify package -> read and validate study.cfg -> load inputs -> data quality
#   -> analytic layer -> design -> disclosure filter -> write local candidates.
# The local candidate folder holds aggregate JSON only (not export approval):
#   success: result_set.json, dq_report.json, execution_log.json
#   failure: failure_report.json (system messages only), plus dq_report.json
#            when the failure is a data quality stop.

lk_sanitize <- function(stage, msg) {
  # Do not include data-dependent messages or cell values in the candidate.
  # Raw diagnostics stay in the data site's local batch console/log.
  if (!stage %in% c("verify", "config", "site"))
    return("Processing stopped; review the local site diagnostics before any export")
  substr(gsub("[\\r\\n]+"," ", msg), 1, 400)
}

lk_gatekeeper <- function(root, site_path) {
  started <- lk_now_utc()
  stamp <- format(Sys.time(), "%Y%m%dT%H%M%SZ", tz = "UTC")
  site <- NULL; ver <- NULL; cfg <- NULL; dq_rel <- NULL; stage <- "site"
  lk_env$fault <- NULL
  lk_env$cur_step <- NULL
  out_dir <- NULL
  result <- tryCatch({
    site <- lk_read_kv(site_path, "site.cfg")
    out_dir <- lk_get(site, "output_dir")
    if (is.null(out_dir) || !nzchar(out_dir)) lk_stop("site", "site.cfg has no output_dir")
    if (!dir.exists(out_dir)) dir.create(out_dir, recursive = TRUE)
    fi <- lk_get(site, "fault_injection", "none")
    if (fi != "none") lk_env$fault <- fi
    if (interactive()) lk_stop("site", "the gatekeeper runs in batch only: Rscript r/run_gatekeeper.R site.cfg")
    lk_step("batch mode")

    stage <- "verify"
    ver <- lk_verify_package(root, lk_get(site, "expected_lock_sha256"))
    lk_step("package verified")

    stage <- "config"
    cfg <- lk_read_kv(file.path(root, "config", "study.cfg"), "study.cfg")
    design <- tolower(lk_get(cfg, "design", ""))
    keys <- file.path(root, "designs", paste0(design, ".keys"))
    if (!file.exists(keys)) lk_stop("config", paste0("design ", design, " is not in this package"))
    lk_validate_cfg(cfg, keys)
    for (f in c("lk_data.R", "lk_release.R", file.path("designs", paste0(design, ".R"))))
      sys.source(file.path(root, "r", f), envir = globalenv())
    k <- max(lk_int(cfg$min_cell), suppressWarnings(as.integer(lk_get(site, "min_cell", "0"))), na.rm = TRUE)
    lk_step("config validated")

    stage <- "inputs"
    model <- toupper(lk_get(site, "data_model", ""))
    if (!model %in% c("NHIRD", "OMOP")) lk_stop("site", "site.cfg data_model must be NHIRD or OMOP")
    rules <- lk_read_rules(file.path(root, "dq", paste0(tolower(model), "_rules.csv")))
    lk_fault("inputs")
    raw <- lk_load_inputs(site, rules)
    lk_step("inputs loaded")

    stage <- "dq"
    lk_fault("dq")
    dq <- lk_dq(raw, rules, cfg$data_end, lk_num(cfg$dq.fail_pct))
    dq_rel <- lk_release_dq(dq, k)
    lk_step("data quality checked")
    if (dq$overall == "FAIL") lk_stop("dq", "data quality checks failed; see dq_report.json")

    stage <- "adapter"
    lk_fault("adapter")
    sets <- lk_codesets(cfg)
    L <- if (model == "NHIRD") lk_layer_nhird(raw, sets) else lk_layer_omop(raw, sets)
    rm(raw); invisible(gc())
    lk_step("analytic layer built")

    stage <- "analysis"
    res <- get(paste0("lk_design_", design))(cfg, L)
    lk_step("analysis complete")

    stage <- "release"
    lk_fault("release")
    rel <- lk_release(res, k)
    dq_rel <- lk_release_dq(dq,k,c(res$attrition$n,unlist(res$counts)))
    lk_step("release filter applied")
    list(ok = TRUE, rel = rel, k = k, model = model)
  }, error = function(e) {
    st <- if (inherits(e, "lk_error")) attr(e, "stage") else if (stage == "analysis" && !is.null(lk_env$cur_step)) lk_env$cur_step else stage
    message("Local diagnostic (do not export batch log): ", conditionMessage(e))
    if (st == "release") dq_rel <<- NULL
    list(ok = FALSE, stage = st, msg = lk_sanitize(st, conditionMessage(e)), cls = "processing_error")
  })

  if (is.null(out_dir) || !nzchar(out_dir)) out_dir <- getwd()
  lock_id <- if (!is.null(ver)) ver$lock$lock_id else "unverified"
  run_dir <- file.path(out_dir, paste0(lock_id, "_", stamp, "_R"))
  dir.create(run_dir, recursive = TRUE, showWarnings = FALSE)
  sw <- paste0(R.version.string, "; survival ", as.character(utils::packageVersion("survival")))
  if (isTRUE(result$ok)) {
    rel <- result$rel
    meta <- list(kind = "study-lockin-result", format = 1L, lock_id = lock_id,
                 lock_sha256 = ver$lock_sha256, study_id = cfg$study_id, version = cfg$version,
                 design = cfg$design, site_id = lk_get(site, "site_id", ""), data_model = result$model,
                 language = "R", software = sw, library_version = LK_LIB_VERSION, created_utc = lk_now_utc(),
                 disclosure_review = "required", min_cell = result$k, smd_threshold = lk_num(cfg$smd_threshold), suppressed_cells = rel$suppressed_cells,
                 exposure = cfg$exposure.label, comparator = cfg$comparator.label, outcome = cfg$outcome.label)
    lk_write_json(c(meta, list(counts = rel$counts, summary = rel$summary, attrition = rel$attrition,
      estimates = rel$estimates, outcomes = rel$outcomes, baseline = rel$baseline, km = rel$km,
      ps_hist = rel$ps_hist)), file.path(run_dir, "result_set.json"))
  } else {
    lk_write_json(list(kind = "study-lockin-failure", format = 1L, lock_id = lock_id,
      study_id = if (!is.null(cfg)) cfg$study_id else "", site_id = if (!is.null(site)) lk_get(site, "site_id", "") else "",
      language = "R", software = sw, library_version = LK_LIB_VERSION, created_utc = lk_now_utc(),
      stage = result$stage, error_class = result$cls, message = result$msg,
      disclosure_review = "required", note = "No results were produced; local review required before sharing."),
      file.path(run_dir, "failure_report.json"))
  }
  if (!is.null(dq_rel)) {
    lk_write_json(list(kind = "study-lockin-dq", format = 1L, lock_id = lock_id,
      data_model = toupper(lk_get(site, "data_model", "")), site_id = lk_get(site, "site_id", ""),
      language = "R", created_utc = lk_now_utc(), disclosure_review = "required", count_unit = "Source records/rows; table and exists checks are structural flags, not patient counts", overall = dq_rel$overall,
      fail_pct = if (!is.null(cfg)) lk_num(cfg$dq.fail_pct) else NA, min_cell = if (isTRUE(result$ok)) result$k else NA,
      suppressed_cells = dq_rel$suppressed_cells, rules = dq_rel$rules),
      file.path(run_dir, "dq_report.json"))
  }
  params <- if (!is.null(cfg)) cfg[order(names(cfg))] else list()
  lk_write_json(list(kind = "study-lockin-execution-log", format = 1L, lock_id = lock_id,
    lock_sha256 = if (!is.null(ver)) ver$lock_sha256 else NA, manifest_sha256 = if (!is.null(ver)) ver$manifest_sha256 else NA,
    config_sha256 = if (!is.null(ver)) ver$config_sha256 else NA, files_verified = if (!is.null(ver)) ver$n_files else 0L,
    site_id = if (!is.null(site)) lk_get(site, "site_id", "") else "", data_model = if (!is.null(site)) lk_get(site, "data_model", "") else "",
    language = "R", software = sw, library_version = LK_LIB_VERSION, started_utc = started, finished_utc = lk_now_utc(),
    disclosure_review = "required", status = if (isTRUE(result$ok)) "success" else "failure", fault_injection = if (is.null(lk_env$fault)) "none" else lk_env$fault,
    steps = lk_env$steps, parameters = params), file.path(run_dir, "execution_log.json"))
  invisible(list(ok = isTRUE(result$ok), dir = run_dir))
}
