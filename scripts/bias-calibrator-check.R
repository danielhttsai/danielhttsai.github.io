# Reference values for the Bias Calibrator (/tools/bias-calibrator).
#
#   Rscript scripts/bias-calibrator-check.R      # writes scripts/bias-calibrator-reference.json
#   node scripts/bias-calibrator-check.mjs       # runs src/lib/bias-calibrator.js on the same inputs, compares
#
# Needs EmpiricalCalibration (3.1.4 from CRAN; 3.1.3 started fitNull elsewhere) and
# episensr. The JSON is committed, so the Node half runs without R.

suppressMessages({
  library(EmpiricalCalibration)
  library(episensr)
  library(jsonlite)
})

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
out <- file.path(here, "bias-calibrator-reference.json")

# ---------------------------------------------------------------- empirical calibration
ec_case <- function(name, controls, primary) {
  neg <- controls[controls$trueLogRr == 0, ]
  null <- fitNull(neg$logRr, neg$seLogRr)
  hasPos <- any(controls$trueLogRr != 0)
  model <- if (hasPos) {
    fitSystematicErrorModel(controls$logRr, controls$seLogRr, controls$trueLogRr)
  } else {
    convertNullToErrorModel(null)
  }
  p <- calibrateP(null, primary$logRr, primary$seLogRr)
  ci <- calibrateConfidenceInterval(primary$logRr, primary$seLogRr, model)
  list(
    name = name,
    controls = controls[, c("logRr", "seLogRr", "trueLogRr")],
    primary = primary[, c("logRr", "seLogRr")],
    mu = unname(null[1]), sigma = unname(null[2]),
    ease = computeExpectedAbsoluteSystematicError(null),
    model = unname(as.numeric(model)),
    calP = p,
    ciLogRr = ci$logRr, ciLo = ci$logLb95Rr, ciHi = ci$logUb95Rr
  )
}

ec <- list()
for (d in c("sccs", "caseControl", "cohortMethod")) {
  data(list = d, package = "EmpiricalCalibration")
  x <- get(d)
  ctrl <- data.frame(logRr = x$logRr[x$groundTruth == 0], seLogRr = x$seLogRr[x$groundTruth == 0], trueLogRr = 0)
  # the package's positive control(s), plus every negative control as its own "primary"
  prim <- rbind(x[x$groundTruth == 1, c("logRr", "seLogRr")], x[x$groundTruth == 0, c("logRr", "seLogRr")])
  ec[[length(ec) + 1]] <- ec_case(paste0(d, " (package data, negatives only)"), ctrl, prim)
}
for (d in c("southworthReplication", "grahamReplication")) {
  data(list = d, package = "EmpiricalCalibration")
  x <- get(d)
  ctrl <- x[!is.na(x$trueLogRr), c("logRr", "seLogRr", "trueLogRr")]
  prim <- x[is.na(x$trueLogRr), c("logRr", "seLogRr")]
  ec[[length(ec) + 1]] <- ec_case(paste0(d, " (package data, negatives only)"), ctrl[ctrl$trueLogRr == 0, ], prim)
  ec[[length(ec) + 1]] <- ec_case(paste0(d, " (package data, negative + positive controls)"), ctrl, prim)
}
set.seed(123)
s1 <- simulateControls(n = 50, mean = 0.2, sd = 0.3, seLogRr = runif(50, 0.05, 0.6))
ec[[length(ec) + 1]] <- ec_case("simulated: 50 controls, mean 0.2, sd 0.3", s1, data.frame(logRr = c(0.5, -0.3, 1.2), seLogRr = c(0.1, 0.2, 0.4)))
set.seed(7)
s2 <- simulateControls(n = 30, mean = -0.1, sd = 0, seLogRr = runif(30, 0.1, 0.3))
ec[[length(ec) + 1]] <- ec_case("simulated: 30 controls, no systematic error", s2, data.frame(logRr = c(0.4, 0), seLogRr = c(0.15, 0.3)))
set.seed(99)
s3 <- simulateControls(n = 6, mean = 0.1, sd = 0.15, seLogRr = runif(6, 0.1, 0.4))
ec[[length(ec) + 1]] <- ec_case("simulated: 6 controls", s3, data.frame(logRr = 0.35, seLogRr = 0.12))

