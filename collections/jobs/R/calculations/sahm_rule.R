# jobs-sahm-rule. Unemployment rate = LNS13000000 / LNS11000000 (unrounded levels, SA, thousands).
# Migrated from legacy 02_unrate_jobs.R (sha256 f3bda668...) + make_Sahm() in graphic_scripts.R
# (working-tree copy, sha256 f13a2261..., line 616). Statements preserved:
#   ma3      = 3-month RIGHT-aligned mean of the unemployment rate (fraction)
#   min_ma12 = minimum over the previous 12 months of ma3 (lagged one month, window of 12, right-aligned)
#   diff     = ma3 - min_ma12      (fraction; 0.005 = 0.5 percentage point)
# METHOD (decided by Mike's delegation, 2026-11-05; method_version 2): CALENDAR windows. The 3-month average and
# the prior-12-month low are taken over the true calendar spans and SKIP months with no observation (the missing October
# 2025 household survey), instead of letting one NA blank every window that touches it (legacy, kept below as
# sahm_calc_legacy() for the parity test only). Rules: a 3-month average needs >= 2 observed months of the 3; the
# prior-year low needs >= 10 observed 3-month averages of the 12; no value is reported for a month with no
# observation; nothing is interpolated. For every month whose windows contain no missing month the result is IDENTICAL
# to the legacy calculation (tested). The legacy rolling calculation is NA from 2025-10 through 2026-12.
#
# NOT carried over: make_Sahm()'s sahm_trigger (diff >= 0.5) and gap_to_trigger (0.5 - diff). They
# compare a FRACTION with 0.5, i.e. 50 percentage points, so the trigger can never fire. 02f never
# used them; the plotted reference line (0.005) is correct. A correct trigger would use 0.005.

SAHM_THRESHOLD <- 0.005   # 0.5 percentage point, in fraction units, as in the legacy plotted line

# wide: data.frame(date, LNS13000000, LNS11000000), one row per calendar month.
sahm_calc_legacy <- function(wide) {
  d <- wide |> dplyr::arrange(date) |>
    dplyr::mutate(unrate = LNS13000000 / LNS11000000)
  x <- d$unrate; n <- length(x)
  win_stat <- function(v, width, f) vapply(seq_along(v), function(i)
    if (i < width) NA_real_ else f(v[(i - width + 1):i]), numeric(1))   # NA propagates, as rollapply did
  d$unemp_ma3 <- win_stat(x, 3, mean)
  d$ma3_lag1 <- c(NA_real_, d$unemp_ma3[-n])
  d$min_ma12 <- win_stat(d$ma3_lag1, 12, min)
  d$diff <- d$unemp_ma3 - d$min_ma12
  d[, c("date", "unrate", "unemp_ma3", "min_ma12", "diff")]
}

SAHM_MIN_OBS_MA3   <- 2L    # observed months required in the 3-month window
SAHM_MIN_OBS_MIN12 <- 10L   # observed 3-month averages required in the prior-12-month window

# Calendar-window version (the method used by the chart). wide must have one row per CALENDAR month.
sahm_calc <- function(wide) {
  d <- wide |> dplyr::arrange(date) |> dplyr::mutate(unrate = LNS13000000 / LNS11000000)
  x <- d$unrate; n <- length(x)
  win <- function(v, width, lagged, min_obs, f) vapply(seq_along(v), function(i) {
    hi <- if (lagged) i - 1L else i; lo <- hi - width + 1L
    if (lo < 1L || hi < 1L) return(NA_real_)
    w <- v[lo:hi]; w <- w[!is.na(w)]
    if (length(w) < min_obs) NA_real_ else f(w) }, numeric(1))
  ma3 <- win(x, 3L, FALSE, SAHM_MIN_OBS_MA3, mean)
  ma3[is.na(x)] <- NA_real_                          # no indicator for a month with no observation
  d$unemp_ma3 <- ma3
  d$min_ma12 <- win(ma3, 12L, TRUE, SAHM_MIN_OBS_MIN12, min)
  d$diff <- d$unemp_ma3 - d$min_ma12
  d[, c("date", "unrate", "unemp_ma3", "min_ma12", "diff")]
}

build_chart <- function(long, chart, cfg, run) {
  wide <- to_wide_calendar(long, c("LNS13000000", "LNS11000000"))
  d <- sahm_calc(wide)
  valid <- d[!is.na(d$diff), ]
  latest_input <- max(wide$date[!is.na(wide$LNS13000000) & !is.na(wide$LNS11000000)])
  if (!nrow(valid) || max(valid$date) < latest_input)
    stop(sprintf(paste0("Sahm indicator is NA for the latest month (%s); last computable month is %s. ",
      "Cause: too few observed months in the calendar windows. ",
      "Method decision required before publishing: see jobs/decisions/g2.md."),
      format(latest_input, "%Y-%m"), if (nrow(valid)) format(max(valid$date), "%Y-%m") else "none"))
  d <- d[d$date >= min(valid$date), ]
  latest <- valid[nrow(valid), ]; pal <- cfg$display$palette
  miss <- internal_missing_months(wide[wide$date >= min(valid$date), ], c("LNS13000000", "LNS11000000"))
  min_yr <- as.integer(format(min(valid$date), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2023", label = "Since Jan 2023", start = "2023-01-01")),
                                 min_yr, c(2015L, 2000L, 1980L))
  caption <- paste0("BLS, CPS, seasonally adjusted. Unemployment rate computed from unrounded unemployed and labor force levels.",
    if (length(miss)) paste0(" No observation for ", paste(format(miss, "%B %Y"), collapse = ", "),
      "; averages and prior-year lows use the available months in each calendar window."),
    " ", cfg$display$byline, ".")
  spec <- list(
    schema = 1L, id = chart$id, type = "line",
    title = chart$title_neutral,
    subtitle = "The 3-month average unemployment rate minus its lowest value over the prior 12 months; the rule's recession signal is at 0.5.",
    caption = caption,
    series = list(list(key = "sahm", label = "Sahm rule indicator (pp)", color = pal$navy)),
    y = list(suffix = " pp", decimals = 2),
    ref_lines = list(list(value = SAHM_THRESHOLD * 100, label = "0.5 pp signal", color = pal$coral)),
    show_latest = TRUE,
    windows = wins,
    default_window = "2023",
    data = lapply(seq_len(nrow(d)), function(i) list(date = format(d$date[i]),
      sahm = if (is.na(d$diff[i])) NULL else round(d$diff[i] * 100, 4))))
  list(spec = spec,
       csv = data.frame(date = d$date, unemployment_rate_pct = d$unrate * 100, ma3_pct = d$unemp_ma3 * 100,
                        prior_12m_min_ma3_pct = d$min_ma12 * 100, sahm_pp = d$diff * 100),
       summary = list(latest_observation = format(latest$date, "%Y-%m"), sahm_pp = round(latest$diff * 100, 2),
                      at_or_above_threshold = latest$diff >= SAHM_THRESHOLD))
}
