#!/usr/bin/env Rscript
# NETWORK. The only productivity script that contacts BLS. Creates a NEW immutable run under collections/productivity/data/runs/<run-id>/.
# Usage: Rscript collections/productivity/scripts/refresh.R --reference-month 2026-09 --estimate preliminary|revised [--rehearsal] [--note "text"]
# --reference-month is the LAST MONTH of the quarter (2026 Q3 = 2026-09). --estimate names which BLS release this is; the API does not say.
# Pulls every pinned series through the BLS API v2 with BLS_KEY (environment or ~/.Renviron; never printed or saved). Raw JSON responses are
# kept verbatim. A pull that fails or cannot be verified writes nothing under runs/.
# Waits for BLS first (collections/_shared/R/poll.R) unless --rehearsal or --no-wait; --wait-timeout SEC (default 300).
#   preliminary: ready when nonfarm business productivity has the reference quarter.
#   revised:     the quarter is already there, so ready when any of five headline values for it differs from the newest saved run of the same
#                quarter (hourly compensation and unit labor costs almost always revise). With no saved run it falls back to the preliminary test.
# A timeout exits 75 and a fatal canary error exits 2, both before anything is written.

suppressPackageStartupMessages({ library(dplyr) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found"); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/poll.R"))
for (f in c("bls_api", "snapshot", "checks")) source(file.path(root, "collections/productivity/R", paste0(f, ".R")))

a <- commandArgs(trailingOnly = TRUE)
getarg <- function(k) { i <- which(a == k); if (length(i)) a[i + 1] else NULL }
if (is.null(getarg("--reference-month"))) stop("--reference-month YYYY-MM is required.")
ref <- as.Date(paste0(getarg("--reference-month"), "-01")); if (is.na(ref)) stop("Bad --reference-month")
if (!is_quarter_end(ref)) stop("--reference-month must be the last month of a quarter (03, 06, 09, 12); got ", format(ref, "%Y-%m"), ".")
estimate <- getarg("--estimate")
if (is.null(estimate) || !estimate %in% c("preliminary", "revised")) stop("--estimate preliminary|revised is required (the BLS API does not say which release it is serving).")
rehearsal <- "--rehearsal" %in% a
cfg <- yaml::read_yaml(file.path(root, "collections/productivity/config.yml"))
if (!nzchar(Sys.getenv("BLS_KEY"))) stop("BLS_KEY is not set (environment or ~/.Renviron). Nothing fetched.")
series <- all_series(cfg)
end_year <- max(as.integer(format(ref, "%Y")), as.integer(format(Sys.Date(), "%Y")))
plan <- plan_bls_queries(series$id, as.integer(cfg$bls$start_year), end_year)

# Revised-estimate canary: ready when a headline value for the reference quarter differs from the newest saved run of that quarter.
# All five IDs must be pinned in config.yml so `prev_long` has them (productivity & ULC quarterly rates plus comp, output & hours indexes).
REVISION_PROBES <- c("PRS85006092", "PRS85006112", "PRS85006103", "PRS85006043", "PRS85006033")
revised_canary <- function(prev_long, ref, key) {
  yr <- format(ref, "%Y"); per <- sprintf("Q%02d", as.integer(format(ref, "%m")) / 3)
  url <- "https://api.bls.gov/publicAPI/v2/timeseries/data/"
  function() {
    resp <- canary_get(url, "WorkingQuestions-release-canary", read_timeout = 30, body = list(seriesid = as.list(REVISION_PROBES), startyear = yr, endyear = yr, registrationkey = key))
    js <- jsonlite::fromJSON(httr::content(resp, as = "text", encoding = "UTF-8"), simplifyVector = FALSE)
    if (!identical(js$status, "REQUEST_SUCCEEDED")) release_transient(paste0("BLS API status ", js$status %||% "missing"))
    now <- unlist(lapply(js$Results$series, \(s) { v <- Filter(\(o) identical(o$period, per), s$data); if (length(v)) setNames(v[[1]]$value, s$seriesID) }))
    if (length(now) < length(REVISION_PROBES)) return(FALSE)
    before <- setNames(prev_long$value_raw[prev_long$date == ref], prev_long$series_id[prev_long$date == ref])
    any(now[REVISION_PROBES] != before[REVISION_PROBES], na.rm = TRUE)
  }
}
prev <- if (estimate == "revised") newest_run_for(root, format(ref, "%Y-%m")) else NULL
if (estimate == "revised" && !is.null(prev) && !"--no-wait" %in% a && !rehearsal) message("Revised estimate: waiting until a headline ", quarter_label(ref), " value differs from ", prev$manifest$run_id, ".")
release_wait(a, rehearsal, \() if (!is.null(prev)) revised_canary(prev$long, ref, Sys.getenv("BLS_KEY")) else bls_api_canary("PRS85006092", format(ref, "%Y-%m"), Sys.getenv("BLS_KEY")),
  "BLS Productivity and Costs")

