# Offline build. Pass the directory printed by scripts/refresh_michigan.R, or nothing to reuse the newest run's Michigan files.
suppressPackageStartupMessages(library(tidyverse))
source("collections/_shared/R/utils.R")
source("collections/_shared/R/registry.R")
source("collections/_shared/R/upstream.R")   # upstream_run(), verified_file()
# Usage: Rscript collections/affordability/scripts/build.R [MICHIGAN_VINTAGE_DIR] [--pce-run-id RUN] [--cpi-build-id BUILD] [--rehearsal]
# MICHIGAN_VINTAGE_DIR: a dated University of Michigan download (sources.csv + the files it lists). Omitted (a downstream rebuild after a
# CPI or PCE release), the newest complete affordability run is used: every run keeps a hash-checked copy of the Michigan files it read.
args <- commandArgs(TRUE)
getarg <- function(k) { i <- which(args == k); if (length(i)) args[i + 1] else NULL }
pos <- args[!args %in% c("--pce-run-id", getarg("--pce-run-id"), "--cpi-build-id", getarg("--cpi-build-id"), "--rehearsal")]
if (length(pos) > 1) stop("Supply at most one dated Michigan vintage directory.")
input <- if (length(pos)) pos[1] else upstream_run("affordability")$dir
message("Michigan inputs: ", input)
read_input <- function(name) read_csv(file.path(input, name), show_col_types = FALSE)
sources <- read_input("sources.csv")
stopifnot(all(map_chr(file.path(input, sources$file), sha256_file) == sources$sha256))
indices <- read_input("indices.csv")
groups <- read_input("subgroup_indices.csv")
reasons <- read_input("finance_reasons.csv")
root <- "collections/affordability"
registry <- load_registry(getwd(), "affordability")
id <- new_id("build")
run_id <- new_id("run")
# Write into hidden staging directories and rename them into place only after every check below passes. A failed check must not leave a
# newer build or run without a manifest: the editor would treat it as a newer failed build and refuse every question using affordability,
# and AGENTS.md forbids deleting run directories by hand. (A top-level on.exit does not run under Rscript, hence options(error=).)
out_final <- file.path(root, "work/builds", id)
run_final <- file.path(root, "data/runs", run_id)
out <- file.path(root, "work/builds", paste0(".staging-", id))
run <- file.path(root, "data/runs", paste0(".staging-", run_id))
create_immutable_dir(out)
create_immutable_dir(run)
options(error = function() { unlink(c(out, run), recursive = TRUE); quit(status = 1, save = "no") })
results <- list()
emit <- function(key, type, subtitle, caption, rows, latest, fields, chart = paste0("sentiment-", key)) {
  dir <- file.path(out, "charts", chart)
  dir.create(dir, recursive = TRUE)
  write_csv(rows, file.path(dir, "data.csv"))
  spec <- c(list(schema = 1L, id = chart, title = registry[[chart]]$title_neutral,
                 type = type, subtitle = subtitle, caption = caption), fields)
  write_json_pretty(spec, file.path(dir, "spec.json"))
  latest <- as.character(latest)
  write_json_pretty(list(id = chart, latest_observation = latest), file.path(dir, "metadata.json"))
  results[[chart]] <<- list(status = "built", summary = list(latest_observation = latest))
}
colors <- c("#0f5c66", "#d55e00", "#e0a81e", "#2f7eb2")
series <- function(keys, labels, cols = colors) map(seq_along(keys), function(i)
  list(key = keys[i], label = labels[i], color = cols[i]))
index_units <- list(suffix = "", decimals = 1L)
caption <- "University of Michigan Surveys of Consumers. Official monthly readings. Mike Konczal."
headline <- filter(indices, date >= as.Date("1978-01-01"))
windows <- list(list(id = "recent", label = "Since 2017", start = "2017-01-01"),
                list(id = "all", label = "Since 1978", start = "1978-01-01"))
group_windows <- list(list(id = "recent", label = "Since 2017", start = "2017-02-01"))
redesign_windows <- list(list(id = "recent", label = "Since 2021", start = "2021-01-01"),
                         list(id = "2017", label = "Since 2017", start = "2017-01-01"))
