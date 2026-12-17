# JOLTS chart calculations. Each builder takes a context (see calc.R::make_context) and a registry entry and returns
# list(spec, csv, summary). Specs use the shared renderer (public/site/renderer.js, schema 1); values are in display units.
# A builder that cannot honestly produce a figure calls stop(); build.R records that as PENDING with the message, never as current.
# Chart text follows .claude/skills/chart-text: subtitle = what the axis measures, caption = source + caveat + byline, one line each.

pal <- function(cfg) cfg$display$palette
rows_of <- function(df, keys) {   # df has date + keys; NA values are omitted so the renderer sees null (a gap in a line)
  lapply(seq_len(nrow(df)), function(i) { r <- list(date = format(df$date[i]))
    for (k in keys) if (!is.na(df[[k]][i])) r[[k]] <- round(df[[k]][i], 4); r })
}
ym <- function(d) format(d, "%Y-%m")
credit <- function(cfg, source, notes = "") paste0(source, notes, " ", cfg$display$byline, ".")
max_label <- function(start) paste0("Max (", format(as.Date(start), "%Y"), ")")
jolts_history_windows <- function(min_date, disp_start, base_wins) {
  min_yr <- as.integer(format(min_date, "%Y"))
  disp_yr <- format(as.Date(disp_start), "%Y")
  wins <- c(base_wins, list(list(id = disp_yr, label = paste("Since", disp_yr), start = format(as.Date(disp_start)))))
  if (min_yr <= 2015L) wins <- c(wins, list(list(id = "2015", label = "Since 2015", start = "2015-01-01")))
  c(wins, list(list(id = "max", label = max_label(min_date), start = NULL)))
}
# Months inside the plotted range where a plotted series has no value (the October 2025 household survey). Named in the caption.
gap_months <- function(d, keys) { g <- as.Date(character()); for (k in keys) { v <- d$date[!is.na(d[[k]])]; if (length(v)) g <- c(g, d$date[d$date > min(v) & d$date < max(v) & is.na(d[[k]])]) }; sort(unique(g)) }

# ---- hires, quits and job openings rates against a baseline average (scripts/02_jolts_scripts.R::draw_three_headlines) ------------------
# Rule: the published rate, no transformation. Dashed line per panel = arithmetic mean over the inclusive baseline window.
# params: baseline_start, baseline_end, baseline_label (ref-line label), display_start; optional unrate_target guards the window
# with the source's check that unemployment averaged that rate over it (01_monthly_analysis.R:63-65).
build_three_measures <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); j <- cfg$series$jolts
  parts <- list(Hires = j$hires_rate, Quits = j$quits_rate, `Job openings` = j$openings_rate)   # panel order of the source
  measure_color <- list(Hires = cl$navy, Quits = cl$coral, `Job openings` = cl$green)
  x <- lapply(parts, \(s) get_series(ctx, s$id))
  for (k in names(parts)) { stop_if_stale(x[[k]], ctx$ref, paste(k, "rate")); if (!identical(x[[k]]$date, x[[1]]$date)) stop("The three rates do not cover the same months.", call. = FALSE) }
  ur_mean <- if (!is.null(p$unrate_target)) check_unrate_window(ctx, p$baseline_start, p$baseline_end, p$unrate_target) else NULL
  base <- vapply(names(parts), \(k) baseline_mean(x[[k]], p$baseline_start, p$baseline_end, paste(k, "rate")), 0)
  d <- data.frame(date = x[[1]]$date, check.names = FALSE); for (k in names(parts)) d[[k]] <- x[[k]]$value
  last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last[names(parts)])) stop("Rates are unavailable for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Total nonfarm. Hires and quits as a percent of employment; openings as a percent of employment plus openings.",
    caption = credit(cfg, "BLS, JOLTS, seasonally adjusted.", paste0(p$caption_note %||% "", preliminary_note(ctx, vapply(parts, \(s) s$id, "")))),
    # One color per measure; the dashed baseline repeats its own line's color (the dash, not a new color, marks it as the average).
    series = lapply(names(parts), \(k) list(key = k, label = k, color = measure_color[[k]])),
    facets = lapply(names(parts), \(k) list(id = k, label = k, series = list(list(key = k, label = k, color = measure_color[[k]])),
      ref_lines = list(list(value = round(base[[k]], 4), label = p$baseline_label, color = measure_color[[k]], label_at = "start")))),
    legend = list(list(label = "Monthly rate", color = cl$grey), list(label = paste(p$baseline_legend, "average"), color = cl$grey, dash = "2,4")),
    y = list(suffix = "%", decimals = 1),
    windows = jolts_history_windows(d$date[1], p$display_start, list(list(id = "1y", label = "1 Year", months = 12), list(id = "3y", label = "3 Years", months = 36))),
    default_window = def_yr, data = rows_of(d, names(parts)))
  list(spec = spec, csv = d, summary = c(list(latest_observation = ym(ctx$ref), baseline_window = paste(p$baseline_start, "to", p$baseline_end, "(inclusive)")),
    setNames(lapply(names(parts), \(k) last[[k]]), c("hires_rate_pct", "quits_rate_pct", "openings_rate_pct")),
    setNames(lapply(names(parts), \(k) round(base[[k]], 5)), c("hires_baseline_pct", "quits_baseline_pct", "openings_baseline_pct")),
    if (!is.null(ur_mean)) list(unemployment_rate_mean_over_baseline = round(ur_mean, 5))))
}

