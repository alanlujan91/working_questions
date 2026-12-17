# CPS gross-flows family (group G5). One file, dispatching on chart$id:
#   jobs-flows-four-types     (legacy 10_flows_4_types.R, bars + four lines; divides by CURRENT labor force)
#   jobs-u-to-nlf             (legacy 10_flows_4_types.R, unemployed -> not in LF)
#   jobs-flow-contributions   (legacy scripts/flows_data.R + 10b chart 3; exact decomposition of du)
#   jobs-tub-unemployment / jobs-tub-laborforce  (legacy 10c charts 1-2; in vs out, 3-month averages)
# Data-layer statements (the `dat` mutate pipeline, hazards) are copied from legacy
# scripts/flows_data.R (working-tree sha256 in collections/jobs/support/legacy_snapshot/SHA256SUMS_g5.txt).
# Pure functions of the supplied long table: no network, no files, no globals.

FLOW_IDS  <- c(EE = "LNS17000000", UE = "LNS17100000", NE = "LNS17200000", MI_E = "LNS17300000",
               EU = "LNS17400000", UU = "LNS17500000", NU = "LNS17600000", MI_U = "LNS17700000",
               EN = "LNS17800000", UN = "LNS17900000", NN = "LNS18000000", MI_N = "LNS18100000")
STOCK_IDS <- c(E = "LNS12000000", U = "LNS13000000", LF = "LNS11000000", N = "LNS15000000")

# No October household survey in 2025: CPS stocks missing 2025-10; gross flows (which
# match consecutive months) missing 2025-10 AND 2025-11. Explicit, never interpolated.
KNOWN_STOCK_GAPS <- as.Date("2025-10-01")
KNOWN_FLOW_GAPS  <- as.Date(c("2025-10-01", "2025-11-01"))
RECON_TOL_K      <- 3     # thousands. Observed max |gap| since 1990 is 2 (rounding of 4 flows); bound ~2.5.
CHECK_FROM       <- as.Date("2019-01-01")   # covers every displayed window and the 2019 benchmark

FLOW_LEVELS <- c("Employed to Unemployed", "Not in LF to Unemployed", "Employed to Not in LF",
                 "Unemployed to Employed", "Unemployed to Not in LF", "Not in LF to Employed",
                 "Population / sample margin")

# ---- data layer -----------------------------------------------------------------------

# wide: calendar-complete table with columns date + series IDs (to_wide_calendar output).
flows_data_calc <- function(wide) {
  nm <- c(setNames(names(FLOW_IDS), FLOW_IDS), setNames(names(STOCK_IDS), STOCK_IDS))
  w <- wide
  names(w)[match(names(nm), names(w))] <- nm[names(w)[match(names(nm), names(w))]]
  flows_raw  <- w[, c("date", names(FLOW_IDS))]
  stocks_raw <- w[, c("date", names(STOCK_IDS))]
  # Legacy builds from rows that exist in the flows response (first row Feb 1990).
  flows_raw <- flows_raw[flows_raw$date >= as.Date("1990-02-01"), ]

  dat <- flows_raw |>
    dplyr::left_join(stocks_raw, by = "date") |>
    dplyr::arrange(date) |>
    dplyr::mutate(
      contiguous = !is.na(dplyr::lag(date)) & round(as.numeric(date - dplyr::lag(date)) / 30.4) == 1,
      LF = E + U, POP = E + U + N, u = U / LF, lfpr = LF / POP,
      u_lag = dplyr::lag(U) / dplyr::lag(LF),
      dU = U - dplyr::lag(U), dE = E - dplyr::lag(E), dN = N - dplyr::lag(N), dLF = LF - dplyr::lag(LF),
      r_U = dU - (EU + NU - UE - UN), r_E = dE - (UE + NE - EU - EN),
      r_N = dN - (EN + UN - NE - NU), r_LF = dLF - (NE + NU - EN - UN),
      `Employed to Unemployed` = EU / LF, `Unemployed to Employed` = -UE / LF,
      `Not in LF to Unemployed` = (1 - u_lag) * NU / LF, `Unemployed to Not in LF` = -(1 - u_lag) * UN / LF,
      `Employed to Not in LF` = u_lag * EN / LF, `Not in LF to Employed` = -u_lag * NE / LF,
      `Population / sample margin` = ((1 - u_lag) * r_U - u_lag * r_E) / LF,
      du_act = u - u_lag
    ) |>
    dplyr::mutate(dplyr::across(c(dplyr::all_of(FLOW_LEVELS), du_act, dU, dE, dN, dLF, r_U, r_E, r_N, r_LF),
                                ~ dplyr::if_else(contiguous, .x, NA_real_)))
  rates <- dat |>
    dplyr::transmute(date, contiguous,
                     f_UE = UE / dplyr::lag(U), f_UN = UN / dplyr::lag(U),
                     s_EU = EU / dplyr::lag(E), s_EN = EN / dplyr::lag(E),
                     e_NU = NU / dplyr::lag(N), e_NE = NE / dplyr::lag(N)) |>
    dplyr::mutate(dplyr::across(-c(date, contiguous), ~ dplyr::if_else(contiguous, .x, NA_real_)))
  list(dat = dat, rates = rates, flows_raw = flows_raw, stocks_raw = stocks_raw,
       latest = max(dat$date[!is.na(dat$du_act)]))
}

