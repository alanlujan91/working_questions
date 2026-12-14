# Snapshot layer (adapted from collections/eci/R/snapshot.R). ONE explicit refresh talks to the BLS API; everything else reads a saved run.
# A run keeps the raw JSON responses verbatim under raw/ and the normalized long table (SERIES_FILE) derived from them.
# replay_raw() rebuilds that table from the raw bytes alone, offline; refresh proves the two agree before the run is moved into place.

RAW_DIR <- "raw"
SERIES_FILE <- "series_long.csv"
QUARTERLY_FAMILIES <- c("lpc", "nfc", "eci")      # every other family (ces) is monthly

# Every pinned series: id, family (lpc | eci | ces), key.
all_series <- function(cfg) {
  d <- do.call(rbind, lapply(names(cfg$series), \(f) { s <- cfg$series[[f]]
    data.frame(id = vapply(s, \(x) x$id, ""), family = f, key = names(s), stringsAsFactors = FALSE) }))
  rownames(d) <- NULL; d[!duplicated(d$id), ]
}
series_id <- function(cfg, key) {
  for (f in names(cfg$series)) if (!is.null(cfg$series[[f]][[key]])) return(cfg$series[[f]][[key]]$id)
  stop("Unknown series key: ", key, call. = FALSE)
}

write_series <- function(df, path) { write.csv(df, path, row.names = FALSE); invisible(path) }
read_series <- function(path) {
  d <- read.csv(path, stringsAsFactors = FALSE, colClasses = c(series_id = "character", period = "character", value_raw = "character", footnote_codes = "character"))
  d$date <- as.Date(d$date); d$value <- suppressWarnings(as.numeric(d$value_raw)); d$latest <- as.logical(d$latest); d
}
same_series <- function(x, y) {
  nrow(x) == nrow(y) && identical(x$series_id, y$series_id) && identical(x$date, y$date) && identical(x$value_raw, y$value_raw) &&
    identical(x$footnote_codes, y$footnote_codes) && isTRUE(all.equal(x$value, y$value))
}
# Rebuild the long table from the saved raw JSON. A missing raw directory is an error, so a rebuild can never reach the network.
replay_raw <- function(run_dir) {
  files <- sort(list.files(file.path(run_dir, RAW_DIR), pattern = "\\.json$", full.names = TRUE))
  if (!length(files)) stop("OFFLINE: no saved API responses under ", file.path(run_dir, RAW_DIR), call. = FALSE)
  normalize_bls(lapply(files, \(f) jsonlite::fromJSON(paste(readLines(f, warn = FALSE, encoding = "UTF-8"), collapse = "\n"), simplifyVector = FALSE)))
}

runs_dir <- function(root) file.path(root, "collections/productivity/data/runs")
load_run <- function(root, run_id) {
  dir <- file.path(runs_dir(root), run_id)
  if (!dir.exists(dir)) stop("Run not found: ", run_id)
  list(dir = dir, manifest = jsonlite::fromJSON(file.path(dir, "manifest.json"), simplifyVector = FALSE), long = read_series(file.path(dir, SERIES_FILE)))
}
verify_run_hashes <- function(dir) {
  sums <- readLines(file.path(dir, "SHA256SUMS")); bad <- character()
  for (ln in sums) { h <- sub(" .*", "", ln); p <- sub("^[^ ]+ ", "", ln)
    if (!file.exists(file.path(dir, p)) || sha256_file(file.path(dir, p)) != h) bad <- c(bad, p) }
  bad
}
# The newest complete, non-rehearsal run for a reference month (the revised-estimate canary compares against it). NULL when none.
newest_run_for <- function(root, ref_month) {
  ids <- sort(list.files(runs_dir(root), pattern = "^run-"), decreasing = TRUE)
  for (id in ids) { m <- tryCatch(jsonlite::fromJSON(file.path(runs_dir(root), id, "manifest.json"), simplifyVector = FALSE), error = \(e) NULL)
    if (!is.null(m) && identical(m$reference_month, ref_month) && identical(m$status, "complete") && !isTRUE(m$rehearsal)) return(load_run(root, id)) }
  NULL
}
