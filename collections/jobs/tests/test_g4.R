# Acceptance tests for port group G4: jobs-unemployment-reasons, jobs-wage-momentum,
# jobs-unemployment-duration, jobs-unrate-change-by-group (+ held fragments).
# Run: DASH_ROOT=<project root> Rscript -e 'testthat::test_file("collections/jobs/tests/test_g4.R")'
# Parity tests evaluate the ORIGINAL statements, extracted verbatim from collections/jobs/support/legacy_snapshot/, on a
# frozen run. Only the network call (or plotting) is removed; no calculation statement is edited.

suppressPackageStartupMessages({ library(testthat); library(dplyr); library(tidyr); library(lubridate); library(stringr) })
ROOT <- Sys.getenv("DASH_ROOT", unset = getwd())
if (basename(ROOT) == "jobs") ROOT <- dirname(ROOT)      # tolerate a root finder that stops at collections/jobs/README.md
source(file.path(ROOT, "collections/_shared/R/utils.R")); source(file.path(ROOT, "collections/jobs/R/checks.R")); source(file.path(ROOT, "collections/_shared/R/registry.R")); source(file.path(ROOT, "collections/jobs/R/registry.R"))
for (f in c("unemployment_reasons", "wage_momentum", "unemployment_duration", "unrate_change_by_group")) {
  e <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations", paste0(f, ".R")), local = e); assign(f, e)
}
G4_IDS <- c("jobs-unemployment-reasons", "jobs-wage-momentum", "jobs-unemployment-duration", "jobs-unrate-change-by-group")
SNAP <- file.path(ROOT, "collections/jobs/support/legacy_snapshot")
reg <- load_registry(ROOT, "jobs")

# Latest retained run in which all four G4 charts were current.
g4_run <- function() {
  runs <- sort(list.files(file.path(ROOT, "collections/jobs/data/runs"), pattern = "^run-"), decreasing = TRUE)
  for (r in runs) { m <- try(jsonlite::fromJSON(file.path(ROOT, "collections/jobs/data/runs", r, "manifest.json"), simplifyVector = FALSE), silent = TRUE)
    if (!inherits(m, "try-error") && all(vapply(G4_IDS, \(i) identical(m$chart_status[[i]], "current"), logical(1)))) return(r) }
  stop("No retained run has all G4 charts current; run refresh.R --charts first.")
}
RUN <- g4_run()
long_all <- read.csv(file.path(ROOT, "collections/jobs/data/runs", RUN, "series_long.csv"), stringsAsFactors = FALSE)
long_all$date <- as.Date(long_all$date); long_all$value <- as.numeric(long_all$value)
ids_of <- function(id) vapply(reg[[id]]$series, \(s) s$id, character(1))
cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))

# Emulates blsR::get_n_series_table(tidy = TRUE): int year, int month, one chr column per series
# (shape confirmed against a live blsR call on 2026-11-05).
frozen_tidy <- function(ids) {
  d <- long_all[long_all$series_id %in% ids, ] |> mutate(year = year(date), month = month(date)) |>
    select(year, month, series_id, value_raw) |> pivot_wider(names_from = series_id, values_from = value_raw)
  d[order(d$year, d$month), c("year", "month", ids)]
}
legacy_lines <- function(file) readLines(file.path(SNAP, file), encoding = "UTF-8")
mk_long <- function(id, dates, vals) data.frame(series_id = id, date = as.Date(dates), value = vals,
  value_raw = ifelse(is.na(vals), "-", as.character(vals)), stringsAsFactors = FALSE)

# ---------------------------------------------------------------------------------------------------------
# jobs-unemployment-reasons
# ---------------------------------------------------------------------------------------------------------
legacy_reasons_plot_data <- function(unrate_types, start_date = "2023-01-01") {
  src <- legacy_lines("graphic_scripts.R")
  i0 <- grep("^unemployment_rate_by_type <- function", src)
  a <- i0 + grep("^  job_leavers <- cps_jobs_data", src[(i0 + 1):length(src)])[1]
  b <- a + grep("^    filter\\(date >= year_delay\\)", src[a:length(src)])[1] - 1
  env <- new.env(); env$cps_jobs_data <- unrate_types; env$start_date <- start_date; env$axis_months <- 6
  eval(parse(text = paste(src[a:b], collapse = "\n")), envir = env)   # verbatim statements
  env$plot_data
}

