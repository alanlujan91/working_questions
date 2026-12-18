#!/usr/bin/env Rscript
# OFFLINE. Builds the AI-effects question charts from immutable jobs, IPUMS, and frozen 1994-2019 BLS vintages.
# Usage: Rscript collections/aieffects/scripts/build.R

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(data.table)
  library(zoo)
  library(jsonlite)
  library(yaml)
})

find_root <- function() {
  a <- commandArgs(FALSE)
  f <- sub("^--file=", "", a[grepl("^--file=", a)])
  d <- if (length(f)) normalizePath(dirname(f)) else getwd()
  while (!file.exists(file.path(d, "collections/_shared/R/utils.R"))) {
    p <- dirname(d)
    if (p == d) stop("Project root not found")
    d <- p
  }
  d
}

root <- find_root()
source(file.path(root, "collections/_shared/R/utils.R"))
source(file.path(root, "collections/_shared/R/registry.R"))
coll <- file.path(root, "collections/aieffects")

latest_run <- function(name, filename) {
  runs <- list.dirs(file.path(root, "collections", name, "data/runs"), recursive = FALSE, full.names = TRUE)
  cands <- list()
  for (rd in runs) {
    mp <- file.path(rd, "manifest.json")
    if (!file.exists(mp)) next
    m <- jsonlite::read_json(mp)
    if (!identical(m$status, "complete") || isTRUE(m$rehearsal)) next
    if (!file.exists(file.path(rd, filename))) next
    ts <- m$retrieved_utc %||% m$finished_at %||% m$imported_at %||% basename(rd)
    cands[[length(cands) + 1L]] <- list(ref = m$reference_month, ts = ts, dir = rd, run_id = basename(rd))
  }
  stopifnot(length(cands) > 0L)
  ord <- order(vapply(cands, `[[`, "", "ref"), vapply(cands, `[[`, "", "ts"), decreasing = TRUE)
  pick <- cands[[ord[1L]]]
  sums <- readLines(file.path(pick$dir, "SHA256SUMS"))
  hashes <- setNames(sub(" .*", "", sums), sub("^[^ ]+ ", "", sums))
  fpath <- file.path(pick$dir, filename)
  actual <- sha256_file(fpath)
  if (!identical(actual, unname(hashes[filename]))) stop("Checksum mismatch for ", fpath)
  list(path = fpath, meta = list(run_id = pick$run_id, reference_month = pick$ref,
                                 retrieved_utc = pick$ts, file = filename, sha256 = actual))
}

# ---- Verify inputs -------------------------------------------------------------------
bls_hist_path <- file.path(coll, "support/bls_unrate_1994_2019.csv")
bls_hist_meta <- jsonlite::read_json(file.path(coll, "support/bls_unrate_1994_2019.json"))
if (!identical(sha256_file(bls_hist_path), bls_hist_meta$sha256)) stop("Checksum mismatch for bls_unrate_1994_2019.csv")

jobs_src <- latest_run("jobs", "series_long.csv")
ipums_grad_src <- latest_run("ipums", "graduates_matched.csv")
ipums_age_src <- latest_run("ipums", "age_unemployment.csv")

reg <- load_registry(root, "aieffects")
stamp <- format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
run_id <- new_id("run")
build_id <- new_id("build")
run_dir <- file.path(coll, "data/runs", run_id)
dir.create(run_dir, recursive = TRUE)
bdir <- file.path(coll, "work/builds", build_id)
create_immutable_dir(bdir)
ok <- FALSE
on.exit(if (!ok && dir.exists(bdir)) { Sys.chmod(bdir, "0755"); unlink(bdir, recursive = TRUE) }, add = TRUE)

results <- list()
emit_chart <- function(id, spec, csv_df, summary_list) {
  cdir <- file.path(bdir, "charts", id)
  dir.create(cdir, recursive = TRUE)
  write_json_pretty(spec, file.path(cdir, "spec.json"))
  write.csv(csv_df, file.path(cdir, "data.csv"), row.names = FALSE)
  write_json_pretty(list(id = id, run_id = run_id, summary = summary_list), file.path(cdir, "metadata.json"))
  results[[id]] <<- list(status = "built", summary = summary_list)
}

