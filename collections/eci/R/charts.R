# ECI chart calculations. Each builder takes a context (see calc.R::make_context) and a registry entry and returns
# list(spec, csv, summary). Specs use the shared renderer (public/site/renderer.js, schema 1); values are in display units.
# A builder that cannot honestly produce a figure calls stop(); build.R records that as PENDING with the message, never as current.
# Chart text follows .claude/skills/chart-text: subtitle = what the axis measures, caption = source + caveat + byline, one line each.
#
# QUARTERS. The renderer's date axis and tooltips format every date as a month ("Sep 2026") and its spec has no quarter option. The renderer
# is not changed; every caption says the data are quarterly and names the latest quarter in words ("Quarterly through 2026 Q3"), generated
# from the data, and the window buttons count quarters.

pal <- function(cfg) cfg$display$palette
rows_of <- function(df, keys) {   # df has date + keys; NA values are omitted so the renderer sees null
  lapply(seq_len(nrow(df)), function(i) { r <- list(date = format(df$date[i]))
    for (k in keys) if (!is.na(df[[k]][i])) r[[k]] <- round(df[[k]][i], 4); r })
}
ym <- function(d) format(d, "%Y-%m")
credit <- function(ctx, source = "BLS, ECI, seasonally adjusted.", notes = "") paste0(source, " Quarterly through ", quarter_label(ctx$ref), ".", notes, " ", ctx$cfg$display$byline, ".")
win_list <- function(first, quarters = c(4, 8)) c(lapply(quarters, \(q) list(id = paste0(q, "q"), label = paste(q, "Quarters"), months = 3L * as.integer(q))),
  list(list(id = "max", label = paste0("Max (", quarter_label(first), ")"), start = NULL)))
eci_history_windows <- function(first, quarters, disp_start) {
  min_yr <- as.integer(format(first, "%Y"))
  disp_yr <- format(as.Date(disp_start), "%Y")
  wins <- c(lapply(quarters, \(q) list(id = paste0(q, "q"), label = paste(q, "Quarters"), months = 3L * as.integer(q))),
            list(list(id = disp_yr, label = paste("Since", disp_yr, "Q1"), start = format(as.Date(disp_start)))))
  if (min_yr <= 2010L && disp_yr != "2010") wins <- c(wins, list(list(id = "2010", label = "Since 2010 Q1", start = "2010-01-01")))
  c(wins, list(list(id = "max", label = paste0("Max (", quarter_label(first), ")"), start = NULL)))
}
shared_domain <- function(values, extra = numeric()) { rng <- range(values, extra, 0, na.rm = TRUE); pad <- 0.08 * diff(rng); c(round(rng[1] - if (rng[1] < 0) pad else 0, 2), round(rng[2] + pad, 2)) }

# ---- four measures (02_ECI_analysis.R::draw_toplines_graphic_quick, 296-331) ---------------------------------------------------------------------------
# BLS's 3-month change, annualized by compounding, for private wages, civilian wages, private compensation and civilian compensation; four
# column panels from display_start (the source's date >= 2019-01-01), one shared y axis (facet_wrap default), selected by series ID.
# Not drawn: the source's value labels from 2021 Q3 (the column renderer has none; tooltips carry every value).
build_four_measures <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  parts <- list(`Wages and salaries, private industry workers` = "wages_private_sa", `Wages and salaries, all civilian workers` = "wages_civilian_sa",
                `Total compensation, private industry workers` = "comp_private_sa", `Total compensation, all civilian workers` = "comp_civilian_sa")
  x <- lapply(parts, \(k) get_eci(ctx, k)); for (k in names(parts)) { stop_if_stale(x[[k]]$date, ctx$ref, k); if (!identical(x[[k]]$date, x[[1]]$date)) stop("The four series do not cover the same quarters.", call. = FALSE) }
  d <- data.frame(date = x[[1]]$date, check.names = FALSE); for (k in names(parts)) d[[k]] <- annualize_q(x[[k]]$value)
  d <- d[apply(!is.na(d[, names(parts), drop = FALSE]), 1, all), ]
  keys <- names(parts); last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last[keys])) stop("Growth is unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  colors <- c(cl$navy, cl$blue, cl$coral, cl$green); def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "column", facet_type = "column", title = ch$title_neutral,
    subtitle = "Three-month percent change, annualized.", caption = credit(ctx),
    series = lapply(seq_along(keys), \(i) list(key = keys[i], label = keys[i], color = colors[i])),
    facets = lapply(seq_along(keys), \(i) list(id = keys[i], label = keys[i], title_lines = as.list(strwrap(keys[i], 32)), series = list(list(key = keys[i], label = keys[i], color = colors[i])))),
    facet_columns = 2L, y = list(suffix = "%", decimals = 1, shared = TRUE),
    windows = eci_history_windows(d$date[1], c(4, 8), p$display_start), default_window = def_yr, data = rows_of(d, keys))
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref)),
    setNames(lapply(keys, \(k) round(last[[k]], 5)), c("wages_private_pct", "wages_civilian_pct", "comp_private_pct", "comp_civilian_pct"))))
}

