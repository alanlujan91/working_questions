# PCE chart calculations. Each builder takes a context (see calc.R::make_context) and a registry entry and returns
# list(spec, csv, summary). Specs use the shared renderer (public/site/renderer.js, schema 1); values are in display units.
# A builder that cannot honestly produce a figure calls stop(); build.R records that as PENDING with the message, never as current.
# Chart text follows .claude/skills/chart-text: subtitle = what the axis measures, caption = source + caveat + byline, one line each.

pal <- function(cfg) cfg$display$palette

# ---- small helpers -----------------------------------------------------------------------------------------------------
rows_of <- function(df, keys) {   # df has date + keys; NA values are omitted so the renderer sees null
  lapply(seq_len(nrow(df)), function(i) { r <- list(date = format(df$date[i]))
    for (k in keys) if (!is.na(df[[k]][i])) r[[k]] <- round(df[[k]][i], 4); r })
}
win_list <- function(max_label) list(list(id = "1y", label = "1 Year", months = 12), list(id = "2y", label = "2 Years", months = 24),
  list(id = "3y", label = "3 Years", months = 36), list(id = "max", label = max_label, start = NULL))
pce_history_windows <- function(min_date, disp_start, extra = list()) {
  min_yr <- as.integer(format(min_date, "%Y"))
  disp_yr <- format(as.Date(disp_start), "%Y")
  wins <- c(list(list(id = "1y", label = "1 Year", months = 12),
                 list(id = "2y", label = "2 Years", months = 24)),
            extra,
            list(list(id = disp_yr, label = paste("Since", disp_yr), start = format(as.Date(disp_start)))))
  have <- vapply(wins, \(w) w$id, character(1))
  for (yr in c(2000L, 1980L)) {
    if (min_yr <= yr && !(as.character(yr) %in% have)) {
      wins <- c(wins, list(list(id = as.character(yr), label = paste("Since", yr), start = sprintf("%d-01-01", yr))))
    }
  }
  c(wins, list(list(id = "max", label = sprintf("Max (%d)", min_yr), start = NULL)))
}
credit <- function(cfg, source = "BEA, seasonally adjusted.", notes = "") paste0(source, notes, " ", cfg$display$byline, ".")
stop_if_stale <- function(dates, ref, what) {
  last <- max(dates)
  if (last < ref) stop(what, " ends ", format(last, "%Y-%m"), ", before reference month ", format(ref, "%Y-%m"), ".", call. = FALSE)
}
ym <- function(d) format(d, "%Y-%m")
# Months whose 1-month bar the source's outlier filter removes, inside the plotted range. Named in the caption and in metadata.json.
# (April 2020 core PCE is -3.82% annualized: on scale, removed by the source's -2% filter.)
dropped_note <- function(dates) {
  if (!length(dates)) return("")
  if (length(dates) == 1L) paste0(" ", format(dates, "%B %Y"), " 1-month bar omitted as an outlier.")
  else sprintf(" %d outlier 1-month bars omitted.", length(dates))
}

# ---- core PCE, 1-month annualized columns (1_three_dashboard_graphics.R:10-51) ---------------------------------------------------------
# Rule: DataValue_P1a = (1 + DataValue_P1)^12 - 1; rows with DataValue_P1a <= floor are dropped (source: > -0.04); display from 1960 (default window from display_start).
# The source's value labels (2025 on) are not drawn: the column renderer has no value labels; tooltips carry the values.
build_core_monthly <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); s <- ctx$price[[p$series]]
  stop_if_stale(s$date, ctx$ref, cfg$series$price[[p$series]]$label)
  d <- data.frame(date = s$date, m1 = 100 * ((1 + s$DataValue_P1)^12 - 1))
  d <- d[d$date >= as.Date("1960-01-01") & !is.na(d$m1), ]
  last <- d[d$date == ctx$ref, ]   # availability is judged before the outlier filter: a filtered month is dropped from the chart, not "missing"
  if (nrow(last) != 1 || is.na(last$m1)) stop("1-month change is unavailable for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  drop <- !is.na(d$m1) & !(d$m1 > 100 * p$bar_floor); dropped <- d$date[drop]; d$m1[drop] <- NA
  def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "column", title = ch$title_neutral,
    subtitle = sprintf("%s. Annualized 1-month percent change.", p$basket_label),
    caption = credit(cfg, notes = dropped_note(dropped)),
    series = list(list(key = "m1", label = "1-month change, annualized", color = cl$navy)),
    y = list(suffix = "%", decimals = 1),
    windows = pce_history_windows(d$date[1], p$display_start, list(list(id = "3y", label = "3 Years", months = 36))),
    default_window = def_yr, data = rows_of(d, "m1"))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), m1_pct = round(last$m1, 5), months_dropped_by_filter = as.list(ym(dropped)), bar_floor = p$bar_floor))
}