# ---- source-quality enforcement -------------------------------------------------------
# Returns data.frame(level, check, message, value). level == "error" => the chart cannot be current.
flow_source_checks <- function(wide, ref_date = NULL) {
  nm_f <- FLOW_IDS; nm_s <- STOCK_IDS
  w <- wide[wide$date >= CHECK_FROM, ]
  out <- list(); add <- function(level, check, msg, value = NA_real_)
    out[[length(out) + 1]] <<- data.frame(level = level, check = check, message = msg, value = value, stringsAsFactors = FALSE)
  missing_cols <- setdiff(c(nm_f, nm_s), names(wide))
  if (length(missing_cols)) { add("error", "missing_series", paste("Missing series:", paste(missing_cols, collapse = ", "))); return(dplyr::bind_rows(out)) }
  fl <- as.matrix(w[, nm_f]); st <- as.matrix(w[, nm_s])
  # 1. completeness: a month has ALL 12 flows or NONE (partial = error); empty months must be known gaps.
  n_f <- rowSums(!is.na(fl)); partial <- w$date[n_f > 0 & n_f < 12]
  if (length(partial)) add("error", "partial_flow_month", paste("Some but not all flows present:", paste(format(partial, "%Y-%m"), collapse = ", ")))
  empty_f <- w$date[n_f == 0]; bad <- setdiff(empty_f, KNOWN_FLOW_GAPS)
  if (length(bad)) add("error", "unexpected_flow_gap", paste("Flows missing for non-gap months:", paste(format(as.Date(bad, origin = "1970-01-01"), "%Y-%m"), collapse = ", ")))
  n_s <- rowSums(!is.na(st)); partial_s <- w$date[n_s > 0 & n_s < 4]
  if (length(partial_s)) add("error", "partial_stock_month", paste("Some but not all stocks present:", paste(format(partial_s, "%Y-%m"), collapse = ", ")))
  bad_s <- setdiff(w$date[n_s == 0], KNOWN_STOCK_GAPS)
  if (length(bad_s)) add("error", "unexpected_stock_gap", paste("Stocks missing for non-gap months:", paste(format(as.Date(bad_s, origin = "1970-01-01"), "%Y-%m"), collapse = ", ")))
  last <- max(wide$date[!is.na(wide[[nm_s[["E"]]]])])
  if (!is.null(ref_date) && last < ref_date) add("error", "stale_stocks", sprintf("Latest stocks %s, reference %s", format(last, "%Y-%m"), format(ref_date, "%Y-%m")))
  last_row <- wide[wide$date == last, ]
  if (any(is.na(last_row[, nm_f]))) add("error", "latest_flows_missing", paste("Flows missing for latest stock month", format(last, "%Y-%m")))
  # 2. INDEPENDENT stock reconciliation: flows (incl. marginal inflows) vs published stock series.
  both <- !is.na(w[[nm_f[["EE"]]]]) & !is.na(w[[nm_s[["E"]]]])
  g <- data.frame(
    gE  = (w[[nm_f[["EE"]]]] + w[[nm_f[["UE"]]]] + w[[nm_f[["NE"]]]] + w[[nm_f[["MI_E"]]]]) - w[[nm_s[["E"]]]],
    gU  = (w[[nm_f[["EU"]]]] + w[[nm_f[["UU"]]]] + w[[nm_f[["NU"]]]] + w[[nm_f[["MI_U"]]]]) - w[[nm_s[["U"]]]],
    gN  = (w[[nm_f[["EN"]]]] + w[[nm_f[["UN"]]]] + w[[nm_f[["NN"]]]] + w[[nm_f[["MI_N"]]]]) - w[[nm_s[["N"]]]],
    gLF = (w[[nm_s[["E"]]]] + w[[nm_s[["U"]]]]) - w[[nm_s[["LF"]]]])[both | !is.na(w[[nm_s[["E"]]]]), ]
  g$gLF[is.na(g$gE)] <- g$gLF[is.na(g$gE)]
  for (k in names(g)) { x <- g[[k]]; x <- x[!is.na(x)]
    if (length(x) && max(abs(x)) > RECON_TOL_K) add("error", paste0("reconcile_", k), sprintf("max |gap| %.0fk exceeds %dk tolerance", max(abs(x)), RECON_TOL_K), max(abs(x)))
    else add("info", paste0("reconcile_", k), sprintf("max |gap| %.0fk over %d months", if (length(x)) max(abs(x)) else NA, length(x)), if (length(x)) max(abs(x)) else NA) }
  dplyr::bind_rows(out)
}