test_that("reasons: adapted calculation equals the ORIGINAL helper statements on identical frozen input", {
  ids <- ids_of("jobs-unemployment-reasons")
  unrate_types <- long_all[long_all$series_id %in% ids, c("date", "series_id", "value")]   # the table script 09 builds
  legacy <- legacy_reasons_plot_data(as_tibble(unrate_types))
  res <- unemployment_reasons$reasons_calc(to_wide_calendar(long_all, ids))
  titles <- c(job_leavers = "Job Leavers Unemployment Rate", entrants = "New Entrants and Reentrants",
              on_temporary_layoff = "Job Losers on Temporary Layoff", not_on_temporary_layoff = "Job Losers Not on Temporary Layoff")
  mine <- res$data |> pivot_longer(-date, names_to = "k", values_to = "value") |>
    mutate(series_title = titles[k]) |> filter(!is.na(value), date >= as.Date("2023-01-01")) |>
    mutate(pre_value = res$benchmarks[k]) |> select(date, series_title, value, pre_value)
  key <- c("date", "series_title")
  j <- inner_join(as.data.frame(legacy)[, c(key, "value", "pre_value")], as.data.frame(mine), by = key, suffix = c(".l", ".m"))
  expect_equal(nrow(j), nrow(legacy)); expect_equal(nrow(j), nrow(mine))
  expect_equal(j$value.l, j$value.m, tolerance = 1e-12)
  expect_equal(j$pre_value.l, unname(j$pre_value.m), tolerance = 1e-12)
})

test_that("reasons: helper average year (2024) and caller display start (2023) are separate settings", {
  ch <- reg[["jobs-unemployment-reasons"]]
  expect_equal(ch$params$benchmark_year, 2024); expect_equal(ch$params$display_start, "2023-01-01")
  b24 <- unemployment_reasons$reasons_calc(to_wide_calendar(long_all, ids_of("jobs-unemployment-reasons")), 2024)$benchmarks
  b23 <- unemployment_reasons$reasons_calc(to_wide_calendar(long_all, ids_of("jobs-unemployment-reasons")), 2023)$benchmarks
  expect_false(isTRUE(all.equal(b24, b23)))             # the benchmark year matters, so it must not follow display start
})

test_that("reasons: economic invariants (units, denominator, component reconciliation)", {
  ids <- ids_of("jobs-unemployment-reasons"); w <- to_wide_calendar(long_all, ids)
  expect_true(all(w$LNS11000000[!is.na(w$LNS11000000)] > 5e4))   # labor force in thousands, not a rate (~60M in 1948)
  d <- unemployment_reasons$reasons_calc(w)$data
  expect_true(all(unlist(d[-1]) >= 0, na.rm = TRUE))
  # Each category is a part of total unemployment, so no category share can exceed the total rate (small SA slack).
  tot_share <- w$LNS13000000 / w$LNS11000000
  for (k in names(d)[-1]) expect_true(all(d[[k]] <= tot_share + 0.0015, na.rm = TRUE), info = k)
  expect_true(all(tot_share[!is.na(tot_share)] < 0.2))                                  # a rate, not a level (pandemic peak ~14.8%)
  gap <- unemployment_reasons$reasons_component_gap_pp(w)
  # SA components are adjusted individually and need not sum to the SA total: max 0.076 pp since 2019
  # (2026-11 pull) and up to 0.284 pp earlier in 1967-2026 history.
  expect_lt(max(abs(gap[w$date >= as.Date("2019-01-01")]), na.rm = TRUE), 0.15)
  expect_lt(max(abs(gap), na.rm = TRUE), 0.35)
  # and the rate itself: total unemployment level / labor force matches BLS' published unemployment rate to rounding
  rate <- w$LNS13000000 / w$LNS11000000 * 100
  pub <- long_all[long_all$series_id == "LNS14000000", ]
  if (nrow(pub)) { m <- merge(data.frame(date = w$date, rate), pub[, c("date", "value")], by = "date"); m <- m[complete.cases(m), ]
    expect_lt(max(abs(m$rate - m$value)), 0.06) }   # BLS publishes the rate rounded to 0.1 pp
})