# ---- 1-month bars with 3- and 6-month lines (1_three_dashboard_graphics.R:54-114; 3_nhs_supercore.R) ------------------------------------
# Rule: m1 = (v/v[-1])^12-1, m3 = (v/v[-3])^4-1, m6 = (v/v[-6])^2-1 on the full history, then display from 1960 (default window from display_start).
# 1-month bars with m1 <= floor are dropped (source: > -0.02 for core, > -0.03 for non-housing services).
# params.index: a price series key (BEA's published index) or "nhs" (the hand-built index, calc.R::nhs_index).
build_momentum <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  if (identical(p$index, "nhs")) { ix <- nhs_index(ctx); dates <- ix$date; index <- ix$index; what <- "Non-housing services index" }
  else { s <- ctx$price[[p$index]]; if (is.null(s)) stop("Unknown index: ", p$index); dates <- s$date; index <- s$DataValue; what <- cfg$series$price[[p$index]]$label }
  stop_if_stale(dates, ctx$ref, what)
  d <- momentum_rates(dates, index); d[c("m1", "m3", "m6")] <- 100 * d[c("m1", "m3", "m6")]
  d <- d[d$date >= as.Date("1960-01-01"), ]
  last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last[c("m1", "m3", "m6")])) stop("1-, 3- and 6-month changes are unavailable for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  drop <- !is.na(d$m1) & !(d$m1 > 100 * p$bar_floor); dropped <- d$date[drop]; d$m1[drop] <- NA
  def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = sprintf("%s. Annualized percent change.", p$basket_label),
    caption = credit(cfg, notes = paste0(p$caption_note %||% "", dropped_note(dropped))),
    series = list(list(key = "m1", label = "1-month, annualized", color = cl$grey, mark = "bar"),
                  list(key = "m3", label = "3-month, annualized", color = cl$coral), list(key = "m6", label = "6-month, annualized", color = cl$green)),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE,
    windows = pce_history_windows(d$date[1], p$display_start, list(list(id = "3y", label = "3 Years", months = 36))),
    default_window = def_yr, data = rows_of(d, c("m1", "m3", "m6")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), m1_pct = round(last$m1, 5), m3_pct = round(last$m3, 5), m6_pct = round(last$m6, 5),
    months_dropped_by_filter = as.list(ym(dropped)), bar_floor = p$bar_floor))
}

