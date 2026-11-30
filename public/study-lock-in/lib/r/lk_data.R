# Study Lock-in - R library: input loading, data quality checks, adapters
# Every design reads one analytic layer, whatever the source data model:
#   person(pid, birth_year, sex, obs_start, obs_end, death_date, death_cause)
#   dx(pid, date, code, vocab, setting, primary)   setting I/O, vocab 10/9
#   rx(pid, date, code, days)
#   visit(pid, date, setting)
# A new data model needs one new adapter; the designs do not change.

lk_read_rules <- function(path) {
  ln <- readLines(path, warn = FALSE)
  ln <- ln[!grepl("^#", ln) & nzchar(ln)]
  utils::read.csv(text = paste(ln, collapse = "\n"), colClasses = "character", na.strings = character(0))
}

# Load every table the rules name; rename legacy-layout fields to the current
# names when only the legacy name is present.
lk_load_inputs <- function(site, rules) {
  raw <- list(); aliased <- character(0); configured <- character(0)
  for (role in unique(rules$role)) {
    p <- site[[paste0("r.", role)]]
    if (is.null(p) || !nzchar(p)) { raw[role] <- list(NULL); next }
    configured <- c(configured, role)
    files <- Sys.glob(p)
    if (length(files) == 0) { raw[role] <- list(NULL); next }
    # only the columns the rules name (current and legacy names) are read
    want <- unique(c(rules$field[rules$role == role], rules$alias[rules$role == role],
                     rules$param[rules$role == role & rules$check == "order"]))
    want <- want[nzchar(want)]
    rd <- function(f) {
      hd <- names(utils::read.csv(f, nrows = 1, colClasses = "character", check.names = FALSE))
      keep <- hd[hd %in% want]
      if (requireNamespace("data.table", quietly = TRUE)) {
        x <- data.table::fread(f, select = keep, colClasses = "character", na.strings = NULL, showProgress = FALSE)
        return(as.data.frame(x, stringsAsFactors = FALSE))
      }
      cc <- ifelse(hd %in% keep, "character", "NULL")
      utils::read.csv(f, colClasses = cc, na.strings = character(0), check.names = FALSE)
    }
    d <- do.call(rbind, lapply(files, rd))
    for (cn in names(d)) d[[cn]][is.na(d[[cn]])] <- ""
    rr <- rules[rules$role == role & nzchar(rules$alias), ]
    for (i in seq_len(nrow(rr))) {
      if (!rr$field[i] %in% names(d) && rr$alias[i] %in% names(d)) {
        names(d)[names(d) == rr$alias[i]] <- rr$field[i]
        aliased <- c(aliased, paste0(role, ".", rr$alias[i], "->", rr$field[i]))
      }
    }
    raw[[role]] <- d
  }
  attr(raw, "aliased") <- unique(aliased)
  attr(raw, "configured") <- configured
  raw
}

lk_blank <- function(x) is.na(x) | trimws(x) == ""

