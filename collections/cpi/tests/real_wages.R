#!/usr/bin/env Rscript
# Real-wage charts from a CPI run's own earnings (wages.csv): independent recomputation, baseline, chart text, and rejection of stale,
# gappy or missing earnings. Uses the newest saved CPI run that has wages.csv; skips when none exists yet.
suppressPackageStartupMessages({ library(dplyr); library(tidyr); library(readr) })
root <- getwd()
source("collections/_shared/R/utils.R")
source("collections/_shared/R/registry.R"); for (f in c("snapshot", "calc", "charts", "checks")) source(file.path("collections/cpi/R", paste0(f, ".R")))
runs <- rev(sort(list.files("collections/cpi/data/runs", pattern = "^run-")))
runs <- runs[file.exists(file.path("collections/cpi/data/runs", runs, WAGES_FILE))]
if (!length(runs)) { cat("SKIP: no saved CPI run has wages.csv yet.\n"); quit(status = 0) }
run <- load_run(root, runs[1])
cfg <- yaml::read_yaml("collections/cpi/config.yml")
ref <- as.Date(paste0(run$manifest$reference_month, "-01"))
ctx <- make_context(run$cpi, cfg, root, ref, run$wages)
reg <- load_registry(root, "cpi")
since <- build_real_wages(ctx, reg[["cpi-real-wages-since"]])
yoy <- build_real_wages(ctx, reg[["cpi-real-wages-yoy"]])

# Independent recomputation from the saved files: earnings / CPI-U, 12 calendar months apart.
cpi_u <- ctx$sa |> filter(series_id == "CUSR0000SA0") |> select(date, cpi = value)
real <- run$wages |> filter(date <= ref) |> inner_join(cpi_u, by = "date") |> mutate(real = value / cpi)
for (k in names(WAGE_SERIES)) {
  x <- real |> filter(series_id == WAGE_SERIES[[k]]) |> arrange(date)
  lag <- x |> mutate(date = seq_months(date, 12)) |> select(date, lag_real = real)
  want <- x |> inner_join(lag, by = "date") |> transmute(date, v = 100 * (real / lag_real - 1))
  got <- yoy$csv |> select(date, v = all_of(k)) |> filter(!is.na(v)) |> inner_join(want, by = "date", suffix = c(".got", ".want"))
  stopifnot(nrow(got) == nrow(want), max(abs(got$v.got - got$v.want)) < 1e-10)
  b <- x$real[x$date == as.Date("2024-12-01")]
  stopifnot(abs(tail(since$csv[[k]], 1) - 100 * (tail(x$real, 1) / b - 1)) < 1e-10)
}
stopifnot(all(unlist(since$csv[since$csv$date == as.Date("2024-12-01"), c("all", "production")]) == 0))
stopifnot(since$summary$baseline == "2024-12-01", min(yoy$csv$date) <= as.Date("2024-01-01"), max(yoy$csv$date) == ref,
          identical(yoy$spec$default_window, "2024"))
stopifnot(length(check_chart_text(since$spec, cfg$display$byline)) == 0,
          length(check_chart_text(yoy$spec, cfg$display$byline)) == 0)

fails <- function(x) inherits(tryCatch(force(x), error = identity), "error")
stale <- ctx; stale$ref <- seq_months(ref, 1)                                            # earnings stop before the CPI month
stopifnot(fails(build_real_wages(stale, reg[["cpi-real-wages-since"]])))
gappy <- ctx; gappy$wages <- gappy$wages[!(gappy$wages$date == as.Date("2025-06-01") & gappy$wages$series_id == WAGE_SERIES[["all"]]), ]
stopifnot(fails(build_real_wages(gappy, reg[["cpi-real-wages-yoy"]])))
none <- ctx; none$wages <- NULL                                                           # a run saved before wages.csv existed
stopifnot(fails(build_real_wages(none, reg[["cpi-real-wages-yoy"]])))
cat("PASS (", runs[1], "): independent YoY and cumulative recomputation; December 2024 zero baseline; chart text; stale, gappy and missing earnings rejected.\n", sep = "")
