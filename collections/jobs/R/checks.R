# Input validation. Pure functions on the normalized long table. Each returns a
# data.frame of findings (level = "error" or "warn"). A chart is CURRENT only if
# none of ITS series have error findings. No global "latest date" rule: series
# legitimately differ in availability.

check_series <- function(df, required, reference_month, allowed_gaps = NULL) {
  # required: character vector of series IDs a chart needs
  # reference_month: Date (first of month) the series must reach, or NULL to skip
  # allowed_gaps: named list series_id -> Dates of known legitimate missing months
  out <- list()
  add <- function(level, series, check, msg) {
    out[[length(out) + 1]] <<- data.frame(level = level, series_id = series, check = check,
                                          message = msg, stringsAsFactors = FALSE)
  }
  for (s in required) {
    d <- df[df$series_id == s, , drop = FALSE]
    if (nrow(d) == 0) { add("error", s, "missing_series", "No observations returned."); next }
    if (anyDuplicated(d$date)) add("error", s, "duplicate_periods",
      paste("Duplicate periods:", paste(format(d$date[duplicated(d$date)]), collapse = ", ")))
    valid <- d[!is.na(d$value), ]
    if (nrow(valid) == 0) { add("error", s, "no_numeric_values", "No parseable numeric values."); next }
    # "-" is how the API marks months without data. Anything else non-numeric is a parse failure.
    bad <- d[is.na(d$value) & !(d$value_raw %in% c("-", "")), ]
    if (nrow(bad)) add("error", s, "parse_failure",
      paste("Non-numeric values:", paste(unique(bad$value_raw), collapse = ", ")))
    latest <- max(valid$date)
    if (!is.null(reference_month) && latest < reference_month) {
      add("error", s, "stale",
          sprintf("Latest numeric observation is %s; reference month is %s.",
                  format(latest, "%Y-%m"), format(reference_month, "%Y-%m")))
    }
    if (!is.null(reference_month) && latest > reference_month) {
      add("warn", s, "ahead_of_reference",
          sprintf("Latest observation %s is after requested reference %s.",
                  format(latest, "%Y-%m"), format(reference_month, "%Y-%m")))
    }
    # Calendar gaps: months absent from the response or present with no value, AFTER the series's first valid observation.
    cal <- seq(min(valid$date), latest, by = "month")
    present <- d$date[!is.na(d$value)]
    gaps <- setdiff(cal, present); gaps <- as.Date(gaps, origin = "1970-01-01")
    known <- if (!is.null(allowed_gaps[[s]])) as.Date(allowed_gaps[[s]]) else as.Date(character())
    unexpected <- setdiff(gaps, known)
    if (length(unexpected)) add("warn", s, "calendar_gap",
      paste("Months with no value:", paste(format(as.Date(unexpected, origin = "1970-01-01"), "%Y-%m"), collapse = ", ")))
  }
  if (length(out)) dplyr::bind_rows(out) else
    data.frame(level = character(), series_id = character(), check = character(), message = character())
}

series_coverage <- function(df) {
  df |>
    dplyr::group_by(series_id) |>
    dplyr::summarise(
      first_obs = if (any(!is.na(value))) format(min(date[!is.na(value)])) else NA_character_,
      last_obs = if (any(!is.na(value))) format(max(date[!is.na(value)])) else NA_character_,
      n_rows = dplyr::n(), n_numeric = sum(!is.na(value)),
      missing_months = if (any(!is.na(value))) {
        paste(format(as.Date(setdiff(seq(min(date[!is.na(value)]), max(date[!is.na(value)]), by = "month"),
                                     date[!is.na(value)]), origin = "1970-01-01"), "%Y-%m"), collapse = ",")
      } else "",
      .groups = "drop")
}

# Wide table with a row for EVERY calendar month in range (NA kept, not dropped),
# so downstream lags never treat two months as one.
to_wide_calendar <- function(df, series) {
  d <- df[df$series_id %in% series, c("series_id", "date", "value")]
  cal <- tibble::tibble(date = seq(min(d$date), max(d$date), by = "month"))
  w <- tidyr::pivot_wider(d, names_from = series_id, values_from = value)
  dplyr::left_join(cal, w, by = "date")
}

# Internal missing dates per column: months where a series is NA strictly between its own first and last valid observations.
internal_missing_months <- function(df, cols) {
  miss <- as.Date(character())
  for (k in cols) {
    ok <- which(!is.na(df[[k]]))
    if (length(ok)) {
      span <- seq(min(ok), max(ok))
      miss <- c(miss, df$date[span[is.na(df[[k]][span])]])
    }
  }
  sort(unique(miss))
}

# Drop only leading rows where EVERY named column is NA (keeps interior gaps and trailing rows intact).
trim_leading_all_na <- function(df, cols) {
  has_any <- apply(!is.na(df[, cols, drop = FALSE]), 1, any)
  if (!any(has_any)) return(df[0, , drop = FALSE])
  df[seq(which(has_any)[1], nrow(df)), , drop = FALSE]
}

# Append standard historical decade presets when the data covers them, followed by Max (<min_yr>).
append_history_windows <- function(wins, min_yr, years = c(2015L, 2000L, 1980L)) {
  have <- vapply(wins, \(w) w$id, character(1))
  for (yr in years) {
    id <- as.character(yr)
    if (min_yr <= yr && !(id %in% have)) {
      wins[[length(wins) + 1]] <- list(id = id, label = sprintf("Since Jan %d", yr), start = sprintf("%d-01-01", yr))
    }
  }
  wins[[length(wins) + 1]] <- list(id = "max", label = sprintf("Max (%d)", min_yr), start = NULL)
  wins
}
