#!/usr/bin/env Rscript
# ECI rules that must hold every quarter, and parity with the source repo. Offline. Run: Rscript collections/eci/tests/run_tests.R
# The source repo holds no saved ECI series, so the numeric fixtures are weaker than for PCE and GDP (INVENTORY.md): the saved 12-month
# health-insurance and wage values (datawrapper CSV), the frozen SIC history, and the CPI-U values computed from a saved CPI run. The ORIGINAL-CODE
# layer evaluates the verbatim functions of support/legacy_snapshot/02_ECI_analysis.R on a data frame rebuilt from a saved run (and the run's
# CPI-U standing in for the network loader) and compares their plotted data with this collection's builders.
suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(testthat) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)]); d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) d <- dirname(d); d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); for (f in c("bls_api", "snapshot", "checks", "calc", "charts")) source(file.path(root, "collections/eci/R", paste0(f, ".R")))
cfg <- yaml::read_yaml(file.path(root, "collections/eci/config.yml")); reg <- load_registry(root, "eci"); S <- all_series(cfg); snap <- file.path(root, "collections/eci/support/legacy_snapshot")
FIXTURE_RUN <- "run-20261111T144509Z-bcd2"     # the first saved run: every fixture below is a published BLS value as of 2026-10-30
SRC <- file.path(dirname(root), "BLS_ECI_Monthly_Numbers")

# ---- synthetic long table ------------------------------------------------------------------------------------------------
ref <- as.Date("2026-09-01"); qs <- seq(as.Date("2001-03-01"), ref, by = "3 months"); ms <- seq(as.Date("1999-01-01"), as.Date("2026-10-01"), by = "month")
mk <- function(id, dates, values, periods = NULL) data.frame(series_id = id, year = as.integer(format(dates, "%Y")), period = periods %||% sprintf("Q%02d", as.integer(format(dates, "%m")) / 3), value_raw = ifelse(is.na(values), "-", as.character(values)),
  latest = FALSE, footnote_codes = "", month = as.integer(format(dates, "%m")), date = dates, value = values, stringsAsFactors = FALSE)
synth <- function() { out <- list()
  for (i in seq_len(nrow(S))) { id <- S$id[i]
    if (S$family[i] == "cpi") { v <- round(160 * 1.0025^seq_along(ms), 3); v[ms == as.Date("2025-10-01")] <- NA
      out[[i]] <- mk(id, ms, v, sprintf("M%02d", as.integer(format(ms, "%m")))) }
    else { d <- if (grepl("710Q$", id)) qs[qs >= as.Date("2006-03-01")] else qs; n <- length(d)
      set.seed(20261111 + i)       # explicit seed: X-13 needs noise (a deterministic periodic series fails to converge)
      v <- if (grepl("I$", id)) round(100 * 1.007^seq_len(n), 1) else round(0.8 + 0.2 * sin(seq_len(n) / 2) + 0.3 * rep(c(0.5, -0.2, 0.1, -0.4), length.out = n) + 0.15 * rnorm(n), 1)
      out[[i]] <- mk(id, d, v) } }
  bind_rows(out) }
long0 <- synth(); ctx0 <- make_context(long0, cfg, root, ref)
id_of <- function(k) cfg$series$eci[[k]]$id

test_that("registry: nine charts, seven migrated, held ones carry a reason, order and sections as in the inventory", {
  expect_length(reg, 9); st <- vapply(reg, \(x) x$status, ""); expect_equal(sum(st == "migrated"), 7); expect_equal(sum(st == "held"), 2)
  for (id in names(reg)[st == "held"]) expect_true(nzchar(reg[[id]]$hold_reason %||% ""), info = id)
  expect_true(all(vapply(reg, \(x) x$section %in% names(cfg$library$sections), TRUE)))
  expect_equal(names(sort(vapply(reg, \(x) as.integer(x$seq), 1L))), c("eci-four-measures", "eci-incentive-sa", "eci-long-history", "eci-wages-vs-cpi-quarterly", "eci-wages-vs-cpi-yoy", "eci-union-yoy", "eci-health-vs-wages", "eci-health-share", "eci-unrate-cross"))
  for (id in names(reg)[st == "migrated"]) expect_false(is.null(BUILDERS[[reg[[id]]$calc]]), info = id)
  expect_equal(nrow(S), 11); expect_equal(sum(S$family == "eci"), 10)
})

