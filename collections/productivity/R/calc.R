# Productivity and Costs transforms. Pure functions of a saved long table: no network, no files, no globals.
#
# DATING. A quarter is dated by its LAST month (2026 Q3 = 2026-09-01), the edition key and tidyusmacro's convention. Monthly average hourly
# earnings are averaged over the three months of each quarter (only complete quarters) and dated the same way.
# GROWTH. Changes over k quarters are computed from BLS's index levels (2017 = 100, three decimals), positionally on a contiguous quarterly
# calendar (checked). Annualized rates compound: (I_t / I_{t-k})^(4/k) - 1. The one exception is the quarterly bar chart, which plots BLS's
# own published "percent change from previous quarter at an annual rate" so the headline number matches the release exactly.

lag_k <- function(x, k) if (k >= length(x)) rep(NA_real_, length(x)) else c(rep(NA_real_, k), x[seq_len(length(x) - k)])
pct_change <- function(x, k) 100 * (x / lag_k(x, k) - 1)
quarters_between <- function(from, to) { f <- as.POSIXlt(from); t <- as.POSIXlt(to); ((t$year - f$year) * 12L + (t$mon - f$mon)) / 3 }
# Compound annual growth between two quarter-end dates of an index series (a data.frame of date, value), in percent.
annualized_growth <- function(s, from, to) {
  v0 <- s$value[s$date == from]; v1 <- s$value[s$date == to]
  if (length(v0) != 1 || length(v1) != 1) stop("No value at ", if (length(v0) != 1) quarter_label(from) else quarter_label(to), ".", call. = FALSE)
  n <- quarters_between(from, to); if (n <= 0) stop("The growth window must run forward in time.", call. = FALSE)
  100 * ((v1 / v0)^(4 / n) - 1)
}
rebase <- function(x, dates, at) { b <- x[dates == at]; if (length(b) != 1 || is.na(b)) stop("No value to rebase at ", quarter_label(at), ".", call. = FALSE); 100 * x / b }

# One quarterly series, one row per quarter from its first to its latest value, contiguous at three-month spacing (checked).
series_quarterly <- function(long, id) {
  d <- long[long$series_id == id & !is.na(long$value), c("date", "value")]; d <- d[order(d$date), ]
  if (!nrow(d)) stop("Series ", id, " has no observations in this run.", call. = FALSE)
  if (anyDuplicated(d$date)) stop("Series ", id, " has a duplicate quarter.", call. = FALSE)
  if (!all(is_quarter_end(d$date))) stop("Series ", id, " has a date that is not a quarter-end month.", call. = FALSE)
  cal <- seq(d$date[1], d$date[nrow(d)], by = "3 months")
  if (length(cal) != nrow(d) || any(cal != d$date)) stop("Series ", id, " is not contiguous quarter by quarter (missing ", paste(quarter_label(cal[!cal %in% d$date]), collapse = ", "), ").", call. = FALSE)
  rownames(d) <- NULL; d
}
# A monthly series averaged to quarters: a quarter needs all three months, otherwise it is dropped (never a two-month average).
monthly_to_quarterly <- function(long, id) {
  d <- long[long$series_id == id & !is.na(long$value), c("date", "value")]
  if (!nrow(d)) stop("Series ", id, " has no observations in this run.", call. = FALSE)
  d$q <- quarter_end_of(d$date)
  a <- do.call(rbind, lapply(split(d, d$q), \(x) data.frame(date = x$q[1], value = if (nrow(x) == 3) mean(x$value) else NA_real_)))
  a <- a[!is.na(a$value), ]; a <- a[order(a$date), ]; rownames(a) <- NULL
  cal <- seq(a$date[1], a$date[nrow(a)], by = "3 months")
  if (length(cal) != nrow(a)) stop("Series ", id, " has an incomplete quarter inside its range.", call. = FALSE)
  a
}

