# jobs-wage-momentum. Migrated from legacy 09_unrate_by_type_ahe.R (sha256 1dd85273...) and the helper
# three_six_wages() in scripts/graphic_scripts.R (working copy sha256 f13a2261...).
# NOMINAL average hourly earnings of all employees, total private (CES0500000003, SA). Never a real wage.
# Statements preserved (compounded annualization):
#   1-month = (v / lag(v,1))^12 - 1;  3-month = (v / lag(v,3))^4 - 1;  6-month = (v / lag(v,6))^2 - 1
# Lags are taken on a calendar-complete table, so a missing month yields NA, never a bridged lag.
# DEPARTURE (display/emit only, not the estimand): legacy set a 1-month bar to NA when it equalled the previous
# ROW's 1-month value (a workaround for duplicated rows after pivot_longer) which also hid genuine equal changes
# in consecutive months. The port emits exactly one row per month and never suppresses.

wage_calc <- function(wide, series = "CES0500000003") {
  wide |>
    dplyr::arrange(date) |>
    dplyr::transmute(date, value = .data[[series]]) |>
    dplyr::mutate(
      one_month = (value / dplyr::lag(value, 1))^12 - 1,
      three_month = (value / dplyr::lag(value, 3))^4 - 1,
      six_month = (value / dplyr::lag(value, 6))^2 - 1
    )
}

build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  d <- trim_leading_all_na(wage_calc(to_wide_calendar(long, ids), ids[1]), c("one_month", "three_month", "six_month"))
  last <- max(d$date[!is.na(d$value)]); lr <- d[d$date == last, ]
  min_yr <- as.integer(format(min(d$date), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2025", label = "Since Jan 2025", start = "2025-01-01"),
                                      list(id = "2024", label = "Since Jan 2024", start = chart$params$display_start)),
                                 min_yr, c(2015L, 2000L, 1980L))
  spec <- list(
    schema = 1L, id = chart$id, type = "line",
    title = chart$title_neutral,
    subtitle = "Annualized change in monthly average hourly earnings of all employees, total private, nominal. Bars are the 1-month annualized change.",
    caption = paste0("BLS, CES, seasonally adjusted. Nominal earnings, not adjusted for inflation. Compounded annualized changes; author's calculations. ", cfg$display$byline, "."),
    series = list(
      list(key = "three_month", label = "3-Month Change", color = "#2D779C"),
      list(key = "six_month", label = "6-Month Change", color = "#A4CCCC"),
      list(key = "one_month", label = "1-Month Change (bars)", color = "#595959", mark = "bar")),
    y = list(suffix = "%", decimals = 1, zero = TRUE),
    ref_lines = list(), show_latest = TRUE,
    windows = wins,
    default_window = "2024",
    data = lapply(seq_len(nrow(d)), function(i) {
      row <- list(date = format(d$date[i]))
      for (k in c("three_month", "six_month", "one_month")) { v <- d[[k]][i]; row[[k]] <- if (is.na(v)) NULL else round(v * 100, 4) }
      row })
  )
  list(spec = spec,
       csv = data.frame(date = d$date, level_usd_per_hour = d$value, one_month_ann_pct = round(d$one_month * 100, 4),
                        three_month_ann_pct = round(d$three_month * 100, 4), six_month_ann_pct = round(d$six_month * 100, 4)),
       summary = list(latest_observation = format(last, "%Y-%m"), level_usd = lr$value,
                      one_month_ann_pct = round(lr$one_month * 100, 1), three_month_ann_pct = round(lr$three_month * 100, 1),
                      six_month_ann_pct = round(lr$six_month * 100, 1)))
}
