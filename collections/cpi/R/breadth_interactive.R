# Interactive CPI inflation breadth builder (`cpi-breadth-interactive`).
# Mirrors the schema-2 CPI leaf-basket and breadth math from:
#   - content/lab/inflation-distribution/R/export.R (`cpi_leaves`, `prepare_cpi`)
#   - collections/inflation/scripts/build.R (`compute_breadth`, `pack_breadth_raw`)
# Strictly reads published (uninterpolated) `value` from `ctx$cpi_raw` so gaps such as
# October 2025 / October 2026 12M stay honest under the 90% base-weight coverage floor.

.bi_OER_CLASS <- "SEHC"
.bi_WEIGHT_OFFSET <- 1L
.bi_WEIGHT_FLOOR <- 0.90

.bi_month_shift <- function(date, k) {
  x <- as.POSIXlt(as.Date(date))
  x$mon <- x$mon + k
  as.Date(x)
}

.bi_month_label <- function(date) format(as.Date(date), "%Y-%m")

.bi_assert_unique <- function(x, keys) {
  if (anyDuplicated(x[keys])) stop("Duplicate source key: ", paste(keys, collapse = ", "))
}

.bi_align_to_grid <- function(dates, values, grid) {
  out <- rep(NA_real_, length(grid))
  out[match(.bi_month_label(dates), .bi_month_label(grid))] <- values
  out
}

# Dynamic CPI leaf selection per distribution.md section 1:
# SE strata (6 chars) and SE expenditure classes (4 chars) without a weighted stratum that month.
# OER uses class SEHC rather than stratum SEHC01.
.bi_cpi_leaves <- function(w) {
  w <- w[!is.na(w$weight) & grepl("^SE", w$item_code) & nchar(w$item_code) %in% c(4L, 6L), ]
  cls <- w[nchar(w$item_code) == 4L, ]
  st <- w[nchar(w$item_code) == 6L, ]
  st_class <- substr(st$item_code, 1L, 4L)
  classes_with_strata <- unique(paste(st$date, st_class))
  cls_key <- paste(cls$date, cls$item_code)
  cls$leaf <- !(cls_key %in% classes_with_strata) | cls$item_code == .bi_OER_CLASS
  st$leaf <- !(st_class == .bi_OER_CLASS & paste(st$date, st_class) %in% cls_key)
  cls$kind <- "class"
  st$kind <- "stratum"
  out <- rbind(cls, st)
  out <- out[out$leaf, c("item_code", "item_name", "date", "weight", "kind")]
  out[order(out$item_code, out$date), ]
}

prepare_cpi_breadth_model <- function(cpi_raw, ref) {
  x <- cpi_raw
  x <- x[x$area_code == "0000" & x$periodicity_code == "R" & grepl("^M(0[1-9]|1[0-2])$", x$period) & !is.na(x$date), ]
  .bi_assert_unique(x, c("series_id", "date"))
  if (!all(x$seasonal %in% c("S", "U"))) stop("CPI seasonal flag changed")
  u <- x[x$seasonal == "U", ]
  s <- x[x$seasonal == "S", ]
  ref <- as.Date(ref)
  w <- u[!is.na(u$weight) & u$date <= ref, c("item_code", "item_name", "date", "weight")]
  if (!nrow(w)) stop("CPI: no published relative-importance weights on or before ", format(ref, "%Y-%m"))
  leaves <- .bi_cpi_leaves(w)
  if (!nrow(leaves)) stop("CPI: no leaf weights found on or before ", format(ref, "%Y-%m"))
  months <- seq(.bi_month_shift(min(w$date), -12L), ref, by = "month")
  one_series <- function(d) {
    z <- unique(d[c("item_code", "series_id")])
    if (anyDuplicated(z$item_code)) stop("CPI: an item has several series ids")
    stats::setNames(z$series_id, z$item_code)
  }
  u_id <- one_series(u)
  s_id <- one_series(s)
  nm <- unique(leaves[c("item_code", "item_name")])
  if (anyDuplicated(nm$item_code)) stop("CPI: item code carries several names")
  kinds <- tapply(leaves$kind, leaves$item_code, function(k) paste(sort(unique(k)), collapse = "/"))
  codes <- sort(nm$item_code)
  items <- data.frame(
    id = codes,
    code = codes,
    name = nm$item_name[match(codes, nm$item_code)],
    kind = unname(kinds[codes]),
    line = NA_integer_,
    unadjusted = unname(u_id[codes]),
    adjusted = unname(s_id[codes]),
    stringsAsFactors = FALSE
  )
  if (anyNA(items$unadjusted)) stop("CPI: leaf without an unadjusted series")
  head_row <- data.frame(
    id = "SA0",
    code = "SA0",
    name = "All items",
    kind = "headline",
    line = NA_integer_,
    unadjusted = unname(u_id["SA0"]),
    adjusted = unname(s_id["SA0"]),
    stringsAsFactors = FALSE
  )
  items <- rbind(items, head_row)
  series_ids <- unique(stats::na.omit(c(items$unadjusted, items$adjusted)))
  rows <- x[x$series_id %in% series_ids & x$date >= min(months) & x$date <= ref & !is.na(x$value), ]
  index <- lapply(stats::setNames(series_ids, series_ids), function(sid) {
    r <- rows[rows$series_id == sid, ]
    .bi_align_to_grid(r$date, r$value, months)
  })
  weights <- lapply(stats::setNames(codes, codes), function(cd) {
    r <- leaves[leaves$item_code == cd, ]
    .bi_align_to_grid(r$date, r$weight, months)
  })
  tot <- w[w$item_code == "SA0", ]
  list(
    months = .bi_month_label(months),
    items = items,
    index = index,
    weights = weights,
    weight_total = .bi_align_to_grid(tot$date, tot$weight, months),
    headline = list(id = "SA0", unadjusted = unname(u_id["SA0"]), adjusted = unname(s_id["SA0"])),
    series_rule = "cpi",
    weight_offset = .bi_WEIGHT_OFFSET,
    reference_month = .bi_month_label(ref)
  )
}