# ---------------------------------------------------------------------------------------------------------
# jobs-wage-momentum
# ---------------------------------------------------------------------------------------------------------
legacy_wage_rows <- function(ces_long) {
  src <- legacy_lines("graphic_scripts.R")
  i0 <- grep("^three_six_wages <- function", src)
  a <- i0 + grep("^  ces_data <- ces_data %>% filter", src[(i0 + 1):length(src)])[1]
  g <- a + grep("^\\s+ggplot\\(aes\\($", src[a:length(src)])[1] - 1            # first ggplot( after the calculations
  blk <- src[a:(g - 1)]
  k <- grep("^  AHE %>%$", blk); blk[k] <- "  legacy_wage <- AHE %>%"
  blk[length(blk)] <- sub("\\s*%>%\\s*$", "", blk[length(blk)])                # drop the dangling pipe into ggplot
  env <- new.env(); env$ces_data <- ces_long; env$series_analysis <- "CES0500000003"
  eval(parse(text = paste(blk, collapse = "\n")), envir = env)
  env$legacy_wage
}

test_that("wage: 3- and 6-month changes equal the ORIGINAL statements; 1-month equals except where legacy hid it", {
  ces <- long_all[long_all$series_id == "CES0500000003", c("date", "series_id", "value")]
  legacy <- legacy_wage_rows(as_tibble(ces))
  mine <- wage_momentum$wage_calc(to_wide_calendar(long_all, "CES0500000003"))
  l3 <- legacy |> filter(time_length == "3-Month Change") |> select(date, change, one_month)
  l6 <- legacy |> filter(time_length == "6-Month Change") |> select(date, change)
  m <- mine |> filter(date >= as.Date("2024-01-01"))
  expect_equal(l3$change, m$three_month, tolerance = 1e-12); expect_equal(l6$change, m$six_month, tolerance = 1e-12)
  both <- !is.na(l3$one_month)
  expect_equal(l3$one_month[both], m$one_month[both], tolerance = 1e-12)
  # Anything legacy blanked (other than a missing input) must be a month whose 1-month change equals the previous
  # row's: those are the hidden genuine equal changes the port now keeps.
  hidden <- which(!both & !is.na(m$one_month))
  prev_equal <- m$one_month == dplyr::lag(m$one_month, 1)
  expect_true(all(prev_equal[hidden], na.rm = TRUE) || length(hidden) == 0)
})

test_that("wage: equal adjacent 1-month changes are both kept (legacy hid one)", {
  v <- c(100, 110, 121, 133.1, 146.41, 161.051, 177.1561, 194.87171)         # exactly 10% per month
  d0 <- as.Date("2025-01-01"); dates <- seq(d0, by = "month", length.out = length(v))
  long <- mk_long("CES0500000003", dates, v)
  mine <- wage_momentum$wage_calc(to_wide_calendar(long, "CES0500000003"))
  expect_equal(nrow(mine), length(v))                                           # one row per month
  expect_true(all(abs(mine$one_month[-1] - (1.1^12 - 1)) < 1e-9))              # every month shows its real change
  leg <- legacy_wage_rows(as_tibble(long[, c("date", "series_id", "value")])) |> filter(time_length == "3-Month Change")
  expect_true(any(is.na(leg$one_month[-1])))                                    # demonstrates the legacy suppression
  expect_equal(sum(!is.na(mine$one_month)), length(v) - 1)                      # port suppresses nothing
})

test_that("wage: compounding identity and annualization (constant monthly growth)", {
  g <- 1.002; v <- 100 * g^(0:13)
  long <- mk_long("CES0500000003", seq(as.Date("2025-01-01"), by = "month", length.out = 14), v)
  m <- wage_momentum$wage_calc(to_wide_calendar(long, "CES0500000003"))
  expect_equal(m$one_month[14], g^12 - 1, tolerance = 1e-12)
  expect_equal(m$three_month[14], g^12 - 1, tolerance = 1e-12)                  # annualized horizons agree when growth is constant
  expect_equal(m$six_month[14], g^12 - 1, tolerance = 1e-12)
})

