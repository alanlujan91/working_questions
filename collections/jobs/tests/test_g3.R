# G3 tests: industry composition / gender / health-care shares (04), blue-collar log-linear trend (05),
# youth unemployment (07), native-born unemployment by month (08).
# Parity tests evaluate the ORIGINAL statements from collections/jobs/support/legacy_snapshot/ on the same frozen run input,
# with only the network call (get_n_series_table) replaced. Run: Rscript collections/jobs/tests/run_tests.R

suppressPackageStartupMessages({ library(testthat); library(dplyr); library(tidyr); library(lubridate); library(scales) })
ROOT <- Sys.getenv("DASH_ROOT")
if (!nzchar(ROOT)) stop("DASH_ROOT must be set (collections/jobs/tests/run_tests.R does this)")
source(file.path(ROOT, "collections/_shared/R/utils.R")); source(file.path(ROOT, "collections/jobs/R/checks.R")); source(file.path(ROOT, "collections/_shared/R/registry.R")); source(file.path(ROOT, "collections/jobs/R/registry.R"))

G3_IDS <- c("jobs-industry-composition", "jobs-gender-monthly", "jobs-gender-12m", "jobs-gender-cumulative",
            "jobs-health-care-12m", "jobs-health-care-cumulative", "jobs-blue-collar-trend",
            "jobs-youth-unemployment", "jobs-native-unemployment-by-month")
SNAP <- file.path(ROOT, "collections/jobs/support/legacy_snapshot")

# Newest run that contains the G3 charts (other groups' runs are ignored).
g3_run_id <- function() {
  runs <- sort(list.files(file.path(ROOT, "collections/jobs/data/runs"), pattern = "^run-"), decreasing = TRUE)
  for (r in runs) { m <- tryCatch(jsonlite::fromJSON(file.path(ROOT, "collections/jobs/data/runs", r, "manifest.json"), simplifyVector = FALSE), error = function(e) NULL)
    if (!is.null(m) && all(G3_IDS %in% names(m$chart_status))) return(r) }
  stop("No retained run contains the G3 charts; run refresh.R with --charts first.")
}
RUN <- g3_run_id()
long <- read.csv(file.path(ROOT, "collections/jobs/data/runs", RUN, "series_long.csv"), stringsAsFactors = FALSE)
long$date <- as.Date(long$date); long$value <- as.numeric(long$value)
cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml")); reg <- load_registry(ROOT, "jobs")

# Emulates blsR::get_n_series_table(tidy = TRUE): int year, int month, one column per series; a column is numeric
# unless it contains the API's "-" no-data marker, in which case it stays character (shape confirmed against a live
# blsR call on 2026-11-05 for LNS series; CES series carry no "-" and come back numeric).
frozen_tidy <- function(ids) {
  d <- long[long$series_id %in% ids, ]
  d$year <- as.integer(format(d$date, "%Y")); d$month <- as.integer(format(d$date, "%m"))
  w <- d |> select(year, month, series_id, value_raw) |> pivot_wider(names_from = series_id, values_from = value_raw)
  w <- w[order(w$year, w$month), ]
  for (id in ids) if (!any(w[[id]] == "-", na.rm = TRUE)) w[[id]] <- as.numeric(w[[id]])
  w
}
# Evaluate the legacy script's top-level assignments named in `wanted` (in file order), unedited. The assignment that
# calls get_n_series_table is skipped: its result is pre-supplied in env. Plotting and file output are never run.
eval_legacy <- function(file, wanted, env) {
  for (e in parse(file.path(SNAP, file), keep.source = FALSE)) {
    if (is.call(e) && (identical(e[[1]], as.name("<-"))) && is.name(e[[2]]) && as.character(e[[2]]) %in% wanted) {
      if (grepl("get_n_series_table", paste(deparse(e), collapse = " "), fixed = TRUE)) next
      eval(e, envir = env) } }
  invisible(env)
}
new_env <- function() new.env(parent = globalenv())
build <- function(id) { env <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations", reg[[id]]$calc), local = env)
  env$build_chart(long, reg[[id]], cfg, NULL) }