# ---- 0. Prime-age employment & participation with major AI model releases ------------
rel_cfg <- yaml::read_yaml(file.path(coll, "model_releases.yml"))
lab_colors <- c(OpenAI = "#d55e00", Anthropic = "#2f7eb2")
build_vlines <- function(lab_name) {
  lapply(Filter(function(r) isTRUE(r$show_on_chart) && identical(r$lab, lab_name), rel_cfg$releases), function(r) {
    v <- list(date = r$date, label = r$label, color = unname(lab_colors[lab_name] %||% "#8b95a0"))
    if (!is.null(r$dy)) v$dy <- as.integer(r$dy)
    if (!is.null(r$align)) v$align <- r$align
    v
  })
}
vlines_openai <- build_vlines("OpenAI")
vlines_anthropic <- build_vlines("Anthropic")

prime_raw <- read.csv(jobs_src$path, stringsAsFactors = FALSE) |>
  dplyr::filter(series_id %in% c("LNS12300060", "LNS11300060")) |>
  dplyr::transmute(series_id, date = as.Date(date), value = as.numeric(value)) |>
  dplyr::filter(date >= as.Date("2021-01-01"), !is.na(value)) |>
  tidyr::pivot_wider(names_from = series_id, values_from = value) |>
  dplyr::rename(epop = LNS12300060, lfpr = LNS11300060) |>
  dplyr::arrange(date)

prime_rows <- lapply(seq_len(nrow(prime_raw)), function(i) {
  list(date = format(prime_raw$date[i]),
       epop = round(prime_raw$epop[i], 2),
       lfpr = round(prime_raw$lfpr[i], 2))
})

epop_s <- list(list(key = "epop", label = "Prime-age employment rate (ages 25–54)", color = "#0f5c66"))
lfpr_s <- list(list(key = "lfpr", label = "Prime-age participation rate (ages 25–54)", color = "#0f5c66"))
ai_windows <- list(
  list(id = "2022", label = "Since Jan 2022", start = "2022-01-01"),
  list(id = "2021", label = "Since Jan 2021", start = "2021-01-01")
)
epop_hi <- ceiling((max(prime_raw$epop, na.rm = TRUE) + 0.8) * 2) / 2
epop_lo <- floor((min(prime_raw$epop, na.rm = TRUE) - 0.3) * 2) / 2
lfpr_hi <- ceiling((max(prime_raw$lfpr, na.rm = TRUE) + 0.6) * 2) / 2
lfpr_lo <- floor((min(prime_raw$lfpr, na.rm = TRUE) - 0.3) * 2) / 2

spec_releases <- list(
  schema = 1L, id = "aieffects-model-releases", type = "line",
  title = reg[["aieffects-model-releases"]]$title_neutral,
  subtitle = "Prime-age (25–54) employment-to-population ratio (%), with GPT models launches.",
  caption = "BLS, CPS, seasonally adjusted. Vertical lines mark major OpenAI (GPT) or Anthropic (Claude) launches. Mike Konczal.",
  series = epop_s,
  y = list(suffix = "%", decimals = 1L, domain = c(epop_lo, epop_hi)),
  vlines = vlines_openai,
  vline_sets = list(
    list(label = "GPT models", vlines = vlines_openai),
    list(label = "Claude models", vlines = vlines_anthropic)
  ),
  show_latest = TRUE,
  windows = ai_windows, default_window = "2021",
  views = list(
    list(label = "Employment rate",
         subtitle = "Prime-age (25–54) employment-to-population ratio (%), with {launches} launches.",
         series = epop_s, y = list(suffix = "%", decimals = 1L, domain = c(epop_lo, epop_hi)),
         windows = ai_windows, default_window = "2021"),
    list(label = "Participation rate",
         subtitle = "Prime-age (25–54) labor force participation rate (%), with {launches} launches.",
         series = lfpr_s, y = list(suffix = "%", decimals = 1L, domain = c(lfpr_lo, lfpr_hi)),
         windows = ai_windows, default_window = "2021")
  ),
  data = prime_rows
)
emit_chart("aieffects-model-releases", spec_releases, prime_raw, list(
  latest_observation = format(max(prime_raw$date), "%Y-%m"),
  latest_epop_pct = round(tail(prime_raw$epop, 1), 1),
  latest_lfpr_pct = round(tail(prime_raw$lfpr, 1), 1),
  n_openai_releases = length(vlines_openai),
  n_anthropic_releases = length(vlines_anthropic)
))

