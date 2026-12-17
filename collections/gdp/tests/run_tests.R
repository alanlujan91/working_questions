#!/usr/bin/env Rscript
# GDP rules that must hold every quarter, and parity with the source folder. Offline. Run: Rscript collections/gdp/tests/run_tests.R
# Parity has two layers:
#   1. FIXTURES: the numbers in collections/gdp/INVENTORY.md, computed by the Head of Macro from the source's own statements on the BEA
#      vintage retrieved 2026-10-29 (nipadataQ.txt md5 ff9fc1be...). Asserted on any saved run holding those bytes, else on the read-only
#      reference vintage in the BEA-PCE-Inflation-Analysis repo when it is present.
#   2. ORIGINAL CODE: the assignments of the verbatim scripts under support/legacy_snapshot/ (01, 02, 03) are evaluated on getNIPAFiles()
#      output built from a saved run's raw files and compared with this collection's functions.
suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(readr); library(testthat) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)]); d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) d <- dirname(d); d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); for (f in c("snapshot", "calc", "charts", "checks")) source(file.path(root, "collections/gdp/R", paste0(f, ".R")))
cfg <- yaml::read_yaml(file.path(root, "collections/gdp/config.yml")); reg <- load_registry(root, "gdp")
FIXTURE_MD5 <- "ff9fc1be6bc7b4151c6d65a6c016ce96"   # nipadataQ.txt of the vintage the INVENTORY.md fixtures were computed from
REF_VINTAGE <- file.path(dirname(root), "BEA-PCE-Inflation-Analysis/data/gdp_pce_20261029T214305Z")
snap <- file.path(root, "collections/gdp/support/legacy_snapshot")
TABLE_IDS <- unlist(cfg$tables, use.names = FALSE)

# ---- synthetic tables ------------------------------------------------------------------------------------------------------
quarters <- seq(as.Date("2021-03-01"), as.Date("2026-09-01"), by = "3 months")
mk <- function(s, values, dates = quarters) tibble(TableId = s$table, LineNo = as.integer(s$line), SeriesCode = s$code, SeriesLabel = s$label, MetricName = s$metric,
  DefaultScale = 0, Period = sprintf("%sQ%d", format(dates, "%Y"), as.integer(format(dates, "%m")) / 3), date = dates, Value = values)
synth <- function() {
  out <- list(); n <- length(quarters)
  for (k in names(cfg$series$growth)) out[[length(out) + 1]] <- mk(cfg$series$growth[[k]], round(2 + sin(seq_len(n) / 3) + if (k == "gdp") 0 else 0.5, 1))
  for (k in names(cfg$series$levels)) out[[length(out) + 1]] <- mk(cfg$series$levels[[k]], 100 * 1.005^seq_len(n) * if (k == "gdp") 1000 else 1)
  for (i in seq_along(cfg$series$contributions)) out[[length(out) + 1]] <- mk(cfg$series$contributions[[i]], round(cos(seq_len(n) / (2 + i)), 2))
  bind_rows(out)
}
tabs0 <- synth(); EST <- "advance"; ctx0 <- make_context(tabs0, cfg, root, as.Date("2026-09-01"), EST)

test_that("quarters are dated by their last month and named in words", {
  expect_equal(quarter_label(as.Date(c("2026-03-01", "2026-06-01", "2026-09-01", "2026-12-01"))), c("2026 Q1", "2026 Q2", "2026 Q3", "2026 Q4"))
  expect_true(all(is_quarter_end(quarters))); expect_false(is_quarter_end(as.Date("2026-08-01")))
  expect_equal(estimate_label("advance"), "advance estimate"); expect_equal(estimate_label("third"), "third estimate")
  expect_error(make_context(tabs0, cfg, root, as.Date("2026-08-01"), EST), "last month of a quarter")
  expect_error(make_context(tabs0, cfg, root, as.Date("2026-09-01"), "preliminary"), "estimate must be one of")
})