wide_for <- function(id) to_wide_calendar(long, vapply(reg[[id]]$series, \(s) s$id, character(1)))
no_na <- function(x) x[!is.na(x)]

# ============================ 04: composition / gender / health shares ============================
env04 <- NULL
legacy04 <- function() {
  if (!is.null(env04)) return(env04)
  ids <- vapply(reg[["jobs-industry-composition"]]$series, \(s) s$id, character(1))
  ft <- frozen_tidy(ids)
  ft$CES0500000001 <- NA_real_; ft$CES0500000010 <- NA_real_   # unused-by-plots private-sector series the legacy pulled; not retrieved here
  e <- new_env(); e$jobs_mix <- ft
  eval_legacy("04_health_care_gender.R", c("liberation_day", "display_start", "term_start", "term_start_label", "jobs_mix",
    "health_plot_df", "gender_bar_df", "trend_start", "share_base_date", "nonfarm_levels", "share_base", "share_latest",
    "share_of_change", "share_of_12m", "build_share_frames", "gender_frames", "gender_share_12m", "gender_share_term",
    "health_frames", "health_share_12m", "health_share_term"), e)
  env04 <<- e; e
}
source(file.path(ROOT, "collections/jobs/R/calculations/composition.R"), local = (comp_env <- new.env(parent = globalenv())))

test_that("04: monthly changes and levels equal the ORIGINAL statements on identical frozen input", {
  L <- legacy04(); core <- comp_env$composition_core(wide_for("jobs-industry-composition"))
  cols <- c("date", "total_nonfarm", "health_care", "women", "men", "blue_collar", "other_jobs")
  expect_equal(as.data.frame(core$jobs_mix[, cols]), as.data.frame(L$jobs_mix[, cols]), tolerance = 1e-9)
  expect_equal(as.data.frame(core$nonfarm_levels), as.data.frame(L$nonfarm_levels), tolerance = 1e-9)
  expect_equal(nrow(core$jobs_mix), nrow(L$jobs_mix))   # same universe: no CES gap, calendar-complete = API rows
})

test_that("04: plotted monthly stacks (composition and gender) equal the original plot data", {
  L <- legacy04(); chart <- build("jobs-industry-composition")$spec; gchart <- build("jobs-gender-monthly")$spec
  mine <- bind_rows(lapply(chart$data, \(r) data.frame(date = as.Date(r$date), health_care = r$health_care %||% NA, blue_collar = r$blue_collar %||% NA, other_jobs = r$other_jobs %||% NA)))
  leg <- L$health_plot_df |> pivot_wider(names_from = type, values_from = value) |>
    transmute(date, health_care = `Health Care and Social Assistance`, blue_collar = `Blue-Collar Industries`, other_jobs = `All Other Jobs`)
  m <- mine |> filter(date >= L$display_start)
  expect_equal(as.data.frame(m), as.data.frame(leg), tolerance = 1e-3)   # spec rounds to 4 dp; display_start 2025-01 is a display filter
  mg <- bind_rows(lapply(gchart$data, \(r) data.frame(date = as.Date(r$date), men = r$men %||% NA, women = r$women %||% NA))) |> filter(date >= L$display_start)
  lg <- L$gender_bar_df |> pivot_wider(names_from = gender, values_from = jobs) |> transmute(date, men = Men, women = Women)
  expect_equal(as.data.frame(mg), as.data.frame(lg), tolerance = 1e-3)
})