# Monthly party identification starts in February 2017. Compare on common dates.
wide <- groups |> filter(date >= as.Date("2017-02-01")) |>
  select(date, group, ICS_ALL) |> pivot_wider(names_from = group, values_from = ICS_ALL) |>
  inner_join(select(indices, date, national = ICS_ALL), by = "date") |> arrange(date)
stopifnot(!anyNA(wide), !anyDuplicated(wide$date))
overall_s <- series(c("ICS_ALL","ICC","ICE"), c("Sentiment","Current conditions","Expectations"),
                    c("#0f5c66", "#d55e00", "#2f7eb2"))
party <- series(c("national","REP","IND","DEM"), c("U.S.","Republicans","Independents","Democrats"),
                c("#8b95a0", "#d55e00", "#e0a81e", "#0f5c66"))
age <- series(c("national","18-34","35-54","55+"), c("U.S.","Ages 18–34","Ages 35–54","Ages 55+"),
              c("#8b95a0", "#d55e00", "#0f5c66", "#2f7eb2"))
redesign_s <- series(c("ICS_ALL"), c("Official sentiment"), c("#0f5c66"))
unified <- left_join(headline, wide, by = "date") |> arrange(date)
emit("headline", "line", "Consumer sentiment survey index, monthly, 1966 Q1 = 100.",
     "University of Michigan Surveys of Consumers; July 2026 special report for June 2022 web benchmark. Mike Konczal.",
     unified, max(headline$date), list(data = unified, y = index_units, show_latest = TRUE,
     windows = windows, default_window = "recent", series = overall_s,
     views = list(
       list(label = "Overall", subtitle = "Consumer sentiment survey index, monthly, 1966 Q1 = 100.",
            windows = windows, default_window = "recent", series = overall_s),
       list(label = "By party", subtitle = "Consumer sentiment by political party identification. Monthly index, 1966 Q1 = 100.",
            windows = group_windows, default_window = "recent", series = party),
       list(label = "By age", subtitle = "Consumer sentiment by age group. Monthly index, 1966 Q1 = 100.",
            windows = group_windows, default_window = "recent", series = age),
       list(label = "Survey redesign",
            subtitle = "Official sentiment vs. June 2022 web-only benchmark (46.3). Monthly index, 1966 Q1 = 100.",
            windows = redesign_windows, default_window = "recent", series = redesign_s,
            interactive_legend = FALSE,
            bands = list(list(start = "2024-04-01", end = "2024-07-01", label = "Phone → web")),
            mark_dates = c("2022-06-01", "2026-05-01"),
            ref_lines = list(list(value = 46.3, label = "June 2022 web-only (46.3)", color = "#d55e00",
                                  start = "2022-06-01", end = as.character(max(headline$date)))),
            annotations = list(list(date = "2022-06-01", value = 46.3, label = "46.3 (web)", color = "#d55e00"))))))
emit("groups", "line", "Monthly sentiment index by respondent group, 1966 Q1 = 100.", caption,
     wide, max(wide$date), list(data = wide, y = index_units, show_latest = TRUE, series = party,
       views = list(list(label = "By party", series = party), list(label = "By age", series = age))))
# Experimental web value from Michigan's July 10, 2026 report, page 1.
# The remaining two readings are directly observed in the headline CSV.
at <- function(month) indices$ICS_ALL[match(as.Date(month), indices$date)]
mode <- tibble(comparison = c("Official series", "Web interviews in both months"),
               june = c(at("2022-06-01"), 46.3), may = at("2026-05-01")) |>
  mutate(change = round(may - june, 1))
stopifnot(!anyNA(mode))
emit("mode", "table", "Consumer sentiment at two lows, index points.",
     "University of Michigan, July 2026 special report. Mike Konczal.", mode, "2026-05-01",
     list(row_key = "comparison", row_header = "Comparison", rows = mode,
          columns = map2(c("june","may","change"), c("June 2022","May 2026","Change"),
                         ~list(key = .x, label = .y, decimals = 1L))))
