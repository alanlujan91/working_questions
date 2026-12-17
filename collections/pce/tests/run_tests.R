#!/usr/bin/env Rscript
# PCE rules that must hold every month, and parity with the source repo. Offline. Run: Rscript collections/pce/tests/run_tests.R
# Parity has three layers:
#   1. FIXTURES: the numbers in collections/pce/INVENTORY.md, computed by the Head of Macro from the source's own statements on the
#      BEA vintage retrieved 2026-10-29 (nipadataM.txt md5 cb02b5ff...). Asserted against any saved run that holds those same bytes.
#   2. ORIGINAL CODE: the verbatim scripts under support/legacy_snapshot/ are evaluated on tidyusmacro::getPCEInflation output built
#      from a saved run's raw files, and compared with this collection's functions (skipped if tidyusmacro/janitor are not installed).
#   3. PACKAGE: extract_tables vs getNIPAFiles, loglinear_projection vs logLinearProjection.
suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(readr); library(testthat) })
root <- (function() { a <- commandArgs(FALSE); f <- sub("^--file=", "", a[grepl("^--file=", a)]); d <- normalizePath(dirname(f)); while (!file.exists(file.path(d, "collections", "_shared", "R", "utils.R"))) d <- dirname(d); d })()
source(file.path(root, "collections/_shared/R/utils.R")); source(file.path(root, "collections/_shared/R/registry.R")); for (f in c("snapshot", "calc", "charts", "checks")) source(file.path(root, "collections/pce/R", paste0(f, ".R")))
cfg <- yaml::read_yaml(file.path(root, "collections/pce/config.yml"))
FIXTURE_MD5 <- "cb02b5ff2d24d6fdbe6bd3b0aae7ddf1"   # nipadataM.txt of the vintage the INVENTORY.md fixtures were computed from
snap <- file.path(root, "collections/pce/support/legacy_snapshot")

# ---- synthetic tables ---------------------------------------------------------------------------------------------------
months <- seq(as.Date("2024-01-01"), as.Date("2026-09-01"), by = "month")
mk <- function(table_id, code, line, label, values, dates = months) tibble(TableId = table_id, LineNo = as.integer(line), SeriesCode = code, SeriesLabel = label,
  MetricName = "x", DefaultScale = 0, Period = format(dates, "%YM%m"), date = dates, Value = values)
synth <- function() {
  p <- cfg$series$price; n <- length(months); out <- list()
  for (i in seq_along(p)) { s <- p[[i]]
    out[[length(out) + 1]] <- mk(cfg$tables$price, s$code, s$line, s$label, 100 * (1 + 0.002 * i)^(seq_len(n)))
    out[[length(out) + 1]] <- mk(cfg$tables$nominal, s$nominal_code, s$line, s$label, if (names(p)[i] == "total") 1000 + seq_len(n) else (50 + 10 * i) + 0.5 * seq_len(n)) }
  # real total PCE equals nominal total PCE in 2024 only, so 2024 is the synthetic chained-dollar base year
  for (i in seq_along(cfg$series$real)) { s <- cfg$series$real[[i]]
    out[[length(out) + 1]] <- mk(cfg$tables$real, s$code, s$line, s$label, if (names(cfg$series$real)[i] == "total") (1000 + seq_len(n)) / (1 + 0.01 * (as.integer(format(months, "%Y")) - 2024)) else 1e6 * i * exp(0.002 * seq_len(n))) }
  bind_rows(out)
}

test_that("a skipped month stops the build: positional lags must be calendar lags", {
  expect_silent(assert_contiguous(months, "x"))
  expect_error(assert_contiguous(months[-10], "x"), "not contiguous")
  expect_error(assert_contiguous(c(months[1:3], months[3]), "x"), "not strictly increasing")
  t <- synth(); core <- cfg$series$price$core
  gap <- t[!(t$TableId == cfg$tables$price & t$SeriesCode == core$code & t$date == as.Date("2025-10-01")), ]
  expect_error(make_context(gap, cfg, root, max(months)), "not contiguous")
  expect_error(make_context(gap, cfg, root, max(months)), "2025-10")
})