stop_on_errors <- function(f) {
  e <- f[f$level == "error", ]
  if (nrow(e)) stop("Source-quality checks failed: ", paste(paste0(e$check, " (", e$message, ")"), collapse = "; "), call. = FALSE)
  invisible(f)
}

# Identity check on the exact decomposition. Returns max error in pp.
decomposition_error_pp <- function(dat) {
  d <- dat[!is.na(dat$du_act), ]
  max(abs(rowSums(d[, FLOW_LEVELS]) - d$du_act)) * 100
}

# ---- shared spec helpers -------------------------------------------------------------
NAVY <- "#2c3254"; RED <- "#a4322c"; GREEN <- "#20705a"; ORANGE <- "#e08b3c"; BLUE <- "#4a7fb5"; GREY <- "#8d8b7f"
nz <- function(x, d = 4) if (is.na(x)) NULL else round(x, d)
month_phrase <- function(d) format(d, "%B %Y")
gap_note <- function() "No October 2025 household survey: stocks missing for October 2025, gross flows missing for October and November 2025 (never interpolated)."

# Rolling mean of k that never spans a calendar gap: restarts after any missing/non-consecutive month.
roll_in_runs <- function(date, x, k = 3) {
  out <- rep(NA_real_, length(x)); run_id <- cumsum(c(TRUE, round(as.numeric(diff(date)) / 30.4) != 1) | c(TRUE, is.na(x[-1])))
  for (r in unique(run_id)) { idx <- which(run_id == r & !is.na(x)); if (length(idx) >= k)
    for (i in k:length(idx)) if (all(diff(date[idx[(i - k + 1):i]]) < 40)) out[idx[i]] <- mean(x[idx[(i - k + 1):i]]) }
  out
}


# Completeness check for charts that load only a subset of the series: every requested flow
# series is missing only in known gap months; every requested stock only in known stock gaps;
# and the latest month is present in all of them.
basic_flow_checks <- function(wide, ref_date = NULL) {
  ids <- setdiff(names(wide), "date"); out <- list()
  add <- function(check, msg) out[[length(out) + 1]] <<- data.frame(level = "error", check = check, message = msg, value = NA_real_, stringsAsFactors = FALSE)
  for (id in ids) {
    known <- if (id %in% FLOW_IDS) KNOWN_FLOW_GAPS else KNOWN_STOCK_GAPS
    first <- min(wide$date[!is.na(wide[[id]])]); x <- wide[wide$date >= first & wide$date >= CHECK_FROM, ]
    bad <- setdiff(x$date[is.na(x[[id]])], known)
    if (length(bad)) add("unexpected_gap", sprintf("%s missing for non-gap months: %s", id, paste(format(as.Date(bad, origin = "1970-01-01"), "%Y-%m"), collapse = ", ")))
    lastobs <- max(wide$date[!is.na(wide[[id]])])
    if (!is.null(ref_date) && lastobs < ref_date) add("stale", sprintf("%s latest %s, reference %s", id, format(lastobs, "%Y-%m"), format(ref_date, "%Y-%m")))
  }
  if (length(out)) dplyr::bind_rows(out) else data.frame(level = character(), check = character(), message = character(), value = numeric())
}

