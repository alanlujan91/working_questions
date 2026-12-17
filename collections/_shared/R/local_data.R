# Offline R helpers for querying and loading Working Questions canonical local data runs.
# Wraps scripts/local_data.py so R scripts never re-download series already saved on disk.

.wq_repo_root <- function(start = getwd()) {
  cur <- normalizePath(start, mustWork = TRUE)
  repeat {
    if (file.exists(file.path(cur, "collections", "dependencies.yml")) &&
        file.exists(file.path(cur, "scripts", "local_data.py"))) {
      return(cur)
    }
    parent <- dirname(cur)
    if (identical(parent, cur)) stop("Working Questions repository root not found above ", start, call. = FALSE)
    cur <- parent
  }
}

.run_local_data_py <- function(args, root = .wq_repo_root()) {
  script <- file.path(root, "scripts", "local_data.py")
  py <- Sys.which("python3")
  if (!nzchar(py)) stop("python3 is required to run scripts/local_data.py.", call. = FALSE)
  out <- system2(py, c(shQuote(script), args), stdout = TRUE, stderr = TRUE)
  status <- attr(out, "status")
  if (!is.null(status) && status != 0L) {
    stop("local_data.py failed (exit ", status, "): ", paste(out, collapse = "\n"), call. = FALSE)
  }
  paste(out, collapse = "\n")
}

#' Return a tibble describing every canonical local collection run and Lab artifact.
local_inventory <- function(root = .wq_repo_root()) {
  txt <- .run_local_data_py(c("inventory", "--json"), root = root)
  df <- jsonlite::fromJSON(txt, simplifyDataFrame = TRUE)
  tibble::as_tibble(df)
}

#' Search local canonical runs, FRED aliases, and series descriptions.
find_local_series <- function(query, root = .wq_repo_root()) {
  txt <- .run_local_data_py(c("find", shQuote(query), "--json"), root = root)
  df <- jsonlite::fromJSON(txt, simplifyDataFrame = TRUE)
  if (!length(df)) {
    return(tibble::tibble(collection = character(), series_id = character(), alias = character(),
                          label = character(), date_min = character(), date_max = character(), caveat = character()))
  }
  tibble::as_tibble(df)
}

#' Load one or more series (by agency ID or FRED alias) from local canonical runs as a tidy tibble.
load_local_series <- function(ids, collection = NULL, from = NULL, to = NULL,
                              interpolated = FALSE, root = .wq_repo_root()) {
  if (!length(ids)) stop("Provide at least one series ID or alias.", call. = FALSE)
  tmp <- tempfile(fileext = ".csv")
  on.exit(unlink(tmp), add = TRUE)
  args <- c("extract", vapply(ids, shQuote, character(1)), "--format", "csv", "--out", shQuote(tmp))
  if (!is.null(collection)) args <- c(args, "--collection", shQuote(collection))
  if (!is.null(from)) args <- c(args, "--from", shQuote(format(as.Date(from))))
  if (!is.null(to)) args <- c(args, "--to", shQuote(format(as.Date(to))))
  if (isTRUE(interpolated)) args <- c(args, "--interpolated")
  .run_local_data_py(args, root = root)
  readr::read_csv(
    tmp,
    col_types = readr::cols(
      series_id = readr::col_character(),
      alias = readr::col_character(),
      collection = readr::col_character(),
      run_id = readr::col_character(),
      date = readr::col_date("%Y-%m-%d"),
      value = readr::col_double(),
      label = readr::col_character()
    ),
    progress = FALSE
  )
}
