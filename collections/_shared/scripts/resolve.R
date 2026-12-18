#!/usr/bin/env Rscript
# OFFLINE batch resolver for the editor, for every collection. Reads a request, writes effective specs.
# Never fetches, recalculates or edits a build.
# Usage: Rscript collections/_shared/scripts/resolve.R --collection <name> --request <request.json> --out <result.json>
# request: {"build_id": "...", "edition": "<path or null>", "placements": [{"occurrence": "o1", "chart_id": "...", "window": "12m"|null}],
#           "library": true|false, "chartbook": true|false}     (library=true also lists every registered chart with its status)
# result:  {"build_id","run_id","built_at","edition_id","edition_status","rehearsal","results":{occurrence:{status,reason,window_ok,window_reason,windows,spec}},"library":[...]}
# Collection differences live in collections/<name>/R/hooks.R (optional resolve_hook / library_hook) and in the build manifest.
# Title and window resolution is collections/_shared/R/story.R.

root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found"); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); source(file.path(root, "collections/_shared/R/story.R"))
a <- commandArgs(trailingOnly = TRUE)
getarg <- function(k) { i <- which(a == k); if (length(i)) a[i + 1] else NULL }
collection <- getarg("--collection") %||% stop("--collection required")
if (!grepl("^[a-z0-9][a-z0-9_-]*$", collection) || !dir.exists(file.path(root, "collections", collection))) stop("Unknown collection: ", collection)   # never build a path from free text
req <- jsonlite::fromJSON(getarg("--request") %||% stop("--request required"), simplifyVector = FALSE)
build_id <- req$build_id
if (!grepl("^build-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}$", build_id %||% "")) stop("Invalid build id")   # never build a path from free text
# The build lives under work/builds unless the caller passes its directory (a frozen edition keeps its build elsewhere).
# Either way the manifest must name this build id, so a path can never stand in for a different build.
bdir <- if (!is.null(req$build_dir) && nzchar(req$build_dir)) normalizePath(req$build_dir, mustWork = FALSE) else file.path(root, "collections", collection, "work/builds", build_id)
if (!file.exists(file.path(bdir, "manifest.json"))) stop("Build not found: ", build_id)
bm <- jsonlite::fromJSON(file.path(bdir, "manifest.json"), simplifyVector = FALSE); reg <- load_registry(root, collection)
if (!identical(bm$build_id, build_id)) stop("Build directory holds ", bm$build_id, ", not ", build_id)
hooks <- load_hooks(root, collection)

ed <- NULL
if (!is.null(req$edition) && nzchar(req$edition)) {
  ed <- yaml::read_yaml(req$edition)
  if (!identical(ed$build_id, build_id)) stop("Edition references build ", ed$build_id, ", not ", build_id)   # preserved ID check
}
items <- setNames(ed$charts %||% list(), vapply(ed$charts %||% list(), \(x) x$id, character(1)))

spec_cache <- new.env(parent = emptyenv())
load_spec <- function(id) {
  if (!exists(id, envir = spec_cache, inherits = FALSE)) {
    assign(id, jsonlite::fromJSON(file.path(bdir, "charts", id, "spec.json"), simplifyVector = FALSE), envir = spec_cache)
  }
  get(id, envir = spec_cache, inherits = FALSE)
}

resolve_one <- function(id, window) {
  res <- bm$results[[id]]
  if (is.null(id) || is.null(reg[[id]]) && is.null(res))
    return(list(status = "unknown", reason = "Chart ID is not in the registry or this build."))
  if (is.null(res)) return(list(status = "absent", reason = "Not in this build.", title = reg[[id]]$title_neutral))
  if (!identical(res$status, "built")) return(list(status = res$status, reason = res$reason %||% "Not built in this run.", title = reg[[id]]$title_neutral %||% id))
  sp_orig <- load_spec(id)
  sp <- sp_orig
  if (!is.null(hooks$resolve)) sp <- hooks$resolve(sp, reg[[id]])
  item <- items[[id]]
  sp <- apply_edition_item(sp, item)
  w <- apply_window(sp, window)
  sp_new <- w$spec
  out <- list(status = "built", reason = NULL, title = sp_new$title, window_ok = w$ok, window_reason = w$reason,
              windows = lapply(sp_new$windows %||% list(), \(x) list(id = x$id, label = x$label)),
              default_window = sp_new$default_window,
              headline_status = if (!is.null(item$headline)) (item$headline_status %||% "proposed") else NULL)
  if (isTRUE(req$patch_only)) {
    patch <- setNames(list(), character(0))
    for (k in names(sp_new)) {
      if (!(k %in% names(sp_orig)) || !identical(sp_orig[[k]], sp_new[[k]])) {
        patch[k] <- list(sp_new[[k]])
      }
    }
    drop <- setdiff(names(sp_orig), names(sp_new))
    out$chart_id <- id
    out$spec_patch <- patch
    out$spec_drop <- as.list(drop)
  } else {
    out$spec <- sp_new
  }
  out
}
results <- list()
for (p in req$placements %||% list()) results[[p$occurrence]] <- resolve_one(p$chart_id, p$window)
lib <- NULL
if (isTRUE(req$library)) lib <- lapply(names(reg), function(id) { r <- bm$results[[id]]; ch <- reg[[id]]
  sp <- if (!is.null(r) && identical(r$status, "built")) jsonlite::fromJSON(file.path(bdir, "charts", id, "spec.json"), simplifyVector = FALSE) else NULL
  list(id = id, title = ch$title_neutral, topics = as.list(unlist(ch$topics)), tier = ch$tier, status = r$status %||% "absent",
       reason = r$reason %||% ch$hold_reason, windows = lapply(sp$windows %||% list(), \(x) list(id = x$id, label = x$label)),
       latest_observation = r$summary$latest_observation) })
out <- list(build_id = build_id, run_id = bm$run_id, built_at = bm$built_at, run_status = bm$run_status, run_note = bm$run_note,
  edition_id = ed$release_id, edition_status = ed$status, rehearsal = isTRUE(bm$rehearsal), results = results, library = lib)
if (isTRUE(req$chartbook)) {
  source(file.path(root, "collections/_shared/R/chartbook.R"))
  # Reference month: the build manifest when it records one, otherwise the run manifest (older jobs builds lack the field).
  ref_month <- bm$reference_month %||% req$reference_month %||%
    jsonlite::fromJSON(file.path(root, "collections", collection, "data/runs", bm$run_id, "manifest.json"))$reference_month
  out$chartbook <- chartbook_body(root, bm, reg, ref_month, collection, bdir)
}
tmp <- paste0(getarg("--out"), ".tmp"); writeLines(jsonlite::toJSON(out, auto_unbox = TRUE, null = "null", na = "null", digits = NA), tmp)
invisible(file.rename(tmp, getarg("--out")))
