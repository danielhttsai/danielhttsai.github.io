# Study Lock-in - R library: design ACNU
# Active-comparator new-user cohort under target trial emulation.
# Mirrors sas/designs/acnu.sas step for step; every rule below is stated once
# in the comments and implemented identically in both languages.
#
#  Index date   first fill of exposure or comparator inside [study_start, study_end]
#  New user     no fill of either drug in the washout_days before index
#  Arm          drug filled on the index date; both drugs on that date -> excluded
#  Follow-up    starts the day after index; time t = end date - index date
#  ITT end      first of outcome, death, end of enrolment, data_end, followup_max_days
#  PP end       ITT end, or earlier at discontinuation (last supply + grace_days)
#               or the day before the first fill of the other arm's drug
#  Outcome      first qualifying diagnosis after index, or death with a listed cause
#  Competing    death from any other cause (competing_risk = death)

lk_dx_flag <- function(dx, set) {
  (dx$vocab == 10L & lk_prefix_match(dx$code, set$dx)) | (dx$vocab == 9L & lk_prefix_match(dx$code, set$dx9))
}

# pids in `co` with a row of `ev` (pid, date) whose day offset from index lies in w
lk_in_window <- function(co, ev, w) {
  if (nrow(ev) == 0) return(character(0))
  m <- merge(ev[, c("pid", "date")], co[, c("pid", "index")], by = "pid")
  off <- as.numeric(m$date - m$index)
  unique(m$pid[off >= w[1] & off <= w[2]])
}
lk_count_window <- function(co, ev, w) {
  out <- setNames(rep(0, nrow(co)), co$pid)
  if (nrow(ev) == 0) return(unname(out))
  m <- merge(ev[, c("pid", "date")], co[, c("pid", "index")], by = "pid")
  off <- as.numeric(m$date - m$index)
  m <- m[off >= w[1] & off <= w[2], ]
  m <- m[!duplicated(m[, c("pid", "date")]), ]
  tb <- table(m$pid)
  out[names(tb)] <- as.numeric(tb)
  unname(out)
}

# Greedy nearest-neighbour matching on the logit of the PS, without replacement.
# Treated are taken in order of PS (highest first, ties by pid); each takes the
# nearest unused control (controls ordered by logit then pid; at equal distance
# the control with the higher logit wins) if it lies within the caliper.
# ratio > 1 repeats the pass; a treated left without a control in pass 1 drops out.
lk_match <- function(pid, treat, ps, lps, ratio, caliper) {
  ti <- which(treat == 1); ci <- which(treat == 0)
  ti <- ti[order(-ps[ti], pid[ti], method = "radix")]
  ci <- ci[order(lps[ci], pid[ci], method = "radix")]
  cl <- lps[ci]; m <- length(ci)
  used <- rep(FALSE, m)
  rgt <- seq_len(m + 1)            # rgt[j]: candidate for first unused index >= j
  lft <- 0:m                       # lft[j+1]: candidate for last unused index <= j
  find_r <- function(j) { r <- j; while (r <= m && used[r]) r <- rgt[r]; k <- j
    while (k <= m && used[k] && rgt[k] != r) { nx <- rgt[k]; rgt[k] <<- r; k <- nx }; r }
  find_l <- function(j) { l <- j; while (l >= 1 && used[l]) l <- lft[l + 1]; k <- j
    while (k >= 1 && used[k] && lft[k + 1] != l) { nx <- lft[k + 1]; lft[k + 1] <<- l; k <- nx }; l }
  set_id <- rep(NA_character_, length(pid))
  alive <- rep(TRUE, length(ti))
  for (pass in seq_len(ratio)) {
    for (a in seq_along(ti)) {
      if (!alive[a]) next
      t <- lps[ti[a]]
      p <- findInterval(t, cl, left.open = TRUE) + 1   # first index with cl >= t
      r <- if (p <= m) find_r(p) else m + 1
      l <- if (p - 1 >= 1) find_l(p - 1) else 0
      dr <- if (r <= m) cl[r] - t else Inf
      dl <- if (l >= 1) t - cl[l] else Inf
      j <- if (dr <= dl) r else l
      d <- min(dr, dl)
      if (is.finite(d) && d <= caliper) {
        used[j] <- TRUE
        rgt[j] <- j + 1; lft[j + 1] <- j - 1
        set_id[ci[j]] <- pid[ti[a]]
        set_id[ti[a]] <- pid[ti[a]]
      } else if (pass == 1) alive[a] <- FALSE
    }
  }
  set_id
}