# ---- three categories: contributions to total PCE inflation (1_three_dashboard_graphics.R:117-192) --------------------------------------
# Rule: on 1-month contributions (price change x prior-month nominal share),
#   core goods = Goods - Food and beverages off-premises - Gasoline and other energy goods
#   core services ex housing = Services - Electricity and gas - Housing;   housing = Housing
# then each is compounded: (1 + w)^12 - 1 (weight-then-compound; the table compounds then weights, INVENTORY.md flag 1).
# Display from display_start; values <= floor dropped (source: > -0.02). The source draws the three panels on one shared y axis.
build_three_categories <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); keys <- c("goods", "food_off_premises", "gasoline", "services", "electricity_gas", "housing")
  w <- lapply(setNames(nm = keys), \(k) ctx$price[[k]][, c("date", "WDataValue_P1")])
  for (k in keys) { stop_if_stale(w[[k]]$date, ctx$ref, cfg$series$price[[k]]$label); if (!identical(w[[k]]$date, w$goods$date)) stop("Component series do not cover the same months.", call. = FALSE) }
  g <- function(k) w[[k]]$WDataValue_P1
  raw <- data.frame(date = w$goods$date, core_goods = g("goods") - g("food_off_premises") - g("gasoline"), housing = g("housing"),
                    core_services = g("services") - g("electricity_gas") - g("housing"))
  parts <- c("Core goods", "Housing", "Core services excluding housing")
  d <- data.frame(date = raw$date, a = 100 * ((raw$core_goods + 1)^12 - 1), b = 100 * ((raw$housing + 1)^12 - 1), c = 100 * ((raw$core_services + 1)^12 - 1))
  names(d)[2:4] <- parts
  d <- d[d$date >= as.Date("1960-01-01"), ]
  last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last[parts])) stop("Contributions are unavailable for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  dropped <- list()
  for (k in parts) { drop <- !is.na(d[[k]]) & !(d[[k]] > 100 * p$bar_floor); if (any(drop)) dropped[[k]] <- as.list(ym(d$date[drop])); d[[k]][drop] <- NA }
  cols <- c(`Core goods` = cl$navy, Housing = cl$coral, `Core services excluding housing` = cl$green)
  def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "column", facet_type = "column", title = ch$title_neutral,
    subtitle = "Contribution to total PCE inflation from each core category, annualized percentage points.",
    caption = credit(cfg, notes = " Contributions approximated with nominal spending shares."),
    series = lapply(parts, \(k) list(key = k, label = k, color = unname(cols[k]))),
    facets = lapply(parts, \(k) list(id = k, label = k, series = list(list(key = k, label = k, color = unname(cols[k]))))),
    # One shared y axis across the three panels, computed dynamically over the active window by renderer.js.
    y = list(suffix = " pp", decimals = 1, signed = TRUE, shared = TRUE),
    windows = pce_history_windows(d$date[1], p$display_start),
    default_window = def_yr, data = rows_of(d, parts))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), denominator = "total PCE (nominal share, lagged one month)",
    core_goods_pp = round(last[[parts[1]]], 5), housing_pp = round(last[[parts[2]]], 5), core_services_ex_housing_pp = round(last[[parts[3]]], 5),
    values_dropped_by_filter = dropped, bar_floor = p$bar_floor))
}

# ---- real spending with a log-linear trend (2_pce_spending.R) ---------------------------------------------------------------------------
# Rule: Value / 1000 (Table 2.8.6 is in $ millions, so this is BILLIONS; the source's "Trillions" label was a labelling error),
# base year = calc.R::chained_base_year, trend = calc.R::loglinear_projection over cfg$trend (inclusive), display from display_start, dotted marker at params.vline.
real_with_trend <- function(ctx, key, display_start) {
  s <- ctx$real[[key]]; stop_if_stale(s$date, ctx$ref, ctx$cfg$series$real[[key]]$label)
  v <- s$Value / 1000
  d <- data.frame(date = s$date, level = v, trend = loglinear_projection(s$date, v, ctx$cfg$trend$start, ctx$cfg$trend$end))
  d[d$date >= as.Date(display_start), ]
}
trend_label <- function(cfg) paste0("Log-linear trend, ", format(as.Date(cfg$trend$start), "%B %Y"), " to ", format(as.Date(cfg$trend$end), "%B %Y"))
spending_caption <- function(ctx) credit(ctx$cfg, source = sprintf("BEA, chained (%s) dollars, seasonally adjusted annual rate.", chained_base_year(ctx)))