# ---- job openings rate by industry (scripts/02_jolts_scripts.R::job_openings_by_industry) --------------------------------------------------
# Rule: the published job openings rate for total nonfarm and eleven industries (IDs pinned in config.yml), display from display_start,
# dashed line = each panel's calendar-baseline-year mean. Panels in alphabetical order of the (renamed) label, as in the source.
# params$measure picks the BLS data element: JOR job openings rate (default), HIR hires rate, QUR quits rate (same industries, same panels).
build_openings_by_industry <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); ind <- cfg$series$industries
  measure <- p$measure %||% "JOR"; what <- INDUSTRY_MEASURES[[measure]]
  if (is.null(what)) stop("Unknown industry measure ", measure, ".", call. = FALSE)
  if (length(ind) != 12) stop("config.yml must pin exactly 12 industry series (total nonfarm plus eleven); found ", length(ind), ".", call. = FALSE)
  labels <- vapply(ind, \(s) s$label, ""); ids <- industry_ids(cfg, measure); o <- order(labels); labels <- labels[o]; ids <- ids[o]
  x <- lapply(setNames(ids, labels), \(id) get_series(ctx, id))
  for (k in labels) { stop_if_stale(x[[k]], ctx$ref, paste(k, what, "rate")); if (!identical(x[[k]]$date, x[[1]]$date)) stop("Industry series do not cover the same months.", call. = FALSE) }
  yr <- as.integer(p$baseline_year); bs <- sprintf("%d-01-01", yr); be <- sprintf("%d-12-01", yr)
  base <- vapply(labels, \(k) baseline_mean(x[[k]], bs, be, k), 0)
  d <- data.frame(date = x[[1]]$date, check.names = FALSE); for (k in labels) d[[k]] <- x[[k]]$value
  last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last[labels])) stop("Industry rates are unavailable for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = switch(measure, JOR = "Job openings as a percent of employment plus job openings.", HIR = "Hires as a percent of employment.", QUR = "Quits as a percent of employment."),
    caption = credit(cfg, "BLS, JOLTS, seasonally adjusted.", preliminary_note(ctx, ids)),
    series = lapply(labels, \(k) list(key = k, label = k, color = cl$navy)),
    facets = lapply(labels, \(k) list(id = k, label = k, title_lines = as.list(strwrap(k, 24)), series = list(list(key = k, label = k, color = cl$navy)),   # long names wrap in narrow panels
      ref_lines = list(list(value = round(base[[k]], 4), label = paste(yr, "avg"), color = cl$coral, label_at = "start")))),
    legend = list(list(label = "Monthly rate", color = cl$navy), list(label = paste(yr, "average"), color = cl$coral, dash = "2,4")),
    facet_columns = 3L, png_layout = "natural", y = list(suffix = "%", decimals = 1),
    windows = jolts_history_windows(d$date[1], p$display_start, list(list(id = "1y", label = "1 Year", months = 12), list(id = "3y", label = "3 Years", months = 36))),
    default_window = def_yr, data = rows_of(d, labels))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), panels = length(labels), baseline_year = yr,
    latest_pct = as.list(setNames(unlist(last[labels]), labels)), baseline_pct = as.list(round(base, 5))))
}