test_that("quarters are dated by their last month; annual rows are dropped; the query plan respects the API limits", {
  js <- function(id, rows) list(seriesID = id, data = lapply(rows, \(r) list(year = r[1], period = r[2], value = r[3], latest = "false", footnotes = list(list()))))
  p <- list(list(Results = list(series = list(js("CIS2020000000000Q", list(c("2001", "Q01", "1.0"), c("2001", "Q02", "1.1"), c("2001", "Q03", "1.2"), c("2001", "Q04", "1.3"), c("2001", "Q05", "4.6"))),
                                              js("CUSR0000SA0", list(c("2025", "M09", "300.1"), c("2025", "M10", "-"), c("2025", "M13", "300.0")))))))
  n <- normalize_bls(p); expect_equal(n$date[n$series_id == "CIS2020000000000Q"], as.Date(c("2001-03-01", "2001-06-01", "2001-09-01", "2001-12-01")))
  expect_equal(nrow(n), 6); expect_equal(annual_rows(p), list(CIS2020000000000Q = 1L, CUSR0000SA0 = 1L)); expect_true(is.na(n$value[n$period == "M10"]))
  pl <- plan_bls_queries(S$id, 1999, 2026); expect_length(pl, 2); expect_true(all(vapply(pl, \(q) length(q$series) <= 50 && q$end - q$start + 1 <= 20, TRUE))); expect_equal(sort(unlist(lapply(pl, \(q) q$start:q$end))), 1999:2026)
  expect_equal(quarter_label(as.Date(c("2026-03-01", "2026-06-01", "2026-09-01", "2026-12-01"))), c("2026 Q1", "2026 Q2", "2026 Q3", "2026 Q4")); expect_error(make_context(long0, cfg, root, as.Date("2026-08-01")), "last month of a quarter")
})

test_that("structural problems stop the build: a missing quarter, a duplicate, an unparseable value, a missing month outside known gaps; October 2025 CPI is allowed", {
  expect_equal(nrow(check_all_series(long0, cfg, ref)[check_all_series(long0, cfg, ref)$level == "error", ]), 0)
  w <- id_of("wages_private_sa"); gap <- long0[!(long0$series_id == w & long0$date == as.Date("2015-06-01")), ]
  expect_error(make_context(gap, cfg, root, ref), "not known gaps: 2015 Q2")
  expect_error(make_context(bind_rows(long0, long0[long0$series_id == w & long0$date == ref, ]), cfg, root, ref), "Duplicate periods")
  junk <- long0; i <- which(junk$series_id == w & junk$date == as.Date("2010-03-01")); junk$value[i] <- NA; junk$value_raw[i] <- "n/a"; expect_error(make_context(junk, cfg, root, ref), "Non-numeric")
  cp <- cfg$series$cpi$cpi_u_sa$id; expect_error(make_context(long0[!(long0$series_id == cp & long0$date == as.Date("2024-05-01")), ], cfg, root, ref), "2024-05")
  expect_true(is.na(ctx0$cpi$value[ctx0$cpi$date == as.Date("2025-10-01")])); expect_true(as.Date("2025-10-01") %in% ctx0$cpi$date)       # a calendar row with no value
  expect_error(make_context(long0[long0$series_id != w, ], cfg, root, ref), "No observations returned")
})