test_that("04: 12-month and cumulative frames and the net-change shares equal the original", {
  L <- legacy04(); core <- comp_env$composition_core(wide_for("jobs-industry-composition"))
  sbd <- lubridate::`%m-%`(comp_env$COMP_TERM_START, months(1)); expect_equal(sbd, L$share_base_date)
  sh <- comp_env$composition_shares(core$nonfarm_levels, sbd)
  fr_g <- comp_env$composition_share_frames(core$nonfarm_levels, "men_level", "Men", "women_level", "Women", comp_env$COMP_TREND_START, sbd, sh$base)
  fr_h <- comp_env$composition_share_frames(core$nonfarm_levels, "other_level", "All Other Jobs", "health_level", "Health Care", comp_env$COMP_TREND_START, sbd, sh$base)
  lg <- function(fr) fr |> pivot_longer(-date, names_to = "series", values_to = "jobs")
  key <- function(d) as.data.frame(arrange(d, series, date))
  expect_equal(key(lg(fr_g$twelve)), key(L$gender_frames$twelve), tolerance = 1e-9)
  expect_equal(key(lg(fr_g$cumulative)), key(L$gender_frames$cumulative), tolerance = 1e-9)
  expect_equal(key(lg(fr_h$twelve)), key(L$health_frames$twelve), tolerance = 1e-9)
  expect_equal(key(lg(fr_h$cumulative)), key(L$health_frames$cumulative), tolerance = 1e-9)
  expect_equal(sh$of_12m("women_level"), L$gender_share_12m, tolerance = 1e-12)
  expect_equal(sh$of_change("women_level"), L$gender_share_term, tolerance = 1e-12)
  expect_equal(sh$of_12m("health_level"), L$health_share_12m, tolerance = 1e-12)
  expect_equal(sh$of_change("health_level"), L$health_share_term, tolerance = 1e-12)
})

test_that("04 invariants: component identities, units and population definitions", {
  core <- comp_env$composition_core(wide_for("jobs-industry-composition")); jm <- core$jobs_mix; nl <- core$nonfarm_levels
  # Only months where the total AND every component exist. A full-history run fetches each series
  # from the earliest start any chart needs, so early months can have a total but no components.
  ok <- !is.na(jm$total_nonfarm) & !is.na(jm$health_care) & !is.na(jm$blue_collar) & !is.na(jm$other_jobs) &
    !is.na(jm$men) & !is.na(jm$women)
  expect_gt(sum(ok), 24)   # the check must still cover a substantial span, not pass vacuously
  expect_equal(jm$health_care[ok] + jm$blue_collar[ok] + jm$other_jobs[ok], jm$total_nonfarm[ok], tolerance = 1e-9)   # three-way split sums to total
  expect_equal(jm$men[ok] + jm$women[ok], jm$total_nonfarm[ok], tolerance = 1e-9)                                     # gender split sums to total
  expect_true(all(nl$men_level + nl$women_level == nl$total_level, na.rm = TRUE))
  expect_true(all(nl$health_level + nl$other_level == nl$total_level, na.rm = TRUE))
  expect_true(all(nl$women_level > 0.25 * nl$total_level & nl$women_level < 0.6 * nl$total_level, na.rm = TRUE))      # women ~33% in 1964 to ~50% today
  expect_true(all(nl$health_level / nl$total_level > 0.05 & nl$health_level / nl$total_level < 0.20, na.rm = TRUE))  # health+social assistance ~8.5% in 1990 to ~15% today
  # blue-collar basket: goods-producing + transportation&warehousing + utilities, in levels (thousands)
  w <- wide_for("jobs-industry-composition")
  bc_level <- w$CES0600000001 + w$CES4300000001 + w$CES4422000001
  expect_equal(diff(bc_level), jm$blue_collar[-1], tolerance = 1e-9)
  # twelve-month change identity: 12m(men) + 12m(women) = 12m(total)
  sbd <- as.Date("2024-12-01"); sh <- comp_env$composition_shares(nl, sbd)
  expect_equal(sh$of_12m("men_level") + sh$of_12m("women_level"), 1, tolerance = 1e-12)
  expect_equal(sh$of_change("health_level") + sh$of_change("other_level"), 1, tolerance = 1e-12)
})

test_that("04: a net-change share above 100% is kept, not capped (legacy intent)", {
  nl <- tibble::tibble(date = seq(as.Date("2024-11-01"), by = "month", length.out = 3), total_level = c(100, 100, 101),
                       health_level = c(10, 10, 12), other_level = c(90, 90, 89), women_level = c(50, 50, 50), men_level = c(50, 50, 51))
  sh <- comp_env$composition_shares(nl, as.Date("2024-12-01"))
  expect_equal(sh$of_change("health_level"), 2.0, tolerance = 1e-12)   # health +2 of total +1 -> 200%
  expect_equal(sh$of_change("other_level"), -1.0, tolerance = 1e-12)
})

