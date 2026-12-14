#!/usr/bin/env Rscript
# Productivity and Costs rules that must hold every quarter. Offline. Run: Rscript collections/productivity/tests/run_tests.R
# Synthetic tables exercise the dating, calendar and identity rules; the saved-run block (skipped when no run is present) checks the builders
# against values BLS printed in the 2026 Q3 revised release (2026-12-08).
suppressPackageStartupMessages({ library(dplyr); library(testthat) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)]); d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) d <- dirname(d); d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R"))
for (f in c("bls_api", "snapshot", "checks", "calc", "charts")) source(file.path(root, "collections/productivity/R", paste0(f, ".R")))
cfg <- yaml::read_yaml(file.path(root, "collections/productivity/config.yml")); reg <- load_registry(root, "productivity"); S <- all_series(cfg)
FIXTURE_RUN <- "run-20261213T225451Z-528f"     # the first saved run: 2026 Q3, revised estimate

# ---- synthetic long table: indexes growing at fixed rates, so every growth rate is known in closed form ------------------------------------------
ref <- as.Date("2026-09-01"); qs <- seq(as.Date("1947-03-01"), ref, by = "3 months"); ms <- seq(as.Date("2006-03-01"), as.Date("2026-11-01"), by = "month")
mk <- function(id, dates, values, periods) data.frame(series_id = id, year = as.integer(format(dates, "%Y")), period = periods, value_raw = ifelse(is.na(values), "-", format(values, nsmall = 3, trim = TRUE)),
  latest = FALSE, footnote_codes = "", month = as.integer(format(dates, "%m")), date = dates, value = values, stringsAsFactors = FALSE)
qp <- function(d) sprintf("Q%02d", as.integer(format(d, "%m")) / 3)
G <- list(nfb_productivity = 1.005, nfb_output = 1.007, nfb_hours = 1.002, nfb_hourly_comp = 1.009, nfb_real_hourly_comp = 1.004, nfb_ulc = 1.004, nfb_deflator = 1.006,
          nfb_labor_share = 0.999, nfc_labor_share = 0.999, eci_wages_private = 1.008)
synth <- function() { out <- list(); n <- length(qs)
  # Nonfinancial corporate components built so the dollar identity holds exactly with shares 0.6 / 0.3 / 0.1 at the 2017 average.
  t17 <- format(qs, "%Y") == "2017"; L <- 60 * 1.005^(seq_len(n)); N <- 30 * 1.004^(seq_len(n)); P <- 10 * 1.008^(seq_len(n)); Pr <- L + N + P
  idx <- function(x) round(100 * x / mean(x[t17]), 3)
  nfc <- list(nfc_ulc = idx(L), nfc_unlc = idx(N), nfc_unit_profits = idx(P), nfc_deflator = idx(Pr))
  for (i in seq_len(nrow(S))) { k <- S$key[i]; id <- S$id[i]
    if (S$family[i] == "ces") { out[[i]] <- mk(id, ms, round(20 * 1.003^seq_along(ms), 2), sprintf("M%02d", as.integer(format(ms, "%m")))); next }
    d <- if (S$family[i] == "eci") qs[qs >= as.Date("2001-03-01")] else qs
    v <- if (!is.null(nfc[[k]])) nfc[[k]] else if (grepl("_qq$", k)) rep(2.0, length(d)) else round(100 * G[[k]]^(seq_along(d) - which(format(d, "%Y-%m") == "2017-06")), 3)
    out[[i]] <- mk(id, d, v, qp(d)) }
  bind_rows(out) }
long0 <- synth(); ctx0 <- make_context(long0, cfg, root, ref, estimate = "revised")

test_that("registry: nine charts, all migrated, each with a builder and a known section; config series are unique", {
  expect_length(reg, 9); expect_true(all(vapply(reg, \(x) identical(x$status, "migrated"), TRUE)))
  for (id in names(reg)) { expect_false(is.null(BUILDERS[[reg[[id]]$calc]]), info = id); expect_true(reg[[id]]$section %in% names(cfg$library$sections), info = id) }
  expect_equal(nrow(S), 17); expect_false(anyDuplicated(S$id) > 0)
  dflt <- yaml::read_yaml(file.path(root, "collections/productivity/briefing_default.yml"))$charts; expect_setequal(dflt, names(reg))
})

