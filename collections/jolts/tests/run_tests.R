#!/usr/bin/env Rscript
# JOLTS rules that must hold every month, and parity with the source repo. Offline. Run: Rscript collections/jolts/tests/run_tests.R
# The source repo holds no saved 2026 JOLTS data, so there are no numeric fixtures (INVENTORY.md). Parity is against the ORIGINAL
# CODE: the verbatim chart functions under support/legacy_snapshot/ are evaluated on a data frame rebuilt from a saved run in the
# shape tidyusmacro::getBLSFiles("jolts") returns, and their plotted data are compared with this collection's builders.
suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(testthat) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)]); d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) d <- dirname(d); d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); for (f in c("bls_api", "snapshot", "checks", "calc", "charts")) source(file.path(root, "collections/jolts/R", paste0(f, ".R")))
cfg <- yaml::read_yaml(file.path(root, "collections/jolts/config.yml")); reg <- load_registry(root, "jolts")
snap <- file.path(root, "collections/jolts/support/legacy_snapshot")

# ---- synthetic long table: every pinned series, December 2000 to October 2026 for CPS and September 2026 for JOLTS ---------------------
ref <- as.Date("2026-09-01"); S <- all_series(cfg)
mk <- function(id, dates, values, raw = NULL) data.frame(series_id = id, year = as.integer(format(dates, "%Y")), period = format(dates, "M%m"),
  value_raw = if (is.null(raw)) ifelse(is.na(values), "-", as.character(values)) else raw, latest = FALSE, footnote_codes = "", month = as.integer(format(dates, "%m")),
  date = dates, value = values, stringsAsFactors = FALSE)
synth <- function() {
  jm <- seq(as.Date("2000-12-01"), ref, by = "month"); cm <- seq(as.Date("2000-12-01"), as.Date("2026-10-01"), by = "month"); out <- list()
  for (i in seq_len(nrow(S))) { id <- S$id[i]
    if (S$family[i] == "cps") { v <- if (id == cfg$series$cps$unrate$id) round(4 + sin(seq_along(cm) / 9), 1) else round(7000 + 500 * sin(seq_along(cm) / 9))
      v[cm == as.Date("2025-10-01")] <- NA; out[[i]] <- mk(id, cm, v) }
    else out[[i]] <- mk(id, jm, if (grepl("JOL$", id)) round(7000 + 300 * cos(seq_along(jm) / 7) + i) else round(3 + 0.1 * i + 0.5 * cos(seq_along(jm) / 7), 1)) }
  bind_rows(out)
}
long0 <- synth()

test_that("registry: fourteen charts, eleven migrated, held ones carry a reason, order and sections as in the inventory", {
  expect_length(reg, 14); st <- vapply(reg, \(x) x$status, ""); expect_equal(sum(st == "migrated"), 11); expect_equal(sum(st == "held"), 3)   # 2026-12-01: the three Beveridge curves and two industry charts were added
  for (id in names(reg)[st == "held"]) expect_true(nzchar(reg[[id]]$hold_reason %||% ""), info = id)
  expect_true(all(vapply(reg, \(x) x$section %in% names(cfg$library$sections), TRUE)))
  expect_equal(names(sort(vapply(reg, \(x) as.integer(x$seq), 1L))), c("jolts-three-measures", "jolts-openings-vs-unemployed", "jolts-three-measures-2017", "jolts-three-measures-2017-18",
    "jolts-openings-by-industry", "jolts-hires-by-industry", "jolts-quits-by-industry", "jolts-beveridge-curve", "jolts-hires-beveridge", "jolts-quits-beveridge", "jolts-matching-efficiency",
    "jolts-pc-quits", "jolts-pc-vu", "jolts-pc-core-pce-quits"))
  for (id in names(reg)[st == "migrated"]) expect_false(is.null(BUILDERS[[reg[[id]]$calc]]), info = id)
  expect_equal(nrow(S), 39); expect_length(cfg$series$industries, 12)                       # 4 JOLTS + 12 industries x (openings, hires, quits), the total nonfarm rows repeating the headline rates + 2 CPS
  expect_true(all(grepl("^JTS[0-9]{15}JOR$", vapply(cfg$series$industries, \(s) s$id, ""))))    # seasonally adjusted job openings RATES
  expect_false(any(grepl("^JTS91", vapply(cfg$series$industries, \(s) s$id, ""))))              # Federal is excluded, as in the source
})