test_that("annualization, the 2018-19 baseline and CPI changes follow the source's formulas; the CPI lag is a calendar lag across October 2025", {
  expect_equal(annualize_q(0.8), 100 * (1.008^4 - 1)); expect_equal(annualize_q(c(0.8, 0.9)), c(3.2386, 3.6485) , tolerance = 1e-3)
  sa <- data.frame(date = seq(as.Date("2018-03-01"), by = "3 months", length.out = 8), value = c(0.7, 0.8, 0.9, 0.8, 0.7, 0.8, 0.9, 0.8))
  expect_equal(incentive_baseline(sa), prod(1 + sa$value / 100)^0.5 - 1); expect_error(incentive_baseline(sa[-1, ]), "7 quarters, not 8")
  cp <- data.frame(date = seq(as.Date("2025-06-01"), by = "month", length.out = 8), value = c(100, 101, 102, 103, NA, 105, 106, 107))
  c3 <- cpi_change(cp, 3); expect_equal(c3$cpi[4], (103 / 100)^4 - 1); expect_true(is.na(c3$cpi[5])); expect_equal(c3$cpi[7], (106 / 103)^4 - 1)       # October is missing: its own change and the one whose base it is (January) are NA
  expect_true(is.na(c3$cpi[8])); expect_equal(c3$cpi[6], (105 / 102)^4 - 1)                                                  # the base is the calendar month three back, never the previous row
  c12 <- cpi_change(data.frame(date = seq(as.Date("2024-01-01"), by = "month", length.out = 14), value = 100 * 1.002^(0:13)), 12); expect_equal(c12$cpi[14], 1.002^12 - 1)
})

test_that("the frozen SIC history is shifted back one month and is contiguous", {
  s <- load_sic_3month(file.path(root, "collections/eci", cfg$frozen$sic_3month)); expect_equal(s$date[1], as.Date("1980-03-01")); expect_equal(s$date[nrow(s)], as.Date("2005-09-01")); expect_equal(nrow(s), 103)
  expect_equal(c(s$value[1], s$value[nrow(s)]), c(2.4, 0.7)); expect_equal(annualize_q(c(2.4, 0.7)), c(9.95, 2.83), tolerance = 1e-3)
  expect_error(load_sic_3month(file.path(root, "collections/eci", cfg$frozen$sic_yoy)), "missing or malformed")                       # the second frozen file has no SIC 3-month rows and another date convention: not interchangeable
  expect_equal(readLines(file.path(root, "collections/eci/support/SHA256SUMS")), paste0(vapply(file.path(root, "collections/eci/support", c("eci_long.csv", "sic_eci_yoy_long.csv")), sha256_file, ""), "  ", c("eci_long.csv", "sic_eci_yoy_long.csv")))
})

test_that("X-13 dating guard: the first observation must be a first-quarter value; contiguity and period checks; the dates equal the rows' own", {
  id <- id_of("wages_excl_incentive_nsa"); d <- long0[long0$series_id == id, ]
  sa <- seasonal_adjust_incentive(d, id); expect_equal(sa$date, d$date); expect_equal(nrow(sa), nrow(d)); expect_equal(d$period[1], "Q01")
  expect_true(!is.null(attr(sa, "versions")$seasonal) && !is.null(attr(sa, "versions")$x13binary))
  expect_error(seasonal_adjust_incentive(d[-1, ], id), "first-quarter")                             # starts in Q2: the source's shift would date every value a quarter wrong
  expect_error(seasonal_adjust_incentive(d[-(1:3), ], id), "first-quarter")
  expect_error(seasonal_adjust_incentive(d[-10, ], id), "contiguous")
  q5 <- d; q5$period[20] <- "Q05"; expect_error(seasonal_adjust_incentive(q5, id), "non-quarterly")
  expect_error(seasonal_adjust_incentive(d[0, ], id), "no observations")
  # build-level: the guard surfaces as PENDING, never as a chart
  bad <- long0[!(long0$series_id == id & long0$date == as.Date("2006-03-01")), ]; cb <- make_context(bad, cfg, root, ref)
  expect_match(tryCatch(BUILDERS$incentive_sa(cb, reg[["eci-incentive-sa"]]), error = function(e) conditionMessage(e)), "first-quarter")
})

