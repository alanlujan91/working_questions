# jobs-industry-composition and the gender / health-care variants (legacy 04_health_care_gender.R,
# working-tree sha256 23bd6668..., DIRTY in the original repo; see jobs/provenance/g3.md).
# One calculation core, six outputs selected by chart$variant:
#   monthly_composition  -> graphics/04_health_care.png        (health care / blue-collar / all other)
#   monthly_gender       -> graphics/04_gender_bar.png         (men / women)
#   gender_12m, gender_cumulative, health_12m, health_cumulative -> the four two-line share charts
# Pure functions of supplied data. No network, files or globals.
#
# Preserved statements: monthly change = level - lag(level, 1) (row lag on a calendar-complete table);
# blue_collar = goods-producing + utilities + transportation&warehousing, then differenced;
# other_jobs = total nonfarm - health care - blue_collar; men = total nonfarm change - women change.
# Display settings (display_start, trend_start, term_start, liberation_day) are the legacy values.

COMP_LIBERATION_DAY <- as.Date("2025-04-01")
COMP_DISPLAY_START  <- as.Date("2025-01-01")
COMP_TERM_START     <- as.Date("2025-01-01")
COMP_TREND_START    <- as.Date("2023-01-01")   # legacy trend_start for the two-line charts

composition_core <- function(wide) {
  jobs_mix <- wide |>
    dplyr::arrange(date) |>
    dplyr::mutate(
      total_nonfarm = CES0000000001 - dplyr::lag(CES0000000001, 1),
      health_care = CES6562000001 - dplyr::lag(CES6562000001, 1),
      women = CES0000000010 - dplyr::lag(CES0000000010, 1),
      men = total_nonfarm - women,
      blue_collar = CES0600000001 + CES4422000001 + CES4300000001,
      blue_collar = blue_collar - dplyr::lag(blue_collar, 1),
      other_jobs = total_nonfarm - health_care - blue_collar
    )
  nonfarm_levels <- jobs_mix |>
    dplyr::arrange(date) |>
    dplyr::transmute(
      date,
      total_level = CES0000000001,
      women_level = CES0000000010,
      men_level = CES0000000001 - CES0000000010,
      health_level = CES6562000001,
      other_level = CES0000000001 - CES6562000001
    )
  list(jobs_mix = jobs_mix, nonfarm_levels = nonfarm_levels)
}

# Legacy build_share_frames(): 12-month-change and cumulative-since-base frames for one pairing.
composition_share_frames <- function(nonfarm_levels, a_col, a_name, b_col, b_name,
                                     trend_start, share_base_date, share_base) {
  twelve <- nonfarm_levels |>
    dplyr::mutate(
      !!a_name := .data[[a_col]] - dplyr::lag(.data[[a_col]], 12),
      !!b_name := .data[[b_col]] - dplyr::lag(.data[[b_col]], 12)
    ) |>
    dplyr::filter(date >= trend_start, !is.na(.data[[a_name]])) |>
    dplyr::select(date, dplyr::all_of(c(a_name, b_name)))
  cumulative <- nonfarm_levels |>
    dplyr::filter(date >= share_base_date) |>
    dplyr::transmute(
      date,
      !!a_name := .data[[a_col]] - share_base[[a_col]],
      !!b_name := .data[[b_col]] - share_base[[b_col]]
    )
  list(twelve = twelve, cumulative = cumulative)
}

composition_shares <- function(nonfarm_levels, share_base_date) {
  share_base <- nonfarm_levels |> dplyr::filter(date == share_base_date)
  if (nrow(share_base) != 1) stop("No ", format(share_base_date, "%B %Y"), " baseline for the share charts.")
  share_latest <- nonfarm_levels |> dplyr::slice_max(date, n = 1)
  of_change <- function(part) (share_latest[[part]] - share_base[[part]]) / (share_latest$total_level - share_base$total_level)
  of_12m <- function(part) {
    twelve_ago <- nonfarm_levels |> dplyr::filter(date == lubridate::`%m-%`(share_latest$date, months(12)))
    if (nrow(twelve_ago) != 1) return(NA_real_)
    (share_latest[[part]] - twelve_ago[[part]]) / (share_latest$total_level - twelve_ago$total_level)
  }
  list(base = share_base, latest = share_latest, of_change = of_change, of_12m = of_12m)
}

