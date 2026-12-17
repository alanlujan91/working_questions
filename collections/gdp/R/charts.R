# GDP chart calculations. Each builder takes a context (see calc.R::make_context) and a registry entry and returns
# list(spec, csv, summary). Specs use the shared renderer (public/site/renderer.js, schema 1); values are in display units.
# A builder that cannot honestly produce a figure calls stop(); build.R records that as PENDING with the message, never as current.
# Chart text follows .claude/skills/chart-text: subtitle = what the axis measures, caption = source + caveat + byline, one line each.
#
# QUARTERS. The renderer's date axis and tooltips format every date as a month ("Sep 2026"), and its spec has no quarter option. The
# renderer is not changed here; instead every caption says the data are quarterly and names the latest quarter and its estimate in
# words, generated from the data, and the window buttons count quarters.

pal <- function(cfg) cfg$display$palette
rows_of <- function(df, keys) {   # df has date + keys; NA values are omitted so the renderer sees null
  lapply(seq_len(nrow(df)), function(i) { r <- list(date = format(df$date[i]))
    for (k in keys) if (!is.na(df[[k]][i])) r[[k]] <- round(df[[k]][i], 4); r })
}
ym <- function(d) format(d, "%Y-%m")
# "BEA, seasonally adjusted. Quarterly through 2026 Q3; latest is the advance estimate. Mike Konczal."
credit <- function(ctx, source = "BEA, seasonally adjusted.", notes = "") paste0(source, " Quarterly through ", quarter_label(ctx$ref), "; latest is the ", estimate_label(ctx$estimate), ".", notes, " ", ctx$cfg$display$byline, ".")
win_list <- function(first, disp_start) {
  min_yr <- as.integer(format(first, "%Y"))
  disp_yr <- format(as.Date(disp_start), "%Y")
  wins <- list(list(id = "4q", label = "4 Quarters", months = 12),
               list(id = "8q", label = "8 Quarters", months = 24),
               list(id = disp_yr, label = paste("Since", disp_yr, "Q1"), start = format(as.Date(disp_start))))
  if (min_yr <= 2000L) wins <- c(wins, list(list(id = "2000", label = "Since 2000 Q1", start = "2000-01-01")))
  if (min_yr <= 1980L) wins <- c(wins, list(list(id = "1980", label = "Since 1980 Q1", start = "1980-01-01")))
  c(wins, list(list(id = "max", label = paste0("Max (", quarter_label(first), ")"), start = NULL)))
}
stop_if_stale <- function(dates, ref, what) {
  last <- max(dates)
  if (last < ref) stop(what, " ends ", quarter_label(last), ", before reference quarter ", quarter_label(ref), ".", call. = FALSE)
}
shared_domain <- function(values, extra = numeric()) { rng <- range(values, extra, 0, na.rm = TRUE); pad <- 0.08 * diff(rng); c(round(rng[1] - if (rng[1] < 0) pad else 0, 2), round(rng[2] + pad, 2)) }