# ---- long history (02_ECI_analysis.R::draw_long_eci_graphic, 110-145) ----------------------------------------------------------------------------------
# Private wages, 3-month change annualized by compounding: the frozen SIC history (support/eci_long.csv, 1980 Q1 to 2005 Q3, shifted back one
# month as the source does) and the NAICS series from its start; both are drawn where they overlap. Dashed line at the latest NAICS value.
build_long_history <- function(ctx, ch) {
  cfg <- ctx$cfg; cl <- pal(cfg); n <- get_eci(ctx, "wages_private_sa"); stop_if_stale(n$date, ctx$ref, "Private wages")
  sic <- ctx$sic; d <- merge(data.frame(date = sic$date, SIC = annualize_q(sic$value)), data.frame(date = n$date, NAICS = annualize_q(n$value)), by = "date", all = TRUE); d <- d[order(d$date), ]
  latest <- d$NAICS[d$date == ctx$ref]; if (length(latest) != 1 || is.na(latest)) stop("The latest NAICS value is unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Private industry wages and salaries, three-month percent change, annualized.",
    # The NAICS series is BLS's seasonally adjusted one. Whether the frozen SIC file is seasonally adjusted is NOT established (DECISIONS.md), so the caption does not say so.
    caption = credit(ctx, source = "BLS, ECI. NAICS seasonally adjusted.", notes = paste0(" SIC through ", quarter_label(max(sic$date)), "; NAICS from ", quarter_label(min(n$date)), ".")),
    series = list(list(key = "SIC", label = "ECI wage growth (SIC)", color = cl$green), list(key = "NAICS", label = "ECI wage growth (NAICS)", color = cl$navy)),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE, ref_lines = list(list(value = round(latest, 4), label = "Latest quarter", color = cl$coral)),
    windows = win_list(d$date[1], c(40, 80)), default_window = "max", data = rows_of(d, c("SIC", "NAICS")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), naics_pct = round(latest, 5),
    sic_first = ym(min(sic$date)), sic_last = ym(max(sic$date)), naics_first = ym(min(n$date)), overlap_quarters = sum(!is.na(d$SIC) & !is.na(d$NAICS))))
}

# ---- seasonally adjusted private wages excluding incentive paid occupations (02_ECI_analysis.R::seasonal_adjustment, draw_eci_SA_series) -----------------
# NSA 3-month change -> X-13ARIMA-SEATS with default settings (calc.R::seasonal_adjust_incentive, dating guarded) -> annualized by compounding;
# columns from the quarter after display_start (the source's date > 2018-01-01); dashed line = geometric average annual growth over the 2018 and
# 2019 adjusted quarters. The factors are re-estimated on the whole series every run, so past adjusted values change between runs.
build_incentive_sa <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); id <- cfg$series$eci$wages_excl_incentive_nsa$id
  stop_if_stale(get_eci(ctx, "wages_excl_incentive_nsa")$date, ctx$ref, "Wages excluding incentive paid occupations")
  sa <- seasonal_adjust_incentive(ctx$long, id); base <- incentive_baseline(sa)
  d <- data.frame(date = sa$date, sa = annualize_q(sa$value)); d <- d[!is.na(d$sa), ]
  last <- d[d$date == ctx$ref, ]; if (nrow(last) != 1) stop("The adjusted value is unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  spec <- list(schema = 1L, id = ch$id, type = "column", title = ch$title_neutral,
    subtitle = "Private industry wages and salaries excluding incentive paid occupations, annualized three-month change.",
    caption = credit(ctx, source = "BLS, ECI; seasonally adjusted by the author (X-13)."),
    series = list(list(key = "sa", label = "Seasonally adjusted, annualized", color = cl$blue)), y = list(suffix = "%", decimals = 1),
    ref_lines = list(list(value = round(100 * base, 4), label = "2018-19 avg", color = cl$coral)),
    windows = eci_history_windows(d$date[1], c(4, 8), "2018-01-01"), default_window = "2018", data = rows_of(d, "sa"))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), sa_annualized_pct = round(last$sa, 5), baseline_2018_19_pct = round(100 * base, 5),
    first_observation = ym(min(sa$date)), seasonal_version = attr(sa, "versions")$seasonal, x13binary_version = attr(sa, "versions")$x13binary, adjustment = "seasonal::seas(ts(values, start = c(min(year), 2), frequency = 4)), defaults"))
}

