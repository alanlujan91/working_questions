# Force a UTF-8 character locale so labels containing "·" are written as UTF-8 (Rscript can start in the C locale).
invisible(suppressWarnings(Sys.setlocale("LC_CTYPE", "en_US.UTF-8")))
# Offline build: selected validated snapshots + coverage config -> static calendar.json. No network.

COVERAGE_COLS <- c("agency", "release_type", "display_name", "analysis_url", "analysis_period", "analysis_status")
RELEASE_URL_COLS <- c("agency", "release_type", "release_url")
JSON_EVENT_COLS <- c("event_id", "agency", "release_type", "official_title", "reference_period", "estimate_stage",
                     "release_date", "release_time", "target_month", "starts_at_utc", "timezone", "schedule_status", "source_url", "release_url", "source_kind",
                     "retrieved_at", "snapshot_id", "covered", "display_name", "analysis_url", "analysis_label")

read_coverage <- function(path, root) {
  cov <- readr::read_csv(path, col_types = readr::cols(.default = "c"), na = "")
  if (!identical(names(cov), COVERAGE_COLS)) stop("coverage.csv must have columns: ", paste(COVERAGE_COLS, collapse = ", "))
  if (anyDuplicated(cov[c("agency", "release_type")])) stop("coverage.csv has duplicate agency/release_type rows")
  # 'Covered here' means a usable analysis destination on this site; a missing file is a hard error.
  has_url <- !is.na(cov$analysis_url)
  gone <- has_url & !file.exists(file.path(root, cov$analysis_url))
  if (any(gone)) stop("coverage.csv points to analysis pages that do not exist: ", paste(cov$analysis_url[gone], collapse = ", "))
  if (any(has_url & (is.na(cov$analysis_period) | is.na(cov$analysis_status))))
    stop("coverage.csv: every analysis_url needs analysis_period and analysis_status (the link discloses them)")
  cov
}

apply_coverage <- function(ev, cov) {
  i <- match(paste(ev$agency, ev$release_type), paste(cov$agency, cov$release_type))
  ev$covered <- !is.na(i) & !is.na(cov$analysis_url[i])
  ev$display_name <- ifelse(is.na(i), NA_character_, cov$display_name[i])
  ev$analysis_url <- ifelse(ev$covered, cov$analysis_url[i], NA_character_)
  ev$analysis_label <- ifelse(ev$covered, sprintf("Latest available analysis: %s · %s", cov$analysis_period[i], cov$analysis_status[i]), NA_character_)
  ev
}

read_release_urls <- function(path) {
  if (is.null(path) || !file.exists(path)) {
    return(tibble::tibble(agency = character(), release_type = character(), release_url = character()))
  }
  u <- readr::read_csv(path, col_types = readr::cols(.default = "c"), na = "")
  if (!identical(names(u), RELEASE_URL_COLS)) stop("release_urls.csv must have columns: ", paste(RELEASE_URL_COLS, collapse = ", "))
  if (anyDuplicated(u[c("agency", "release_type")])) stop("release_urls.csv has duplicate agency/release_type rows")
  bad <- is.na(u$release_url) | !grepl("^https://", u$release_url)
  if (any(bad)) stop("release_urls.csv has invalid release_url values: ", paste(u$release_type[bad], collapse = ", "))
  u
}

# Prefer a BEA-specific release URL when BEA already linked a published release in its schedule;
# otherwise use the canonical landing page from release_urls.csv, falling back to source_url.
apply_release_urls <- function(ev, urls) {
  canonical <- rep(NA_character_, nrow(ev))
  if (!is.null(urls) && nrow(urls)) {
    i <- match(paste(ev$agency, ev$release_type), paste(urls$agency, urls$release_type))
    canonical <- ifelse(is.na(i), NA_character_, urls$release_url[i])
  }
  has_specific_bea <- ev$agency == "BEA" & !is.na(ev$source_url) &
    grepl("^https?://", ev$source_url) & !grepl("/news/schedule/", ev$source_url, fixed = TRUE)
  ev$release_url <- ifelse(has_specific_bea, ev$source_url, ifelse(!is.na(canonical), canonical, ev$source_url))
  ev
}