# ---- matching efficiency (scripts/02_jolts_scripts.R::draw_efficiency_curve) ---------------------------------------------------------------
# Rule: calc.R::matching_efficiency, full history. A month without an unemployment rate has no value (NA in data.csv, null in the spec).
# The line is drawn straight across config display.bridge_dates only (October 2025), the jobs-page rule; any other gap breaks the line.
build_matching_efficiency <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); j <- cfg$series$jolts
  stop_if_stale(get_series(ctx, j$hires_rate$id), ctx$ref, "Hires rate"); stop_if_stale(get_series(ctx, j$openings_rate$id), ctx$ref, "Job openings rate")
  m <- matching_efficiency(ctx, alpha = p$alpha, base = as.Date(p$base_month))
  d <- data.frame(date = m$date, index = m$matching_efficiencyN)
  last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || is.na(last$index)) stop("Matching efficiency is unavailable for the reference month (", ym(ctx$ref), "): no unemployment rate or JOLTS rate for that month.", call. = FALSE)
  gaps <- gap_months(d, "index")
  # The caption states what the index is (two lines allowed for this chart: charts/jolts-matching-efficiency.yml caption_lines).
  note <- paste0(" Total nonfarm hires rate / (civilian unemployment rate^", p$alpha, " x total nonfarm job openings rate^", 1 - p$alpha, "), ",
    format(as.Date(p$base_month), "%B %Y"), " = 1.", if (length(gaps)) paste0(" No ", paste(format(gaps, "%B %Y"), collapse = ", "), " unemployment rate."),
    preliminary_note(ctx, c(j$hires_rate$id, j$openings_rate$id)))
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Hires rate relative to the unemployment and job openings rates. Index.",
    caption = credit(cfg, "BLS JOLTS and CPS, seasonally adjusted.", note),
    series = list(list(key = "index", label = "Matching efficiency", color = cl$navy)),
    bridge_dates = as.list(unlist(cfg$display$bridge_dates)),   # display only: the line is drawn straight across; the value stays missing
    y = list(decimals = 2), show_latest = TRUE, ref_lines = list(list(value = 1, label = format(as.Date(p$base_month), "%b %Y"), color = cl$coral)),
    windows = list(list(id = "3y", label = "3 Years", months = 36), list(id = "10y", label = "10 Years", months = 120), list(id = "max", label = max_label(min(d$date)), start = NULL)),
    default_window = "max", data = rows_of(d, "index"))
  list(spec = spec, csv = m, summary = list(latest_observation = ym(ctx$ref), index = round(last$index, 5), alpha = p$alpha, base_month = p$base_month,
    months_without_unemployment_rate = as.list(ym(gaps))))
}

