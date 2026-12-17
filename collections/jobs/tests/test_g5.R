# Group G5 (CPS gross flows) acceptance tests. Offline: reads only retained runs and the verbatim
# legacy snapshots. Run via: Rscript collections/jobs/tests/run_tests.R
# Parity = the ORIGINAL legacy statements (extracted verbatim from collections/jobs/support/legacy_snapshot) and the
# adapted calculation are run on the SAME frozen input; only the network call is replaced by a stub.

suppressPackageStartupMessages({ library(testthat); library(dplyr); library(tidyr); library(lubridate); library(scales) })
ROOT <- Sys.getenv("DASH_ROOT", unset = normalizePath(file.path(dirname(sys.frame(1)$ofile %||% "."), "../../..")))
FL <- new.env(parent = globalenv())     # private env: other groups also define build_chart()
source(file.path(ROOT, "collections/_shared/R/utils.R"), local = FL)
source(file.path(ROOT, "collections/jobs/R/checks.R"), local = FL)
source(file.path(ROOT, "collections/jobs/R/calculations/flows.R"), local = FL)
SNAP <- file.path(ROOT, "collections/jobs/support/legacy_snapshot")
ALL_IDS <- c(unname(FL$FLOW_IDS), unname(FL$STOCK_IDS))

flows_run <- function() {   # newest run containing all 16 flow/stock series
  runs <- sort(list.files(file.path(ROOT, "collections/jobs/data/runs"), pattern = "^run-"), decreasing = TRUE)
  for (r in runs) { f <- file.path(ROOT, "collections/jobs/data/runs", r, "series_long.csv"); if (!file.exists(f)) next
    d <- read.csv(f, stringsAsFactors = FALSE); if (all(ALL_IDS %in% d$series_id)) return(r) }
  NA_character_ }
RUN <- flows_run()
skip_no_run <- function() skip_if(is.na(RUN), "no retained run with all 16 flow/stock series")
load_long <- function(id = RUN) { d <- read.csv(file.path(ROOT, "collections/jobs/data/runs", id, "series_long.csv"), stringsAsFactors = FALSE)
  d$date <- as.Date(d$date); d$value <- as.numeric(d$value); d }

# blsR::get_n_series_table(tidy = TRUE) stand-in over the frozen run: int year, int month, character values
# (shape confirmed against a live blsR call on 2026-11-05).
make_stub <- function(long) function(ids, api_key = NULL, start_year = NULL, end_year = NULL, tidy = TRUE, ...) {
  x <- long[long$series_id %in% ids & long$year >= start_year & long$year <= end_year, ]
  w <- x |> mutate(month = as.integer(month(date))) |> select(year, month, series_id, value_raw) |>
    pivot_wider(names_from = series_id, values_from = value_raw)
  w <- w[order(w$year, w$month), c("year", "month", intersect(ids, names(w)))]
  tibble::as_tibble(w)
}
eval_legacy <- function(file, env, keep = NULL, drop_calls = c("source", "library")) {
  exprs <- parse(file.path(SNAP, file), keep.source = FALSE)
  for (e in exprs) {
    head <- if (is.call(e) && as.character(e[[1]])[1] %in% c("<-", "=")) {
      tgt <- e[[2]]; while (is.call(tgt)) tgt <- tgt[[2]]      # `x$y <- ...` and `x[i] <- ...` belong to x
      as.character(tgt)[1] } else ""
    if (is.call(e) && as.character(e[[1]])[1] %in% drop_calls) next
    if (!is.null(keep) && !(head %in% keep)) next
    eval(e, envir = env)
  }
  invisible(env)
}

# ---- 1. Baseline parity: data layer (scripts/flows_data.R) ----------------------------------
# Fragment path that survives retirement: live registry first, then jobs/retired_charts/ (retired charts keep their calc + parity tests).
chart_yml <- function(id) { p <- file.path(ROOT, "collections/jobs/charts", paste0(id, ".yml")); if (file.exists(p)) p else file.path(ROOT, "collections/jobs/retired_charts", paste0(id, ".yml")) }