lk_dq <- function(raw, rules, data_end, fail_pct) {
  de <- lk_date(data_end)
  tok <- function(p) {
    p <- sub("DATA_END_YEAR", format(de, "%Y"), p, fixed = TRUE)
    sub("DATA_END", format(de, "%Y-%m-%d"), p, fixed = TRUE)
  }
  res <- vector("list", nrow(rules))
  for (i in seq_len(nrow(rules))) {
    r <- rules[i, ]
    d <- raw[[r$role]]
    nchk <- 0; nfail <- 0; skip <- FALSE
    # A table the site does not hold (optional files left out of site.cfg) is
    # skipped; every other check on a missing table is skipped too, because
    # the table rule already reports it.
    if (r$check == "table" && !(r$role %in% attr(raw, "configured"))) {
      skip <- TRUE
    } else if (r$check == "table") {
      nchk <- if (is.null(d)) 0 else nrow(d)
      nfail <- if (is.null(d) || nrow(d) == 0) 1 else 0
    } else if (is.null(d)) {
      skip <- TRUE
    } else if (!(r$field %in% names(d))) {
      if (r$check == "exists") { nchk <- nrow(d); nfail <- 1 } else skip <- TRUE
    } else {
      x <- d[[r$field]]
      nb <- !lk_blank(x)
      xs <- trimws(x)
      if (r$check == "exists") { nchk <- nrow(d) }
      else if (r$check == "notnull") { nchk <- length(x); nfail <- sum(!nb) }
      else if (r$check == "maxlen") { nchk <- sum(nb); nfail <- sum(nchar(xs[nb]) > as.integer(r$param)) }
      else if (r$check == "date") { nchk <- sum(nb); nfail <- sum(is.na(lk_parse_date(xs[nb]))) }
      else if (r$check == "daterange") {
        dd <- lk_parse_date(xs[nb]); dd <- dd[!is.na(dd)]
        lim <- lk_date(strsplit(tok(r$param), "|", fixed = TRUE)[[1]])
        nchk <- length(dd); nfail <- sum(dd < lim[1] | dd > lim[2])
      }
      else if (r$check == "ym") {
        v <- gsub("[-/ ]", "", xs[nb])
        ok <- grepl("^[0-9]{6}$", v) & as.integer(substr(v, 5, 6)) %in% 1:12
        nchk <- sum(nb); nfail <- sum(!ok)
      }
      else if (r$check %in% c("intrange", "numrange")) {
        lim <- as.numeric(strsplit(tok(r$param), "|", fixed = TRUE)[[1]])
        v <- suppressWarnings(as.numeric(xs[nb]))
        bad <- is.na(v) | v < lim[1] | v > lim[2]
        if (r$check == "intrange") bad <- bad | (!is.na(v) & v != round(v))
        nchk <- sum(nb); nfail <- sum(bad)
      }
      else if (r$check == "codebook") {
        nchk <- sum(nb); nfail <- sum(!(xs[nb] %in% strsplit(r$param, "|", fixed = TRUE)[[1]]))
      }
      else if (r$check == "order") {
        a <- lk_parse_date(xs); b <- lk_parse_date(trimws(d[[r$param]]))
        ok <- !is.na(a) & !is.na(b)
        nchk <- sum(ok); nfail <- sum(a[ok] < b[ok])
      }
      else lk_stop("dq", paste0("unknown check type in rule ", r$rule_id))
    }
    pct <- if (nchk > 0) round(100 * nfail / nchk, 4) else if (nfail > 0) 100 else 0
    status <- if (skip) "SKIP" else if (nfail == 0) "PASS" else if (r$severity == "error" &&
      (r$check %in% c("table", "exists") || pct > fail_pct)) "FAIL" else "WARN"
    res[[i]] <- data.frame(rule_id = r$rule_id, table = r$table, field = r$field, check = r$check,
      severity = r$severity, n_checked = nchk, n_fail = nfail, pct_fail = pct, status = status,
      stringsAsFactors = FALSE)
  }
  out <- do.call(rbind, res)
  overall <- if (any(out$status == "FAIL")) "FAIL" else if (any(out$status == "WARN")) "WARN" else "PASS"
  list(rules = out, overall = overall)
}

# ---- code sets from study.cfg -----------------------------------------------
lk_codesets <- function(cfg) {
  mk <- function(prefix) list(
    dx = lk_codes(lk_get(cfg, paste0(prefix, ".dx"), "")),
    dx9 = lk_codes(lk_get(cfg, paste0(prefix, ".dx9"), "")),
    atc = lk_codes(lk_get(cfg, paste0(prefix, ".atc"), "")),
    nhi = lk_codes(lk_get(cfg, paste0(prefix, ".nhi"), "")))
  sets <- list(indication = mk("indication"), exposure = mk("exposure"), comparator = mk("comparator"),
               outcome = mk("outcome"))
  for (x in lk_words(cfg$exclusions)) sets[[paste0("excl.", x)]] <- mk(paste0("excl.", x))
  for (x in lk_words(cfg$covariates)) sets[[paste0("cov.", x)]] <- mk(paste0("cov.", x))
  sets
}

