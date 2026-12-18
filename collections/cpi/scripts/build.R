#!/usr/bin/env Rscript
# OFFLINE. Builds every eligible figure plus the private review from ONE saved run into a new immutable build under
# collections/cpi/work/builds/<build-id>/. Never touches the network (raw files are replayed, not re-downloaded).
# Usage: Rscript collections/cpi/scripts/build.R --run-id <run-id> [--charts id1,id2]

suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(readr) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found"); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); for (f in c("snapshot", "calc", "charts", "checks", "review", "review_html")) source(file.path(root, "collections/cpi/R", paste0(f, ".R")))
`%||%` <- function(a, b) if (is.null(a)) b else a

a <- commandArgs(trailingOnly = TRUE); getarg <- function(k) { i <- which(a == k); if (length(i)) a[i + 1] else NULL }
run_id <- getarg("--run-id") %||% stop("--run-id is required")
t0 <- Sys.time()
run_dir <- file.path(root, "collections/cpi/data/runs", run_id)
if (!dir.exists(run_dir)) stop("Run not found: ", run_id)
bad <- verify_run_hashes(run_dir); if (length(bad)) stop("Run integrity check FAILED for: ", paste(bad, collapse = ", "))
cfg <- yaml::read_yaml(file.path(root, "collections/cpi/config.yml")); run <- load_run(root, run_id); man <- run$manifest; cpi <- run$cpi
ref <- as.Date(paste0(man$reference_month, "-01"))
reg <- load_registry(root, "cpi")
if (!is.null(getarg("--charts"))) { w <- strsplit(getarg("--charts"), ",")[[1]]; if (length(setdiff(w, names(reg)))) stop("Unknown chart(s): ", paste(setdiff(w, names(reg)), collapse = ", ")); reg <- reg[w] }

present <- setNames(vapply(man$inputs, \(x) isTRUE(x$present), logical(1)), vapply(man$inputs, \(x) x$input, ""))
need_map <- c(index = "index_sa", index_nsa = "index_nsa", weight = "weight_1m", effect = "effect_1m_sa")
ctx <- make_context(cpi, cfg, root, ref, run$wages)

build_id <- new_id("build"); bdir <- file.path(root, "collections/cpi/work/builds", build_id); create_immutable_dir(bdir)
ok <- FALSE; on.exit(if (!ok && dir.exists(bdir)) { Sys.chmod(bdir, "0755"); unlink(bdir, recursive = TRUE) }, add = TRUE)   # a failed build leaves nothing behind
results <- list(); series_map <- list()
for (id in names(reg)) {
  ch <- reg[[id]]
  if (!identical(ch$status, "migrated")) { results[[id]] <- list(status = "held", reason = ch$hold_reason %||% "not migrated"); next }
  stale <- unlist(ch$needs)[!present[need_map[unlist(ch$needs)]]]
  if (length(stale)) { results[[id]] <- list(status = "pending", reason = paste0("input not current in this run: ", paste(need_map[stale], collapse = ", "), " lacks the reference month ", man$reference_month, ".")); next }
  out <- tryCatch(BUILDERS[[ch$calc]](ctx, ch), error = function(e) conditionMessage(e))
  if (is.character(out)) { results[[id]] <- list(status = "pending", reason = out); next }
  tx <- check_chart_text(out$spec, cfg$display$byline); if (length(tx)) stop("Chart text standard violated in ", id, ": ", paste(tx, collapse = "; "), call. = FALSE)
  cdir <- file.path(bdir, "charts", id); dir.create(cdir, recursive = TRUE)
  write_json_pretty(out$spec, file.path(cdir, "spec.json")); write.csv(out$csv, file.path(cdir, "data.csv"), row.names = FALSE)
  sm <- series_for_chart(ctx, ch); series_map[[id]] <- sm
  write_json_pretty(list(id = id, calc = ch$calc, params = ch$params, seasonal = ch$seasonal, basket = ch$basket, denominator = ch$denominator, horizon = ch$horizon,
    weight_column = ch$weight_column, source = ch$source, series = sm$series_id, items_unmatched = sm$unmatched, run_id = run_id, summary = out$summary), file.path(cdir, "metadata.json"))
  results[[id]] <- list(status = "built", summary = out$summary)
}