# ---- 1. Combined young college graduates: Unemployment / Employment ------------------
graw <- read.csv(ipums_grad_src$path, stringsAsFactors = FALSE) |>
  dplyr::filter(window == "January-September",
                sample %in% c("22-25 BA only, not enrolled", "22-27 BA+, not enrolled")) |>
  dplyr::mutate(date = sprintf("%04d-09-01", year)) |>
  dplyr::arrange(date, sample)

stopifnot(all(graw$n_months == 9L))
gwide <- graw |>
  dplyr::mutate(skey = dplyr::if_else(sample == "22-25 BA only, not enrolled", "22_25", "22_27")) |>
  dplyr::select(date, skey, u = pooled_unemployment, e = pooled_epop) |>
  tidyr::pivot_wider(names_from = skey, values_from = c(u, e)) |>
  dplyr::arrange(date)

u_series <- list(
  list(key = "u_22_25", label = "Ages 22–25, BA only, out of school", color = "#0f5c66"),
  list(key = "u_22_27", label = "Ages 22–27, BA or higher, out of school", color = "#d55e00", dash = "7 4")
)
e_series <- list(
  list(key = "e_22_25", label = "Ages 22–25, BA only, out of school", color = "#0f5c66"),
  list(key = "e_22_27", label = "Ages 22–27, BA or higher, out of school", color = "#d55e00", dash = "7 4")
)

grad_rows <- lapply(seq_len(nrow(gwide)), function(i) {
  list(date = gwide$date[i],
       u_22_25 = round(gwide$u_22_25[i], 3), u_22_27 = round(gwide$u_22_27[i], 3),
       e_22_25 = round(gwide$e_22_25[i], 3), e_22_27 = round(gwide$e_22_27[i], 3))
})

spec_grad <- list(
  schema = 1L, id = "aieffects-young-college", type = "line", annual = TRUE, bridge_gaps = FALSE,
  title = reg[["aieffects-young-college"]]$title_neutral,
  subtitle = "Pooled unemployment rate, January–September (%).",
  caption = "Current Population Survey via IPUMS, pooled January–September. Mike Konczal.",
  series = u_series,
  y = list(suffix = "%", decimals = 1L),
  show_latest = TRUE,
  views = list(
    list(label = "Unemployment", subtitle = "Pooled unemployment rate, January–September (%).", series = u_series),
    list(label = "Employment", subtitle = "Pooled employment-to-population ratio, January–September (%).", series = e_series)
  ),
  data = grad_rows
)
emit_chart("aieffects-young-college", spec_grad, gwide, list(
  latest_observation = ipums_grad_src$meta$reference_month,
  latest_u_22_27 = round(tail(gwide$u_22_27, 1), 1),
  latest_u_22_25 = round(tail(gwide$u_22_25, 1), 1),
  latest_e_22_27 = round(tail(gwide$e_22_27, 1), 1),
  latest_e_22_25 = round(tail(gwide$e_22_25, 1), 1)
))

# ---- 2. Figure 2: Actual minus predicted unemployment by demographic/education group -
fig2_map <- c(
  LNS14000001 = "Men",
  LNS14000002 = "Women",
  LNS14000003 = "White",
  LNS14000006 = "Black",
  LNS14000009 = "Hispanic",
  LNS14000012 = "Age 16–19",
  LNS14000036 = "Age 20–24",
  LNS14000089 = "Age 25–34",
  LNS14000091 = "Age 35–44",
  LNS14000093 = "Age 45–54",
  LNS14024230 = "Age 55+",
  LNS14027659 = "< High school (25+)",
  LNS14027660 = "HS only (25+)",
  LNS14027689 = "Some college (25+)",
  LNS14027662 = "BA+ (25+)"
)
fig2_ids <- c("LNS14000000", names(fig2_map))