test_that("series are selected by code and line; a renamed, moved or missing line fails loudly", {
  t <- synth(); core <- cfg$series$price$core
  # a second line carrying the same LABEL (as BEA does for twelve labels) must not leak into the series
  dup <- bind_rows(t, mk(cfg$tables$price, "ZZZZZZ", 999, core$label, rep(1, length(months))))
  a <- price_series(t, cfg, "core"); b <- price_series(dup, cfg, "core"); expect_equal(a, b)
  # the same CODE on a second line (Gasoline sits on 113 and 382) is not double-counted either
  gas <- cfg$series$price$gasoline; g2 <- t[t$TableId == cfg$tables$price & t$SeriesCode == gas$code, ]; g2$LineNo <- 382L
  expect_equal(price_series(bind_rows(t, g2), cfg, "gasoline"), price_series(t, cfg, "gasoline"))
  ren <- t; ren$SeriesLabel[ren$SeriesCode == core$code] <- "Core PCE (renamed)"
  expect_error(price_series(ren, cfg, "core"), "expected 'PCE excluding food and energy'")
  expect_error(price_series(t[t$SeriesCode != core$code, ], cfg, "core"), "is not on line 374")
  na <- t; na$Value[na$SeriesCode == core$code & na$date == months[5]] <- NA
  expect_error(price_series(na, cfg, "core"), "missing values")
})

test_that("weights are same-month nominal shares and the 1-month contribution uses the PRIOR month's share", {
  t <- synth(); x <- price_series(t, cfg, "housing"); h <- cfg$series$price$housing; tot <- cfg$series$price$total
  nom <- t$Value[t$TableId == cfg$tables$nominal & t$SeriesCode == h$nominal_code]; all <- t$Value[t$TableId == cfg$tables$nominal & t$SeriesCode == tot$nominal_code]
  expect_equal(x$PCEweight, nom / all)
  expect_true(is.na(x$DataValue_P1[1])); expect_equal(x$DataValue_P1[5], x$DataValue[5] / x$DataValue[4] - 1)
  expect_equal(x$WDataValue_P1[5], x$DataValue_P1[5] * x$PCEweight[4])
  expect_equal(price_series(t, cfg, "total")$PCEweight, rep(1, length(months)))
})

test_that("annualization rules: compounding for 1 month, index ratio to the 12/k for k months", {
  idx <- 100 * 1.003^(0:11); r <- momentum_rates(months[1:12], idx)
  expect_equal(r$m1[12], 1.003^12 - 1); expect_equal(r$m3[12], 1.003^12 - 1); expect_equal(r$m6[12], 1.003^12 - 1)
  expect_true(all(is.na(r$m3[1:3]))); expect_true(all(is.na(r$m6[1:6]))); expect_false(is.na(r$m6[7]))
})

test_that("contribution table: Core Non-Housing Services is services excluding energy minus housing, column by column", {
  ctx <- make_context(synth(), cfg, root, max(months)); tab <- contribution_table(ctx)
  expect_equal(tab$table$row, c("Total PCE Inflation", "Food and Energy", "Core Goods", "Core Non-Housing Services", "Housing"))
  expect_equal(unlist(tab$table[4, TABLE_MEASURES]), contrib_columns(ctx$price$services_ex_energy) - contrib_columns(ctx$price$housing))
  expect_equal(tab$since_label, "2026 (So far)")
  x <- ctx$price$total; n <- nrow(x)   # the weight is the share ONE month before the latest month, whatever the window
  expect_equal(tab$table$m6_ann[1], ((x$DataValue[n] / x$DataValue[n - 6])^2 - 1) * x$PCEweight[n - 1])
  expect_equal(tab$table$since_d[1], ((x$DataValue[n] / x$DataValue[x$date == as.Date("2025-12-01")])^(12 / 9) - 1) * x$PCEweight[n - 1])
  dec <- make_context(synth(), cfg, root, as.Date("2025-12-01")); expect_equal(contribution_table(dec)$since_label, "2025")
})