test_that("charts: shape, text, generated quarter wording, windows count quarters, panels in the source's order", {
  for (id in names(reg)[vapply(reg, \(x) x$status == "migrated", TRUE)]) { ch <- reg[[id]]; out <- BUILDERS[[ch$calc]](ctx0, ch)
    expect_equal(out$summary$latest_quarter, "2026 Q3", info = id); expect_length(check_chart_text(out$spec, cfg$display$byline), 0); expect_match(out$spec$caption, "Quarterly through 2026 Q3.", fixed = TRUE, info = id)
    expect_false(grepl("[0-9]{4}|January|September", out$spec$subtitle), info = id); expect_true(all(grepl("Quarters|Since [0-9]{4} Q1|^Max \\(", vapply(out$spec$windows, \(w) w$label, "")))) }
  fm <- BUILDERS$four_measures(ctx0, reg[["eci-four-measures"]]); expect_length(fm$spec$facets, 4); expect_equal(fm$spec$default_window, "2019")
  un <- BUILDERS$union(ctx0, reg[["eci-union-yoy"]]); expect_equal(vapply(un$spec$facets, \(f) f$label, ""), c("Nonunion", "Union"))
  lh <- BUILDERS$long_history(ctx0, reg[["eci-long-history"]]); expect_equal(lh$summary$overlap_quarters, 19); expect_equal(lh$spec$data[[1]]$date, "1980-03-01")
  expect_match(lh$spec$caption, "SIC through 2005 Q3; NAICS from 2001 Q1.", fixed = TRUE); expect_match(lh$spec$caption, "NAICS seasonally adjusted.", fixed = TRUE)
  expect_false(grepl("SIC to |NAICS after|BLS, ECI, seasonally adjusted", lh$spec$caption))                                    # SIC adjustment is not claimed (DECISIONS.md)
  q <- BUILDERS$wages_vs_cpi(ctx0, reg[["eci-wages-vs-cpi-quarterly"]]); expect_equal(q$spec$default_window, "2018"); y <- BUILDERS$wages_vs_cpi(ctx0, reg[["eci-wages-vs-cpi-yoy"]]); expect_equal(y$spec$data[[1]]$date, "2002-03-01")
  hv <- BUILDERS$health_vs_wages(ctx0, reg[["eci-health-vs-wages"]]); expect_equal(hv$spec$data[[1]]$date, "2002-03-01"); expect_length(hv$spec$vlines, 2)
  sa <- BUILDERS$incentive_sa(ctx0, reg[["eci-incentive-sa"]]); expect_equal(sa$spec$default_window, "2018"); expect_equal(sa$summary$first_observation, "2006-03")
  expect_equal(sum(!is.na(sa$csv$sa)), nrow(sa$csv))
})

test_that("every ECI date must find a CPI value; a reference quarter the data do not reach is PENDING; an earlier quarter builds through that quarter only", {
  cp <- cfg$series$cpi$cpi_u_sa$id; nocpi <- long0[!(long0$series_id == cp & long0$date == as.Date("2020-06-01")), ]
  expect_error(make_context(nocpi, cfg, root, ref), "2020-06")                                                  # a hole in CPI-U is a structure error before it can become a silent NA
  late <- ctx0; late$ref <- as.Date("2026-12-01"); mig <- Filter(\(ch) ch$status == "migrated", reg)
  for (id in names(mig)) expect_true(is.character(tryCatch(BUILDERS[[mig[[id]]$calc]](late, mig[[id]]), error = function(e) conditionMessage(e))), info = id)
  early <- make_context(long0, cfg, root, as.Date("2026-03-01")); for (id in names(mig)) { out <- BUILDERS[[mig[[id]]$calc]](early, mig[[id]]); expect_equal(out$summary$latest_observation, "2026-03", info = id) }
})

test_that("chart text follows the one-line standard", {
  ok <- list(subtitle = "Three-month percent change, annualized.", caption = "BLS, ECI, seasonally adjusted. Quarterly through 2026 Q3. Mike Konczal.")
  expect_length(check_chart_text(ok, "Mike Konczal"), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Growth in 2026 Q3.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Wages up 3.2% in the quarter.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = strrep("x", 130))), "Mike Konczal")), 0); expect_gt(length(check_chart_text(modifyList(ok, list(caption = "BLS.")), "Mike Konczal")), 0)
})

