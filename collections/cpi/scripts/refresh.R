#!/usr/bin/env Rscript
# NETWORK. The only CPI script that contacts BLS. Creates a NEW immutable run under collections/cpi/data/runs/<run-id>/.
# Usage: BLS_CONTACT_EMAIL=... BLS_KEY=... Rscript collections/cpi/scripts/refresh.R --reference-month YYYY-MM [--rehearsal] [--no-wait] [--wait-timeout SEC] [--note "text"]
# --reference-month is the DATA month expected. --rehearsal marks the run as practice: never a release vintage.
# Waiting (default on, off with --no-wait or --rehearsal): before downloading, poll BLS cu.series until CUSR0000SA0 and CUUR0000SA0 end at the
# reference month (collections/_shared/R/poll.R). Timeout exits 75, a fatal HTTP/config error exits 2; both before anything is written.
# A download that fails or cannot be verified writes nothing under runs/ and cannot replace a usable snapshot.
# The run also holds average hourly earnings (CES0500000003, CES0500000008) from the BLS API for the real-wage charts: the jobs report
# for the same month is out before CPI day, so both inputs come from one pull and no wage file is imported by hand.

suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(readr) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found"); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/poll.R")); source(file.path(root, "collections/cpi/R/snapshot.R")); source(file.path(root, "collections/cpi/R/checks.R")); source(file.path(root, "collections/cpi/R/calc.R")); source(file.path(root, "collections/cpi/R/review.R")); source(file.path(root, "collections/cpi/R/bls_api.R"))

a <- commandArgs(trailingOnly = TRUE)
getarg <- function(k) { i <- which(a == k); if (length(i)) a[i + 1] else NULL }
if (is.null(getarg("--reference-month"))) stop("--reference-month YYYY-MM is required.")
ref <- as.Date(paste0(getarg("--reference-month"), "-01")); if (is.na(ref)) stop("Bad --reference-month")
rehearsal <- "--rehearsal" %in% a
cfg <- yaml::read_yaml(file.path(root, "collections/cpi/config.yml"))
email <- Sys.getenv(cfg$bls$contact_env); if (!nzchar(email)) stop(cfg$bls$contact_env, " is not set. BLS rejects downloads without a contact address.")
if (!nzchar(Sys.getenv("BLS_KEY"))) stop("BLS_KEY is not set: the real-wage charts need average hourly earnings from the BLS API.")
library(tidyusmacro)

# Release-morning lag: wait for BLS to post the reference month before downloading, so an early start never saves a stale run.
# Rehearsals pull whatever is posted, so they never wait.
release_wait(a, rehearsal, \() bls_series_canary("cu", c("CUSR0000SA0", "CUUR0000SA0"), format(ref, "%Y-%m"), email), "BLS CPI")

run_id <- new_id("run")
runs <- file.path(root, "collections/cpi/data/runs"); dir.create(runs, recursive = TRUE, showWarnings = FALSE)
stage <- file.path(runs, paste0(".staging-", run_id)); final <- file.path(runs, run_id)
on.exit(if (dir.exists(stage)) unlink(stage, recursive = TRUE), add = TRUE)
raw_dir <- file.path(stage, CPI_RAW_FILES)
t0 <- Sys.time()
message("Fetching CPI from BLS (reference month ", format(ref, "%Y-%m"), ") ...")
got <- with_bls_capture(raw_dir, function() getBLSFiles("cpi", email))
cpi <- got$result; fetch_secs <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
if (!is.data.frame(cpi) || nrow(cpi) < 1e5) stop("Download returned an implausible table (", NROW(cpi), " rows); nothing saved.")
need <- c("weight", "weight_12mo", "effect_1m", "effect_12m", "item_code", "area_code", "seasonal", "date", "value", "series_id", "item_name")
if (length(setdiff(need, names(cpi)))) stop("Table is missing columns: ", paste(setdiff(need, names(cpi)), collapse = ", "), "; nothing saved.")

# Store-stage interpolation: `value` stays as published; `value_interp` / `interpolated` are added beside it.
cpi <- interpolate_index(cpi)

# BLS release Tables 6 and 7: saved with the run so the reconciliation check can run offline. Missing tables do not invalidate the data.
tables <- fetch_release_tables(raw_dir, email)

