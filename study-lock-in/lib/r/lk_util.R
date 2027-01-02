# Study Lock-in - R library: utilities
# Frozen code. Reads parameters only from study.cfg / site.cfg.
# Depends on base R, stats and survival (a recommended package shipped with R).

LK_LIB_VERSION <- "1.0.2"

lk_env <- new.env(parent = emptyenv())
lk_env$steps <- list()
lk_env$notes <- character(0)

lk_now_utc <- function() format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")

# Self-test: site.cfg fault_injection = <step> makes that step fail with a
# genuine R error, to confirm that a failure releases nothing but a report.
lk_fault <- function(step) {
  lk_env$cur_step <- step
  if (identical(lk_env$fault, step)) get("lk_fault_injected_at_this_step")
}

lk_stop <- function(stage, msg) {
  e <- simpleError(msg)
  class(e) <- c("lk_error", class(e))
  attr(e, "stage") <- stage
  stop(e)
}

# ---- key = value files (study.cfg, site.cfg) -------------------------------
lk_read_kv <- function(path, what = "config") {
  if (!file.exists(path)) lk_stop("config", paste0(what, " file not found: ", basename(path)))
  raw <- readLines(path, warn = FALSE, encoding = "UTF-8")
  raw <- sub("\r$", "", raw)
  out <- list()
  for (i in seq_along(raw)) {
    ln <- trimws(raw[i])
    if (ln == "" || substr(ln, 1, 1) == "#") next
    eq <- regexpr("=", ln, fixed = TRUE)
    if (eq < 2) lk_stop("config", sprintf("%s line %d is not key = value", what, i))
    k <- tolower(trimws(substr(ln, 1, eq - 1)))
    v <- trimws(substr(ln, eq + 1, nchar(ln)))
    if (!is.null(out[[k]])) lk_stop("config", sprintf("%s key %s appears twice", what, k))
    out[[k]] <- v
  }
  out
}

lk_get <- function(cfg, key, default = NULL) {
  v <- cfg[[tolower(key)]]
  if (is.null(v)) default else v
}
lk_words <- function(x) {
  if (is.null(x) || is.na(x) || trimws(x) == "") return(character(0))
  strsplit(trimws(x), "[[:space:]]+")[[1]]
}
lk_codes <- function(x) toupper(gsub("[.[:space:]]", "", lk_words(x)))
lk_int <- function(x) as.integer(x)
lk_num <- function(x) as.numeric(x)
lk_window <- function(x) { w <- as.integer(lk_words(x)); w[1:2] }
lk_date <- function(x) as.Date(x, format = "%Y-%m-%d")