emit("reasons", "line", "Percent of survey respondents.",
     "University of Michigan, Table 7. Respondents can give multiple reasons. Mike Konczal.",
     reasons, max(reasons$date), list(data = reasons, y = list(suffix = "%", decimals = 0L),
       series = series(c("higher_prices_pct","lower_income_pct"), c("Higher prices","Lower income"))))
# ---- Real wages come from the canonical CPI build (its cpi-real-wages-yoy chart data, computed from the CPI run's average hourly
# earnings and CPI-U); the three cost series are copies of the affordability dashboard's national data (support/cost_drivers.json).
read_checked <- function(path, sha) {
  if (!identical(sha256_file(path), sha)) stop("Hash mismatch for ", path)
  read_csv(path, show_col_types = FALSE)
}
cpi_build <- upstream_build("cpi", getarg("--cpi-build-id"))
wage_file <- verified_build_file(cpi_build, "charts/cpi-real-wages-yoy/data.csv")
w <- read_csv(wage_file, show_col_types = FALSE)
stopifnot(setequal(names(w), c("date", "all", "production")), !anyDuplicated(w$date))
# Year-over-year change in average hourly earnings divided by CPI-U (SA, CUSR0000SA0), in percent. Both groups use CPI-U.
wages <- w |> filter(date >= as.Date("2024-01-01")) |>
  transmute(date, all = round(all, 2), nonsup = round(production, 2)) |> arrange(date)
stopifnot(!anyNA(wages), !anyDuplicated(wages$date))
emit("wages", "line", "Year-over-year percent change in average hourly earnings, deflated by CPI-U.",
     "BLS average hourly earnings (CES0500000003 and CES0500000008) and CPI-U, seasonally adjusted. October 2025 CPI is interpolated. Mike Konczal.",
     wages, max(wages$date),
     list(data = wages, y = list(suffix = "%", decimals = 1L, signed = TRUE), show_latest = TRUE,
          series = list(list(key = "all", label = "All workers", color = "#0f5c66"),
                        list(key = "nonsup", label = "Production and nonsupervisory workers", color = "#d55e00")),
          # A solid dark line at zero: above it, paychecks buy more than a year ago; below it, less.
          ref_lines = list(list(value = 0, label = "", color = "#16191d", solid = TRUE)),
          windows = list(list(id = "recent", label = "Since 2024", start = "2024-01-01")), default_window = "recent"),
     chart = "wages-real-yoy")

cost_meta <- jsonlite::fromJSON("collections/affordability/support/cost_drivers.json")$files
cost <- function(f) read_checked(file.path("collections/affordability/support", f), cost_meta[[f]]$sha256)
aca <- cost("aca_benchmark_premium.csv") |> transmute(date, aca = value)   # includes the 2027 plan year, published by KFF in November 2026
home <- cost("median_home_price.csv") |> filter(date >= as.Date("2019-01-01")) |> transmute(date, home = value)
elec <- cost("electricity.csv") |> filter(date >= as.Date("2020-01-01")) |> transmute(date, elec = value)
stopifnot(!anyNA(elec$elec), !anyDuplicated(elec$date))
cost_rows <- aca |> full_join(home, by = "date") |> full_join(elec, by = "date") |> arrange(date)
latest_cost <- max(c(max(aca$date), max(home$date), max(elec$date)))
emit("drivers", "line", "Three costs that have climbed.",
     "KFF State Health Facts; Census Bureau and HUD via FRED (MSPUS); BLS Average Price Data via FRED (APU000072610). Mike Konczal.",
     cost_rows, latest_cost,
     list(data = cost_rows, y = list(prefix = "$", decimals = 0L), show_latest = TRUE,
          series = list(list(key = "aca", label = "Benchmark premium", color = "#0f5c66")),
          views = list(
            list(label = "Health insurance",
                 subtitle = "Average ACA benchmark premium, second-lowest-cost silver plan, age 40. Dollars per month, by plan year; 2027 is the premium KFF reports for the coming plan year. Source: KFF.",
                 y = list(prefix = "$", decimals = 0L),
                 windows = list(list(id = "all", label = "Since 2018", start = "2018-01-01")), default_window = "all",
                 series = list(list(key = "aca", label = "Benchmark premium ($ per month)", color = "#0f5c66"))),
            list(label = "Housing",
                 subtitle = "Median sales price of houses sold in the United States. Dollars, quarterly. Source: Census Bureau and HUD.",
                 y = list(prefix = "$", decimals = 0L),
                 windows = list(list(id = "recent", label = "Since 2019", start = "2019-01-01")), default_window = "recent",
                 series = list(list(key = "home", label = "Median sales price", color = "#d55e00"))),
            list(label = "Energy",
                 subtitle = "Average retail price of electricity, U.S. city average. Dollars per kilowatt-hour, not seasonally adjusted. Source: BLS.",
                 y = list(prefix = "$", decimals = 3L),
                 windows = list(list(id = "recent", label = "Since 2020", start = "2020-01-01")), default_window = "recent",
                 series = list(list(key = "elec", label = "Electricity ($ per kWh)", color = "#0f5c66"))))),
     chart = "cost-drivers")