test_that("wage: a missing month gives NA, and lags never bridge the gap", {
  dates <- as.Date(c("2025-01-01", "2025-02-01", "2025-03-01", "2025-05-01", "2025-06-01", "2025-07-01", "2025-08-01"))
  long <- mk_long("CES0500000003", dates, c(100, 101, 102, 104, 105, 106, 107))
  m <- wage_momentum$wage_calc(to_wide_calendar(long, "CES0500000003"))
  expect_equal(nrow(m), 8)                                                      # April exists as an NA row
  expect_true(is.na(m$one_month[m$date == as.Date("2025-04-01")]))
  expect_true(is.na(m$one_month[m$date == as.Date("2025-05-01")]))              # May - NA, not May - March
  expect_true(is.na(m$three_month[m$date == as.Date("2025-07-01")]))           # lag 3 lands on the missing April
  expect_false(is.na(m$three_month[m$date == as.Date("2025-08-01")]))
})

test_that("wage: labelled nominal, never real", {
  out <- wage_momentum$build_chart(long_all, reg[["jobs-wage-momentum"]], cfg, NULL)$spec
  txt <- tolower(paste(out$title, out$subtitle, out$caption))
  expect_true(grepl("nominal", txt)); expect_false(grepl("real wage|purchasing power|inflation-adjusted growth", txt))
  expect_true(grepl("not adjusted for inflation", tolower(out$caption)))
  w <- to_wide_calendar(long_all, "CES0500000003")$CES0500000003
  expect_true(all(w > 10 & w < 80, na.rm = TRUE))                               # dollars per hour ($20.05 at 2006 start)
})

# ---------------------------------------------------------------------------------------------------------
# jobs-unemployment-duration
# ---------------------------------------------------------------------------------------------------------
legacy_duration <- function(tidy) {
  src <- legacy_lines("11_unemployment_durations.R")
  i_call <- grep("^duration <- get_n_series_table\\(", src)
  j_close <- i_call + which(src[(i_call + 1):length(src)] == ") %>%")[1]
  i_val <- grep("^duration\\$value <- as.numeric\\(duration\\$value\\)", src)
  k0 <- grep("^duration %>%$", src)[1]
  k1 <- grep("^  ggplot\\(aes\\(date, value, color = type", src)[1]
  blk2 <- src[k0:(k1 - 1)]; blk2[1] <- "legacy_plot <- duration %>%"; blk2[length(blk2)] <- sub("\\s*%>%\\s*$", "", blk2[length(blk2)])
  env <- new.env(); env$frozen_tidy <- tidy
  # as.numeric("-") warns: that is the legacy statement turning the API's no-data marker into NA, as intended.
  suppressWarnings(eval(parse(text = paste(c("duration <- frozen_tidy %>%", src[(j_close + 1):i_val], blk2), collapse = "\n")), envir = env))
  env$legacy_plot
}

test_that("duration: adapted calculation equals the ORIGINAL statements of script 11 on frozen input", {
  ids <- ids_of("jobs-unemployment-duration")
  legacy <- legacy_duration(frozen_tidy(c("LNS13008276", "LNS13008275")))
  res <- unemployment_duration$duration_calc(to_wide_calendar(long_all, ids), 2024)
  mine <- res$data |> pivot_longer(-date, names_to = "type", values_to = "value") |>
    mutate(type = if_else(type == "median_weeks", "Median Weeks Unemployed", "Average Weeks Unemployed"),
           pre_value = res$benchmarks[if_else(type == "Median Weeks Unemployed", "median_weeks", "average_weeks")]) |>
    filter(date >= as.Date("2022-01-01"))
  j <- inner_join(as.data.frame(legacy)[, c("date", "type", "value", "pre_value")], as.data.frame(mine), by = c("date", "type"), suffix = c(".l", ".m"))
  expect_equal(nrow(j), nrow(legacy)); expect_equal(nrow(j), nrow(mine))
  expect_equal(j$value.l, j$value.m, tolerance = 1e-12)
  expect_equal(j$pre_value.l, unname(j$pre_value.m), tolerance = 1e-12)
})

test_that("duration: uses 2024 average and 1980 default display and keeps series mapping", {
  ch <- reg[["jobs-unemployment-duration"]]
  expect_equal(ch$params$benchmark_year, 2024); expect_equal(ch$params$display_start, "1980-01-01")
  s <- unemployment_duration$build_chart(long_all, ch, cfg, NULL)$spec
  expect_equal(s$default_window, "1980")
  lab <- setNames(vapply(s$series, \(x) x$label, ""), vapply(s$series, \(x) x$key, ""))
  expect_equal(unname(lab["median_weeks"]), "Median Weeks Unemployed")
  d <- unemployment_duration$duration_calc(to_wide_calendar(long_all, ids_of("jobs-unemployment-duration")))$data
  # median series is LNS13008276: its level is below the mean for a right-skewed duration distribution
  expect_true(all(d$median_weeks <= d$average_weeks, na.rm = TRUE))
  expect_true(all(d$average_weeks > 0 & d$average_weeks < 80, na.rm = TRUE))      # weeks
})

