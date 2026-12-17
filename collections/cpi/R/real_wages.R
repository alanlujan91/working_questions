# Offline port of 0_run_analysis.R (since January 2025) and 9_real_wages_yoy.R.
# Inputs come from the CPI run itself: average hourly earnings (CES0500000003 all employees, CES0500000008 production and
# nonsupervisory; SA) pulled through the BLS API on release day, and CPI-U (CUSR0000SA0, SA) from the same run, with October 2025
# interpolated as everywhere else in the collection. No wage file is imported by hand.
real_wage_frame <- function(ctx) {
  w <- ctx$wages
  if (is.null(w) || !nrow(w)) stop("This CPI run has no average hourly earnings (wages.csv); refresh CPI to build the real-wage charts.")
  labels <- c(all = "All Employees", production = "Production and Nonsupervisory Workers")
  if (!setequal(unique(w$series_id), WAGE_SERIES) || anyDuplicated(w[c("series_id", "date")])) stop("Unexpected or duplicate wage series.")
  w <- w[w$date <= ctx$ref, ]                      # earnings can run a month past the CPI month; the charts stop at the CPI month
  for (s in WAGE_SERIES) {
    x <- sort(w$date[w$series_id == s])
    if (max(x) != ctx$ref) stop("Average hourly earnings (", s, ") end ", format(max(x), "%Y-%m"), ", not the CPI month ", format(ctx$ref, "%Y-%m"), ".")
    if (!identical(x, seq(min(x), max(x), by = "month"))) stop("Average hourly earnings (", s, ") have missing calendar months.")
  }
  deflator <- ctx$sa[ctx$sa$series_id == "CUSR0000SA0", c("date", "value")]; names(deflator)[2] <- "cpi"
  w <- w[w$date >= min(deflator$date), ]
  j <- merge(w, deflator, by = "date", all.x = TRUE)
  if (anyNA(j$cpi) || anyNA(j$value) || any(j$value <= 0 | j$cpi <= 0)) stop("Invalid or missing wage or CPI levels.")
  # Both groups use CPI-U, exactly as in the source, including production workers.
  # This differs from the CPI-W convention in BLS's production-worker real earnings release.
  j$real <- j$value / j$cpi
  lagged <- j[c("series_id", "date", "real")]; lagged$date <- seq_months(lagged$date, 12); names(lagged)[3] <- "lag_real"
  j <- dplyr::left_join(j, lagged, by = c("series_id", "date"))
  j$yoy <- j$real / j$lag_real - 1                 # calendar-matched 12-month ratio
  j$key <- names(WAGE_SERIES)[match(j$series_id, WAGE_SERIES)]; j$label <- unname(labels[j$key])
  j[order(j$key, j$date), ]
}

build_real_wages <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg
  j <- real_wage_frame(ctx)
  base <- as.Date(p$base_month %||% "2024-12-01")
  keys <- names(WAGE_SERIES); out <- data.frame(date = sort(unique(j$date)))
  for (k in keys) {
    x <- j[j$key == k, ]
    if (p$mode == "since") {
      b <- x$real[x$date == base]
      if (length(b) != 1 || is.na(b)) stop("Wage baseline month is absent.")
      values <- 100 * (x$real / b - 1)
    } else values <- 100 * x$yoy
    out[[k]] <- values[match(out$date, x$date)]
  }
  disp <- as.Date(p$display_start)
  if (p$mode == "since") {
    out <- out[out$date >= disp, ]
    if (anyNA(out[keys])) stop("Real-wage series has gaps in the displayed window (earnings must start 12 months before it).")
    wins <- std_windows(paste("Since", format(base, "%B %Y")))
    def_win <- "max"
  } else {
    has_any <- apply(!is.na(out[keys]), 1, any)
    if (!any(has_any)) stop("No 12-month real-wage observations available.")
    out <- out[seq(which(has_any)[1], nrow(out)), , drop = FALSE]
    if (min(out$date) > disp || anyNA(out[out$date >= disp, keys]))
      stop("Real-wage series has gaps in the displayed window (earnings must start 12 months before it).")
    for (k in keys) {
      ok <- which(!is.na(out[[k]]))
      if (!length(ok) || anyNA(out[[k]][seq(min(ok), nrow(out))]))
        stop("Real-wage series (", k, ") has internal gaps.")
    }
    min_yr <- as.integer(format(min(out$date), "%Y"))
    wins <- list(list(id = "1y", label = "1 Year", months = 12),
                 list(id = "2y", label = "2 Years", months = 24),
                 list(id = "2024", label = "Since 2024", start = format(disp)))
    if (min_yr <= 2015L) wins <- c(wins, list(list(id = "2015", label = "Since 2015", start = "2015-01-01")))
    if (min_yr <= 2000L) wins <- c(wins, list(list(id = "2000", label = "Since 2000", start = "2000-01-01")))
    wins <- c(wins, list(list(id = "max", label = sprintf("Max (%d)", min_yr), start = NULL)))
    def_win <- "2024"
  }
  labels <- c("All Employees", "Production and Nonsupervisory Workers")
  subtitle <- if (p$mode == "since") "Cumulative percent change in CPI-adjusted average hourly earnings." else "Year-over-year percent change in CPI-adjusted average hourly earnings."
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral, subtitle = subtitle,
    caption = paste0("BLS, seasonally adjusted. October 2025 CPI interpolated. ", cfg$display$byline, "."),
    series = list(list(key = "all", label = labels[1], color = pal(cfg)$navy),
                  list(key = "production", label = labels[2], color = pal(cfg)$coral)),
    y = list(suffix = "%", decimals = 1, signed = TRUE), show_latest = TRUE,
    ref_lines = list(list(value = 0, label = if (p$mode == "since") paste0(format(base, "%B %Y"), " = 0%") else "", color = pal(cfg)$navy)),
    windows = wins, default_window = def_win,
    data = rows_of(out, keys))
  list(spec = spec, csv = out, summary = list(latest_observation = format(ctx$ref, "%Y-%m"),
    all_pct = tail(out$all, 1), production_pct = tail(out$production, 1),
    baseline = if (p$mode == "since") format(base) else NULL,
    deflator = "CUSR0000SA0", earnings_series = unname(WAGE_SERIES)))
}
