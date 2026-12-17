# jobs-diffusion-index. CES0500000021: diffusion index, 1-month span, total private, SA.
# Migrated from legacy 02_unrate_jobs.R (sha256 f3bda668...), section "Diffusion index".
# Statements preserved: diffusion = value/100; 3-month RIGHT-aligned mean computed before the
# display filter so Jan 2018 already has a full window; display start 2018-01-01.
# One intended difference (documented in jobs/decisions/g2.md): the legacy mean was ROW-based
# (rollmean over rows after dropping NA), which would silently average across a missing month.
# Here it is CALENDAR-based: a window with any missing month is NA. Identical on gap-free data.
#
# Interpretation: the index counts industries with no change as half. 50 means as many
# industries added as cut jobs. It does NOT mean a majority added jobs. Titles must not say so.

DIFFUSION_DISPLAY_START <- as.Date("2018-01-01")

# wide: data.frame(date, CES0500000021) with one row per calendar month.
diffusion_calc <- function(wide, display_start = DIFFUSION_DISPLAY_START) {
  d <- wide |> dplyr::arrange(date) |>
    dplyr::mutate(diffusion = CES0500000021 / 100)
  x <- d$diffusion; n <- length(x)
  d$diffusion_3m <- vapply(seq_len(n), function(i)
    if (i < 3 || anyNA(x[(i - 2):i])) NA_real_ else mean(x[(i - 2):i]), numeric(1))
  d <- d |> dplyr::filter(date >= display_start) |> dplyr::select(date, diffusion, diffusion_3m)
  d
}

build_chart <- function(long, chart, cfg, run) {
  wide <- to_wide_calendar(long, "CES0500000021")
  d <- trim_leading_all_na(diffusion_calc(wide, display_start = min(wide$date)), c("diffusion", "diffusion_3m"))
  ok <- d[!is.na(d$diffusion), ]
  if (!nrow(ok)) stop("No diffusion observations available.")
  latest <- ok[nrow(ok), ]
  ok3 <- d[!is.na(d$diffusion_3m), ]; latest3 <- ok3[nrow(ok3), ]
  pal <- cfg$display$palette
  miss <- internal_missing_months(d, "diffusion")
  min_yr <- as.integer(format(min(ok$date), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2025", label = "Since Jan 2025", start = "2025-01-01"),
                                      list(id = "2024", label = "Since Jan 2024", start = "2024-01-01"),
                                      list(id = "2018", label = "Since Jan 2018", start = "2018-01-01")),
                                 min_yr, c(2015L, 2000L, 1980L))
  caption <- paste0("BLS, CES, 1-month diffusion index, total private, seasonally adjusted. ",
    "The 3-month average is the mean of the latest three months.",
    if (length(miss)) paste0(" No observation for ", paste(format(miss, "%B %Y"), collapse = ", "), "."),
    " ", cfg$display$byline, ".")
  subtitle <- paste0("The index counts industries with no change as half, ",
                     "so 50 means as many industries added jobs as cut them. A reading above 50 does not mean a majority added jobs.")
  spec <- list(
    schema = 1L, id = chart$id, type = "line",
    title = chart$title_neutral, subtitle = subtitle, caption = caption,
    series = list(list(key = "diffusion", label = "Monthly index", color = "rgba(44,50,84,0.45)"),
                  list(key = "diffusion_3m", label = "3-month average", color = pal$navy)),
    y = list(suffix = "%", decimals = 1),
    # 50 line is unlabeled, as in the legacy chart; the subtitle explains it.
    ref_lines = list(list(value = 50, color = pal$coral)),
    show_latest = TRUE,
    windows = wins,
    default_window = "2018",
    data = lapply(seq_len(nrow(d)), function(i) list(date = format(d$date[i]),
      diffusion = if (is.na(d$diffusion[i])) NULL else round(d$diffusion[i] * 100, 4),
      diffusion_3m = if (is.na(d$diffusion_3m[i])) NULL else round(d$diffusion_3m[i] * 100, 4))))
  list(spec = spec,
       csv = data.frame(date = d$date, diffusion_index = d$diffusion * 100, diffusion_3m_avg = d$diffusion_3m * 100),
       summary = list(latest_observation = format(latest$date, "%Y-%m"),
                      diffusion_index = round(latest$diffusion * 100, 1),
                      diffusion_3m_avg = round(latest3$diffusion_3m * 100, 1)))
}
