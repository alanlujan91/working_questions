# Headline jobs charts. Two registered charts share this file:
#   jobs-payroll-revisions  (left panel of legacy 01_initial_tweet.R: 1st/2nd/3rd estimates)
#   jobs-unemployment-rate  (right panel: rate from CPS levels, last 24 months)
# Calculations migrated from legacy 01_initial_tweet.R (sha256 f28d06d6...) and
# load_headline_jobs_data() in 00_run_monthly.R (sha256 3be271aa...). Statements preserved; see
# jobs/provenance/g1.md and jobs/decisions/g1.md. Pure functions: no network, no files, no globals.

HL_MIN_MONTHS_SHOWN <- 6                      # legacy min_months_shown
HL_UR_MONTHS_SHOWN  <- 24                     # legacy ur_months_shown
HL_UR_LABEL_START   <- as.Date("2025-11-01")  # legacy ur_label_start; no longer used by the chart (labels are automatic: last 12 months)
HL_REV_TOL          <- 1                      # thousands; rounding tolerance (see sources/ces_revisions.R)

# ---- Legacy loader, preserved statement-for-statement (shared by other ports that need it) ---------
# wide: one row per CALENDAR month with columns date + the six loader series. The legacy loader used
# row-lags on the API table; on a calendar-complete table they are identical unless a month is
# missing (then this version yields NA instead of bridging the gap: see decisions/g1.md D3).
# NOTE the legacy quirk kept as-is: `federal` is a LEVEL when `nonfederal` is derived from it, then is
# overwritten with its CHANGE; `nonfederal` ends as a change.
headline_jobs_calc <- function(wide) {
  wide |>
    dplyr::mutate(
      LNS11000000 = as.numeric(LNS11000000),
      LNS13000000 = as.numeric(LNS13000000),
      unrate = LNS13000000 / LNS11000000,
      diffusion = CES0500000021 / 100,
      ces = CES0000000001 - dplyr::lag(CES0000000001, 1),
      federal = CES9091000001,
      nonfederal = CES0000000001 - federal,
      federal = CES9091000001 - dplyr::lag(CES9091000001, 1),
      nonfederal = nonfederal - dplyr::lag(nonfederal, 1)
    )
}

# ---- Left panel: revisions ---------------------------------------------------------------------------
# rev_df: normalized revisions table (date, sa_1st, ...). ces_level: data.frame(date, CES0000000001).
payroll_panel_calc <- function(rev_df, ces_level) {
  rev_available <- rev_df |>
    dplyr::mutate(date = as.Date(date)) |>
    dplyr::filter(dplyr::if_any(c(sa_1st, sa_2nd, sa_3rd), ~ !is.na(.))) |>
    dplyr::arrange(date)
  focus_year <- lubridate::year(max(rev_available$date))
  months_this_year <- rev_available |> dplyr::filter(lubridate::year(date) == focus_year)
  plot_months <- if (nrow(months_this_year) >= HL_MIN_MONTHS_SHOWN) months_this_year else tail(rev_available, HL_MIN_MONTHS_SHOWN)

  prior_year <- focus_year - 1
  ces_level <- ces_level |> dplyr::filter(!is.na(CES0000000001)) |> dplyr::select(date, CES0000000001)
  ces_at <- function(d) { v <- ces_level$CES0000000001[ces_level$date == as.Date(d)]; if (length(v) == 1) v else NA_real_ }
  prior_dec <- ces_at(paste0(prior_year, "-12-01"))
  prior_prior_dec <- ces_at(paste0(prior_year - 1, "-12-01"))
  latest_ces_date <- max(ces_level$date)
  prior_avg <- (prior_dec - prior_prior_dec) / 12
  ytd_avg <- (ces_at(latest_ces_date) - prior_dec) / lubridate::month(latest_ces_date)
  if (is.na(ytd_avg) || lubridate::year(latest_ces_date) != focus_year) ytd_avg <- NA_real_

  # Revisions booked in THIS release only (3rd-2nd for the month getting its 3rd estimate, else 2nd-1st).
  rev_value <- rev_df |>
    dplyr::mutate(rev_value = dplyr::coalesce(sa_rev_3rd_minus_2nd, sa_rev_2nd_minus_1st)) |>
    dplyr::filter(!is.na(rev_value)) |> dplyr::arrange(date) |> dplyr::slice_tail(n = 2)
  rev_sum <- sum(rev_value$rev_value, na.rm = TRUE)

  latest_jobs <- plot_months |> dplyr::filter(!is.na(sa_1st)) |> dplyr::slice_max(date, n = 1) |> dplyr::pull(sa_1st)
  list(rev_available = rev_available, focus_year = focus_year, plot_months = plot_months, prior_year = prior_year,
       prior_dec = prior_dec, prior_prior_dec = prior_prior_dec, latest_ces_date = latest_ces_date,
       prior_avg = prior_avg, ytd_avg = ytd_avg, rev_value = rev_value, rev_sum = rev_sum, latest_jobs = latest_jobs)
}

