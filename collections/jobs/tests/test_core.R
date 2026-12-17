# Acceptance tests for the jobs module core. Run: Rscript collections/jobs/tests/run_tests.R
# These test economic correctness and failure handling, not implementation details.

suppressPackageStartupMessages({ library(testthat); library(dplyr); library(tidyr); library(lubridate) })
ROOT <- Sys.getenv("DASH_ROOT", unset = normalizePath(file.path(dirname(sys.frame(1)$ofile %||% "."), "../../..")))
source(file.path(ROOT, "collections/_shared/R/utils.R")); source(file.path(ROOT, "collections/jobs/R/checks.R"))
source(file.path(ROOT, "collections/_shared/R/registry.R")); source(file.path(ROOT, "collections/jobs/R/registry.R")); source(file.path(ROOT, "collections/jobs/R/calculations/prime_age.R"))

# Newest BLS-API run that actually contains the prime-age series. Other charts'"'"' dev runs
# (pulled with --charts) legitimately lack them, so "newest run" is the wrong rule.
latest_run <- function() {
  r <- sort(list.files(file.path(ROOT, "collections/jobs/data/runs"), pattern = "^run-"))
  has <- vapply(r, function(id) { f <- file.path(ROOT, "collections/jobs/data/runs", id, "series_long.csv")
    file.exists(f) && any(grepl("LNS11300060", readLines(f, n = 3, warn = FALSE))) }, logical(1))
  stopifnot(any(has)); r[has][sum(has)] }
load_run_long <- function(id) { d <- read.csv(file.path(ROOT, "collections/jobs/data/runs", id, "series_long.csv"), stringsAsFactors = FALSE)
  d$date <- as.Date(d$date); d$value <- as.numeric(d$value); d }

mk <- function(series, dates, vals, raw = NULL) data.frame(series_id = series, date = as.Date(dates),
  value = vals, value_raw = if (is.null(raw)) ifelse(is.na(vals), "-", as.character(vals)) else raw, stringsAsFactors = FALSE)

# ---- Baseline parity -------------------------------------------------------
test_that("adapted prime-age calculation equals the ORIGINAL statements on identical frozen input", {
  run <- load_run_long(latest_run())
  # Emulate blsR::get_n_series_table(tidy=TRUE): int year, int month, character values
  # (shape confirmed against a live blsR call on 2026-11-05).
  wide_raw <- run |> mutate(year = year(date), month = month(date)) |>
    select(year, month, series_id, value_raw) |> pivot_wider(names_from = series_id, values_from = value_raw)
  frozen_tidy <- wide_raw[order(wide_raw$year, wide_raw$month), ]

  # Pull the ORIGINAL statements verbatim from the preserved snapshot; only the
  # network call is replaced by the frozen table. Nothing else is edited.
  src <- readLines(file.path(ROOT, "collections/jobs/support/legacy_snapshot/03_lfp_epop.R"))
  i_call <- grep("^prime_age <- get_n_series_table\\(", src)
  j_close <- i_call + which(src[(i_call + 1):length(src)] == ") %>%")[1]
  i_end <- grep("^prime_plot_data <-", src) - 1
  header <- src[grepl("^(prime_start|benchmark_year|benchmark_label) <-", src)]
  legacy_code <- c(header, "prime_age <- frozen_tidy %>%", src[(j_close + 1):i_end])
  env <- new.env(); env$frozen_tidy <- frozen_tidy
  eval(parse(text = paste(legacy_code, collapse = "\n")), envir = env)

  mine <- prime_age_calc(to_wide_calendar(run, c("LNS11300060", "LNS12300060")))
  # Original keeps only months present in the API response; mine is calendar-complete.
  # Same universe here (the API returns an Oct-2025 "-" row), so the frames must match exactly.
  expect_equal(nrow(env$prime_age), nrow(mine$data))
  expect_equal(as.data.frame(env$prime_age), as.data.frame(mine$data), tolerance = 1e-12)
  expect_equal(as.data.frame(env$benchmarks), as.data.frame(mine$benchmarks), tolerance = 1e-12)
  expect_equal(env$missing_months, mine$missing_months)
})

test_that("economic invariants: units, benchmark window, population definition", {
  run <- load_run_long(latest_run())
  res <- prime_age_calc(to_wide_calendar(run, c("LNS11300060", "LNS12300060")))
  d <- res$data
  expect_true(all(d$lfpr[!is.na(d$lfpr)] > 0.5 & d$lfpr[!is.na(d$lfpr)] < 0.95))   # fraction, prime-age plausible (1948+ starts ~0.65)
  expect_true(all(d$epop <= d$lfpr, na.rm = TRUE))                                   # employed share cannot exceed participation
  b2019 <- d |> filter(year(date) == 2019)
  expect_equal(res$benchmarks$lfpr, mean(b2019$lfpr), tolerance = 1e-12)
  expect_equal(nrow(b2019), 12)                                                      # full benchmark year present
})

