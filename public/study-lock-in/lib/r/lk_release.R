# Study Lock-in - R library: release filter
# Nothing leaves the site except what passes through lk_release(): aggregate
# tables only, every count between 1 and min_cell - 1 suppressed, together
# with every figure that would let it be recomputed. Mirrors sas/lk_release.sas.
#
#  attrition  a step that removes 1..k-1 people is merged with the next step
#             (the last such step with the one before), so no exclusion count
#             below k can be read off by subtraction
#  baseline   a covariate count is suppressed when it, or its complement in that
#             arm, is 1..k-1; its percentage goes with it
#  outcomes   events 1..k-1 -> events and incidence rate suppressed;
#             arm size 1..k-1 -> the whole row suppressed
#  estimates  a hazard ratio is released only when both arms have >= k events
#  km         a time point is suppressed when the number at risk or the
#             cumulative events are 1..k-1
#  ps_hist    bin counts 1..k-1 suppressed
#  dq         failing-row counts 1..k-1 suppressed with their percentage

lk_small <- function(x, k) !is.na(x) & x > 0 & x < k

lk_merge_attrition <- function(att, k) {
  a <- att
  repeat {
    if (nrow(a) < 2) break
    ex <- c(NA, a$n[-nrow(a)] - a$n[-1])
    i <- which(lk_small(ex, k))
    if (length(i) == 0) break
    i <- i[1]
    if (i < nrow(a)) {
      a$label[i + 1] <- paste0(a$label[i], "; ", a$label[i + 1])
      a <- a[-i, ]
    } else {
      a$label[i] <- paste0(a$label[i - 1], "; ", a$label[i])
      a <- a[-(i - 1), ]
    }
  }
  a$excluded <- c(NA, a$n[-nrow(a)] - a$n[-1])
  a$step <- seq_len(nrow(a)) - 1
  hide <- lk_small(a$n, k)
  a$n[hide] <- NA
  a$excluded[hide] <- NA
  a[, c("step", "label", "n", "excluded")]
}

lk_release <- function(res, k) {
  n_sup <- 0
  sup <- function(df, cols, cond) {
    for (cc in cols) { hit <- cond & !is.na(df[[cc]]); n_sup <<- n_sup + sum(hit); df[[cc]][cond] <- NA }
    df
  }
  out <- list()
  a0 <- nrow(res$attrition)
  out$attrition <- lk_merge_attrition(res$attrition, k)
  n_sup <- n_sup + (a0 - nrow(out$attrition))

  b <- res$baseline
  bin <- b$kind == "binary"
  c1 <- bin & (lk_small(b$n1, k) | lk_small(b$arm_n1 - b$n1, k)) | lk_small(b$arm_n1, k)
  c0 <- bin & (lk_small(b$n0, k) | lk_small(b$arm_n0 - b$n0, k)) | lk_small(b$arm_n0, k)
  b <- sup(b, c("n1", "value1", "sd1"), c1)
  b <- sup(b, c("n0", "value0", "sd0"), c0)
  b <- sup(b, "smd", c1 | c0)
  b <- sup(b, "arm_n1", lk_small(b$arm_n1, k))
  b <- sup(b, "arm_n0", lk_small(b$arm_n0, k))
  out$baseline <- b

  o <- res$outcomes
  small_n <- lk_small(o$n, k)
  o <- sup(o, c("n", "events", "person_years", "ir_per_1000py"), small_n)
  o <- sup(o, c("events", "ir_per_1000py"), lk_small(o$events, k))
  out$outcomes <- o

  e <- res$estimates
  bad <- e$events1 < k | e$events0 < k
  e <- sup(e, c("hr", "lcl", "ucl", "log_hr", "se", "p"), bad)
  e <- sup(e, "events1", lk_small(e$events1, k))
  e <- sup(e, "events0", lk_small(e$events0, k))
  out$estimates <- e

  m <- res$km
  m <- sup(m, c("n_risk", "cum_events", "risk_km", "cif"), lk_small(m$n_risk, k) | lk_small(m$cum_events, k))
  out$km <- m

  h <- res$ps_hist
  h <- sup(h, "n1", lk_small(h$n1, k)); h <- sup(h, "n0", lk_small(h$n0, k))
  out$ps_hist <- h

  s <- res$summary
  for (nm in c("match_n1", "match_n0", "match_unmatched1"))
    if (!is.null(s[[nm]]) && lk_small(s[[nm]], k)) { s[[nm]] <- NA; n_sup <- n_sup + 1 }
  out$summary <- s
  cn <- res$counts
  for (nm in names(cn)) if (lk_small(cn[[nm]], k)) { cn[[nm]] <- NA; n_sup <- n_sup + 1 }
  out$counts <- cn
  out$suppressed_cells <- n_sup
  lk_assert_released(out, k)
  out
}

lk_release_dq <- function(dq, k) {
  r <- dq$rules
  hit <- lk_small(r$n_fail, k)
  r$n_fail[hit] <- NA; r$pct_fail[hit] <- NA
  r$n_checked[lk_small(r$n_checked, k)] <- NA
  list(rules = r, overall = dq$overall, suppressed_cells = sum(hit))
}

# Defence in depth: refuse to write a result set in which any count field
# still holds a value between 1 and k-1.
LK_COUNT_FIELDS <- c("n", "excluded", "n1", "n0", "arm_n1", "arm_n0", "events", "events1", "events0",
                     "n_risk", "cum_events", "match_n1", "match_n0", "match_unmatched1")
lk_assert_released <- function(out, k) {
  for (tb in c("attrition", "baseline", "outcomes", "estimates", "km", "ps_hist")) {
    d <- out[[tb]]
    for (f in intersect(names(d), LK_COUNT_FIELDS)) {
      if (any(lk_small(d[[f]], k))) lk_stop("release", paste0("small cell left in ", tb, ".", f))
    }
  }
}