test_that("log-linear trend matches tidyusmacro::logLinearProjection and is NA before the window", {
  v <- 1000 * exp(0.002 * seq_along(months)) * (1 + 0.01 * sin(seq_along(months)))
  mine <- loglinear_projection(months, v, "2024-06-01", "2025-06-01")
  expect_true(all(is.na(mine[months < as.Date("2024-06-01")]))); expect_false(anyNA(mine[months >= as.Date("2024-06-01")]))
  skip_if_not_installed("tidyusmacro")
  theirs <- tibble(date = months, v = v) |> mutate(p = tidyusmacro::logLinearProjection(date, v, "2024-06-01", "2025-06-01"))   # the package function only works inside mutate()
  expect_equal(mine, theirs$p, tolerance = 1e-12)
})

test_that("a reference month the data do not reach is PENDING for every figure; an earlier month builds through that month only", {
  t <- synth(); reg <- load_registry(root, "pce"); mig <- Filter(\(ch) identical(ch$status, "migrated"), reg); expect_length(mig, 9)
  later <- make_context(t, cfg, root, seq_months(max(months), 1))
  for (id in names(mig)) expect_true(is.character(tryCatch(BUILDERS[[mig[[id]]$calc]](later, mig[[id]]), error = function(e) conditionMessage(e))), info = id)
  earlier <- make_context(t, cfg, root, as.Date("2026-06-01"))
  # The contribution tables are not time series (no date column) and need history back to 2017 for the fixed 2018-2019 column, which the 2024-start synthetic data
  # lacks: there the builder must refuse (PENDING) and never draw a table with empty cells. Real BEA data starts in 1959; the fixture test covers the numbers.
  for (id in names(mig)) { if (identical(mig[[id]]$calc, "contribution_table")) {
      expect_match(tryCatch(BUILDERS$contribution_table(earlier, mig[[id]]), error = function(e) conditionMessage(e)), "missing cells", info = id); next }
    out <- BUILDERS[[mig[[id]]$calc]](earlier, mig[[id]])
    expect_equal(out$summary$latest_observation, "2026-06", info = id); expect_equal(max(out$csv$date), as.Date("2026-06-01"), info = id) }
})

test_that("chart text follows the one-line standard", {
  ok <- list(subtitle = "PCE excluding food and energy. Annualized percent change.", caption = "BEA, seasonally adjusted. Mike Konczal.")
  expect_length(check_chart_text(ok, "Mike Konczal"), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Core PCE. September 2026: 3.9%.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(subtitle = "Trillions of chained (2017) dollars.")), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = strrep("x", 130))), "Mike Konczal")), 0)
  expect_gt(length(check_chart_text(modifyList(ok, list(caption = "BEA.")), "Mike Konczal")), 0)
})

test_that("registry: eleven charts, nine migrated, held ones carry a reason, sections and seq as in the inventory", {
  reg <- load_registry(root, "pce"); expect_length(reg, 11)
  st <- vapply(reg, \(x) x$status, ""); expect_equal(sum(st == "migrated"), 9); expect_equal(sum(st == "held"), 2)
  for (id in names(reg)[st == "held"]) expect_true(nzchar(reg[[id]]$hold_reason %||% ""), info = id)
  expect_true(all(vapply(reg, \(x) x$section %in% names(cfg$library$sections), TRUE)))
  seqs <- vapply(reg, \(x) as.integer(x$seq), 1L)
  expect_equal(names(sort(seqs)), c("pce-contribution-table", "pce-contribution-table-12m", "pce-contribution-table-airlines", "pce-three-categories", "pce-core-monthly", "pce-core-momentum", "pce-nhs-momentum",
    "pce-market-services-momentum", "pce-real-spending", "pce-real-spending-categories", "pce-cyclical"))
  for (id in names(reg)[st == "migrated"]) expect_false(is.null(BUILDERS[[reg[[id]]$calc]]), info = id)
})