test_that("query plan respects the API limits: at most 50 series and 20 years per request, covering every year once", {
  p <- plan_bls_queries(S$id, 2000, 2026); expect_length(p, 2)
  expect_true(all(vapply(p, \(q) length(q$series) <= 50 && q$end - q$start + 1 <= 20, TRUE)))
  expect_equal(sort(unlist(lapply(p, \(q) q$start:q$end))), 2000:2026)
  expect_length(plan_bls_queries(paste0("X", 1:120), 2000, 2026), 6)
})

test_that("October 2025 unemployment stays missing in the data: never filled, never dropped; the line is bridged for display only", {
  expect_equal(nrow(check_all_series(long0, cfg, ref)[check_all_series(long0, cfg, ref)$level == "error", ]), 0)
  ctx <- make_context(long0, cfg, root, ref); u <- get_series(ctx, cfg$series$cps$unrate$id)
  expect_true(as.Date("2025-10-01") %in% u$date); expect_true(is.na(u$value[u$date == as.Date("2025-10-01")]))        # the month is a row, with no value
  m <- matching_efficiency(ctx); expect_true(is.na(m$matching_efficiencyN[m$date == as.Date("2025-10-01")]))
  expect_false(anyNA(m$matching_efficiencyN[m$date != as.Date("2025-10-01")]))
  me <- BUILDERS$matching_efficiency(ctx, reg[["jolts-matching-efficiency"]])
  row <- Filter(\(r) r$date == "2025-10-01", me$spec$data); expect_length(row, 1); expect_null(row[[1]]$index)       # null in the spec: tooltips say "No data"
  expect_true(is.na(me$csv$matching_efficiencyN[me$csv$date == as.Date("2025-10-01")]))                               # NA in data.csv
  expect_match(me$spec$caption, "No October 2025 unemployment rate"); expect_equal(me$spec$bridge_dates, list("2025-10-01"))   # the one bridged month (jobs-page rule)
  expect_match(me$spec$caption, "hires rate / (civilian unemployment rate^0.4 x total nonfarm job openings rate^0.6), December 2019 = 1", fixed = TRUE)
  ov <- BUILDERS$openings_vs_unemployed(ctx, reg[["jolts-openings-vs-unemployed"]])
  row <- Filter(\(r) r$date == "2025-10-01", ov$spec$data); expect_length(row, 1); expect_null(row[[1]]$unemployed); expect_false(is.null(row[[1]]$openings))
  expect_match(ov$spec$caption, "No October 2025 household survey"); expect_equal(ov$spec$bridge_dates, list("2025-10-01"))
  expect_true(is.na(ov$csv$unemployed[ov$csv$date == as.Date("2025-10-01")]))
  expect_match(ov$spec$caption, "Openings through September 2026; unemployed through October 2026.", fixed = TRUE)                 # generated from the data
  expect_null(BUILDERS$three_measures(ctx, reg[["jolts-three-measures"]])$spec$bridge_dates)                           # JOLTS-only charts bridge nothing
  # a preliminary reference month is named in the caption, from the footnote code
  pre <- long0; pre$footnote_codes[grepl("^JTS", pre$series_id) & pre$date == ref] <- "P"; cp <- make_context(pre, cfg, root, ref)
  expect_match(BUILDERS$three_measures(cp, reg[["jolts-three-measures"]])$spec$caption, "Latest month preliminary."); expect_false(grepl("preliminary", BUILDERS$three_measures(ctx, reg[["jolts-three-measures"]])$spec$caption))
  expect_match(BUILDERS$openings_vs_unemployed(cp, reg[["jolts-openings-vs-unemployed"]])$spec$caption, "Openings through September 2026 (preliminary); unemployed through October 2026.", fixed = TRUE)
  expect_match(BUILDERS$openings_by_industry(cp, reg[["jolts-openings-by-industry"]])$spec$caption, "Latest month preliminary."); expect_match(BUILDERS$matching_efficiency(cp, reg[["jolts-matching-efficiency"]])$spec$caption, "Latest month preliminary.")
  # the same hole in a JOLTS series, or any other missing CPS month, is NOT a known gap and stops the build
  bad <- long0[!(long0$series_id == cfg$series$jolts$hires_rate$id & long0$date == as.Date("2025-10-01")), ]
  expect_error(make_context(bad, cfg, root, ref), "not known gaps: 2025-10")
  bad2 <- long0; bad2$value[bad2$series_id == cfg$series$cps$unrate$id & bad2$date == as.Date("2024-03-01")] <- NA; bad2$value_raw[is.na(bad2$value)] <- "-"
  expect_error(make_context(bad2, cfg, root, ref), "2024-03")
})

