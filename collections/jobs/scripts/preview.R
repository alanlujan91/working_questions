#!/usr/bin/env Rscript
# OFFLINE. Assembles a local draft page from a build + an editable edition file.
# Usage: Rscript collections/jobs/scripts/preview.R --build-id <build-id> [--edition collections/jobs/work/editions/<release-id>.yml] [--out <dir>] [--home-url <relative-url>]
# --home-url overrides the masthead destination (defaults to the relative path to the homepage).
# With no --edition, a draft edition file is generated (all built charts, registry order).
# Editing titles/order in the edition file and re-running needs NO new data pull.

root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) { p <- dirname(d); if (p == d) stop("Project root not found"); d <- p }; d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); source(file.path(root, "collections/jobs/R/registry.R")); source(file.path(root, "collections/_shared/R/story.R")); source(file.path(root, "collections/jobs/R/hooks.R"))   # hooks.R: jobs_credit
a <- commandArgs(trailingOnly = TRUE)
getarg <- function(k) { i <- which(a == k); if (length(i)) a[i + 1] else NULL }
build_id <- getarg("--build-id"); if (is.null(build_id)) stop("--build-id is required")
bdir <- file.path(root, "collections/jobs/work/builds", build_id); if (!dir.exists(bdir)) stop("Build not found: ", build_id)
bm <- jsonlite::fromJSON(file.path(bdir, "manifest.json"), simplifyVector = FALSE)
cfg <- yaml::read_yaml(file.path(root, "collections/jobs/config.yml")); reg <- load_registry(root, "jobs")

esc <- function(x) { x <- gsub("&", "&amp;", x, fixed = TRUE); x <- gsub("<", "&lt;", x, fixed = TRUE); gsub(">", "&gt;", x, fixed = TRUE) }
esc_attr <- function(x) gsub("'", "&#39;", gsub('"', "&quot;", esc(x), fixed = TRUE), fixed = TRUE)
home_url <- getarg("--home-url")
built <- names(Filter(\(r) identical(r$status, "built"), bm$results))

ed_path <- getarg("--edition")
if (is.null(ed_path)) {
  rel <- paste0("jobs-draft-", sub("^build-", "", build_id))
  ed_path <- file.path(root, "collections/jobs/work/editions", paste0(rel, ".yml"))
  ed <- list(release_id = rel, status = "draft", build_id = build_id, run_id = bm$run_id,
    page_title = "Jobs report briefing", assessment = "", findings = list(),
    charts = lapply(built, \(id) list(id = id)))
  dir.create(dirname(ed_path), recursive = TRUE, showWarnings = FALSE); yaml::write_yaml(ed, ed_path); cat("Draft edition written:", ed_path, "\n")
} else { ed_path <- normalizePath(ed_path); ed <- yaml::read_yaml(ed_path) }
if (!identical(ed$build_id, build_id)) stop("Edition references build ", ed$build_id, ", not ", build_id)

out <- getarg("--out") %||% file.path(root, "collections/jobs/work/preview"); out <- normalizePath(out, mustWork = FALSE); dir.create(file.path(out, "assets"), recursive = TRUE, showWarnings = FALSE)
if (is.null(home_url) || !nzchar(home_url)) home_url <- fs::path_rel(file.path(root, "public", "index.html"), start = out)
for (f in c("working-questions.svg", "png-export.js", "renderer.js", "chartbook.js", "theme.css", "style.css", list.files(file.path(root, "public/site/vendor"), pattern = "\\.js$")))
  file.copy(file.path(root, "public/site", if (grepl("\\.js$", f) && !f %in% c("png-export.js", "renderer.js", "chartbook.js")) "vendor" else "", f), file.path(out, "assets", f), overwrite = TRUE)