# ---- job openings against unemployed workers (jobs repo 15_openings_vs_unemployed.R) -----------------------------------------------------
# Rule: levels in millions, from display_start. The unemployed line may run one month past openings (CPS is ahead of JOLTS), as in the source.
# The missing October 2025 unemployed point stays missing in the data; the line is drawn straight across it (display.bridge_dates), as the
# legacy chart did and as the jobs page does. The caption says where each line ends and names the missing survey month.
build_openings_vs_unemployed <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg)
  stop_if_stale(get_series(ctx, cfg$series$jolts$openings_level$id), ctx$ref, "Job openings"); stop_if_stale(get_series(ctx, cfg$series$cps$unemployed$id), ctx$ref, "Unemployed")
  d <- openings_vs_unemployed(ctx)
  d <- d[!is.na(d$openings) | !is.na(d$unemployed), ]
  last <- d[d$date == ctx$ref, ]
  if (nrow(last) != 1 || anyNA(last[c("openings", "unemployed")])) stop("Openings or unemployed is unavailable for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  gaps <- gap_months(d, c("unemployed", "openings"))
  def_yr <- format(as.Date(p$display_start), "%Y")
  spec <- list(schema = 1L, id = ch$id, type = "line", title = ch$title_neutral,
    subtitle = "Total nonfarm job openings and unemployed workers, millions. Shading shows which is higher.",
    caption = credit(cfg, "BLS, JOLTS and CPS, seasonally adjusted.", paste0(
      " Openings through ", format(max(d$date[!is.na(d$openings)]), "%B %Y"), if (nzchar(preliminary_note(ctx, cfg$series$jolts$openings_level$id))) " (preliminary)" else "",
      "; unemployed through ", format(max(d$date[!is.na(d$unemployed)]), "%B %Y"), ".",
      if (length(gaps)) paste0(" No ", paste(format(gaps, "%B %Y"), collapse = ", "), " household survey.") else "")),
    series = list(
      list(key = "unemployed", label = "Unemployed workers", color = cl$coral, subtitle = "Unemployed workers, millions."),
      list(key = "openings", label = "Job openings", color = cl$navy, subtitle = "Total nonfarm job openings, millions.")
    ),
    difference_fill = list(opacity = 0.14),
    bridge_dates = as.list(unlist(cfg$display$bridge_dates)),   # display only, as on the jobs page
    y = list(decimals = 1), show_latest = TRUE,
    windows = jolts_history_windows(d$date[1], p$display_start, list(list(id = "1y", label = "1 Year", months = 12), list(id = "2y", label = "2 Years", months = 24))),
    default_window = def_yr, data = rows_of(d, c("unemployed", "openings")))
  list(spec = spec, csv = d, summary = list(latest_observation = ym(ctx$ref), openings_millions = round(last$openings, 4), unemployed_millions = round(last$unemployed, 4),
    openings_per_unemployed = round(last$openings / last$unemployed, 4), unemployed_through = ym(max(d$date[!is.na(d$unemployed)])), months_without_unemployed = as.list(ym(gaps))))
}