compute_cpi_breadth <- function(m, threshold = 0.03) {
  months <- m$months
  n_m <- length(months)
  if (n_m < 13L) stop("Not enough monthly history for interactive breadth.")
  leaves <- m$items[m$items$kind != "headline", , drop = FALSE]
  n_i <- nrow(leaves)
  to_num <- function(x) { if (is.null(x)) rep(NA_real_, n_m) else as.numeric(x) }
  adj <- matrix(NA_real_, nrow = n_i, ncol = n_m)
  unadj <- matrix(NA_real_, nrow = n_i, ncol = n_m)
  wt <- matrix(NA_real_, nrow = n_i, ncol = n_m)
  for (i in seq_len(n_i)) {
    a_id <- leaves$adjusted[i]
    u_id <- leaves$unadjusted[i]
    id <- leaves$id[i]
    if (!is.na(a_id) && nzchar(a_id)) adj[i, ] <- to_num(m$index[[a_id]])
    if (!is.na(u_id) && nzchar(u_id)) unadj[i, ] <- to_num(m$index[[u_id]])
    wt[i, ] <- to_num(m$weights[[id]])
  }
  wt_tot <- as.numeric(m$weight_total)
  ks <- c(1L, 3L, 6L, 12L)
  pos_seq <- seq.int(13L, n_m)
  out <- tibble::tibble(date = as.Date(paste0(months[pos_seq], "-01")))
  for (k in ks) {
    ua <- ub <- wa <- wb <- rep(NA_real_, length(pos_seq))
    for (idx in seq_along(pos_seq)) {
      pos <- pos_seq[idx]
      bp <- pos - k
      wp <- pos - k + as.integer(m$weight_offset)
      if (bp < 1L || wp < 1L || wp > n_m) next
      while (wp >= 1L && (is.na(wt_tot[wp]) || !is.finite(wt_tot[wp]))) wp <- wp - 1L
      if (wp < 1L) next
      base_total <- wt_tot[wp]
      w0 <- wt[, wp]
      a_ok <- is.finite(adj[, pos]) & adj[, pos] > 0 & is.finite(adj[, bp]) & adj[, bp] > 0
      u_ok <- is.finite(unadj[, pos]) & unadj[, pos] > 0 & is.finite(unadj[, bp]) & unadj[, bp] > 0
      if (identical(m$series_rule, "single")) {
        ok <- a_ok; num <- adj[, pos]; den <- adj[, bp]
      } else if (k == 12L) {
        ok <- u_ok; num <- unadj[, pos]; den <- unadj[, bp]
      } else {
        ok <- a_ok | u_ok
        num <- ifelse(a_ok, adj[, pos], unadj[, pos])
        den <- ifelse(a_ok, adj[, bp], unadj[, bp])
      }
      elig <- is.finite(w0) & w0 > 0 & ok
      if (!any(elig) || !is.finite(base_total) || base_total <= 0) next
      sum_base <- sum(w0[elig])
      if (sum_base / base_total < .bi_WEIGHT_FLOOR) next
      rates <- (num[elig] / den[elig])^(12 / k) - 1
      w_norm <- w0[elig] / sum_base
      above <- rates > threshold
      below <- rates < threshold
      ua[idx] <- round(100 * mean(above), 1)
      ub[idx] <- round(100 * mean(below), 1)
      wa[idx] <- round(100 * sum(w_norm[above]), 1)
      wb[idx] <- round(100 * sum(w_norm[below]), 1)
    }
    out[[paste0("ua", k)]] <- ua
    out[[paste0("ub", k)]] <- ub
    out[[paste0("wa", k)]] <- wa
    out[[paste0("wb", k)]] <- wb
  }
  out
}

