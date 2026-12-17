# jobs-unemployment-reasons. Migrated from legacy 09_unrate_by_type_ahe.R (sha256 1dd85273...) and the
# helper unemployment_rate_by_type() in scripts/graphic_scripts.R (working copy sha256 f13a2261...).
# Contribution of each category of unemployment to the unemployment rate:
#   category level (SA, thousands) / civilian labor force level (SA, thousands).
# Statements preserved: leavers = LNS13023705/LF; entrants = (LNS13023557 + LNS13023569)/LF;
#   temp layoff = LNS13023653/LF; not temp = LNS13025699/LF; dashed line = mean of the 2024 values.
# The helper's 2024 average (benchmark_year) and the caller's display start (2023-01-01) are SEPARATE settings.
# Pure function: no network, no files, no globals.

REASONS_BENCHMARK_YEAR <- 2024L

reasons_calc <- function(wide, benchmark_year = REASONS_BENCHMARK_YEAR) {
  lf <- wide$LNS11000000
  d <- tibble::tibble(
    date = wide$date,
    job_leavers = wide$LNS13023705 / lf,
    entrants = (wide$LNS13023557 + wide$LNS13023569) / lf,
    on_temporary_layoff = wide$LNS13023653 / lf,
    not_on_temporary_layoff = wide$LNS13025699 / lf
  )
  keys <- setdiff(names(d), "date")
  # Legacy dropped NA months before averaging, so the 2024 mean is over non-NA 2024 months.
  bench <- vapply(keys, function(k) mean(d[[k]][lubridate::year(d$date) == benchmark_year], na.rm = TRUE), numeric(1))
  list(data = d, benchmarks = bench, benchmark_year = benchmark_year)
}

# Diagnostic only (not plotted): seasonally adjusted components are adjusted individually, so they need not
# sum exactly to the SA total. Returns the gap in percentage points of the unemployment rate.
reasons_component_gap_pp <- function(wide) {
  lf <- wide$LNS11000000
  comp <- (wide$LNS13023705 + wide$LNS13023557 + wide$LNS13023569 + wide$LNS13023653 + wide$LNS13025699) / lf
  (comp - wide$LNS13000000 / lf) * 100
}

build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  wide <- to_wide_calendar(long, ids)
  res <- reasons_calc(wide, chart$params$benchmark_year)
  d <- res$data; pal <- cfg$display$palette
  gap <- reasons_component_gap_pp(wide)
  # Legacy facet order is alphabetical by title; colours follow that order (c("#2c3254","#2D779C","#ff8361","#70ad8f")).
  defs <- list(
    list(key = "job_leavers", label = "Job Leavers Unemployment Rate", color = "#2c3254"),
    list(key = "not_on_temporary_layoff", label = "Job Losers Not on Temporary Layoff", color = "#2D779C"),
    list(key = "on_temporary_layoff", label = "Job Losers on Temporary Layoff", color = "#ff8361"),
    list(key = "entrants", label = "New Entrants and Reentrants", color = "#70ad8f"))
  # Only months inside this chart's own span: a shared full-history pull gives other series data back to 1990, which must not be
  # reported as "missing" here (the four category series start in 2019).
  first_ok <- min(d$date[stats::complete.cases(d[, c("job_leavers", "entrants", "on_temporary_layoff", "not_on_temporary_layoff")])])
  d <- d[d$date >= first_ok, ]
  miss <- internal_missing_months(d, c("job_leavers", "entrants", "on_temporary_layoff", "not_on_temporary_layoff"))
  min_yr <- as.integer(format(min(d$date), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2025", label = "Since Jan 2025", start = "2025-01-01"),
                                      list(id = "2023", label = "Since Jan 2023", start = chart$params$display_start)),
                                 min_yr, c(2015L, 2000L, 1980L))
  caption <- paste0("BLS, CPS, seasonally adjusted. Each category is its SA unemployment level divided by the SA civilian labor force level. ",
    "Dashed lines are each category's ", res$benchmark_year, " average.",
    if (length(miss)) paste0(" No observation for ", paste(format(miss, "%B %Y"), collapse = ", "), "."),
    " ", cfg$display$byline, ".")
  last <- max(d$date[stats::complete.cases(d)])
  spec <- list(
    schema = 1L, id = chart$id, type = "line",
    title = chart$title_neutral,
    subtitle = paste0("Unemployed persons in each category as a share of the civilian labor force, in percentage points of the unemployment rate. Latest: ",
                      format(last, "%B %Y"), "."),
    caption = caption,
    series = lapply(defs, \(s) list(key = s$key, label = s$label, color = s$color)),
    y = list(suffix = "%", decimals = 2),
    ref_lines = lapply(defs, \(s) list(value = round(unname(res$benchmarks[s$key]) * 100, 4), label = NULL, color = s$color)),
    show_latest = TRUE,
    windows = wins,
    default_window = "2023",
    data = lapply(seq_len(nrow(d)), function(i) {
      row <- list(date = format(d$date[i]))
      for (s in defs) { v <- d[[s$key]][i]; row[[s$key]] <- if (is.na(v)) NULL else round(v * 100, 4) }
      row })
  )
  csv <- data.frame(date = d$date)
  for (s in defs) csv[[paste0(s$key, "_pct")]] <- round(d[[s$key]] * 100, 4)   # same rounding as the page data
  list(spec = spec, csv = csv,
       summary = list(latest_observation = format(last, "%Y-%m"),
                      job_leavers_pct = round(d$job_leavers[d$date == last] * 100, 2),
                      entrants_pct = round(d$entrants[d$date == last] * 100, 2),
                      temp_layoff_pct = round(d$on_temporary_layoff[d$date == last] * 100, 2),
                      not_temp_layoff_pct = round(d$not_on_temporary_layoff[d$date == last] * 100, 2),
                      max_abs_component_sum_gap_pp = round(max(abs(gap), na.rm = TRUE), 3)))
}