test_that("adapted flows data layer equals the ORIGINAL flows_data.R statements on identical frozen input", {
  skip_no_run(); long <- load_long(); long$year <- lubridate::year(long$date)
  env <- new.env(parent = globalenv()); env$get_n_series_table <- make_stub(long)
  env$bls_set_key <- function(...) invisible(NULL); env$bls_get_key <- function() "stub"
  capture.output(suppressMessages(eval_legacy("flows_data.R", env)))   # legacy prints diagnostics
  mine <- FL$flows_data_calc(FL$to_wide_calendar(load_long(), ALL_IDS))
  cols <- setdiff(names(env$dat), "date")
  expect_equal(nrow(mine$dat), nrow(env$dat))
  expect_equal(mine$dat$date, env$dat$date)
  for (cn in cols) expect_equal(mine$dat[[cn]], env$dat[[cn]], tolerance = 1e-12, info = cn)
  for (cn in setdiff(names(env$rates), "date")) expect_equal(mine$rates[[cn]], env$rates[[cn]], tolerance = 1e-12, info = cn)
  expect_equal(mine$latest, env$latest)
})

# ---- 2. Parity: four-flow chart and unemployed-to-NLF (10_flows_4_types.R) -----------------
test_that("four-flow chart data equals the ORIGINAL 10_flows_4_types.R statements on identical frozen input", {
  skip_no_run(); long <- load_long(); long$year <- lubridate::year(long$date)
  env <- new.env(parent = globalenv()); env$get_n_series_table <- make_stub(long); env$bls_get_key <- function() "stub"
  # `unrate` is a global built by the legacy driver (00_run_monthly.R load_headline_jobs_data): same statements
  # for the columns used here (LNS11000000 numeric, unrate = U / LF, year, month).
  u <- long |> filter(series_id %in% c("LNS13000000", "LNS11000000"), year >= 2011) |>
    mutate(month = as.integer(month(date))) |> select(year, month, series_id, value) |>
    pivot_wider(names_from = series_id, values_from = value) |> arrange(year, month) |>
    mutate(unrate = LNS13000000 / LNS11000000, date = as.Date(paste0(year, "/", month, "/", 1)))
  env$unrate <- u
  suppressMessages(eval_legacy("10_flows_4_types.R", env, keep = c("offset", "title_flows_g1", "start_year", "label_horizon",
    "in_out_unrate", "flows_lookup", "flows_raw", "MI_dates", "lf", "flows", "u_to_nlf")))
  cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  ch <- yaml::read_yaml(file.path(ROOT, "collections/jobs/charts/jobs-flows-four-types.yml"))
  ids <- vapply(ch$series, \(s) s$id, character(1))
  out <- FL$build_chart(load_long(), ch, cfg, list(reference_month = "2026-09"))
  m <- out$csv; map <- c(LNS17100000 = "unemployed_to_employed_pct_lf", LNS17400000 = "employed_to_unemployed_pct_lf",
                         LNS17600000 = "not_in_lf_to_unemployed_pct_lf", LNS17900000 = "unemployed_to_not_in_lf_pct_lf")
  for (sid in names(map)) {
    leg <- env$flows |> filter(series_id == sid) |> arrange(date)
    expect_equal(m$date, leg$date); expect_equal(m[[map[[sid]]]] / 100, leg$value, tolerance = 1e-12, info = sid)
  }
  legu <- env$lf |> arrange(date)
  expect_equal(m$change_in_unemployment_rate_pp / 100, legu$u_change, tolerance = 1e-12)
  # unemployed -> NLF standalone
  leg2 <- env$u_to_nlf |> arrange(date)
  mine2 <- FL$build_chart(load_long(), yaml::read_yaml(file.path(ROOT, "collections/jobs/charts/jobs-u-to-nlf.yml")), cfg, list(reference_month = "2026-09"))$csv
  mine2 <- mine2[mine2$date >= as.Date("2022-01-01"), ]
  expect_equal(mine2$date, leg2$date); expect_equal(mine2$unemployed_to_not_in_lf_pct_lf / 100, leg2$value, tolerance = 1e-12)
})