bls_hist <- read.csv(bls_hist_path, stringsAsFactors = FALSE) |>
  dplyr::mutate(date = as.Date(date), value = as.numeric(value))
jobs_long <- read.csv(jobs_src$path, stringsAsFactors = FALSE) |>
  dplyr::filter(series_id %in% fig2_ids) |>
  dplyr::transmute(series_id, date = as.Date(date), value = as.numeric(value)) |>
  dplyr::filter(!is.na(value))

bls_all <- dplyr::bind_rows(bls_hist, jobs_long) |>
  dplyr::distinct(series_id, date, .keep_all = TRUE) |>
  dplyr::arrange(series_id, date)

tot <- bls_all |>
  dplyr::filter(series_id == "LNS14000000") |>
  dplyr::select(date, total_u = value)

panel2 <- bls_all |>
  dplyr::filter(series_id != "LNS14000000") |>
  dplyr::inner_join(tot, by = "date") |>
  dplyr::filter(value > 0, total_u > 0)

# Fit log-log model per group on 1994-2019 with Duan smearing factor so predictions target E[u|u_total].
fit2 <- lapply(names(fig2_map), function(sid) {
  d <- panel2 |> dplyr::filter(series_id == sid) |> dplyr::arrange(date)
  tr <- d |> dplyr::filter(dplyr::between(as.integer(format(date, "%Y")), 1994L, 2019L))
  stopifnot(nrow(tr) >= 120L)
  mod <- lm(log(value) ~ log(total_u), data = tr)
  smear <- mean(exp(residuals(mod)))
  d$pred <- exp(predict(mod, newdata = d)) * smear
  d$diff <- d$value - d$pred
  d$label <- unname(fig2_map[sid])
  d
}) |> dplyr::bind_rows()

latest_bls <- max(fit2$date)
make_fig2_view <- function(k_months) {
  obs_dates <- tail(sort(unique(fit2$date)), k_months)
  sub <- fit2 |>
    dplyr::filter(date %in% obs_dates) |>
    dplyr::group_by(series_id, label) |>
    dplyr::summarise(actual = mean(value), predicted = mean(pred), value = mean(diff), n = dplyr::n(), .groups = "drop") |>
    dplyr::arrange(dplyr::desc(value)) |>
    dplyr::mutate(order = dplyr::row_number())
  span_txt <- sprintf("%s–%s", format(min(obs_dates), "%b %Y"), format(max(obs_dates), "%b %Y"))
  rows <- lapply(seq_len(nrow(sub)), function(i) {
    list(group = "all", name = sub$label[i], value = round(sub$value[i], 3), order = sub$order[i],
         tip = sprintf("%s (%s)\nActual: %.2f%% | Predicted: %.2f%%\nGap: %+.2f pp",
                       sub$label[i], span_txt, sub$actual[i], sub$predicted[i], sub$value[i]))
  })
  list(
    view = list(
      label = sprintf("Last %d months", k_months),
      subtitle = sprintf("Actual minus predicted unemployment, %d-month average (%s), percentage points.", k_months, span_txt),
      groups = list(list(id = "all", label = "")),
      data = rows
    ),
    df = dplyr::mutate(sub, window = sprintf("%dm", k_months))
  )
}

v2_6 <- make_fig2_view(6L)
v2_3 <- make_fig2_view(3L)
v2_12 <- make_fig2_view(12L)
fig2_csv <- dplyr::bind_rows(v2_6$df, v2_3$df, v2_12$df)

spec_fig2 <- list(
  schema = 1L, id = "aieffects-unrate-misses", type = "category_bar",
  title = reg[["aieffects-unrate-misses"]]$title_neutral,
  subtitle = v2_6$view$subtitle,
  caption = "BLS, CPS, seasonally adjusted. Log-log model trained 1994–2019. Mike Konczal.",
  panel_columns = 1L, margin_left = 165L, row_height = 26L, bar_padding = 0.22,
  color = "#0f5c66",
  y = list(suffix = " pp", decimals = 2L, signed = TRUE),
  groups = list(list(id = "all", label = "")),
  views = list(v2_6$view, v2_3$view, v2_12$view),
  data = v2_6$view$data
)