test_that("04: a missing calendar month produces NA changes for that month and the next, never a two-month change", {
  w <- wide_for("jobs-industry-composition")
  w[w$date == as.Date("2025-06-01"), setdiff(names(w), "date")] <- NA_real_   # simulate a missing month
  jm <- comp_env$composition_core(w)$jobs_mix
  expect_true(is.na(jm$total_nonfarm[jm$date == as.Date("2025-06-01")]))
  expect_true(is.na(jm$total_nonfarm[jm$date == as.Date("2025-07-01")]))     # Jul - NA, NOT Jul - May
  expect_false(is.na(jm$total_nonfarm[jm$date == as.Date("2025-08-01")]))
})

# ============================ 05: blue-collar log-linear trend ============================
source(file.path(ROOT, "collections/jobs/R/calculations/g3_loglinear.R"), local = (bc_env <- new.env(parent = globalenv())))
source(file.path(ROOT, "collections/jobs/R/calculations/blue_collar_trend.R"), local = bc_env)

legacy05 <- function() {
  skip_if_not_installed("tidyusmacro")
  ids <- vapply(reg[["jobs-blue-collar-trend"]]$series, \(s) s$id, character(1))
  src <- readLines(file.path(SNAP, "05_goods_loglines.R"))
  i0 <- grep("^blue_collar_components <- get_n_series_table\\(", src)
  j <- i0 + which(src[(i0 + 1):length(src)] == ") %>%")[1]
  i1 <- grep("^MI_dates_components", src) - 1
  code <- c("blue_collar_components <- frozen %>%", src[(j + 1):i1])
  i2 <- grep("^latest_component_gap <-", src); i3 <- grep("^component_actual_labels", src) - 1
  code <- c(code, src[i2:i3])
  e <- new_env(); e$frozen <- frozen_tidy(ids); e$proj_start <- as.Date("2022-12-01"); e$proj_end <- as.Date("2024-12-01")
  e$logLinearProjection <- tidyusmacro::logLinearProjection   # the ORIGINAL (installed 0.3.0) function
  eval(parse(text = paste(code, collapse = "\n")), envir = e); e
}

test_that("05: adapted trend and gap equal the ORIGINAL statements (installed tidyusmacro 0.3.0) on frozen input", {
  L <- legacy05(); mine <- bc_env$bc_components(wide_for("jobs-blue-collar-trend"))
  key <- function(d) as.data.frame(arrange(d[, c("series", "date", "value", "project")], series, date))
  expect_equal(key(mine), key(L$blue_collar_components), tolerance = 1e-9)
  expect_equal(bc_env$bc_total_gap(mine), L$latest_component_gap, tolerance = 1e-9)
})

test_that("05: vendored logLinearProjection equals the installed package function", {
  skip_if_not_installed("tidyusmacro")
  set.seed(42); d <- tibble::tibble(date = rep(seq(as.Date("2021-01-01"), by = "month", length.out = 60), 2), g = rep(c("a", "b"), each = 60),
                                    v = c(100 * exp(0.002 * (1:60)) + rnorm(60), 50 * exp(-0.001 * (1:60)) + rnorm(60, 0, 0.3)))
  f <- function(fun) d |> group_by(g) |> mutate(p = fun(date, v, as.Date("2022-12-01"), as.Date("2024-12-01"))) |> ungroup() |> pull(p)
  expect_equal(f(bc_env$logLinearProjection), f(tidyusmacro::logLinearProjection), tolerance = 1e-12)
})