# ---- saved runs ---------------------------------------------------------------------------------------------------------
runs <- sort(list.files(file.path(root, "collections/pce/data/runs"), pattern = "^run-"))
run_md5 <- function(rid) { m <- jsonlite::fromJSON(file.path(root, "collections/pce/data/runs", rid, "manifest.json"), simplifyVector = FALSE)
  x <- Filter(\(d) d$file == "nipadataM.txt", m$downloads); if (length(x)) x[[1]]$md5 else NA_character_ }

test_that("a saved run reloads, verifies, rebuilds from its raw bytes, and builds every migrated figure at its reference month", {
  skip_if(!length(runs), "no saved run")
  rid <- tail(runs, 1); run <- load_run(root, rid); expect_length(verify_run_hashes(run$dir), 0)
  expect_true(same_tables(run$tables, extract_tables(read_nipa_raw(file.path(run$dir, PCE_RAW_DIR)), unlist(cfg$tables, use.names = FALSE))))
  ref <- as.Date(paste0(run$manifest$reference_month, "-01")); reg <- load_registry(root, "pce")
  ctx <- make_context(run$tables, cfg, root, ref, run$manifest$tables)
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    res <- BUILDERS[[ch$calc]](ctx, ch); expect_equal(res$summary$latest_observation, format(ref, "%Y-%m"), info = id)
    expect_length(check_chart_text(res$spec, cfg$display$byline), 0) }
  later <- make_context(run$tables, cfg, root, seq_months(max(run$tables$date), 1))
  for (id in names(reg)) { ch <- reg[[id]]; if (!identical(ch$status, "migrated")) next
    expect_true(is.character(tryCatch(BUILDERS[[ch$calc]](later, ch), error = function(e) conditionMessage(e))), info = paste(id, "must not build for a month beyond the data")) }
  expect_equal(chained_base_year(ctx), "2017")   # true of every vintage since the 2023 comprehensive update; a new base year should be noticed here
  expect_error(read_nipa_raw(tempfile()), "OFFLINE")
})

