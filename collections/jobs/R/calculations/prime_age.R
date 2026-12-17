# jobs-prime-age. Ages 25-54, SA. Series LNS11300060 (LFPR), LNS12300060 (EPOP).
# Calculation migrated from legacy 03_lfp_epop.R (sha256 8b014a21...). Statements preserved:
#   rates = value/100; benchmark = mean over benchmark_year (na.rm); months with no
#   observation kept as NA rows. Display start 2022-01 is a display setting only.
# Pure function of the supplied data: no network, no files, no globals.

PRIME_AGE_BENCHMARK_YEAR <- 2019L
PRIME_AGE_DISPLAY_START  <- as.Date("2022-01-01")

# wide: data.frame(date, LNS11300060, LNS12300060), one row per CALENDAR month.
prime_age_calc <- function(wide, benchmark_year = PRIME_AGE_BENCHMARK_YEAR) {
  prime_age <- wide |>
    dplyr::mutate(lfpr = LNS11300060 / 100, epop = LNS12300060 / 100) |>
    dplyr::arrange(date) |>
    dplyr::select(date, lfpr, epop)
  missing_months <- prime_age |> dplyr::filter(is.na(lfpr) | is.na(epop)) |> dplyr::pull(date)
  benchmarks <- prime_age |>
    dplyr::filter(lubridate::year(date) == benchmark_year) |>
    dplyr::summarize(lfpr = mean(lfpr, na.rm = TRUE), epop = mean(epop, na.rm = TRUE))
  list(data = prime_age, benchmarks = benchmarks, missing_months = missing_months,
       benchmark_year = benchmark_year)
}

# Returns a schema-1 chart spec (values in percent units) plus a short summary.
build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  wide <- to_wide_calendar(long, ids)
  res <- prime_age_calc(wide)
  d <- trim_leading_all_na(res$data, c("lfpr", "epop")); b <- res$benchmarks
  describe <- function(measure, label) {
    s <- d[!is.na(d[[measure]]), c("date", measure)]
    latest <- s[nrow(s), ]; prior <- s[nrow(s) - 1, ]
    chg <- (latest[[measure]] - prior[[measure]]) * 100
    gap <- (latest[[measure]] - b[[measure]]) * 100
    sprintf("%s %.1f%%, %s %.1f pp from %s and %.1f pp %s the %d average.",
            label, latest[[measure]] * 100, if (chg >= 0) "up" else "down", abs(chg),
            format(prior$date, "%B %Y"), abs(gap), if (gap >= 0) "above" else "below", res$benchmark_year)
  }
  latest_date <- max(d$date[!is.na(d$lfpr) & !is.na(d$epop)])
  miss <- internal_missing_months(d, c("lfpr", "epop"))
  min_yr <- as.integer(format(min(d$date[!is.na(d$lfpr) | !is.na(d$epop)]), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2025", label = "Since Jan 2025", start = "2025-01-01"),
                                      list(id = "2023", label = "Since Jan 2023", start = "2023-01-01"),
                                      list(id = "2022", label = "Since Jan 2022", start = "2022-01-01")),
                                 min_yr, c(2015L, 2000L, 1980L))
  caption <- paste0("BLS, CPS, ages 25-54, seasonally adjusted. Dotted lines are each series' ",
    res$benchmark_year, " average.",
    if (length(miss)) paste0(" No observation for ", paste(format(miss, "%B %Y"), collapse = ", "), "."),
    " ", cfg$display$byline, ".")
  pal <- cfg$display$palette
  spec <- list(
    schema = 1L, id = chart$id, type = "line",
    title = chart$title_neutral,
    subtitle = paste(describe("lfpr", "Participation"), describe("epop", "Employment-population")),
    caption = caption,
    series = list(list(key = "lfpr", label = "Labor force participation rate", color = pal$green),
                  list(key = "epop", label = "Employment-population ratio", color = pal$navy)),
    y = list(suffix = "%", decimals = 1),
    ref_lines = list(list(value = round(b$lfpr * 100, 4), label = paste(res$benchmark_year, "avg"), color = pal$green),
                     list(value = round(b$epop * 100, 4), label = paste(res$benchmark_year, "avg"), color = pal$navy)),
    show_latest = TRUE,
    windows = wins,
    default_window = "2022",
    data = lapply(seq_len(nrow(d)), \(i) list(date = format(d$date[i]),
                                              lfpr = if (is.na(d$lfpr[i])) NULL else round(d$lfpr[i] * 100, 4),
                                              epop = if (is.na(d$epop[i])) NULL else round(d$epop[i] * 100, 4)))
  )
  list(spec = spec,
       csv = data.frame(date = d$date, lfpr_pct = d$lfpr * 100, epop_pct = d$epop * 100),
       summary = list(latest_observation = format(latest_date, "%Y-%m"),
                      benchmark_year = res$benchmark_year,
                      lfpr_pct = round(d$lfpr[d$date == latest_date] * 100, 1),
                      epop_pct = round(d$epop[d$date == latest_date] * 100, 1)))
}
