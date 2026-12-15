# Productivity and Costs chart calculations. Each builder takes a context (calc.R::make_context) and a registry entry and returns
# list(spec, csv, summary). Specs use the shared renderer (public/site/renderer.js, schema 1); values are in display units.
# A builder that cannot honestly produce a figure calls stop(); build.R records that as PENDING with the message, never as current.
# Chart text follows .claude/skills/chart-text: subtitle = what the axis measures, caption = source + caveat + byline, one line each.
#
# QUARTERS. The renderer formats every date as a month ("Sep 2026"); its spec has no quarter option and is not changed. Every caption names
# the latest quarter in words ("Quarterly through 2026 Q3"), and the window buttons count quarters, as in the ECI and GDP collections.

pal <- function(cfg) cfg$display$palette
rows_of <- function(df, keys) {   # df has date + keys; NA values are omitted so the renderer sees null
  lapply(seq_len(nrow(df)), function(i) { r <- list(date = format(df$date[i]))
    for (k in keys) if (!is.na(df[[k]][i])) r[[k]] <- round(df[[k]][i], 4); r })
}
ym <- function(d) format(d, "%Y-%m")
est_note <- function(ctx) if (!is.na(ctx$estimate) && nzchar(ctx$estimate)) paste0(" (", ctx$estimate, ")") else ""
credit <- function(ctx, source = "BLS, Productivity and Costs, seasonally adjusted.", notes = "")
  paste0(source, " Through ", quarter_label(ctx$ref), est_note(ctx), ".", notes, " ", ctx$cfg$display$byline, ".")
win_list <- function(first, quarters = c(20, 40)) c(lapply(quarters, \(q) list(id = paste0(q, "q"), label = if (q %% 4 == 0) paste(q / 4, "Years") else paste(q, "Quarters"), months = 3L * as.integer(q))),
  list(list(id = "max", label = paste0("Max (", quarter_label(first), ")"), start = NULL)))
last_row <- function(d, ref, what) { r <- d[d$date == ref, ]; if (nrow(r) != 1) stop(what, " is unavailable for the reference quarter (", quarter_label(ref), ").", call. = FALSE); r }
qlab <- function(d) quarter_label(d)

# ---- 1. quarterly productivity growth -------------------------------------------------------------------------------------------------------------------
# Bars: BLS's published percent change from the previous quarter at an annual rate (PRS85006092). Line: four-quarter percent change from the index.
build_prod_quarterly <- function(ctx, ch) {
  cl <- pal(ctx$cfg); d <- join_q(ctx, c("nfb_productivity_qq", "nfb_productivity"))
  d$yoy <- pct_change(d$nfb_productivity, 4); d <- d[!is.na(d$yoy), c("date", "nfb_productivity_qq", "yoy")]; names(d)[2] <- "qq"
  last <- last_row(d, ctx$ref, "Productivity growth")
  spec <- list(schema = 1L, id = ch$id, type = "column", title = ch$title_neutral,
    subtitle = "Nonfarm business output per hour. Percent change.", caption = credit(ctx),
    series = list(list(key = "qq", label = "Quarterly, annual rate", color = cl$blue)),
    overlay_lines = list(list(key = "yoy", label = "From a year earlier", color = cl$coral)),
    y = list(suffix = "%", decimals = 1), windows = win_list(d$date[1]), default_window = "20q", data = rows_of(d, c("qq", "yoy")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), qq_annualized_pct = last$qq, yoy_pct = round(last$yoy, 3)))
}

