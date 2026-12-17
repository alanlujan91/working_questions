# Snapshot layer. ONE explicit refresh talks to BLS; everything else reads a saved run.
#
# Raw retention: tidyusmacro::getBLSFiles() downloads to temp files and discards them. We keep the package's own
# join logic (weights, effects) and capture its downloads by wrapping the package's internal bls_get() for the
# duration of one fetch. The same wrapper, pointed at the saved raw directory, REPLAYS the identical package code
# offline, so the weighted table can always be rebuilt from raw bytes and compared with the saved one.

CPI_RAW_FILES <- "raw"   # sub-directory of a run

.with_bls_get <- function(replacement, expr) {
  ns <- asNamespace("tidyusmacro")
  orig <- get("bls_get", envir = ns)
  unlockBinding("bls_get", ns); assign("bls_get", replacement, envir = ns)
  on.exit({ assign("bls_get", orig, envir = ns); lockBinding("bls_get", ns) }, add = TRUE)
  force(expr)
}

raw_name <- function(url) { n <- basename(sub("/+$", "", url)); if (!nzchar(n) || grepl("^[a-z]{2}$", n)) paste0(n, ".dirlisting.html") else n }

# Fetch: run `fn` (which calls the package) while saving every downloaded file's bytes into raw_dir.
with_bls_capture <- function(raw_dir, fn) {
  orig <- get("bls_get", envir = asNamespace("tidyusmacro")); log <- list()
  dir.create(raw_dir, recursive = TRUE, showWarnings = FALSE)
  cap <- function(url, email, dest = NULL, times = 3) {
    out <- orig(url, email, dest = dest, times = times)
    keep <- file.path(raw_dir, raw_name(url))
    if (!is.null(dest)) file.copy(dest, keep, overwrite = TRUE) else writeLines(out, keep, useBytes = TRUE)
    log[[length(log) + 1]] <<- list(url = url, file = raw_name(url), retrieved_utc = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"))
    out
  }
  res <- .with_bls_get(cap, fn())
  list(result = res, downloads = log)
}

# Replay: serve the package's requests from raw_dir. Any URL not saved is an error, so a rebuild can never reach the network.
with_bls_replay <- function(raw_dir, fn) {
  rep <- function(url, email, dest = NULL, times = 3) {
    f <- file.path(raw_dir, raw_name(url))
    if (!file.exists(f)) stop("OFFLINE: no saved file for ", url, " in ", raw_dir, call. = FALSE)
    if (!is.null(dest)) { file.copy(f, dest, overwrite = TRUE); dest } else paste(readLines(f, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  }
  .with_bls_get(rep, fn())
}

WEIGHTED_FILE <- "cpi_weighted.csv.gz"
# Average hourly earnings for the real-wage charts (CES, SA), pulled through the BLS API with the CPI on release day. Saved beside the
# CPI table as series_id, date, value; the verbatim API response is in raw/WAGES_RAW_FILE.
WAGE_SERIES <- c(all = "CES0500000003", production = "CES0500000008")   # all employees; production and nonsupervisory (FRED AHETPI)
WAGES_FILE <- "wages.csv"
WAGES_RAW_FILE <- "bls_api_wages.json"
wages_from_raw <- function(txts) {
  parsed <- lapply(txts, \(t) jsonlite::fromJSON(t, simplifyVector = FALSE))
  df <- normalize_bls(parsed)
  df[df$series_id %in% WAGE_SERIES & !is.na(df$value), c("series_id", "date", "value")]
}
write_weighted <- function(df, path) { readr::write_csv(df, path, na = ""); invisible(path) }
read_weighted <- function(path) {
  d <- readr::read_csv(path, col_types = readr::cols(.default = readr::col_guess(), series_id = "c", period = "c", area_code = "c",
    item_code = "c", seasonal = "c", periodicity_code = "c", item_name = "c"), na = "", progress = FALSE)
  d$date <- as.Date(d$date); d
}
# Load a saved run's weighted table. No package, no network, no temporary paths.
load_run <- function(root, run_id) {
  dir <- file.path(root, "collections/cpi/data/runs", run_id)
  if (!dir.exists(dir)) stop("Run not found: ", run_id)
  wf <- file.path(dir, WAGES_FILE)   # runs before December 2026 have no earnings file; the real-wage charts then cannot build
  list(dir = dir, manifest = jsonlite::fromJSON(file.path(dir, "manifest.json"), simplifyVector = FALSE),
       cpi = read_weighted(file.path(dir, WEIGHTED_FILE)),
       wages = if (file.exists(wf)) readr::read_csv(wf, col_types = readr::cols(series_id = "c", date = "D", value = "d")) else NULL)
}
verify_run_hashes <- function(dir) {
  sums <- readLines(file.path(dir, "SHA256SUMS")); bad <- character()
  for (ln in sums) { h <- sub(" .*", "", ln); p <- sub("^[^ ]+ ", "", ln)
    if (!file.exists(file.path(dir, p)) || sha256_file(file.path(dir, p)) != h) bad <- c(bad, p) }
  bad
}
