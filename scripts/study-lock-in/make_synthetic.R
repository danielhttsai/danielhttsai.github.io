# Synthetic NHIRD-format data for testing Study Lock-in, plus the same people
# as OMOP CDM v5.4 tables. Field names and layouts follow the NHIRD data
# dictionary (current layout): H_NHI_OPDTE (CD), H_NHI_OPDTO (OO),
# H_NHI_IPDTE (DD), H_NHI_DRUGE (GD), H_NHI_DRUGO (GO), H_NHI_ENROL (ID),
# H_OST_DEATH (death). ALL DATA ARE SIMULATED.
#   Rscript make_synthetic.R <out_dir> <codes.csv> [n=20000] [seed=20261130]
# True effect built in: SGLT2i vs DPP-4i hazard ratio for MACE = 0.75,
# confounded by age, heart failure, CKD and calendar year.
a <- commandArgs(trailingOnly = TRUE)
out <- a[1]; codes <- read.csv(a[2], colClasses = "character")
N <- if (length(a) >= 3) as.integer(a[3]) else 20000L
set.seed(if (length(a) >= 4) as.integer(a[4]) else 20261130L)
dir.create(file.path(out, "nhird"), recursive = TRUE, showWarnings = FALSE)
dir.create(file.path(out, "omop"), recursive = TRUE, showWarnings = FALSE)
d <- function(x) as.Date(x)
fmt <- function(x) format(x, "%Y%m%d")
rdate <- function(n, lo, hi) d(lo) + floor(runif(n) * as.numeric(d(hi) - d(lo) + 1))
icd <- function(dt, c10, c9) ifelse(dt >= d("2016-01-01"), c10, c9)
pick <- function(cls, n) { p <- codes$code[codes$class == cls]; p[sample.int(length(p), n, replace = TRUE)] }

# ---- people ------------------------------------------------------------------
id <- sprintf("SYN%09d", seq_len(N))
sex <- ifelse(runif(N) < 0.55, 1L, 2L)
age17 <- pmin(95, pmax(30, round(rnorm(N, 62, 11))))
by <- 2017L - age17
obs_start <- ifelse(runif(N) < 0.9, d("2012-01-01"), rdate(N, "2013-01-01", "2019-12-01"))
obs_start <- as.Date(format(as.Date(obs_start, origin = "1970-01-01"), "%Y-%m-01"))
leave <- runif(N) < 0.05
obs_end <- ifelse(leave, rdate(N, "2018-01-01", "2022-11-01"), d("2022-12-01"))
obs_end <- pmax(as.Date(obs_end, origin = "1970-01-01"), obs_start + 400)
obs_end <- as.Date(format(obs_end, "%Y-%m-01"))  # first of last enrolled month
lin <- function(b0, b) plogis(b0 + b * (age17 - 62))
hf <- runif(N) < lin(-2.6, 0.05); ckd <- runif(N) < lin(-2.1, 0.04); mi <- runif(N) < lin(-3.0, 0.04)
st <- runif(N) < lin(-2.9, 0.05); af <- runif(N) < lin(-3.2, 0.06); htn <- runif(N) < lin(0.3, 0.04)
lip <- runif(N) < lin(0.2, 0.01); t1d <- runif(N) < 0.00012; esrd <- runif(N) < 0.00015
has_t2d <- runif(N) < 0.97
on_met <- runif(N) < 0.7; on_su <- runif(N) < 0.3; on_ins <- runif(N) < 0.12; on_stat <- runif(N) < 0.6; on_raas <- runif(N) < 0.5