build_real_spending <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  d <- real_with_trend(ctx, p$series, p$display_start); last <- d[d$date == ctx$ref, ]
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = sprintf("%s. Billions of chained dollars, annual rate.", p$basket_label),
    caption = spending_caption(ctx),
    series = list(list(key = "level", label = p$basket_label, color = cl$navy), list(key = "trend", label = trend_label(cfg), color = cl$coral, dash = "2,5")),
    y = list(prefix = "$", decimals = 0, tip_decimals = 1), show_latest = TRUE, vlines = list(list(date = p$vline, label = format(as.Date(p$vline), "%b %Y"), color = cl$navy)),
    windows = list(list(id = "1y", label = "1 Year", months = 12), list(id = "2y", label = "2 Years", months = 24),
                   list(id = "max", label = paste0("Max (", format(as.Date(p$display_start), "%Y"), ")"), start = NULL)),
    default_window = "max", data = rows_of(d, c("level", "trend")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), units = sprintf("billions of chained (%s) dollars, SAAR", chained_base_year(ctx)),
    level = round(last$level, 3), trend = round(last$trend, 3), trend_window = paste(cfg$trend$start, "to", cfg$trend$end, "(inclusive)")))
}

# Four panels, each with its own fit (source: group = SeriesLabel), free y scales, in the source's (alphabetical) panel order.
# The dotted January 2025 marker of the source is not drawn: facet panels do not carry vlines in the shared renderer.
build_real_spending_categories <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); keys <- unlist(p$series)
  labels <- vapply(keys, \(k) cfg$series$real[[k]]$label, ""); panel <- unlist(p$panel_labels)[keys]
  parts <- lapply(setNames(nm = keys), \(k) real_with_trend(ctx, k, p$display_start))
  for (k in keys) if (!identical(parts[[k]]$date, parts[[1]]$date)) stop("Spending categories do not cover the same months.", call. = FALSE)
  d <- data.frame(date = parts[[1]]$date); for (k in keys) { d[[k]] <- parts[[k]]$level; d[[paste0(k, "_trend")]] <- parts[[k]]$trend }
  last <- d[d$date == ctx$ref, ]
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Real personal consumption expenditures by category. Billions of chained dollars, annual rate.",
    caption = spending_caption(ctx),
    series = unlist(lapply(keys, \(k) list(list(key = k, label = panel[[k]], color = cl$navy), list(key = paste0(k, "_trend"), label = paste(panel[[k]], "trend"), color = cl$coral))), recursive = FALSE),
    facets = lapply(keys, \(k) list(id = k, label = panel[[k]], series = list(list(key = k, label = panel[[k]], color = cl$navy),
      list(key = paste0(k, "_trend"), label = "Trend", color = cl$coral, dash = "2,5")))),
    legend = list(list(label = "Real spending", color = cl$navy), list(label = trend_label(cfg), color = cl$coral, dash = "2,5")),
    facet_columns = 2L, y = list(prefix = "$", decimals = 0, tip_decimals = 1),
    windows = list(list(id = "1y", label = "1 Year", months = 12), list(id = "2y", label = "2 Years", months = 24),
                   list(id = "max", label = paste0("Max (", format(as.Date(p$display_start), "%Y"), ")"), start = NULL)),
    default_window = "max", data = rows_of(d, setdiff(names(d), "date")))
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), units = sprintf("billions of chained (%s) dollars, SAAR", chained_base_year(ctx))),
    setNames(lapply(keys, \(k) round(last[[k]], 3)), paste0(keys, "_level")), setNames(lapply(keys, \(k) round(last[[paste0(k, "_trend")]], 3)), paste0(keys, "_trend")),
    list(bea_labels = as.list(unname(labels)))))
}