# ---- 2. productivity growth by era -----------------------------------------------------------------------------------------------------------------------
# Compound annual growth of the nonfarm business productivity index between fourth quarters (eras in the chart YAML), plus two windows that end at
# the reference quarter: since the end of 2019 (pre-pandemic) and since the end of 2022 (the post-reopening period).
build_prod_eras <- function(ctx, ch) {
  p <- get_q(ctx, "nfb_productivity"); stop_if_stale(p, ctx$ref, "Productivity")
  eras <- lapply(ch$params$eras, \(e) list(from = as.Date(e$from), to = if (identical(e$to, "latest")) ctx$ref else as.Date(e$to)))
  rows <- lapply(seq_along(eras), \(i) { e <- eras[[i]]; v <- annualized_growth(p, e$from, e$to); nm <- paste0(qlab(e$from), " to ", if (e$to == ctx$ref) "now" else qlab(e$to))
    list(group = "nfb", name = nm, order = i, value = round(v, 4), tip = sprintf("%s to %s: %.2f%% a year", qlab(e$from), qlab(e$to), v)) })
  d <- data.frame(name = vapply(rows, \(r) r$name, ""), from = vapply(eras, \(e) ym(e$from), ""), to = vapply(eras, \(e) ym(e$to), ""), annual_growth_pct = vapply(rows, \(r) r$value, 1))
  spec <- list(schema = 1L, id = ch$id, type = "category_bar", title = ch$title_neutral,
    subtitle = "Nonfarm business output per hour. Average annual percent change, compounded.", caption = credit(ctx),
    groups = list(list(id = "nfb", label = "")), margin_left = 150L, panel_columns = 1L, row_height = 34L, color = pal(ctx$cfg)$blue,
    y = list(suffix = "%", decimals = 1), data = rows)
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref)), setNames(as.list(round(d$annual_growth_pct, 3)), make.names(d$name))))
}

# ---- 3. productivity against its pre-pandemic trend ------------------------------------------------------------------------------------------------------
# Index rebased to 2019 Q4 = 100 from the trend start. Trend: the compound annual growth rate from trend_start to trend_end (peak to peak,
# 2007 Q4 to 2019 Q4), anchored at trend_end and extended in both directions, so it meets the actual line at both cycle peaks.
build_prod_vs_trend <- function(ctx, ch) {
  cl <- pal(ctx$cfg); pr <- ctx$periods; p <- get_q(ctx, "nfb_productivity"); stop_if_stale(p, ctx$ref, "Productivity")
  g <- annualized_growth(p, pr$trend_start, pr$trend_end)
  d <- p[p$date >= pr$trend_start, ]; d$actual <- rebase(d$value, d$date, pr$trend_end)
  d$trend <- 100 * (1 + g / 100)^(quarters_between(pr$trend_end, d$date) / 4); d <- d[, c("date", "actual", "trend")]
  last <- last_row(d, ctx$ref, "Productivity")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Nonfarm business output per hour. Index, end of the pre-pandemic cycle = 100.",
    caption = credit(ctx, notes = sprintf(" Trend: %s–%s pace, %.1f%%/yr.", format(pr$trend_start, "%Y"), format(pr$trend_end, "%y"), g)),
    series = list(list(key = "actual", label = "Productivity", color = cl$blue), list(key = "trend", label = "Pre-pandemic trend", color = cl$grey, dash = "6,4", width = 2)),
    y = list(decimals = 1), show_latest = TRUE,
    windows = list(list(id = "2015", label = "Since 2015", start = "2015-03-01"), list(id = "max", label = paste0("Since ", qlab(pr$trend_start)), start = NULL)),
    default_window = "max", data = rows_of(d, c("actual", "trend")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), trend_growth_pct = round(g, 3),
    actual_index = round(last$actual, 3), trend_index = round(last$trend, 3), gap_vs_trend_pct = round(100 * (last$actual / last$trend - 1), 3)))
}