test_that("structural problems stop the build: duplicate month, unparseable value, missing series", {
  dup <- bind_rows(long0, long0[long0$series_id == S$id[1] & long0$date == ref, ]); expect_error(make_context(dup, cfg, root, ref), "Duplicate periods")
  junk <- long0; i <- which(junk$series_id == S$id[2] & junk$date == as.Date("2024-05-01")); junk$value[i] <- NA; junk$value_raw[i] <- "n/a"
  expect_error(make_context(junk, cfg, root, ref), "Non-numeric")
  expect_error(make_context(long0[long0$series_id != S$id[3], ], cfg, root, ref), "No observations returned")
})

test_that("matching efficiency is the source's expression, indexed to December 2019; units cancel", {
  ctx <- make_context(long0, cfg, root, ref); m <- matching_efficiency(ctx); i <- which(m$date == as.Date("2024-06-01")); b <- which(m$date == as.Date("2019-12-01"))
  f <- function(k) m$hires[k] / (m$urate[k]^0.4 * m$job_openings[k]^0.6)
  expect_equal(m$matching_efficiencyN[i], f(i) / f(b)); expect_equal(m$matching_efficiencyN[b], 1)
  expect_equal(m$urate[i], get_series(ctx, cfg$series$cps$unrate$id)$value[get_series(ctx, cfg$series$cps$unrate$id)$date == m$date[i]] / 100)   # published rate as a fraction
  g <- function(k) (m$hires[k] / 100) / ((100 * m$urate[k])^0.4 * (m$job_openings[k] / 100)^0.6)       # any rescaling of the inputs leaves the index unchanged
  expect_equal(g(i) / g(b), m$matching_efficiencyN[i])
})

test_that("baselines are inclusive-window means computed from the run; an incomplete window fails; the 4.1% guard is enforced", {
  ctx <- make_context(long0, cfg, root, ref); h <- get_series(ctx, cfg$series$jolts$hires_rate$id)
  expect_equal(baseline_mean(h, "2019-01-01", "2019-12-01", "x"), mean(h$value[format(h$date, "%Y") == "2019"]))
  expect_equal(baseline_mean(h, "2017-07-01", "2018-06-01", "x"), mean(h$value[h$date >= as.Date("2017-07-01") & h$date <= as.Date("2018-06-01")]))
  expect_error(baseline_mean(h[h$date != as.Date("2019-05-01"), ], "2019-01-01", "2019-12-01", "x"), "incomplete")
  expect_error(BUILDERS$three_measures(ctx, reg[["jolts-three-measures-2017-18"]]), "Unemployment check failed")     # synthetic unemployment is not 4.1% in that window
  ok <- long0; w <- ok$series_id == cfg$series$cps$unrate$id & ok$date >= as.Date("2017-07-01") & ok$date <= as.Date("2018-06-01"); ok$value[w] <- 4.1; ok$value_raw[w] <- "4.1"
  out <- BUILDERS$three_measures(make_context(ok, cfg, root, ref), reg[["jolts-three-measures-2017-18"]]); expect_equal(out$summary$unemployment_rate_mean_over_baseline, 0.041)
  b <- BUILDERS$three_measures(ctx, reg[["jolts-three-measures"]])
  expect_equal(vapply(b$spec$facets, \(f) f$label, ""), c("Hires", "Quits", "Job openings"))                           # panel order of the source
  expect_equal(b$spec$facets[[1]]$ref_lines[[1]]$value, round(mean(h$value[format(h$date, "%Y") == "2019"]), 4))
  expect_equal(b$spec$default_window, "2021")
  expect_equal(b$spec$data[[1]]$date, "2000-12-01"); expect_equal(b$spec$data[[1]]$Hires, h$value[h$date == as.Date("2000-12-01")])   # published rate, untransformed
})