test_that("quarters are dated by their last month; monthly AHE averages only complete quarters", {
  expect_equal(quarter_label(as.Date(c("2026-03-01", "2026-12-01"))), c("2026 Q1", "2026 Q4"))
  expect_equal(quarter_end_of(as.Date(c("2026-01-01", "2026-02-01", "2026-03-01", "2026-10-01"))), as.Date(c("2026-03-01", "2026-03-01", "2026-03-01", "2026-12-01")))
  a <- get_q(ctx0, "ahe_private"); expect_equal(max(a$date), ref)                      # October and November 2026 are outside the reference
  m <- long0[long0$series_id == "CES0500000003" & long0$date <= ref, ]; q3 <- mean(m$value[m$date %in% as.Date(c("2026-07-01", "2026-08-01", "2026-09-01"))])
  expect_equal(a$value[a$date == ref], q3)
  part <- long0[!(long0$series_id == "CES0500000003" & long0$date == as.Date("2026-09-01")), ]
  expect_equal(max(monthly_to_quarterly(part[part$date <= ref, ], "CES0500000003")$date), as.Date("2026-06-01"))   # a two-month quarter is dropped, never averaged
  expect_error(make_context(long0, cfg, root, as.Date("2026-08-01")), "last month of a quarter")
})

test_that("structural problems stop the build: a missing quarter, a duplicate, an unparseable value", {
  id <- series_id(cfg, "nfb_productivity")
  expect_error(make_context(long0[!(long0$series_id == id & long0$date == as.Date("1990-06-01")), ], cfg, root, ref), "1990 Q2")
  expect_error(make_context(bind_rows(long0, long0[long0$series_id == id & long0$date == ref, ]), cfg, root, ref), "Duplicate periods")
  junk <- long0; i <- which(junk$series_id == id & junk$date == as.Date("2010-03-01")); junk$value[i] <- NA; junk$value_raw[i] <- "n/a"; expect_error(make_context(junk, cfg, root, ref), "Non-numeric")
  expect_true(any(check_all_series(long0[long0$date <= as.Date("2026-06-01"), ], cfg, ref)$check == "stale"))
})

test_that("growth arithmetic: compound annual rates and k-quarter changes", {
  s <- data.frame(date = seq(as.Date("2000-03-01"), by = "3 months", length.out = 9), value = 100 * 1.01^(0:8))
  expect_equal(annualized_growth(s, s$date[1], s$date[9]), 100 * (1.01^4 - 1)); expect_equal(quarters_between(s$date[1], s$date[9]), 8)
  expect_equal(pct_change(s$value, 4)[5], 100 * (1.01^4 - 1)); expect_true(is.na(pct_change(s$value, 4)[4]))
  expect_error(annualized_growth(s, s$date[9], s$date[1]), "forward"); expect_error(annualized_growth(s, as.Date("1999-12-01"), s$date[9]), "1999 Q4")
})

test_that("the price decomposition recovers the 2017 shares, adds up, and refuses components that do not add to the price", {
  d <- join_q(ctx0, c("nfc_deflator", "nfc_ulc", "nfc_unlc", "nfc_unit_profits")); ds <- decomposition_shares(d)
  L <- 60 * 1.005^(seq_along(d$date)); N <- 30 * 1.004^(seq_along(d$date)); P <- 10 * 1.008^(seq_along(d$date)); t17 <- format(d$date, "%Y") == "2017"
  expect_equal(unname(ds$shares), c(mean(L[t17]), mean(N[t17]), mean(P[t17])) / mean((L + N + P)[t17]), tolerance = 1e-4)
  pc <- price_contributions(d, ds$shares, 4); expect_lt(max(abs(pc$labor + pc$nonlabor + pc$profits - pc$price), na.rm = TRUE), 0.01)
  w <- window_contributions(d, ds$shares, as.Date("2019-12-01"), ref); expect_equal(sum(w[1:3]), w[["price"]], tolerance = 1e-3)
  bad <- d; bad$nfc_unit_profits <- bad$nfc_unit_profits * 1.3; expect_error(decomposition_shares(bad), "identity does not hold|sum to")
})

test_that("every builder runs on the synthetic table, passes the chart-text standard, and names the estimate in its caption", {
  for (id in names(reg)) { out <- BUILDERS[[reg[[id]]$calc]](ctx0, reg[[id]])
    expect_length(check_chart_text(out$spec, cfg$display$byline, caption_lines = reg[[id]]$caption_lines %||% 1), 0)
    expect_match(out$spec$caption, "2026 Q3 \\(revised\\)", info = id); expect_equal(out$summary$latest_observation, "2026-09", info = id) }
  e <- build_prod_eras(ctx0, reg[["prod-eras"]]); expect_equal(e$csv$annual_growth_pct[1], 100 * (1.005^4 - 1), tolerance = 1e-3)
  expect_equal(e$csv$name, c("1948 Q4 to 1973 Q4", "1973 Q4 to 1995 Q4", "1995 Q4 to 2004 Q4", "2004 Q4 to 2019 Q4", "2019 Q4 to now", "2022 Q4 to now"))
  t <- build_prod_vs_trend(ctx0, reg[["prod-vs-trend"]]); expect_equal(t$summary$gap_vs_trend_pct, 0, tolerance = 1e-2)   # constant growth: the actual series IS its trend
  u <- build_ulc_vs_prices(ctx0, reg[["ulc-vs-prices"]]); expect_equal(u$csv$ulc[1], 100); expect_equal(u$csv$price[1], 100)
  stale <- make_context(long0[long0$date <= as.Date("2026-06-01"), ], cfg, root, ref); expect_error(build_prod_quarterly(stale, reg[["prod-quarterly"]]), "before reference quarter")
})