# ---- saved runs ---------------------------------------------------------------------------------------------------------
runs <- sort(list.files(file.path(root, "collections/eci/data/runs"), pattern = "^run-"))
test_that("a saved run verifies, replays from its raw API responses, holds no credential, and builds every migrated figure at its reference quarter", {
  skip_if(!length(runs), "no saved run")
  run <- load_run(root, tail(runs, 1)); expect_length(verify_run_hashes(run$dir), 0); expect_true(same_series(run$long, replay_raw(run$dir)))
  key <- Sys.getenv("BLS_KEY"); mail <- Sys.getenv("BLS_CONTACT_EMAIL")
  for (f in list.files(run$dir, recursive = TRUE, full.names = TRUE)) { txt <- readLines(f, warn = FALSE); expect_false(any(grepl("registrationkey", txt, fixed = TRUE)), info = basename(f))
    if (nzchar(key)) expect_false(any(grepl(key, txt, fixed = TRUE)), info = basename(f)); if (nzchar(mail)) expect_false(any(grepl(mail, txt, fixed = TRUE)), info = basename(f)) }
  r <- as.Date(paste0(run$manifest$reference_month, "-01")); expect_true(is_quarter_end(r)); expect_setequal(unique(run$long$series_id), S$id)
  expect_equal(run$manifest$first_period_of[[id_of("wages_excl_incentive_nsa")]], "2006 Q01")                  # the X-13 dating condition on the real series
  ctx <- make_context(run$long, cfg, root, r)
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    res <- BUILDERS[[ch$calc]](ctx, ch); expect_equal(res$summary$latest_observation, format(r, "%Y-%m"), info = id); expect_length(check_chart_text(res$spec, cfg$display$byline), 0) }
  late <- ctx; late$ref <- seq_months(max(run$long$date[run$long$series_id %in% S$id[S$family == "eci"]]), 3)
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    expect_true(is.character(tryCatch(BUILDERS[[ch$calc]](late, ch), error = function(e) conditionMessage(e))), info = paste(id, "must not build for a quarter beyond the data")) }
  expect_error(replay_raw(tempfile()), "OFFLINE")
})

test_that("FIXTURES: published BLS values from INVENTORY.md and the source's saved files are reproduced", {
  skip_if(!FIXTURE_RUN %in% runs, "the first saved run is not present"); run <- load_run(root, FIXTURE_RUN); ctx <- make_context(run$long, cfg, root, ref)
  # CPI-U, computed by the Head of Macro from the CPI collection's saved run (INVENTORY.md): 3-month annualized and 12-month, percent
  cm <- function(k) { x <- cpi_change(ctx$cpi, k); setNames(100 * x$cpi[match(as.Date(c("2026-09-01", "2026-06-01", "2026-03-01", "2025-12-01", "2025-09-01")), x$date)], c("2026-09", "2026-06", "2026-03", "2025-12", "2025-09")) }
  expect_equal(unname(cm(3)), c(4.5623, 2.7837, 5.3324, 2.2215, 3.5429), tolerance = 5e-5, scale = 1); expect_equal(unname(cm(12)), c(3.7173, 3.4635, 3.2860, 2.6533, 3.0226), tolerance = 5e-5, scale = 1)
  expect_true(is.na(ctx$cpi$value[ctx$cpi$date == as.Date("2025-10-01")])); expect_equal(ctx$cpi$value[ctx$cpi$date == as.Date("2026-09-01")], 336.298); expect_equal(ctx$cpi$value[ctx$cpi$date == as.Date("2026-06-01")], 332.568); expect_equal(ctx$cpi$value[ctx$cpi$date == as.Date("2025-09-01")], 324.245)
  # private wages and health insurance, 12-month NSA (datawrapper fig1_health_vs_wages_2002.csv): embedded values, then the whole file when the source repo is present
  hv <- BUILDERS$health_vs_wages(ctx, reg[["eci-health-vs-wages"]])$csv; at <- function(q) hv[hv$date == as.Date(q), ]
  emb <- data.frame(q = c("2002-03-01", "2002-06-01", "2025-06-01", "2025-09-01", "2025-12-01", "2026-03-01", "2026-06-01", "2026-09-01"), h = c(10.5, 11.4, 5.8, 6.1, 6.4, 5.7, 6.0, 6.4), w = c(3.5, 3.6, 3.5, 3.6, 3.3, 3.4, 3.1, 3.1))
  for (i in seq_len(nrow(emb))) { expect_equal(at(emb$q[i])$health, emb$h[i], info = emb$q[i]); expect_equal(at(emb$q[i])$wages, emb$w[i], info = emb$q[i]) }
  expect_equal(round(at("2026-09-01")$health / at("2026-09-01")$wages, 2), 2.06)
  f <- file.path(SRC, "datawrapper/fig1_health_vs_wages_2002.csv")
  if (file.exists(f)) { dw <- read.csv(f, check.names = FALSE, stringsAsFactors = FALSE); dw$date <- as.Date(sprintf("%s-%02d-01", substr(dw$Quarter, 1, 4), 3L * as.integer(substr(dw$Quarter, 7, 7))))
    m <- merge(dw, hv, by = "date"); expect_equal(nrow(m), nrow(dw)); expect_equal(nrow(dw), 99); expect_equal(m[["Health insurance"]], m$health); expect_equal(m[["Wages and salaries"]], m$wages) }
  # the published headlines the source typed for 2026 Q3 (INVENTORY.md): union 4.3, nonunion 3.0; the SA incentive series is about 3.2
  un <- BUILDERS$union(ctx, reg[["eci-union-yoy"]])$summary; expect_equal(c(un$union_pct, un$nonunion_pct), c(4.3, 3.0))
  expect_equal(round(BUILDERS$incentive_sa(ctx, reg[["eci-incentive-sa"]])$summary$sa_annualized_pct, 1), 3.2)
  expect_lt(BUILDERS$wages_vs_cpi(ctx, reg[["eci-wages-vs-cpi-quarterly"]])$summary$wages_pct, 4.5623)                        # 'Inflation outran ECI wages': wages below 4.56% annualized
})