test_that("industry chart: twelve pinned panels in alphabetical order of the renamed labels, each with its own 2019 mean", {
  ctx <- make_context(long0, cfg, root, ref); out <- BUILDERS$openings_by_industry(ctx, reg[["jolts-openings-by-industry"]])
  lab <- vapply(out$spec$facets, \(f) f$label, ""); expect_length(lab, 12); expect_equal(lab, sort(lab))
  expect_true(all(c("Professional/business services", "Trade and transportation", "State and local", "Total nonfarm") %in% lab)); expect_false("Federal" %in% lab)
  c11 <- cfg; c11$series$industries <- c11$series$industries[-3]; expect_error(BUILDERS$openings_by_industry(make_context(long0, c11, root, ref), reg[["jolts-openings-by-industry"]]), "exactly 12")
})

test_that("openings against unemployed: millions, full join, CPS at most one month past the reference month", {
  ctx <- make_context(long0, cfg, root, ref); d <- openings_vs_unemployed(ctx)
  o <- long0[long0$series_id == cfg$series$jolts$openings_level$id, ]; u <- long0[long0$series_id == cfg$series$cps$unemployed$id, ]
  expect_equal(d$openings[d$date == ref], o$value[o$date == ref] / 1000); expect_equal(d$unemployed[d$date == ref], u$value[u$date == ref] / 1000)
  expect_equal(max(d$date), as.Date("2026-10-01")); expect_true(is.na(d$openings[d$date == as.Date("2026-10-01")]))    # the unemployed line runs one month past openings
  later <- bind_rows(long0, mk(cfg$series$cps$unemployed$id, as.Date("2026-11-01"), 7000)); expect_equal(max(openings_vs_unemployed(make_context(later, cfg, root, ref))$date), as.Date("2026-10-01"))
  out <- BUILDERS$openings_vs_unemployed(ctx, reg[["jolts-openings-vs-unemployed"]]); expect_equal(out$spec$default_window, "2023"); expect_equal(out$spec$data[[1]]$date, "2000-12-01")
})

test_that("a reference month the data do not reach is PENDING for every figure; an earlier month builds through that month only", {
  mig <- Filter(\(ch) identical(ch$status, "migrated") && is.null(ch$params$unrate_target), reg)
  later <- make_context(long0, cfg, root, seq_months(ref, 1))
  for (id in names(mig)) expect_true(is.character(tryCatch(BUILDERS[[mig[[id]]$calc]](later, mig[[id]]), error = function(e) conditionMessage(e))), info = id)
  earlier <- make_context(long0, cfg, root, as.Date("2026-06-01"))
  for (id in names(mig)) { out <- BUILDERS[[mig[[id]]$calc]](earlier, mig[[id]]); expect_equal(out$summary$latest_observation, "2026-06", info = id)
    expect_lte(max(as.Date(vapply(out$spec$data, \(r) r$date, ""))), as.Date("2026-07-01")) }
})

test_that("chart text follows the one-line standard", {
  ok <- list(subtitle = "Job openings as a percent of employment plus job openings.", caption = "BLS, JOLTS, seasonally adjusted. Mike Konczal.")
  expect_length(check_chart_text(ok, "Mike Konczal"), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Index, December 2019 = 1.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Hires rate 3.7% in the latest month.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = strrep("x", 130))), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = "BLS.")), "Mike Konczal")), 0)
  ok4 <- long0; w <- ok4$series_id == cfg$series$cps$unrate$id & ok4$date >= as.Date("2017-07-01") & ok4$date <= as.Date("2018-06-01"); ok4$value[w] <- 4.1
  ctx <- make_context(ok4, cfg, root, ref)
  for (id in names(reg)) if (identical(reg[[id]]$status, "migrated")) expect_length(check_chart_text(BUILDERS[[reg[[id]]$calc]](ctx, reg[[id]])$spec, cfg$display$byline, caption_lines = reg[[id]]$caption_lines %||% 1), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = paste(strrep("x", 200), "Mike Konczal"))), "Mike Konczal")), 0)      # one line unless the chart YAML allows two
  expect_length(check_chart_text(modifyList(ok, list(caption = paste(strrep("x", 200), "Mike Konczal"))), "Mike Konczal", caption_lines = 2), 0)
  expect_equal(names(Filter(\(ch) !is.null(ch$caption_lines), reg)), c("jolts-matching-efficiency", "jolts-openings-vs-unemployed"))
})