# Independent reconciliation of the scraped revisions against the API level series: the latest
# estimates (1st for M, 2nd for M-1, 3rd for M-2) must equal the current-vintage monthly change in
# CES0000000001 within rounding. Passing both sources through one rule is data validation; the
# arithmetic identity inside the revisions table alone is not.
reconcile_revisions_to_levels <- function(rev_df, ces_level, n_months = 3) {
  ces <- ces_level |> dplyr::arrange(date) |> dplyr::mutate(api_change = CES0000000001 - dplyr::lag(CES0000000001, 1))
  M <- max(ces$date[!is.na(ces$CES0000000001)])
  chk <- lapply(0:(n_months - 1), function(k) {
    d <- seq(M, by = paste0("-", k, " month"), length.out = 2)[2]; if (k == 0) d <- M
    col <- c("sa_1st", "sa_2nd", "sa_3rd")[k + 1]
    data.frame(month = format(d, "%Y-%m"), estimate = col, published = rev_df[[col]][as.Date(rev_df$date) == d],
               api_change = ces$api_change[ces$date == d])
  })
  out <- do.call(rbind, chk); out$diff <- out$api_change - out$published; out
}

# Verdict on the reconciliation. Decision (Mike, 2026-11-05): in a BENCHMARK release (data month = January, published in
# February) the scraped 1st/2nd/3rd estimates are on the pre-benchmark basis while the API levels are already re-benchmarked,
# so a mismatch there is expected and is downgraded to a warning. Missing values, and any mismatch in any other month,
# still fail: the chart is then PENDING, never current.
reconciliation_verdict <- function(rec, latest_month, tol = HL_REV_TOL) {
  if (any(is.na(rec$diff))) return("fail")
  if (all(abs(rec$diff) <= tol)) return("ok")
  if (lubridate::month(latest_month) == 1L) "benchmark_warn" else "fail"
}

# ---- Right panel: unemployment rate -----------------------------------------------------------------
unrate_panel_calc <- function(unrate) {
  unrate_plot <- unrate |>
    dplyr::filter(!is.na(unrate)) |>
    dplyr::arrange(date) |>
    dplyr::filter(date > max(date) %m-% months(HL_UR_MONTHS_SHOWN)) |>
    dplyr::mutate(
      prev_u = dplyr::lag(unrate), next_u = dplyr::lead(unrate),
      local_mid = dplyr::case_when(!is.na(prev_u) & !is.na(next_u) ~ (prev_u + next_u) / 2,
                                   !is.na(prev_u) ~ prev_u, TRUE ~ next_u),
      nudge_dir = dplyr::if_else(unrate >= local_mid, 1, -1))
  unrate_plot
}

`%m-%` <- lubridate::`%m-%`

fmt_k <- function(x) format(round(x), big.mark = ",", trim = TRUE)