# snapshots: list of list(manifest, events). current: parsed current calendar.json or NULL.
# Agency-years not covered by a selected snapshot are carried over from the current calendar.
assemble_calendar <- function(snapshots, current, cov, release_urls = NULL) {
  keys <- vapply(snapshots, function(s) paste(s$manifest$agency, s$manifest$year), "")
  if (anyDuplicated(keys)) stop("Two selected snapshots cover the same agency and year: ", paste(keys[duplicated(keys)], collapse = ", "))
  with_cols <- function(e) { if (!"target_month" %in% names(e)) e$target_month <- NA_character_; e[, c(EVENT_COLS, "starts_at_utc")] }
  new_ev <- do.call(rbind, lapply(snapshots, function(s) with_cols(s$events)))
  parts <- list(new_ev)
  agencies <- list()
  for (s in snapshots) {
    a <- s$manifest$agency; y <- as.character(s$manifest$year)
    agencies[[a]]$retrieved_at[[y]] <- s$manifest$retrieved_at
    agencies[[a]]$snapshot_id[[y]] <- s$manifest$snapshot_id
  }
  if (!is.null(current) && !is.null(current$agencies)) {
    for (a in names(current$agencies)) for (y in names(current$agencies[[a]]$retrieved_at)) {
      if (paste(a, y) %in% keys) next
      agencies[[a]]$retrieved_at[[y]] <- current$agencies[[a]]$retrieved_at[[y]]
      agencies[[a]]$snapshot_id[[y]] <- current$agencies[[a]]$snapshot_id[[y]]
      keep <- current$events[current$events$snapshot_id == current$agencies[[a]]$snapshot_id[[y]], ]
      parts[[length(parts) + 1]] <- with_cols(keep)
    }
  }
  ev <- do.call(rbind, parts)
  ev <- apply_coverage(ev, cov)
  ev <- apply_release_urls(ev, release_urls)
  ev <- ev[order(ev$release_date, ev$release_time, ev$agency, ev$official_title, method = "radix"), ]
  ev <- ev[, JSON_EVENT_COLS]
  rownames(ev) <- NULL
  agencies <- lapply(agencies, function(a) list(retrieved_at = as.list(a$retrieved_at[order(names(a$retrieved_at))]),
                                                 snapshot_id = as.list(a$snapshot_id[order(names(a$snapshot_id))]),
                                                 years = as.list(as.integer(sort(names(a$retrieved_at))))))
  agencies <- agencies[order(names(agencies))]
  body <- list(schema_version = 1L, timezone = TIMEZONE, agencies = agencies, events = ev)
  body$content_hash <- sha256_chr(jsonlite::toJSON(body, auto_unbox = TRUE, na = "null", dataframe = "rows"))
  body
}

write_calendar_json <- function(body, path) {
  jsonlite::write_json(body, path, auto_unbox = TRUE, pretty = TRUE, na = "null", dataframe = "rows")
}

# Validate a built calendar file read back from disk.
validate_built <- function(path, root, expect_n) {
  b <- jsonlite::fromJSON(path, simplifyVector = TRUE)
  ev <- b$events; err <- character()
  if (nrow(ev) != expect_n) err <- c(err, sprintf("event count %d != expected %d", nrow(ev), expect_n))
  if (anyDuplicated(ev$event_id)) err <- c(err, "duplicate event_id in built file")
  if (any(is.na(ev$official_title) | !nzchar(ev$official_title))) err <- c(err, "empty title in built file")
  cv <- ev[ev$covered, ]
  if (nrow(cv) && any(!file.exists(file.path(root, cv$analysis_url)))) err <- c(err, "covered event links to a missing analysis page")
  if (nrow(cv) && any(is.na(cv$analysis_label))) err <- c(err, "covered event without a disclosing label")
  if (!length(b$agencies)) err <- c(err, "no agencies recorded")
  err
}
