# Study Lock-in - R library: package verification
# The package is refused unless (1) LOCK.json hashes to the value registered
# for this study, (2) MANIFEST.sha256 hashes to the value LOCK.json records,
# (3) every file in the manifest is present with its recorded hash, (4) no
# unlisted file sits in a code or parameter folder, and (5) the protocol annex
# cites the hash of the configuration being run.

LK_SEALED_DIRS <- c("config", "protocol", "designs", "dq", "sas", "r")

lk_read_lock <- function(path) {
  ln <- readLines(path, warn = FALSE)
  m <- regmatches(ln, regexec('^[[:space:]]*"([a-z0-9_]+)"[[:space:]]*:[[:space:]]*"?([^",]*)"?,?[[:space:]]*$', ln))
  out <- list()
  for (x in m) if (length(x) == 3) out[[x[2]]] <- x[3]
  out
}

lk_verify_package <- function(root, expected) {
  fail <- function(msg) lk_stop("verify", msg)
  lock_path <- file.path(root, "LOCK.json")
  man_path <- file.path(root, "MANIFEST.sha256")
  if (!file.exists(lock_path)) fail("LOCK.json is missing")
  if (!file.exists(man_path)) fail("MANIFEST.sha256 is missing")
  expected <- tolower(trimws(if (is.null(expected)) "" else expected))
  if (!grepl("^[0-9a-f]{64}$", expected)) fail("site.cfg expected_lock_sha256 is not a SHA-256 value")
  lock_sha <- lk_sha256_file(lock_path)
  if (lock_sha != expected) fail(sprintf("LOCK.json SHA-256 %s does not match the registered lock %s", lock_sha, expected))
  lock <- lk_read_lock(lock_path)
  if (!identical(lock$kind, "study-lockin-lock")) fail("LOCK.json is not a Study Lock-in lock record")
  man_sha <- lk_sha256_file(man_path)
  if (!identical(man_sha, lock$manifest_sha256)) fail("MANIFEST.sha256 does not match the hash in LOCK.json")
  man <- readLines(man_path, warn = FALSE)
  man <- sub("\r$", "", man[nzchar(man)])
  hashes <- substr(man, 1, 64)
  paths <- substr(man, 67, nchar(man))
  if (any(!grepl("^[0-9a-f]{64}$", hashes)) || any(substr(man, 65, 66) != "  ")) fail("MANIFEST.sha256 is malformed")
  for (i in seq_along(paths)) {
    f <- file.path(root, paths[i])
    if (!file.exists(f)) fail(sprintf("file in the lock is missing: %s", paths[i]))
    h <- lk_sha256_file(f)
    if (h != hashes[i]) fail(sprintf("file changed since lock: %s (expected %s, found %s)", paths[i], hashes[i], h))
  }
  present <- unlist(lapply(LK_SEALED_DIRS, function(d) {
    if (!dir.exists(file.path(root, d))) return(character(0))
    file.path(d, list.files(file.path(root, d), recursive = TRUE, all.files = TRUE, no.. = TRUE))
  }))
  extra <- setdiff(present, paths)
  if (length(extra)) fail(sprintf("file not in the lock: %s", extra[1]))
  cfg_path <- file.path(root, "config", "study.cfg")
  cfg_sha <- lk_sha256_file(cfg_path)
  if (!identical(cfg_sha, lock$config_sha256)) fail("config/study.cfg does not match the hash in LOCK.json")
  if (!identical(lk_sha256_file(file.path(root, lock$protocol_file)), lock$protocol_sha256))
    fail("the protocol does not match the hash in LOCK.json")
  annex <- file.path(root, "protocol", "analysis_parameters.md")
  if (!file.exists(annex)) fail("protocol/analysis_parameters.md is missing")
  if (!any(grepl(paste0("config/study.cfg SHA-256: ", cfg_sha), readLines(annex, warn = FALSE), fixed = TRUE)))
    fail("the protocol annex does not cite the hash of config/study.cfg")
  list(lock = lock, lock_sha256 = lock_sha, manifest_sha256 = man_sha, config_sha256 = cfg_sha, n_files = length(paths))
}