test_that("a skipped quarter stops the build: positional lags must be calendar lags, three months apart", {
  expect_silent(assert_contiguous(quarters, "x"))
  expect_error(assert_contiguous(quarters[-9], "x"), "not contiguous"); expect_error(assert_contiguous(quarters[-9], "x"), "2023 Q")
  expect_error(assert_contiguous(c(quarters[1:3], quarters[3]), "x"), "not strictly increasing")
  expect_error(assert_contiguous(seq(as.Date("2024-01-01"), by = "month", length.out = 6), "x"), "not a quarter-end")      # a monthly series is not a quarterly one
  s <- cfg$series$levels$gdp; gap <- tabs0[!(tabs0$SeriesCode == s$code & tabs0$date == as.Date("2024-06-01")), ]
  expect_error(make_context(gap, cfg, root, as.Date("2026-09-01"), EST), "not contiguous")
})

test_that("series are selected by table, code and line; a renamed, re-metriced, moved or missing line fails loudly", {
  s <- cfg$series$growth$final_sales
  dup <- bind_rows(tabs0, mk(list(table = s$table, line = 99, code = "ZZZZZZ", label = s$label, metric = s$metric), rep(1, length(quarters))))     # same label on another line
  expect_equal(pick_series(dup, s), pick_series(tabs0, s))
  same_code_elsewhere <- tabs0[tabs0$SeriesCode == s$code, ]; same_code_elsewhere$TableId <- "T10403"; same_code_elsewhere$LineNo <- 8L     # the code on another table is not this series
  expect_equal(pick_series(bind_rows(tabs0, same_code_elsewhere), s), pick_series(tabs0, s))
  ren <- tabs0; ren$SeriesLabel[ren$SeriesCode == s$code] <- "Final sales (renamed)"; expect_error(pick_series(ren, s), "has label")
  met <- tabs0; met$MetricName[met$SeriesCode == s$code] <- "Chained Dollars"; expect_error(pick_series(met, s), "has metric")
  expect_error(pick_series(tabs0[tabs0$SeriesCode != s$code, ], s), "is not on line 8")
  na <- tabs0; na$Value[na$SeriesCode == s$code & na$date == quarters[5]] <- NA; expect_error(pick_series(na, s), "missing values")
})

test_that("baselines compound BEA's published rates over whole calendar years, and a partial year is an error", {
  d <- data.frame(date = quarters, value = round(2 + sin(seq_along(quarters) / 3), 1))
  b <- function(y) { w <- d[format(d$date, "%Y") %in% y, ]; prod((1 + w$value / 100)^(1 / 4))^(1 / length(y)) - 1 }
  expect_equal(baseline_cagr(d, c(2023, 2024), "x"), b(c(2023, 2024))); expect_equal(baseline_cagr(d, 2025, "x"), b(2025))
  expect_equal(baseline_cagr(data.frame(date = quarters[1:12], value = 2), 2023, "x"), 0.02, tolerance = 1e-12)       # four quarters at a 2% annual rate compound to 2%
  expect_error(baseline_cagr(d[d$date <= as.Date("2025-06-01"), ], 2025, "x"), "incomplete")
  expect_error(baseline_cagr(d[d$date != as.Date("2023-12-01"), ], c(2023, 2024), "x"), "incomplete")
})

test_that("four-quarter growth is value / lag(value, 4) - 1 on a contiguous series", {
  d <- data.frame(date = quarters, value = 100 * 1.005^seq_along(quarters)); y <- yoy_change(d)
  expect_true(all(is.na(y$yoy[1:4]))); expect_equal(y$yoy[10], d$value[10] / d$value[6] - 1); expect_equal(y$yoy[10], 1.005^4 - 1)
})