# ---- contribution table (4_inflation_chart.R) -------------------------------------------------------------------------------------------
# Numbers come from calc.R::contribution_table (compound-then-weight, kept as coded; INVENTORY.md flags 1 and 2). Values are fractions there; the
# table spec carries percent (x100) with two decimals, as the source's gt table printed. params$window: "ytd" (since-December column, the default
# table) or "12m" (past-12-months column). Rendered by the shared renderer's "table" type: banded navy header, the total row bold over a heavy rule (as the
# source set it apart), under the "Total" and "Components" subheads. No heat shading (Mike, 2026-11-25); the renderer still supports spec$heat. params$airlines adds the indented airline sub-rows.
build_contribution_table <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; window <- p$window %||% "ytd"
  if (!window %in% c("ytd", "12m")) stop("params$window must be 'ytd' or '12m', not '", window, "'.", call. = FALSE)
  with_air <- isTRUE(p$airlines)
  tab <- if (with_air) contribution_table_airlines(ctx) else contribution_table(ctx)
  if (tab$latest != ctx$ref) stop("Contribution table ends ", ym(tab$latest), ", not the reference month (", ym(ctx$ref), ").", call. = FALSE)
  t <- tab$table; pct <- function(x) round(100 * x, 4)
  long_col <- if (window == "ytd") "since_d" else "m12_ann"; long_lab <- if (window == "ytd") tab$since_label else "Past 12 Months"
  keys <- c("m1_ann", "m3_ann", "m6_ann", long_col, "yoy_2024", "a_1819")
  labs <- c("Past 1 Month", "Past 3 Months", "Past 6 Months", long_lab, "2024", "2018-2019")
  names(t)[seq_along(c("row", TABLE_MEASURES))] <- c("row", TABLE_MEASURES)
  if (anyNA(t[keys])) stop("Contribution table has missing cells for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  is_total <- t$row == "Total PCE Inflation"
  rows <- lapply(seq_len(nrow(t)), \(i) c(list(category = t$row[i], group = if (is_total[i]) "Total" else "Components"), if (is_total[i]) list(emphasis = TRUE), if (with_air && t$indent[i] > 0) list(indent = t$indent[i]),
                                         setNames(lapply(keys, \(k) pct(t[[k]][i])), keys)))
  spec <- list(schema = 1L, id = ch$id, type = "table",
    title = paste0("Breakdown of weighted contribution to ", format(tab$latest, "%B %Y"), " PCE inflation"),
    subtitle = "Contribution to total PCE inflation by category, annualized percentage points.",
    caption = credit(cfg, notes = " Weights are nominal spending shares; rows may not sum to the total."),
    row_key = "category", row_header = "Category", banded = TRUE, groups = list("Total", "Components"),
    columns = lapply(seq_along(keys), \(i) list(key = keys[i], label = labs[i], decimals = 2, suffix = "%")), rows = rows)
  csv <- data.frame(category = t$row, setNames(lapply(keys, \(k) pct(t[[k]])), labs), check.names = FALSE)
  tot <- t[t$row == "Total PCE Inflation", ]
  list(spec = spec, csv = csv, summary = list(latest_observation = ym(ctx$ref), window = window, denominator = "total PCE (nominal share, lagged one month)",
    total_1m_pct = pct(tot$m1_ann), total_3m_pct = pct(tot$m3_ann), total_6m_pct = pct(tot$m6_ann), total_12m_pct = pct(tot$m12_ann)))
}

BUILDERS <- list(core_monthly = build_core_monthly, momentum = build_momentum, three_categories = build_three_categories,
                 real_spending = build_real_spending, real_spending_categories = build_real_spending_categories,
                 contribution_table = build_contribution_table)

# Series behind a chart (for metadata.json): "<table>:<line> <code>".
series_for_chart <- function(ctx, ch) {
  cfg <- ctx$cfg; p <- ch$params
  pr <- function(k) { s <- cfg$series$price[[k]]; c(sprintf("%s:%d %s", cfg$tables$price, s$line, s$code), sprintf("%s:%d %s", cfg$tables$nominal, s$line, s$nominal_code)) }
  px <- function(k) { s <- cfg$series$price[[k]]; sprintf("%s:%d %s", cfg$tables$price, s$line, s$code) }
  rl <- function(k) { s <- cfg$series$real[[k]]; sprintf("%s:%d %s", cfg$tables$real, s$line, s$code) }
  switch(ch$calc,
    core_monthly = px(p$series),
    momentum = if (identical(p$index, "nhs")) unique(c(pr("services_ex_energy"), pr("housing"), pr("total")[2])) else px(p$index),
    three_categories = unique(c(unlist(lapply(c("goods", "food_off_premises", "gasoline", "services", "electricity_gas", "housing"), pr)), pr("total")[2])),
    contribution_table = unique(unlist(lapply(c("total", "food_energy", "core_goods", "services_ex_energy", "housing", if (isTRUE(p$airlines)) "airlines"), pr))),
    real_spending = rl(p$series), real_spending_categories = vapply(unlist(p$series), rl, ""), character())
}