run_id <- new_id("run")
runs <- runs_dir(root); dir.create(runs, recursive = TRUE, showWarnings = FALSE)
stage <- file.path(runs, paste0(".staging-", run_id)); final <- file.path(runs, run_id)
on.exit(if (dir.exists(stage)) unlink(stage, recursive = TRUE), add = TRUE)
dir.create(file.path(stage, RAW_DIR), recursive = TRUE)
t0 <- Sys.time()
message("Fetching ", nrow(series), " series from the BLS API in ", length(plan), " queries (reference ", quarter_label(ref), ", ", estimate, ") ...")
parsed <- list(); qlog <- list()
for (i in seq_along(plan)) {
  q <- plan[[i]]; res <- bls_post(q$series, q$start, q$end, max_tries = cfg$bls$max_tries)
  if (!res$ok) stop("Query ", i, "/", length(plan), " (", q$start, "-", q$end, ") failed after ", res$tries, " tries: ", res$error, ". Nothing saved.")
  fn <- sprintf("%s/q%02d_%s-%s.json", RAW_DIR, i, q$start, q$end)
  writeLines(res$raw, file.path(stage, fn), useBytes = TRUE); parsed[[i]] <- res$parsed
  qlog[[i]] <- list(query = i, series = as.list(q$series), start_year = q$start, end_year = q$end, tries = res$tries, file = fn,
    messages = paste(unlist(res$parsed$message), collapse = " | "), retrieved_utc = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"))
  message(sprintf("  query %d/%d (%s-%s): ok", i, length(plan), q$start, q$end))
}
fetch_secs <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
long <- normalize_bls(parsed)
if (nrow(long) < 3000) stop("The API returned an implausible table (", nrow(long), " rows); nothing saved.")

# Save the long table, then prove it can be rebuilt from the raw responses alone, offline, and that the saved file reloads identically.
write_series(long, file.path(stage, SERIES_FILE)); saved <- read_series(file.path(stage, SERIES_FILE))
replay_ok <- same_series(long, replay_raw(stage)); reload_ok <- same_series(long, saved)
if (!replay_ok || !reload_ok) stop("Verification failed (replay from raw: ", replay_ok, "; reload of saved table: ", reload_ok, "); nothing saved.")

findings <- check_all_series(saved, cfg, ref, estimate = estimate); cov <- series_coverage(saved); cat_tbl <- catalog_bls(parsed); annual <- annual_rows(parsed)
# Headline values for the reference quarter, as BLS printed them (the handoff and report quote these).
headline <- lapply(setNames(nm = c("nfb_productivity_qq", "nfb_ulc_qq")), \(k) { id <- series_id(cfg, k); v <- saved$value_raw[saved$series_id == id & saved$date == ref]; if (length(v)) v else NA_character_ })
manifest <- list(run_id = run_id, kind = "bls_api", reference_month = format(ref, "%Y-%m"), reference_quarter = quarter_label(ref), estimate = estimate,
  rehearsal = rehearsal, note = getarg("--note"),
  retrieved_utc = format(t0, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"), retrieved_date_local = format(t0, "%Y-%m-%d", tz = cfg$timezone),
  status = if (!any(findings$level == "error")) "complete" else "stale",
  source = "BLS Public Data API v2", source_url = BLS_URL, credentials = "BLS_KEY from environment (not recorded)",
  compared_with_run = if (!is.null(prev)) prev$manifest$run_id else NULL,
  series_requested = lapply(seq_len(nrow(series)), \(i) as.list(series[i, ])), series_returned = length(unique(saved$series_id)),
  headline = headline, annual_rows_dropped = annual,
  coverage = lapply(seq_len(nrow(cov)), \(i) as.list(cov[i, ])),
  catalog = lapply(seq_len(nrow(cat_tbl)), \(i) as.list(cat_tbl[i, ])), catalog_missing_for = as.list(setdiff(series$id, cat_tbl$series_id)),
  findings = lapply(seq_len(nrow(findings)), \(i) as.list(findings[i, ])),
  queries = qlog, rows = nrow(saved), fetch_seconds = round(fetch_secs, 1), r_version = R.version.string,
  verification = list(replay_from_raw_matches = replay_ok, saved_table_reloads_identically = reload_ok))
write_json_pretty(manifest, file.path(stage, "manifest.json"))
files <- list.files(stage, recursive = TRUE); files <- files[files != "SHA256SUMS"]
hashes <- vapply(files, \(p) sha256_file(file.path(stage, p)), character(1))
writeLines(paste(hashes, files), file.path(stage, "SHA256SUMS"))
lock_dir(stage)
if (!file.rename(stage, final)) stop("Could not move the verified run into place")
cat("\nRun:", run_id, "\nStatus:", manifest$status, "(reference", manifest$reference_month, ",", estimate, "estimate)", if (rehearsal) "[REHEARSAL]", "\n")
cat(sprintf("Series: %d requested, %d returned. Nonfarm business productivity %s%%, unit labor costs %s%% (annual rate, %s).\n", nrow(series), manifest$series_returned,
  headline$nfb_productivity_qq, headline$nfb_ulc_qq, quarter_label(ref)))
if (length(manifest$catalog_missing_for)) cat("BLS returned no catalog entry (series title) for", length(manifest$catalog_missing_for), "series; their labels come from config.yml only.\n")
if (nrow(findings)) { cat("Findings:\n"); print(as.data.frame(findings), row.names = FALSE) } else cat("No findings.\n")
cat(sprintf("Fetch %.0fs. Next: Rscript collections/productivity/scripts/build.R --run-id %s\n", fetch_secs, run_id))
