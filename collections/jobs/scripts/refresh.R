#!/usr/bin/env Rscript
# Network-enabled. Creates a NEW immutable run under collections/jobs/data/runs/<run-id>/.
# Usage: Rscript collections/jobs/scripts/refresh.R --reference-month 2026-10 [--release-date 2026-11-06] [--note "text"] [--rehearsal] [--no-wait] [--wait-timeout SEC]
# --rehearsal marks the run as practice (recorded in the manifest; the editor never publishes it).
# Waits for the agency to post the period first (collections/_shared/R/poll.R) unless --rehearsal or --no-wait; --wait-timeout SEC (default 300).
# A timeout exits 75 and a fatal canary error exits 2, both before anything is written.
# The reference month is the data month expected; the release date is when BLS published it.

suppressPackageStartupMessages({ library(dplyr); library(tidyr) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found above ", f); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/poll.R"));
source(file.path(root, "collections/_shared/R/registry.R")); source(file.path(root, "collections/jobs/R/registry.R"))
source(file.path(root, "collections/jobs/R/sources/bls_api.R"))
source(file.path(root, "collections/jobs/R/checks.R"))

parse_args <- function() {
  a <- commandArgs(trailingOnly = TRUE); out <- list()
  i <- 1
  flags <- c("--rehearsal", "--no-wait")                     # take no value
  while (i <= length(a)) { if (a[i] %in% flags) { out[[sub("^--", "", a[i])]] <- TRUE; i <- i + 1 }
    else if (grepl("^--", a[i])) { out[[sub("^--", "", a[i])]] <- a[i + 1]; i <- i + 2 } else i <- i + 1 }
  out
}
args <- parse_args()
if (is.null(args[["reference-month"]])) stop("--reference-month YYYY-MM is required.")
ref <- as.Date(paste0(args[["reference-month"]], "-01"))
cfg <- yaml::read_yaml(file.path(root, "collections/jobs/config.yml"))

reg <- active_charts(load_registry(root, "jobs"))
if (!is.null(args[["charts"]])) {   # restrict the pull to named charts (comma-separated IDs)
  want <- strsplit(args[["charts"]], ",")[[1]]; miss <- setdiff(want, names(reg))
  if (length(miss)) stop("Not an active chart: ", paste(miss, collapse = ", "))
  reg <- reg[want] }
series_start <- required_series(reg)
if (!is.null(cfg$bls$start_year)) {
  floor_yr <- as.integer(cfg$bls$start_year)
  series_start[] <- pmin(series_start, floor_yr)
}
end_year <- as.integer(format(ref, "%Y"))   # explicit reference year, not a hardcoded constant
plan <- plan_bls_queries(series_start, end_year)

rehearsal <- isTRUE(args[["rehearsal"]])
# Posted when BOTH payrolls (CES0000000001) and the unemployment rate (LNS14000000) have the reference month: BLS can post CPS a
# minute before CES at 8:30, and a pull in that gap saves a partial run. One API call per check.
release_wait(commandArgs(trailingOnly = TRUE), rehearsal,
             \() bls_api_canary(c("CES0000000001", "LNS14000000"), format(ref, "%Y-%m"), Sys.getenv("BLS_KEY")), "BLS jobs")
run_id <- new_id("run")
run_dir <- file.path(root, "collections/jobs/data/runs", run_id)
create_immutable_dir(file.path(run_dir, "raw"))
cat("Run ID:", run_id, "\n", length(series_start), "series in", length(plan), "queries.\n")

started <- Sys.time(); parsed <- list(); qlog <- list()
for (i in seq_along(plan)) {
  q <- plan[[i]]
  res <- bls_post(q$series, q$start, q$end, max_tries = cfg$bls$max_tries)
  fn <- sprintf("raw/q%02d_%s-%s.json", i, q$start, q$end)
  if (res$ok) {
    writeLines(res$raw, file.path(run_dir, fn)); parsed[[length(parsed) + 1]] <- res$parsed
    msgs <- paste(unlist(res$parsed$message), collapse = " | ")
  } else { fn <- NA; msgs <- res$error }
  qlog[[i]] <- list(query = i, series = q$series, start_year = q$start, end_year = q$end,
                    ok = res$ok, tries = res$tries, file = fn, messages = msgs,
                    retrieved_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"))
  cat(sprintf("  query %d/%d: %s\n", i, length(plan), if (res$ok) "ok" else paste("FAILED:", res$error)))
}

df <- if (length(parsed)) normalize_bls(parsed) else data.frame()
if (nrow(df)) write.csv(df, file.path(run_dir, "series_long.csv"), row.names = FALSE)

# Per-chart validation: each chart is CURRENT only if its own series pass.
known <- lapply(c(cps = "cps"), \(k) as.Date(cfg$known_gaps[[k]]))
chart_status <- list(); findings_all <- list()
for (id in names(reg)) {
  ch <- reg[[id]]; ids <- vapply(ch$series, \(s) s$id, character(1))
  gaps <- setNames(lapply(ch$series, \(s) {
    g <- if (!is.null(s$family) && s$family == "cps") known$cps else as.Date(character())
    for (pre in names(cfg$known_gaps_by_prefix))                 # series-specific known gaps (e.g. CPS flows)
      if (startsWith(s$id, pre)) g <- c(g, as.Date(unlist(cfg$known_gaps_by_prefix[[pre]])))
    if (length(g)) unique(g) else NULL }), ids)
  f <- if (nrow(df)) check_series(df, ids, ref, gaps) else
    data.frame(level = "error", series_id = ids, check = "no_data", message = "Retrieval failed.")
  findings_all[[id]] <- f
  chart_status[[id]] <- if (any(f$level == "error")) "pending" else "current"
}
all_ok <- all(vapply(qlog, \(x) x$ok, logical(1)))
status <- if (!length(parsed)) "failed" else if (!all_ok || any(unlist(chart_status) == "pending")) "partial" else "complete"

manifest <- list(
  run_id = run_id, status = status, kind = "bls_api",
  reference_month = format(ref, "%Y-%m"), release_date = args[["release-date"]] %||% NA, rehearsal = rehearsal,
  note = args[["note"]] %||% NA,
  started_at = format(started, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  finished_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  source = "BLS Public Data API v2", source_url = BLS_URL, credentials = "BLS_KEY from environment (not recorded)",
  series_requested = as.list(series_start), queries = qlog,
  coverage = if (nrow(df)) lapply(split(series_coverage(df), seq_len(nrow(series_coverage(df)))), as.list) else list(),
  chart_status = chart_status,
  findings = lapply(findings_all, \(f) lapply(split(f, seq_len(nrow(f))), as.list)),
  r_version = R.version.string
)
write_json_pretty(manifest, file.path(run_dir, "manifest.json"))
hashes <- vapply(list.files(run_dir, recursive = TRUE), \(p) sha256_file(file.path(run_dir, p)), character(1))
writeLines(paste(hashes, names(hashes)), file.path(run_dir, "SHA256SUMS"))
lock_dir(run_dir)

cat("\nRun", run_id, "status:", status, "\n")
for (id in names(chart_status)) cat(sprintf("  %-28s %s\n", id, chart_status[[id]]))
fi <- bind_rows(findings_all, .id = "chart"); if (nrow(fi)) { cat("\nFindings:\n"); print(as.data.frame(fi), row.names = FALSE) }
cat("\nNext: Rscript collections/jobs/scripts/build.R --run-id", run_id, "\n")