# ---- chart builders ------------------------------------------------------------------

build_chart <- function(long, chart, cfg, run) {
  ids <- vapply(chart$series, \(s) s$id, character(1))
  wide <- to_wide_calendar(long, ids)
  ref  <- if (!is.null(run$reference_month)) as.Date(paste0(run$reference_month, "-01")) else NULL
  switch(chart$id,
    "jobs-flow-contributions" = build_contributions(wide, chart, cfg, ref),
    "jobs-flows-four-types"   = build_four_types(wide, chart, cfg, ref),
    "jobs-u-to-nlf"           = build_u_to_nlf(wide, chart, cfg, ref),
    "jobs-tub-unemployment"   = build_tub(wide, chart, cfg, ref, "u"),
    "jobs-tub-laborforce"     = build_tub(wide, chart, cfg, ref, "lf"),
    stop("flows.R has no builder for ", chart$id))
}

build_contributions <- function(wide, chart, cfg, ref) {
  checks <- stop_on_errors(flow_source_checks(wide, ref))
  fd <- flows_data_calc(wide); dat <- fd$dat; latest <- fd$latest
  err <- decomposition_error_pp(dat)
  if (err >= 1e-9) stop("Decomposition does not reproduce the actual change (max err ", signif(err, 3), " pp)", call. = FALSE)
  ch <- dat |> dplyr::transmute(date,
    eu = `Employed to Unemployed`, nu = `Not in LF to Unemployed`, ue = `Unemployed to Employed`,
    un = `Unemployed to Not in LF`,
    rem = `Employed to Not in LF` + `Not in LF to Employed` + `Population / sample margin`, du = du_act)
  # the five stacked pieces must still reproduce the change exactly (legacy tolerance 1e-15 on fractions)
  stack_err <- max(abs(rowSums(ch[, c("eu", "nu", "ue", "un", "rem")]) - ch$du), na.rm = TRUE)
  if (stack_err >= 1e-12) stop("Stacked channels do not sum to the change (", signif(stack_err, 3), ")", call. = FALSE)
  d <- ch[ch$date >= as.Date("2022-01-01"), ]
  L <- dat[dat$date == latest, ]
  resid_pp <- 100 * L$`Population / sample margin`
  win_resid <- dat |> dplyr::filter(date >= CHECK_FROM, !is.na(du_act)) |> dplyr::pull(`Population / sample margin`)
  recon_max <- max(checks$value[grepl("^reconcile_", checks$check)], na.rm = TRUE)
  pal <- list(RED, ORANGE, GREEN, BLUE, GREY)
  cur <- d[d$date == latest, ]
  spec <- list(schema = 1L, id = chart$id, type = "stacked_column",
    title = chart$title_neutral,
    subtitle = sprintf("%s: the unemployment rate changed %+.2f pp (%.2f%% to %.2f%%). Employed to unemployed %+.2f, not in LF to unemployed %+.2f, unemployed to employed %+.2f, unemployed to not in LF %+.2f, remainder %+.2f pp.",
                       month_phrase(latest), 100 * cur$du, 100 * L$u_lag, 100 * L$u, 100 * cur$eu, 100 * cur$nu, 100 * cur$ue, 100 * cur$un, 100 * cur$rem),
    caption = paste0("BLS CPS gross flows, seasonally adjusted; exact decomposition of the monthly change in u = U / (E + U). Flows are divided by the current labor force, with the ",
                     "two non-unemployment flows weighted by the lagged unemployment rate. Remainder = employed to not in LF + not in LF to employed + population/sample margin (",
                     sprintf("%+.2f pp in %s; largest absolute margin since 2019: %.2f pp", resid_pp, month_phrase(latest), 100 * max(abs(win_resid), na.rm = TRUE)),
                     "). ", gap_note(), " Transitions are not a direct measure of layoffs. ", cfg$display$byline, "."),
    series = list(
      list(key = "eu", label = "Employed to unemployed", color = pal[[1]]),
      list(key = "nu", label = "Not in LF to unemployed", color = pal[[2]]),
      list(key = "ue", label = "Unemployed to employed", color = pal[[3]]),
      list(key = "un", label = "Unemployed to not in LF", color = pal[[4]]),
      list(key = "rem", label = "Remainder (employment/non-participation flows, population margin)", color = pal[[5]])),
    overlay_lines = list(list(key = "du", label = "Change in the unemployment rate", color = NAVY, width = 2.6)),
    y = list(suffix = " pp", decimals = 2, signed = TRUE, zero = TRUE),
    windows = list(list(id = "1y", label = "1 Year", months = 12), list(id = "2y", label = "2 Years", months = 24),
                   list(id = "2022", label = "Since Jan 2022", start = "2022-01-01")),
    default_window = "1y",
    data = lapply(seq_len(nrow(d)), \(i) list(date = format(d$date[i]), eu = nz(100 * d$eu[i]), nu = nz(100 * d$nu[i]),
      ue = nz(100 * d$ue[i]), un = nz(100 * d$un[i]), rem = nz(100 * d$rem[i]), du = nz(100 * d$du[i]))))
  list(spec = spec,
       csv = data.frame(date = d$date, employed_to_unemployed_pp = 100 * d$eu, not_in_lf_to_unemployed_pp = 100 * d$nu,
                        unemployed_to_employed_pp = 100 * d$ue, unemployed_to_not_in_lf_pp = 100 * d$un,
                        remainder_pp = 100 * d$rem, change_in_unemployment_rate_pp = 100 * d$du),
       summary = list(latest_observation = format(latest, "%Y-%m"), du_pp = round(100 * cur$du, 3),
                      decomposition_max_error_pp = signif(err, 3), stock_reconciliation_max_gap_k = recon_max,
                      latest_margin_residual_pp = round(resid_pp, 3), max_abs_margin_since_2019_pp = round(100 * max(abs(win_resid), na.rm = TRUE), 3)))
}