# ---- private review ----------------------------------------------------------------------------------------------------------------------
raw_dir <- file.path(run_dir, CPI_RAW_FILES)
se <- tryCatch(suppressMessages(with_bls_replay(raw_dir, function() tidyusmacro::getCPIAspects("offline", aspect_type = c("M1", "MC")))), error = function(e) NULL)
recon <- reconcile_tables(cpi, raw_dir, ref, se)
review <- list(reference_month = man$reference_month, run_id = run_id, rehearsal = isTRUE(man$rehearsal), retrieved_utc = man$retrieved_utc, run_status = man$status,
  headline = headline_table(cpi, ref, cfg$known_gaps$index_months), inputs = man$inputs, interpolation = man$interpolation, compare = compare_runs(root, cpi, run_id, ref),
  reconciliation = list(status = recon$status, reason = recon$reason, summary = recon$summary, mismatches = recon$mismatches, unmatched_t6 = recon$unmatched_t6, unmatched_t7 = recon$unmatched_t7, coverage = recon$coverage),
  all_items_relative_importance = { x <- cpi$weight[cpi$item_code == "SA0" & cpi$seasonal == "S" & cpi$area_code == "0000" & !is.na(cpi$date) & cpi$date == ref]; x[1] },
  figures = lapply(results, \(r) r[c("status", "reason")]))
review$all_items_ri_ok <- isTRUE(all.equal(review$all_items_relative_importance, 100))
eff <- effects_table(cpi, ref)
write_json_pretty(review, file.path(bdir, "review.json")); write.csv(eff, file.path(bdir, "review_effects.csv"), row.names = FALSE)
if (!is.null(recon$mismatches)) write.csv(recon$mismatches, file.path(bdir, "review_mismatches.csv"), row.names = FALSE)
writeLines(review_html(review, eff, results, reg, build_id), file.path(bdir, "review.html"))

manifest <- list(build_id = build_id, run_id = run_id, reference_month = man$reference_month, built_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  run_status = man$status, rehearsal = isTRUE(man$rehearsal), run_note = man$note, retrieved_utc = man$retrieved_utc, r_version = R.version.string,
  packages = as.list(vapply(c("dplyr", "tidyr", "jsonlite", "yaml", "tidyusmacro"), \(p) as.character(packageVersion(p)), character(1))),
  code_sha256 = as.list({ fs <- c(list.files(file.path(root, "collections/cpi/R"), full.names = TRUE), list.files(file.path(root, "collections/cpi/charts"), full.names = TRUE), list.files(file.path(root, "collections/cpi/support"), full.names = TRUE), file.path(root, "collections/cpi/briefing_default.yml"), file.path(root, "collections/cpi/config.yml"), file.path(root, "public/site/renderer.js"))
    h <- vapply(fs, sha256_file, ""); names(h) <- sub(paste0(root, "/"), "", fs, fixed = TRUE); h }),
  results = results, build_seconds = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1))
write_json_pretty(manifest, file.path(bdir, "manifest.json"))
hashes <- vapply(list.files(bdir, recursive = TRUE), \(p) sha256_file(file.path(bdir, p)), ""); writeLines(paste(hashes, names(hashes)), file.path(bdir, "SHA256SUMS")); lock_dir(bdir); ok <- TRUE
nb <- sum(vapply(results, \(r) r$status == "built", TRUE))
cat(sprintf("Build: %s\nRun: %s (reference %s%s)\nBuilt: %d  pending: %d  held: %d\nReconciliation: %s\nReview: %s\nNext: collections/cpi/scripts/preview.sh   (writes collections/cpi/work/preview/index.html and library.html from the newest build)\n",
  build_id, run_id, man$reference_month, if (isTRUE(man$rehearsal)) ", REHEARSAL" else "", nb, sum(vapply(results, \(r) r$status == "pending", TRUE)), sum(vapply(results, \(r) r$status == "held", TRUE)),
  recon$status, file.path(bdir, "review.html")))
for (id in names(results)) if (results[[id]]$status != "built") cat(sprintf("  %s: %s (%s)\n", id, toupper(results[[id]]$status), results[[id]]$reason))