# ---- initiation ----------------------------------------------------------------
starts <- runif(N) < 0.8
t0 <- rdate(N, "2015-06-01", "2021-12-31")
t0 <- pmax(t0, obs_start + 30)
yr <- as.integer(format(t0, "%Y"))
p_sglt2 <- plogis(-0.2 - 0.035 * (age17 - 62) + 0.5 * hf - 0.3 * ckd + 0.25 * (yr - 2017) + 0.2 * (sex == 1))
arm <- ifelse(runif(N) < p_sglt2, "sglt2", "dpp4")
both0 <- runif(N) < 0.01
starts <- starts & t0 < obs_end
# ---- fills (refills, discontinuation, switching) --------------------------------
F_i <- list(); F_d <- list(); F_c <- list(); F_s <- list()
for (i in which(starts)) {
  dt <- as.numeric(t0[i]); cls <- arm[i]; k <- 0
  dd_ <- numeric(0); cc_ <- character(0); ss_ <- integer(0)
  repeat {
    k <- k + 1
    ds <- sample(c(28L, 30L, 84L), 1, prob = c(0.5, 0.2, 0.3))
    dd_[k] <- dt; ss_[k] <- ds; cc_[k] <- if (k == 1 && both0[i]) "both" else cls
    if (runif(1) > 0.93 || k > 80) break
    if (runif(1) < 0.015) cls <- ifelse(cls == "sglt2", "dpp4", "sglt2")
    dt <- dt + ds + sample(-3:12, 1)
    if (dt > as.numeric(obs_end[i]) + 27) break
  }
  F_i[[i]] <- rep(i, k); F_d[[i]] <- dd_; F_c[[i]] <- cc_; F_s[[i]] <- ss_
}
fcls <- unlist(F_c)
fcode <- character(length(fcls))
for (cl in unique(fcls)) fcode[fcls == cl] <- pick(cl, sum(fcls == cl))
fills <- data.frame(id = id[unlist(F_i)], date = as.Date(unlist(F_d), origin = "1970-01-01"), code = fcode,
                    days = unlist(F_s), stringsAsFactors = FALSE)
# other diabetes and CV drugs, a few fills per person around the year before initiation
od <- list()
for (nm in c("metformin", "su", "insulin", "statin", "raas")) {
  on <- switch(nm, metformin = on_met, su = on_su, insulin = on_ins, statin = on_stat, raas = on_raas)
  w <- which(on & starts)
  n <- length(w) * 3
  if (n == 0) next
  ii <- rep(w, each = 3)
  od[[nm]] <- data.frame(id = id[ii], date = t0[ii] - sample(20:330, n, TRUE), code = pick(nm, n), days = 28L)
}
fills <- rbind(fills, do.call(rbind, od))
fills <- fills[fills$date >= obs_start[match(fills$id, id)], ]

# ---- outcomes ------------------------------------------------------------------
lam <- 0.03 * exp(0.04 * (age17 - 62) + 0.6 * hf + 0.4 * ckd + 0.5 * mi + 0.4 * st + 0.2 * (sex == 1))
lam <- lam * ifelse(arm == "sglt2", 0.75, 1)
t_ev <- rexp(N, lam) * 365.25
t_dth <- rexp(N, 0.012 * exp(0.07 * (age17 - 62) + 0.3 * hf)) * 365.25
base <- ifelse(starts, t0, rdate(N, "2016-01-01", "2021-12-31"))
base <- pmax(as.Date(base, origin = "1970-01-01"), obs_start + 1)
ev_date <- base + ceiling(t_ev); dth_date <- base + ceiling(t_dth)
end_obs <- as.Date(sapply(obs_end, function(x) seq(x, by = "month", length.out = 2)[2] - 1), origin = "1970-01-01")
ev_type <- sample(c("mi", "stroke", "cvdeath"), N, TRUE, prob = c(0.4, 0.35, 0.25))
ev_ok <- ev_date <= pmin(end_obs, dth_date)
cvd <- ev_ok & ev_type == "cvdeath"
dth_ok <- dth_date <= end_obs
death <- rbind(data.frame(id = id[cvd], date = ev_date[cvd], cause = sample(c("I219", "I500", "I639", "I251"), sum(cvd), TRUE)),
               data.frame(id = id[dth_ok], date = dth_date[dth_ok], cause = sample(c("C349", "J189", "N179", "C220", "E119"), sum(dth_ok), TRUE)))
death <- death[order(death$id, death$date), ]; death <- death[!duplicated(death$id), ]
dd_of <- death$date[match(id, death$id)]
end_life <- pmin(end_obs, dd_of, na.rm = TRUE)
fills <- fills[fills$date <= end_life[match(fills$id, id)], ]