build_four_types <- function(wide, chart, cfg, ref) {
  # Legacy 10_flows_4_types.R: four gross flows / CURRENT published labor force (LNS11000000);
  # UE and UN sign-flipped; bars = monthly change in unrate = LNS13000000 / LNS11000000.
  stop_on_errors(basic_flow_checks(wide, ref))
  w <- wide; names(w)[names(w) == "LNS11000000"] <- "lf_level"; names(w)[names(w) == "LNS13000000"] <- "U_lvl"
  w$unrate <- w$U_lvl / w$lf_level
  w$u_change <- w$unrate - dplyr::lag(w$unrate)       # row-lag on a calendar-complete table: never bridges a gap
  d <- w[lubridate::year(w$date) >= 2024, ]
  mk <- function(id, sign) sign * d[[id]] / d$lf_level
  d$ue <- mk("LNS17100000", -1); d$eu <- mk("LNS17400000", 1); d$nu <- mk("LNS17600000", 1); d$un <- mk("LNS17900000", -1)
  have <- d$date[!is.na(d$eu)]; latest <- max(have); cur <- d[d$date == latest, ]
  pal <- c("#1B9E77", "#D95F02", "#7570B3", "#E7298A")  # brewer Dark2, in legacy factor order
  spec <- list(schema = 1L, id = chart$id, type = "column",
    title = chart$title_neutral,
    subtitle = sprintf("%s: unemployment rate %+.2f pp. Flows as a percent of the labor force: employed to unemployed %.2f%%, not in LF to unemployed %.2f%%, unemployed to employed %.2f%%, unemployed to not in LF %.2f%%.",
                       month_phrase(latest), 100 * cur$u_change, 100 * cur$eu, 100 * cur$nu, 100 * cur$ue, 100 * cur$un),
    caption = paste0("BLS CPS, seasonally adjusted. Bars: monthly change in the unemployment rate (percentage points). Lines: gross flows as a percent of the current labor force; outflows from unemployment are negative. ",
                     "Marginal inflows to unemployment are not shown but account for small discrepancies. ", gap_note(), " ", cfg$display$byline, "."),
    series = list(list(key = "du", label = "Change in the unemployment rate", color = NAVY, suffix = " pp", decimals = 2, signed = TRUE)),
    overlay_lines = list(
      list(key = "eu", label = "Employed to unemployed", color = pal[1], suffix = "%", decimals = 2, signed = TRUE),
      list(key = "nu", label = "Not in LF to unemployed", color = pal[2], suffix = "%", decimals = 2, signed = TRUE),
      list(key = "ue", label = "Unemployed to employed", color = pal[3], suffix = "%", decimals = 2, signed = TRUE),
      list(key = "un", label = "Unemployed to not in LF", color = pal[4], suffix = "%", decimals = 2, signed = TRUE)),
    y = list(suffix = "%", decimals = 2, zero = TRUE),
    windows = list(list(id = "1y", label = "1 Year", months = 12), list(id = "2024", label = "Since Jan 2024", start = "2024-01-01")),
    default_window = "2024",
    data = lapply(seq_len(nrow(d)), \(i) list(date = format(d$date[i]), du = nz(100 * d$u_change[i]),
      eu = nz(100 * d$eu[i]), nu = nz(100 * d$nu[i]), ue = nz(100 * d$ue[i]), un = nz(100 * d$un[i]))))
  list(spec = spec,
       csv = data.frame(date = d$date, change_in_unemployment_rate_pp = 100 * d$u_change, employed_to_unemployed_pct_lf = 100 * d$eu,
                        not_in_lf_to_unemployed_pct_lf = 100 * d$nu, unemployed_to_employed_pct_lf = 100 * d$ue, unemployed_to_not_in_lf_pct_lf = 100 * d$un),
       summary = list(latest_observation = format(latest, "%Y-%m"), du_pp = round(100 * cur$u_change, 3),
                      eu_pct_lf = round(100 * cur$eu, 3), un_pct_lf = round(100 * cur$un, 3)))
}