# ---- growth overview (01_real_gdp.R:16-155, 160-302) ---------------------------------------------------------------------------------------------
# BEA's published quarterly rate (percent, annual rate; Table 1.4.1) for real GDP and for real final sales to private domestic purchasers,
# columns from display_start, one shared y axis (the source's facet_wrap default). Two reference lines per panel: the compound annual
# growth of the hard-coded calendar-year baselines in config.yml (calc.R::baseline_cagr). Not drawn, because the renderer has no such
# option: the source's highlight colour for the latest quarter and the value printed inside each bar (tooltips carry the values).
build_growth_overview <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  parts <- list(`Real GDP` = ctx$growth$gdp, `Final sales to private domestic purchasers` = ctx$growth$final_sales)
  for (k in names(parts)) stop_if_stale(parts[[k]]$date, ctx$ref, k)
  if (!identical(parts[[1]]$date, parts[[2]]$date)) stop("The two growth series do not cover the same quarters.", call. = FALSE)
  base <- lapply(cfg$baselines, \(b) vapply(parts, \(d) 100 * baseline_cagr(d, unlist(b$years), paste(b$label, "")), 0))
  d <- data.frame(date = parts[[1]]$date, check.names = FALSE); for (k in names(parts)) d[[k]] <- parts[[k]]$value
  d <- d[apply(!is.na(d[, names(parts), drop = FALSE]), 1, all), ]
  last <- d[d$date == ctx$ref, ]; if (nrow(last) != 1 || anyNA(last[names(parts)])) stop("Growth is unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  keys <- names(parts); bl <- unlist(base); def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "column", facet_type = "column", title = ch$title_neutral,
    subtitle = "Quarterly percent change in real output, annual rate.", caption = credit(ctx),
    series = lapply(keys, \(k) list(key = k, label = k, color = cl$navy)),
    facets = lapply(keys, \(k) list(id = k, label = k, title_lines = as.list(strwrap(k, 28)), series = list(list(key = k, label = k, color = cl$navy)),
      ref_lines = lapply(seq_along(cfg$baselines), \(i) list(value = round(base[[i]][[k]], 4), label = cfg$baselines[[i]]$label, color = cl[[cfg$baselines[[i]]$color]])))),
    legend = c(list(list(label = "Quarterly growth", color = cl$navy)), lapply(cfg$baselines, \(b) list(label = paste(b$label, "(compound annual)"), color = cl[[b$color]], dash = "2,4"))),
    facet_columns = 2L, y = list(suffix = "%", decimals = 1, shared = TRUE),
    windows = win_list(d$date[1], p$display_start), default_window = def_yr, data = rows_of(d, keys))
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate,
    gdp_growth_pct = last[[keys[1]]], final_sales_growth_pct = last[[keys[2]]]),
    setNames(lapply(seq_along(cfg$baselines), \(i) as.list(round(base[[i]], 5))), vapply(cfg$baselines, \(b) b$id, ""))))
}

# ---- growth over four quarters (01_real_gdp.R:307-386) ---------------------------------------------------------------------------------------------
# From levels (chained dollars for GDP, a quantity index for final sales): value / lag(value, 4) - 1, a positional lag guarded by
# assert_contiguous. Unrounded, so it differs from compounding BEA's one-decimal rates. Display from display_start; shared y axis.
# Not drawn: the source's highlighted fourth-quarter points for 2023 to 2025 (facet panels carry no point markers in the renderer).
build_growth_yoy <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  parts <- list(`Real GDP` = ctx$levels$gdp, `Final sales to private domestic purchasers` = ctx$levels$final_sales)
  for (k in names(parts)) stop_if_stale(parts[[k]]$date, ctx$ref, k)
  y <- lapply(parts, yoy_change)
  d <- data.frame(date = y[[1]]$date, check.names = FALSE); for (k in names(parts)) d[[k]] <- 100 * y[[k]]$yoy[match(d$date, y[[k]]$date)]
  d <- d[apply(!is.na(d[, names(parts), drop = FALSE]), 1, all), ]
  last <- d[d$date == ctx$ref, ]; keys <- names(parts); def_yr <- format(as.Date(p$display_start), "%Y")
  if (nrow(last) != 1 || anyNA(last[keys])) stop("Four-quarter growth is unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Percent change from the same quarter one year earlier.", caption = credit(ctx),
    series = lapply(keys, \(k) list(key = k, label = k, color = cl$navy)),
    facets = lapply(keys, \(k) list(id = k, label = k, title_lines = as.list(strwrap(k, 28)), series = list(list(key = k, label = k, color = cl$navy)))),
    legend = list(), facet_columns = 2L, y = list(suffix = "%", decimals = 1, shared = TRUE),
    windows = win_list(d$date[1], p$display_start), default_window = def_yr, data = rows_of(d, keys))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate,
    gdp_yoy_pct = round(last[[keys[1]]], 5), final_sales_yoy_pct = round(last[[keys[2]]], 5)))
}

