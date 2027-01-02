# Study Lock-in - R gatekeeper entry point. Batch only:
#   Rscript <package>/r/run_gatekeeper.R <path to site.cfg>
# Keep site.cfg outside the package folder. Results go to output_dir in site.cfg.
local({
  a <- commandArgs(trailingOnly = FALSE)
  f <- sub("^--file=", "", a[grep("^--file=", a)])
  if (length(f) != 1) stop("run with Rscript r/run_gatekeeper.R site.cfg")
  root <- normalizePath(file.path(dirname(normalizePath(f)), ".."), winslash = "/")
  site <- commandArgs(trailingOnly = TRUE)
  if (length(site) != 1) stop("give the path to site.cfg as the only argument")
  for (x in c("lk_util.R", "lk_verify.R", "gatekeeper.R")) sys.source(file.path(root, "r", x), envir = globalenv())
  r <- lk_gatekeeper(root, site[1])
  cat(if (r$ok) "Study Lock-in: success. Release folder: " else "Study Lock-in: refused or failed. Report: ", r$dir, "\n", sep = "")
  quit(status = if (r$ok) 0 else 1, save = "no")
})