# ---- Essentials vs. overall PCE price index (Törnqvist-chained, Dec 2019 = 100) from the canonical BEA PCE run
# (--pce-run-id, else collections/pce/work/latest.txt, else the newest complete non-rehearsal run), hash-checked.
pce_run <- upstream_run("pce", getarg("--pce-run-id"))
pce_raw_path <- verified_file(pce_run, "pce_tables.csv.gz")
message("PCE run: ", pce_run$id, " (", pce_run$source, ", reference ", pce_run$manifest$reference_month, "); real wages: CPI ", cpi_build$id, " (", cpi_build$source, ")")
ess_items_core <- c("Housing and utilities", "Food and beverages purchased for off-premises consumption")
ess_items_all <- c(ess_items_core, "Health care", "Transportation services", "Motor vehicles and parts")
pce_ess_raw <- read_csv(pce_raw_path, show_col_types = FALSE) |>
  filter(TableId %in% c("U20404", "U20405"),
         SeriesLabel %in% c("Personal consumption expenditures", ess_items_all),
         date >= as.Date("2010-01-01")) |>
  select(date, TableId, SeriesLabel, Value) |>
  distinct(date, TableId, SeriesLabel, .keep_all = TRUE) |>
  pivot_wider(names_from = TableId, values_from = Value) |>
  rename(price = U20404, spend = U20405) |>
  arrange(SeriesLabel, date)