# ---- 3. Parity: exact-decomposition chart (10b chart 3) ------------------------------------
test_that("flow-contribution channels equal the ORIGINAL 10b `chan` statements; five pieces sum to the change", {
  skip_no_run(); long <- load_long(); long$year <- lubridate::year(long$date)
  env <- new.env(parent = globalenv()); env$get_n_series_table <- make_stub(long)
  env$bls_set_key <- function(...) invisible(NULL); env$bls_get_key <- function() "stub"
  capture.output(suppressMessages(eval_legacy("flows_data.R", env)))
  eval_legacy("10b_flows_deep_dive.R", env, keep = c("CH", "chan"))
  cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  out <- FL$build_chart(load_long(), yaml::read_yaml(file.path(ROOT, "collections/jobs/charts/jobs-flow-contributions.yml")), cfg, list(reference_month = "2026-09"))
  leg <- env$chan |> filter(date >= as.Date("2022-01-01")) |> arrange(date); m <- out$csv
  expect_equal(m$date, leg$date)
  pairs <- c(employed_to_unemployed_pp = env$CH[1], not_in_lf_to_unemployed_pp = env$CH[2], unemployed_to_employed_pp = env$CH[3],
             unemployed_to_not_in_lf_pp = env$CH[4], remainder_pp = env$CH[5], change_in_unemployment_rate_pp = "du_act")
  for (k in names(pairs)) expect_equal(m[[k]] / 100, leg[[pairs[[k]]]], tolerance = 1e-12, info = k)
  tot <- rowSums(m[, c("employed_to_unemployed_pp", "not_in_lf_to_unemployed_pp", "unemployed_to_employed_pp",
                       "unemployed_to_not_in_lf_pp", "remainder_pp")]); ok <- !is.na(tot)
  expect_lt(max(abs(tot[ok] - m$change_in_unemployment_rate_pp[ok])), 1e-9)
})

# ---- 4. Parity: bathtub in/out with gap-safe 3-month averages (10c charts 1-2) ----------------
test_that("tub in/out series and 3-month averages equal the ORIGINAL 10c statements", {
  skip_no_run(); long <- load_long(); long$year <- lubridate::year(long$date)
  env <- new.env(parent = globalenv()); env$get_n_series_table <- make_stub(long)
  env$bls_set_key <- function(...) invisible(NULL); env$bls_get_key <- function() "stub"
  capture.output(suppressMessages(eval_legacy("flows_data.R", env)))
  eval_legacy("10c_flows_bathtub.R", env, keep = c("add_gap_groups", "rollk", "tubs", "REF19"))
  src <- readLines(file.path(SNAP, "10c_flows_bathtub.R"))
  i0 <- grep("^    filter\\(!is.na\\(inflow\\)\\) %>%", src); i1 <- grep("^  rng <- diff", src)
  body <- c("function(d) {", "  dd <- d %>%", src[i0:(i1 - 1)], "  dd", "}")      # ORIGINAL pipeline from inside tub_flow_chart
  leg_prep <- eval(parse(text = paste(body, collapse = "\n")), envir = env)
  cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  for (which in c("u", "lf")) {
    id <- if (which == "u") "jobs-tub-unemployment" else "jobs-tub-laborforce"
    out <- FL$build_chart(load_long(), yaml::read_yaml(chart_yml(id)), cfg, list(reference_month = "2026-09"))
    leg <- env$tubs |> filter(date >= as.Date("2022-01-01")) |>
      transmute(date, inflow = .data[[paste0(which, "_in")]], outflow = .data[[paste0(which, "_out")]]) |> leg_prep()
    m <- out$csv[out$csv$date %in% leg$date, ]
    expect_equal(m$date, leg$date, info = which)
    expect_equal(m$inflow_3mo_k, leg$in3, tolerance = 1e-9, info = paste(which, "in3"))
    expect_equal(m$outflow_3mo_k, leg$out3, tolerance = 1e-9, info = paste(which, "out3"))
    expect_equal(m$inflow_k, leg$inflow, info = paste(which, "inflow"))
    ref <- out$spec$ref_lines; expect_equal(ref[[1]]$value, round(env$REF19[[paste0(which, "_in")]], 2))
  }
})