# ---- wages against CPI-U (02_ECI_analysis.R::eci_versus_inflation_graph and compare_cpi_eci) ---------------------------------------------------------------
# Quarterly: ECI private wages (SA, 3-month, annualized by compounding) against headline CPI-U SA (3-month change on the MONTHLY series, annualized,
# joined at the ECI quarter-end month), from the quarter after display_start (the source's year(date) > 2017).
# Year over year: the 4-quarter change in the SA wages INDEX against the 12-month change in CPI-U at the same month, full ECI history.
# Every ECI date must find a CPI value (a date-by-month join silently yields NA otherwise). The source's shaded gap is not drawn.
build_wages_vs_cpi <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  if (identical(p$mode, "quarterly")) { w <- get_eci(ctx, "wages_private_sa"); wd <- data.frame(date = w$date, wages = annualize_q(w$value)); cp <- cpi_change(ctx$cpi, 3); wd <- wd[!is.na(wd$wages), ] }
  else { w <- get_eci(ctx, "wages_private_index"); wd <- data.frame(date = w$date, wages = 100 * (w$value / lag_k(w$value, 4) - 1)); cp <- cpi_change(ctx$cpi, 12); wd <- wd[!is.na(wd$wages), ] }
  stop_if_stale(w$date, ctx$ref, "Private wages")
  cp$cpi <- 100 * cp$cpi; d <- merge(wd, cp, by = "date", all.x = TRUE); d <- d[order(d$date), ]
  if (anyNA(d$cpi)) stop("CPI-U has no value at ECI quarter-end month(s): ", paste(ym(d$date[is.na(d$cpi)]), collapse = ", "), ".", call. = FALSE)
  last <- d[d$date == ctx$ref, ]; if (nrow(last) != 1) stop("Wages and CPI are unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  quarterly <- identical(p$mode, "quarterly")
  disp_yr <- if (quarterly) as.character(as.integer(p$display_after_year) + 1L) else NULL
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = if (quarterly) "Quarterly percent change, annualized." else "Percent change from a year earlier.",
    caption = credit(ctx, source = "BLS, ECI and CPI-U, seasonally adjusted.", notes = " Headline CPI-U."),
    series = list(list(key = "wages", label = "ECI, private wages", color = cl$green), list(key = "cpi", label = "CPI-U, headline", color = cl$coral)),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE,
    windows = if (quarterly) eci_history_windows(d$date[1], c(8, 16), paste0(disp_yr, "-01-01")) else win_list(d$date[1], c(40, 80)),
    default_window = if (quarterly) disp_yr else "max", data = rows_of(d, c("wages", "cpi")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), wages_pct = round(last$wages, 5), cpi_pct = round(last$cpi, 5), wages_minus_cpi_pp = round(last$wages - last$cpi, 5)))
}