test_that("charts: shape, text and generated quarter wording", {
  for (id in c("gdp-growth-overview", "gdp-yoy-growth", "gdp-contributions", "gdp-investment-components")) { ch <- reg[[id]]; out <- BUILDERS[[ch$calc]](ctx0, ch)
    expect_equal(out$summary$latest_quarter, "2026 Q3", info = id); expect_equal(out$summary$estimate, "advance", info = id); expect_length(check_chart_text(out$spec, cfg$display$byline, caption_lines = ch$caption_lines %||% 1), 0)
    expect_match(out$spec$caption, "Quarterly through 2026 Q3; latest is the advance estimate.", fixed = TRUE, info = id)
    expect_false(grepl("[0-9]{4}|January|September", out$spec$subtitle), info = id); expect_match(out$spec$windows[[1]]$label, "Quarters")
    expect_match(tail(out$spec$windows, 1)[[1]]$label, "Max \\((19|20)[0-9]{2} Q[1-4]\\)"); expect_true(out$spec$default_window %in% vapply(out$spec$windows, \(w) w$id, "")) }
  c2 <- make_context(tabs0, cfg, root, as.Date("2026-06-01"), "second"); out <- BUILDERS$growth_overview(c2, reg[["gdp-growth-overview"]])
  expect_match(out$spec$caption, "through 2026 Q2; latest is the second estimate", fixed = TRUE)
  ov <- BUILDERS$growth_overview(ctx0, reg[["gdp-growth-overview"]]); expect_length(ov$spec$facets[[1]]$ref_lines, 2); expect_equal(vapply(ov$spec$facets[[1]]$ref_lines, \(r) r$label, ""), c("Avg 2023-24", "Avg 2025"))
  expect_equal(ov$spec$default_window, "2023")
  expect_equal(ov$spec$windows[[3]]$start, "2023-01-01")                                                                # default window opens at 2023 Q1, while spec data carries full history
  ct <- BUILDERS$contributions(ctx0, reg[["gdp-contributions"]]); expect_equal(vapply(ct$spec$facets, \(f) f$label, ""), c("Consumption", "Investment", "Net exports", "Government"))
  expect_match(ct$spec$caption, "Components may not sum to total growth because of rounding.", fixed = TRUE)                    # the rounding caveat is on the contributions chart
  expect_gt(nchar(ct$spec$caption), 120); expect_gt(length(check_chart_text(ct$spec, cfg$display$byline)), 0)                    # ...which needs the second caption line the YAML allows
  expect_equal(names(Filter(\(ch) !is.null(ch$caption_lines), reg)), "gdp-contributions")
})

test_that("a reference quarter the data do not reach is PENDING for every figure; an earlier quarter builds through that quarter only", {
  mig <- Filter(\(ch) identical(ch$status, "migrated") && !grepl("^(revisions_|ai_)", ch$calc), reg); expect_length(mig, 4)   # revision charts have their own test below
  later <- ctx0; later$ref <- as.Date("2026-12-01")
  for (id in names(mig)) expect_true(is.character(tryCatch(BUILDERS[[mig[[id]]$calc]](later, mig[[id]]), error = function(e) conditionMessage(e))), info = id)
  earlier <- make_context(tabs0, cfg, root, as.Date("2026-03-01"), EST)
  for (id in names(mig)) { out <- BUILDERS[[mig[[id]]$calc]](earlier, mig[[id]]); expect_equal(out$summary$latest_observation, "2026-03", info = id); expect_equal(max(as.Date(vapply(out$spec$data, \(r) r$date, ""))), as.Date("2026-03-01"), info = id) }
  tooearly <- make_context(tabs0, cfg, root, as.Date("2025-03-01"), EST)       # the 2025 baseline is not complete yet: stop, do not compound a partial year
  expect_true(is.character(tryCatch(BUILDERS$growth_overview(tooearly, reg[["gdp-growth-overview"]]), error = function(e) conditionMessage(e))))
})

test_that("chart text follows the one-line standard", {
  ok <- list(subtitle = "Quarterly percent change in real output, annual rate.", caption = "BEA, seasonally adjusted. Quarterly through 2026 Q3; latest is the advance estimate. Mike Konczal.")
  expect_length(check_chart_text(ok, "Mike Konczal"), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Growth in 2026 Q3.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Growth of 3.4% in the latest quarter.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = strrep("x", 130))), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = "BEA.")), "Mike Konczal")), 0)
})