# ---- contributions to real GDP growth (02_contribute_rgdp.R:6-68; 03_contribute_investment.R:8-53) --------------------------------------------------
# BEA's additive contributions (Table 1.1.2, percentage points at an annual rate), one column panel per component, from display_start, one
# shared y axis (the source's facet_wrap default). The source's bar labels (>= 0.3 pp or 0.1 pp) are not drawn; tooltips carry the values.
# params.series: [key, ...] in panel order; params.panel_labels: key -> label.
build_contributions <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); keys <- unlist(p$series); labels <- unlist(p$panel_labels)[keys]
  parts <- lapply(setNames(keys, labels), \(k) ctx$contributions[[k]])
  for (k in names(parts)) stop_if_stale(parts[[k]]$date, ctx$ref, k)
  for (k in names(parts)) if (!identical(parts[[k]]$date, parts[[1]]$date)) stop("Contribution series do not cover the same quarters.", call. = FALSE)
  d <- data.frame(date = parts[[1]]$date, check.names = FALSE); for (k in names(parts)) d[[k]] <- parts[[k]]$value
  d <- d[apply(!is.na(d[, names(parts), drop = FALSE]), 1, all), ]
  last <- d[d$date == ctx$ref, ]; lab <- names(parts); def_yr <- format(as.Date(p$display_start), "%Y")
  if (nrow(last) != 1 || anyNA(last[lab])) stop("Contributions are unavailable for the reference quarter (", quarter_label(ctx$ref), ").", call. = FALSE)
  colors <- c(cl$navy, cl$coral, cl$green, cl$gold)[seq_along(lab)]
  spec <- list(schema = 1L, id = ch$id, type = "column", facet_type = "column", title = ch$title_neutral,
    subtitle = p$subtitle, caption = credit(ctx, notes = p$caption_note %||% ""),
    series = lapply(seq_along(lab), \(i) list(key = lab[i], label = lab[i], color = colors[i])),
    facets = lapply(seq_along(lab), \(i) list(id = lab[i], label = lab[i], series = list(list(key = lab[i], label = lab[i], color = colors[i])))),
    facet_columns = if (length(lab) == 4) 2L else NULL,
    y = list(suffix = " pp", decimals = 1, signed = TRUE, shared = TRUE),
    windows = win_list(d$date[1], p$display_start), default_window = def_yr, data = rows_of(d, lab))
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate),
    setNames(lapply(lab, \(k) last[[k]]), paste0(gsub("[^a-z]+", "_", tolower(lab)), "_pp")), list(sum_of_panels_pp = round(sum(unlist(last[lab])), 4))))
}

