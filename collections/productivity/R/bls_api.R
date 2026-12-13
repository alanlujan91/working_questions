# BLS Public Data API v2 retrieval, copied from collections/eci/R/bls_api.R (not sourced across collections).
# catalog = TRUE asks BLS for each series' own title when it has one.
# Network access lives ONLY in bls_post(). The raw JSON response is stored verbatim (lossless). The API key is read from
# Sys.getenv("BLS_KEY") and is never written to disk, logged, or put in metadata.

BLS_URL <- "https://api.bls.gov/publicAPI/v2/timeseries/data/"
BLS_MAX_SERIES <- 50     # v2 limit per query
BLS_MAX_YEARS  <- 20     # v2 limit per query

# One POST. Bounded retries with backoff; failures are returned, not hidden.
bls_post <- function(series, start_year, end_year, max_tries = 3) {
  key <- Sys.getenv("BLS_KEY")
  if (!nzchar(key)) stop("BLS_KEY is not set in the environment.")
  body <- list(seriesid = as.list(series), startyear = as.character(start_year),
               endyear = as.character(end_year), catalog = TRUE, registrationkey = key)
  last_err <- NULL
  for (i in seq_len(max_tries)) {
    resp <- tryCatch(
      httr2::request(BLS_URL) |>
        httr2::req_body_json(body) |>
        httr2::req_timeout(60) |>
        httr2::req_error(is_error = \(r) FALSE) |>
        httr2::req_perform(),
      error = function(e) e)
    if (inherits(resp, "error")) {
      last_err <- conditionMessage(resp)
    } else if (httr2::resp_status(resp) == 200) {
      txt <- httr2::resp_body_string(resp)
      parsed <- jsonlite::fromJSON(txt, simplifyVector = FALSE)
      if (identical(parsed$status, "REQUEST_SUCCEEDED")) {
        return(list(ok = TRUE, raw = txt, parsed = parsed, tries = i))
      }
      last_err <- paste("BLS status:", parsed$status, paste(unlist(parsed$message), collapse = " | "))
    } else {
      last_err <- paste("HTTP", httr2::resp_status(resp))
    }
    Sys.sleep(2^i)  # 2s, 4s, 8s
  }
  list(ok = FALSE, error = gsub(key, "<redacted>", last_err, fixed = TRUE), tries = max_tries)
}

# Plan queries: every series from start_year, chunked by series count (50) and by year window (20).
plan_bls_queries <- function(ids, start_year, end_year) {
  plan <- list(); id_chunks <- split(ids, ceiling(seq_along(ids) / BLS_MAX_SERIES))
  for (ws in seq(start_year, end_year, by = BLS_MAX_YEARS)) {
    we <- min(ws + BLS_MAX_YEARS - 1, end_year)
    for (ch in id_chunks) plan[[length(plan) + 1]] <- list(series = unname(ch), start = ws, end = we)
  }
  plan
}

# Normalize parsed responses to one long table: series_id, year, period, date, value (numeric, NA when non-numeric), value_raw, footnote codes.
# Monthly rows (M01-M12) are dated by their month; QUARTERLY rows (Q01-Q04) by the LAST month of the quarter (Q01 -> March, Q02 -> June,
# Q03 -> September, Q04 -> December), as tidyusmacro::bls_parse_period does. Annual rows (M13, Q05, A01) are not plotted by any chart and
# are dropped here; their count is recorded in the run manifest (annual_rows_dropped).
normalize_bls <- function(parsed_list) {
  rows <- list()
  for (p in parsed_list) for (s in p$Results$series) for (d in s$data) {
    fn <- paste(unlist(lapply(d$footnotes, \(f) f$code)), collapse = ",")
    rows[[length(rows) + 1]] <- data.frame(series_id = s$seriesID, year = as.integer(d$year), period = d$period,
      value_raw = d$value, latest = identical(d$latest, "true"), footnote_codes = fn, stringsAsFactors = FALSE)
  }
  df <- dplyr::bind_rows(rows)
  df <- df[grepl("^(M(0[1-9]|1[0-2])|Q0[1-4])$", df$period), , drop = FALSE]
  df$month <- ifelse(substr(df$period, 1, 1) == "Q", 3L * as.integer(substr(df$period, 3, 3)), as.integer(substr(df$period, 2, 3)))
  df$date <- as.Date(sprintf("%d-%02d-01", df$year, df$month))
  df$value <- suppressWarnings(as.numeric(df$value_raw))
  df <- df[order(df$series_id, df$date), ]; rownames(df) <- NULL
  df
}
# Annual rows per series in the raw responses (M13, Q05, A01): counted, not used.
annual_rows <- function(parsed_list) {
  out <- list()
  for (p in parsed_list) for (s in p$Results$series) for (d in s$data) if (!grepl("^(M(0[1-9]|1[0-2])|Q0[1-4])$", d$period)) out[[s$seriesID]] <- (out[[s$seriesID]] %||% 0L) + 1L
  out
}

# BLS's own description of each series, from the catalog block: one row per series (the first response that carries it).
catalog_bls <- function(parsed_list) {
  out <- list()
  for (p in parsed_list) for (s in p$Results$series) if (!is.null(s$catalog) && is.null(out[[s$seriesID]])) {
    g <- function(k) { v <- s$catalog[[k]]; if (is.null(v)) NA_character_ else as.character(v) }
    out[[s$seriesID]] <- data.frame(series_id = s$seriesID, series_title = g("series_title"), survey_name = g("survey_name"), seasonality = g("seasonality"),
      industry = g("commerce_industry"), measure_data_type = g("measure_data_type"), stringsAsFactors = FALSE)
  }
  if (length(out)) dplyr::bind_rows(out) else data.frame(series_id = character(), series_title = character(), survey_name = character(), seasonality = character(),
    industry = character(), measure_data_type = character())
}