test_that("nonfinancial corporate 1-quarter lag is allowed in preliminary and Q4 releases, and rejected in Q1-Q3 revised", {
  nfc_ids <- S$id[S$family == "nfc"]
  lagged <- long0[!(long0$series_id %in% nfc_ids & long0$date == ref), ]
  # Q3 preliminary: warn (no error), both NFC charts build and disclose the lag in captions.
  f_pre <- check_all_series(lagged, cfg, ref, estimate = "preliminary")
  expect_false(any(f_pre$level == "error"))
  expect_true(all(nfc_ids %in% f_pre$series_id[f_pre$check == "expected_lag"]))
  ctx_pre <- make_context(lagged, cfg, root, ref, estimate = "preliminary")
  nd <- build_nfc_decomposition(ctx_pre, reg[["nfc-price-decomposition"]])
  expect_length(check_chart_text(nd$spec, cfg$display$byline), 0)
  expect_equal(nd$summary$latest_quarter, "2026 Q2"); expect_match(nd$spec$caption, "2026 Q2")
  ls <- build_labor_share(ctx_pre, reg[["labor-share"]])
  expect_length(check_chart_text(ls$spec, cfg$display$byline), 0)
  expect_equal(ls$summary$latest_quarter, "2026 Q3"); expect_equal(ls$summary$nfc_latest_quarter, "2026 Q2")
  expect_match(ls$spec$caption, "2026 Q3 \\(preliminary\\); corporate through 2026 Q2")
  # Q3 revised: 1-quarter lag is an error (stale) and stops the builders.
  f_rev <- check_all_series(lagged, cfg, ref, estimate = "revised")
  expect_true(any(f_rev$level == "error" & f_rev$check == "stale"))
  ctx_rev <- make_context(lagged, cfg, root, ref, estimate = "revised")
  expect_error(build_nfc_decomposition(ctx_rev, reg[["nfc-price-decomposition"]]), "before reference quarter")
  expect_error(build_labor_share(ctx_rev, reg[["labor-share"]]), "before reference quarter")
  # Revised-estimate canary probes in refresh.R must all be pinned in config.yml.
  rf <- readLines(file.path(root, "collections/productivity/scripts/refresh.R"))
  m <- regmatches(rf, gregexpr("PRS[0-9]{8}", rf))
  probe_line <- rf[grepl("^REVISION_PROBES <-", rf)]
  probes <- regmatches(probe_line, gregexpr("PRS[0-9]{8}", probe_line))[[1]]
  expect_gte(length(probes), 5L); expect_true(all(probes %in% S$id))
})

run_dir <- file.path(runs_dir(root), FIXTURE_RUN)
test_that("saved run: the builders reproduce BLS's printed 2026 Q3 figures (revised release, 2026-12-08)", {
  skip_if_not(dir.exists(run_dir), "fixture run not present")
  run <- load_run(root, FIXTURE_RUN); expect_length(verify_run_hashes(run_dir), 0); expect_true(same_series(run$long, replay_raw(run_dir)))
  ctx <- make_context(run$long, cfg, root, as.Date(paste0(run$manifest$reference_month, "-01")), run$manifest$estimate)
  q <- build_prod_quarterly(ctx, reg[["prod-quarterly"]])$summary; expect_equal(q$qq_annualized_pct, 4.9); expect_equal(round(q$yoy_pct, 1), 2.4)   # BLS: 4.9 and 2.4 (PRS85006091)
  u <- build_ulc_growth(ctx, reg[["ulc-growth"]])$summary; expect_equal(u$qq_annualized_pct, -2.0); expect_equal(round(u$yoy_pct, 1), 1.8)            # BLS: -2.0 and 1.8 (PRS85006111)
  s <- build_ulc_vs_prices(ctx, reg[["ulc-vs-prices"]])$summary; ls <- build_labor_share(ctx, reg[["labor-share"]])$summary
  expect_equal(s$implied_labor_share_change_pct, ls$nfb_change_since_2019q4_pct, tolerance = 0.01)   # labor share = ULC / price, two routes to the same number
  n <- build_nfc_decomposition(ctx, reg[["nfc-price-decomposition"]])$summary; expect_lt(n$identity_max_resid, 0.01); expect_equal(sum(unlist(n$shares_2017)), 1, tolerance = 0.002)
})