# ---- 4. unit labor cost growth ---------------------------------------------------------------------------------------------------------------------------
# Light bars: BLS's quarterly change at an annual rate (PRS85006112). Line: four-quarter change in the index. Reference line at 2 percent: with a
# stable labor share, unit labor costs and prices grow at the same rate, so 2 percent is the pace consistent with the inflation target.
build_ulc_growth <- function(ctx, ch) {
  cl <- pal(ctx$cfg); d <- join_q(ctx, c("nfb_ulc_qq", "nfb_ulc")); d$yoy <- pct_change(d$nfb_ulc, 4)
  d <- d[!is.na(d$yoy), c("date", "nfb_ulc_qq", "yoy")]; names(d)[2] <- "qq"; last <- last_row(d, ctx$ref, "Unit labor costs")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Nonfarm business labor compensation per unit of real output. Percent change.", caption = credit(ctx),
    series = list(list(key = "qq", label = "Quarterly, annual rate", color = "#8b95a0", mark = "bar"), list(key = "yoy", label = "From a year earlier", color = cl$blue)),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE,
    ref_lines = list(list(value = 2, label = "2%", color = cl$coral, label_at = "start"), list(value = 0, solid = TRUE, color = "#444444")),
    windows = win_list(d$date[1]), default_window = "20q", data = rows_of(d, c("qq", "yoy")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), qq_annualized_pct = last$qq, yoy_pct = round(last$yoy, 3)))
}

# ---- 5. wage growth against a productivity benchmark -----------------------------------------------------------------------------------------------------
# Four-quarter change in nonfarm business hourly compensation, the ECI private wages and salaries index, and average hourly earnings (all private
# employees, quarterly average of monthly values). Benchmarks: 2 percent plus trend productivity growth, the nominal pay growth that keeps unit labor
# costs at 2 percent. Two trends are drawn because the answer depends on which productivity rate you believe: the 2007 Q4 to 2019 Q4 cycle and the
# pace since 2019 Q4.
build_wages_vs_benchmark <- function(ctx, ch) {
  cl <- pal(ctx$cfg); pr <- ctx$periods; p <- get_q(ctx, "nfb_productivity")
  g_pre <- annualized_growth(p, pr$trend_start, pr$trend_end); g_now <- annualized_growth(p, pr$pandemic_base, ctx$ref)
  hc <- get_q(ctx, "nfb_hourly_comp"); ec <- get_q(ctx, "eci_wages_private"); ah <- get_q(ctx, "ahe_private")
  for (x in list(list(hc, "Hourly compensation"), list(ec, "ECI wages"), list(ah, "Average hourly earnings"))) stop_if_stale(x[[1]], ctx$ref, x[[2]])
  f <- function(s, k) data.frame(date = s$date, v = pct_change(s$value, 4)) |> setNames(c("date", k))
  d <- Reduce(\(a, b) merge(a, b, by = "date", all = TRUE), list(f(hc, "comp"), f(ec, "eci"), f(ah, "ahe")))
  d <- d[d$date >= as.Date(ch$params$display_start), ]; d <- d[order(d$date), ]; last <- last_row(d, ctx$ref, "Wage growth")
  # The benchmarks are drawn as flat dashed series (legend entries with end labels) rather than labelled reference lines, whose labels collide with the data.
  d$bench_pre <- 2 + g_pre; d$bench_now <- ifelse(d$date >= pr$pandemic_base, 2 + g_now, NA_real_)
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Percent change from a year earlier.",
    caption = credit(ctx, source = "BLS, Productivity and Costs, ECI and CES, seasonally adjusted."),
    series = list(list(key = "comp", label = "Hourly compensation (nonfarm business)", color = cl$blue), list(key = "eci", label = "ECI wages and salaries", color = cl$green),
                  list(key = "ahe", label = "Average hourly earnings", color = cl$coral),
                  list(key = "bench_pre", label = sprintf("2%% + %s–%s productivity trend", format(pr$trend_start, "%Y"), format(pr$trend_end, "%y")), color = "#222", dash = "6,4", width = 1.6),
                  list(key = "bench_now", label = sprintf("2%% + productivity since %s", qlab(pr$pandemic_base)), color = "#8b95a0", dash = "6,4", width = 1.6)),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE,
    windows = list(list(id = "2015", label = "Since 2015", start = "2015-03-01"), list(id = "max", label = paste0("Max (", qlab(d$date[1]), ")"), start = NULL)),
    default_window = "2015", data = rows_of(d, c("comp", "eci", "ahe", "bench_pre", "bench_now")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), comp_yoy_pct = round(last$comp, 3), eci_yoy_pct = round(last$eci, 3),
    ahe_yoy_pct = round(last$ahe, 3), benchmark_pre_pandemic_trend_pct = round(2 + g_pre, 3), benchmark_since_2019_pct = round(2 + g_now, 3)))
}

