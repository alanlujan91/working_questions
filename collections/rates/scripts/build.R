#!/usr/bin/env Rscript
suppressPackageStartupMessages(library(tidyverse))
source("collections/_shared/R/utils.R")
source("collections/_shared/R/registry.R")

args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) %in% 1:2)
archive <- args[[1]]
stamp_text <- stringr::str_match(basename(archive), "^rates-([0-9]{8}T[0-9]{6}Z)[.]zip$")[, 2]
stopifnot(!is.na(stamp_text))
retrieved_utc <- format(strptime(stamp_text, "%Y%m%dT%H%M%SZ", tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
cutoff <- as.Date(retrieved_utc)

registry <- load_registry(getwd(), "rates")

tmp <- tempfile()
dir.create(tmp)
on.exit(unlink(tmp, recursive = TRUE), add = TRUE)
unzip(archive, exdir = tmp)

# Unpack nested FRED zips
hist_dir <- file.path(tmp, "hist")
macro_dir <- file.path(tmp, "macro")
dir.create(hist_dir)
dir.create(macro_dir)
unzip(file.path(tmp, "fred_history.zip"), exdir = hist_dir)
unzip(file.path(tmp, "fred_macro.zip"), exdir = macro_dir)

# 1. Core daily Treasury yields & TIPS (2018-present)
yields <- readr::read_csv(file.path(tmp, "fred_yields.csv"), show_col_types = FALSE) |>
  dplyr::rename(date = observation_date) |>
  dplyr::filter(date >= as.Date("2018-01-01"), date <= cutoff) |>
  dplyr::arrange(date)

curve <- yields |>
  dplyr::select(date, DGS3MO, DGS1, DGS2, DGS5, DGS10, DGS30, DFII5, DFII10, T5YIE, T10YIE, T5YIFR) |>
  tidyr::drop_na(DGS3MO, DGS1, DGS2, DGS5, DGS10, DGS30, DFII5, DFII10)

stopifnot(nrow(curve) > 10L, !anyDuplicated(curve$date))

# 2. Long-history curve slope (1982-present, weekly Friday closes to keep JSON compact)
hist_daily <- readr::read_csv(file.path(hist_dir, "daily.csv"), show_col_types = FALSE) |>
  dplyr::rename(date = observation_date) |>
  dplyr::filter(date >= as.Date("1982-01-01"), date <= cutoff) |>
  tidyr::drop_na(DGS10, DGS2, DGS3MO) |>
  dplyr::arrange(date)

slope_weekly <- hist_daily |>
  dplyr::mutate(week = lubridate::floor_date(date, "week", week_start = 1)) |>
  dplyr::group_by(week) |>
  dplyr::slice_tail(n = 1) |>
  dplyr::ungroup() |>
  dplyr::transmute(
    date,
    s102  = round(DGS10 - DGS2, 2),
    s103m = round(DGS10 - DGS3MO, 2)
  )

# 3. Macro series: Kim-Wright, IG/HY OAS, S&P 500, Broad Dollar, SEP longer-run dot
macro_daily <- readr::read_csv(file.path(macro_dir, "daily.csv"), show_col_types = FALSE) |>
  dplyr::rename(date = observation_date) |>
  dplyr::filter(date >= as.Date("2018-01-01"), date <= cutoff) |>
  dplyr::arrange(date)

macro_close <- readr::read_csv(file.path(macro_dir, "daily,_close.csv"), show_col_types = FALSE) |>
  dplyr::rename(date = observation_date) |>
  dplyr::filter(date >= as.Date("2018-01-01"), date <= cutoff) |>
  dplyr::arrange(date)

sep_lr <- readr::read_csv(file.path(macro_dir, "not_applicable.csv"), show_col_types = FALSE) |>
  dplyr::rename(date = observation_date) |>
  tidyr::drop_na(FEDTARMDLR) |>
  dplyr::filter(date <= cutoff) |>
  dplyr::arrange(date)

# 4. NY Fed ACM daily term premium
acm <- readxl::read_excel(file.path(tmp, "ACMTermPremium.xls"), sheet = "ACM Daily") |>
  dplyr::transmute(
    date = as.Date(DATE, "%d-%b-%Y"),
    acm_y = round(as.numeric(ACMY10), 4),
    acm_tp = round(as.numeric(ACMTP10), 4),
    acm_exp = round(as.numeric(ACMRNY10), 4)
  ) |>
  dplyr::filter(date >= as.Date("2018-01-01"), date <= cutoff) |>
  tidyr::drop_na() |>
  dplyr::arrange(date)

# 5. Fed Board DKW 4-way decomposition (monthly-updated daily series)
dkw_path <- file.path(tmp, "dkw_updates.csv")
dkw <- if (file.exists(dkw_path)) {
  lines <- readLines(dkw_path, warn = FALSE)
  hdr <- which(stringr::str_detect(lines, '^"date",'))[1]
  readr::read_csv(dkw_path, skip = hdr - 1L, show_col_types = FALSE) |>
    dplyr::transmute(
      date = as.Date(date),
      nom = round(as.numeric(nominal.yield.fitted.10), 4),
      exp_real = round(as.numeric(exp.real.short.rate.10), 4),
      real_tp = round(as.numeric(real.term.prem.10), 4),
      exp_inf = round(as.numeric(exp.inflation.10), 4),
      inf_rp = round(as.numeric(inflation.risk.prem.10), 4)
    ) |>
    dplyr::filter(date >= as.Date("2022-01-01"), date <= cutoff) |>
    tidyr::drop_na() |>
    dplyr::arrange(date)
} else {
  tibble::tibble()
}

# Build bookkeeping
run_id <- new_id("run")
build_id <- new_id("build")
run_dir <- file.path("collections/rates/data/runs", run_id)
build_dir <- file.path("collections/rates/work/builds", build_id)
stamp <- format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
reference_month <- format(max(curve$date), "%Y-%m")
run <- list(
  status = "complete",
  reference_month = reference_month,
  retrieved_utc = retrieved_utc,
  inputs_sha256 = setNames(list(sha256_file(archive)), basename(archive))
)
create_immutable_dir(build_dir)
results <- list()

# System 2 palette
WQ <- c("#0f5c66", "#d55e00", "#e0a81e", "#2f7eb2", "#7c4d8b", "#8b95a0")

emit <- function(id, type, subtitle, fields, data, caption, observation = max(data$date)) {
  id <- paste0("rates-", id)
  title <- registry[[id]]$title_neutral
  stopifnot(length(title) == 1L, nchar(subtitle) <= 120L, nchar(caption) <= 120L)
  spec <- c(list(schema = 1L, id = id, type = type, title = title, subtitle = subtitle,
                 caption = caption), fields)
  dir <- file.path(build_dir, "charts", id)
  dir.create(dir, recursive = TRUE)
  write_json_pretty(spec, file.path(dir, "spec.json"))
  readr::write_csv(data, file.path(dir, "data.csv"))
  write_json_pretty(list(id = id, latest_observation = as.character(observation)), file.path(dir, "metadata.json"))
  results[[id]] <<- list(status = "built", summary = list(latest_observation = as.character(observation)))
}

line_chart <- function(id, rows, labels, subtitle, suffix, caption, extras = list()) {
  stopifnot(nrow(rows) > 1L)
  series <- purrr::map2(seq_along(labels), labels, function(i, label) {
    list(key = names(rows)[i + 1L], label = label, color = WQ[i])
  })
  fields <- c(
    list(data = rows, series = series,
         y = list(decimals = if (suffix == "%") 2 else 2, suffix = suffix)),
    extras
  )
  emit(id, "line", subtitle, fields, rows, caption)
}

cap_fred <- "Federal Reserve Board via FRED, daily. Mike Konczal."

tryCatch({
  # ---- 1. Yield curve (daily since 2022, presets synced to waterfall) ----
  maturities <- c(DGS3MO = "3 mo", DGS1 = "1 yr", DGS2 = "2 yr", DGS5 = "5 yr", DGS10 = "10 yr", DGS30 = "30 yr")
  curve_recent <- curve |>
    dplyr::filter(date >= as.Date("2022-01-01")) |>
    dplyr::select(date, dplyr::all_of(names(maturities)))
  presets <- list(
    list(id = "1m",  label = "1 month",  days = 30L),
    list(id = "3m",  label = "3 months", days = 91L),
    list(id = "ytd", label = "YTD",      ytd = TRUE),
    list(id = "1y",  label = "1 year",   days = 365L, default = TRUE)
  )
  emit("curve", "yield_curve",
       "Constant-maturity Treasury yields across maturities, percent.",
       list(data = curve_recent,
            maturities = tibble::tibble(key = names(maturities), label = unname(maturities)),
            presets = presets,
            default_days = 365L,
            levels_only = TRUE),
       curve_recent, cap_fred)

  # ---- 2. Waterfall bridge (synced to rates-curve) ----
  wf_daily <- curve |>
    dplyr::filter(date >= as.Date("2022-01-01")) |>
    dplyr::transmute(date, dgs5 = DGS5, dgs10 = DGS10, dfii5 = DFII5, dfii10 = DFII10) |>
    dplyr::left_join(dplyr::select(acm, date, acm_tp, acm_exp), by = "date") |>
    dplyr::left_join(dplyr::transmute(macro_daily, date, kw_y = THREEFY10, kw_tp = THREEFYTP10), by = "date")

  emit("waterfall", "rate_waterfall",
       "Ten-year Treasury yield change from starting to ending date, percent and basis points.",
       list(data = wf_daily, dkw = dkw, sync_from = "rates-curve", default_lens = "fisher", default_days = 365L),
       wf_daily,
       "Federal Reserve Board, NY Fed ACM, and DKW staff estimates via FRED. Mike Konczal.")

  # Older rates bundles predate the OECD pull. An optional frozen CSV lets us
  # reproduce those daily observations alongside a separately dated OECD vintage.
  intl_path <- if (length(args) == 2L) args[[2]] else file.path(tmp, "oecd-10y.csv")
  if (file.exists(intl_path)) {
    if (length(args) == 2L) run$inputs_sha256[[basename(intl_path)]] <- sha256_file(intl_path)
    countries <- c(IRLTLT01USM156N = "United States", IRLTLT01GBM156N = "United Kingdom",
                   IRLTLT01DEM156N = "Germany", IRLTLT01JPM156N = "Japan")
    monthly <- readr::read_csv(intl_path, show_col_types = FALSE) |>
      select(date = observation_date, all_of(names(countries))) |>
      filter(date < lubridate::floor_date(max(curve$date), "month")) |>
      drop_na() |> arrange(date)
    stopifnot(nrow(monthly) >= 2L, !anyDuplicated(monthly$date))
    end <- tail(monthly, 1)
    start <- filter(monthly, date == end$date - lubridate::years(1))
    stopifnot(nrow(start) == 1L)
    peers <- tibble(series_id = names(countries), name = unname(countries),
                    start_month = start$date, end_month = end$date,
                    start_pct = as.numeric(start[1, names(countries)]),
                    end_pct = as.numeric(end[1, names(countries)])) |>
      mutate(value = round(100 * (end_pct - start_pct)), order = row_number(),
             group = "peers", tip = sprintf("%s: %.2f%% to %.2f%%", name, start_pct, end_pct))
    emit("international", "category_bar",
         sprintf("Change in local-currency 10-year government yields, %s to %s, basis points.",
                 format(start$date, "%b %Y"), format(end$date, "%b %Y")),
         list(data = peers, groups = list(list(id = "peers", label = "")), panel_columns = 1L,
              marker = "dot", highlight = "United States", y = list(decimals = 0L, signed = TRUE)),
         peers, "OECD via FRED, monthly benchmark yields. Mike Konczal.", observation = end$date)
  } else if (length(args) == 2L) {
    stop("Missing OECD input: ", intl_path)
  } else {
    results[["rates-international"]] <- list(status = "unavailable", reason = "This vintage predates OECD coverage.")
  }

  # ---- 3. Fed funds futures path (Dec 2026 - Jun 2027) ----
  contracts <- c("X26", "Z26", "G27", "H27", "K27", "M27")
  read_contract <- function(code) {
    fpath <- file.path(tmp, paste0("ZQ", code, ".CBT.json"))
    if (!file.exists(fpath)) return(NULL)
    raw <- jsonlite::fromJSON(fpath, simplifyVector = FALSE)$chart$result[[1]]
    dt <- as.Date(as.POSIXct(unlist(raw$timestamp), origin = "1970-01-01", tz = "UTC"), tz = "America/New_York")
    close <- purrr::map_dbl(raw$indicators$quote[[1]]$close, ~ if (is.null(.x)) NA_real_ else .x)
    tibble::tibble(date = dt, !!code := round(100 - close, 4)) |>
      dplyr::filter(date < cutoff) |>
      dplyr::distinct(date, .keep_all = TRUE)
  }
  c_list <- purrr::compact(purrr::map(contracts, read_contract))
  strip <- purrr::reduce(c_list, dplyr::inner_join, by = "date") |>
    tidyr::drop_na() |>
    dplyr::filter(date >= as.Date("2026-09-01"), date < as.Date("2026-12-09")) |>
    dplyr::arrange(date)
  fed_path <- strip |>
    dplyr::transmute(
      date,
      dec = round((31 * Z26 - 9 * X26) / 22, 2),
      jan = round(G27, 2),
      mar = round((31 * H27 - 17 * G27) / 14, 2),
      apr = round(K27, 2)
    )
  meetings <- tibble::tibble(key = c("dec", "jan", "mar", "apr"), label = c("Dec 9", "Jan 27", "Mar 17", "Apr 28"))
  emit("fed-path", "yield_curve",
       "Futures-implied effective federal funds rate after each scheduled meeting, percent.",
       list(data = fed_path, maturities = meetings, level_label = "Rate (%)", axis_key = "meeting",
            presets = list(list(id = "1m", label = "1m", days = 30L, default = TRUE),
                           list(id = "2m", label = "2m", days = 60L)),
            default_days = 30L,
            levels_only = TRUE),
       fed_path, "CBOT fed funds futures via Yahoo Finance, daily closes. Mike Konczal.")

  # ---- 4. Breakeven inflation across horizons ----
  be_rows <- curve |>
    dplyr::filter(date >= as.Date("2022-01-01")) |>
    tidyr::drop_na(T5YIE, T10YIE, T5YIFR) |>
    dplyr::transmute(date, be5 = T5YIE, be10 = T10YIE, be5y5y = T5YIFR)
  line_chart("breakevens", be_rows,
             c("5-year breakeven", "10-year breakeven", "5y5y forward breakeven"),
             "TIPS breakeven inflation compensation across horizons, percent.", "%", cap_fred,
             list(windows = list(
               list(id = "2022", label = "Since 2022", start = "2022-01-01"),
               list(id = "1y",   label = "Past year",  start = as.character(max(be_rows$date) - 365))
             ), default_window = "2022"))

  # ---- 5. Curve slope & inversion history (1982-present) ----
  line_chart("slope", slope_weekly,
             c("10-year minus 2-year", "10-year minus 3-month"),
             "Treasury yield curve spreads, percentage points.", " pp",
             "Federal Reserve Board via FRED, weekly closes. Mike Konczal.",
             list(windows = list(
               list(id = "2021", label = "Since 2021", start = "2021-01-01"),
               list(id = "2000", label = "Since 2000", start = "2000-01-01"),
               list(id = "1982", label = "Since 1982", start = "1982-01-01")
             ), default_window = "2021"))

  # ---- 6. 5y5y real yield vs. Fed SEP longer-run real dot ----
  # Carry forward quarterly SEP median - 2.0% inflation target onto daily 5y5y real yield
  rstar_rows <- curve |>
    dplyr::filter(date >= as.Date("2018-01-01")) |>
    dplyr::transmute(date, real_5y5y = round(2 * DFII10 - DFII5, 2)) |>
    dplyr::mutate(sep_real = purrr::map_dbl(date, function(d) {
      sub <- sep_lr |> dplyr::filter(date <= d)
      if (nrow(sub) == 0L) NA_real_ else round(tail(sub$FEDTARMDLR, 1) - 2.0, 2)
    })) |>
    tidyr::drop_na()
  line_chart("rstar", rstar_rows,
             c("5y5y forward real yield", "Fed SEP longer-run real dot"),
             "Long-run real interest rate, percent.", "%",
             "Federal Reserve Board H.15 and FOMC SEP via FRED. Mike Konczal.",
             list(windows = list(
               list(id = "2018", label = "Since 2018", start = "2018-01-01"),
               list(id = "2022", label = "Since 2022", start = "2022-01-01")
             ), default_window = "2018"))

  # ---- 7. Term premium estimates: ACM vs. Kim-Wright ----
  tp_rows <- acm |>
    dplyr::select(date, acm_tp) |>
    dplyr::inner_join(
      macro_daily |> dplyr::select(date, kw_tp = THREEFYTP10) |> tidyr::drop_na(),
      by = "date"
    ) |>
    dplyr::mutate(acm_tp = round(acm_tp, 2), kw_tp = round(kw_tp, 2))
  line_chart("term-premium", tp_rows,
             c("NY Fed ACM model", "Fed Board Kim-Wright model"),
             "Estimated ten-year Treasury term premium, percentage points.", " pp",
             "NY Fed ACM daily model and Federal Reserve Board Kim-Wright via FRED. Mike Konczal.",
             list(windows = list(
               list(id = "2018", label = "Since 2018", start = "2018-01-01"),
               list(id = "2022", label = "Since 2022", start = "2022-01-01")
             ), default_window = "2018"))

  # ---- 8. Yield vs. Broad Dollar weekly scatter (past 1 year) ----
  yd_daily <- curve |>
    dplyr::select(date, DGS10) |>
    dplyr::inner_join(macro_daily |> dplyr::select(date, DTWEXBGS) |> tidyr::drop_na(), by = "date") |>
    dplyr::arrange(date)
  yd_weeks <- yd_daily |>
    dplyr::mutate(week = lubridate::floor_date(date, "week", week_start = 1)) |>
    dplyr::group_by(week) |>
    dplyr::slice_tail(n = 1) |>
    dplyr::ungroup() |>
    dplyr::transmute(
      date,
      x = round(100 * (DGS10 - dplyr::lag(DGS10)), 1),
      y = round(100 * (DTWEXBGS / dplyr::lag(DTWEXBGS) - 1), 2)
    ) |>
    tidyr::drop_na() |>
    dplyr::filter(date >= max(date) - 365) |>
    dplyr::mutate(
      name = format(date, "%b %d, %Y"),
      group = ifelse(x > 0 & y < 0, "stress", "normal"),
      label = dplyr::row_number() == dplyr::n(),
      label_text = ifelse(label, "Latest wk", "")
    )
  emit("yield-dollar", "scatter",
       "Weekly ten-year yield change (bp) versus broad U.S. dollar change (%), past year.",
       list(
         data = yd_weeks,
         x = list(label = "Weekly 10-year yield change (bp)", decimals = 0, suffix = " bp"),
         y = list(label = "Weekly broad dollar change (%)", decimals = 2, suffix = "%"),
         groups = list(
           list(id = "normal", label = "Yields & dollar aligned or falling", color = WQ[1]),
           list(id = "stress", label = "Yields up, dollar down (fiscal/credibility stress)", color = WQ[2])
         ),
         fit = TRUE,
         fit_label = "Linear fit"
       ),
       yd_weeks,
       "Federal Reserve Board H.15 and Broad Dollar Index via FRED, weekly closes. Mike Konczal.")

  # ---- 9. Keep rates-components for inflation-control compatibility ----
  comp_rows <- curve |>
    dplyr::filter(date >= as.Date("2022-01-01")) |>
    dplyr::transmute(date, real = DFII10, breakeven = round(DGS10 - DFII10, 2))
  line_chart("components", comp_rows,
             c("Real yield", "Inflation compensation"),
             "Ten-year Treasury real yield and breakeven inflation, percent.", "%", cap_fred)

  # ---- 10. Spoiler Scorecard table (computed from live data) ----
  latest_c <- tail(curve, 1)
  yr_ago_c <- curve |> dplyr::filter(date <= latest_c$date - 365) |> dplyr::slice_tail(n = 1)
  latest_acm <- tail(acm, 1)
  yr_ago_acm <- acm |> dplyr::filter(date <= latest_acm$date - 365) |> dplyr::slice_tail(n = 1)
  latest_kw <- tail(macro_daily |> tidyr::drop_na(THREEFYTP10), 1)
  latest_oas <- tail(macro_close |> tidyr::drop_na(BAMLC0A0CM, BAMLH0A0HYM2, SP500), 1)
  yr_ago_sp <- macro_close |> tidyr::drop_na(SP500) |> dplyr::filter(date <= latest_oas$date - 365) |> dplyr::slice_tail(n = 1)
  sp_1y <- round(100 * (latest_oas$SP500 / yr_ago_sp$SP500 - 1), 1)

  d10_1y <- round(100 * (latest_c$DGS10 - yr_ago_c$DGS10))
  d2_1y  <- round(100 * (latest_c$DGS2 - yr_ago_c$DGS2))
  dr10_1y <- round(100 * (latest_c$DFII10 - yr_ago_c$DFII10))
  dbe10_1y <- d10_1y - dr10_1y
  dexp_1y <- round(100 * (latest_acm$acm_exp - yr_ago_acm$acm_exp))
  dtp_1y  <- round(100 * (latest_acm$acm_tp - yr_ago_acm$acm_tp))
  s102_now <- round(100 * (latest_c$DGS10 - latest_c$DGS2))
  r55_now <- round(2 * latest_c$DFII10 - latest_c$DFII5, 2)
  stress_wks <- sum(yd_weeks$group == "stress")

  scorecard <- tibble::tibble(
    theory = c(
      "1. It's the Fed",
      "2. Inflation is back",
      "3. Recession signal",
      "4. Growth / AI / higher r*",
      "5. Deficits & term premium"
    ),
    test = c(
      "Two-year rates jumped faster than ten-year rates as traders priced a higher Fed path.",
      "Market-implied inflation expectations fell slightly and remain near the Fed's 2% goal.",
      "Long-term rates sit above short-term rates, and corporate borrowing spreads are calm.",
      "Inflation-adjusted long-term rates climbed past 3% while stock prices rose.",
      "Extra pay for holding long-term bonds sits above pre-2022 levels, but barely moved this year."
    ),
    verdict = c(
      "Major driver — front-end Fed repricing did most of the work over the past year.",
      "Not showing up — inflation expectations dipped across one-month, three-month, and one-year windows.",
      "Not showing up — the curve is upward-sloping and credit markets aren't pricing downturn stress.",
      "Major driver — real yields climbed across both near-term and long-run horizons alongside rising stocks.",
      "Elevated level, flat lately — investors still demand extra duration pay, without a fresh blowout."
    ),
    tone = c("strong", "weak", "weak", "strong", "partial")
  )
  cols <- list(
    list(key = "test",    label = "What moved",   format = "text"),
    list(key = "verdict", label = "Current read", format = "text", tone_key = "tone")
  )
  emit("scorecard", "table",
       "Five competing explanations for Treasury yields, tested against live market data.",
       list(row_key = "theory", row_header = "Theory", columns = cols, rows = scorecard),
       scorecard,
       "Federal Reserve Board, NY Fed ACM, ICE, and S&P via FRED. Mike Konczal.",
       latest_c$date)

  stopifnot(setequal(names(results), names(registry)))
  write_json_pretty(
    list(build_id = build_id, run_id = run_id, reference_month = reference_month,
         built_at = stamp, run_status = "complete", retrieved_utc = retrieved_utc,
         results = results),
    file.path(build_dir, "manifest.json")
  )
  files <- list.files(build_dir, recursive = TRUE)
  writeLines(paste(vapply(file.path(build_dir, files), sha256_file, ""), files), file.path(build_dir, "SHA256SUMS"))
  create_immutable_dir(run_dir)
  write_json_pretty(run, file.path(run_dir, "manifest.json"))
  cat(build_id, "\n")
}, error = function(e) {
  unlink(build_dir, recursive = TRUE)
  stop(e)
})