# ---- union and nonunion (02_ECI_analysis.R::draw_union, 282-291) ---------------------------------------------------------------------------------------
# BLS's 12-month change, NSA, private wages and salaries, all history, one panel per bargaining status in alphabetical order of the BLS label
# (the source's facet_wrap), one shared y axis. The labels come from ci.subcell (23 Union, 24 Nonunion), confirmed on the first refresh.
build_union <- function(ctx, ch) {
  cfg <- ctx$cfg; cl <- pal(cfg); e <- cfg$series$eci; keys <- c("union_12m_nsa", "nonunion_12m_nsa"); labs <- vapply(keys, \(k) e[[k]]$panel_label, ""); o <- order(labs); keys <- keys[o]; labs <- labs[o]
  x <- lapply(keys, \(k) get_eci(ctx, k)); names(x) <- labs; for (k in labs) { stop_if_stale(x[[k]]$date, ctx$ref, k); if (!identical(x[[k]]$date, x[[1]]$date)) stop("Union and nonunion do not cover the same quarters.", call. = FALSE) }
  d <- data.frame(date = x[[1]]$date, check.names = FALSE); for (k in labs) d[[k]] <- x[[k]]$value
  last <- d[d$date == ctx$ref, ]; if (nrow(last) != 1) stop("Union and nonunion are unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  colors <- c(cl$blue, cl$blue)
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Private industry wages and salaries, twelve-month percent change.", caption = credit(ctx, source = "BLS, ECI, not seasonally adjusted."),
    series = lapply(seq_along(labs), \(i) list(key = labs[i], label = labs[i], color = colors[i])),
    facets = lapply(seq_along(labs), \(i) list(id = labs[i], label = labs[i], series = list(list(key = labs[i], label = labs[i], color = colors[i])))),
    legend = list(), facet_columns = 2L, y = list(suffix = "%", decimals = 1, domain = shared_domain(unlist(d[labs]))),
    windows = win_list(d$date[1], c(20, 40)), default_window = "max", data = rows_of(d, labs))
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref)), setNames(lapply(labs, \(k) last[[k]]), paste0(tolower(labs), "_pct"))))
}

# ---- health insurance against wages (03_healthcare.R: yoy frame and draw_health_vs_wages) -------------------------------------------------------------------
# BLS's 12-month change, NSA, private industry: health insurance (CIU2150000000000A) and wages and salaries (CIU2020000000000A), from
# display_start (the source's year >= 2002) where both exist. The source draws two windows (from 2002 and from 2018) and, in the long one only,
# two dotted markers; here one chart carries both windows and both markers (the 2025 marker also shows in the short window).
# The ECI is an index of employer cost per hour: this is cost growth, not dollars. Faint difference shading shows which series is rising faster.
build_health_vs_wages <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); h <- get_eci(ctx, "health_12m_nsa"); w <- get_eci(ctx, "wages_12m_nsa")
  stop_if_stale(h$date, ctx$ref, "Health insurance"); stop_if_stale(w$date, ctx$ref, "Wages and salaries")
  d <- merge(data.frame(date = w$date, wages = w$value), data.frame(date = h$date, health = h$value), by = "date"); d <- d[order(d$date), ]; d <- d[as.integer(format(d$date, "%Y")) >= as.integer(p$display_start_year), ]
  last <- d[d$date == ctx$ref, ]; if (nrow(last) != 1) stop("Health insurance and wages are unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Employer cost per hour, private industry, twelve-month percent change. Shading shows which series is rising faster.", caption = credit(ctx, source = "BLS, ECI, not seasonally adjusted."),
    series = list(list(key = "health", label = "Health insurance", color = cl$coral), list(key = "wages", label = "Wages and salaries", color = cl$navy)),
    difference_fill = list(opacity = 0.14),
    y = list(suffix = "%", decimals = 1), show_latest = TRUE,
    vlines = lapply(p$vlines, \(v) list(date = v$date, label = v$label, color = cl[[v$color]])),
    windows = list(list(id = "2018", label = "Since 2018 Q1", start = "2018-01-01"), list(id = "max", label = paste0("Max (", quarter_label(d$date[1]), ")"), start = NULL)),
    default_window = "max", data = rows_of(d, c("health", "wages")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), health_pct = last$health, wages_pct = last$wages, health_to_wages_ratio = round(last$health / last$wages, 4)))
}

BUILDERS <- list(four_measures = build_four_measures, long_history = build_long_history, incentive_sa = build_incentive_sa,
                 wages_vs_cpi = build_wages_vs_cpi, union = build_union, health_vs_wages = build_health_vs_wages)

# Series IDs behind a chart (for metadata.json).
series_for_chart <- function(ctx, ch) {
  e <- ctx$cfg$series$eci; i <- function(...) vapply(c(...), \(k) e[[k]]$id, "")
  switch(ch$calc, four_measures = i("wages_private_sa", "wages_civilian_sa", "comp_private_sa", "comp_civilian_sa"), long_history = i("wages_private_sa"), incentive_sa = i("wages_excl_incentive_nsa"),
    wages_vs_cpi = c(if (identical(ch$params$mode, "quarterly")) i("wages_private_sa") else i("wages_private_index"), ctx$cfg$series$cpi$cpi_u_sa$id),
    union = i("union_12m_nsa", "nonunion_12m_nsa"), health_vs_wages = i("health_12m_nsa", "wages_12m_nsa"), character())
}