test_that("registry: six charts, four migrated, held ones carry a reason, order and sections as in the inventory", {
  expect_length(reg, 13); st <- vapply(reg, \(x) x$status, ""); expect_equal(sum(st == "migrated"), 11); expect_equal(sum(st == "held"), 2)
  for (id in names(reg)[st == "held"]) expect_true(nzchar(reg[[id]]$hold_reason %||% ""), info = id)
  expect_match(reg[["gdp-growth-by-component"]]$hold_reason, "wrong label")                                   # the mislabelled chart stays held, labels not fixed
  expect_true(all(vapply(reg, \(x) x$section %in% names(cfg$library$sections), TRUE)))
  expect_equal(names(sort(vapply(reg, \(x) as.integer(x$seq), 1L))), c("gdp-growth-overview", "gdp-yoy-growth", "gdp-contributions", "gdp-investment-components", "gdp-growth-by-component", "gdp-durable-goods-price-quantity", "gdp-revisions-contributions", "gdp-revisions-price-nominal", "gdp-revisions-measures", "gdp-revisions-ai-proxy", "gdp-estimates-by-component", "gdp-ai-net-contribution", "gdp-ai-net-revision"))
  for (id in names(reg)[st == "migrated"]) expect_false(is.null(BUILDERS[[reg[[id]]$calc]]), info = id)
})

# ---- saved runs ---------------------------------------------------------------------------------------------------------
runs <- sort(list.files(file.path(root, "collections/gdp/data/runs"), pattern = "^run-"))
run_md5 <- function(rid) { m <- jsonlite::fromJSON(file.path(root, "collections/gdp/data/runs", rid, "manifest.json"), simplifyVector = FALSE)
  x <- Filter(\(d) d$file == "nipadataQ.txt", m$downloads); if (length(x)) x[[1]]$md5 else NA_character_ }

test_that("a saved run reloads, verifies, rebuilds from its raw bytes, records its estimate, and builds every migrated figure at its reference quarter", {
  skip_if(!length(runs), "no saved run")
  # The newest REAL run: a rehearsal run (scripts/release.sh --rehearsal) cannot anchor the revision charts by design.
  real <- Filter(\(r) !isTRUE(jsonlite::fromJSON(file.path(root, "collections/gdp/data/runs", r, "manifest.json"))$rehearsal), runs)
  skip_if(!length(real), "no saved non-rehearsal run")
  rid <- tail(real, 1); run <- load_run(root, rid); expect_length(verify_run_hashes(run$dir), 0)
  expect_true(same_tables(run$tables, extract_tables(read_nipa_raw(file.path(run$dir, GDP_RAW_DIR)), TABLE_IDS)))
  expect_true(run$manifest$estimate %in% unlist(cfg$estimates)); expect_match(run$manifest$reference_quarter, "^20[0-9]{2} Q[1-4]$")
  ref <- as.Date(paste0(run$manifest$reference_month, "-01")); expect_true(is_quarter_end(ref))
  ctx <- make_context(run$tables, cfg, root, ref, run$manifest$estimate); ctx$run_id <- rid
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    if (grepl("^(revisions_|ai_)", ch$calc) && !identical(ch$calc, "ai_net_series") && identical(run$manifest$estimate, "advance")) { expect_match(BUILDERS[[ch$calc]](ctx, ch) |> tryCatch(error = function(e) conditionMessage(e)), "earlier estimate", info = id); next }   # an advance run has nothing to revise
    res <- BUILDERS[[ch$calc]](ctx, ch); expect_equal(res$summary$latest_observation, format(ref, "%Y-%m"), info = id); expect_length(check_chart_text(res$spec, cfg$display$byline, caption_lines = ch$caption_lines %||% 1), 0) }
  later <- ctx; later$ref <- seq_months(max(run$tables$date), 3)
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    expect_true(is.character(tryCatch(BUILDERS[[ch$calc]](later, ch), error = function(e) conditionMessage(e))), info = paste(id, "must not build for a quarter beyond the data")) }
  expect_error(read_nipa_raw(tempfile()), "OFFLINE")
})

