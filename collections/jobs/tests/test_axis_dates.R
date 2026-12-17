# Date axis anchored to the latest data month (Mike, 2026-11-06).
# The JS function is a port of tidyusmacro::date_breaks_gg; these tests compare it with the REAL R function on a grid of
# windows, then check the rules the charts rely on. Requires node and the installed tidyusmacro.

suppressPackageStartupMessages({ library(testthat) })
ROOT <- Sys.getenv("DASH_ROOT", unset = normalizePath("."))
skip_if(Sys.which("node") == "", "node not available")
skip_if(!requireNamespace("tidyusmacro", quietly = TRUE), "tidyusmacro not installed")

run_js <- function(body) {
  f <- tempfile(fileext = ".js")
  writeLines(sprintf('
    const d3 = require("%s/public/site/vendor/d3-7.9.0.min.js"); global.d3 = d3; global.window = global;
    require("%s/public/site/renderer.js"); const J = window.JobsChart;
    const iso = (d) => d.toISOString().slice(0, 10); const U = (s) => new Date(s + "T00:00:00Z");
    %s', ROOT, ROOT, body), f)
  jsonlite::fromJSON(system2("node", f, stdout = TRUE))
}

# ---- grid of (first, last, n) -------------------------------------------------------------------------------------------
firsts <- seq(as.Date("2017-01-01"), as.Date("2026-06-01"), by = "7 months")
lasts  <- as.Date(c("2025-09-01", "2026-09-01", "2026-10-01", "2026-11-01", "2027-01-01"))
ns     <- c(1, 2, 3, 6, 12, 24)
grid   <- expand.grid(first = firsts, last = lasts, n = ns, KEEP.OUT.ATTRS = FALSE, stringsAsFactors = FALSE)
grid   <- grid[grid$first <= grid$last, ]

test_that("JS dateBreaksGg equals tidyusmacro::date_breaks_gg on every (first, last, n) in the grid", {
  expected <- vapply(seq_len(nrow(grid)), function(i) {
    f <- tidyusmacro::date_breaks_gg(n = grid$n[i], last = grid$last[i])
    paste(format(f(c(grid$first[i], grid$last[i]))), collapse = ",") }, character(1))
  cases <- jsonlite::toJSON(list(first = format(grid$first), last = format(grid$last), n = grid$n), auto_unbox = FALSE)
  cf <- tempfile(fileext = ".json"); writeLines(cases, cf)
  got <- run_js(sprintf('const c = JSON.parse(require("fs").readFileSync("%s", "utf8"));
    console.log(JSON.stringify(c.first.map((f, i) => J._dateBreaksGg(c.n[i], U(c.last[i]), U(f)).map(iso).join(","))));', cf))
  expect_gt(length(expected), 300)                                        # a real grid, not a token case
  expect_equal(got, expected) })

test_that("the exact case Mike asked for: October 2026 is the last label, counting back every 3 months", {
  got <- run_js('console.log(JSON.stringify(J._dateBreaksGg(3, U("2026-10-01"), U("2025-10-01")).map(iso)));')
  expect_equal(got, c("2025-10-01", "2026-01-01", "2026-04-01", "2026-07-01", "2026-10-01"))
  f <- tidyusmacro::date_breaks_gg(n = 3, last = as.Date("2026-10-01"))
  expect_equal(got, format(f(c(as.Date("2025-10-01"), as.Date("2026-10-01"))))) })

test_that("axisTicks: latest month always a tick, none after it, none before the window, even spacing, label count fits the width", {
  res <- run_js('const out = [];
    for (const last of ["2026-09-01", "2026-10-01", "2026-11-01", "2027-02-01"])
      for (const months of [8, 12, 13, 24, 40, 57, 93, 117, 948])
        for (const width of [320, 600, 954, 1000]) {
          const l = U(last), f = new Date(Date.UTC(l.getUTCFullYear(), l.getUTCMonth() - months + 1, 1));
          const t = J._axisTicks(f, l, width).map(iso);
          out.push({last, months, width, ticks: t, step: J._chooseStep(months, width)}); }
    console.log(JSON.stringify(out));')
  for (i in seq_len(nrow(res))) {
    r <- res[i, ]; t <- as.Date(unlist(r$ticks)); lab <- paste(r$last, r$months, r$width)
    first <- seq(as.Date(r$last), by = paste0("-", r$months - 1, " month"), length.out = 2)[2]
    expect_equal(t[length(t)], as.Date(r$last), info = lab)                       # last tick == latest month
    expect_true(all(t <= as.Date(r$last)), info = lab)                            # nothing after the data
    expect_true(all(t >= first), info = lab)                                      # nothing before the window
    if (length(t) > 1) expect_equal(length(unique(as.integer(round(diff(as.numeric(format(t, "%Y")) * 12 + as.numeric(format(t, "%m"))))))), 1, info = lab)  # even spacing
    expect_lte(length(t), max(3, floor(r$width / 64)), label = lab) } })

test_that("a September data point is labelled 'Sep 2026' and an October one 'Oct 2026' (the latest month is never skipped)", {
  got <- run_js('const fmt = d3.utcFormat("%b\\n%Y");
    const lastLabel = (last, months, w) => { const l = U(last), f = new Date(Date.UTC(l.getUTCFullYear(), l.getUTCMonth() - months + 1, 1));
      const t = J._axisTicks(f, l, w); return fmt(t[t.length - 1]).replace("\\n", " "); };
    console.log(JSON.stringify([lastLabel("2026-09-01", 57, 954), lastLabel("2026-10-01", 57, 954), lastLabel("2026-10-01", 12, 954), lastLabel("2026-11-01", 24, 600)]));')
  expect_equal(got, c("Sep 2026", "Oct 2026", "Oct 2026", "Nov 2026")) })