# ---- Beveridge-style paths: a JOLTS rate against the unemployment rate, one point per month, joined in date order -----------------------------
# Rule: x = CPS unemployment rate (percent), y = the published total nonfarm rate named by params$y (openings, hires or quits), December 2000
# through the reference month. Months without an unemployment rate (October 2025) have no point; the path joins the months on either side.
# Colors mark three eras (params$eras); each era's path starts at the previous era's last point, so the line is continuous. Renderer: type "scatter"
# with spec.curves (one joined path per group), spec.dot_r (small dots) and per-row labels.
build_beveridge <- function(ctx, ch) {
  p <- ch$params; cfg <- ctx$cfg; cl <- pal(cfg); j <- cfg$series$jolts
  y_key <- p$rate; y <- j[[y_key]]; u <- cfg$series$cps$unrate
  if (is.null(y)) stop("Unknown JOLTS series key ", y_key, ".", call. = FALSE)
  ys <- get_series(ctx, y$id); us <- get_series(ctx, u$id)
  stop_if_stale(ys, ctx$ref, paste(y$label, "rate"))
  d <- merge(setNames(ys, c("date", "y")), setNames(us, c("date", "x")), by = "date"); d <- d[d$date <= ctx$ref & !is.na(d$y), ]
  gaps <- d$date[is.na(d$x)]; d <- d[!is.na(d$x), ]
  if (!nrow(d) || max(d$date) != ctx$ref) stop("No unemployment rate for the reference month (", ym(ctx$ref), ").", call. = FALSE)
  eras <- p$eras; col <- list(grey = cl$grey, navy = cl$navy, coral = cl$coral, green = cl$green)
  d$group <- NA_character_
  for (e in eras) d$group[d$date >= as.Date(e$start) & d$date <= as.Date(e$end)] <- e$id
  d <- d[!is.na(d$group), ]
  lab_dates <- as.Date(unlist(p$label_dates)); lab_dates <- c(lab_dates, max(d$date))
  rows <- lapply(seq_len(nrow(d)), \(i) { r <- list(name = format(d$date[i], "%b %Y"), x = round(d$x[i], 2), y = round(d$y[i], 2), group = d$group[i], date = format(d$date[i]))
    if (d$date[i] %in% lab_dates) r$label <- TRUE; r })
  curves <- list()
  for (k in seq_along(eras)) { e <- eras[[k]]; seg <- d[d$group == e$id, ]
    if (k > 1) { prev <- d[d$group == eras[[k - 1]]$id, ]; seg <- rbind(prev[nrow(prev), ], seg) }     # join the eras end to start
    for (i in seq_len(nrow(seg))) curves[[length(curves) + 1]] <- list(x = round(seg$x[i], 2), y = round(seg$y[i], 2), group = e$id) }
  last <- d[nrow(d), ]
  spec <- list(schema = 1L, id = ch$id, type = "scatter", title = ch$title_neutral,
    subtitle = paste0(y$label, " rate (percent, total nonfarm) against the unemployment rate. One point per month, joined in date order."),
    caption = credit(cfg, "BLS, JOLTS and CPS, seasonally adjusted.", paste0(
      if (length(gaps)) paste0(" No ", paste(format(gaps, "%B %Y"), collapse = ", "), " unemployment rate.") else "",
      preliminary_note(ctx, y$id))),
    x = list(label = "Unemployment rate", decimals = 1, suffix = "%"), y = list(label = paste(y$label, "rate"), decimals = 1, suffix = "%"),
    groups = lapply(eras, \(e) list(id = e$id, label = e$label, color = col[[e$color]])),
    curves = curves, dot_r = 2.2, height = 440L, data = rows)
  list(spec = spec, csv = data.frame(date = d$date, era = d$group, unemployment_rate = d$x, rate = d$y), summary = list(latest_observation = ym(ctx$ref),
    unemployment_rate_pct = last$x, rate_pct = last$y, series = y$id, months_without_unemployment_rate = as.list(ym(gaps))))
}

BUILDERS <- list(beveridge = build_beveridge, three_measures = build_three_measures, openings_by_industry = build_openings_by_industry,
                 matching_efficiency = build_matching_efficiency, openings_vs_unemployed = build_openings_vs_unemployed)

# Series IDs behind a chart (for metadata.json).
series_for_chart <- function(ctx, ch) {
  j <- ctx$cfg$series$jolts; c <- ctx$cfg$series$cps
  switch(ch$calc,
    three_measures = c(j$hires_rate$id, j$quits_rate$id, j$openings_rate$id, if (!is.null(ch$params$unrate_target)) c$unrate$id),
    openings_by_industry = industry_ids(ctx$cfg, ch$params$measure %||% "JOR"),
    beveridge = c(j[[ch$params$rate]]$id, c$unrate$id),
    matching_efficiency = c(j$hires_rate$id, j$openings_rate$id, c$unrate$id),
    openings_vs_unemployed = c(j$openings_level$id, c$unemployed$id), character())
}