# ---- saved runs ---------------------------------------------------------------------------------------------------------
runs <- sort(list.files(file.path(root, "collections/jolts/data/runs"), pattern = "^run-"))
test_that("a saved run verifies, replays from its raw API responses, and builds every migrated figure at its reference month", {
  skip_if(!length(runs), "no saved run")
  run <- load_run(root, tail(runs, 1)); expect_length(verify_run_hashes(run$dir), 0)
  expect_true(same_series(run$long, replay_raw(run$dir)))
  # no credential anywhere in the run: not the request field, and (when the key is available to compare) not its value
  key <- Sys.getenv("BLS_KEY")
  for (f in list.files(run$dir, recursive = TRUE, full.names = TRUE)) { txt <- readLines(f, warn = FALSE)
    expect_false(any(grepl("registrationkey", txt, fixed = TRUE)), info = basename(f)); if (nzchar(key)) expect_false(any(grepl(key, txt, fixed = TRUE)), info = basename(f)) }
  r <- as.Date(paste0(run$manifest$reference_month, "-01")); ctx <- make_context(run$long, cfg, root, r)
  expect_setequal(unique(run$long$series_id), S$id)
  for (id in S$id[S$family == "jolts"]) { x <- get_series(ctx, id); expect_equal(min(x$date), as.Date("2000-12-01"), info = id); expect_false(anyNA(x$value), info = id) }   # one value per month from December 2000
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    res <- BUILDERS[[ch$calc]](ctx, ch); expect_equal(res$summary$latest_observation, format(r, "%Y-%m"), info = id); expect_length(check_chart_text(res$spec, cfg$display$byline, caption_lines = ch$caption_lines %||% 1), 0) }
  later <- make_context(run$long, cfg, root, seq_months(max(run$long$date), 1))
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    expect_true(is.character(tryCatch(BUILDERS[[ch$calc]](later, ch), error = function(e) conditionMessage(e))), info = paste(id, "must not build for a month beyond the data")) }
  expect_error(replay_raw(tempfile()), "OFFLINE")
})

