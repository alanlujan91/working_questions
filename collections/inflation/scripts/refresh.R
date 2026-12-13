# Run from repository root: Rscript collections/inflation/scripts/refresh.R
# NETWORK. Every third-party input the inflation build reads, straight from its publisher, saved under a new dated name in
# collections/inflation/inputs/ only when its data changed. build.R reads the newest file of each kind. No credentials.
# Run by the month-end sweep (scripts/release.sh month-end YYYY-MM) and as a non-fatal step of CPI and PCE releases.
#
#   fred-<stamp>.zip   FRED graph CSVs joined by frequency (monthly.csv, quarterly.csv) plus a README listing the series. CPI, PCE and
#                      ECI columns are replaced in build.R by the canonical agency runs; the rest (FEDFUNDS, UNRATE, NROU, OPHNFB, the
#                      Dallas Fed trimmed mean) come only from here.
#   cleveland-<date>   Cleveland Fed median and 16% trimmed-mean CPI (FRED), one-month annualized. Posted on CPI day.
#   fred-extra-<date>  GDPDEF, IA001260M, STICKCPIM159SFRBATL, CORESTICKM159SFRBATL, FEDTARMDLR (FRED)
#   sffed-cyclical-core-pce-<date>   SF Fed cyclical and acyclical core PCE, chart 1. Posted a few days after PCE.
#   nyfed-mct-<date>   NY Fed Multivariate Core Trend chart data; the point estimate is the fourth column. Posted after PCE.
#
# Everything is downloaded and checked before anything is saved, so a failed or reshaped source leaves every previous file in place.
# A same-day re-run with changed data replaces that day's file. PCE contributions come from the canonical PCE build, not from here.
suppressPackageStartupMessages(library(tidyverse))
inputs <- "collections/inflation/inputs"
stopifnot(dir.exists(inputs))
now <- Sys.time(); today <- as.Date(now, tz = "UTC")
day <- format(now, "%Y%m%d", tz = "UTC"); stamp <- format(now, "%Y%m%dT%H%MZ", tz = "UTC")

fetch <- function(url) {
  tmp <- tempfile(fileext = ".csv")
  # System curl, not download.file(): R's built-in downloader fails on these sites in some setups. -f makes an HTTP error a failure.
  # No custom user agent: FRED resets the connection for a browser-style one, and none of the publishers needs it.
  status <- system2("curl", c("-fsSL", "--retry", "3", "--retry-delay", "2", "--max-time", "90", "-o", shQuote(tmp), shQuote(url)))
  if (status != 0 || !file.exists(tmp) || file.size(tmp) == 0) stop("download failed (curl exit ", status, "): ", url)
  tmp
}
fred_url <- function(ids) paste0("https://fred.stlouisfed.org/graph/fredgraph.csv?id=", paste(ids, collapse = ","))
fred_one <- function(id) { d <- read_csv(fetch(fred_url(id)), col_types = cols(observation_date = col_date(), .default = col_double()))
  stopifnot(identical(names(d), c("observation_date", id)), nrow(d) > 20); d }
last_obs <- function(d, id) max(d$observation_date[!is.na(d[[id]])])
fresh <- function(last, max_age_days, what) { if (today - last >= max_age_days) stop(what, " ends ", last, ": older than ", max_age_days, " days"); last }

# ---- FRED frames (the series the inflation charts read from fred-<stamp>.zip) ------------------------------------------------------
FRED_MONTHLY <- c("UNRATE", "FEDFUNDS", "PCEPILFE", "PCEPI", "CPIAUCSL", "CPILFESL", "PCE", "PCEC96", "PCETRIM12M159SFRBDAL")
FRED_QUARTERLY <- c("NROU", "OPHNFB", "ECIWAG")
frame <- function(ids, max_age) {
  parts <- map(ids, function(id) { d <- fred_one(id); if (id != "NROU") fresh(last_obs(d, id), max_age, id); d })   # NROU is a CBO projection
  reduce(parts, full_join, by = "observation_date") |> arrange(observation_date)
}
monthly <- frame(FRED_MONTHLY, 120); quarterly <- frame(FRED_QUARTERLY, 240)
stopifnot(!anyDuplicated(monthly$observation_date), !anyDuplicated(quarterly$observation_date))

cle <- reduce(map(c("MEDCPIM158SFRBCLE", "TRMMEANCPIM158SFRBCLE"), fred_one), full_join, by = "observation_date") |> arrange(observation_date)
invisible(fresh(last_obs(cle, "MEDCPIM158SFRBCLE"), 120, "Cleveland median CPI"))