# The tables the fixtures were computed from: a saved run holding those bytes, else the reference vintage (read-only), else skip.
fx_tables <- function() {
  fx <- Filter(\(r) identical(run_md5(r), FIXTURE_MD5), runs)
  if (length(fx)) return(load_run(root, tail(fx, 1))$tables)
  if (file.exists(file.path(REF_VINTAGE, "nipadataQ.txt")) && identical(unname(tools::md5sum(file.path(REF_VINTAGE, "nipadataQ.txt"))), FIXTURE_MD5)) return(extract_tables(read_nipa_raw(REF_VINTAGE), TABLE_IDS))
  NULL
}
test_that("FIXTURES: every number quoted in INVENTORY.md is reproduced on the vintage it was computed from", {
  tabs <- fx_tables(); skip_if(is.null(tabs), "neither a saved run nor the reference vintage holds the 2026-10-29 BEA file the fixtures were computed from")
  ctx <- make_context(tabs, cfg, root, as.Date("2026-09-01"), "advance"); at <- function(d, m) d[d$date == as.Date(m), ]
  # growth overview: 15 quarters from 2023Q1, both series
  q <- as.Date(c("2023-03-01", "2023-06-01", "2023-09-01", "2023-12-01", "2024-03-01", "2024-06-01", "2024-09-01", "2024-12-01", "2025-03-01", "2025-06-01", "2025-09-01", "2025-12-01", "2026-03-01", "2026-06-01", "2026-09-01"))
  gdp <- c(3.4, 2.2, 4.5, 3.6, 1.4, 3.6, 3.2, 2.4, 0.1, 4.0, 3.9, 0.2, 2.5, 2.2, 3.4); fs <- c(4.7, 2.5, 3.0, 3.5, 2.3, 3.4, 3.7, 3.4, 2.1, 2.7, 3.2, 1.8, 1.8, 4.6, 4.9)
  ov_all <- BUILDERS$growth_overview(ctx, reg[["gdp-growth-overview"]])$csv
  ov <- ov_all[ov_all$date >= as.Date("2023-01-01"), ]
  expect_equal(ov$date, q); expect_equal(ov[["Real GDP"]], gdp); expect_equal(ov[["Final sales to private domestic purchasers"]], fs)
  b1 <- 100 * c(baseline_cagr(ctx$growth$gdp, 2023:2024, "x"), baseline_cagr(ctx$growth$final_sales, 2023:2024, "x"), baseline_cagr(ctx$growth$gdp, 2025, "x"), baseline_cagr(ctx$growth$final_sales, 2025, "x"))
  expect_equal(b1, c(3.03342, 3.31014, 2.03230, 2.44857), tolerance = 5e-6, scale = 1)
  # four-quarter growth (percent)
  yy <- BUILDERS$growth_yoy(ctx, reg[["gdp-yoy-growth"]])$csv; g <- yy[["Real GDP"]]; f <- yy[["Final sales to private domestic purchasers"]]; d <- yy$date
  expect_equal(g[d >= as.Date("2025-03-01")], c(2.31112, 2.42061, 2.60068, 2.04604, 2.63917, 2.19157, 2.06574), tolerance = 5e-6, scale = 1)
  expect_equal(f[d >= as.Date("2025-03-01")], c(3.11592, 2.94732, 2.83407, 2.43793, 2.37539, 2.84689, 3.27595), tolerance = 5e-6, scale = 1)
  expect_equal(g[d %in% as.Date(c("2023-12-01", "2024-12-01", "2025-12-01"))], c(3.41543, 2.64187, 2.04604), tolerance = 5e-6, scale = 1)
  expect_equal(f[d %in% as.Date(c("2023-12-01", "2024-12-01", "2025-12-01"))], c(3.43381, 3.17821, 2.43793), tolerance = 5e-6, scale = 1)
  expect_equal(g[d == as.Date("2026-09-01")], 2.0657392375537764, tolerance = 1e-12)                                        # 8_gdp_release.r:56, script_metrics.csv
  expect_lte(d[1], as.Date("2022-03-01"))
  # contributions (pp) and their sum against published growth
  ct <- BUILDERS$contributions(ctx, reg[["gdp-contributions"]])$csv; k <- ct[ct$date >= as.Date("2025-03-01"), ]
  expect_equal(k$Consumption, c(0.44, 1.43, 2.45, 1.28, 0.49, 2.51, 2.52)); expect_equal(k$Investment, c(3.86, -2.30, 0.15, 0.19, 1.25, 0.82, 3.27))
  expect_equal(k[["Net exports"]], c(-4.04, 4.49, 1.00, -0.25, -0.04, -1.10, -3.32)); expect_equal(k$Government, c(-0.12, 0.40, 0.28, -1.01, 0.80, -0.01, 0.90))
  expect_equal(unname(rowSums(k[c("Consumption", "Investment", "Net exports", "Government")])), c(0.14, 4.02, 3.88, 0.21, 2.50, 2.22, 3.37), tolerance = 1e-9)
  expect_true(all(abs(rowSums(k[c("Consumption", "Investment", "Net exports", "Government")]) - gdp[q >= as.Date("2025-03-01")]) <= 0.05 + 1e-9))   # within rounding of the published rate
  inv <- BUILDERS$contributions(ctx, reg[["gdp-investment-components"]])$csv; k <- inv[inv$date >= as.Date("2025-09-01"), ]
  expect_equal(k$Nonresidential, c(0.54, 0.30, 1.36, 1.25, 1.78)); expect_equal(k$Residential, c(-0.25, -0.07, -0.29, 0.10, -0.12)); expect_equal(k$Inventories, c(-0.14, -0.04, 0.18, -0.53, 1.61))
  expect_equal(unname(rowSums(k[c("Nonresidential", "Residential", "Inventories")])), c(0.15, 0.19, 1.25, 0.82, 3.27), tolerance = 1e-9)
  expect_equal(inv$date[inv$date >= as.Date("2023-01-01")][1], as.Date("2023-03-01"))
})