fx <- Filter(\(r) identical(run_md5(r), FIXTURE_MD5), runs)
test_that("FIXTURES: every number quoted in INVENTORY.md is reproduced on the vintage it was computed from", {
  skip_if(!length(fx), "no saved run holds the 2026-10-29 BEA vintage the fixtures were computed from")
  run <- load_run(root, tail(fx, 1)); ctx <- make_context(run$tables, cfg, root, as.Date("2026-09-01"), run$manifest$tables)
  at <- function(d, m) d[d$date == as.Date(m), ]
  # shares (4 decimals in the inventory table)
  shares <- c(total = 1, goods = 0.3108, food_off_premises = 0.0700, gasoline = 0.0244, services = 0.6892, housing = 0.1561, electricity_gas = 0.0168,
              food_energy = 0.1112, core = 0.8888, core_goods = 0.2164, services_ex_energy = 0.6724)
  for (k in names(shares)) expect_equal(at(ctx$price[[k]], "2026-09-01")$PCEweight, shares[[k]], tolerance = 5e-5, scale = 1, info = k)
  # pce-core-monthly: 1-month annualized, percent
  cm <- data.frame(date = ctx$price$core$date, a = 100 * ((1 + ctx$price$core$DataValue_P1)^12 - 1))
  expect_equal(c(at(cm, "2026-07-01")$a, at(cm, "2026-08-01")$a, at(cm, "2026-09-01")$a), c(1.66528, 3.18982, 3.86484), tolerance = 5e-6, scale = 1)
  expect_equal(sum(cm$a[cm$date >= as.Date("2022-01-01")] <= -4), 0)                       # the > -0.04 filter drops no month in the window
  expect_equal(sum(cm$date >= as.Date("2022-01-01")), 57)
  # pce-core-momentum
  mo <- momentum_rates(ctx$price$core$date, ctx$price$core$DataValue); m <- at(mo, "2026-09-01")
  expect_equal(100 * c(m$m3, m$m6, m$m1), c(2.90252, 2.92270, 3.86484), tolerance = 5e-6, scale = 1)
  since19 <- mo[mo$date >= as.Date("2019-01-01"), ]; expect_equal(format(since19$date[since19$m1 <= -0.02], "%Y-%m"), "2020-04")   # the one dropped bar
  # pce-three-categories (annualized pp)
  reg <- load_registry(root, "pce"); tc <- BUILDERS$three_categories(ctx, reg[["pce-three-categories"]])$summary
  expect_equal(c(tc$core_goods_pp, tc$housing_pp, tc$core_services_ex_housing_pp), c(0.522804, 0.601773, 2.29181), tolerance = 6e-6, scale = 1)
  # pce-nhs-momentum
  ix <- nhs_index(ctx); n <- at(ix, "2026-09-01"); expect_equal(n$nhsWP1, 0.00189130, tolerance = 5e-9, scale = 1); expect_equal(n$nhs_weight, 0.516333, tolerance = 5e-7, scale = 1)
  expect_equal(format(ix$date[1], "%Y-%m"), "1959-02")
  nm <- at(momentum_rates(ix$date, ix$index), "2026-09-01"); expect_equal(100 * c(nm$m1, nm$m3, nm$m6), c(4.48518, 3.36688, 3.42474), tolerance = 5e-6, scale = 1)
  # pce-real-spending (source units: $ millions / 1000)
  rs <- BUILDERS$real_spending(ctx, reg[["pce-real-spending"]])$csv
  expect_equal(c(at(rs, "2026-09-01")$level, at(rs, "2026-09-01")$trend, at(rs, "2026-08-01")$level, at(rs, "2026-08-01")$trend), c(16977.6, 16937.5, 16975.0, 16901.0), tolerance = 0.05, scale = 1)
  expect_equal(sum(ctx$real$total$date >= as.Date(cfg$trend$start) & ctx$real$total$date <= as.Date(cfg$trend$end)), 37)   # inclusive window: 37 monthly points
  # pce-contribution-table (fractions, six decimals)
  fixture <- rbind(
    `Total PCE Inflation`       = c(0.060517, 0.035582, 0.033355, 0.039657, 0.036489, 0.026478, 0.017141),
    `Food and Energy`           = c(0.027821, 0.009851, 0.007355, 0.010552, 0.008795, 0.000733, 0.001323),
    `Core Goods`                = c(0.005216, 0.003625, 0.002554, 0.004913, 0.004327, -0.000667, -0.000768),
    `Core Non-Housing Services` = c(0.023157, 0.017376, 0.017697, 0.019046, 0.018550, 0.019284, 0.011645),
    Housing                     = c(0.006108, 0.004850, 0.005803, 0.005323, 0.004924, 0.007404, 0.005091))
  colnames(fixture) <- c("m1_ann", "m3_ann", "m6_ann", "since_d", "m12_ann", "yoy_2024", "a_1819")
  tab <- contribution_table(ctx); got <- as.matrix(tab$table[, colnames(fixture)]); rownames(got) <- tab$table$row
  expect_equal(rownames(got), rownames(fixture)); expect_lt(max(abs(got - fixture)), 5.1e-7)
  expect_equal(tab$since_label, "2026 (So far)")
  # the figure: the table spec carries percent (x100), both window variants, and passes the chart text standard
  for (id in c("pce-contribution-table", "pce-contribution-table-12m")) {
    ch <- reg[[id]]; out <- BUILDERS$contribution_table(ctx, ch); sp <- out$spec
    expect_identical(sp$type, "table"); expect_length(check_chart_text(sp, cfg$display$byline), 0)
    expect_true(sp$banded); expect_null(sp$heat)                                                     # banded, no heat shading
    expect_true(sp$rows[[1]]$emphasis)                                                               # the total row is bold
    expect_equal(unlist(sp$groups), c("Total", "Components")); expect_equal(sp$rows[[1]]$group, "Total")
    expect_equal(vapply(sp$rows, \(r) r$category, ""), rownames(fixture))
    key <- if (identical(ch$params$window, "12m")) "m12_ann" else "since_d"
    expect_equal(vapply(sp$rows, \(r) r[[key]], 0), unname(100 * tab$table[[key]]), tolerance = 1e-4)
    expect_equal(sp$columns[[4]]$label, if (identical(ch$params$window, "12m")) "Past 12 Months" else "2026 (So far)")
  }
})

