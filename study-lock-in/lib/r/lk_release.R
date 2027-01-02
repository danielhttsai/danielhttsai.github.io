# Study Lock-in - R library: release filter
# Local candidate results pass through lk_release(): aggregate
# tables only, every count between 1 and min_cell - 1 suppressed, together
# with additional known exact-count checks below. This is NOT export approval.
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

lk_primary_release <- function(res, k) {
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

lk_primary_release_dq <- function(dq, k) {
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


# Independent design-specific count algebra for ACNU. Not a production
# privacy release checker. Only valid for the verified source contract:
# same subjects for crude and IPTW, matched is a subset of crude,
# PP events subset of ITT, with same event time when retained.
lk_event_atoms <- function(rows, value_col="events") {
  stopifnot(nrow(rows)>0, all(rows$analysis %in% c("ITT","PP")),
            all(rows$method %in% c("crude","match","iptw")),
            all(is.finite(rows$n)), all(rows$n >= 0),
            all(is.finite(rows[[value_col]])),
            all(rows[[value_col]] >= 0), all(rows[[value_col]] <= rows$n),
            all(rows[[value_col]]==floor(rows[[value_col]])),
            all(rows$n==floor(rows$n)), length(unique(rows$arm))==1L)
  # Refuse duplicate canonical keys rather than picking first.
  stopifnot(!anyDuplicated(paste(rows$analysis,rows$method)))
  analyses <- intersect(c("ITT","PP"),unique(rows$analysis))
  methods <- intersect(c("crude","match"),unique(rows$method))
  stopifnot("crude" %in% methods)
  get <- function(a,m,f) {
    z <- rows[rows$analysis==a & rows$method==m,f]
    stopifnot(length(z)==1L); as.numeric(z)
  }
  # Check that IPTW rows have the same unweighted counts, if present.
  if("iptw" %in% rows$method) for(a in analyses) for(f in c("n",value_col))
    stopifnot(get(a,"iptw",f)==get(a,"crude",f))
  strat <- function(m) {
    n <- vapply(analyses,function(a)get(a,m,"n"),0)
    stopifnot(all(n==n[1L]))
    cnt <- vapply(analyses,function(a)get(a,m,value_col),0)
    if(length(analyses)==2L) c(PP=cnt[["PP"]],ITT_only=cnt[["ITT"]]-cnt[["PP"]],neither=unname(n[1L]-cnt[["ITT"]]))
    else setNames(c(cnt[[1L]],n[1L]-cnt[[1L]]),c(analyses[1L],"neither"))
  }
  a<-strat("crude")
  if("match" %in% methods) {
    b<-strat("match")
    atoms<-rbind(matched=b,unmatched=a-b)
  } else atoms<-rbind(all=a)
  stopifnot(all(is.finite(atoms)),all(atoms>=0))
  atoms
}
lk_any_small_event_atoms <- function(rows,k) {
  any(vapply(split(rows,rows$arm),function(r)any(lk_small(lk_event_atoms(r),k)),FALSE))
}
# For event *cumulative counts*, PP-only membership and matched membership
# are fixed for a subject/event, and every event time belongs to one interval.
# Risk-set counts do not have this monotonic complement property across time.
lk_event_interval_atoms <- function(km,outcomes) {
  stopifnot(nrow(km)>0, length(unique(km$arm))==1L,
            length(unique(outcomes$arm))==1L,
            unique(km$arm)==unique(outcomes$arm))
  k<-paste(outcomes$analysis,outcomes$method)
  stopifnot(!anyDuplicated(k))
  days<-sort(unique(km$day))
  stopifnot(all(is.finite(days)),!anyDuplicated(paste(km$day,km$analysis,km$method)))
  make <- function(day) {
    d<-km[km$day==day,]
    i<-match(paste(d$analysis,d$method),k)
    stopifnot(nrow(d)==nrow(outcomes),!anyNA(i),!anyDuplicated(i))
    d$n<-outcomes$n[i]
    lk_event_atoms(d,"cum_events")
  }
  end<-lk_event_atoms(outcomes)
  ev_cols<-setdiff(colnames(end),"neither")
  end<-end[,ev_cols,drop=FALSE]
  last<-end;last[]<-0
  results<-list()
  for(day in days) {
    cur<-make(day)[,ev_cols,drop=FALSE]
    delta<-cur-last
    stopifnot(all(delta>=0))
    results[[length(results)+1L]]<-delta
    last<-cur
  }
  delta<-end-last
  stopifnot(all(delta>=0))
  results[[length(results)+1L]]<-delta
  results
}
# Within each fixed method/estimand risk sets are nonincreasing; partition
# matched/unmatched within each estimand. At a fixed time PP risk subset ITT
# risk, but ITT-minus-PP risk is NOT necessarily monotone across time.
lk_risk_atoms <- function(km,outcomes) {
  stopifnot(nrow(km)>0, length(unique(km$arm))==1L,
    length(unique(outcomes$arm))==1L, unique(km$arm)==unique(outcomes$arm))
  key<-paste(outcomes$analysis,outcomes$method)
  days<-sort(unique(km$day))
  stopifnot(!anyDuplicated(key),all(is.finite(days)),
            !anyDuplicated(paste(km$day,km$analysis,km$method)))
  matrices<-list();fixed<-list()
  cohort<-outcomes;cohort$at_risk<-cohort$n
  for (day in days) {
    q<-km[km$day==day,]
    i<-match(paste(q$analysis,q$method),key)
    stopifnot(nrow(q)==nrow(outcomes),!anyNA(i),!anyDuplicated(i))
    q$n<-outcomes$n[i]
    q$at_risk<-q$n_risk
    matrices[[length(matrices)+1L]]<-lk_event_atoms(q,"at_risk")
  }
  for(a in unique(outcomes$analysis)) {
    initial<-lk_event_atoms(cohort[cohort$analysis==a,],"at_risk")[,a,drop=FALSE]
    last<-initial
    for(day in days) {
      q<-km[km$day==day&km$analysis==a,]
      q$n<-outcomes$n[match(paste(q$analysis,q$method),key)]
      q$at_risk<-q$n_risk
      cur<-lk_event_atoms(q,"at_risk")[,a,drop=FALSE]
      delta<-last-cur
      stopifnot(all(delta>=0))
      fixed[[length(fixed)+1L]]<-delta
      last<-cur
    }
  }
  list(fixed_time=matrices,interval=fixed)
}
# ACNU time-to-first-event count identity, scoped to actual integral day
# event times in the verified date-based implementation and exact published
# counts. For non-consecutive times with events in between, unknown.
lk_non_event_exits <- function(km,outcomes) {
  rows <- list()
  for(i in seq_len(nrow(outcomes))) {
    q <- outcomes[i,]; m <- km[km$arm==q$arm & km$analysis==q$analysis & km$method==q$method,]
    m <- m[order(m$day),]
    stopifnot(!anyDuplicated(m$day),all(is.finite(m$day)),all(m$day==floor(m$day)),
              all(is.finite(m$n_risk)),all(is.finite(m$cum_events)))
    previous <- NA_real_; prior <- NA_real_
    for(j in seq_len(nrow(m))) {
      day<-m$day[j]; er<-NA_real_
      if(day<=1) er<-0
      else if(!is.na(previous)&&(day-previous==1 || m$cum_events[j]==prior)) er<-prior
      if(!is.na(er)) {
        ex<-q$n-m$n_risk[j]-er
        stopifnot(ex>=0)
        rows[[length(rows)+1L]]<-data.frame(arm=q$arm,analysis=q$analysis,method=q$method,day=day,n=q$n,exits=ex)
      }
      previous<-day; prior<-m$cum_events[j]
    }
  }
  if(!length(rows)) return(data.frame(arm=numeric(),analysis=character(),method=character(),day=numeric(),n=numeric(),exits=numeric()))
  do.call(rbind,rows)
}
lk_non_event_exit_risk <- function(km,outcomes,k) {
  exits<-lk_non_event_exits(km,outcomes)
  if(!nrow(exits))return(FALSE)
  small<-function(x) any(lk_small(x,k))
  if(small(exits$exits))return(TRUE)
  # Same day, verify PP non-event exits supersets ITT when both exactly known.
  # For fixed strategy at different days, matched/unmatched counts monotone.
  for(arm in unique(exits$arm)) {
    z<-exits[exits$arm==arm,]
    known <- list()
    for(a in unique(z$analysis)) for(d in unique(z$day)) {
      j<-z[z$analysis==a&z$day==d,]
      if(!"crude"%in%j$method)next
      cr<-j$exits[j$method=="crude"]
      stopifnot(length(cr)==1L)
      if("iptw"%in%j$method)stopifnot(j$exits[j$method=="iptw"]==cr)
      if("match"%in%j$method) {
        mt<-j$exits[j$method=="match"];stopifnot(length(mt)==1L,mt<=cr)
        if(small(cr-mt))return(TRUE)
        known[[length(known)+1L]]<-data.frame(analysis=a,day=d,group=c("matched","unmatched","all"),exits=c(mt,cr-mt,cr))
      } else known[[length(known)+1L]]<-data.frame(analysis=a,day=d,group="all",exits=cr)
    }
    if(!length(known))next
    p<-do.call(rbind,known)
    for(g in unique(p$group)) {
      for(a in unique(p$analysis)) {
        r<-p[p$group==g&p$analysis==a,];v<-r$exits[order(r$day)]
        stopifnot(all(diff(v)>=0))
        if(small(diff(c(0,v))))return(TRUE)
      }
      for(d in unique(p$day)) {
        r<-p[p$group==g&p$day==d,]
        if(all(c("ITT","PP")%in%r$analysis)) {
          gap<-r$exits[r$analysis=="PP"]-r$exits[r$analysis=="ITT"]
          stopifnot(length(gap)==1L,gap>=0)
          if(small(gap))return(TRUE)
        }
      }
    }
  }
  FALSE
}

# Design prototype, not a production release or assurance of complete SDC.
# Original primary masking still runs. This layer removes whole linked
# quantitative families in well-defined cases of exact-count differencing.
lk_linked_release <- function(res, k) {
  small <- function(x) any(lk_small(x, k))
  # A generic withholding reason, no affected counts or labels.
  if (small(unlist(res$counts))) lk_stop("release", "Aggregate result withheld pending local disclosure review")
  o <- lk_primary_release(res,k)
  mask <- function(tab, cols, hit=rep(TRUE,nrow(tab))) {
    for (nm in intersect(cols,names(tab))) tab[[nm]][hit] <- NA
    tab
  }
  # A whole method is not independently releasable if numbers absent from
  # it can be calculated by subtracting matched from original arm totals.
  if (!is.null(res$summary$match_n1) && !is.null(res$summary$match_n0) &&
      small(c(res$summary$match_n1,res$summary$match_n0,
              res$counts$n1-res$summary$match_n1,res$counts$n0-res$summary$match_n0))) {
    for (nm in grep("^match_",names(o$summary),value=TRUE)) o$summary[[nm]]<-NA
    o$baseline <- mask(o$baseline,c("n1","n0","arm_n1","arm_n0","value1","value0","sd1","sd0","smd"),o$baseline$method=="match")
    o$outcomes <- mask(o$outcomes,c("n","events","person_years","ir_per_1000py"),o$outcomes$method=="match")
    o$estimates <- mask(o$estimates,c("events1","events0","hr","lcl","ucl","log_hr","se","p"),o$estimates$method=="match")
    o$km <- mask(o$km,c("n_risk","cum_events","risk_km","cif"),o$km$method=="match")
  }
  # Histogram exhaustive bins: do not leave a reconstructible last bin.
  unsafe_hist <- FALSE
  for (arm in c("n1","n0")) if (small(res$ps_hist[[arm]])) {
    o$ps_hist[[arm]][] <- NA
    unsafe_hist <- TRUE
  }
  if (unsafe_hist) for (nm in intersect(names(o$summary), c("c_statistic","ps_mean1","ps_mean0","match_caliper_logit","iptw_ess1","iptw_ess0","iptw_mean_w1","iptw_mean_w0"))) o$summary[[nm]] <- NA
  # Year partition and matched versus full binary rows; linked covariate
  # family held conservatively if any primary cell/complement or the
  # count difference across methods is small.
  b <- res$baseline
  unsafe_cov <- character()
  for (cov in unique(b$covariate[b$kind=="binary"])) {
    hit <- b$covariate==cov
    risky <- FALSE
    for (arm in c(1,0)) {
      cnt <- b[[paste0("n",arm)]]
      comp <- b[[paste0("arm_n",arm)]]-cnt
      risky <- risky || small(c(cnt[hit],comp[hit]))
      for (lv in unique(b$level[hit])) {
        ix <- hit & b$level==lv
        # All pairwise differences, conservative for these nested methods.
        paired <- function(v) if(length(v)>1) abs(outer(v,v,"-")) else numeric()
        risky <- risky || small(c(paired(cnt[ix]),paired(comp[ix])))
      }
    }
    if (risky) {
      unsafe_cov <- c(unsafe_cov,cov)
      o$baseline <- mask(o$baseline,c("n1","n0","value1","value0","sd1","sd0","smd"),hit)
    }
  }
  # A model-derived PS distribution can disclose a masked binary covariate
  # even when all bins individually exceed k. Mask the diagnostic family,
  # not the fitted model or estimand: other outcomes stay subject to local review.
  if(length(unsafe_cov)) {
    o$ps_hist$n1[]<-NA; o$ps_hist$n0[]<-NA
    for(nm in intersect(names(o$summary),c("ps_model_terms","dropped_covariates","ps_converged","c_statistic","ps_mean1","ps_mean0","match_caliper_logit","iptw_ess1","iptw_ess0","iptw_mean_w1","iptw_mean_w0"))) o$summary[[nm]]<-NA
    # Observed index-year levels are data-dependent. For an unsafe level
    # family withhold every level, using only one generic row per method.
    for(cov in unsafe_cov) {
      ix<-o$baseline$covariate==cov
      if(any(nzchar(o$baseline$level[ix]))) {
        z<-o$baseline[ix,]
        z<-z[!duplicated(z$method),]
        z$level<-""
        z<-mask(z,c("n1","n0","arm_n1","arm_n0","value1","value0","sd1","sd0","smd"))
        o$baseline<-rbind(o$baseline[!ix,],z)
      }
    }
  }
  # Exact ACNU event partition per arm using source-defined cohort and
  # estimand nesting. Mask only the affected arm, withhold comparative
  # estimates for both arms. All actual exported time points must satisfy
  # the same declared schema, otherwise no quantitative result.
  q <- res$outcomes; m <- res$km
  for (arm in unique(q$arm)) {
    iq <- q$arm==arm; im <- m$arm==arm
    qa <- q[iq,]; ma <- m[im,]
    checks <- tryCatch({
      ev <- lk_event_atoms(qa)
      # Ensure every duplicated event count in the comparative estimate
      # table matches the same analysis/method/arm in outcomes.
      e <- res$estimates
      i <- match(paste(qa$analysis,qa$method),paste(e$analysis,e$method))
      stopifnot(nrow(qa)==nrow(e),!anyNA(i),!anyDuplicated(i),
                all(qa$events==e[[paste0("events",arm)]][i]))
      eint <- lk_event_interval_atoms(ma,qa)
      rk <- lk_risk_atoms(ma,qa)
      list(events=any(lk_small(ev,k)),
           curve=any(vapply(c(eint,rk$fixed_time,rk$interval),function(x)any(lk_small(x,k)),FALSE)) ||
             lk_non_event_exit_risk(ma,qa,k))
    },error=function(e) NULL)
    if (is.null(checks)) lk_stop("release","Aggregate result withheld pending local disclosure review")
    if (checks$events) {
      o$outcomes <- mask(o$outcomes,c("events","person_years","ir_per_1000py"),iq)
      o$estimates <- mask(o$estimates,c(paste0("events",arm),"hr","lcl","ucl","log_hr","se","p"))
    }
    if (checks$events || checks$curve) {
      o$km <- mask(o$km,c("n_risk","cum_events","risk_km","cif"),im)
    }
  }
  # The production implementation must account for secondary cells, use
  # an independent release checker and document local approval. Do not
  # infer or disclose counts based on the metadata or suppression tally.
  o$suppressed_cells <- NA_integer_
  lk_assert_released(o,k)
  o
}


# Verified ACNU schema and exact count contract only. Refuse unexpected keys
# rather than guessing an algebra. Counts in DQ row tables are not subjects
# in the analysis cohort unless a verified source contract makes them so.
lk_validate_release_contract <- function(res, k) {
  stopifnot(length(k)==1L, is.finite(k), k>=1, k==floor(k),
    identical(sort(names(res)),sort(c("attrition","baseline","outcomes","estimates","km","ps_hist","summary","counts"))))
  cnt <- res$counts
  iscount <- function(x) is.numeric(x)&&all(is.finite(x))&&all(x>=0)&&all(x==floor(x))
  stopifnot(identical(sort(names(cnt)),c("n","n0","n1")),iscount(unlist(cnt)),cnt$n==cnt$n1+cnt$n0)
  q<-res$outcomes;e<-res$estimates;m<-res$km;b<-res$baseline;h<-res$ps_hist;a<-res$attrition;s<-res$summary
  fields <- function(x, expect) stopifnot(is.data.frame(x),identical(sort(names(x)),sort(expect)))
  fields(q,c("analysis","method","arm","n","events","person_years","ir_per_1000py"))
  fields(e,c("analysis","method","hr","lcl","ucl","log_hr","se","p","events1","events0"))
  fields(m,c("analysis","method","arm","day","n_risk","cum_events","risk_km","cif"))
  fields(b,c("method","covariate","level","kind","n1","n0","arm_n1","arm_n0","value1","value0","sd1","sd0","smd"))
  fields(h,c("bin_lo","bin_hi","n1","n0"));fields(a,c("step","label","n"))
  stopifnot(nrow(a)>0,iscount(a$n),all(diff(a$n)<=0),tail(a$n,1)==cnt$n,
    iscount(h$n1),iscount(h$n0),nrow(h)==20,sum(h$n1)==cnt$n1,sum(h$n0)==cnt$n0,
    all(h$bin_lo==(0:19)/20),all(h$bin_hi==(1:20)/20))
  stopifnot(setequal(unique(q$arm),c(0,1)),all(q$analysis%in%c("ITT","PP")),
    all(q$method%in%c("crude","match","iptw")), "crude"%in%q$method,
    !anyDuplicated(paste(q$analysis,q$method,q$arm)),iscount(q$n),iscount(q$events))
  mets<-unique(q$method);ans<-unique(q$analysis)
  stopifnot(nrow(q)==2*length(mets)*length(ans),nrow(e)==length(mets)*length(ans),
    !anyDuplicated(paste(e$analysis,e$method)),setequal(paste(e$analysis,e$method),paste(q$analysis,q$method)),
    setequal(unique(b$method),mets),!anyDuplicated(paste(b$method,b$covariate,b$level)),all(b$kind%in%c("binary","continuous")))
  stopifnot(setequal(m$day[m$arm==0],m$day[m$arm==1]),all(m$day>=1),iscount(m$day),!anyDuplicated(paste(m$arm,m$analysis,m$method,m$day)))
  allowed_s <- c("ps_model_terms","dropped_covariates","ps_converged","c_statistic","ps_mean1","ps_mean0",
     "match_caliper_logit","match_n1","match_n0","match_unmatched1","iptw_ess1","iptw_ess0","iptw_mean_w1","iptw_mean_w0")
  stopifnot(all(names(s)%in%allowed_s),!anyDuplicated(names(s)))
  if ("match"%in%mets) stopifnot(all(c("match_n1","match_n0","match_unmatched1")%in%names(s)),
     iscount(c(s$match_n1,s$match_n0,s$match_unmatched1)),
     s$match_n1<=cnt$n1,s$match_n0<=cnt$n0,s$match_unmatched1==cnt$n1-s$match_n1)
  for (arm in c(0,1)) for (met in mets) {
    n<-if(met=="match") s[[paste0("match_n",arm)]] else cnt[[paste0("n",arm)]]
    stopifnot(all(q$n[q$arm==arm&q$method==met]==n),
      iscount(b[[paste0("arm_n",arm)]]),all(b[[paste0("arm_n",arm)]][b$method==met]==n))
    x<-b[b$method==met&b$kind=="binary",paste0("n",arm)]
    stopifnot(iscount(x),all(x<=n))
  }
  invisible(TRUE)
}
lk_release <- function(res, k) {
  tryCatch({
    lk_validate_release_contract(res,k)
    lk_linked_release(res,k)
  },error=function(e) lk_stop("release","Aggregate result withheld pending local disclosure review"))
}

lk_release_dq <- function(dq,k,analysis_counts=numeric()) {
  r<-dq$rules
  stopifnot(identical(sort(names(r)),sort(c("rule_id","table","field","check","severity","n_checked","n_fail","pct_fail","status"))),!anyDuplicated(r$rule_id),
    !anyNA(r$table),all(is.finite(r$n_checked)),all(is.finite(r$n_fail)),
    all(r$n_checked>=0),all(r$n_fail>=0))
  o<-lk_primary_release_dq(dq,k)
  # Table/exists checks can set a structural flag rather than a failing
  # row count (n_fail=1 with n_checked=0); never subtract these as counts.
  risk<-FALSE
  for(t in unique(r$table)) {
    ix<-r$table==t
    n<-r$n_checked[ix]; f<-r$n_fail[ix]; row_check<-!r$check[ix]%in%c("table","exists")
    if(any(f[row_check]>n[row_check])) stop("invalid dq")
    p<-n[row_check]-f[row_check]; ff<-f[row_check]
    # Keep the whole related table together when count or possible
    # complements suggest a small cell. Pairwise checks on DQ are
    # intentionally conservative, not a claim rows form nested cohorts.
    # OMOP raw person rows may contain the analysis cohort; do not
    # assert a unique-person identity from row counts. Conservatively hold
    # that related table when a near denominator could expose a small complement.
    linked <- if(t=="person" && length(analysis_counts)) any(lk_small(abs(outer(n,analysis_counts,"-")),k)) else FALSE
    if(linked || any(lk_small(c(n,ff,p,abs(outer(n,n,"-")),abs(outer(ff,ff,"-")),abs(outer(p,p,"-"))),k))) {
      for(nm in c("n_checked","n_fail","pct_fail","status")) o$rules[[nm]][ix]<-NA
      risk<-TRUE
    }
  }
  if(risk)o$overall<-NA_character_
  o$suppressed_cells<-NA_integer_
  o
}