build_chart <- function(long, chart, cfg, run, aux = NULL) {
  pal <- cfg$display$palette
  ids <- vapply(chart$series, \(s) s$id, character(1))
  wide <- to_wide_calendar(long, ids)

  if (identical(chart$id, "jobs-unemployment-rate")) {
    u <- wide |> dplyr::mutate(LNS11000000 = as.numeric(LNS11000000), LNS13000000 = as.numeric(LNS13000000),
                               unrate = LNS13000000 / LNS11000000)   # same statements as the legacy loader
    u <- trim_leading_all_na(u, "unrate")
    win <- unrate_panel_calc(u)
    latest <- win[nrow(win), ]
    focus_year <- lubridate::year(max(win$date))
    min_yr <- as.integer(format(min(u$date[!is.na(u$unrate)]), "%Y"))
    wins <- append_history_windows(list(list(id = "24m", label = "24 months", months = HL_UR_MONTHS_SHOWN),
                                        list(id = "12m", label = "12 months", months = 12)),
                                   min_yr, c(2015L, 2000L, 1980L))
    spec <- list(
      schema = 1L, id = chart$id, type = "line", title = chart$title_neutral,
      subtitle = "Calculated from seasonally adjusted CPS levels for extra digits.",   # window-independent: the displayed span is user-selectable
      caption = paste0("BLS, Current Population Survey, seasonally adjusted; unemployed divided by civilian labor force. ",
        "No observation for October 2025 (no household survey). ", cfg$display$byline, "."),
      series = list(list(key = "unrate", label = "Unemployment rate", color = pal$navy)),
      y = list(suffix = "%", decimals = 2, tick_decimals = 1, ticks = 6),
      bands = list(list(start = paste0(focus_year, "-01-01"), label = as.character(focus_year))),
      point_labels = list(from = format(max(win$date) %m-% months(11)), series = "unrate", decimals = 2),   # automatic: label the last 12 months (was hard-coded 2025-11-01; Mike, 2026-11-05)
      windows = wins,
      default_window = "24m",
      data = lapply(seq_len(nrow(u)), \(i) list(date = format(u$date[i]),
        unrate = if (is.na(u$unrate[i])) NULL else round(u$unrate[i] * 100, 6))))
    return(list(spec = spec,
      csv = data.frame(date = u$date, unrate_pct = u$unrate * 100, unemployed_thousands = u$LNS13000000, labor_force_thousands = u$LNS11000000),
      summary = list(latest_observation = format(latest$date, "%Y-%m"), unrate_pct = round(latest$unrate * 100, 2),
                     months_in_default_window = HL_UR_MONTHS_SHOWN)))
  }

  # ---- jobs-payroll-revisions ----
  if (is.null(aux) || is.null(aux$revisions)) stop("PENDING: no validated ces_revisions run supplied (--aux-run).")
  rev_df <- aux$revisions
  rev_df$date <- as.Date(rev_df$date)
  ces_level <- wide[, c("date", "CES0000000001")]
  rec <- reconcile_revisions_to_levels(rev_df, ces_level)
  latest_month_rec <- max(ces_level$date[!is.na(ces_level$CES0000000001)])
  rec_verdict <- reconciliation_verdict(rec, latest_month_rec)
  if (identical(rec_verdict, "benchmark_warn"))
    message("WARNING (benchmark month): scraped revisions differ from API levels (expected after the annual benchmark); not treated as an error.")
  if (identical(rec_verdict, "fail"))
    stop("PENDING: scraped revisions disagree with the API level series: ",
         paste(sprintf("%s %s published=%s api=%s", rec$month, rec$estimate, rec$published, rec$api_change), collapse = "; "))
  pc <- payroll_panel_calc(rev_df, ces_level)
  pm <- pc$plot_months
  default_start <- min(pm$date)
  pace <- if (!is.na(pc$ytd_avg) && !is.na(pc$prior_avg))
    paste0(pc$focus_year, " has averaged ", fmt_k(pc$ytd_avg), "k jobs a month, against ", fmt_k(pc$prior_avg), "k a month in ", pc$prior_year, ".") else NULL
  hist_rows <- pc$rev_available |> dplyr::filter(date >= as.Date("2011-01-01"))
  latest_month <- max(ces_level$date[!is.na(ces_level$CES0000000001)])
  # These are cumulative changes in current-vintage levels, distinct from
  # the three successive estimates of a single month's change in the bars.
  dates <- seq(latest_month, by = "-1 month", length.out = 4)
  levels <- ces_level$CES0000000001[match(dates, ces_level$date)]
  spans <- if (all(is.finite(levels))) sprintf(
    "Net change through %s: %s over one month, %s over two months and %s over three months.",
    format(latest_month, "%B %Y"), fmt_k(1000 * (levels[1] - levels[2])),
    fmt_k(1000 * (levels[1] - levels[3])), fmt_k(1000 * (levels[1] - levels[4])))
  rev_dir <- if (pc$rev_sum < 0) "revised down" else "revised up"
  spec <- list(
    schema = 1L, id = chart$id, type = "grouped_column", title = chart$title_neutral,
    subtitle = "Total nonfarm payrolls, change in thousands, seasonally adjusted.",
    caption = paste0("BLS, Current Employment Statistics, seasonally adjusted. First, second and third estimates are as published in successive ",
      "releases, so they differ from today's revised monthly change. The pace comparison uses current published levels, not first estimates. ",
      cfg$display$byline, "."),
    series = list(list(key = "sa_1st", label = "1st estimate", color = pal$navy),
                  list(key = "sa_2nd", label = "2nd estimate", color = pal$green),
                  list(key = "sa_3rd", label = "3rd estimate", color = pal$coral)),
    y = list(suffix = "k", decimals = 0, signed = TRUE),
    windows = list(list(id = "default", label = if (nrow(pc$rev_available |> dplyr::filter(lubridate::year(date) == pc$focus_year)) >= HL_MIN_MONTHS_SHOWN)
                          paste("Since Jan", pc$focus_year) else paste("Last", HL_MIN_MONTHS_SHOWN, "months"), start = format(default_start)),
                   list(id = "12m", label = "12 months", months = 12),
                   list(id = "24m", label = "24 months", months = 24)),
    default_window = "default",
    data = lapply(seq_len(nrow(hist_rows)), \(i) list(date = format(hist_rows$date[i]),
      sa_1st = if (is.na(hist_rows$sa_1st[i])) NULL else hist_rows$sa_1st[i],
      sa_2nd = if (is.na(hist_rows$sa_2nd[i])) NULL else hist_rows$sa_2nd[i],
      sa_3rd = if (is.na(hist_rows$sa_3rd[i])) NULL else hist_rows$sa_3rd[i])))
  list(spec = spec,
       csv = hist_rows[, c("date", "sa_1st", "sa_2nd", "sa_3rd", "sa_rev_2nd_minus_1st", "sa_rev_3rd_minus_2nd", "sa_rev_3rd_minus_1st")],
       summary = list(latest_observation = format(latest_month, "%Y-%m"), latest_first_estimate_k = pc$latest_jobs,
                      prior_two_months_revision_k = pc$rev_sum, prior_two_months_direction = rev_dir,
                      ytd_avg_k = round(pc$ytd_avg), prior_year_avg_k = round(pc$prior_avg),
                      revisions_run = aux$manifest$run_id, reconciliation_max_abs_diff = max(abs(rec$diff)), reconciliation_verdict = rec_verdict))
}