test_that("ORIGINAL CODE: the verbatim source assignments, run on getNIPAFiles() output from a saved run, give the same numbers", {
  skip_if(!length(runs), "no saved run"); for (p in c("tidyusmacro", "janitor", "lubridate", "scales", "glue")) skip_if_not_installed(p)
  expect_equal(readLines(file.path(snap, "SHA256SUMS")), paste0(vapply(list.files(snap, pattern = "\\.[Rr]$", full.names = TRUE), sha256_file, ""), "  ", list.files(snap, pattern = "\\.[Rr]$")))   # the copies are intact
  run <- load_run(root, tail(runs, 1)); ref <- as.Date(paste0(run$manifest$reference_month, "-01")); ctx <- make_context(run$tables, cfg, root, ref, run$manifest$estimate)
  suppressWarnings(suppressPackageStartupMessages({ library(tidyusmacro); library(lubridate); library(janitor); library(scales); library(glue); library(tibble) }))
  # 00_summary.R:15-16: nipa <- getNIPAFiles() %>% clean_names(), here from the saved raw files instead of the network
  nipa <- suppressMessages(getNIPAFiles(location = file.path(run$dir, GDP_RAW_DIR), type = "Q")) %>% clean_names()
  expect_true(any(grepl("getNIPAFiles() %>%", readLines(file.path(snap, "00_summary.R")), fixed = TRUE)))
  # the package extract and the saved extract agree for every table the build reads
  for (tb in TABLE_IDS) { a <- nipa[nipa$table_id == tb, ] |> arrange(line_no, series_code, date); b <- run$tables[run$tables$TableId == tb, ] |> arrange(LineNo, SeriesCode, date)
    expect_equal(nrow(a), nrow(b), info = tb); expect_equal(a$value, b$Value, info = tb); expect_identical(a$series_label, b$SeriesLabel) }
  nipa <- nipa[nipa$date <= ref, ]
  legacy <- function(file, names) { exprs <- suppressWarnings(parse(file.path(snap, file), keep.source = FALSE)); env <- new.env(parent = globalenv()); env$nipa <- nipa
    for (ex in exprs) if (is.call(ex) && identical(ex[[1]], as.name("<-")) && is.name(ex[[2]]) && as.character(ex[[2]]) %in% names) eval(ex, envir = env); env }
  # 01_real_gdp.R: real_gdp, pfdd, plot_df, cagr_23_24, cagr_2025, yoy_both
  e <- legacy("01_real_gdp.R", c("real_gdp", "pfdd", "plot_df", "cagr_23_24", "cagr_2025", "yoy_both"))
  ov <- BUILDERS$growth_overview(ctx, reg[["gdp-growth-overview"]])
  ov_csv <- ov$csv[ov$csv$date >= as.Date("2023-01-01"), ]
  th <- e$plot_df |> select(date, series, value) |> mutate(series = as.character(series)) |> pivot_wider(names_from = series, values_from = value) |> arrange(date)
  expect_equal(th$date, ov_csv$date); expect_equal(th[["Real Gross Domestic Product"]], ov_csv[["Real GDP"]]); expect_equal(th[["Final Sales to Private Domestic Purchasers"]], ov_csv[["Final sales to private domestic purchasers"]])
  expect_equal(100 * c(e$cagr_23_24(e$real_gdp), e$cagr_23_24(e$pfdd), e$cagr_2025(e$real_gdp), e$cagr_2025(e$pfdd)),
               c(ov$spec$facets[[1]]$ref_lines[[1]]$value, ov$spec$facets[[2]]$ref_lines[[1]]$value, ov$spec$facets[[1]]$ref_lines[[2]]$value, ov$spec$facets[[2]]$ref_lines[[2]]$value), tolerance = 1e-4)   # the spec rounds to four decimals
  yy <- BUILDERS$growth_yoy(ctx, reg[["gdp-yoy-growth"]])$csv
  yy <- yy[yy$date >= as.Date("2022-01-01"), ]
  th <- e$yoy_both |> mutate(series = as.character(series)) |> select(date, series, yoy) |> pivot_wider(names_from = series, values_from = yoy) |> arrange(date)
  expect_equal(th$date, yy$date); expect_equal(100 * th[["Real Gross Domestic Product"]], yy[["Real GDP"]], tolerance = 1e-10); expect_equal(100 * th[["Final Sales to Private Domestic Purchasers"]], yy[["Final sales to private domestic purchasers"]], tolerance = 1e-10)
  # 02_contribute_rgdp.R and 03_contribute_investment.R: contr_gdp (value / 100, proportions)
  for (spec in list(list(file = "02_contribute_rgdp.R", id = "gdp-contributions", map = c(`Consumption` = "Consumption", `Investment` = "Investment", `Net exports` = "Net exports", `Government` = "Government")),
                    list(file = "03_contribute_investment.R", id = "gdp-investment-components", map = c(`Non-residential` = "Nonresidential", `Residential` = "Residential", `Inventories` = "Inventories")))) {
    e <- legacy(spec$file, c("big_cut", "contr_gdp")); ours <- BUILDERS$contributions(ctx, reg[[spec$id]])$csv
    ours <- ours[ours$date >= as.Date("2023-01-01"), ]
    th <- e$contr_gdp |> filter(year(date) >= 2023) |> mutate(series_label = as.character(series_label)) |> select(date, series_label, value) |> pivot_wider(names_from = series_label, values_from = value) |> arrange(date)
    expect_equal(th$date, ours$date, info = spec$id); for (k in names(spec$map)) expect_equal(100 * th[[k]], ours[[spec$map[[k]]]], tolerance = 1e-10, info = paste(spec$id, k)) }
})
cat("\nGDP tests: every test_that block above passed (a failure stops this script with a non-zero exit).\n")