# ---------------------------------------------------------------------------------------------------------
# jobs-unrate-change-by-group
# ---------------------------------------------------------------------------------------------------------
test_that("by-group: change, latest, baseline and sort order equal the ORIGINAL statements on frozen input", {
  src <- legacy_lines("12_where_unrate_increased.R")
  h0 <- grep("^unrate_lookup <- tribble", src); h1 <- grep("^# --- \\(3\\)", src) - 1
  s0 <- grep("^dec_2024 <- ", src); s1 <- grep("^# --- \\(5\\)", src) - 1
  ids <- ids_of("jobs-unrate-change-by-group")
  w <- long_all[long_all$series_id %in% ids, c("date", "series_id", "value")] |> pivot_wider(names_from = series_id, values_from = value)
  env <- new.env(); env$unrate_across <- as_tibble(w[order(w$date), c("date", ids)])
  eval(parse(text = paste(c(src[h0:h1], src[s0:s1]), collapse = "\n")), envir = env)
  legacy <- env$unrate_change
  mine <- unrate_change_by_group$unrate_change_calc(long_all[long_all$series_id %in% ids, ], as.Date("2024-12-01"))
  j <- inner_join(as.data.frame(legacy)[, c("series_id", "latest_date", "latest", "dec2024", "change_pp")],
                  as.data.frame(mine)[, c("series_id", "latest_date", "latest", "dec2024", "change_pp")], by = "series_id", suffix = c(".l", ".m"))
  expect_equal(nrow(j), 17)
  expect_equal(j$latest_date.l, j$latest_date.m); expect_equal(j$latest.l, j$latest.m)
  expect_equal(j$dec2024.l, j$dec2024.m); expect_equal(j$change_pp.l, j$change_pp.m, tolerance = 1e-12)
  # Identical sort order, compared by series ID (level strings contain an en dash whose byte encoding depends on locale).
  by_level <- \(x) x$series_id[order(as.integer(x$name_reord))]
  expect_identical(by_level(as.data.frame(legacy)), by_level(as.data.frame(mine)))
  expect_identical(sort(levels(legacy$name_reord)) |> length(), length(levels(mine$name_reord)))
})

test_that("by-group: invariants (rates in pp, changes on the 0.1 grid, group sizes, total matches the headline series)", {
  out <- unrate_change_by_group$build_chart(long_all, reg[["jobs-unrate-change-by-group"]], cfg, NULL)
  d <- out$csv
  expect_equal(as.vector(table(d$group)[c("Age", "Education (25+)", "Gender", "Overall", "Race/Ethnicity")]), c(6, 4, 2, 1, 4))
  expect_true(all(abs(d$change_pp * 10 - round(d$change_pp * 10)) < 1e-6, na.rm = TRUE))   # published rates have one decimal
  expect_true(all(d$latest_rate_pct > 0 & d$latest_rate_pct < 50, na.rm = TRUE))
  tot <- long_all[long_all$series_id == "LNS14000000" & !is.na(long_all$value), ]
  expect_equal(d$latest_rate_pct[d$name == "Total"], tot$value[which.max(tot$date)])
  age <- d[d$group == "Age", ]; expect_equal(age$name[order(age$order_top_to_bottom)], c("16-19", "20-24", "25-34", "35-44", "45-54", "55+"))
  expect_equal(out$spec$type, "category_bar")
  expect_false(any(grepl("U\\+|<e2>", jsonlite::toJSON(out$spec, auto_unbox = TRUE))))   # no locale-mangled characters
})

# ---------------------------------------------------------------------------------------------------------
# Cross-cutting: freshness, gaps, independence, determinism, held fragments
# ---------------------------------------------------------------------------------------------------------
test_that("freshness: dropping the newest month makes every G4 chart's inputs stale (cannot be current)", {
  ref <- as.Date("2026-09-01")
  for (id in G4_IDS) {
    ids <- ids_of(id); stale <- long_all[!(long_all$date >= ref), ]
    f <- check_series(stale, ids, ref)
    expect_true(all(ids %in% f$series_id[f$check == "stale" & f$level == "error"]), info = id)
    expect_equal(sum(check_series(long_all, ids, ref, setNames(rep(list(as.Date("2025-10-01")), length(ids)), ids))$level == "error"), 0, info = id)
  }
})

