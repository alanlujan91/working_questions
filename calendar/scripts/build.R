#!/usr/bin/env Rscript
# Build the static calendar from explicitly selected, validated snapshots. Offline: no network, no agency requests.
# Usage: Rscript calendar/scripts/build.R --snapshot-id snap-...-bls-2026,snap-...-bea-2026 [--accept-review]
# Agency-years not named here are kept from the current public/calendar/assets/calendar.json (so a one-agency refresh is safe).
# The output file is replaced only after the generated file validates; on any failure the last good calendar stays.

cal <- (function() { f <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)); normalizePath(dirname(dirname(f[1]))) })()
Sys.setenv(CALENDAR_DIR = cal)
suppressMessages(for (f in c("R/util.R", "R/sources/bls.R", "R/sources/bea.R", "R/normalize.R", "R/checks.R", "R/build_calendar.R")) source(file.path(cal, f)))

args <- parse_args()
ids <- strsplit(args[["snapshot-id"]] %||% "", ",")[[1]]
if (!length(ids)) stop("Pass --snapshot-id <id[,id...]> (printed by import.R)")
root <- file.path(dirname(cal), "public")   # analysis_url values are relative to the public site
out_path <- args$out %||% file.path(root, "calendar", "assets", "calendar.json")
snap_root <- args[["snapshot-root"]] %||% file.path(cal, "work", "snapshots")
cov_path <- args$coverage %||% file.path(cal, "config", "coverage.csv")
urls_path <- args[["release-urls"]] %||% file.path(cal, "config", "release_urls.csv")
accept_review <- isTRUE(args[["accept-review"]])
dir.create(dirname(out_path), recursive = TRUE, showWarnings = FALSE)

run <- function() {
  snaps <- lapply(ids, function(id) {
    d <- file.path(snap_root, id)
    if (!file.exists(file.path(d, "manifest.json"))) stop("No such snapshot: ", id)
    m <- jsonlite::fromJSON(file.path(d, "manifest.json"), simplifyVector = FALSE)
    if (!identical(m$validation, "pass")) stop("Snapshot ", id, " did not pass validation; see ", file.path(d, "report.json"))
    if (isTRUE(m$review_required) && !accept_review)
      stop("Snapshot ", id, " needs review (", paste(unlist(m$review_reasons), collapse = "; "), "). Read ", file.path(d, "diff.txt"), ", then rebuild with --accept-review.")
    ev <- readr::read_csv(file.path(d, "events.csv"), col_types = readr::cols(.default = "c", source_row = "i"), na = "")
    if (nrow(ev) != m$event_count) stop("Snapshot ", id, ": events.csv has ", nrow(ev), " rows, manifest says ", m$event_count)
    list(manifest = m, events = ev)
  })
  current <- load_calendar_json(out_path)
  cov <- read_coverage(cov_path, root)
  release_urls <- read_release_urls(urls_path)
  body <- assemble_calendar(snaps, current, cov, release_urls)

  build_id <- sprintf("build-%s-%s", utc_compact(), substr(body$content_hash, 1, 4))
  bdir <- file.path(cal, "work", "builds", build_id)
  tmp <- file.path(dirname(out_path), paste0(".calendar.json.tmp-", Sys.getpid()))
  on.exit(unlink(tmp), add = TRUE)
  write_calendar_json(body, tmp)
  errs <- validate_built(tmp, root, nrow(body$events))
  if (length(errs)) stop("Built calendar failed validation; last good calendar kept: ", paste(errs, collapse = "; "))

  dir.create(bdir, recursive = TRUE)   # only successful builds leave a record
  file.copy(tmp, file.path(bdir, "calendar.json"))
  jsonlite::write_json(list(build_id = build_id, built_at = utc_now(), content_hash = body$content_hash, snapshots = ids,
                            accepted_review = accept_review, coverage_sha256 = sha256_file(cov_path),
                            release_urls_sha256 = if (file.exists(urls_path)) sha256_file(urls_path) else NA_character_,
                            event_count = nrow(body$events),
                            covered_events = sum(body$events$covered)),
                       file.path(bdir, "build.json"), auto_unbox = TRUE, pretty = TRUE)
  # Same content as a script file so pages also work when opened directly from disk (fetch is blocked on file://).
  js_path <- sub("\\.json$", ".js", out_path); js_tmp <- paste0(tmp, ".js")
  writeLines(c("window.CALENDAR_DATA = ", readLines(tmp, warn = FALSE), ";"), js_tmp)
  if (!file.rename(js_tmp, js_path)) stop("Could not write calendar.js; last good calendar kept")
  if (!file.rename(tmp, out_path)) stop("Could not move the built calendar into place; last good calendar kept")
  cat(sprintf("Built %s\n  events: %d (covered here: %d)\n  content hash: %s\n  written: %s\n", build_id, nrow(body$events),
              sum(body$events$covered), body$content_hash, out_path))
  for (a in names(body$agencies)) cat(sprintf("  %s retrieved: %s\n", a, paste(names(body$agencies[[a]]$retrieved_at), unlist(body$agencies[[a]]$retrieved_at), sep = "=", collapse = ", ")))
}

res <- tryCatch(run(), error = function(e) { cat("BUILD FAILED:", conditionMessage(e), "\n"); NULL })
if (is.null(res)) quit(status = 1)