# ---- 5. Economic invariants ---------------------------------------------------------------
test_that("flow identity, stock reconciliation and residual diagnostics hold on retained data", {
  skip_no_run(); w <- FL$to_wide_calendar(load_long(), ALL_IDS); fd <- FL$flows_data_calc(w); dat <- fd$dat
  expect_lt(FL$decomposition_error_pp(dat), 1e-9)                                  # exact identity (algebra)
  # Identity alone is not validation: independent reconciliation of flows to published stocks.
  chk <- FL$flow_source_checks(w, as.Date("2026-09-01"))
  expect_equal(sum(chk$level == "error"), 0)
  gaps <- chk$value[grepl("^reconcile_", chk$check)]; expect_true(all(gaps <= FL$RECON_TOL_K)); expect_true(all(gaps >= 0))
  # Marginal inflows are part of the stocks: dropping them must break reconciliation by orders of magnitude.
  w2 <- w; w2[[FL$FLOW_IDS[["MI_E"]]]] <- 0
  expect_true(any(FL$flow_source_checks(w2, NULL)$level == "error"))
  # Reconstructed labor force: LF = E + U exactly (published LF may differ by 1k rounding).
  d <- dat[!is.na(dat$E), ]; expect_equal(d$LF, d$E + d$U); expect_true(all(abs(d$LF - w$LNS11000000[match(d$date, w$date)]) <= 1))
  # Rates are fractions; residual (population / sample margin) is small relative to the move it completes.
  ok <- dat[!is.na(dat$du_act), ]; expect_true(all(ok$u > 0.02 & ok$u < 0.16))
  expect_lt(max(abs(ok$`Population / sample margin`[ok$date >= FL$CHECK_FROM])) * 100, 0.10)   # < 0.1 pp since 2019
  expect_equal(rowSums(ok[, FL$FLOW_LEVELS]), ok$du_act, tolerance = 1e-12)
  # Hazards (flow / LAGGED origin stock) are probabilities; the three origin rows of the chain sum to <= 1.
  r <- fd$rates[!is.na(fd$rates$f_UE), ]
  expect_true(all(r$f_UE + r$f_UN <= 1)); expect_true(all(r$s_EU + r$s_EN <= 1)); expect_true(all(r$e_NU + r$e_NE <= 1))
})

# ---- 6. Gap handling: October/November 2025 -------------------------------------------------
test_that("the 2025 survey gap is explicit: no interpolation, no lag across it", {
  skip_no_run(); fd <- FL$flows_data_calc(FL$to_wide_calendar(load_long(), ALL_IDS)); dat <- fd$dat
  g <- function(m) dat[dat$date == as.Date(m), ]
  expect_true(is.na(g("2025-10-01")$du_act)); expect_true(is.na(g("2025-11-01")$du_act))     # no flows, no difference
  expect_true(is.na(g("2025-10-01")$EE)); expect_true(is.na(g("2025-11-01")$EE))
  expect_false(is.na(g("2025-12-01")$du_act))     # Dec flows are Nov->Dec transitions; Nov stocks exist
  expect_equal(g("2025-12-01")$u_lag, g("2025-11-01")$U / g("2025-11-01")$LF)             # lagged to NOVEMBER, not September
  expect_true(is.na(g("2025-11-01")$u_lag))        # Nov's lag would be October stocks, which do not exist
  # Rolling 3-month averages restart after a gap: never mix pre-gap and post-gap months.
  x <- c(1, 2, 3, NA, NA, 6, 7, 8, 9); dts <- seq(as.Date("2025-07-01"), by = "month", length.out = 9)
  expect_equal(FL$roll_in_runs(dts, x), c(NA, NA, 2, NA, NA, NA, NA, 7, 8))
  cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  tub <- FL$build_chart(load_long(), yaml::read_yaml(chart_yml("jobs-tub-unemployment")), cfg, list(reference_month = "2026-09"))$csv
  v <- function(m) tub$inflow_3mo_k[tub$date == as.Date(m)]
  expect_true(is.na(v("2025-12-01")) && is.na(v("2026-01-01"))); expect_false(is.na(v("2026-02-01")))
  expect_false(is.na(v("2025-08-01")))              # pre-gap run intact
  # Deleting the empty Oct-2025 rows from the long table must not change anything (calendar completion).
  long2 <- load_long(); long2 <- long2[long2$date != as.Date("2025-10-01"), ]
  d2 <- FL$flows_data_calc(FL$to_wide_calendar(long2, ALL_IDS))$dat
  expect_equal(d2$du_act, dat$du_act)
})