# ---- validate study.cfg against designs/<design>.keys ----------------------
lk_validate_cfg <- function(cfg, keys_path) {
  spec <- readLines(keys_path, warn = FALSE)
  spec <- spec[!grepl("^#", spec) & nzchar(trimws(spec))]
  parts <- strsplit(spec, "|", fixed = TRUE)
  keys <- vapply(parts, `[`, "", 1)
  types <- vapply(parts, `[`, "", 2)
  fam <- grepl("<x>", keys, fixed = TRUE)
  check_type <- function(k, v, t) {
    bad <- function() lk_stop("config", sprintf("key %s: value does not match type %s", k, t))
    if (t == "int") { if (!grepl("^-?[0-9]+$", v)) bad() }
    else if (t == "num") { if (is.na(suppressWarnings(as.numeric(v)))) bad() }
    else if (t == "date") { if (!grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", v) || is.na(lk_date(v))) bad() }
    else if (t == "id") { if (!grepl("^[A-Za-z0-9._-]+$", v)) bad() }
    else if (t == "yesno") { if (!v %in% c("yes", "no")) bad() }
    else if (t == "window") { if (!grepl("^-?[0-9]+[[:space:]]+-?[0-9]+$", v)) bad()
      w <- lk_window(v); if (w[1] > w[2]) bad() }
    else if (t == "codes") { if (nzchar(v) && !grepl("^[A-Za-z0-9. -]+$", v)) bad() }
    else if (t == "list") { if (nzchar(v) && !grepl("^[A-Za-z0-9_ ]+$", v)) bad() }
    else if (substr(t, 1, 5) == "enum:") {
      if (!v %in% strsplit(substr(t, 6, nchar(t)), ",")[[1]]) bad()
    }
  }
  for (i in which(!fam)) {
    v <- cfg[[keys[i]]]
    if (is.null(v)) lk_stop("config", sprintf("required key %s is missing", keys[i]))
    if (!(types[i] %in% c("text", "codes", "list")) && !nzchar(v))
      lk_stop("config", sprintf("key %s is empty", keys[i]))
    if (nzchar(v)) check_type(keys[i], v, types[i])
  }
  families <- list(excl = "exclusions", cov = "covariates")
  known <- keys[!fam]
  for (f in names(families)) {
    members <- lk_words(cfg[[families[[f]]]])
    fk <- keys[fam & startsWith(keys, paste0(f, "."))]
    ft <- types[fam & startsWith(keys, paste0(f, "."))]
    for (m in members) {
      if (!grepl("^[a-z][a-z0-9_]{0,15}$", m)) lk_stop("config", sprintf("name %s in %s is not a lower-case identifier of up to 16 characters", m, families[[f]]))
      for (j in seq_along(fk)) {
        k <- sub("<x>", m, fk[j], fixed = TRUE)
        known <- c(known, k)
        v <- cfg[[k]]
        if (!is.null(v) && nzchar(v)) check_type(k, v, ft[j])
      }
      if (f == "excl") {
        if (is.null(cfg[[paste0("excl.", m, ".window")]])) lk_stop("config", sprintf("excl.%s.window is missing", m))
        if (length(c(lk_codes(cfg[[paste0("excl.", m, ".dx")]]), lk_codes(cfg[[paste0("excl.", m, ".dx9")]]))) == 0)
          lk_stop("config", sprintf("exclusion %s has no codes", m))
      } else {
        ty <- cfg[[paste0("cov.", m, ".type")]]
        if (is.null(ty)) lk_stop("config", sprintf("cov.%s.type is missing", m))
        if (ty %in% c("dx", "drug", "n_op_visits", "n_ip_admissions", "any_ip_admission") && is.null(cfg[[paste0("cov.", m, ".window")]]))
          lk_stop("config", sprintf("cov.%s.window is missing", m))
        if (ty == "dx" && length(c(lk_codes(cfg[[paste0("cov.", m, ".dx")]]), lk_codes(cfg[[paste0("cov.", m, ".dx9")]]))) == 0)
          lk_stop("config", sprintf("covariate %s has no diagnosis codes", m))
        if (ty == "drug" && length(c(lk_codes(cfg[[paste0("cov.", m, ".nhi")]]), lk_codes(cfg[[paste0("cov.", m, ".atc")]]))) == 0)
          lk_stop("config", sprintf("covariate %s has no drug codes", m))
      }
    }
  }
  extra <- setdiff(names(cfg), known)
  if (length(extra)) lk_stop("config", sprintf("unknown key %s", extra[1]))
  for (m in lk_words(cfg$estimands)) if (!m %in% c("ITT", "PP")) lk_stop("config", "estimands must be ITT and/or PP")
  for (m in lk_words(cfg[["ps.methods"]])) if (!m %in% c("match", "iptw")) lk_stop("config", "ps.methods must be match and/or iptw")
  if (lk_date(cfg$study_start) > lk_date(cfg$study_end)) lk_stop("config", "study_start is after study_end")
  if (lk_date(cfg$study_end) > lk_date(cfg$data_end)) lk_stop("config", "study_end is after data_end")
  if (lk_int(cfg$min_cell) < 1) lk_stop("config", "min_cell must be at least 1")
  v <- trimws(cfg$smd_threshold)
  n <- suppressWarnings(as.numeric(v))
  if (!grepl("^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$", v) ||
      !is.finite(n) || n < 0) lk_stop("config", "smd_threshold must be a finite non-negative number")
  invisible(TRUE)
}

# ---- SHA-256 of a file ------------------------------------------------------
# tools::sha256sum exists from R 4.5.0. Older R falls back to the digest or
# openssl package when installed, and otherwise to the pure-R implementation
# below (FIPS 180-4, 16-bit halves so no integer overflow).
lk_sha256_file <- function(path) {
  if (exists("sha256sum", envir = asNamespace("tools"), inherits = FALSE))
    return(unname(tolower(tools::sha256sum(path))))
  if (requireNamespace("digest", quietly = TRUE))
    return(digest::digest(file = path, algo = "sha256"))
  if (requireNamespace("openssl", quietly = TRUE)) {
    con <- file(path, "rb"); on.exit(close(con))
    return(as.character(openssl::sha256(con)))
  }
  lk_sha256_pure(readBin(path, "raw", file.info(path)$size))
}

lk_sha256_pure <- function(bytes) {
  K <- c(0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
         0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
         0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
         0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
         0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
         0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
         0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
         0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2)
  H <- c(0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19)
  M <- 4294967296
  bx <- function(a, b) { ah <- a %/% 65536; al <- a %% 65536; bh <- b %/% 65536; bl <- b %% 65536
    bitwXor(ah, bh) * 65536 + bitwXor(al, bl) }
  ba <- function(a, b) { ah <- a %/% 65536; al <- a %% 65536; bh <- b %/% 65536; bl <- b %% 65536
    bitwAnd(ah, bh) * 65536 + bitwAnd(al, bl) }
  rotr <- function(x, n) (x %/% 2^n) + (x %% 2^n) * 2^(32 - n)
  shr <- function(x, n) x %/% 2^n
  n <- length(bytes)
  b <- c(as.integer(bytes), 128L, rep(0L, (55 - n) %% 64))
  bits <- n * 8
  lenb <- integer(8); for (i in 8:1) { lenb[i] <- bits %% 256; bits <- bits %/% 256 }
  b <- c(b, lenb)
  for (blk in seq(0, length(b) - 1, by = 64)) {
    w <- numeric(64)
    for (t in 0:15) { o <- blk + 4 * t; w[t + 1] <- ((b[o + 1] * 256 + b[o + 2]) * 256 + b[o + 3]) * 256 + b[o + 4] }
    for (t in 17:64) {
      s0 <- bx(bx(rotr(w[t - 15], 7), rotr(w[t - 15], 18)), shr(w[t - 15], 3))
      s1 <- bx(bx(rotr(w[t - 2], 17), rotr(w[t - 2], 19)), shr(w[t - 2], 10))
      w[t] <- (w[t - 16] + s0 + w[t - 7] + s1) %% M
    }
    a <- H[1]; bb <- H[2]; cc <- H[3]; d <- H[4]; e <- H[5]; f <- H[6]; g <- H[7]; h <- H[8]
    for (t in 1:64) {
      S1 <- bx(bx(rotr(e, 6), rotr(e, 11)), rotr(e, 25))
      ch <- bx(ba(e, f), ba(M - 1 - e, g))
      t1 <- (h + S1 + ch + K[t] + w[t]) %% M
      S0 <- bx(bx(rotr(a, 2), rotr(a, 13)), rotr(a, 22))
      mj <- bx(bx(ba(a, bb), ba(a, cc)), ba(bb, cc))
      t2 <- (S0 + mj) %% M
      h <- g; g <- f; f <- e; e <- (d + t1) %% M; d <- cc; cc <- bb; bb <- a; a <- (t1 + t2) %% M
    }
    H <- (H + c(a, bb, cc, d, e, f, g, h)) %% M
  }
  paste(sprintf("%08x", H), collapse = "")
}

# ---- JSON writer (no package needed) ---------------------------------------
lk_json_str <- function(s) {
  s <- gsub("\\\\", "\\\\\\\\", s)
  s <- gsub("\"", "\\\\\"", s)
  s <- gsub("\n", "\\\\n", s); s <- gsub("\r", "\\\\r", s); s <- gsub("\t", "\\\\t", s)
  paste0("\"", s, "\"")
}
lk_json_val <- function(v) {
  if (is.null(v) || length(v) == 0) return("null")
  if (is.factor(v)) v <- as.character(v)
  if (inherits(v, "Date")) v <- format(v, "%Y-%m-%d")
  if (is.logical(v)) return(ifelse(is.na(v), "null", ifelse(v, "true", "false")))
  if (is.numeric(v)) {
    if (is.na(v) || !is.finite(v)) return("null")
    if (v == round(v) && abs(v) < 1e15) return(format(v, scientific = FALSE))
    return(formatC(signif(v, 10), digits = 10, format = "g"))
  }
  if (is.na(v)) return("null")
  lk_json_str(as.character(v))
}
lk_json <- function(x, ind = "") {
  ind2 <- paste0(ind, "  ")
  if (is.data.frame(x)) {
    if (nrow(x) == 0) return("[]")
    rows <- vapply(seq_len(nrow(x)), function(i) {
      fields <- vapply(names(x), function(n) paste0(lk_json_str(n), ": ", lk_json_val(x[[n]][i])), "")
      paste0(ind2, "{", paste(fields, collapse = ", "), "}")
    }, "")
    return(paste0("[\n", paste(rows, collapse = ",\n"), "\n", ind, "]"))
  }
  if (is.list(x)) {
    if (length(x) == 0) return(if (is.null(names(x))) "[]" else "{}")
    if (is.null(names(x))) {
      return(paste0("[", paste(vapply(x, lk_json, "", ind = ind2), collapse = ", "), "]"))
    }
    items <- vapply(names(x), function(n) paste0(ind2, lk_json_str(n), ": ", lk_json(x[[n]], ind2)), "")
    return(paste0("{\n", paste(items, collapse = ",\n"), "\n", ind, "}"))
  }
  if (length(x) > 1) return(paste0("[", paste(vapply(x, lk_json_val, ""), collapse = ", "), "]"))
  lk_json_val(x)
}
lk_write_json <- function(x, path) {
  con <- file(path, open = "wb")
  writeBin(charToRaw(enc2utf8(paste0(lk_json(x), "\n"))), con)
  close(con)
}

# ---- step log -----------------------------------------------------------------
lk_step <- function(name, status = "ok") {
  lk_env$steps[[length(lk_env$steps) + 1]] <- list(step = name, status = status, at_utc = lk_now_utc())
  if (interactive()) message("[lockin] ", name, " ", status)
}

# ---- code matching -------------------------------------------------------------
# A diagnosis code matches a set when one of the set's codes is a prefix of it.
lk_prefix_match <- function(codes, prefixes) {
  out <- rep(FALSE, length(codes))
  if (length(prefixes) == 0 || length(codes) == 0) return(out)
  for (L in sort(unique(nchar(prefixes)))) {
    p <- prefixes[nchar(prefixes) == L]
    out <- out | (substr(codes, 1, L) %in% p)
  }
  out
}

# Dates in NHIRD claims: YYYYMMDD, YYYY-MM-DD or YYYY/MM/DD as text.
lk_parse_date <- function(x) {
  x <- gsub("[-/ ]", "", as.character(x))
  out <- as.Date(rep(NA_character_, length(x)))
  ok <- !is.na(x) & grepl("^[0-9]{8}$", x)
  out[ok] <- as.Date(x[ok], format = "%Y%m%d")
  out
}
lk_parse_ym <- function(x) {
  x <- gsub("[-/ ]", "", as.character(x))
  out <- as.Date(rep(NA_character_, length(x)))
  ok <- !is.na(x) & grepl("^[0-9]{6}$", x)
  out[ok] <- as.Date(paste0(x[ok], "01"), format = "%Y%m%d")
  out
}
lk_month_end <- function(d) {
  y <- as.integer(format(d, "%Y")); m <- as.integer(format(d, "%m"))
  y2 <- ifelse(m == 12, y + 1L, y); m2 <- ifelse(m == 12, 1L, m + 1L)
  as.Date(sprintf("%04d-%02d-01", y2, m2)) - 1
}

lk_read_csv_glob <- function(pattern, what) {
  files <- Sys.glob(pattern)
  if (length(files) == 0) lk_stop("adapter", paste0("no input file for ", what))
  do.call(rbind, lapply(files, function(f)
    utils::read.csv(f, colClasses = "character", na.strings = c("", "NA"), check.names = FALSE)))
}
