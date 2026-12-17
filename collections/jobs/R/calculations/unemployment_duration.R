# jobs-unemployment-duration. Migrated from legacy 11_unemployment_durations.R (sha256 5be95d98...).
# LNS13008276 = median weeks unemployed, LNS13008275 = average weeks unemployed (SA; verified against the BLS
# catalog 2026-11-05). Dashed line = mean of the 2024 values per series; display starts 2022-01.
# Matches script 11, NOT draw_u_duration() in graphic_scripts.R (2019 average, display from 2017).

duration_calc <- function(wide, benchmark_year = 2024L) {
  d <- tibble::tibble(date = wide$date, median_weeks = wide$LNS13008276, average_weeks = wide$LNS13008275)
  # Legacy: mean(value[year(date) == 2024]) with no na.rm. A missing 2024 month would make the average NA, loudly.
  bench <- c(median_weeks = mean(d$median_weeks[lubridate::year(d$date) == benchmark_year]),
             average_weeks = mean(d$average_weeks[lubridate::year(d$date) == benchmark_year]))
  list(data = d, benchmarks = bench, benchmark_year = benchmark_year)
}

build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  res <- duration_calc(to_wide_calendar(long, ids), chart$params$benchmark_year)
  d <- trim_leading_all_na(res$data, c("average_weeks", "median_weeks")); b <- res$benchmarks
  miss <- internal_missing_months(d, c("average_weeks", "median_weeks"))
  last <- max(d$date[stats::complete.cases(d)]); lr <- d[d$date == last, ]
  min_yr <- as.integer(format(min(d$date[!is.na(d$average_weeks) | !is.na(d$median_weeks)]), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2025", label = "Since Jan 2025", start = "2025-01-01"),
                                      list(id = "2022", label = "Since Jan 2022", start = "2022-01-01")),
                                 min_yr, c(2015L, 2000L, 1980L))
  # Preserve exact start date from chart$params$display_start on the 1980 button if present
  for (i in seq_along(wins)) if (identical(wins[[i]]$id, "1980")) wins[[i]]$start <- chart$params$display_start
  spec <- list(
    schema = 1L, id = chart$id, type = "line",
    title = chart$title_neutral,
    subtitle = sprintf("Weeks of unemployment duration; %d average dashed.", res$benchmark_year),
    caption = paste0("BLS, CPS, seasonally adjusted.", if (length(miss)) paste0(" No observation for ", paste(format(miss, "%B %Y"), collapse = ", "), "."), " ", cfg$display$byline, "."),
    series = list(list(key = "average_weeks", label = "Average Weeks Unemployed", color = "#2D779C"),
                  list(key = "median_weeks", label = "Median Weeks Unemployed", color = "#97BC56")),
    y = list(suffix = "", decimals = 1),
    # series: each dashed average belongs to its line, so hiding a line in the legend hides its average too.
    ref_lines = list(list(value = round(unname(b["average_weeks"]), 4), color = "#2D779C", series = "average_weeks"),
                     list(value = round(unname(b["median_weeks"]), 4), color = "#97BC56", series = "median_weeks")),
    show_latest = TRUE,
    windows = wins,
    default_window = "1980",
    data = lapply(seq_len(nrow(d)), function(i) {
      row <- list(date = format(d$date[i]))
      for (k in c("average_weeks", "median_weeks")) { v <- d[[k]][i]; row[[k]] <- if (is.na(v)) NULL else v }
      row })
  )
  list(spec = spec, csv = data.frame(date = d$date, average_weeks = d$average_weeks, median_weeks = d$median_weeks),
       summary = list(latest_observation = format(last, "%Y-%m"), average_weeks = lr$average_weeks, median_weeks = lr$median_weeks,
                      average_2024_mean = round(unname(b["average_weeks"]), 2), median_2024_mean = round(unname(b["median_weeks"]), 2)))
}