load_spec <- function(id) jsonlite::fromJSON(file.path(bdir, "charts", id, "spec.json"), simplifyVector = FALSE)
cards <- character(); specs <- list()
for (item in ed$charts) {
  id <- item$id; res <- bm$results[[id]]
  if (is.null(res) || !identical(res$status, "built")) {
    cards <- c(cards, sprintf('<section class="chart-card pending"><h2>%s<span class="status">%s</span></h2><p>%s</p></section>',
      esc(reg[[id]]$title_neutral %||% id), toupper(res$status %||% "unknown"), esc(res$reason %||% "Not built in this run."))); next }
  sp <- load_spec(id)
  sp$caption <- jobs_credit(reg[[id]], sp$caption)
  # Release headline (Mike's editorial title) replaces the title; the neutral chart title moves into the
  # subtitle. Applied at preview time to the spec copy, so the page and the PNG download agree and no
  # data pull or rebuild is needed to change a headline.
  sp <- apply_edition_item(sp, item)
  tag <- if (!is.null(item$headline) && identical(item$headline_status %||% "proposed", "proposed"))
    '<span class="status">PROPOSED HEADLINE</span>' else ""
  specs[[id]] <- sp
  cards <- c(cards, sprintf('<section class="chart-card" id="c-%s"><h2>%s%s</h2><p class="sub">%s</p><div class="mount" data-id="%s"></div><p class="cap">%s</p></section>',
    id, esc(sp$title), tag, esc(sp$subtitle), id, esc(sp$caption)))
}
run_note <- bm$run_note
banner <- if (identical(ed$status, "draft")) sprintf('<div class="banner rehearsal">DRAFT preview, not reviewed or published.%s</div>',
  if (!is.null(run_note) && grepl("REHEARSAL", run_note)) " Built from a REHEARSAL run, not a release vintage." else "") else ""
findings <- if (length(ed$findings)) paste0("<ul class='findings'>", paste0("<li>", esc(unlist(ed$findings)), "</li>", collapse = ""), "</ul>") else ""
assess <- if (nzchar(ed$assessment %||% "")) sprintf("<p class='assessment'>%s</p>", esc(ed$assessment)) else
  "<p class='assessment draft'>Assessment not written yet. Charts below are neutral proposals pending review.</p>"
json <- jsonlite::toJSON(specs, auto_unbox = TRUE, null = "null", na = "null", digits = NA)
json <- gsub("</", "<\\/", json, fixed = TRUE)   # never let data close the script tag

# Cache-busting: stamp every asset URL with a short content hash, so a browser that cached an older renderer.js or style.css
# (e.g. from a previous release) always fetches the current file.
stamp_assets <- function(html) {
  for (f in list.files(file.path(out, "assets"))) {
    h <- substr(sha256_file(file.path(out, "assets", f)), 1, 10)
    html <- gsub(paste0('assets/', f, '"'), paste0('assets/', f, '?v=', h, '"'), html, fixed = TRUE)
  }
  html
}
page <- function(title, body, extra_js = "") stamp_assets(sprintf('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>%s</title><link rel="stylesheet" href="assets/theme.css"><link rel="stylesheet" href="assets/style.css"></head><body>%s<header class="site"><div class="wrap"><a class="brand" href="%s"><img class="wordmark" src="assets/working-questions.svg" width="1300" height="184" alt="Working Questions home"></a><nav><a href="index.html">Latest briefing</a></nav></div></header><main class="wrap">%s</main><footer class="site"><div class="wrap">Data: BLS. Run <code>%s</code> (reference %s). Build <code>%s</code>. Edition %s (%s).</div></footer><script src="assets/d3-7.9.0.min.js"></script><script src="assets/plot-0.6.16.umd.min.js"></script><script src="assets/png-export.js"></script><script src="assets/renderer.js"></script>%s</body></html>',
  esc(title), banner, esc_attr(home_url), body, bm$run_id, "see manifest", build_id, esc(ed$release_id), esc(ed$status), extra_js))
mount_js <- sprintf('<script id="specs" type="application/json">%s</script><script>(function(){var S=JSON.parse(document.getElementById("specs").textContent);document.querySelectorAll(".mount").forEach(function(m){var s=S[m.dataset.id];if(s)JobsChart.render(m,s)})})()</script>', json)
writeLines(page(ed$page_title, sprintf("<h1>%s</h1><p class='dateline'>Release %s. Draft edition; data reference from run %s.</p>%s%s%s", esc(ed$page_title), esc(ed$release_id), esc(bm$run_id), assess, findings, paste0(paste(cards, collapse = "\n"), '<p class="all-graphics-link"><a href="library.html">All graphics</a></p>')), mount_js), file.path(out, "index.html"))

source(file.path(root, "collections/_shared/R/chartbook.R"))
run <- jsonlite::fromJSON(file.path(root, "collections/jobs/data/runs", bm$run_id, "manifest.json"))
body <- chartbook_body(root, bm, reg, run$reference_month, "jobs")
chart_js <- '<script>const specs = JSON.parse(document.getElementById("specs").textContent); document.querySelectorAll(".mount").forEach(m => JobsChart.render(m, specs[m.dataset.occ]));</script>'
writeLines(page("All graphics", body, paste0(chart_js, '<script src="assets/chartbook.js"></script>')), file.path(out, "library.html"))
cat("Chartbook written:", file.path(out, "library.html"), "\n")