# ---- Single-file sources ----------------------------------------------------------------------------------------------------------
check_fred <- function(id, max_age_days, min_rows = 100) function(path) {
  d <- read_csv(path, show_col_types = FALSE)
  stopifnot(identical(names(d), c("observation_date", id)), nrow(d) > min_rows)
  fresh(last_obs(d, id), max_age_days, id)
}
check_sf <- function(path) {
  d <- read_csv(path, show_col_types = FALSE)
  stopifnot(identical(names(d), c("Year-month", "Cyclical inflation", "Acyclical inflation")), nrow(d) > 100)
  ym <- trimws(tail(d$`Year-month`, 1)); last <- as.Date(sprintf("%s-%02d-01", sub("m.*", "", ym), as.integer(sub(".*m", "", ym))))
  fresh(last, 150, "SF Fed cyclical core PCE")
}
check_ny <- function(path) {
  hdr <- read_csv(path, skip = 3, n_max = 1, col_names = FALSE, show_col_types = FALSE)
  stopifnot(identical(as.character(hdr$X2), "Date"), identical(as.character(hdr$X4), "MCT"))
  d <- read_csv(path, skip = 4, col_names = FALSE, show_col_types = FALSE)
  stopifnot(nrow(d) > 100); fresh(max(as.Date(d$X2), na.rm = TRUE), 150, "NY Fed MCT")
}
singles <- list(
  list(kind = "fred-extra-%s-GDPDEF.csv", check = check_fred("GDPDEF", 200), url = fred_url("GDPDEF")),
  list(kind = "fred-extra-%s-IA001260M.csv", check = check_fred("IA001260M", 150), url = fred_url("IA001260M")),
  list(kind = "fred-extra-%s-STICKCPIM159SFRBATL.csv", check = check_fred("STICKCPIM159SFRBATL", 150), url = fred_url("STICKCPIM159SFRBATL")),
  list(kind = "fred-extra-%s-CORESTICKM159SFRBATL.csv", check = check_fred("CORESTICKM159SFRBATL", 150), url = fred_url("CORESTICKM159SFRBATL")),
  list(kind = "fred-extra-%s-FEDTARMDLR.csv", check = check_fred("FEDTARMDLR", 200, min_rows = 40), url = fred_url("FEDTARMDLR")),
  list(kind = "sffed-cyclical-core-pce-%s.csv", check = check_sf, url = "https://www.frbsf.org/wp-content/uploads/cyclical_acyclical_data_chart_1.csv"),
  list(kind = "nyfed-mct-%s.csv", check = check_ny, url = "https://www.newyorkfed.org/medialibrary/Research/Interactives/Data/mct/mct-chart-data.csv"))
staged <- map(singles, function(s) { p <- fetch(s$url); list(path = p, last = s$check(p)) })

# ---- Save what changed -------------------------------------------------------------------------------------------------------------
# The newest saved file of a kind: its name pattern is the kind with the stamp replaced by digits.
newest_of <- function(kind, stamp_re) { re <- paste0("^", gsub("%s", stamp_re, gsub(".", "\\.", kind, fixed = TRUE), fixed = TRUE), "$")
  f <- sort(list.files(inputs, pattern = re)); if (length(f)) file.path(inputs, tail(f, 1)) else NA_character_ }
same_bytes <- function(a, b) !is.na(b) && file.exists(b) && identical(unname(tools::md5sum(a)), unname(tools::md5sum(b)))
report <- character()
save_if_changed <- function(path, kind, stamp_re, name, last) {
  prev <- newest_of(kind, stamp_re)
  if (same_bytes(path, prev)) { report <<- c(report, sprintf("unchanged  %-46s (newest observation %s)", basename(prev), last)); return(invisible(FALSE)) }
  stopifnot(file.copy(path, file.path(inputs, name), overwrite = TRUE))
  report <<- c(report, sprintf("saved      %-46s (newest observation %s)", name, last)); invisible(TRUE)
}
walk2(staged, singles, ~ save_if_changed(.x$path, .y$kind, "[0-9]{8}", sprintf(.y$kind, day), .x$last))

cle_tmp <- tempfile(fileext = ".csv"); write_csv(cle, cle_tmp, na = "")
save_if_changed(cle_tmp, "cleveland-%s.csv", "[0-9]{8}", sprintf("cleveland-%s.csv", day), last_obs(cle, "MEDCPIM158SFRBCLE"))

# The zip is compared by its two data files (its README carries the download time, which always differs).
prev_zip <- newest_of("fred-%s.zip", "[0-9]{8}T[0-9]{4}Z")
csv_text <- function(d) { t <- tempfile(fileext = ".csv"); write_csv(d, t, na = ""); paste(readLines(t), collapse = "\n") }
zip_text <- function(z, f) paste(read_csv(unz(z, f), col_types = cols(observation_date = col_date(), .default = col_double())) |> csv_text(), collapse = "\n")
unchanged_zip <- !is.na(prev_zip) && tryCatch(identical(zip_text(prev_zip, "monthly.csv"), csv_text(monthly)) &&
                                                identical(zip_text(prev_zip, "quarterly.csv"), csv_text(quarterly)), error = function(e) FALSE)
if (unchanged_zip) {
  report <- c(report, sprintf("unchanged  %-46s", basename(prev_zip)))
} else {
  zd <- tempfile(); dir.create(zd)
  write_csv(monthly, file.path(zd, "monthly.csv"), na = ""); write_csv(quarterly, file.path(zd, "quarterly.csv"), na = "")
  writeLines(c("FRED Graph Observations, downloaded by collections/inflation/scripts/refresh.R",
               paste("Downloaded:", format(now, "%Y-%m-%d %H:%M UTC", tz = "UTC")),
               paste("Source:", fred_url("<id>"), "(one request per series, joined by observation_date)"),
               paste("Monthly:", paste(FRED_MONTHLY, collapse = " ")), paste("Quarterly:", paste(FRED_QUARTERLY, collapse = " ")),
               "Units and seasonal adjustment are FRED's defaults for each series; see https://fred.stlouisfed.org/series/<id>."),
             file.path(zd, "README.txt"))
  zname <- sprintf("fred-%s.zip", stamp)
  old <- setwd(zd); on.exit(setwd(old), add = TRUE)
  utils::zip(file.path(old, inputs, zname), c("README.txt", "monthly.csv", "quarterly.csv"), flags = "-q -X")
  setwd(old)
  report <- c(report, sprintf("saved      %-46s (FEDFUNDS %s, UNRATE %s)", zname, last_obs(monthly, "FEDFUNDS"), last_obs(monthly, "UNRATE")))
}
cat(report, sep = "\n")
cat("Inflation inputs:", sum(startsWith(report, "saved")), "saved,", sum(startsWith(report, "unchanged")), "unchanged.\n")