# Average hourly earnings (default from 1964 for full production-worker history; all-employees starts 2006). Saved verbatim; a failed pull
# saves nothing, like the CPI download.
wage_start <- as.integer(cfg$wages$start_year %||% 1964L)
wage_plan <- plan_bls_queries(unname(WAGE_SERIES), wage_start, as.integer(format(ref, "%Y")))
wage_raws <- character(length(wage_plan)); wage_files <- character(length(wage_plan))
for (i in seq_along(wage_plan)) {
  q <- wage_plan[[i]]
  wres <- bls_post(q$series, q$start, q$end)
  if (!isTRUE(wres$ok)) stop("Average hourly earnings pull failed (", wres$error, "); nothing saved.")
  fn <- if (length(wage_plan) == 1L) WAGES_RAW_FILE else sprintf("bls_api_wages_q%02d_%d-%d.json", i, q$start, q$end)
  writeLines(wres$raw, file.path(raw_dir, fn), useBytes = TRUE)
  wage_raws[i] <- wres$raw; wage_files[i] <- fn
}
wages <- wages_from_raw(wage_raws)
if (!setequal(unique(wages$series_id), WAGE_SERIES)) stop("Average hourly earnings response is missing a series; nothing saved.")
readr::write_csv(wages, file.path(stage, WAGES_FILE))
wages_through <- vapply(WAGE_SERIES, \(s) format(max(wages$date[wages$series_id == s]), "%Y-%m"), "")

# Save the joined table, then prove it can be rebuilt from the raw bytes alone, offline.
write_weighted(cpi, file.path(stage, WEIGHTED_FILE))
saved <- read_weighted(file.path(stage, WEIGHTED_FILE))
t1 <- Sys.time()
replay <- suppressMessages(interpolate_index(with_bls_replay(raw_dir, function() getBLSFiles("cpi", email))))
replay_secs <- as.numeric(difftime(Sys.time(), t1, units = "secs"))
cmp <- function(x, y) { x <- x |> arrange(series_id, date); y <- y |> arrange(series_id, date)
  nrow(x) == nrow(y) && identical(x$series_id, y$series_id) && identical(x$date, y$date) &&
    all(vapply(c("value", "value_interp", "weight", "weight_12mo", "effect_1m", "effect_12m"), \(k) isTRUE(all.equal(x[[k]], y[[k]], tolerance = 1e-9)), logical(1))) }
wages_saved <- readr::read_csv(file.path(stage, WAGES_FILE), col_types = readr::cols(series_id = "c", date = "D", value = "d"))
wages_replay <- wages_from_raw(vapply(wage_files, \(fn) paste(readLines(file.path(raw_dir, fn), warn = FALSE), collapse = "\n"), character(1)))
wages_ok <- isTRUE(all.equal(as.data.frame(wages), as.data.frame(wages_saved), check.attributes = FALSE)) &&
  isTRUE(all.equal(as.data.frame(wages), as.data.frame(wages_replay), check.attributes = FALSE))
replay_ok <- cmp(cpi, replay) && wages_ok; reload_ok <- cmp(cpi, saved) && wages_ok
if (!replay_ok || !reload_ok) stop("Verification failed (replay from raw: ", replay_ok, "; reload of saved table: ", reload_ok, "); nothing saved.")

in_chk <- check_inputs(saved, ref, cfg$known_gaps$weight_base_months)
manifest <- list(run_id = run_id, kind = "cpi_flat_files", reference_month = format(ref, "%Y-%m"),
  rehearsal = rehearsal, note = getarg("--note"),
  retrieved_utc = format(t0, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"), retrieved_date_local = format(t0, "%Y-%m-%d", tz = cfg$timezone),
  status = if (all(in_chk$present[in_chk$required])) "complete" else "stale",
  inputs = lapply(seq_len(nrow(in_chk)), \(i) as.list(in_chk[i, ])),
  latest_index_month = format(max(saved$date[!is.na(saved$value) & !is.na(saved$date) & saved$period != "M13" & saved$area_code == "0000"], na.rm = TRUE), "%Y-%m"),
  package = list(name = "tidyusmacro", version = as.character(packageVersion("tidyusmacro"))), r_version = R.version.string,
  interpolation = interpolation_summary(saved), release_tables = tables,
  wages = list(series = as.list(WAGE_SERIES), start_year = wage_start, through = as.list(wages_through), rows = nrow(wages), source = "BLS Public Data API v2"), rows = nrow(saved), downloads = got$downloads, fetch_seconds = round(fetch_secs, 1), offline_replay_seconds = round(replay_secs, 1),
  verification = list(replay_from_raw_matches = replay_ok, saved_table_reloads_identically = reload_ok))
write_json_pretty(manifest, file.path(stage, "manifest.json"))
files <- list.files(stage, recursive = TRUE); files <- files[files != "SHA256SUMS"]
hashes <- vapply(files, \(p) sha256_file(file.path(stage, p)), character(1))
writeLines(paste(hashes, files), file.path(stage, "SHA256SUMS"))
lock_dir(stage)
# Atomic publish of the run: rename of a complete, verified directory.
if (!file.rename(stage, final)) stop("Could not move the verified run into place")
cat("\nRun:", run_id, "\nStatus:", manifest$status, "(reference", manifest$reference_month, ", latest index month", manifest$latest_index_month, ")",
    if (rehearsal) "[REHEARSAL]", "\n")
print(as.data.frame(in_chk))
cat(sprintf("Fetch %.0fs, offline replay %.0fs. Next: Rscript collections/cpi/scripts/build.R --run-id %s\n", fetch_secs, replay_secs, run_id))