lk_wquantile_nr <- function(x, p) { s <- sort(x); s[max(1, ceiling(p * length(s)))] }

lk_km_cif <- function(t, st, w, days) {
  o <- order(t); t <- t[o]; st <- st[o]; w <- w[o]
  ut <- sort(unique(t[st > 0]))
  S <- 1; S1 <- 1; CIF <- 0; tab <- data.frame(u = numeric(0), S1 = numeric(0), CIF = numeric(0))
  for (u in ut) {
    n <- sum(w[t >= u]); d1 <- sum(w[t == u & st == 1]); d2 <- sum(w[t == u & st == 2])
    CIF <- CIF + S * d1 / n
    S <- S * (1 - (d1 + d2) / n)
    S1 <- S1 * (1 - d1 / n)
    tab[nrow(tab) + 1, ] <- c(u, S1, CIF)
  }
  out <- lapply(days, function(D) {
    k <- which(tab$u <= D)
    s1 <- if (length(k)) tab$S1[max(k)] else 1
    cf <- if (length(k)) tab$CIF[max(k)] else 0
    data.frame(day = D, n_risk = sum(t >= D), cum_events = sum(st == 1 & t <= D),
               risk_km = 1 - s1, cif = cf)
  })
  do.call(rbind, out)
}

lk_balance <- function(X, treat, w, covs, types) {
  rows <- list()
  # Exact positive-weight support, not an arbitrary variance tolerance.
  valid_w <- function(x, ww) length(x) == length(ww) && length(x) > 0 &&
    all(is.finite(x)) && all(is.finite(ww)) && all(ww >= 0) &&
    is.finite(sum(ww)) && sum(ww) > 0
  constant_w <- function(x, ww) {
    z <- x[ww > 0]
    length(z) > 0 && all(z == z[1L])
  }
  wm <- function(x, ww) {
    if (!valid_w(x, ww)) return(NA_real_)
    if (constant_w(x, ww)) return(x[which(ww > 0)[1L]])
    sum(ww * x) / sum(ww)
  }
  # Expose no rounded binary extreme for a nonconstant support.
  bp <- function(x, ww) {
    p <- wm(x, ww)
    if (!is.finite(p) || p < 0 || p > 1) return(NA_real_)
    if (!constant_w(x, ww) && (p == 0 || p == 1)) return(NA_real_)
    p
  }
  # Keep the existing pooled within-arm denominator. Unequal means with
  # zero variance have no finite SMD; identical constants have no difference.
  smd_value <- function(a, b, den, both_constant) {
    if (!all(is.finite(c(a, b, den))) || den < 0) return(NA_real_)
    if (den > 0) {
      z <- (a - b) / den
      return(if (is.finite(z)) z else NA_real_)
    }
    if (a == b && both_constant) return(0)
    NA_real_
  }
  wsd <- function(x, ww) {
    if (!valid_w(x, ww)) return(NA_real_)
    if (constant_w(x, ww)) return(0)
    m <- wm(x, ww)
    sd <- sqrt(sum(ww * (x - m)^2) / sum(ww))
    # Nonconstant exact support cannot have zero true variance.
    if (!is.finite(sd) || sd <= 0) return(NA_real_)
    sd
  }
  one <- function(name, level, x, kind) {
    a <- treat == 1; b <- treat == 0
    if (kind == "binary") {
      p1 <- bp(x[a], w[a]); p0 <- bp(x[b], w[b])
      den <- sqrt((p1 * (1 - p1) + p0 * (1 - p0)) / 2)
      data.frame(covariate = name, level = level, kind = kind,
                 n1 = sum(x[a]), n0 = sum(x[b]), arm_n1 = sum(a), arm_n0 = sum(b),
                 value1 = 100 * p1, value0 = 100 * p0, sd1 = NA_real_, sd0 = NA_real_,
                 smd = smd_value(p1, p0, den, constant_w(x[a], w[a]) && constant_w(x[b], w[b])), stringsAsFactors = FALSE)
    } else {
      m1 <- wm(x[a], w[a]); m0 <- wm(x[b], w[b]); s1 <- wsd(x[a], w[a]); s0 <- wsd(x[b], w[b])
      den <- sqrt((s1^2 + s0^2) / 2)
      if (is.finite(den) && den == 0 && (s1 > 0 || s0 > 0)) den <- NA_real_
      data.frame(covariate = name, level = level, kind = kind,
                 n1 = NA_real_, n0 = NA_real_, arm_n1 = sum(a), arm_n0 = sum(b),
                 value1 = m1, value0 = m0, sd1 = s1, sd0 = s0,
                 smd = smd_value(m1, m0, den, constant_w(x[a], w[a]) && constant_w(x[b], w[b])), stringsAsFactors = FALSE)
    }
  }
  for (k in seq_along(covs)) {
    nm <- covs[k]; ty <- types[k]; x <- X[[nm]]
    if (ty == "index_year") {
      for (lv in sort(unique(X[[nm]]))) rows[[length(rows) + 1]] <- one(nm, as.character(lv), as.numeric(x == lv), "binary")
    } else if (ty %in% c("age", "n_op_visits", "n_ip_admissions")) {
      rows[[length(rows) + 1]] <- one(nm, "", as.numeric(x), "continuous")
    } else rows[[length(rows) + 1]] <- one(nm, "", as.numeric(x), "binary")
  }
  do.call(rbind, rows)
}