# ---- outpatient visits (CD) ----------------------------------------------------
nv <- rpois(N, 4 * pmax(0, as.numeric(end_life - obs_start)) / 365.25)
vi <- rep(seq_len(N), nv)
vd <- obs_start[vi] + floor(runif(length(vi)) * as.numeric(end_life[vi] - obs_start[vi] + 1))
vis <- data.frame(id = id[vi], date = vd, i = vi)
fv <- data.frame(id = fills$id, date = fills$date, i = match(fills$id, id))
fv <- fv[!duplicated(fv[, c("id", "date")]), ]
vis <- rbind(vis, fv)
vis <- vis[!duplicated(vis[, c("id", "date")]), ]
vis <- vis[order(vis$i, vis$date), ]
nvv <- nrow(vis)
cond_code <- function(flag, c10, c9) ifelse(flag[vis$i] & runif(nvv) < 0.5, icd(vis$date, c10, c9), "")
dx1 <- ifelse(has_t2d[vis$i] & runif(nvv) < 0.85, icd(vis$date, "E119", "25000"), icd(vis$date, "I10", "4019"))
cands <- cbind(cond_code(hf, "I509", "4280"), cond_code(ckd, "N183", "5853"), cond_code(mi, "I252", "412"),
               cond_code(st, "I639", "43491"), cond_code(af, "I480", "42731"), cond_code(htn, "I10", "4019"),
               cond_code(lip, "E785", "2724"),
               ifelse(t1d[vis$i] & vis$date >= d("2016-01-01") & runif(nvv) < 0.5, "E109", ""),
               ifelse(esrd[vis$i] & vis$date >= d("2016-01-01") & runif(nvv) < 0.5, "N186", ""))
pick2 <- matrix("", nvv, 2)
for (j in seq_len(ncol(cands))) {
  x <- cands[, j]; has <- nzchar(x)
  two <- has & nzchar(pick2[, 1]) & !nzchar(pick2[, 2]); pick2[two, 2] <- x[two]
  one <- has & !nzchar(pick2[, 1]); pick2[one, 1] <- x[one]
}
nhosp <- sprintf("H%07d", sample.int(400, nvv, TRUE))
fee_ym <- as.integer(format(vis$date, "%Y%m"))
cd <- data.frame(HOSP_ID = nhosp, FEE_YM = fee_ym, APPL_TYPE = "1", APPL_DATE = format(vis$date + 20, "%Y%m%d"),
                 CASE_TYPE = sample(c("01", "04", "09"), nvv, TRUE, prob = c(0.5, 0.45, 0.05)), SEQ_NO = seq_len(nvv),
                 FUNC_DATE = fmt(vis$date), ID = vis$id, ICD9CM_CODE = dx1, ICD9CM_CODE1 = pick2[, 1], ICD9CM_CODE2 = pick2[, 2],
                 DRUG_DAYS = 0L, ID_S = sex[vis$i], stringsAsFactors = FALSE)
# ---- drug orders: 60% in-house (OO), 40% at a contracted pharmacy (GD + GO) -----
fk <- paste(fills$id, fills$date)
vk <- paste(cd$ID, vis$date)
fi <- match(fk, vk)
inhouse <- runif(nrow(fills)) < 0.6
oo <- data.frame(HOSP_ID = cd$HOSP_ID[fi], FEE_YM = cd$FEE_YM[fi], APPL_TYPE = "1", APPL_DATE = cd$APPL_DATE[fi],
                 CASE_TYPE = cd$CASE_TYPE[fi], SEQ_NO = cd$SEQ_NO[fi], ORDER_SEQ_NO = 1L, ORDER_TYPE = "1",
                 ORDER_CODE = fills$code, ORDER_DRUG_DAY = fills$days, DRUG_NUM = 1)[inhouse, ]
cd$DRUG_DAYS[fi[inhouse]] <- pmax(cd$DRUG_DAYS[fi[inhouse]], fills$days[inhouse])
ph <- which(!inhouse)
gd <- data.frame(HOSP_ID = sprintf("P%07d", sample.int(300, length(ph), TRUE)), FEE_YM = as.integer(format(fills$date[ph], "%Y%m")),
                 APPL_TYPE = "1", APPL_DATE = format(fills$date[ph] + 25, "%Y%m%d"), CASE_TYPE = sample(c("1", "2"), length(ph), TRUE),
                 SEQ_NO = seq_along(ph), FUNC_DATE = fmt(fills$date[ph]), ID = fills$id[ph], DRUG_DAYS = fills$days[ph])
