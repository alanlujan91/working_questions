#!/usr/bin/env Rscript
# OFFLINE. Builds every eligible figure from ONE saved run into a new immutable build under collections/productivity/work/builds/<build-id>/.
# The run manifest says which BLS estimate (preliminary or revised) it holds; captions name it.
# Never touches the network. Usage: Rscript collections/productivity/scripts/build.R --run-id <run-id> [--charts id1,id2]
# Also writes report.md.

suppressPackageStartupMessages({ library(dplyr); library(tidyr) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found"); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); for (f in c("bls_api", "snapshot", "checks", "calc", "charts")) source(file.path(root, "collections/productivity/R", paste0(f, ".R")))

a <- commandArgs(trailingOnly = TRUE); getarg <- function(k) { i <- which(a == k); if (length(i)) a[i + 1] else NULL }
run_id <- getarg("--run-id") %||% stop("--run-id is required")
t0 <- Sys.time()
run_dir <- file.path(root, "collections/productivity/data/runs", run_id)
if (!dir.exists(run_dir)) stop("Run not found: ", run_id)
bad <- verify_run_hashes(run_dir); if (length(bad)) stop("Run integrity check FAILED for: ", paste(bad, collapse = ", "))
cfg <- yaml::read_yaml(file.path(root, "collections/productivity/config.yml")); run <- load_run(root, run_id); man <- run$manifest
ref <- as.Date(paste0(man$reference_month, "-01"))
reg <- load_registry(root, "productivity")
if (!is.null(getarg("--charts"))) { w <- strsplit(getarg("--charts"), ",")[[1]]; if (length(setdiff(w, names(reg)))) stop("Unknown chart(s): ", paste(setdiff(w, names(reg)), collapse = ", ")); reg <- reg[w] }

# Resolves every pinned series and stops the build on a structural problem: a duplicate period, an unparseable value, or a quarter (month,
# for average hourly earnings) missing outside config.yml known_gaps (calc.R::make_context). The run's raw responses must reproduce the saved table.
if (!same_series(run$long, replay_raw(run_dir))) stop("The saved series table does not match a replay of the run's raw API responses.")
ctx <- make_context(run$long, cfg, root, ref, estimate = man$estimate %||% NA_character_)

build_id <- new_id("build"); bdir <- file.path(root, "collections/productivity/work/builds", build_id); create_immutable_dir(bdir)
ok <- FALSE; on.exit(if (!ok && dir.exists(bdir)) { Sys.chmod(bdir, "0755"); unlink(bdir, recursive = TRUE) }, add = TRUE)   # a failed build leaves nothing behind
results <- list()
for (id in names(reg)) {
  ch <- reg[[id]]
  if (!identical(ch$status, "migrated")) { results[[id]] <- list(status = "held", reason = ch$hold_reason %||% "not migrated"); next }
  if (is.null(BUILDERS[[ch$calc]])) stop("No builder for calc '", ch$calc, "' (", id, ")")
  out <- tryCatch(BUILDERS[[ch$calc]](ctx, ch), error = function(e) conditionMessage(e))
  if (is.character(out)) { results[[id]] <- list(status = "pending", reason = out); next }
  tx <- check_chart_text(out$spec, cfg$display$byline, caption_lines = ch$caption_lines %||% 1); if (length(tx)) stop("Chart text standard violated in ", id, ": ", paste(tx, collapse = "; "), call. = FALSE)
  cdir <- file.path(bdir, "charts", id); dir.create(cdir, recursive = TRUE)
  write_json_pretty(out$spec, file.path(cdir, "spec.json")); write.csv(out$csv, file.path(cdir, "data.csv"), row.names = FALSE)
  write_json_pretty(list(id = id, calc = ch$calc, params = ch$params, seasonal = ch$seasonal, units = ch$units, basket = ch$basket, denominator = ch$denominator,
    horizon = ch$horizon, source = ch$source, series = as.list(series_for_chart(ctx, ch)), run_id = run_id, summary = out$summary), file.path(cdir, "metadata.json"))
  results[[id]] <- list(status = "built", summary = out$summary)
}

manifest <- list(build_id = build_id, run_id = run_id, reference_month = man$reference_month, built_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  run_status = man$status, rehearsal = isTRUE(man$rehearsal), run_note = man$note, retrieved_utc = man$retrieved_utc, r_version = R.version.string,
  packages = as.list(vapply(c("dplyr", "tidyr", "jsonlite", "yaml"), \(p) as.character(packageVersion(p)), character(1))),
  code_sha256 = as.list({ fs <- c(list.files(file.path(root, "collections/productivity/R"), full.names = TRUE), list.files(file.path(root, "collections/productivity/charts"), full.names = TRUE),
      file.path(root, "collections/productivity/config.yml"), file.path(root, "public/site/renderer.js"))
    h <- vapply(fs, sha256_file, ""); names(h) <- sub(paste0(root, "/"), "", fs, fixed = TRUE); h }),
  reference_quarter = quarter_label(ref), estimate = man$estimate, results = results, build_seconds = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1))
write_json_pretty(manifest, file.path(bdir, "manifest.json"))

rep <- c(sprintf("# Build %s", build_id), sprintf("Run: %s (reference %s, status %s%s)", run_id, man$reference_month, man$status, if (isTRUE(man$rehearsal)) ", REHEARSAL" else ""),
  if (!is.null(man$note)) paste("Note:", man$note), paste0("Reference quarter: ", quarter_label(ref), " (", man$estimate %||% "estimate not recorded", ")."), "")
for (id in names(results)) { r <- results[[id]]
  rep <- c(rep, if (r$status == "built") sprintf("- %s: built. %s", id, paste(names(r$summary), vapply(r$summary, \(x) paste(unlist(x), collapse = "/"), ""), sep = "=", collapse = ", "))
                else sprintf("- %s: %s (%s)", id, toupper(r$status), r$reason)) }
writeLines(rep, file.path(bdir, "report.md"))
hashes <- vapply(list.files(bdir, recursive = TRUE), \(p) sha256_file(file.path(bdir, p)), ""); writeLines(paste(hashes, names(hashes)), file.path(bdir, "SHA256SUMS")); lock_dir(bdir); ok <- TRUE
cat(sprintf("Build: %s\nRun: %s (reference %s%s)\nBuilt: %d  pending: %d  held: %d\nReport: %s\nNext: collections/productivity/scripts/preview.sh   (writes collections/productivity/work/preview/index.html and library.html from the newest build)\n",
  build_id, run_id, man$reference_month, if (isTRUE(man$rehearsal)) ", REHEARSAL" else "", sum(vapply(results, \(r) r$status == "built", TRUE)),
  sum(vapply(results, \(r) r$status == "pending", TRUE)), sum(vapply(results, \(r) r$status == "held", TRUE)), file.path(bdir, "report.md")))
for (id in names(results)) if (results[[id]]$status == "pending") cat(sprintf("  %s: PENDING (%s)\n", id, results[[id]]$reason))