pack_cpi_breadth_raw <- function(m) {
  leaves <- m$items[m$items$kind != "headline", , drop = FALSE]
  n_i <- nrow(leaves)
  to_vec <- function(x, digits) {
    if (is.null(x)) return(NULL)
    round(as.numeric(x), digits)
  }
  a_list <- vector("list", n_i)
  u_list <- if (identical(m$series_rule, "single")) NULL else vector("list", n_i)
  w_list <- vector("list", n_i)
  for (i in seq_len(n_i)) {
    a_id <- leaves$adjusted[i]
    u_id <- leaves$unadjusted[i]
    id <- leaves$id[i]
    a_list[[i]] <- if (!is.na(a_id) && nzchar(a_id)) to_vec(m$index[[a_id]], 3) else NULL
    if (!is.null(u_list)) u_list[[i]] <- if (!is.na(u_id) && nzchar(u_id)) to_vec(m$index[[u_id]], 3) else NULL
    w_list[[i]] <- to_vec(m$weights[[id]], 5)
  }
  list(
    months = m$months,
    rule = m$series_rule,
    woff = as.integer(m$weight_offset),
    wtot = round(as.numeric(m$weight_total), 4),
    a = a_list,
    u = u_list,
    w = w_list
  )
}

build_breadth_interactive <- function(ctx, ch) {
  p <- ch$params
  m <- prepare_cpi_breadth_model(ctx$cpi_raw, ctx$ref)
  thr_pct <- p$threshold %||% 3
  out <- compute_cpi_breadth(m, threshold = thr_pct / 100)
  val_cols <- c("ua1", "ub1", "wa1", "wb1", "ua3", "ub3", "wa3", "wb3",
                "ua6", "ub6", "wa6", "wb6", "ua12", "ub12", "wa12", "wb12")
  last_row <- out[out$date == ctx$ref, , drop = FALSE]
  if (nrow(last_row) != 1L || all(is.na(unlist(last_row[val_cols])))) {
    stop("Interactive breadth is unavailable for the reference month (", format(ctx$ref, "%Y-%m"), ").")
  }
  subtitle <- "Share of CPI categories rising above 3% over the past 1, 3, 6, and 12 months (annualized), unweighted."
  caption <- paste0("BLS, CPI-U, SA for 1\u20136M where available, NSA for 12M. Gaps below 90% coverage. ", ctx$cfg$display$byline, ".")
  spec <- list(
    schema = 1L,
    id = ch$id,
    type = "inflation_breadth",
    title = ch$title_neutral,
    subtitle = subtitle,
    caption = caption,
    threshold = thr_pct,
    default_basket = "cpi",
    default_side = p$default_side %||% "above",
    default_weighting = p$default_weighting %||% "unweighted",
    default_series = as.list(unlist(p$default_series %||% "m3")),
    baskets = list(
      cpi = list(
        label = "CPI",
        noun = "CPI categories",
        weight_noun = "CPI spending weight",
        caption = caption,
        windows = list(
          list(id = "2y", label = "Past 2 years", months = 24L),
          list(id = "5y", label = "Past 5 years", months = 60L),
          list(id = "10y", label = "Past 10 years", months = 120L),
          list(id = "max", label = "Max (2012)", start = NULL)
        ),
        default_window = "max",
        raw = pack_cpi_breadth_raw(m)
      )
    )
  )
  list(
    spec = spec,
    csv = out,
    summary = list(
      latest_observation = format(ctx$ref, "%Y-%m"),
      items = sum(m$items$kind != "headline"),
      ua1_pct = last_row$ua1,
      ua3_pct = last_row$ua3,
      wa1_pct = last_row$wa1,
      wa3_pct = last_row$wa3
    )
  )
}