go <- data.frame(FEE_YM = gd$FEE_YM, APPL_TYPE = "1", APPL_DATE = gd$APPL_DATE, CASE_TYPE = gd$CASE_TYPE, SEQ_NO = gd$SEQ_NO,
                 HOSP_ID = gd$HOSP_ID, ORDER_CODE = fills$code[ph], DRUG_NUM = 1, ORDER_SEQ_NO = 1L, ORDER_TYPE = "1")
# ---- admissions (DD) -------------------------------------------------------------
hosp_ev <- ev_ok & ev_type != "cvdeath"
adm <- data.frame(i = which(hosp_ev), date = ev_date[hosp_ev],
                  code = ifelse(ev_type[hosp_ev] == "mi", "I214", "I634"))
nr <- rpois(N, 0.06 * pmax(0, as.numeric(end_life - obs_start)) / 365.25)
ri <- rep(seq_len(N), nr)
rd <- obs_start[ri] + floor(runif(length(ri)) * as.numeric(end_life[ri] - obs_start[ri] + 1))
adm <- rbind(adm, data.frame(i = ri, date = rd, code = icd(rd, sample(c("J189", "N390", "K921", "S7200"), length(ri), TRUE), "486")))
# a secondary MI code on some unrelated admissions, which a primary-position outcome must ignore
sec <- ifelse(runif(nrow(adm)) < 0.03, "I214", icd(adm$date, "E119", "25000"))
dd <- data.frame(HOSP_ID = sprintf("H%07d", sample.int(80, nrow(adm), TRUE)), FEE_YM = as.integer(format(adm$date, "%Y%m")), APPL_TYPE = "1",
                 APPL_DATE = format(adm$date + 30, "%Y%m%d"), CASE_TYPE = "5", SEQ_NO = seq_len(nrow(adm)), ID = id[adm$i],
                 IN_DATE = fmt(adm$date), ICD9CM_CODE = adm$code, ICD9CM_CODE1 = sec, ICD9CM_CODE2 = "", ICD9CM_CODE3 = "",
                 ICD9CM_CODE4 = "", ID_S = sex[adm$i])
# ---- enrolment (one row per premium month at start, each January, and last) ----
y0 <- as.integer(format(obs_start, "%Y")); y1 <- as.integer(format(obs_end, "%Y"))
nj <- y1 - y0
ji <- rep(seq_len(N), nj)
jan <- (y0[ji] + sequence(nj)) * 100L + 1L
en <- data.frame(i = c(seq_len(N), ji, seq_len(N)),
                 PREM_YM = c(as.integer(format(obs_start, "%Y%m")), jan, as.integer(format(obs_end, "%Y%m"))))
en <- en[!duplicated(en), ]
en <- en[order(en$i, en$PREM_YM), ]
en <- data.frame(PREM_YM = en$PREM_YM, ID = id[en$i], ID_S = sex[en$i], ID_BIRTH_Y = sprintf("%04d", by[en$i]))
dth <- data.frame(ID = death$id, SEX = sex[match(death$id, id)], D_DATE = fmt(death$date), ICD10 = death$cause)

w <- function(x, f) write.csv(x, file.path(out, "nhird", f), row.names = FALSE, na = "")
w(cd, "H_NHI_OPDTE.csv"); w(oo, "H_NHI_OPDTO.csv"); w(dd, "H_NHI_IPDTE.csv"); w(gd, "H_NHI_DRUGE.csv")
w(go, "H_NHI_DRUGO.csv"); w(en, "H_NHI_ENROL.csv"); w(dth, "H_OST_DEATH.csv")

# ---- the same people as OMOP CDM v5.4 --------------------------------------------
pid <- match(id, id)
person <- data.frame(person_id = pid, gender_concept_id = ifelse(sex == 1, 8507L, 8532L), year_of_birth = by)
op <- data.frame(observation_period_id = pid, person_id = pid, observation_period_start_date = obs_start,
                 observation_period_end_date = pmin(end_obs, end_obs))