test_that("revision charts: second less advance reproduces BEA's published revision, and a same-or-later prior vintage is refused", {
  adv <- "run-20261111T143700Z-a0bc"; sec <- "run-20261125T135021Z-3ead"
  skip_if(!all(dir.exists(file.path(root, "collections/gdp/data/runs", c(adv, sec)))), "advance and second runs not both saved")
  run <- load_run(root, sec); ref <- as.Date("2026-09-01"); ctx <- make_context(run$tables, cfg, root, ref, "second"); ctx$run_id <- sec
  out <- BUILDERS$revisions_contributions(ctx, reg[["gdp-revisions-contributions"]])
  expect_equal(out$summary$gdp_revision_pp, 0.9); expect_lt(abs(out$summary$sum_of_major_components_pp - out$summary$gdp_revision_pp), 0.05)   # components sum to GDP within rounding
  expect_equal(out$summary$earlier_quarters_changed, 0)
  expect_length(check_chart_text(out$spec, cfg$display$byline), 0)
  pn <- BUILDERS$revisions_price_nominal(ctx, reg[["gdp-revisions-price-nominal"]])$csv
  expect_lt(max(abs(with(pn, tapply(revision_pp, measure, \(x) x[1] - x[2] - x[3])))), 0.5)   # nominal - prices = real only approximately: growth rates compound (largest gap is structures, ~0.35 pp)
  expect_length(check_chart_text(BUILDERS$revisions_measures(ctx, reg[["gdp-revisions-measures"]])$spec, cfg$display$byline), 0)
  ai <- BUILDERS$ai_gross_revision(ctx, reg[["gdp-revisions-ai-proxy"]]); expect_equal(round(ai$summary$all_three_gross_of_imports_revision_pp, 2), 0.41); expect_equal(round(ai$summary$software_revision_pp, 2), 0.28)
  es <- BUILDERS$revisions_ai_proxy(ctx, reg[["gdp-estimates-by-component"]]); expect_equal(es$summary$revisions_pp$real_gdp_growth, 0.9)
  expect_length(check_chart_text(ai$spec, cfg$display$byline), 0)
  ch <- reg[["gdp-revisions-contributions"]]; ch$params$prior_run <- sec                                                     # same vintage as itself
  expect_match(tryCatch(BUILDERS$revisions_contributions(ctx, ch), error = function(e) conditionMessage(e)), "earlier estimate")
})