top6 <- v2_6$df[1, ]; bot6 <- v2_6$df[nrow(v2_6$df), ]
emit_chart("aieffects-unrate-misses", spec_fig2, fig2_csv, list(
  latest_observation = format(latest_bls, "%Y-%m"),
  top_6m_group = top6$label, top_6m_pp = round(top6$value, 2),
  bottom_6m_group = bot6$label, bottom_6m_pp = round(bot6$value, 2),
  ba_plus_6m_pp = round(v2_6$df$value[v2_6$df$series_id == "LNS14027662"], 2),
  age_20_24_6m_pp = round(v2_6$df$value[v2_6$df$series_id == "LNS14000036"], 2)
))

# ---- 3. Figure 5: Actual minus projected unemployment by age (IPUMS) -----------------
# 3-month and 6-month views use monthly log-log models with calendar-month fixed effects (1992-2019).
# 12-month view uses the unadjusted trailing 12-month average (ma12) at the single latest endpoint (no seasonal adjustment).
dt <- data.table::fread(ipums_age_src$path)
dt[, date := as.Date(date)]
dt <- dt[date != as.Date("2025-11-01")]  # omit late post-shutdown Nov 2025 collection (matches 03_age_residuals.R)
dt[, g := data.table::fcase(educ >= 110L, "college", educ >= 72L, "hs_plus", default = "no_hs")]

overall_m <- dt[, .(u_all = sum(unemp) / sum(lf)), by = date][order(date)]
overall_m[, u_all_ma12 := zoo::rollmeanr(u_all, k = 12L, fill = NA)]

age_specs <- dplyr::bind_rows(
  tibble::tibble(g = "college", age = 22:64),
  tibble::tibble(g = "hs_plus", age = 19:64)
)

fig5_list <- lapply(seq_len(nrow(age_specs)), function(i) {
  grp <- age_specs$g[i]
  ca <- age_specs$age[i]
  b <- dt[g == grp & age >= ca - 1L & age <= ca + 1L, .(u_band = sum(unemp) / sum(lf)), by = date][order(date)]
  b[, u_band_ma12 := zoo::rollmeanr(u_band, k = 12L, fill = NA)]
  m <- merge(b, overall_m, by = "date")
  m[, yr := as.integer(format(date, "%Y"))]
  m[, mo := factor(format(date, "%m"))]

  # Monthly + calendar-month FE model (1992-2019) for 3m and 6m windows
  mm <- m[yr >= 1992L & u_band > 0 & u_all > 0]
  fm <- lm(log(u_band) ~ log(u_all) + mo, data = mm[yr <= 2019L])
  smear_m <- mean(exp(residuals(fm)))
  mm[, resid_m := 100 * (u_band - exp(predict(fm, newdata = mm)) * smear_m)]

  # Unadjusted trailing 12-month average model (1992-2019) for the 12-month endpoint
  m12 <- m[yr >= 1992L & !is.na(u_band_ma12) & !is.na(u_all_ma12)]
  f12 <- lm(log(u_band_ma12) ~ log(u_all_ma12), data = m12[yr <= 2019L])
  smear_12 <- mean(exp(residuals(f12)))
  m12[, resid_12 := 100 * (u_band_ma12 - exp(predict(f12, newdata = m12)) * smear_12)]

  tibble::tibble(
    edu_group = grp, age = ca,
    r3 = mean(tail(mm$resid_m, 3L)),
    r6 = mean(tail(mm$resid_m, 6L)),
    r12 = tail(m12$resid_12, 1L)
  )
}) |> dplyr::bind_rows()

latest_ipums <- max(overall_m$date)
obs_3 <- tail(overall_m$date, 3L)
obs_6 <- tail(overall_m$date, 6L)
obs_12 <- tail(overall_m$date, 12L)

fig5_wide <- fig5_list |>
  tidyr::pivot_wider(names_from = edu_group, values_from = c(r3, r6, r12)) |>
  dplyr::arrange(age)