test_that("gaps: the known Oct-2025 CPS gap is allowed, an unexpected CES gap is flagged", {
  ids <- ids_of("jobs-unemployment-duration"); ref <- as.Date("2026-09-01")
  known <- setNames(rep(list(as.Date("2025-10-01")), length(ids)), ids)
  expect_false("calendar_gap" %in% check_series(long_all, ids, ref, known)$check)
  expect_true("calendar_gap" %in% check_series(long_all, ids, ref, NULL)$check)          # without the allowance, Oct 2025 is flagged
  ces <- long_all[long_all$series_id == "CES0500000003", ]; ces <- ces[ces$date != as.Date("2026-02-01"), ]
  expect_true("calendar_gap" %in% check_series(ces, "CES0500000003", ref)$check)
})

test_that("independence: a chart's output does not depend on other charts' series being present", {
  for (id in G4_IDS) {
    ch <- reg[[id]]; ids <- ids_of(id); calc <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations", ch$calc), local = calc)
    only <- calc$build_chart(long_all[long_all$series_id %in% ids, ], ch, cfg, NULL)
    all_ <- calc$build_chart(long_all, ch, cfg, NULL)
    j <- \(x) as.character(jsonlite::toJSON(x$spec, auto_unbox = TRUE, digits = NA))
    expect_identical(j(only), j(all_), info = id)
  }
})

test_that("determinism: building twice from the same run gives identical specs and CSVs", {
  for (id in G4_IDS) {
    ch <- reg[[id]]; calc <- new.env(parent = globalenv()); source(file.path(ROOT, "collections/jobs/R/calculations", ch$calc), local = calc)
    a <- calc$build_chart(long_all, ch, cfg, NULL); b <- calc$build_chart(long_all, ch, cfg, NULL)
    expect_identical(as.character(jsonlite::toJSON(a$spec, auto_unbox = TRUE, digits = NA)), as.character(jsonlite::toJSON(b$spec, auto_unbox = TRUE, digits = NA)), info = id)
    expect_identical(a$csv, b$csv, info = id)
  }
})

test_that("spec data and CSV agree for the line charts (same numbers on the page and in the aggregate file)", {
  o <- unemployment_reasons$build_chart(long_all, reg[["jobs-unemployment-reasons"]], cfg, NULL)
  sp <- vapply(o$spec$data, \(r) if (is.null(r$job_leavers)) NA_real_ else r$job_leavers, numeric(1))
  expect_equal(sp, o$csv$job_leavers_pct, tolerance = 1e-9)
  o <- wage_momentum$build_chart(long_all, reg[["jobs-wage-momentum"]], cfg, NULL)
  sp <- vapply(o$spec$data, \(r) if (is.null(r$one_month)) NA_real_ else r$one_month, numeric(1))
  expect_equal(sp, o$csv$one_month_ann_pct, tolerance = 1e-9)
})

test_that("held fragments: excluded from the pull, carry a reason, and never appear in active charts", {
  held <- c("jobs-cyclical-industries", "jobs-wage-dispersion", "jobs-openings-vs-unemployed")
  for (id in held) { expect_equal(reg[[id]]$status, "held", info = id); expect_gt(nchar(reg[[id]]$hold_reason), 40) }
  act <- active_charts(reg); expect_false(any(held %in% names(act)))
  req <- required_series(act); expect_true(all(unlist(lapply(G4_IDS, ids_of)) %in% names(req)))
  expect_equal(reg[["jobs-openings-vs-unemployed"]]$home_release, "jolts")
  for (id in G4_IDS) expect_true(file.exists(file.path(ROOT, "collections/jobs/R/calculations", reg[[id]]$calc)), info = id)
})

test_that("legacy snapshot files are byte-identical to the recorded hashes", {
  for (ln in readLines(file.path(SNAP, "SHA256SUMS_g4.txt"))) {
    h <- sub(" .*", "", ln); f <- sub("^[^ ]+ +", "", ln)
    expect_equal(sha256_file(file.path(SNAP, f)), h, info = f)
  }
})