test_that("AI net-of-imports contribution: our formula reproduces BEA's published contributions and the reference chart; the second estimate nets to 0.35", {
  sec <- "run-20261125T135021Z-3ead"; skip_if(!dir.exists(file.path(root, "collections/gdp/data/runs", sec)), "second-estimate run not saved")
  p <- reg[["gdp-ai-net-contribution"]]$params; tabs <- run_tables(root, sec, c(ai_table_ids(p), "T10502"))
  for (pair in list(c("ipe", "Y034RY", 31), c("software", "B985RY", 38))) {
    mine <- ai_component(tabs, p$components[[pair[1]]], p$gdp_nominal); bea <- pick_series(tabs, list(table = "T10502", code = pair[2], line = as.integer(pair[3]), label = p$components[[pair[1]]]$name, metric = "Quantity Contributions"))
    m <- merge(mine, bea, by = "date"); m <- m[!is.na(m$q) & m$date >= as.Date("2010-03-01"), ]; expect_lt(sqrt(mean((m$q - m$value)^2)), 0.02, label = paste("RMS vs BEA", pair[1])) }
  run <- load_run(root, sec); ctx <- make_context(run$tables, cfg, root, as.Date("2026-09-01"), "second"); ctx$run_id <- sec
  ser <- BUILDERS$ai_net_series(ctx, reg[["gdp-ai-net-contribution"]])
  expect_equal(round(ser$summary$quarterly_pp, 2), 0.35)
  ref <- c(`2024-03-01` = 0.10, `2024-06-01` = 0.29, `2024-09-01` = 0.24, `2024-12-01` = 0.41, `2025-03-01` = 0.49, `2025-06-01` = 1.07, `2025-09-01` = 0.53, `2025-12-01` = -0.28)   # published reference chart, quarterly
  expect_true(all(abs(ser$csv$quarterly[match(as.Date(names(ref)), ser$csv$date)] - ref) < 0.02))
  nr <- BUILDERS$ai_net_revision(ctx, reg[["gdp-ai-net-revision"]]); expect_equal(round(nr$summary$net_revision_pp, 2), 0.37); expect_equal(round(nr$summary$net_advance_pp, 2), -0.02)
  for (o in list(ser, nr)) expect_length(check_chart_text(o$spec, cfg$display$byline), 0)
})
