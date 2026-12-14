# Input validation (adapted from collections/eci/R/checks.R). Pure functions on the normalized long table. Returns a data.frame of findings
# (level = "error" or "warn"). A run is complete only if no pinned series has an error.

seq_months <- function(d, k) { lt <- as.POSIXlt(d); lt$mon <- lt$mon + k; as.Date(lt) }
is_quarter_end <- function(d) format(d, "%m") %in% c("03", "06", "09", "12")
quarter_label <- function(d) sprintf("%s Q%d", format(d, "%Y"), (as.integer(format(d, "%m")) - 1L) %/% 3L + 1L)        # 2026-09-01 -> "2026 Q3"
quarter_end_of <- function(d) seq_months(as.Date(format(d, "%Y-%m-01")), (3L - as.integer(format(d, "%m")) %% 3L) %% 3L)
# BLS omits the current quarter's nonfinancial corporate data in preliminary releases (all quarters) and in Q4 revised
# because BEA does not publish corporate profits in Advance GDP (or Q4 Second GDP).
nfc_lag_allowed <- function(reference_month, estimate) identical(estimate, "preliminary") || format(reference_month, "%m") == "12"

# One series. `gaps` = Dates of periods with legitimately no value (known_gaps for the family).
# Rules: the series exists; one row per period; values are numeric ("-" only in a known gap); a quarterly series has a value in EVERY quarter from
# its first to its latest (growth over k quarters is positional), a monthly series in every month; the latest value reaches the reference.
# A monthly series reaches the reference when it has the quarter's last month.
check_one_series <- function(df, id, family, reference_month, gaps = as.Date(character()), structure_only = FALSE, estimate = NA_character_) {
  out <- list(); add <- function(level, check, msg) out[[length(out) + 1]] <<- data.frame(level = level, series_id = id, check = check, message = msg, stringsAsFactors = FALSE)
  quarterly <- family %in% QUARTERLY_FAMILIES
  d <- df[df$series_id == id, , drop = FALSE]
  if (!nrow(d)) { add("error", "missing_series", "No observations returned."); return(out[[1]]) }
  if (anyDuplicated(d$date)) add("error", "duplicate_periods", paste("Duplicate periods:", paste(format(unique(d$date[duplicated(d$date)]), "%Y-%m"), collapse = ", ")))
  bad <- d[is.na(d$value) & !(d$value_raw %in% c("-", "")), ]
  if (nrow(bad)) add("error", "parse_failure", paste("Non-numeric values:", paste(unique(bad$value_raw), collapse = ", ")))
  valid <- d$date[!is.na(d$value)]
  if (!length(valid)) { add("error", "no_numeric_values", "No parseable numeric values."); return(dplyr::bind_rows(out)) }
  first <- min(valid); latest <- max(valid)
  if (quarterly && !all(is_quarter_end(d$date))) add("error", "not_quarterly", "A date is not a quarter-end month.")
  cal <- seq(first, latest, by = if (quarterly) "3 months" else "month"); missing <- cal[!cal %in% valid]; unexpected <- missing[!missing %in% gaps]
  if (length(unexpected)) add("error", "calendar_gap", paste0(if (quarterly) "Quarters" else "Months", " with no value that are not known gaps: ",
    paste(if (quarterly) quarter_label(unexpected) else format(unexpected, "%Y-%m"), collapse = ", "), ". Not interpolated and not dropped; add to known_gaps only after confirming BLS did not publish them."))
  if (!structure_only && latest < reference_month) {
    if (identical(family, "nfc") && nfc_lag_allowed(reference_month, estimate) && latest == seq_months(reference_month, -3)) {
      add("warn", "expected_lag", sprintf("Latest numeric observation is %s (one quarter behind %s); BLS omits nonfinancial corporate data in preliminary and Q4 releases before BEA corporate profits.", format(latest, "%Y-%m"), format(reference_month, "%Y-%m")))
    } else {
      add("error", "stale", sprintf("Latest numeric observation is %s; reference is %s.", format(latest, "%Y-%m"), format(reference_month, "%Y-%m")))
    }
  }
  if (!structure_only && latest > reference_month) add("warn", "ahead_of_reference", sprintf("Latest observation %s is after the reference %s; the build uses data through the reference.", format(latest, "%Y-%m"), format(reference_month, "%Y-%m")))
  if (length(out)) dplyr::bind_rows(out) else data.frame(level = character(), series_id = character(), check = character(), message = character())
}
check_all_series <- function(df, cfg, reference_month, structure_only = FALSE, estimate = NA_character_) {
  s <- all_series(cfg)
  dplyr::bind_rows(lapply(seq_len(nrow(s)), \(i) check_one_series(df, s$id[i], s$family[i], reference_month, as.Date(unlist(cfg$known_gaps[[s$family[i]]])), structure_only, estimate = estimate)))
}
series_coverage <- function(df) {
  dplyr::bind_rows(lapply(split(df, df$series_id), function(d) { v <- d$date[!is.na(d$value)]
    data.frame(series_id = d$series_id[1], first_obs = format(min(v), "%Y-%m"), last_obs = format(max(v), "%Y-%m"), n_rows = nrow(d), n_numeric = length(v), stringsAsFactors = FALSE) }))
}

# Chart text standard (.claude/skills/chart-text/SKILL.md), as in collections/eci/R/checks.R: subtitle = what the axis measures;
# caption = source + caveats + byline; one line each. Returns a character vector of violations (empty = ok). Enforced at build time and in tests.
check_chart_text <- function(spec, byline, max_chars = 120, caption_lines = 1) {
  month_re <- "\\b(January|February|March|April|May|June|July|August|September|October|November|December)\\b|\\b(19|20)[0-9]{2}\\b"
  sub <- spec$subtitle %||% ""; cap <- spec$caption %||% ""; v <- character()
  if (nchar(sub) > max_chars) v <- c(v, sprintf("subtitle is %d characters (max %d)", nchar(sub), max_chars))
  if (nchar(cap) > max_chars * caption_lines) v <- c(v, sprintf("caption is %d characters (max %d)", nchar(cap), max_chars * caption_lines))
  if (grepl(month_re, sub)) v <- c(v, "subtitle names a month or year (the x-axis carries dates)")
  if (grepl("[0-9]+\\.[0-9]+ ?(%|pp)", sub)) v <- c(v, "subtitle states a data value (end labels carry values)")
  if (!grepl(byline, cap, fixed = TRUE)) v <- c(v, "caption lacks the byline")
  v
}