chain_bundle <- function(items, key_name) {
  pce_ess_raw |>
    filter(SeriesLabel %in% items) |>
    group_by(date) |>
    mutate(share = spend / sum(spend, na.rm = TRUE)) |>
    ungroup() |>
    arrange(SeriesLabel, date) |>
    group_by(SeriesLabel) |>
    mutate(contrib = ((share + lag(share)) / 2) * (log(price) - log(lag(price)))) |>
    ungroup() |>
    group_by(date) |>
    summarise(dln = sum(contrib, na.rm = TRUE), .groups = "drop") |>
    arrange(date) |>
    mutate(raw = exp(cumsum(replace_na(dln, 0))),
           val = round(raw / raw[date == as.Date("2019-12-01")][1] * 100, 1)) |>
    select(date, !!key_name := val)
}
norm_item <- function(label, key_name) {
  pce_ess_raw |>
    filter(SeriesLabel == label) |>
    arrange(date) |>
    mutate(val = round(price / price[date == as.Date("2019-12-01")][1] * 100, 1)) |>
    select(date, !!key_name := val)
}
ess_rows <- Reduce(
  function(a, b) full_join(a, b, by = "date"),
  list(
    chain_bundle(ess_items_core, "core_essentials"),
    chain_bundle(ess_items_all, "all_essentials"),
    norm_item("Personal consumption expenditures", "overall_pce"),
    norm_item("Housing and utilities", "housing"),
    norm_item("Food and beverages purchased for off-premises consumption", "groceries"),
    norm_item("Transportation services", "transport"),
    norm_item("Motor vehicles and parts", "vehicles"),
    norm_item("Health care", "healthcare")
  )
) |> arrange(date)
stopifnot(!anyNA(ess_rows), !anyDuplicated(ess_rows$date))
ess_windows <- list(
  list(id = "2019", label = "Since 2019", start = "2019-01-01"),
  list(id = "2010", label = "Since 2010", start = "2010-01-01")
)
ess_main_s <- list(
  list(key = "core_essentials", label = "Core essentials (housing & groceries)", color = "#0f5c66"),
  list(key = "all_essentials", label = "All essentials", color = "#d55e00"),
  list(key = "overall_pce", label = "Overall PCE", color = "#8b95a0")
)
ess_cat_s <- list(
  list(key = "transport", label = "Transportation services", color = "#0f5c66"),
  list(key = "housing", label = "Housing and utilities", color = "#d55e00"),
  list(key = "groceries", label = "Groceries", color = "#e0a81e"),
  list(key = "vehicles", label = "Motor vehicles", color = "#2f7eb2"),
  list(key = "healthcare", label = "Health care", color = "#7c4d8b")
)
emit("essentials", "line",
     "Chained PCE price index, December 2019 = 100.",
     "BEA NIPA Tables U20404 and U20405, seasonally adjusted. Mike Konczal.",
     ess_rows, max(ess_rows$date),
     list(data = ess_rows, y = list(suffix = "", decimals = 1L), show_latest = TRUE,
          series = ess_main_s, windows = ess_windows, default_window = "2019",
          ref_lines = list(list(value = 100, label = "Dec 2019 = 100", color = "#8b95a0")),
          views = list(
            list(label = "Essentials vs. overall",
                 subtitle = "Chained PCE price index, December 2019 = 100.",
                 windows = ess_windows, default_window = "2019", series = ess_main_s,
                 ref_lines = list(list(value = 100, label = "Dec 2019 = 100", color = "#8b95a0"))),
            list(label = "By category",
                 subtitle = "PCE price index, December 2019 = 100.",
                 windows = ess_windows, default_window = "2019", series = ess_cat_s,
                 ref_lines = list(list(value = 100, label = "Dec 2019 = 100", color = "#8b95a0"))))),
     chart = "essentials-prices")
stamp <- unique(sources$retrieved_utc)
stopifnot(length(stamp) == 1L, setequal(names(results), names(registry)))
retrieved <- format(as.POSIXct(stamp, format="%Y%m%dT%H%M%SZ", tz="UTC"), "%Y-%m-%dT%H:%M:%SZ", tz="UTC")
period <- format(max(headline$date), "%Y-%m")
inputs <- c(sources$file, "sources.csv","indices.csv","subgroup_indices.csv","finance_reasons.csv")
stopifnot(all(file.copy(file.path(input, inputs), run)))
# Rehearsal when asked, or when an upstream it read is a rehearsal (a rehearsal upstream must never feed a publishable build).
rehearsal <- "--rehearsal" %in% args || isTRUE(pce_run$manifest$rehearsal) || isTRUE(cpi_build$manifest$rehearsal)
upstream <- list(pce = list(run_id = pce_run$id, source = pce_run$source, reference_month = pce_run$manifest$reference_month,
                            sha256 = sha256_file(pce_raw_path)),
                 real_wages = list(cpi_build_id = cpi_build$id, source = cpi_build$source, file = "charts/cpi-real-wages-yoy/data.csv",
                                   sha256 = sha256_file(wage_file)))
write_json_pretty(list(status="complete", reference_month=period, retrieved_utc=retrieved, rehearsal=rehearsal, upstream=upstream,
  inputs_sha256=as.list(setNames(map_chr(file.path(run, inputs), sha256_file), inputs))),
  file.path(run,"manifest.json"))
write_json_pretty(list(build_id=id, run_id=run_id, reference_month=period,
  built_at=format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz="UTC"), retrieved_utc=retrieved, rehearsal=rehearsal, upstream=upstream,
  run_status="complete", results=results),file.path(out,"manifest.json"))
files <- list.files(out,recursive=TRUE)
writeLines(paste(map_chr(file.path(out,files),sha256_file),files), file.path(out,"SHA256SUMS"))
stopifnot(file.rename(run, run_final), file.rename(out, out_final))
options(error = NULL)
cat("Run:", run_id, "\nBuild:", id, if (rehearsal) "[REHEARSAL]", "\n")