make_fig5_rows <- function(col_c, col_h) {
  lapply(seq_len(nrow(fig5_wide)), function(i) {
    r <- list(age = fig5_wide$age[i])
    if (!is.na(fig5_wide[[col_c]][i])) r$college <- round(fig5_wide[[col_c]][i], 3)
    if (!is.na(fig5_wide[[col_h]][i])) r$hs_plus <- round(fig5_wide[[col_h]][i], 3)
    r
  })
}

fig5_series <- list(
  list(key = "college", label = "College+", color = "#0f5c66"),
  list(key = "hs_plus", label = "HS+ (no BA)", color = "#d55e00")
)

v5_6 <- list(
  label = "Last 6 months",
  subtitle = sprintf("Average residual over %s–%s (calendar-month seasonal controls), percentage points.",
                     format(min(obs_6), "%b %Y"), format(max(obs_6), "%b %Y")),
  series = fig5_series,
  data = make_fig5_rows("r6_college", "r6_hs_plus")
)
v5_3 <- list(
  label = "Last 3 months",
  subtitle = sprintf("Average residual over %s–%s (calendar-month seasonal controls), percentage points.",
                     format(min(obs_3), "%b %Y"), format(max(obs_3), "%b %Y")),
  series = fig5_series,
  data = make_fig5_rows("r3_college", "r3_hs_plus")
)
v5_12 <- list(
  label = "Last 12 months (unadjusted)",
  subtitle = sprintf("Trailing 12-month average residual through %s (not seasonally adjusted), percentage points.",
                     format(max(obs_12), "%b %Y")),
  series = fig5_series,
  data = make_fig5_rows("r12_college", "r12_hs_plus")
)

spec_fig5 <- list(
  schema = 1L, id = "aieffects-age-misses", type = "numeric_line",
  title = reg[["aieffects-age-misses"]]$title_neutral,
  subtitle = v5_6$subtitle,
  caption = "CPS microdata via IPUMS (includes students). Log-log model trained 1992–2019; Nov 2025 omitted. Mike Konczal.",
  x_key = "age", x_label = "Center age (3-year band)", x_domain = c(19L, 64L), x_band_half = 1L,
  series = fig5_series,
  y = list(suffix = " pp", decimals = 1L, signed = TRUE),
  ref_lines = list(list(value = 0, color = "#444444", solid = TRUE)),
  views = list(v5_6, v5_3, v5_12),
  data = v5_6$data
)

a22 <- fig5_wide[fig5_wide$age == 22L, ]
emit_chart("aieffects-age-misses", spec_fig5, fig5_wide, list(
  latest_observation = format(latest_ipums, "%Y-%m"),
  age22_college_6m_pp = round(a22$r6_college, 2),
  age22_hs_6m_pp = round(a22$r6_hs_plus, 2),
  age22_college_3m_pp = round(a22$r3_college, 2),
  age22_hs_3m_pp = round(a22$r3_hs_plus, 2),
  age22_college_12m_pp = round(a22$r12_college, 2),
  age22_hs_12m_pp = round(a22$r12_hs_plus, 2)
))

# ---- 4. Recent college graduates (22-27): actual vs predicted unemployment (IPUMS) ---
# Trailing 12-month average unemployment rate for college graduates ages 22-27 (includes students)
# compared with log-log OLS prediction from overall 16+ unemployment, trained 1992-2019 with Duan smearing.
grad22_27 <- dt[g == "college" & age >= 22L & age <= 27L, .(u_grad = sum(unemp) / sum(lf)), by = date][order(date)]
grad22_27[, u_grad_ma12 := zoo::rollmeanr(u_grad, k = 12L, fill = NA)]
pred_df <- merge(grad22_27, overall_m, by = "date")
pred_df[, yr := as.integer(format(date, "%Y"))]
pred_df <- pred_df[yr >= 1992L & !is.na(u_grad_ma12) & !is.na(u_all_ma12)]
f_pred <- lm(log(u_grad_ma12) ~ log(u_all_ma12), data = pred_df[yr <= 2019L])
smear_p <- mean(exp(residuals(f_pred)))
pred_df[, `:=`(
  actual = 100 * u_grad_ma12,
  predicted = 100 * exp(predict(f_pred, newdata = pred_df)) * smear_p
)]
pred_plot <- pred_df[date >= as.Date("2010-01-01"), .(date, actual, predicted)]