build_u_to_nlf <- function(wide, chart, cfg, ref) {
  stop_on_errors(basic_flow_checks(wide, ref))
  w <- wide; d <- trim_leading_all_na(data.frame(date = w$date, value = w$LNS17900000 / w$LNS11000000), "value")
  latest <- max(d$date[!is.na(d$value)]); v <- d$value[d$date == latest]
  min_yr <- as.integer(format(min(d$date[!is.na(d$value)]), "%Y"))
  wins <- append_history_windows(list(list(id = "1y", label = "1 Year", months = 12),
                                      list(id = "2024", label = "Since Jan 2024", start = "2024-01-01"),
                                      list(id = "2022", label = "Since Jan 2022", start = "2022-01-01")),
                                 min_yr, c(2015L, 2000L, 1980L))
  spec <- list(schema = 1L, id = chart$id, type = "line", title = chart$title_neutral,
    subtitle = "Monthly flow from unemployed to not in the labor force, percent of the labor force.",
    caption = paste0("BLS CPS, seasonally adjusted. Monthly flow divided by the current civilian labor force. ", gap_note(), " ", cfg$display$byline, "."),
    series = list(list(key = "v", label = "Unemployed to not in LF, % of labor force", color = "#d93b8e")),
    y = list(suffix = "%", decimals = 2), show_latest = TRUE,
    windows = wins,
    default_window = "2022",
    data = lapply(seq_len(nrow(d)), \(i) list(date = format(d$date[i]), v = nz(100 * d$value[i]))))
  list(spec = spec, csv = data.frame(date = d$date, unemployed_to_not_in_lf_pct_lf = 100 * d$value),
       summary = list(latest_observation = format(latest, "%Y-%m"), value_pct_lf = round(100 * v, 3)))
}

