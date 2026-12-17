# Run from repository root: Rscript collections/affordability/scripts/refresh_costs.R
# NETWORK. Re-downloads the two cost-driver series that have a public FRED feed and rewrites them in collections/affordability/support/
# (same date,value layout) only when their data changed, updating each file's sha256 and retrieval time in cost_drivers.json.
# No credentials. Run by the month-end sweep (scripts/release.sh month-end YYYY-MM); build.R checks every hash.
#   electricity.csv        APU000072610  BLS average price, electricity per kWh, U.S. city average, NSA (monthly; posted with CPI)
#   median_home_price.csv  MSPUS         Census/HUD median sales price of houses sold, NSA (quarterly)
# aca_benchmark_premium.csv (KFF, one value per plan year) has no stable download; it is an annual reminder in the sweep handoff.
suppressPackageStartupMessages(library(tidyverse))
source("collections/_shared/R/utils.R")   # sha256_file(), the hash build.R checks
support <- "collections/affordability/support"
meta_path <- file.path(support, "cost_drivers.json")
meta <- jsonlite::fromJSON(meta_path, simplifyVector = FALSE)
now <- format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"); today <- Sys.Date()

fetch_fred <- function(id) {
  tmp <- tempfile(fileext = ".csv")
  # System curl with no custom user agent: FRED resets the connection for a browser-style one.
  status <- system2("curl", c("-fsSL", "--retry", "3", "--retry-delay", "2", "--max-time", "90", "-o", shQuote(tmp),
                              shQuote(paste0("https://fred.stlouisfed.org/graph/fredgraph.csv?id=", id))))
  if (status != 0 || file.size(tmp) == 0) stop("download failed (curl exit ", status, "): ", id)
  d <- read_csv(tmp, col_types = cols(observation_date = col_date(), .default = col_double()))
  stopifnot(identical(names(d), c("observation_date", id)))
  d |> transmute(date = observation_date, value = .data[[id]]) |> filter(!is.na(value))
}
series <- list(list(file = "electricity.csv", id = "APU000072610", max_age = 120),
               list(file = "median_home_price.csv", id = "MSPUS", max_age = 300))

# Download and check both before writing either.
staged <- map(series, function(s) {
  d <- fetch_fred(s$id)
  if (nrow(d) < 50 || today - max(d$date) >= s$max_age) stop(s$id, " ends ", max(d$date), ": too short or too old")
  old <- read_csv(file.path(support, s$file), col_types = cols(date = col_date(), value = col_double()))
  # The overlap must agree with the saved copy except for revisions in the most recent year; anything older moving is a definition change.
  ov <- inner_join(old, d, by = "date", suffix = c(".old", ".new")) |> filter(date < max(old$date) - 365)
  if (nrow(ov) && max(abs(ov$value.old - ov$value.new)) > 1e-9) stop(s$id, ": values older than a year differ from the saved copy; check the series before replacing it")
  d
})
changed <- 0L
walk2(staged, series, function(d, s) {
  tmp <- tempfile(fileext = ".csv")
  utils::write.csv(transform(d, date = format(date, "%Y-%m-%d")), tmp, row.names = FALSE)   # quoted, as in the saved files
  if (identical(unname(tools::md5sum(tmp)), unname(tools::md5sum(file.path(support, s$file))))) {
    cat(sprintf("unchanged  %-24s (through %s)\n", s$file, max(d$date))); return(invisible())
  }
  stopifnot(file.copy(tmp, file.path(support, s$file), overwrite = TRUE))
  meta$files[[s$file]]$sha256 <<- sha256_file(file.path(support, s$file))
  meta$files[[s$file]]$retrieved <<- now
  meta$files[[s$file]]$source <<- paste0(sub(" via FRED.*", "", meta$files[[s$file]]$source), " via FRED (", s$id, "), downloaded by refresh_costs.R")
  changed <<- changed + 1L
  cat(sprintf("saved      %-24s (through %s)\n", s$file, max(d$date)))
})
if (changed) {
  meta$note <- "electricity.csv and median_home_price.csv are refreshed from FRED by scripts/refresh_costs.R; aca_benchmark_premium.csv is a frozen copy of the affordability dashboard's KFF series, updated each fall. build.R checks each hash."
  jsonlite::write_json(meta, paste0(meta_path, ".tmp"), auto_unbox = TRUE, pretty = TRUE)
  stopifnot(file.rename(paste0(meta_path, ".tmp"), meta_path))
}
cat("Affordability cost drivers:", changed, "saved,", length(series) - changed, "unchanged.\n")