# ---------------------------------------------------------------- outcome misclassification
# table layout as episensr: rows = outcome +/-, columns = exposed / unexposed;
# bias = c(Se exposed, Se unexposed, Sp exposed, Sp unexposed)
det_case <- function(name, tab, bias) {
  r <- misclass(tab, type = "outcome", bias_parms = bias)
  list(name = name, a1 = tab[1, 1], n1 = tab[1, 1] + tab[2, 1], a0 = tab[1, 2], n0 = tab[1, 2] + tab[2, 2],
       se1 = bias[1], se0 = bias[2], sp1 = bias[3], sp0 = bias[4],
       A = r$corr_data[1, 1], B = r$corr_data[1, 2],
       RR = unname(r$adj_measures[1, 1]), OR = unname(r$adj_measures[2, 1]),
       obsRR = unname(r$obs_measures[1, ]), obsOR = unname(r$obs_measures[2, ]))
}
ami <- matrix(c(4558, 3428, 46305, 46085), nrow = 2, byrow = TRUE)
cohort <- matrix(c(120, 80, 9880, 9920), nrow = 2, byrow = TRUE)
det <- list(
  det_case("episensr example: AMI death by sex, Se 0.53, Sp 0.99", ami, c(.53, .53, .99, .99)),
  det_case("rare outcome, Se 0.85, Sp 0.998", cohort, c(.85, .85, .998, .998)),
  det_case("differential: Se 0.9 / 0.8, Sp 0.999 / 0.997", cohort, c(.9, .8, .999, .997)),
  det_case("episensr example, differential", ami, c(.6, .5, .995, .99))
)

reps <- 200000
prob_case <- function(name, tab, seca, spca, seexp = NULL, spexp = NULL, corr_se = NULL, corr_sp = NULL) {
  set.seed(2024)
  r <- suppressMessages(probsens(tab, type = "outcome", reps = reps, seca = seca, spca = spca,
                                 seexp = seexp, spexp = spexp, corr_se = corr_se, corr_sp = corr_sp))
  m <- r$adj_measures
  list(name = name, a1 = tab[1, 1], n1 = tab[1, 1] + tab[2, 1], a0 = tab[1, 2], n0 = tab[1, 2] + tab[2, 2],
       seca = seca, spca = spca, seexp = seexp, spexp = spexp, corr_se = corr_se, corr_sp = corr_sp,
       reps = reps, kept = nrow(r$sim_df),
       sysRR = unname(m[1, ]), totRR = unname(m[2, ]), sysOR = unname(m[3, ]), totOR = unname(m[4, ]))
}
prob <- list(
  prob_case("AMI example, beta Se (mean .53), beta Sp (mean .99)", ami,
            list("beta", c(53, 47)), list("beta", c(990, 10))),
  prob_case("rare outcome, trapezoidal Se .75-.95, Sp .996-1", cohort,
            list("trapezoidal", c(.75, .82, .88, .95)), list("trapezoidal", c(.996, .997, .999, 1))),
  prob_case("rare outcome, beta Se and Sp, many draws dropped", cohort,
            list("beta", c(85, 15)), list("beta", c(1724.6, 12.16))),
  prob_case("differential, beta, correlation .8", cohort,
            list("beta", c(90, 10)), list("beta", c(9990, 10)),
            list("beta", c(80, 20)), list("beta", c(9970, 30)), .8, .8)
)

# ---------------------------------------------------------------- distribution functions
xs <- c(-8, -3.2, -1.959964, -0.5, 0, 0.3, 1.7, 4.1, 9)
ps <- c(1e-10, 0.001, 0.025, 0.3, 0.5, 0.8, 0.975, 0.999999)
bb <- list(c(2, 3), c(53, 47), c(990, 10), c(0.7, 1.4), c(4990, 10))
dist <- list(
  pnorm = list(x = xs, v = pnorm(xs)),
  qnorm = list(p = ps, v = qnorm(ps)),
  qbeta = lapply(bb, function(ab) list(a = ab[1], b = ab[2], p = ps[-1], v = qbeta(ps[-1], ab[1], ab[2]))),
  pbeta = lapply(bb, function(ab) { x <- qbeta(c(0.1, 0.5, 0.9), ab[1], ab[2]); list(a = ab[1], b = ab[2], x = x, v = pbeta(x, ab[1], ab[2])) })
)

ref <- list(
  generated = format(Sys.time(), "%Y-%m-%d"),
  R = R.version.string,
  EmpiricalCalibration = as.character(packageVersion("EmpiricalCalibration")),
  episensr = as.character(packageVersion("episensr")),
  ec = ec, det = det, prob = prob, dist = dist
)
writeLines(toJSON(ref, auto_unbox = TRUE, digits = NA, null = "null"), out)
cat("wrote", out, "\n")