pred_rows <- lapply(seq_len(nrow(pred_plot)), function(i) {
  list(date = format(pred_plot$date[i]),
       actual = round(pred_plot$actual[i], 3),
       predicted = round(pred_plot$predicted[i], 3))
})
spec_pred <- list(
  schema = 1L, id = "aieffects-young-college-predicted", type = "line",
  title = reg[["aieffects-young-college-predicted"]]$title_neutral,
  subtitle = "Trailing 12-month unemployment rate, percent.",
  caption = "CPS microdata via IPUMS (ages 22–27, BA+, includes students). Log-log model trained 1992–2019. Mike Konczal.",
  series = list(
    list(key = "actual", label = "Actual", color = "#0f5c66"),
    list(key = "predicted", label = "Predicted from overall rate", color = "#d55e00", dash = "5 4")
  ),
  y = list(suffix = "%", decimals = 1L),
  show_latest = TRUE,
  windows = list(
    list(id = "2018", label = "Since 2018", start = "2018-01-01"),
    list(id = "max", label = "Max (2010)", start = NULL)
  ),
  default_window = "max",
  data = pred_rows
)
last_p <- pred_plot[.N]
emit_chart("aieffects-young-college-predicted", spec_pred, as.data.frame(pred_plot), list(
  latest_observation = format(last_p$date, "%Y-%m"),
  actual_pct = round(last_p$actual, 1),
  predicted_pct = round(last_p$predicted, 1),
  gap_pp = round(last_p$actual - last_p$predicted, 1)
))

# ---- Finalize run + immutable build --------------------------------------------------
ref_month <- max(jobs_src$meta$reference_month, ipums_age_src$meta$reference_month)
meta <- list(
  run_id = run_id,
  reference_month = ref_month,
  retrieved_utc = max(jobs_src$meta$retrieved_utc, ipums_age_src$meta$retrieved_utc, bls_hist_meta$retrieved_utc),
  inputs = list(
    jobs = jobs_src$meta,
    ipums_graduates = ipums_grad_src$meta,
    ipums_age = ipums_age_src$meta,
    bls_history_1994_2019 = list(file = "support/bls_unrate_1994_2019.csv", sha256 = bls_hist_meta$sha256)
  )
)
write_json_pretty(c(meta, list(status = "complete")), file.path(run_dir, "manifest.json"))
write_json_pretty(c(meta, list(build_id = build_id, run_status = "complete", built_at = stamp, results = results)),
                  file.path(bdir, "manifest.json"))
files <- sort(list.files(bdir, recursive = TRUE))
hashes <- vapply(files, function(p) sha256_file(file.path(bdir, p)), "")
writeLines(paste(hashes, files), file.path(bdir, "SHA256SUMS"))
lock_dir(bdir)
ok <- TRUE

cat(sprintf("Build: %s (ref %s)\n", build_id, ref_month))
cat(sprintf("  Figure 2 (BLS through %s, 6m): top=%s (%+.2f pp), BA+=%+.2f pp, Age 20-24=%+.2f pp\n",
            format(latest_bls, "%Y-%m"), top6$label, top6$value,
            v2_6$df$value[v2_6$df$series_id == "LNS14027662"],
            v2_6$df$value[v2_6$df$series_id == "LNS14000036"]))
cat(sprintf("  Figure 5 (IPUMS through %s, age 22): College+ 6m=%+.2f / 3m=%+.2f / 12m(unadj)=%+.2f pp | HS+ 6m=%+.2f / 3m=%+.2f / 12m(unadj)=%+.2f pp\n",
            format(latest_ipums, "%Y-%m"),
            a22$r6_college, a22$r3_college, a22$r12_college,
            a22$r6_hs_plus, a22$r3_hs_plus, a22$r12_hs_plus))