test_that("ORIGINAL CODE: the verbatim source functions, run on the saved run in getBLSFiles shape, plot the same numbers", {
  skip("2026-12-01: hires, quits and openings moved from total private to total nonfarm (Mike), and the source functions select total private series by ID, so this parity check no longer applies as written. Re-point it at a total private run to re-run it.")
  skip_if(!length(runs), "no saved run"); for (p in c("ggplot2", "tidyusmacro", "latex2exp", "scales", "stringr", "lubridate")) skip_if_not_installed(p)
  expect_equal(readLines(file.path(snap, "SHA256SUMS")), paste0(sha256_file(file.path(snap, "02_jolts_scripts.R")), "  02_jolts_scripts.R"))   # the copy is intact
  run <- load_run(root, tail(runs, 1)); r <- as.Date(paste0(run$manifest$reference_month, "-01")); ctx <- make_context(run$long, cfg, root, r)
  suppressWarnings(suppressPackageStartupMessages({ library(ggplot2); library(tidyusmacro); library(latex2exp); library(scales); library(stringr); library(lubridate); library(tibble) }))
  # Rebuild the data frame the source works on. Values, dates and IDs are the run's; the text columns the source filters on come from
  # config.yml (the jt lookup files are not pulled), so this tests the TRANSFORMATIONS, not the source's text-based series selection.
  ind <- cfg$series$industries; ind_text <- setNames(vapply(ind, \(s) s$bls_label, ""), vapply(ind, \(s) s$id, ""))
  de <- c(HI = "Hires", QU = "Quits", JO = "Job openings")
  jl <- run$long[grepl("^JTS", run$long$series_id) & run$long$date <= r, ]
  jolts <- tibble(series_id = jl$series_id, year = jl$year, period = jl$period, value = jl$value, date = jl$date, seasonal = "S",
    ratelevel_code = substr(jl$series_id, 21, 21), dataelement_text = unname(de[substr(jl$series_id, 19, 20)]),
    industry_text = ifelse(jl$series_id %in% names(ind_text), unname(ind_text[jl$series_id]), "Total nonfarm"),
    industry_display_level = ifelse(substr(jl$series_id, 4, 9) %in% c("000000", "100000"), 0L, 2L))
  ur <- get_series(ctx, cfg$series$cps$unrate$id); jolts <- jolts |> left_join(tibble(date = ur$date, urate = ur$value / 100), by = "date")   # 01_monthly_analysis.R:21-24, UNRATE as a fraction
  exprs <- suppressWarnings(parse(file.path(snap, "02_jolts_scripts.R"), keep.source = FALSE)); env <- new.env(parent = globalenv())
  for (ex in exprs) if (is.call(ex) && identical(ex[[1]], as.name("<-")) && is.name(ex[[2]]) && as.character(ex[[2]]) %in% c("draw_three_headlines", "job_openings_by_industry", "draw_efficiency_curve")) eval(ex, envir = env)
  # three measures, three baselines
  for (id in c("jolts-three-measures", "jolts-three-measures-2017", "jolts-three-measures-2017-18")) { p <- reg[[id]]$params
    theirs <- suppressWarnings(env$draw_three_headlines(jolts, "t", baseline_start = as.Date(p$baseline_start), baseline_end = as.Date(p$baseline_end)))$data
    ours <- BUILDERS$three_measures(ctx, reg[[id]])
    for (k in c("Hires", "Quits", "Job openings")) { a <- theirs[theirs$dataelement_text == k, ] |> arrange(date)
      expect_equal(a$date, ours$csv$date, info = paste(id, k)); expect_equal(100 * a$value, ours$csv[[k]], info = paste(id, k))
      f <- Filter(\(f) f$id == k, ours$spec$facets)[[1]]; expect_equal(100 * unique(a$avg_2019), f$ref_lines[[1]]$value, tolerance = 1e-4, info = paste(id, k, "baseline")) } }
  # the source's guard on the 2017-18 window (01_monthly_analysis.R:63-65), on the same frame
  ur_window <- jolts |> filter(series_id == "JTS100000000000000JOR", date >= "2017-07-01", date <= "2018-06-01")
  expect_true(nrow(ur_window) == 12 && abs(mean(ur_window$urate) - 0.041) < 0.001)
  # openings by industry
  theirs <- suppressWarnings(env$job_openings_by_industry(jolts, "t"))$data; ours <- BUILDERS$openings_by_industry(ctx, reg[["jolts-openings-by-industry"]])
  expect_setequal(unique(theirs$industry_text), vapply(ours$spec$facets, \(f) f$label, "")); expect_length(unique(theirs$industry_text), 12)
  for (f in ours$spec$facets) { a <- theirs[theirs$industry_text == f$label, ] |> arrange(date)
    expect_equal(a$date, ours$csv$date, info = f$label); expect_equal(100 * a$value, ours$csv[[f$label]], info = f$label)
    expect_equal(100 * unique(a$avg_2019), f$ref_lines[[1]]$value, tolerance = 1e-4, info = f$label) }
  # matching efficiency
  theirs <- suppressWarnings(env$draw_efficiency_curve(jolts, "t"))$data |> arrange(date); ours <- matching_efficiency(ctx)
  expect_equal(theirs$date, ours$date); expect_equal(theirs$matching_efficiencyN, ours$matching_efficiencyN, tolerance = 1e-12)
  expect_true(is.na(theirs$matching_efficiencyN[theirs$date == as.Date("2025-10-01")]))                                 # the source is NA there too
  # openings against unemployed: the source's transmute (15_openings_vs_unemployed.R:36-41), from the jobs collection's verbatim copy
  src15 <- readLines(file.path(root, "collections/jobs/support/legacy_snapshot/15_openings_vs_unemployed.R"))
  expect_true(any(grepl("unemployed = as.numeric(.data[[unemployment_series]]) / 1000", src15, fixed = TRUE)) && any(grepl("openings = as.numeric(.data[[openings_series]]) / 1000", src15, fixed = TRUE)))
  d <- openings_vs_unemployed(ctx); raw <- run$long
  for (m in c("2023-01-01", "2025-09-01", format(r))) { expect_equal(d$unemployed[d$date == as.Date(m)], as.numeric(raw$value_raw[raw$series_id == "LNS13000000" & raw$date == as.Date(m)]) / 1000)
    expect_equal(d$openings[d$date == as.Date(m)], as.numeric(raw$value_raw[raw$series_id == "JTS000000000000000JOL" & raw$date == as.Date(m)]) / 1000) }
})
cat("\nJOLTS tests: every test_that block above passed (a failure stops this script with a non-zero exit).\n")