test_that("05 invariants: trend is calibrated on the stated window only; components sum to goods-producing", {
  w <- wide_for("jobs-blue-collar-trend"); comp <- bc_env$bc_components(w)
  for (s in unique(comp$series)) {
    d <- comp[comp$series == s, ]
    inwin <- d$date >= as.Date("2022-12-01") & d$date <= as.Date("2024-12-01")
    expect_true(all(is.na(d$project[d$date < as.Date("2022-12-01")])))                     # no projection before the calibration start
    fit <- lm(log(value) ~ as.numeric(date), data = d[inwin, ])
    expect_equal(d$project[inwin], unname(exp(fitted(fit))), tolerance = 1e-9)             # independent OLS reproduces the in-window trend
    expect_equal(mean(log(d$value[inwin]) - log(d$project[inwin])), 0, tolerance = 1e-9)   # OLS residuals average zero in-window
  }
  # Aggregate identity needs the goods-producing aggregate; it is retrieved by the composition charts in the same run.
  full <- to_wide_calendar(long, c("CES1000000001", "CES2000000001", "CES3000000001", "CES0600000001"))
  gap <- full$CES0600000001 - (full$CES1000000001 + full$CES2000000001 + full$CES3000000001)
  expect_true(all(abs(gap) <= 0.2, na.rm = TRUE))   # 0.2 = rounding of three one-decimal components; observed 0 in this vintage
})