# ---- 6. unit labor costs against prices since the pandemic -----------------------------------------------------------------------------------------------
# Nonfarm business unit labor costs and the nonfarm business output price deflator, both rebased to the pandemic base quarter (2019 Q4 = 100), as in
# Furman and Powell (PIIE, 2022). Their ratio is the change in the labor share since that quarter (labor share = ULC / price, by construction).
build_ulc_vs_prices <- function(ctx, ch) {
  cl <- pal(ctx$cfg); b <- ctx$periods$pandemic_base; d <- join_q(ctx, c("nfb_ulc", "nfb_deflator")); d <- d[d$date >= b, ]
  d$ulc <- rebase(d$nfb_ulc, d$date, b); d$price <- rebase(d$nfb_deflator, d$date, b); d <- d[, c("date", "ulc", "price")]; last <- last_row(d, ctx$ref, "Unit labor costs and prices")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Nonfarm business. Index, last quarter before the pandemic = 100. Shading shows which series is higher.", caption = credit(ctx),
    series = list(list(key = "ulc", label = "Unit labor costs", color = cl$blue), list(key = "price", label = "Output prices", color = cl$coral)),
    difference_fill = list(opacity = 0.14),
    y = list(decimals = 1), show_latest = TRUE, ref_lines = list(list(value = 100, color = cl$grey)),
    windows = list(list(id = "max", label = paste0("Since ", qlab(b)), start = NULL)), default_window = "max", data = rows_of(d, c("ulc", "price")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), ulc_index = round(last$ulc, 3), price_index = round(last$price, 3),
    ulc_annualized_pct = round(100 * ((last$ulc / 100)^(4 / quarters_between(b, ctx$ref)) - 1), 3), price_annualized_pct = round(100 * ((last$price / 100)^(4 / quarters_between(b, ctx$ref)) - 1), 3),
    implied_labor_share_change_pct = round(100 * (last$ulc / last$price - 1), 3)))
}