# ---- NHIRD adapter ------------------------------------------------------------
lk_layer_nhird <- function(raw, sets) {
  for (s in names(sets)) sets[[s]]$drug <- sets[[s]]$nhi
  drug_codes <- unique(unlist(lapply(sets, `[[`, "drug")))
  arm_codes <- unique(c(sets$exposure$drug, sets$comparator$drug))
  dxp <- unique(unlist(lapply(sets, function(s) c(s$dx, s$dx9))))
  num <- function(x) suppressWarnings(as.numeric(x))
  key <- function(d) paste(trimws(d$FEE_YM), trimws(d$APPL_TYPE), trimws(d$APPL_DATE), trimws(d$CASE_TYPE),
                           trimws(d$SEQ_NO), trimws(d$HOSP_ID), sep = "|")
  pick_rx <- function(ord, vis, day_field, date_field = "FUNC_DATE", setting = "O") {
    if (is.null(ord) || is.null(vis)) return(NULL)
    ord$code <- toupper(trimws(ord$ORDER_CODE))
    ord <- ord[ord$code %in% drug_codes, , drop = FALSE]
    if (nrow(ord) == 0) return(NULL)
    ord$k <- key(ord)
    v <- data.frame(k = key(vis), pid = trimws(vis$ID), date = lk_parse_date(vis[[date_field]]),
                    vdays = if (setting == "O") num(vis$DRUG_DAYS) else rep(1, nrow(vis)), stringsAsFactors = FALSE)
    v <- v[!duplicated(v$k), ]
    m <- merge(ord[, c("k", "code", if (!is.null(day_field)) day_field), drop = FALSE], v, by = "k")
    od <- if (!is.null(day_field)) num(m[[day_field]]) else rep(NA_real_, nrow(m))
    days <- ifelse(!is.na(od) & od > 0, od, ifelse(!is.na(m$vdays) & m$vdays > 0, m$vdays, 1))
    data.frame(pid = m$pid, date = m$date, code = m$code, days = days, setting = setting, stringsAsFactors = FALSE)
  }
  # outpatient and pharmacy dispensing (setting O); inpatient orders (setting I)
  # dated by the admission, which reveal earlier use but never start an index
  rx <- rbind(pick_rx(raw$oo, raw$cd, "ORDER_DRUG_DAY"), pick_rx(raw$go, raw$gd, NULL),
              pick_rx(raw$do, raw$dd, NULL, "IN_DATE", "I"))
  if (is.null(rx)) rx <- data.frame(pid = character(0), date = as.Date(character(0)), code = character(0), days = numeric(0), setting = character(0))
  rx <- rx[!is.na(rx$date) & nzchar(rx$pid), ]
  rx <- rx[order(rx$pid, rx$date, rx$code, rx$setting, -rx$days, method = "radix"), ]
  rx <- rx[!duplicated(rx[, c("pid", "date", "code", "setting")]), ]
  cand <- sort(unique(rx$pid[rx$code %in% arm_codes]))
  rx <- rx[rx$pid %in% cand, ]

  dx_from <- function(d, date_field, fields, setting) {
    d <- d[trimws(d$ID) %in% cand, , drop = FALSE]
    dt <- lk_parse_date(d[[date_field]])
    out <- lapply(seq_along(fields), function(j) {
      cd <- toupper(gsub("[. ]", "", d[[fields[j]]]))
      data.frame(pid = trimws(d$ID), date = dt, code = cd, setting = setting,
                 primary = as.integer(j == 1), stringsAsFactors = FALSE)
    })
    out <- do.call(rbind, out)
    out[!is.na(out$date) & !is.na(out$code) & nzchar(out$code) & lk_prefix_match(out$code, dxp), ]
  }
  dx <- rbind(dx_from(raw$cd, "FUNC_DATE", c("ICD9CM_CODE", "ICD9CM_CODE1", "ICD9CM_CODE2"), "O"),
              dx_from(raw$dd, "IN_DATE", c("ICD9CM_CODE", "ICD9CM_CODE1", "ICD9CM_CODE2", "ICD9CM_CODE3", "ICD9CM_CODE4"), "I"))
  dx$vocab <- ifelse(dx$date >= as.Date("2016-01-01"), 10L, 9L)

  vo <- raw$cd[trimws(raw$cd$ID) %in% cand, ]
  vi <- raw$dd[trimws(raw$dd$ID) %in% cand, ]
  visit <- rbind(data.frame(pid = trimws(vo$ID), date = lk_parse_date(vo$FUNC_DATE), setting = "O", stringsAsFactors = FALSE),
                 data.frame(pid = trimws(vi$ID), date = lk_parse_date(vi$IN_DATE), setting = "I", stringsAsFactors = FALSE))
  visit <- visit[!is.na(visit$date), ]
  visit <- visit[!duplicated(visit), ]

  en <- raw$enrol[trimws(raw$enrol$ID) %in% cand, ]
  en$pid <- trimws(en$ID)
  en$ym <- lk_parse_ym(en$PREM_YM)
  en$by <- suppressWarnings(as.integer(trimws(en$ID_BIRTH_Y)))
  en$sx <- trimws(en$ID_S)
  en <- en[!is.na(en$ym), ]
  per <- data.frame(pid = cand, stringsAsFactors = FALSE)
  if (nrow(en)) {
    agg <- function(f) { r <- tapply(seq_len(nrow(en)), en$pid, f); data.frame(pid = names(r), v = unlist(r), stringsAsFactors = FALSE) }
    b <- agg(function(ix) { v <- en$by[ix]; v <- v[!is.na(v)]; if (length(v)) min(v) else NA_integer_ })
    s <- agg(function(ix) { last <- ix[en$ym[ix] == max(en$ym[ix])]; v <- en$sx[last]; v <- v[v %in% c("1", "2")]
                            if (length(v)) as.integer(min(v)) else 9L })
    o1 <- agg(function(ix) as.numeric(min(en$ym[ix])))
    o2 <- agg(function(ix) as.numeric(max(en$ym[ix])))
    per$birth_year <- b$v[match(per$pid, b$pid)]
    per$sex <- s$v[match(per$pid, s$pid)]
    per$obs_start <- as.Date(o1$v[match(per$pid, o1$pid)], origin = "1970-01-01")
    per$obs_end <- lk_month_end(as.Date(o2$v[match(per$pid, o2$pid)], origin = "1970-01-01"))
  } else { per$birth_year <- NA; per$sex <- NA; per$obs_start <- as.Date(NA); per$obs_end <- as.Date(NA) }
  de <- raw$death[trimws(raw$death$ID) %in% cand, ]
  de <- data.frame(pid = trimws(de$ID), d = lk_parse_date(de$D_DATE), cause = toupper(gsub("[. ]", "", de$ICD10)), stringsAsFactors = FALSE)
  de <- de[!is.na(de$d), ]
  de <- de[order(de$pid, de$d, de$cause), ]
  de <- de[!duplicated(de$pid), ]
  per$death_date <- de$d[match(per$pid, de$pid)]
  per$death_cause <- de$cause[match(per$pid, de$pid)]
  list(person = per, dx = dx, rx = rx, visit = visit, sets = sets)
}