vcd <- data.frame(visit_occurrence_id = seq_len(nrow(cd)), person_id = match(cd$ID, id), visit_concept_id = 9202L,
                  visit_start_date = as.Date(cd$FUNC_DATE, "%Y%m%d"))
vdd <- data.frame(visit_occurrence_id = nrow(cd) + seq_len(nrow(dd)), person_id = match(dd$ID, id), visit_concept_id = 9201L,
                  visit_start_date = as.Date(dd$IN_DATE, "%Y%m%d"))
visit <- rbind(vcd, vdd)
mkc <- function(v, codes, status) {
  data.frame(person_id = v$person_id, condition_start_date = v$visit_start_date, condition_source_value = codes,
             condition_status_concept_id = status, visit_occurrence_id = v$visit_occurrence_id)
}
cond <- rbind(mkc(vcd, cd$ICD9CM_CODE, 32902L), mkc(vcd, cd$ICD9CM_CODE1, 32908L), mkc(vcd, cd$ICD9CM_CODE2, 32908L),
              mkc(vdd, dd$ICD9CM_CODE, 32902L), mkc(vdd, dd$ICD9CM_CODE1, 32908L))
cond <- cond[nzchar(cond$condition_source_value), ]
icd_codes <- sort(unique(cond$condition_source_value))
icd_voc <- ifelse(grepl("^[0-9]", icd_codes), "ICD9CM", "ICD10CM")
cond$condition_source_concept_id <- 2000000L + match(cond$condition_source_value, icd_codes)
cond$condition_occurrence_id <- seq_len(nrow(cond))
cond$condition_concept_id <- 0L
drug_codes <- sort(unique(fills$code))
de <- data.frame(drug_exposure_id = seq_len(nrow(fills)), person_id = match(fills$id, id),
                 drug_concept_id = 3000000L + match(fills$code, drug_codes), drug_exposure_start_date = fills$date,
                 drug_exposure_end_date = fills$date + fills$days - 1, days_supply = fills$days)
deathom <- data.frame(person_id = match(death$id, id), death_date = death$date, cause_source_value = death$cause)
atcs <- sort(unique(unlist(strsplit(codes$comp_atcs[codes$code %in% drug_codes], "|", fixed = TRUE))))
lv <- sort(unique(unlist(lapply(atcs, function(x) substring(x, 1, c(1, 3, 4, 5, 7)[c(1, 3, 4, 5, 7) <= nchar(x)])))))
concept <- rbind(
  data.frame(concept_id = 1000000L + seq_along(lv), concept_code = lv, vocabulary_id = "ATC", concept_class_id = "ATC"),
  data.frame(concept_id = 2000000L + seq_along(icd_codes), concept_code = icd_codes, vocabulary_id = icd_voc, concept_class_id = "Code"),
  data.frame(concept_id = 3000000L + seq_along(drug_codes), concept_code = drug_codes, vocabulary_id = "RxNorm", concept_class_id = "Clinical Drug"))
anc <- do.call(rbind, lapply(seq_along(drug_codes), function(j) {
  ca <- strsplit(codes$comp_atcs[match(drug_codes[j], codes$code)], "|", fixed = TRUE)[[1]]
  ids <- which(vapply(lv, function(l) any(startsWith(ca, l)), TRUE))
  if (!length(ids)) return(NULL)
  data.frame(ancestor_concept_id = 1000000L + ids, descendant_concept_id = 3000000L + j)
}))
wo <- function(x, f) write.csv(x, file.path(out, "omop", f), row.names = FALSE, na = "")
wo(person, "person.csv"); wo(op, "observation_period.csv"); wo(visit, "visit_occurrence.csv")
wo(cond, "condition_occurrence.csv"); wo(de, "drug_exposure.csv"); wo(deathom, "death.csv")
wo(concept, "concept.csv"); wo(anc, "concept_ancestor.csv")
cat(sprintf("people %d, initiators %d, CD %d, OO %d, GD %d, DD %d, deaths %d, MACE (true) %d\n",
            N, sum(starts), nrow(cd), nrow(oo), nrow(gd), nrow(dd), nrow(death), sum(ev_ok)))