test_that("ORIGINAL CODE: the verbatim functions of 02_ECI_analysis.R, run on the saved run, plot the same numbers", {
  skip_if(!length(runs), "no saved run"); for (p in c("ggplot2", "tidyusmacro", "lubridate", "scales", "ggh4x", "seasonal", "zoo", "xts", "x13binary")) skip_if_not_installed(p)
  expect_equal(readLines(file.path(snap, "SHA256SUMS")), paste0(vapply(list.files(snap, pattern = "\\.R$", full.names = TRUE), sha256_file, ""), "  ", list.files(snap, pattern = "\\.R$")))   # the copies are intact
  run <- load_run(root, tail(runs, 1)); r <- as.Date(paste0(run$manifest$reference_month, "-01")); ctx <- make_context(run$long, cfg, root, r)
  suppressWarnings(suppressPackageStartupMessages({ library(ggplot2); library(lubridate); library(scales); library(ggh4x); library(seasonal); library(xts); library(tidyusmacro); library(readr); library(tibble); library(purrr) }))
  ecs <- S[S$family == "eci", ]; lab <- setNames(vapply(cfg$series$eci, \(s) s$panel_label %||% NA_character_, ""), vapply(cfg$series$eci, \(s) s$id, ""))
  eci <- run$long[run$long$series_id %in% ecs$id & run$long$date <= r, c("series_id", "year", "period", "date", "value")] |> mutate(subcell_text = unname(lab[series_id])) |> arrange(series_id, date)       # the shape getBLSFiles("eci") returns, for the columns the functions use
  exprs <- suppressWarnings(parse(file.path(snap, "02_ECI_analysis.R"), keep.source = FALSE)); env <- new.env(parent = globalenv())
  keep <- c("theme_eci", "eci_caption", "load_eci_long_data", "draw_long_eci_graphic", "seasonal_adjustment", "draw_eci_SA_series", "draw_real_wage_ribbon", "eci_versus_inflation_graph", "compare_cpi_eci", "draw_union", "draw_toplines_graphic_quick")
  env$theme_esp <- tidyusmacro::theme_esp
  for (ex in exprs) if (is.call(ex) && identical(ex[[1]], as.name("<-")) && is.name(ex[[2]]) && as.character(ex[[2]]) %in% keep) eval(ex, envir = env)
  expect_setequal(intersect(keep, ls(env)), keep)
  # the source's CPI loader (scripts/bls_api.R::prep_BLS_data) is network code; stand in with this run's CPI-U on the same complete monthly calendar it returns
  cpi_cal <- ctx$cpi; env$prep_BLS_data <- function(series_id, start_year = 1976, ...) { x <- cpi_cal[cpi_cal$date >= as.Date(sprintf("%d-01-01", start_year)), ]; tibble::as_tibble(x) }
  pd <- function(p) as.data.frame(p$data)
  # four measures
  th <- pd(suppressWarnings(env$draw_toplines_graphic_quick(eci, "t"))); ours <- BUILDERS$four_measures(ctx, reg[["eci-four-measures"]])$csv
  ours <- ours[ours$date >= as.Date("2019-01-01"), ]
  for (k in c("wages_private_sa", "wages_civilian_sa", "comp_private_sa", "comp_civilian_sa")) { a <- th[th$series_id == id_of(k), ] |> arrange(date); col <- names(ours)[-1][match(k, c("wages_private_sa", "wages_civilian_sa", "comp_private_sa", "comp_civilian_sa"))]
    expect_equal(a$date, ours$date, info = k); expect_equal(100 * a$value, ours[[col]], tolerance = 1e-10, info = k) }
  # long history: SIC (frozen file through the source's own loader) and NAICS
  th <- pd(suppressWarnings(env$draw_long_eci_graphic(eci, env$load_eci_long_data(file.path(root, "collections/eci", cfg$frozen$sic_3month)), "t"))); ours <- BUILDERS$long_history(ctx, reg[["eci-long-history"]])$csv
  for (k in c("SIC", "NAICS")) { a <- th[th$type == paste0("ECI Wage Growth (", k, ")"), ] |> arrange(date); o <- ours[!is.na(ours[[k]]), ]; expect_equal(a$date, o$date, info = k); expect_equal(100 * a$value, o[[k]], tolerance = 1e-10, info = k) }
  # seasonal adjustment: the source's own function, then its chart data and baseline line
  sa_src <- env$seasonal_adjustment(eci); sa_ours <- seasonal_adjust_incentive(run$long[run$long$date <= r, ], id_of("wages_excl_incentive_nsa"))
  expect_equal(sa_src$date, sa_ours$date); expect_equal(sa_src$value, sa_ours$value, tolerance = 1e-12)
  p <- suppressWarnings(env$draw_eci_SA_series(eci, "t")); o <- BUILDERS$incentive_sa(ctx, reg[["eci-incentive-sa"]])
  g <- pd(p) |> arrange(date); oc <- o$csv[o$csv$date > as.Date("2018-01-01"), ]; expect_equal(g$date, oc$date); expect_equal(100 * g$value, oc$sa, tolerance = 1e-10)
  expect_equal(100 * ggplot_build(p)$data[[2]]$yintercept, o$spec$ref_lines[[1]]$value, tolerance = 1e-4)           # the spec rounds the line to four decimals
  # wages against CPI, quarterly and year over year (the ribbon function's plot data)
  th <- pd(suppressWarnings(env$eci_versus_inflation_graph(eci, "t", 4))) |> arrange(date); o <- BUILDERS$wages_vs_cpi(ctx, reg[["eci-wages-vs-cpi-quarterly"]])$csv
  o <- o[o$date >= as.Date("2018-01-01"), ]
  expect_equal(th$date, o$date); expect_equal(100 * th$wages, o$wages, tolerance = 1e-10); expect_equal(100 * th$cpi, o$cpi, tolerance = 1e-10)
  th <- pd(suppressWarnings(env$compare_cpi_eci(eci, "t"))) |> arrange(date); o <- BUILDERS$wages_vs_cpi(ctx, reg[["eci-wages-vs-cpi-yoy"]])$csv
  expect_equal(th$date, o$date); expect_equal(100 * th$wages, o$wages, tolerance = 1e-10); expect_equal(100 * th$cpi, o$cpi, tolerance = 1e-10)
  # union and nonunion
  th <- pd(suppressWarnings(env$draw_union(eci, "t"))); o <- BUILDERS$union(ctx, reg[["eci-union-yoy"]])$csv
  for (k in c("Union", "Nonunion")) { a <- th[th$subcell_text == k, ] |> arrange(date); expect_equal(a$date, o$date, info = k); expect_equal(100 * a$value, o[[k]], tolerance = 1e-10, info = k) }
})
cat("\nECI tests: every test_that block above passed (a failure stops this script with a non-zero exit).\n")