# ---- revisions between two estimates of one quarter ------------------------------------------------------------------------------------------------
# Second estimate minus advance estimate (or third minus second), read from two saved runs of the SAME quarter (calc.R::vintage_pair). Each chart pins its
# earlier run in params.prior_run. A category_bar chart: one horizontal bar per item, one panel per group. Offline.
revision_caption <- function(ctx, pair, note = "") paste0("BEA, seasonally adjusted. ", quarter_label(ctx$ref), ", ", pair$cur_estimate, " estimate less ", pair$prior_estimate, " estimate.", note, " ", ctx$cfg$display$byline, ".")
cat_bar_spec <- function(ch, p, caption, rows, groups, suffix = " pp", decimals = 1) {
  list(schema = 1L, id = ch$id, type = "category_bar", title = ch$title_neutral, subtitle = p$subtitle, caption = caption,
    groups = lapply(groups, \(g) list(id = g$id, label = g$label)), series = list(), color = "#2c3254",
    y = list(suffix = suffix, decimals = decimals, signed = TRUE), panel_columns = 1L, data = rows)
}
build_revisions_contributions <- function(ctx, ch) {
  p <- ch$params; pair <- vintage_pair(ctx$root, ctx$run_id, p$prior_run, "T10102")
  rows <- list(); out <- list(); o <- 0L
  for (g in p$panels) for (it in g$items) {
    cur <- vintage_value(pair$cur, it, ctx$ref); pri <- vintage_value(pair$prior, it, ctx$ref); rev <- round(cur - pri, 4); o <- o + 1L
    rows[[o]] <- list(group = g$id, name = it$name, value = rev, order = which(vapply(g$items, \(x) identical(x$name, it$name), TRUE)),
      tip = sprintf("%s\nRevision: %+.2f pp\n%s: %.2f\n%s: %.2f", it$name, rev, tools::toTitleCase(pair$prior_estimate), pri, tools::toTitleCase(pair$cur_estimate), cur))
    out[[o]] <- data.frame(panel = g$label, item = it$name, prior_estimate = pri, current_estimate = cur, revision_pp = rev)
  }
  csv <- do.call(rbind, out)
  maj <- csv[csv$panel == p$panels[[1]]$label, ]; parts <- maj[maj$item != "Real GDP", ]
  summary <- c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate, prior_run = p$prior_run, prior_estimate = pair$prior_estimate,
      gdp_revision_pp = maj$revision_pp[maj$item == "Real GDP"], sum_of_major_components_pp = round(sum(parts$revision_pp), 4),
      earlier_quarters_changed = count_earlier_quarters_changed(pair, ctx$ref, "T10102")),
    setNames(as.list(csv$revision_pp), paste0(gsub("[^a-z]+", "_", tolower(csv$item)), "_revision_pp")))
  list(spec = cat_bar_spec(ch, p, revision_caption(ctx, pair), rows, p$panels, decimals = 2), csv = csv, summary = summary)
}

# For each measure: revision to nominal growth, to price inflation and to real growth. Real growth is roughly nominal growth minus price inflation (rates compound, and BEA's rates are rounded to one decimal), so a revision to real
# output that comes with a revision to prices in the opposite direction is a deflator revision, not a spending revision.
build_revisions_price_nominal <- function(ctx, ch) {
  p <- ch$params; pair <- vintage_pair(ctx$root, ctx$run_id, p$prior_run, c("T10101", "T10105", "T10107"))
  rows <- list(); out <- list(); o <- 0L
  for (g in p$panels) {
    v <- list(nominal = c(vintage_nominal_growth(pair$prior, g$nominal, ctx$ref), vintage_nominal_growth(pair$cur, g$nominal, ctx$ref)),
              price = c(vintage_value(pair$prior, g$price, ctx$ref), vintage_value(pair$cur, g$price, ctx$ref)),
              real = c(vintage_value(pair$prior, g$real, ctx$ref), vintage_value(pair$cur, g$real, ctx$ref)))
    for (k in seq_along(v)) { o <- o + 1L; nm <- c(nominal = "Spending (nominal)", price = "Prices", real = "Real output")[[names(v)[k]]]; rev <- round(v[[k]][2] - v[[k]][1], 4)
      rows[[o]] <- list(group = g$id, name = nm, value = rev, order = k,
        tip = sprintf("%s: %s\nRevision: %+.1f pp\n%s: %.1f%%\n%s: %.1f%%", g$label, nm, rev, tools::toTitleCase(pair$prior_estimate), v[[k]][1], tools::toTitleCase(pair$cur_estimate), v[[k]][2]))
      out[[o]] <- data.frame(measure = g$label, series = nm, prior_estimate_pct = v[[k]][1], current_estimate_pct = v[[k]][2], revision_pp = rev) }
  }
  csv <- do.call(rbind, out)
  summary <- c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate, prior_run = p$prior_run, prior_estimate = pair$prior_estimate),
    setNames(as.list(round(csv$revision_pp, 3)), paste0(gsub("[^a-z]+", "_", tolower(paste(csv$measure, csv$series))), "_revision_pp")))
  note <- ""
  list(spec = cat_bar_spec(ch, p, revision_caption(ctx, pair, note), rows, p$panels), csv = csv, summary = summary)
}

