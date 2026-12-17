# jobs-youth-unemployment. Legacy 07_young_unrate.R (sha256 2d12a017...). CPS, SA, ages 20-24, by sex.
# Preserved: rate = BLS percent / 100; 2020-2021 set to missing for DISPLAY ("removed for visibility",
# a pandemic display exclusion; raw values are kept in data.csv); labelled points at the latest month
# and December 2019. Calendar-complete rows: months without a value (Oct 2025) stay as gaps.

YOUTH_MASK_YEARS <- 2020:2021
YOUTH_MARK_DATE  <- as.Date("2019-12-01")

youth_calc <- function(wide, hide_years = YOUTH_MASK_YEARS) {   # default keeps the legacy mask for parity tests
  y <- wide |>
    dplyr::transmute(date, men = as.numeric(LNS14000037) / 100, women = as.numeric(LNS14000038) / 100)
  y$men_shown <- ifelse(lubridate::year(y$date) %in% hide_years, NA_real_, y$men)
  y$women_shown <- ifelse(lubridate::year(y$date) %in% hide_years, NA_real_, y$women)
  y
}

build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  # Mike (2026-11-05): plot the full 2020-21 series. The legacy display exclusion is a switch: set hide_years: [2020, 2021] in the
  # registry fragment to bring it back. The raw values are never altered either way.
  hide <- as.integer(unlist(chart$hide_years))
  y <- trim_leading_all_na(youth_calc(to_wide_calendar(long, ids), hide), c("men", "women"))
  pal <- cfg$display$palette
  latest <- max(y$date[!is.na(y$men) & !is.na(y$women)])
  at <- function(d) y[y$date == d, ]
  l <- at(latest)
  min_yr <- as.integer(format(min(y$date[!is.na(y$men) | !is.na(y$women)]), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2022", label = "Since Jan 2022", start = "2022-01-01"),
                                      list(id = "2017", label = "Since Jan 2017", start = "2017-01-01")),
                                 min_yr, c(2015L, 2000L, 1980L))
  # The end labels and the mark_dates dots already show both months' values; the subtitle only says what the dots are.
  sub <- trimws(sprintf("Seasonally adjusted. Dots mark %s. %s", format(YOUTH_MARK_DATE, "%B %Y"),
                        if (length(hide)) paste0(paste(range(hide), collapse = "-"), " omitted for visibility (pandemic months).") else ""))
  rd <- function(x) if (is.na(x)) NULL else round(x * 100, 4)
  spec <- list(schema = 1L, id = chart$id, type = "line", title = chart$title_neutral, subtitle = sub,
    caption = paste0("BLS, CPS, ages 20-24, seasonally adjusted. ", if (length(hide)) paste0(paste(range(hide), collapse = "-"), " omitted for visibility. ") else "", cfg$display$byline, "."),
    series = list(list(key = "men", label = "Men, ages 20-24", color = pal$navy, tip_key = "men_raw"),
                  list(key = "women", label = "Women, ages 20-24", color = pal$coral, tip_key = "women_raw")),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE, mark_dates = list(format(YOUTH_MARK_DATE)),
    windows = wins,
    default_window = "2017",
    # men/women = plotted values (2020-2021 blank); *_raw = unmasked, used ONLY for tooltips (series tip_key).
    data = lapply(seq_len(nrow(y)), \(i) list(date = format(y$date[i]), men = rd(y$men_shown[i]), women = rd(y$women_shown[i]),
                                              men_raw = rd(y$men[i]), women_raw = rd(y$women[i]))))
  list(spec = spec,
       csv = data.frame(date = y$date, men_pct = y$men_shown * 100, women_pct = y$women_shown * 100,
                        men_pct_unmasked = y$men * 100, women_pct_unmasked = y$women * 100),
       summary = list(latest_observation = format(latest, "%Y-%m"), men_pct = round(l$men * 100, 1), women_pct = round(l$women * 100, 1)))
}