build_tub <- function(wide, chart, cfg, ref, which) {
  checks <- stop_on_errors(flow_source_checks(wide, ref))
  fd <- flows_data_calc(wide); dat <- fd$dat; latest <- fd$latest
  tubs <- dat |> dplyr::transmute(date, contiguous, U, LF,
    u_in = EU + NU, u_out = UE + UN, lf_in = NE + NU, lf_out = EN + UN) |>
    dplyr::mutate(dplyr::across(c(u_in, u_out, lf_in, lf_out), ~ dplyr::if_else(contiguous, .x, NA_real_)))
  ref19 <- tubs |> dplyr::filter(lubridate::year(date) == 2019) |> dplyr::summarize(dplyr::across(c(u_in, u_out, lf_in, lf_out), mean))
  kin <- paste0(which, "_in"); kout <- paste0(which, "_out")
  d <- tubs[tubs$date >= as.Date("2022-01-01"), ]
  d$inflow <- d[[kin]]; d$outflow <- d[[kout]]
  d <- d[d$date <= max(d$date), ]
  d$in3 <- roll_in_runs(d$date, d$inflow); d$out3 <- roll_in_runs(d$date, d$outflow)
  last <- d[d$date == max(d$date[!is.na(d$inflow)]), ]
  stock <- if (which == "u") last$U else last$LF
  ins <- if (which == "u") list("Into unemployment (EU + NU)", "Out of unemployment (UE + UN)") else list("Into the labor force (NE + NU)", "Out of the labor force (EN + UN)")
  phr <- if (which == "u") list("entered unemployment", "left unemployment") else list("entered the labor force", "left the labor force")
  IN_COL <- "#c05a2e"; OUT_COL <- "#2a7f8f"
  spec <- list(schema = 1L, id = chart$id, type = "line", title = chart$title_neutral,
    subtitle = sprintf("%s: %s thousand people %s and %s thousand %s (3-month averages %s and %s thousand). Thin lines are monthly readings; heavy lines are 3-month averages.",
                       month_phrase(max(d$date[!is.na(d$inflow)])), format(round(last$inflow), big.mark = ","), phr[[1]], format(round(last$outflow), big.mark = ","), phr[[2]],
                       format(round(last$in3), big.mark = ","), format(round(last$out3), big.mark = ",")),
    caption = paste0("BLS CPS gross flows, seasonally adjusted, thousands of people per month. 3-month averages are computed only within runs of consecutive months and restart after a gap. Dashed lines: 2019 averages. ",
                     gap_note(), " ", cfg$display$byline, "."),
    series = list(
      list(key = "in3", label = paste(ins[[1]], "3-month avg"), color = IN_COL, width = 2.8),
      list(key = "out3", label = paste(ins[[2]], "3-month avg"), color = OUT_COL, width = 2.8),
      list(key = "inflow", label = paste(ins[[1]], "monthly"), color = IN_COL, width = 1, opacity = 0.55),
      list(key = "outflow", label = paste(ins[[2]], "monthly"), color = OUT_COL, width = 1, opacity = 0.55)),
    ref_lines = list(list(value = round(ref19[[kin]], 2), label = "2019 avg, in", color = IN_COL), list(value = round(ref19[[kout]], 2), label = "2019 avg, out", color = OUT_COL)),
    y = list(suffix = "k", decimals = 0), show_latest = FALSE,
    windows = list(list(id = "1y", label = "1 Year", months = 12), list(id = "2024", label = "Since Jan 2024", start = "2024-01-01"),
                   list(id = "2022", label = "Since Jan 2022", start = "2022-01-01")),
    default_window = "2022",
    data = lapply(seq_len(nrow(d)), \(i) list(date = format(d$date[i]), in3 = nz(d$in3[i], 2), out3 = nz(d$out3[i], 2), inflow = nz(d$inflow[i], 2), outflow = nz(d$outflow[i], 2))))
  list(spec = spec, csv = data.frame(date = d$date, inflow_k = d$inflow, outflow_k = d$outflow, inflow_3mo_k = d$in3, outflow_3mo_k = d$out3),
       summary = list(latest_observation = format(max(d$date[!is.na(d$inflow)]), "%Y-%m"), inflow_k = round(last$inflow), outflow_k = round(last$outflow),
                      turnover_months = round(stock / last$outflow, 1)))
}