# Growth of the reference quarter by measure, each item read from the earlier or the current vintage (params.panels[].items[].from).
build_revisions_measures <- function(ctx, ch) {
  p <- ch$params; pair <- vintage_pair(ctx$root, ctx$run_id, p$prior_run, "T11701"); rows <- list(); out <- list(); o <- 0L
  for (g in p$panels) for (k in seq_along(g$items)) { it <- g$items[[k]]; o <- o + 1L
    v <- round(vintage_value(pair[[if (identical(it$from, "prior")) "prior" else "cur"]], it, ctx$ref), 4)
    est <- if (identical(it$from, "prior")) pair$prior_estimate else pair$cur_estimate
    rows[[o]] <- list(group = g$id, name = it$name, value = v, order = k, tip = sprintf("%s\n%.1f%% (%s estimate)", it$name, v, est))
    out[[o]] <- data.frame(panel = g$label, item = it$name, estimate = est, growth_pct = v) }
  csv <- do.call(rbind, out)
  get <- function(n) csv$growth_pct[csv$item == n]
  list(spec = cat_bar_spec(ch, p, paste0("BEA, seasonally adjusted. ", quarter_label(ctx$ref), ". ", ctx$cfg$display$byline, "."), rows, p$panels, suffix = "%"), csv = csv,
    summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate, prior_run = p$prior_run,
      gdp_advance_pct = get("GDP, advance"), gdp_second_pct = get("GDP, second"), gdi_pct = get("GDI"), average_gdp_gdi_pct = get("Average of GDP and GDI")))
}

# Advance, second and revision for one or more summed contribution lines (Table 1.5.2): the information-processing-plus-software proxy analysts use for AI
# investment. A proxy, not a measurement (see the chart YAML note).
build_revisions_ai_proxy <- function(ctx, ch) {
  p <- ch$params; pair <- vintage_pair(ctx$root, ctx$run_id, p$prior_run, unique(unlist(lapply(p$panels, \(g) vapply(g$parts, \(s) s$table, ""))))); rows <- list(); out <- list(); o <- 0L
  for (g in p$panels) {
    pri <- sum(vapply(g$parts, \(s) vintage_value(pair$prior, s, ctx$ref), 0)); cur <- sum(vapply(g$parts, \(s) vintage_value(pair$cur, s, ctx$ref), 0))
    v <- c(`Advance estimate` = pri, `Second estimate` = cur, Revision = cur - pri)
    for (k in seq_along(v)) { o <- o + 1L; val <- round(v[[k]], 4)
      rows[[o]] <- list(group = g$id, name = names(v)[k], value = val, order = k, tip = sprintf("%s\n%s: %+.2f pp", g$label, names(v)[k], val))
      out[[o]] <- data.frame(panel = g$label, series = names(v)[k], contribution_pp = val) }
  }
  csv <- do.call(rbind, out); gv <- function(id, k) csv$contribution_pp[csv$panel == Filter(\(g) g$id == id, p$panels)[[1]]$label & csv$series == k]
  list(spec = cat_bar_spec(ch, p, revision_caption(ctx, pair), rows, p$panels, decimals = 2), csv = csv,
    summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate, prior_run = p$prior_run,
      revisions_pp = as.list(setNames(round(csv$contribution_pp[csv$series == "Revision"], 4), gsub("[^a-z]+", "_", tolower(csv$panel[csv$series == "Revision"]))))))
}

# ---- AI-related demand (see calc.R::ai_component) ---------------------------------------------------------------------------------------------------
ai_at <- function(tables, p, ids, d, col = "q") sum(vapply(ids, \(i) { x <- ai_component(tables, p$components[[i]], p$gdp_nominal); v <- x[[col]][x$date == d]; if (length(v) != 1 || is.na(v)) stop("No ", col, " for ", i, " at ", format(d), call. = FALSE); v }, 0))
est_names <- function(pair) c(prior = paste(tools::toTitleCase(pair$prior_estimate), "estimate"), cur = paste(tools::toTitleCase(pair$cur_estimate), "estimate"))