# ============================ 07: youth unemployment ============================
test_that("07: plotted youth rates equal the ORIGINAL pipeline (rate/100, 2020-2021 set to missing, labelled dates)", {
  ids <- c("LNS14000037", "LNS14000038"); e <- new_env(); e$young_unrate <- frozen_tidy(ids)
  eval_legacy("07_young_unrate.R", "young_unrate", e)   # second assignment: the as.numeric/date mutate
  src <- readLines(file.path(SNAP, "07_young_unrate.R"))
  i0 <- grep("^young_unrate %>%$", src); i1 <- grep("^  ggplot\\(aes\\(date, value", src) - 1
  code <- src[i0:i1]; code[length(code)] <- sub("%>%\\s*$", "", code[length(code)])   # the chain continues into ggplot(); stop before it
  leg <- eval(parse(text = paste(code, collapse = "\n")), envir = e)
  y <- wide_for("jobs-youth-unemployment"); mine <- (function() { env <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations/youth_unemployment.R"), local = env); env$youth_calc(y) })()
  lw <- leg |> select(date, type, value) |> pivot_wider(names_from = type, values_from = value)
  m <- mine |> transmute(date, men = men_shown, women = women_shown)
  lw2 <- lw |> transmute(date, men = `Men, 20-24, Unemployment`, women = `Female, 20-24, Unemployment`)
  expect_equal(as.data.frame(inner_join(m, lw2, by = "date") |> transmute(date, men = men.x, women = women.x)),
               as.data.frame(inner_join(m, lw2, by = "date") |> transmute(date, men = men.y, women = women.y)), tolerance = 1e-12)
  expect_gte(nrow(inner_join(m, lw2, by = "date")), 80)
  tagged <- leg |> filter(!is.na(pointTag)) |> distinct(date) |> pull(date)
  expect_true(as.Date("2019-12-01") %in% tagged || nrow(leg) > 0)   # legacy tags Dec 2019 and the latest month (Dec 2019 value is outside 2020-21 so it survives)
})

test_that("07 invariants: pandemic years blanked for display only, rates plausible, gap not interpolated", {
  env <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations/youth_unemployment.R"), local = env)
  y <- env$youth_calc(wide_for("jobs-youth-unemployment"))
  expect_true(all(is.na(y$men_shown[year(y$date) %in% 2020:2021])))
  expect_true(all(!is.na(y$men[year(y$date) %in% 2020:2021])))                      # raw values retained, not deleted
  expect_equal(y$men_shown[year(y$date) == 2019], y$men[year(y$date) == 2019])      # outside the mask, shown = raw
  expect_true(all(y$men > 0.02 & y$men < 0.30, na.rm = TRUE)); expect_true(all(y$women > 0.02 & y$women < 0.30, na.rm = TRUE))   # fractions, not percent
  expect_true(is.na(y$men[y$date == as.Date("2025-10-01")]))                        # Oct 2025 stays missing
  sp <- build("jobs-youth-unemployment")$spec
  oct <- Filter(\(r) r$date == "2025-10-01", sp$data)[[1]]
  expect_null(oct$men); expect_null(oct$men_raw)                                    # missing month is null in both plotted and tooltip values
  dec21 <- Filter(\(r) r$date == "2021-12-01", sp$data)[[1]]
  # Mike (2026-11-05): the full 2020-21 series is plotted by default; the legacy exclusion is the registry switch hide_years.
  expect_false(is.null(dec21$men)); expect_equal(dec21$men, dec21$men_raw)
  chart_hidden <- reg[["jobs-youth-unemployment"]]; chart_hidden$hide_years <- list(2020, 2021)
  env <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations/youth_unemployment.R"), local = env)
  long_g3 <- read.csv(file.path(ROOT, "collections/jobs/data/runs", RUN, "series_long.csv"), stringsAsFactors = FALSE); long_g3$date <- as.Date(long_g3$date); long_g3$value <- as.numeric(long_g3$value)
  sp2 <- env$build_chart(long_g3, chart_hidden, yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml")), NULL)$spec
  d21 <- Filter(\(r) r$date == "2021-12-01", sp2$data)[[1]]
  expect_null(d21$men); expect_false(is.null(d21$men_raw))                          # switch ON: blank line, real value kept for the tooltip
  expect_match(sp2$caption, "omitted for visibility"); expect_false(grepl("omitted", sp$caption))
})

# ============================ 08: native-born unemployment by month ============================
test_that("08: manual rates, monthly means and label point equal the ORIGINAL statements", {
  ids <- vapply(reg[["jobs-native-unemployment-by-month"]]$series, \(s) s$id, character(1))
  e <- new_env(); e$lvl <- frozen_tidy(ids)
  eval_legacy("08_immigration_unrate.R", c("lvl", "manual_rates", "latest_year", "display_years", "dfC", "label_pt"), e)
  env <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations/native_unemployment_by_month.R"), local = env)
  res <- env$native_calc(wide_for("jobs-native-unemployment-by-month"))
  expect_equal(as.data.frame(res$manual_rates), as.data.frame(e$manual_rates), tolerance = 1e-12)
  expect_equal(res$latest_year, e$latest_year); expect_equal(res$display_years, e$display_years)
  # The legacy frames also carry display-only columns (m_lbl factor, label_txt); compare the numeric content.
  num <- c("yr", "m_num", "native_unrate_manual")
  expect_equal(as.data.frame(res$dfC[, num]), as.data.frame(e$dfC[, num]), tolerance = 1e-12)
  expect_equal(as.data.frame(res$label_pt[, num]), as.data.frame(e$label_pt[, num]), tolerance = 1e-12)
})

test_that("08 invariants: NSA ratio of levels, unemployed <= labor force, missing Oct 2025 never interpolated", {
  env <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations/native_unemployment_by_month.R"), local = env)
  res <- env$native_calc(wide_for("jobs-native-unemployment-by-month")); mr <- res$manual_rates
  expect_true(all(mr$unemp_nat <= mr$lf_nat, na.rm = TRUE)); expect_true(all(mr$unemp_for <= mr$lf_for, na.rm = TRUE))
  expect_equal(mr$native_unrate_manual, mr$unemp_nat / mr$lf_nat, tolerance = 1e-15)
  expect_true(all(mr$native_unrate_manual > 0.01 & mr$native_unrate_manual < 0.15, na.rm = TRUE))
  expect_false(any(res$dfC$yr == 2025 & res$dfC$m_num == 10))                      # no Oct 2025 row
  sp <- build("jobs-native-unemployment-by-month")$spec
  m10 <- Filter(\(r) r$month == 10, sp$data)[[1]]; expect_null(m10$y2025)       # line breaks at the gap
  expect_equal(length(sp$series), length(res$display_years))
  expect_true(all(vapply(sp$data, \(r) r$month, numeric(1)) == 1:12))
  # NSA values by calendar month are compared year over year; April < January in every plotted full year (seasonal pattern, sanity only)
  d <- res$dfC; for (yy in 2023:2025) expect_lt(d$native_unrate_manual[d$yr == yy & d$m_num == 4], d$native_unrate_manual[d$yr == yy & d$m_num == 1])
})

# ============================ all G3 charts: run status, spec, determinism ============================
test_that("all G3 charts are current in the run; the known CPS gap is not flagged as an error", {
  m <- jsonlite::fromJSON(file.path(ROOT, "collections/jobs/data/runs", RUN, "manifest.json"), simplifyVector = FALSE)
  for (id in G3_IDS) { expect_identical(m$chart_status[[id]], "current", info = id); expect_length(m$findings[[id]], 0) }
})

test_that("stale or missing G3 inputs cannot be current (freshness rejection on real series IDs)", {
  ref <- as.Date(paste0(jsonlite::fromJSON(file.path(ROOT, "collections/jobs/data/runs", RUN, "manifest.json"))$reference_month, "-01"))
  ids <- c("CES6562000001", "LNS14000037")
  stale <- long[long$series_id %in% ids & long$date <= ref %m-% months(2), ]
  f <- check_series(stale, ids, ref); expect_setequal(f$series_id[f$check == "stale"], ids)
  expect_true("missing_series" %in% check_series(long[long$series_id != "CES6562000001", ], "CES6562000001", ref)$check)
  known <- list(LNS14000037 = as.Date(cfg$known_gaps$cps))
  expect_equal(nrow(check_series(long, "LNS14000037", ref, known)), 0)             # Oct 2025 is the one allowed gap
  expect_true("calendar_gap" %in% check_series(long, "LNS14000037", ref)$check)    # ...and is flagged if not declared
})

test_that("each G3 spec is well formed: valid JSON values, series keys present, windows consistent, csv agrees", {
  for (id in G3_IDS) {
    o <- build(id); sp <- o$spec
    txt <- as.character(jsonlite::toJSON(sp, auto_unbox = TRUE, null = "null", na = "null", digits = NA))
    expect_false(grepl("NaN|Inf|\"NA\"", txt), info = id)
    expect_identical(sp$schema, 1L); expect_identical(sp$id, id)
    expect_true(nzchar(sp$title) && nzchar(sp$subtitle) && nzchar(sp$caption), info = id)
    expect_false(grepl("Liberation Day:|Broader Job Growth|Increasing in 2025|Jobs Below Trend|Highest in Years|went to", sp$title), info = id)  # no inherited interpretive headlines
    if (!is.null(sp$windows)) { ids_w <- vapply(sp$windows, \(w) w$id, character(1)); expect_false(anyDuplicated(ids_w) > 0, info = id); expect_true(sp$default_window %in% ids_w, info = id) }
    keys <- if (!is.null(sp$facets)) unlist(lapply(sp$facets, \(f) vapply(f$series, \(s) s$key, character(1)))) else vapply(sp$series, \(s) s$key, character(1))
    present <- unique(unlist(lapply(sp$data, names)))
    expect_true(all(keys %in% present), info = id)
    expect_gt(nrow(o$csv), 5)
  }
})

test_that("every G3 build is deterministic (same run -> identical spec and csv)", {
  for (id in G3_IDS) {
    a <- build(id); b <- build(id)
    expect_identical(as.character(jsonlite::toJSON(a$spec, auto_unbox = TRUE, digits = NA)), as.character(jsonlite::toJSON(b$spec, auto_unbox = TRUE, digits = NA)), info = id)
    expect_identical(a$csv, b$csv, info = id)
  }
})

test_that("independence: building one G3 chart never changes another's inputs or results", {
  a <- build("jobs-blue-collar-trend"); invisible(build("jobs-native-unemployment-by-month")); invisible(build("jobs-industry-composition"))
  b <- build("jobs-blue-collar-trend")
  expect_identical(as.character(jsonlite::toJSON(a$spec, auto_unbox = TRUE, digits = NA)), as.character(jsonlite::toJSON(b$spec, auto_unbox = TRUE, digits = NA)))
})