test_that("the airlines table: sub-rows tie to Core Non-Housing Services, indented, in display order", {
  reg <- load_registry(root, "pce"); ctx <- make_context(synth(), cfg, root, max(months))
  ta <- contribution_table_airlines(ctx); tb <- contribution_table(ctx)$table; m <- ta$table
  expect_equal(m$row, c("Total PCE Inflation", "Food and Energy", "Core Goods", "Core Non-Housing Services", "Airlines", "Core Non-Housing Services excluding Airlines", "Housing"))
  expect_equal(m$indent, c(0, 0, 0, 0, 1, 1, 0))
  nhs <- unlist(m[m$row == "Core Non-Housing Services", TABLE_MEASURES]); parts <- unlist(m[m$row == "Airlines", TABLE_MEASURES]) + unlist(m[m$row == "Core Non-Housing Services excluding Airlines", TABLE_MEASURES])
  expect_equal(unname(parts), unname(nhs), tolerance = 1e-12)                                       # airlines + excluding airlines = the parent, every column
  expect_equal(m[m$row == "Core Non-Housing Services", TABLE_MEASURES], tb[tb$row == "Core Non-Housing Services", TABLE_MEASURES], ignore_attr = TRUE)   # the original rows are untouched
})

test_that("ORIGINAL CODE: the verbatim source scripts, run on getPCEInflation output from a saved run, give the same numbers", {
  skip_if(!length(runs), "no saved run"); skip_if_not_installed("tidyusmacro"); skip_if_not_installed("janitor"); skip_if_not_installed("lubridate"); skip_if_not_installed("stringr"); skip_if_not_installed("purrr")
  expect_length(setdiff(readLines(file.path(snap, "SHA256SUMS")), paste0(vapply(list.files(snap, pattern = "\\.R$", full.names = TRUE), sha256_file, ""), "  ", list.files(snap, pattern = "\\.R$"))), 0)   # the copies are intact
  run <- load_run(root, tail(runs, 1)); ref <- as.Date(paste0(run$manifest$reference_month, "-01")); ctx <- make_context(run$tables, cfg, root, ref, run$manifest$tables)
  suppressWarnings(suppressPackageStartupMessages({ library(tidyusmacro); library(lubridate); library(stringr); library(purrr); library(tibble) }))
  nipa <- suppressMessages(getNIPAFiles(location = file.path(run$dir, PCE_RAW_DIR), type = "M"))
  # PACKAGE: the saved extract equals getNIPAFiles for the tables the build reads
  for (tb in unlist(cfg$tables)) { a <- nipa[nipa$TableId == tb, ] |> arrange(LineNo, SeriesCode, date); b <- run$tables[run$tables$TableId == tb, ] |> arrange(LineNo, SeriesCode, date)
    expect_equal(nrow(a), nrow(b), info = tb); expect_equal(a$Value, b$Value, info = tb); expect_identical(a$SeriesLabel, b$SeriesLabel) }
  # the run script's own two statements (0_run_monthly_graphics.R:11-16)
  nipa <- nipa[nipa$date <= ref, ]
  pce <- suppressMessages(getPCEInflation(frequency = "M", NIPA_data = nipa)) |> mutate(LineDescription = SeriesLabel, DataValue = Value)
  # getPCEInflation, series by series: selecting by code + line reproduces the label-grouped source for the first row of each label
  for (k in names(cfg$series$price)) { s <- cfg$series$price[[k]]; a <- pce[pce$SeriesLabel == s$label & pce$LineNo == s$line, ] |> arrange(date); b <- ctx$price[[k]]
    expect_equal(a$date, b$date, info = k); expect_equal(a$PCEweight, b$PCEweight, info = k)
    expect_equal(a$DataValue_P1, b$DataValue_P1, tolerance = 1e-12, info = k); expect_equal(a$WDataValue_P1, b$WDataValue_P1, tolerance = 1e-12, info = k) }
  legacy <- function(file, lines) { env <- new.env(parent = globalenv()); env$pce <- pce; env$nipa <- nipa
    eval(parse(text = readLines(file.path(snap, file))[lines], keep.source = FALSE), envir = env); env }
  # 3_nhs_supercore.R:9-18, the hand-built index
  e <- legacy("3_nhs_supercore.R", 9:18); mine <- nhs_index(ctx)
  expect_equal(e$nhs_index$date, mine$date); expect_equal(e$nhs_index$index, mine$index, tolerance = 1e-12)
  # 1_three_dashboard_graphics.R:117-153, the three categories before annualizing
  src <- readLines(file.path(snap, "1_three_dashboard_graphics.R")); i0 <- grep("^core_goods_fields <- c\\(", src); i1 <- grep("^# correct, spelled color map", src) - 1
  e <- legacy("1_three_dashboard_graphics.R", i0:i1)
  theirs <- e$core_analysis |> filter(year(date) >= 2023) |> mutate(a = 100 * ((WDataValue_P1 + 1)^12 - 1)) |> select(date, item_nameF, a) |> pivot_wider(names_from = item_nameF, values_from = a) |> arrange(date)
  ours <- BUILDERS$three_categories(ctx, load_registry(root, "pce")[["pce-three-categories"]])$csv
  ours <- ours[ours$date >= as.Date("2023-01-01"), ]
  expect_equal(theirs$date, ours$date); expect_equal(theirs[["Core Goods"]], ours[["Core goods"]], tolerance = 1e-10)
  expect_equal(theirs$Housing, ours$Housing, tolerance = 1e-10); expect_equal(theirs[["Core Services excluding Housing"]], ours[["Core services excluding housing"]], tolerance = 1e-10)
  # 4_inflation_chart.R: every function and constant defined before the gt rendering code, then assemble_table() for both windows
  src <- readLines(file.path(snap, "4_inflation_chart.R")); exprs <- parse(text = src, keep.source = FALSE); env <- new.env(parent = globalenv())
  for (ex in exprs) if (is.call(ex) && identical(ex[[1]], as.name("<-")) && as.character(ex[[2]]) %in% c("CHECK_ITEMS", "RENAME_ORDER", "lagged_weight", "months_between",
      "period_contrib", "fixed_pair_contrib", "since_date_contrib", "compute_contribs", "make_core_non_housing_services", "assemble_table")) eval(ex, envir = env)
  tab <- contribution_table(ctx)$table
  ytd <- env$assemble_table(pce, "ytd"); m12 <- env$assemble_table(pce, "12m")
  expect_equal(ytd[[1]], tab$row); expect_equal(m12[[1]], tab$row)
  expect_equal(unname(as.matrix(ytd[, -1])), unname(as.matrix(tab[, c("m1_ann", "m3_ann", "m6_ann", "since_d", "yoy_2024", "a_1819")])), tolerance = 1e-12)
  expect_equal(m12[["Past 12 Months"]], tab$m12_ann, tolerance = 1e-12)
  # 2_pce_spending.R:7-14, the real-spending level and trend (statement up to the plot)
  e <- new.env(parent = globalenv()); e$nipa <- nipa
  e$out <- eval(parse(text = 'nipa %>% filter(TableId == "T20806") %>% filter(SeriesLabel == "Personal consumption expenditures") %>% mutate(Value = Value / 1000) %>%
    mutate(projection = logLinearProjection(date, Value, "2021-12-01", "2024-12-01")) %>% filter(date >= "2023-06-01")'), envir = e)
  expect_true(any(grepl('logLinearProjection(date, Value, "2021-12-01", "2024-12-01")', readLines(file.path(snap, "2_pce_spending.R")), fixed = TRUE)))   # the statement above is the source's
  ours <- BUILDERS$real_spending(ctx, load_registry(root, "pce")[["pce-real-spending"]])$csv
  expect_equal(e$out$date, ours$date); expect_equal(e$out$Value, ours$level); expect_equal(e$out$projection, ours$trend, tolerance = 1e-12)
})
cat("\nPCE tests: every test_that block above passed (a failure stops this script with a non-zero exit).\n")