# Gross, investment side only: information processing equipment, software and data centers (Table 5.4, BEA's own line), advance, second and revision.
build_ai_gross_revision <- function(ctx, ch) {
  p <- ch$params; pair <- vintage_pair(ctx$root, ctx$run_id, p$prior_run, ai_table_ids(p)); en <- est_names(pair); rows <- list(); out <- list(); o <- 0L
  for (g in p$panels) { ids <- unlist(g$use); pri <- ai_at(pair$prior, p, ids, ctx$ref); cur <- ai_at(pair$cur, p, ids, ctx$ref)
    v <- setNames(c(pri, cur, cur - pri), c(en[["prior"]], en[["cur"]], "Revision"))
    for (k in seq_along(v)) { o <- o + 1L; val <- round(v[[k]], 4)
      rows[[o]] <- list(group = g$id, name = names(v)[k], value = val, order = k, tip = sprintf("%s\n%s: %+.2f pp", g$label, names(v)[k], val))
      out[[o]] <- data.frame(panel = g$label, series = names(v)[k], contribution_pp = val) } }
  csv <- do.call(rbind, out)
  rv <- csv[csv$series == "Revision", ]
  list(spec = cat_bar_spec(ch, p, revision_caption(ctx, pair), rows, p$panels, decimals = 2), csv = csv,
    summary = c(list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate, prior_run = p$prior_run),
      setNames(as.list(rv$contribution_pp), paste0(gsub("[^a-z]+", "_", tolower(rv$panel)), "_revision_pp")),
      list(all_three_advance_pp = csv$contribution_pp[grepl("^All three", csv$panel) & csv$series == en[["prior"]]], all_three_second_pp = csv$contribution_pp[grepl("^All three", csv$panel) & csv$series == en[["cur"]]])))
}

# Net of imports: every component, three panels (advance, second, revision), plus the net total.
build_ai_net_revision <- function(ctx, ch) {
  p <- ch$params; pair <- vintage_pair(ctx$root, ctx$run_id, p$prior_run, ai_table_ids(p)); en <- est_names(pair); ids <- unlist(p$order)
  names_of <- vapply(ids, \(i) p$components[[i]]$name, ""); groups <- list(list(id = "prior", label = en[["prior"]]), list(id = "cur", label = en[["cur"]]), list(id = "rev", label = "Revision"))
  vals <- lapply(ids, \(i) { a <- ai_at(pair$prior, p, i, ctx$ref); b <- ai_at(pair$cur, p, i, ctx$ref); c(prior = a, cur = b, rev = b - a) }); names(vals) <- ids
  tot <- Reduce(`+`, vals); rows <- list(); o <- 0L
  for (g in groups) { all_rows <- c(vals, list(net = tot)); nm <- c(names_of, "Net contribution")
    for (k in seq_along(all_rows)) { o <- o + 1L; val <- round(all_rows[[k]][[g$id]], 4)
      rows[[o]] <- list(group = g$id, name = nm[k], value = val, order = k, tip = sprintf("%s\n%s: %+.2f pp", nm[k], g$label, val)) } }
  csv <- data.frame(component = rep(c(names_of, "Net contribution"), 3), series = rep(c(en[["prior"]], en[["cur"]], "Revision"), each = length(ids) + 1),
    contribution_pp = vapply(rows, \(r) r$value, 0))
  list(spec = cat_bar_spec(ch, p, revision_caption(ctx, pair), rows, groups, decimals = 2), csv = csv,
    summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate, prior_run = p$prior_run,
      net_advance_pp = round(tot[["prior"]], 4), net_second_pp = round(tot[["cur"]], 4), net_revision_pp = round(tot[["rev"]], 4),
      imports_second_pp = round(vals$imports[["cur"]], 4), imports_revision_pp = round(vals$imports[["rev"]], 4)))
}