# ---- 7. Freshness / completeness rejection: source quality is ENFORCED ----------------------
test_that("incomplete or irreconcilable flow data makes a chart that cannot be current", {
  skip_no_run(); long <- load_long(); cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  ch <- yaml::read_yaml(file.path(ROOT, "collections/jobs/charts/jobs-flow-contributions.yml")); run <- list(reference_month = "2026-09")
  expect_error(FL$build_chart(long, ch, cfg, run), NA)                                       # clean data passes
  w <- FL$to_wide_calendar(long, ALL_IDS); chk <- function(w, ref = as.Date("2026-09-01")) FL$flow_source_checks(w, ref)
  has <- function(f, k) any(f$level == "error" & f$check == k)
  # (a) one flow missing in a month where the others exist
  a <- w; a[[FL$FLOW_IDS[["EU"]]]][a$date == as.Date("2024-06-01")] <- NA; expect_true(has(chk(a), "partial_flow_month"))
  # (b) all flows missing in an UNEXPECTED month
  b <- w; b[b$date == as.Date("2024-06-01"), unname(FL$FLOW_IDS)] <- NA; expect_true(has(chk(b), "unexpected_flow_gap"))
  # (c) a stock missing in an unexpected month
  c2 <- w; c2[[FL$STOCK_IDS[["U"]]]][c2$date == as.Date("2024-06-01")] <- NA; expect_true(has(chk(c2), "partial_stock_month"))
  # (d) flows no longer reconcile to the published stock (a +50k error in one flow)
  d <- w; d[[FL$FLOW_IDS[["EE"]]]][d$date == as.Date("2024-06-01")] <- d[[FL$FLOW_IDS[["EE"]]]][d$date == as.Date("2024-06-01")] + 50
  expect_true(has(chk(d), "reconcile_gE"))
  l4 <- long; l4$value[l4$series_id == FL$FLOW_IDS[["EE"]] & l4$date == as.Date("2024-06-01")] <- l4$value[l4$series_id == FL$FLOW_IDS[["EE"]] & l4$date == as.Date("2024-06-01")] + 50
  expect_error(FL$build_chart(l4, ch, cfg, run), "Source-quality checks failed")             # build refuses -> chart not current
  # (e) stale: latest month earlier than the reference month
  e <- w[w$date < as.Date("2026-09-01"), ]; expect_true(has(chk(e), "stale_stocks"))
  expect_error(FL$build_chart(long[long$date < as.Date("2026-09-01"), ], ch, cfg, run), "Source-quality checks failed")
  # (f) latest stock month present but its flows missing
  f <- w; f[f$date == as.Date("2026-09-01"), unname(FL$FLOW_IDS)] <- NA; expect_true(has(chk(f), "latest_flows_missing") || has(chk(f), "unexpected_flow_gap"))
  # (g) a required series absent from the run
  expect_true(has(chk(w[, setdiff(names(w), FL$FLOW_IDS[["MI_E"]])]), "missing_series"))
  # (h) the subset checker (four-flow / u-to-nlf) rejects stale and gappy inputs too
  four <- FL$to_wide_calendar(long, c("LNS17100000", "LNS17400000", "LNS17600000", "LNS17900000", "LNS11000000", "LNS13000000"))
  expect_equal(nrow(FL$basic_flow_checks(four, as.Date("2026-09-01"))), 0)
  expect_gt(nrow(FL$basic_flow_checks(four[four$date < as.Date("2026-09-01"), ], as.Date("2026-09-01"))), 0)
  g2 <- four; g2$LNS17100000[g2$date == as.Date("2025-06-01")] <- NA; expect_gt(nrow(FL$basic_flow_checks(g2, NULL)), 0)
})

# ---- 8. Labels and chart metadata ----------------------------------------------------------
test_that("transition labels are accurate and specs are self-consistent", {
  skip_no_run(); cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml")); run <- list(reference_month = "2026-09")
  for (id in c("jobs-flows-four-types", "jobs-u-to-nlf", "jobs-flow-contributions", "jobs-tub-unemployment", "jobs-tub-laborforce")) {
    out <- FL$build_chart(load_long(), yaml::read_yaml(chart_yml(id)), cfg, run); sp <- out$spec
    labs <- c(vapply(sp$series, \(s) s$label, ""), vapply(sp$overlay_lines %||% list(), \(s) s$label, ""))
    expect_false(any(grepl("layoff", tolower(labs))), info = id)                      # E->U is a transition, not a layoff measure
    expect_false(grepl("Behind|Frozen|Collapsing|2025 Unemployment", sp$title), info = id)   # legacy interpretive titles not carried forward
    expect_equal(length(sp$data), nrow(out$csv), info = id)
    expect_true(sp$default_window %in% vapply(sp$windows, \(w) w$id, ""), info = id)
    expect_match(sp$caption, "October 2025", info = id)                                 # gap disclosed
  }
  ct <- FL$build_chart(load_long(), yaml::read_yaml(file.path(ROOT, "collections/jobs/charts/jobs-flow-contributions.yml")), cfg, run)$spec
  expect_match(ct$caption, "not a direct measure of layoffs")
})