# Context for the builders. Every series is cut at the reference quarter and structure-checked: a duplicate, an unparseable value or a
# missing period stops the build. A series that does not reach the reference is left to the builders, which report PENDING.
make_context <- function(long, cfg, root, ref, estimate = NA_character_) {
  if (!is_quarter_end(ref)) stop("The reference month must be the last month of a quarter (03, 06, 09, 12); got ", format(ref, "%Y-%m"), ".", call. = FALSE)
  long <- long[long$date <= ref, ]
  f <- check_all_series(long, cfg, ref, structure_only = TRUE); err <- f[f$level == "error", ]
  if (nrow(err)) stop("Input check failed; build stopped. ", paste0(err$series_id, ": ", err$message, collapse = " | "), call. = FALSE)
  s <- all_series(cfg); q <- list()
  for (i in seq_len(nrow(s))) q[[s$key[i]]] <- if (s$family[i] %in% QUARTERLY_FAMILIES) series_quarterly(long, s$id[i]) else monthly_to_quarterly(long, s$id[i])
  p <- lapply(cfg$periods, as.Date)
  list(cfg = cfg, root = root, ref = ref, estimate = estimate, long = long, q = q, periods = p)
}
get_q <- function(ctx, key) { x <- ctx$q[[key]]; if (is.null(x)) stop("Unknown series key: ", key, call. = FALSE); x }
stop_if_stale <- function(s, ref, what) { last <- max(s$date); if (last < ref) stop(what, " ends ", quarter_label(last), ", before reference quarter ", quarter_label(ref), ".", call. = FALSE) }
# Nonfinancial corporate series legitimately lag by one quarter in preliminary releases and in Q4 (before BEA corporate profits).
nfc_target_ref <- function(ctx, s, what) {
  last <- max(s$date)
  if (last >= ctx$ref) return(ctx$ref)
  if (nfc_lag_allowed(ctx$ref, ctx$estimate) && last == seq_months(ctx$ref, -3)) return(last)
  stop(what, " ends ", quarter_label(last), ", before reference quarter ", quarter_label(ctx$ref), ".", call. = FALSE)
}
# Several quarterly series joined on date (inner join), named by key.
join_q <- function(ctx, keys) {
  out <- NULL
  for (k in keys) { s <- get_q(ctx, k); stop_if_stale(s, ctx$ref, k); names(s)[2] <- k; out <- if (is.null(out)) s else merge(out, s, by = "date") }
  out[order(out$date), , drop = FALSE]
}

# ---- nonfinancial corporate price decomposition ------------------------------------------------------------------------------------------------
# BLS's nonfinancial corporate price is the sum of three dollar amounts per unit of real output: unit labor costs + unit nonlabor costs + unit
# profits. The API serves each only as an index (2017 = 100), so the dollar identity becomes P_t = sL*ULC_t + sN*UNLC_t + sP*UP_t, where s are the
# 2017 dollar shares of the price. The shares are recovered by least squares through the origin over every quarter (the identity holds each quarter
# up to the indexes' three-decimal rounding). The build stops if the fit is not essentially exact or the shares do not sum to one: either would
# mean the three components no longer add up to the price.
decomposition_shares <- function(d, max_abs_resid = 0.05, sum_tol = 0.002) {
  m <- stats::lm(nfc_deflator ~ 0 + nfc_ulc + nfc_unlc + nfc_unit_profits, data = d); s <- stats::coef(m)
  res <- max(abs(stats::residuals(m)))
  if (res > max_abs_resid) stop(sprintf("The price identity does not hold: the largest residual is %.3f index points (allowed %.3f).", res, max_abs_resid), call. = FALSE)
  if (abs(sum(s) - 1) > sum_tol) stop(sprintf("The recovered 2017 shares sum to %.4f, not 1.", sum(s)), call. = FALSE)
  if (any(s <= 0)) stop("A recovered 2017 share is not positive.", call. = FALSE)
  list(shares = setNames(as.numeric(s), c("labor", "nonlabor", "profits")), max_resid = res)
}
# Contributions (percentage points) of each component to the k-quarter percent change in the price; they sum to that change.
price_contributions <- function(d, shares, k) {
  base <- lag_k(d$nfc_deflator, k)
  data.frame(date = d$date,
    labor = 100 * shares[["labor"]] * (d$nfc_ulc - lag_k(d$nfc_ulc, k)) / base,
    nonlabor = 100 * shares[["nonlabor"]] * (d$nfc_unlc - lag_k(d$nfc_unlc, k)) / base,
    profits = 100 * shares[["profits"]] * (d$nfc_unit_profits - lag_k(d$nfc_unit_profits, k)) / base,
    price = pct_change(d$nfc_deflator, k))
}
# Contributions over an arbitrary window [from, to] (cumulative percent change in the price, split into the three parts).
window_contributions <- function(d, shares, from, to) {
  a <- d[d$date == from, ]; b <- d[d$date == to, ]
  if (nrow(a) != 1 || nrow(b) != 1) stop("No decomposition data at ", quarter_label(from), " or ", quarter_label(to), ".", call. = FALSE)
  c(labor = 100 * shares[["labor"]] * (b$nfc_ulc - a$nfc_ulc) / a$nfc_deflator, nonlabor = 100 * shares[["nonlabor"]] * (b$nfc_unlc - a$nfc_unlc) / a$nfc_deflator,
    profits = 100 * shares[["profits"]] * (b$nfc_unit_profits - a$nfc_unit_profits) / a$nfc_deflator, price = 100 * (b$nfc_deflator / a$nfc_deflator - 1))
}