# ---- 7. nonfinancial corporate price decomposition -------------------------------------------------------------------------------------------------------
# Contributions (percentage points) of unit labor costs, unit nonlabor costs and unit profits to the four-quarter change in the nonfinancial
# corporate price, using 2017 dollar shares recovered from the identity (calc.R::decomposition_shares). The line is the price change itself.
build_nfc_decomposition <- function(ctx, ch) {
  cl <- pal(ctx$cfg); pr <- ctx$periods
  keys <- c("nfc_deflator", "nfc_ulc", "nfc_unlc", "nfc_unit_profits")
  refs <- vapply(keys, \(k) as.character(nfc_target_ref(ctx, get_q(ctx, k), k)), "")
  if (length(unique(refs)) != 1L) stop("Nonfinancial corporate series end in different quarters: ", paste(keys, refs, sep = "=", collapse = ", "), ".", call. = FALSE)
  nfc_ref <- as.Date(unname(refs[1]))
  d <- NULL
  for (k in keys) { s <- get_q(ctx, k); s <- s[s$date <= nfc_ref, , drop = FALSE]; names(s)[2] <- k; d <- if (is.null(d)) s else merge(d, s, by = "date") }
  d <- d[order(d$date), , drop = FALSE]
  ds <- decomposition_shares(d); c4 <- price_contributions(d, ds$shares, 4); c4 <- c4[!is.na(c4$price), ]
  gap <- max(abs(c4$labor + c4$nonlabor + c4$profits - c4$price)); if (gap > 0.05) stop(sprintf("Contributions miss the price change by up to %.3f points.", gap), call. = FALSE)
  last <- last_row(c4, nfc_ref, "The price decomposition")
  w19 <- window_contributions(d, ds$shares, pr$pandemic_base, nfc_ref); w22 <- window_contributions(d, ds$shares, as.Date(ch$params$recent_base), nfc_ref)
  cap <- if (nfc_ref == ctx$ref) credit(ctx, notes = " Nonfinancial corporations.") else
    paste0("BLS, Productivity and Costs, SA. Nonfinancial corporations through ", qlab(nfc_ref), " (1-quarter lag). ", ctx$cfg$display$byline, ".")
  spec <- list(schema = 1L, id = ch$id, type = "stacked_column", title = ch$title_neutral,
    subtitle = "Contribution to the percent change in price from a year earlier, percentage points.",
    caption = cap,
    series = list(list(key = "labor", label = "Unit labor costs", color = cl$blue), list(key = "nonlabor", label = "Unit nonlabor costs", color = cl$gold),
                  list(key = "profits", label = "Unit profits", color = cl$coral)),
    overlay_lines = list(list(key = "price", label = "Price", color = "#222", suffix = "%")),
    y = list(decimals = 1, suffix = ""), windows = win_list(c4$date[1], c(24, 40)), default_window = "24q", data = rows_of(c4, c("labor", "nonlabor", "profits", "price")))
  share <- function(w) round(100 * w[c("labor", "nonlabor", "profits")] / w[["price"]], 2)
  list(spec = spec, csv = c4, summary = list(latest_observation = ym(nfc_ref), latest_quarter = qlab(nfc_ref), price_yoy_pct = round(last$price, 3),
    labor_pp = round(last$labor, 3), nonlabor_pp = round(last$nonlabor, 3), profits_pp = round(last$profits, 3),
    shares_2017 = as.list(round(ds$shares, 5)), identity_max_resid = signif(ds$max_resid, 3),
    since_2019q4_pct = as.list(round(w19, 3)), since_2019q4_share_of_price_pct = as.list(share(w19)),
    since_recent_base_pct = as.list(round(w22, 3)), since_recent_base_share_of_price_pct = as.list(share(w22)), recent_base = qlab(as.Date(ch$params$recent_base))))
}

# ---- 8. labor share --------------------------------------------------------------------------------------------------------------------------------------
# BLS labor share indexes (2017 = 100) for nonfarm business and nonfinancial corporations, full history. The API serves only the index; the
# percentage levels are in BLS's workbook (the labor-share Lab piece reads them).
build_labor_share <- function(ctx, ch) {
  cl <- pal(ctx$cfg)
  nfb <- get_q(ctx, "nfb_labor_share"); stop_if_stale(nfb, ctx$ref, "Nonfarm business labor share"); names(nfb)[2] <- "nfb"
  nfc <- get_q(ctx, "nfc_labor_share"); nfc_ref <- nfc_target_ref(ctx, nfc, "Nonfinancial corporate labor share"); names(nfc)[2] <- "nfc"
  d <- merge(nfb, nfc[nfc$date <= nfc_ref, , drop = FALSE], by = "date", all = TRUE); d <- d[order(d$date), , drop = FALSE]
  last_nfb <- last_row(d, ctx$ref, "The labor share"); last_nfc <- last_row(d, nfc_ref, "Nonfinancial corporate labor share")
  pre <- d[d$date == ctx$periods$pandemic_base, ]
  cap <- if (nfc_ref == ctx$ref) credit(ctx, notes = " Index, 2017 = 100.") else
    paste0("BLS, Productivity and Costs, SA. Through ", qlab(ctx$ref), est_note(ctx), "; corporate through ", qlab(nfc_ref), ". 2017 = 100. ", ctx$cfg$display$byline, ".")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Labor compensation as a share of current-dollar output. Index, base year = 100.",
    caption = cap,
    series = list(list(key = "nfb", label = "Nonfarm business", color = cl$blue), list(key = "nfc", label = "Nonfinancial corporations", color = cl$green)),
    y = list(decimals = 1), show_latest = TRUE,
    windows = win_list(d$date[1], c(40, 100)), default_window = "max", data = rows_of(d, c("nfb", "nfc")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), nfb_index = last_nfb$nfb, nfc_index = last_nfc$nfc,
    nfc_latest_quarter = qlab(nfc_ref), nfb_change_since_2019q4_pct = round(100 * (last_nfb$nfb / pre$nfb - 1), 3),
    nfb_min_index = min(d$nfb, na.rm = TRUE), nfb_min_quarter = qlab(d$date[which.min(d$nfb)])))
}