.comp_rows <- function(df, keys) lapply(seq_len(nrow(df)), function(i) {
  r <- list(date = format(df$date[i]))
  for (k in keys) r[[k]] <- if (is.na(df[[k]][i])) NULL else round(df[[k]][i], 4)
  r })

.comp_pct <- function(x) if (is.na(x)) "not available" else scales::percent(x, accuracy = 1)

build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  wide <- to_wide_calendar(long, ids)
  core <- composition_core(wide)
  jm <- core$jobs_mix; nl <- core$nonfarm_levels
  pal <- cfg$display$palette; byline <- cfg$display$byline
  variant <- chart$variant
  term_label <- format(COMP_TERM_START, "%B %Y")
  share_base_date <- lubridate::`%m-%`(COMP_TERM_START, months(1))
  last_date <- max(jm$date[!is.na(jm$total_nonfarm)])
  K <- list(suffix = "k", decimals = 0, tip_decimals = 1)   # labels round half-up (JS); tooltips show one decimal so they never disagree with a label (Mike, 2026-11-05)

  win_stack <- list(list(id = "1y", label = "1 Year", months = 12),
                    list(id = "2025", label = "Since Jan 2025", start = "2025-01-01"),
                    list(id = "2023", label = "Since Jan 2023", start = "2023-01-01"),
                    list(id = "max", label = "Since Jan 2022", start = NULL))

  if (variant %in% c("monthly_composition", "monthly_gender")) {
    # Display history starts 2022-01 (calculation uses data from 2020). Legacy display_start 2025-01 is the default window.
    d <- jm |> dplyr::filter(date >= as.Date("2022-01-01"))
    if (variant == "monthly_composition") {
      keys <- c("health_care", "blue_collar", "other_jobs")
      series <- list(list(key = "health_care", label = "Health care and social assistance", color = "#1B7F5A"),
                     list(key = "blue_collar", label = "Blue-collar industries", color = pal$navy),
                     list(key = "other_jobs", label = "All other jobs", color = "#6A3D9A"))
      title <- chart$title_neutral
      vl <- list(list(date = format(COMP_LIBERATION_DAY), label = "Liberation Day", color = "#B23A48"))
      caption <- paste0("CES, seasonally adjusted. Dotted red line marks Liberation Day (April 2025). Blue-collar: mining, logging, construction, manufacturing, transportation, warehousing, and utilities (definition via Joey Politano). ", byline, ".")
      lv <- d[d$date == last_date, ]
      subtitle <- sprintf("Monthly job gains, total nonfarm, thousands. %s: health care %+.0fk, blue-collar %+.0fk, all other %+.0fk (total %+.0fk).",
                          format(last_date, "%B %Y"), lv$health_care, lv$blue_collar, lv$other_jobs, lv$total_nonfarm)
    } else {
      keys <- c("men", "women")
      series <- list(list(key = "men", label = "Men", color = pal$navy), list(key = "women", label = "Women", color = pal$coral))
      title <- chart$title_neutral
      vl <- list(list(date = format(COMP_TERM_START), label = "Start of term", color = "#B23A48"))
      caption <- paste0("CES, seasonally adjusted. Dotted red line marks the start of the term (January 2025). ", byline, ".")
      lv <- d[d$date == last_date, ]
      subtitle <- sprintf("Monthly job gains, total nonfarm, thousands. %s: men %+.0fk, women %+.0fk (total %+.0fk).",
                          format(last_date, "%B %Y"), lv$men, lv$women, lv$total_nonfarm)
    }
    spec <- list(schema = 1L, id = chart$id, type = "stacked_column", title = title, subtitle = subtitle, caption = caption,
                 series = series, y = c(K, list(signed = TRUE)), vlines = vl, bar_labels = TRUE,
                 windows = win_stack, default_window = "2025", data = .comp_rows(d, keys))
    csv <- d[, c("date", keys)]; names(csv)[-1] <- paste0(keys, "_change_thousands")
    summ <- as.list(setNames(round(unlist(lv[keys]), 1), paste0(keys, "_k")))
    return(list(spec = spec, csv = as.data.frame(csv), summary = c(list(latest_observation = format(last_date, "%Y-%m")), summ)))
  }

  # ---- two-line share charts ----
  sh <- composition_shares(nl, share_base_date)
  is_gender <- grepl("^gender", variant)
  is_12m <- grepl("12m$", variant)
  trend_from <- if (is_12m) min(nl$date) else COMP_TREND_START
  if (is_gender) {
    fr <- composition_share_frames(nl, "men_level", "Men", "women_level", "Women", trend_from, share_base_date, sh$base)
    colors <- c(Men = pal$navy, Women = pal$coral); part <- "women_level"; who <- "Women"
    cap_core <- "CES, seasonally adjusted, total nonfarm employment."
  } else {
    fr <- composition_share_frames(nl, "other_level", "All Other Jobs", "health_level", "Health Care", trend_from, share_base_date, sh$base)
    colors <- c(`All Other Jobs` = pal$navy, `Health Care` = "#1B7F5A"); part <- "health_level"; who <- "Health care and social assistance"
    cap_core <- "CES, seasonally adjusted, total nonfarm employment. Health care and social assistance versus all other jobs."
  }
  s12 <- sh$of_12m(part); sch <- sh$of_change(part)
  d <- if (is_12m) fr$twelve else fr$cumulative
  keys <- setdiff(names(d), "date")
  if (is_12m) d <- trim_leading_all_na(d, keys)
  # Net-change shares can exceed 100% when the other category loses jobs (kept, not capped).
  subtitle <- sprintf("%s: %s of the net change in total nonfarm employment over the 12 months to %s, and %s since %s (baseline month %s). %s thousands of jobs; a share of a net change exceeds 100%% when the other group loses jobs.",
    who, .comp_pct(s12), format(sh$latest$date, "%B %Y"), .comp_pct(sch), term_label, format(share_base_date, "%B %Y"),
    if (is_12m) "Change over the prior 12 months, in" else "Cumulative change since the baseline month, in")
  subset_subtitle <- if (is_12m) {
    "Change over the prior 12 months, thousands of jobs."
  } else {
    sprintf("Cumulative change since %s, thousands of jobs.", format(share_base_date, "%B %Y"))
  }
  wins <- if (is_12m) {
    min_yr <- as.integer(format(min(d$date), "%Y"))
    append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                list(id = "2023", label = "Since Jan 2023", start = format(COMP_TREND_START))),
                           min_yr, c(2015L, 2000L, 1980L))
  } else {
    list(list(id = "1y", label = "1 Year", months = 12), list(id = "all", label = "Since Dec 2024", start = NULL))
  }
  spec <- list(schema = 1L, id = chart$id, type = "line", title = chart$title_neutral, subtitle = subtitle,
               subset_subtitle = subset_subtitle,
               caption = paste0(cap_core, " ", byline, "."),
               series = lapply(keys, \(k) list(key = k, label = k, color = unname(colors[[k]]))),
               y = c(K, list(signed = !is_12m)), show_latest = TRUE,
               windows = wins,
               default_window = if (is_12m) "2023" else "all",
               data = .comp_rows(d, keys))
  # Series keys must be valid JSON-ish names; map "All Other Jobs" -> all_other, "Health Care" -> health_care.
  rename <- c(Men = "men", Women = "women", `All Other Jobs` = "all_other", `Health Care` = "health_care")
  spec$series <- lapply(spec$series, function(s) { s$key <- rename[[s$key]]; s })
  spec$data <- lapply(spec$data, function(r) { names(r) <- vapply(names(r), \(n) if (n == "date") n else rename[[n]], character(1)); r })
  csv <- d; names(csv)[-1] <- paste0(rename[keys], "_thousands")
  list(spec = spec, csv = as.data.frame(csv),
       summary = list(latest_observation = format(sh$latest$date, "%Y-%m"), share_12m = round(s12, 4), share_since_base = round(sch, 4),
                      base_month = format(share_base_date, "%Y-%m")))
}