# ---- OMOP CDM v5.4 adapter ----------------------------------------------------
lk_layer_omop <- function(raw, sets) {
  con <- raw$concept; anc <- raw$concept_ancestor
  atc_ids <- con$concept_id[con$vocabulary_id == "ATC"]
  atc_code <- toupper(con$concept_code[con$vocabulary_id == "ATC"])
  resolve <- function(pre) {
    if (length(pre) == 0) return(character(0))
    ids <- atc_ids[lk_prefix_match(atc_code, pre)]
    unique(c(ids, anc$descendant_concept_id[anc$ancestor_concept_id %in% ids]))
  }
  for (s in names(sets)) sets[[s]]$drug <- resolve(sets[[s]]$atc)
  arm_codes <- unique(c(sets$exposure$drug, sets$comparator$drug))
  dxp <- unique(unlist(lapply(sets, function(s) c(s$dx, s$dx9))))
  num <- function(x) suppressWarnings(as.numeric(x))
  de <- raw$drug_exposure
  sd <- lk_parse_date(de$drug_exposure_start_date)
  ed <- if ("drug_exposure_end_date" %in% names(de)) lk_parse_date(de$drug_exposure_end_date) else as.Date(rep(NA, nrow(de)))
  ds <- num(de$days_supply)
  days <- ifelse(!is.na(ds) & ds > 0, ds, ifelse(!is.na(ed) & ed >= sd, as.numeric(ed - sd) + 1, 1))
  rx <- data.frame(pid = trimws(de$person_id), date = sd, code = trimws(de$drug_concept_id), days = days, setting = "O", stringsAsFactors = FALSE)
  rx <- rx[!is.na(rx$date), ]
  cand <- sort(unique(rx$pid[rx$code %in% arm_codes]))
  rx <- rx[rx$pid %in% cand & rx$code %in% unique(unlist(lapply(sets, `[[`, "drug"))), ]
  rx <- rx[order(rx$pid, rx$date, rx$code, -rx$days, method = "radix"), ]
  rx <- rx[!duplicated(rx[, c("pid", "date", "code")]), ]

  vo <- raw$visit_occurrence
  vset <- ifelse(trimws(vo$visit_concept_id) %in% c("9201", "262"), "I", "O")
  co <- raw$condition_occurrence
  co <- co[trimws(co$person_id) %in% cand, ]
  code <- toupper(gsub("[. ]", "", co$condition_source_value))
  voc <- if ("condition_source_concept_id" %in% names(co))
    con$vocabulary_id[match(trimws(co$condition_source_concept_id), con$concept_id)] else rep(NA, nrow(co))
  dx <- data.frame(pid = trimws(co$person_id), date = lk_parse_date(co$condition_start_date), code = code,
                   setting = vset[match(trimws(co$visit_occurrence_id), trimws(vo$visit_occurrence_id))],
                   primary = as.integer(trimws(co$condition_status_concept_id) %in% "32902"),
                   vocab = ifelse(!is.na(voc) & voc == "ICD9CM", 9L, 10L), stringsAsFactors = FALSE)
  dx$setting[is.na(dx$setting)] <- "O"
  dx <- dx[!is.na(dx$date) & !is.na(dx$code) & nzchar(dx$code) & lk_prefix_match(dx$code, dxp), ]

  vc <- vo[trimws(vo$person_id) %in% cand, ]
  visit <- data.frame(pid = trimws(vc$person_id), date = lk_parse_date(vc$visit_start_date),
                      setting = ifelse(trimws(vc$visit_concept_id) %in% c("9201", "262"), "I", "O"), stringsAsFactors = FALSE)
  visit <- visit[!is.na(visit$date), ]
  visit <- visit[!duplicated(visit), ]

  pe <- raw$person
  per <- data.frame(pid = cand, stringsAsFactors = FALSE)
  ix <- match(per$pid, trimws(pe$person_id))
  per$birth_year <- suppressWarnings(as.integer(pe$year_of_birth[ix]))
  g <- trimws(pe$gender_concept_id[ix])
  per$sex <- ifelse(g %in% "8507", 1L, ifelse(g %in% "8532", 2L, 9L))
  op <- raw$observation_period
  op <- data.frame(pid = trimws(op$person_id), s = lk_parse_date(op$observation_period_start_date),
                   e = lk_parse_date(op$observation_period_end_date), stringsAsFactors = FALSE)
  op <- op[op$pid %in% cand & !is.na(op$s) & !is.na(op$e), ]
  s1 <- tapply(as.numeric(op$s), op$pid, min); e1 <- tapply(as.numeric(op$e), op$pid, max)
  per$obs_start <- as.Date(as.numeric(s1[per$pid]), origin = "1970-01-01")
  per$obs_end <- as.Date(as.numeric(e1[per$pid]), origin = "1970-01-01")
  dth <- raw$death
  dth <- data.frame(pid = trimws(dth$person_id), d = lk_parse_date(dth$death_date),
                    cause = if ("cause_source_value" %in% names(dth)) toupper(gsub("[. ]", "", dth$cause_source_value)) else NA_character_,
                    stringsAsFactors = FALSE)
  dth <- dth[!is.na(dth$d), ]
  dth <- dth[order(dth$pid, dth$d, dth$cause), ]
  dth <- dth[!duplicated(dth$pid), ]
  per$death_date <- dth$d[match(per$pid, dth$pid)]
  per$death_cause <- dth$cause[match(per$pid, dth$pid)]
  list(person = per, dx = dx, rx = rx, visit = visit, sets = sets)
}