# ---- Freshness rejection ---------------------------------------------------
ref <- as.Date("2026-09-01")
test_that("stale, missing, duplicate, unparseable and gappy inputs cannot be current", {
  ok <- mk("A", seq(as.Date("2026-01-01"), by = "month", length.out = 9), 1:9 + 0.5)
  expect_equal(nrow(check_series(ok, "A", ref)), 0)
  stale <- ok[ok$date < as.Date("2026-09-01"), ]
  expect_true(any(check_series(stale, "A", ref)$check == "stale" & check_series(stale, "A", ref)$level == "error"))
  expect_true(any(check_series(ok, "B", ref)$check == "missing_series"))
  dup <- rbind(ok, ok[9, ]); expect_true("duplicate_periods" %in% check_series(dup, "A", ref)$check)
  bad <- ok; bad$value_raw[3] <- "N/A"; bad$value[3] <- NA
  expect_true("parse_failure" %in% check_series(bad, "A", ref)$check)
  # "-" (API no-data marker) is NOT a parse failure, but an unexpected gap is flagged:
  gap <- ok; gap$value[4] <- NA; gap$value_raw[4] <- "-"
  f <- check_series(gap, "A", ref); expect_false("parse_failure" %in% f$check); expect_true("calendar_gap" %in% f$check)
  # ...and a KNOWN gap is not flagged:
  expect_false("calendar_gap" %in% check_series(gap, "A", ref, list(A = gap$date[4]))$check)
  allna <- ok; allna$value <- NA_real_; allna$value_raw <- "-"
  expect_true("no_numeric_values" %in% check_series(allna, "A", ref)$check)
})

test_that("different series may have different availability: no global latest-date rule", {
  df <- rbind(mk("A", seq(as.Date("2026-01-01"), by = "month", length.out = 9), 1:9 + 0),
              mk("B", seq(as.Date("2026-01-01"), by = "month", length.out = 7), 1:7 + 0))
  expect_equal(nrow(check_series(df, "A", ref)), 0)                      # A is current
  expect_true(any(check_series(df, "B", ref)$check == "stale"))         # B is stale on its own
})

# ---- Historical gap handling ----------------------------------------------
test_that("missing calendar months stay as NA rows; lags never bridge a gap", {
  df <- mk("A", as.Date(c("2025-08-01", "2025-09-01", "2025-11-01", "2025-12-01")), c(1, 2, 4, 5))
  w <- to_wide_calendar(df, "A")
  expect_equal(nrow(w), 5)                                  # Oct 2025 exists as a row
  expect_true(is.na(w$A[w$date == as.Date("2025-10-01")]))
  chg <- w$A - dplyr::lag(w$A, 1)                           # row-lag on the calendar-complete table
  expect_true(is.na(chg[w$date == as.Date("2025-10-01")]))
  expect_true(is.na(chg[w$date == as.Date("2025-11-01")]))  # Nov - NA, NOT Nov - Sep
})

# ---- Immutability and integrity -------------------------------------------
test_that("existing run/build directories cannot be overwritten", {
  d <- file.path(tempdir(), "immut"); create_immutable_dir(d)
  expect_error(create_immutable_dir(d), "Refusing to overwrite")
})

test_that("frozen run files match their recorded hashes and are read-only", {
  rd <- file.path(ROOT, "collections/jobs/data/runs", latest_run())
  for (ln in readLines(file.path(rd, "SHA256SUMS"))) {
    expect_equal(sha256_file(file.path(rd, sub("^[^ ]+ ", "", ln))), sub(" .*", "", ln)) }
  expect_equal(file.access(file.path(rd, "manifest.json"), 2)[[1]], -1)   # not writable
})

test_that("no credentials appear anywhere in a run", {
  key <- Sys.getenv("BLS_KEY"); skip_if(!nzchar(key))
  rd <- file.path(ROOT, "collections/jobs/data/runs", latest_run())
  for (f in list.files(rd, recursive = TRUE, full.names = TRUE))
    expect_false(any(grepl(key, readLines(f, warn = FALSE), fixed = TRUE)), info = f)
})

# ---- Offline determinism ---------------------------------------------------
test_that("building twice from the same run gives identical chart specs", {
  run <- load_run_long(latest_run()); cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  ch <- load_registry(ROOT, "jobs")[["jobs-prime-age"]]
  a <- build_chart(run, ch, cfg, NULL); b <- build_chart(run, ch, cfg, NULL)
  expect_identical(jsonlite::toJSON(a$spec, auto_unbox = TRUE, digits = NA), jsonlite::toJSON(b$spec, auto_unbox = TRUE, digits = NA))
})

test_that("a chart spec carries the exact series values (data.csv agrees with spec.json)", {
  run <- load_run_long(latest_run()); cfg <- yaml::read_yaml(file.path(ROOT, "collections/jobs/config.yml"))
  out <- build_chart(run, load_registry(ROOT, "jobs")[["jobs-prime-age"]], cfg, NULL)
  sp <- vapply(out$spec$data, \(r) if (is.null(r$lfpr)) NA_real_ else r$lfpr, numeric(1))
  expect_equal(sp, out$csv$lfpr_pct, tolerance = 1e-9)
})