# Quarterly and four-quarter net contribution over time, second-estimate vintage of the current run.
build_ai_net_series <- function(ctx, ch) {
  p <- ch$params; cl <- pal(ctx$cfg); tabs <- run_tables(ctx$root, ctx$run_id, ai_table_ids(p)); tabs <- tabs[tabs$date <= ctx$ref, ]
  parts <- lapply(p$components[unlist(p$order)], \(c) ai_component(tabs, c, p$gdp_nominal)); for (x in parts) stop_if_stale(x$date, ctx$ref, "AI component")
  d <- Reduce(function(a, b) merge(a, b, by = "date"), lapply(seq_along(parts), \(i) setNames(parts[[i]], c("date", paste0("q", i), paste0("y", i)))))
  d <- d[order(d$date), ]; out <- data.frame(date = d$date, quarterly = rowSums(d[, grepl("^q", names(d)), drop = FALSE]), four_quarter = rowSums(d[, grepl("^y", names(d)), drop = FALSE]))
  out <- out[out$date >= as.Date(p$display_start), ]; last <- out[out$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last)) stop("The net contribution is unavailable for the reference quarter.", call. = FALSE)
  keys <- c("quarterly", "four_quarter")
  spec <- list(schema = 1L, id = ch$id, type = "grouped_column", title = ch$title_neutral, subtitle = p$subtitle, caption = credit(ctx),
    series = list(list(key = "quarterly", label = "Quarterly", color = cl$coral), list(key = "four_quarter", label = "Four-quarter", color = cl$navy)),
    y = list(suffix = " pp", decimals = 2, signed = TRUE),
    windows = list(list(id = "4q", label = "4 Quarters", months = 12), list(id = "8q", label = "8 Quarters", months = 24),
                   list(id = "max", label = paste0("Max (", quarter_label(out$date[1]), ")"), start = NULL)),
    default_window = "max", data = rows_of(out, keys))
  list(spec = spec, csv = out, summary = list(latest_observation = ym(ctx$ref), latest_quarter = quarter_label(ctx$ref), estimate = ctx$estimate,
    quarterly_pp = round(last$quarterly, 4), four_quarter_pp = round(last$four_quarter, 4)))
}

BUILDERS <- list(growth_overview = build_growth_overview, growth_yoy = build_growth_yoy, contributions = build_contributions,
  revisions_contributions = build_revisions_contributions, revisions_price_nominal = build_revisions_price_nominal, revisions_measures = build_revisions_measures, revisions_ai_proxy = build_revisions_ai_proxy,
  ai_gross_revision = build_ai_gross_revision, ai_net_revision = build_ai_net_revision, ai_net_series = build_ai_net_series)

ai_series_for <- function(ch) unlist(lapply(ch$params$components, \(c) c(sprintf("%s:%d %s", c$real$table, c$real$line, c$real$code), sprintf("%s:%d %s", c$nominal$table, c$nominal$line, c$nominal$code))))
# Series behind a chart (for metadata.json): "<table>:<line> <code>".
series_for_chart <- function(ctx, ch) {
  s <- ctx$cfg$series; f <- function(x) sprintf("%s:%d %s", x$table, x$line, x$code)
  switch(ch$calc, growth_overview = c(f(s$growth$gdp), f(s$growth$final_sales)), growth_yoy = c(f(s$levels$gdp), f(s$levels$final_sales)),
    contributions = vapply(unlist(ch$params$series), \(k) f(s$contributions[[k]]), ""),
    revisions_contributions = unlist(lapply(ch$params$panels, \(g) vapply(g$items, f, ""))),
    revisions_price_nominal = unlist(lapply(ch$params$panels, \(g) c(f(g$real), f(g$price), f(g$nominal)))),
    revisions_measures = unlist(lapply(ch$params$panels, \(g) vapply(g$items, f, ""))),
    ai_gross_revision = ai_series_for(ch), ai_net_revision = ai_series_for(ch), ai_net_series = ai_series_for(ch),
    revisions_ai_proxy = unique(unlist(lapply(ch$params$panels, \(g) vapply(g$parts, f, "")))), character())
}