lk_cox <- function(t, ev, treat, w, cl, robust) {
  d <- data.frame(t = t, ev = ev, treat = treat, w = w, cl = cl)
  f <- if (robust) survival::coxph(survival::Surv(t, ev) ~ treat + cluster(cl), data = d, weights = w, ties = "efron")
       else survival::coxph(survival::Surv(t, ev) ~ treat, data = d, ties = "efron")
  b <- unname(coef(f)[1]); se <- sqrt(unname(f$var[1, 1]))
  z <- 1.959963984540054
  list(hr = exp(b), lcl = exp(b - z * se), ucl = exp(b + z * se), log_hr = b, se = se,
       p = 2 * stats::pnorm(-abs(b / se)))
}

lk_design_acnu <- function(cfg, L) {
  S <- L$sets; dx <- L$dx; rx <- L$rx; per <- L$person; vis <- L$visit
  ss <- lk_date(cfg$study_start); se <- lk_date(cfg$study_end); dend <- lk_date(cfg$data_end)
  wo <- lk_int(cfg$washout_days); grace <- lk_int(cfg$grace_days)
  fmax <- lk_int(cfg$followup_max_days)
  att <- data.frame(step = integer(0), label = character(0), n = numeric(0), stringsAsFactors = FALSE)
  add <- function(label, n) att[nrow(att) + 1, ] <<- list(nrow(att), label, n)

  lk_fault("cohort")
  rx$isE <- rx$code %in% S$exposure$drug
  rx$isC <- rx$code %in% S$comparator$drug
  armall <- rx[rx$isE | rx$isC, ]          # every setting: reveals earlier use
  arm <- armall[armall$setting == "O", ]    # dispensings: index date and treatment episodes
  inw <- arm[arm$date >= ss & arm$date <= se, ]
  first <- tapply(as.numeric(inw$date), inw$pid, min)
  co <- data.frame(pid = names(first), index = as.Date(as.numeric(first), origin = "1970-01-01"), stringsAsFactors = FALSE)
  co <- co[order(co$pid), ]
  add(paste0("Filled ", cfg$exposure.label, " or ", cfg$comparator.label, " in the study period"), nrow(co))

  j <- merge(armall[, c("pid", "date")], co, by = "pid")
  prev <- unique(j$pid[j$date >= j$index - wo & j$date < j$index])
  co <- co[!co$pid %in% prev, ]
  add(if (wo >= 36500) "No earlier use of either drug" else paste0("No use of either drug in the ", wo, " days before"), nrow(co))

  j <- merge(arm, co, by = "pid"); j <- j[j$date == j$index, ]
  e1 <- tapply(j$isE, j$pid, any); c1 <- tapply(j$isC, j$pid, any)
  co$treat <- as.integer(e1[co$pid]); both <- e1[co$pid] & c1[co$pid]
  co <- co[!both, ]
  add("Started one drug, not both, on the index date", nrow(co))

  co <- merge(co, per, by = "pid", all.x = TRUE)
  co <- co[order(co$pid), ]
  co$age <- as.integer(format(co$index, "%Y")) - co$birth_year
  co <- co[!is.na(co$age) & co$age >= lk_int(cfg$age_min) & co$age <= lk_int(cfg$age_max), ]
  add(paste0("Aged ", cfg$age_min, " to ", cfg$age_max, " at index"), nrow(co))
  if (cfg$sex != "both") co <- co[!is.na(co$sex) & co$sex == ifelse(cfg$sex == "male", 1L, 2L), ]
  add(paste0("Sex: ", cfg$sex), nrow(co))
  co <- co[!is.na(co$obs_start) & !is.na(co$obs_end) & co$obs_start <= co$index - lk_int(cfg$min_enroll_days), ]
  add(paste0("Enrolled at least ", cfg$min_enroll_days, " days before index"), nrow(co))

  ind <- dx[lk_dx_flag(dx, S$indication), ]
  co <- co[co$pid %in% lk_in_window(co, ind, lk_window(cfg$indication.window)), ]
  add(paste0(cfg$indication.label, " recorded"), nrow(co))

  for (x in lk_words(cfg$exclusions)) {
    ex <- dx[lk_dx_flag(dx, S[[paste0("excl.", x)]]), ]
    co <- co[!co$pid %in% lk_in_window(co, ex, lk_window(cfg[[paste0("excl.", x, ".window")]])), ]
    add(paste0("No ", cfg[[paste0("excl.", x, ".label")]]), nrow(co))
  }

  od <- dx[lk_dx_flag(dx, S$outcome), ]
  if (cfg$outcome.setting == "inpatient") od <- od[od$setting == "I", ]
  if (cfg$outcome.position == "primary") od <- od[od$primary == 1L, ]
  pri <- lk_int(cfg$outcome.exclude_prior_days)
  if (pri > 0) {
    co <- co[!co$pid %in% lk_in_window(co, od, c(-pri, 0)), ]
    add(paste0("No ", cfg$outcome.label, " in the ", pri, " days before"), nrow(co))
  }

  # follow-up
  m <- merge(od[, c("pid", "date")], co[, c("pid", "index")], by = "pid")
  m <- m[m$date > m$index, ]
  dxo <- tapply(as.numeric(m$date), m$pid, min)
  co$dx_out <- as.Date(as.numeric(dxo[co$pid]), origin = "1970-01-01")
  dth_out <- !is.na(co$death_date) & !is.na(co$death_cause) &
    lk_prefix_match(ifelse(is.na(co$death_cause), "", co$death_cause), lk_codes(cfg$outcome.death_icd10))
  co$death_out <- as.Date(ifelse(dth_out, co$death_date, NA), origin = "1970-01-01")
  end_admin <- pmin(co$obs_end, dend, co$index + fmax)
  oc <- pmin(co$dx_out, co$death_out, na.rm = TRUE)
  oc[!is.na(oc) & oc > end_admin] <- NA
  dd <- co$death_date; dd[!is.na(dd) & dd > end_admin] <- NA
  itt_end <- pmin(oc, dd, end_admin, na.rm = TRUE)
  co$st_itt <- ifelse(!is.na(oc) & oc == itt_end, 1L,
               ifelse(!is.na(dd) & dd == itt_end & cfg$competing_risk == "death", 2L, 0L))
  co$t_itt <- as.numeric(itt_end - co$index)
  co$itt_end <- itt_end
  co <- co[co$t_itt >= 1, ]
  add("At least one day of follow-up", nrow(co))
  co <- co[order(co$pid), ]
  rownames(co) <- NULL

  # per-protocol censoring
  own <- arm[arm$pid %in% co$pid, ]
  own <- merge(own, co[, c("pid", "index", "treat")], by = "pid")
  oth <- own[own$date > own$index & ((own$treat == 1 & own$isC) | (own$treat == 0 & own$isE)), ]
  own <- own[own$date >= own$index & ((own$treat == 1 & own$isE) | (own$treat == 0 & own$isC)), ]
  own <- own[order(own$pid, own$date, -own$days), ]
  disc <- setNames(rep(NA_real_, nrow(co)), co$pid)
  for (g in split(own, own$pid)) {
    ep_end <- as.numeric(g$date[1]) + g$days[1] - 1
    if (nrow(g) > 1) for (k in 2:nrow(g)) {
      if (as.numeric(g$date[k]) <= ep_end + grace + 1) ep_end <- max(ep_end, as.numeric(g$date[k]) + g$days[k] - 1) else break
    }
    disc[g$pid[1]] <- ep_end + grace
  }
  sw <- tapply(as.numeric(oth$date), oth$pid, min)
  cens <- pmin(unname(disc[co$pid]), unname(sw[co$pid]) - 1, na.rm = TRUE)
  pp_end <- pmin(as.numeric(co$itt_end), cens, na.rm = TRUE)
  co$st_pp <- ifelse(pp_end < as.numeric(co$itt_end), 0L, co$st_itt)
  co$t_pp <- pp_end - as.numeric(co$index)
  co$t_pp[co$t_pp < 0.5] <- 0.5

  # covariates
  lk_fault("covariates")
  covs <- lk_words(cfg$covariates)
  types <- vapply(covs, function(x) cfg[[paste0("cov.", x, ".type")]], "")
  X <- data.frame(pid = co$pid, stringsAsFactors = FALSE)
  for (k in seq_along(covs)) {
    nm <- covs[k]; ty <- types[k]
    w <- if (!is.null(cfg[[paste0("cov.", nm, ".window")]])) lk_window(cfg[[paste0("cov.", nm, ".window")]]) else NULL
    st <- S[[paste0("cov.", nm)]]
    X[[nm]] <- switch(ty,
      age = co$age,
      male = as.integer(!is.na(co$sex) & co$sex == 1L),
      index_year = as.integer(format(co$index, "%Y")),
      dx = as.integer(co$pid %in% lk_in_window(co, dx[lk_dx_flag(dx, st), ], w)),
      drug = as.integer(co$pid %in% lk_in_window(co, rx[rx$code %in% st$drug, ], w)),
      n_op_visits = lk_count_window(co, vis[vis$setting == "O", ], w),
      n_ip_admissions = lk_count_window(co, vis[vis$setting == "I", ], w),
      any_ip_admission = as.integer(lk_count_window(co, vis[vis$setting == "I", ], w) > 0))
  }

  # propensity score
  lk_fault("ps")
  dropped <- character(0); terms <- character(0); used <- character(0)
  for (k in seq_along(covs)) {
    x <- X[[covs[k]]]
    ok <- if (types[k] == "index_year") length(unique(x)) > 1 else stats::var(x) > 0
    if (!ok) { dropped <- c(dropped, covs[k]); next }
    used <- c(used, covs[k])
    terms <- c(terms, if (types[k] == "index_year") paste0("factor(", covs[k], ")") else covs[k])
  }
  D <- cbind(X, treat = co$treat)
  fit <- stats::glm(stats::as.formula(paste("treat ~", paste(terms, collapse = " + "))), data = D,
                    family = stats::binomial(), control = stats::glm.control(epsilon = 1e-14, maxit = 100))
  ps <- unname(stats::fitted(fit)); lps <- log(ps / (1 - ps))
  n1 <- sum(co$treat == 1); n0 <- sum(co$treat == 0)
  rk <- rank(ps)
  auc <- (sum(rk[co$treat == 1]) - n1 * (n1 + 1) / 2) / (n1 * n0)
  bins <- pmin(floor(ps * 20), 19)
  hist <- do.call(rbind, lapply(0:19, function(b) data.frame(bin_lo = b / 20, bin_hi = (b + 1) / 20,
    n1 = sum(bins == b & co$treat == 1), n0 = sum(bins == b & co$treat == 0))))

  methods <- lk_words(cfg$ps.methods)
  W <- list(crude = list(keep = rep(TRUE, nrow(co)), w = rep(1, nrow(co)), cl = co$pid, robust = FALSE))
  summ <- list(ps_model_terms = used, dropped_covariates = dropped, ps_converged = fit$converged,
               c_statistic = auc, ps_mean1 = mean(ps[co$treat == 1]), ps_mean0 = mean(ps[co$treat == 0]))
  if ("match" %in% methods) {
    cal <- lk_num(cfg$ps.caliper_sd) * stats::sd(lps)
    sid <- lk_match(co$pid, co$treat, ps, lps, lk_int(cfg$ps.match_ratio), cal)
    keep <- !is.na(sid)
    nc <- table(sid[keep & co$treat == 0])
    w <- ifelse(co$treat == 1, 1, 1 / as.numeric(nc[sid]))
    w[!keep] <- 0
    W$match <- list(keep = keep, w = w, cl = sid, robust = TRUE)
    summ$match_caliper_logit <- cal
    summ$match_n1 <- sum(keep & co$treat == 1); summ$match_n0 <- sum(keep & co$treat == 0)
    summ$match_unmatched1 <- sum(!keep & co$treat == 1)
  }
  if ("iptw" %in% methods) {
    p1 <- mean(co$treat)
    wt <- switch(cfg$ps.iptw_weights,
      ate = ifelse(co$treat == 1, 1 / ps, 1 / (1 - ps)),
      att = ifelse(co$treat == 1, 1, ps / (1 - ps)),
      overlap = ifelse(co$treat == 1, 1 - ps, ps))
    if (cfg$ps.iptw_weights == "ate" && cfg$ps.iptw_stabilize == "yes") wt <- wt * ifelse(co$treat == 1, p1, 1 - p1)
    q <- lk_num(cfg$ps.iptw_truncate_pct)
    if (q > 0) { lo <- lk_wquantile_nr(wt, q / 100); hi <- lk_wquantile_nr(wt, 1 - q / 100); wt <- pmin(pmax(wt, lo), hi) }
    W$iptw <- list(keep = rep(TRUE, nrow(co)), w = wt, cl = co$pid, robust = TRUE)
    ess <- function(x) sum(x)^2 / sum(x^2)
    summ$iptw_ess1 <- ess(wt[co$treat == 1]); summ$iptw_ess0 <- ess(wt[co$treat == 0])
    summ$iptw_mean_w1 <- mean(wt[co$treat == 1]); summ$iptw_mean_w0 <- mean(wt[co$treat == 0])
  }

  lk_fault("balance")
  bal <- do.call(rbind, lapply(names(W), function(mn) {
    k <- W[[mn]]$keep
    b <- lk_balance(X[k, , drop = FALSE], co$treat[k], W[[mn]]$w[k], covs, types)
    cbind(method = mn, b, stringsAsFactors = FALSE)
  }))

  lk_fault("outcome")
  days <- as.numeric(lk_words(cfg$km_days))
  outc <- list(); est <- list(); km <- list()
  for (an in lk_words(cfg$estimands)) {
    t <- if (an == "ITT") co$t_itt else co$t_pp
    st <- if (an == "ITT") co$st_itt else co$st_pp
    for (mn in names(W)) {
      k <- W[[mn]]$keep; w <- W[[mn]]$w
      ev <- as.integer(st == 1)
      for (a in c(1, 0)) {
        s <- k & co$treat == a
        py <- sum(t[s]) / 365.25
        outc[[length(outc) + 1]] <- data.frame(analysis = an, method = mn, arm = a, n = sum(s),
          events = sum(ev[s]), person_years = py, ir_per_1000py = 1000 * sum(ev[s]) / py, stringsAsFactors = FALSE)
        kk <- lk_km_cif(t[s], st[s], w[s], days)
        km[[length(km) + 1]] <- cbind(analysis = an, method = mn, arm = a, kk, stringsAsFactors = FALSE)
      }
      e1 <- sum(ev[k & co$treat == 1]); e0 <- sum(ev[k & co$treat == 0])
      r <- if (e1 > 0 && e0 > 0) lk_cox(t[k], ev[k], co$treat[k], w[k], W[[mn]]$cl[k], W[[mn]]$robust)
           else list(hr = NA, lcl = NA, ucl = NA, log_hr = NA, se = NA, p = NA)
      est[[length(est) + 1]] <- data.frame(analysis = an, method = mn, hr = r$hr, lcl = r$lcl, ucl = r$ucl,
        log_hr = r$log_hr, se = r$se, p = r$p, events1 = e1, events0 = e0, stringsAsFactors = FALSE)
    }
  }
  list(attrition = att, baseline = bal, outcomes = do.call(rbind, outc), estimates = do.call(rbind, est),
       km = do.call(rbind, km), ps_hist = hist, summary = summ,
       counts = list(n = nrow(co), n1 = n1, n0 = n0))
}