# ---- 9. productivity and pay -----------------------------------------------------------------------------------------------------------------------------
# Nonfarm business, rebased to base_quarter = 100: output per hour; hourly compensation deflated by consumer prices (BLS's real hourly
# compensation); hourly compensation deflated by the output price (computed: hourly compensation index / output price deflator index). The gap
# between productivity and the output-price line is the change in the labor share; the gap between the two pay lines is the difference between
# consumer and output prices. Compensation is an average over all workers including benefits, not a median wage.
build_prod_vs_pay <- function(ctx, ch) {
  cl <- pal(ctx$cfg); b <- as.Date(ch$params$base_quarter); d <- join_q(ctx, c("nfb_productivity", "nfb_real_hourly_comp", "nfb_hourly_comp", "nfb_deflator")); d <- d[d$date >= b, ]
  d$prod <- rebase(d$nfb_productivity, d$date, b); d$pay_cpi <- rebase(d$nfb_real_hourly_comp, d$date, b); d$pay_output <- rebase(d$nfb_hourly_comp / d$nfb_deflator, d$date, b)
  d <- d[, c("date", "prod", "pay_output", "pay_cpi")]; last <- last_row(d, ctx$ref, "Productivity and pay")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Nonfarm business, per hour. Index, start of the series = 100.",
    caption = credit(ctx, notes = " Pay: hourly compensation."),
    series = list(list(key = "prod", label = "Productivity", color = cl$blue), list(key = "pay_output", label = "Pay, deflated by output prices", color = cl$green),
                  list(key = "pay_cpi", label = "Pay, deflated by consumer prices", color = cl$coral)),
    y = list(decimals = 0), show_latest = TRUE,
    windows = list(list(id = "max", label = paste0("Since ", qlab(b)), start = NULL)), default_window = "max", data = rows_of(d, c("prod", "pay_output", "pay_cpi")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = qlab(ctx$ref), base = qlab(b), prod_index = round(last$prod, 2),
    pay_output_index = round(last$pay_output, 2), pay_cpi_index = round(last$pay_cpi, 2)))
}

BUILDERS <- list(prod_quarterly = build_prod_quarterly, prod_eras = build_prod_eras, prod_vs_trend = build_prod_vs_trend, ulc_growth = build_ulc_growth,
                 wages_vs_benchmark = build_wages_vs_benchmark, ulc_vs_prices = build_ulc_vs_prices, nfc_decomposition = build_nfc_decomposition,
                 labor_share = build_labor_share, prod_vs_pay = build_prod_vs_pay)

# Series IDs behind a chart (for metadata.json).
series_for_chart <- function(ctx, ch) {
  i <- function(...) vapply(c(...), \(k) series_id(ctx$cfg, k), "")
  switch(ch$calc, prod_quarterly = i("nfb_productivity_qq", "nfb_productivity"), prod_eras = i("nfb_productivity"), prod_vs_trend = i("nfb_productivity"),
    ulc_growth = i("nfb_ulc_qq", "nfb_ulc"), wages_vs_benchmark = i("nfb_hourly_comp", "eci_wages_private", "ahe_private", "nfb_productivity"),
    ulc_vs_prices = i("nfb_ulc", "nfb_deflator"), nfc_decomposition = i("nfc_deflator", "nfc_ulc", "nfc_unlc", "nfc_unit_profits"),
    labor_share = i("nfb_labor_share", "nfc_labor_share"), prod_vs_pay = i("nfb_productivity", "nfb_real_hourly_comp", "nfb_hourly_comp", "nfb_deflator"), character())
}
