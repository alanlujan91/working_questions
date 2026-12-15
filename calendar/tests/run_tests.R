#!/usr/bin/env Rscript
# Offline regression checks for the calendar pipeline. Never touches the network.
# Run: Rscript calendar/tests/run_tests.R   (exits nonzero on any failure)

cal <- (function() { f <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)); normalizePath(dirname(dirname(f[1]))) })()
Sys.setenv(CALENDAR_DIR = cal)
suppressMessages(for (f in c("R/util.R", "R/sources/bls.R", "R/sources/bea.R", "R/normalize.R", "R/checks.R", "R/build_calendar.R")) source(file.path(cal, f)))
fx <- function(n) file.path(cal, "tests", "fixtures", n)

n_pass <- 0; n_fail <- 0
check <- function(desc, ok) { if (isTRUE(ok)) n_pass <<- n_pass + 1 else { n_fail <<- n_fail + 1; cat("FAIL:", desc, "\n") } }
fails <- function(expr, pattern) { r <- tryCatch({ expr; NULL }, error = function(e) conditionMessage(e)); !is.null(r) && grepl(pattern, r, ignore.case = TRUE) }

## --- BLS parsing -----------------------------------------------------------------------------------------
raw <- bls_parse_annual(fx("bls_year.html"), 2026)
check("holiday excluded, everything else kept", nrow(raw) == 10 && length(attr(raw, "holidays")) == 1)
ev <- normalize_events(raw, "2026-01-01T00:00:00Z", "snap-test")
check("reference period separate from release date", ev$reference_period[ev$release_type == "employment-situation"] == "February 2026" &&
        ev$release_date[ev$release_type == "employment-situation"] == "2026-03-06")
same <- ev[ev$release_date == "2026-03-11" & ev$release_time == "08:30", ]
check("distinct releases sharing a timestamp are both kept", nrow(same) == 2 && length(unique(same$event_id)) == 2)
pc <- ev[ev$release_type == "productivity-and-costs", ]
check("(P)/(R) become estimate stages with distinct ids", nrow(pc) == 2 && setequal(pc$estimate_stage, c("preliminary", "revised")) && length(unique(pc$event_id)) == 2)
check("missing time stays NA (not 8:30)", is.na(ev$release_time[ev$official_title == "Brand New Experimental Survey"]) &&
        ev$schedule_status[ev$official_title == "Brand New Experimental Survey"] == "scheduled")
tba <- ev[ev$official_title == "Time Of Day Pending Survey", ]
check("TBA time retained with TBA status, no invented time", tba$schedule_status == "TBA" && is.na(tba$release_time) && !is.na(tba$release_date) && is.na(tba$starts_at_utc))
check("source-stated postponement recognized", ev$schedule_status[grepl("Postponed", ev$official_title)] == "postponed")
odd <- ev[ev$official_title == "Odd Item Without Period", ]
check("unmatched release type with a time stays visible", nrow(odd) == 1 && odd$release_type == "odd-item-without-period" && is.na(odd$reference_period))
check("unmatched types are preserved as slugs", "brand-new-experimental-survey" %in% ev$release_type)

## --- Eastern time across daylight saving ---------------------------------------------------------------------
check("EST (before DST) 08:30 -> 13:30Z", ev$starts_at_utc[ev$release_date == "2026-03-06"] == "2026-03-06T13:30:00Z")
check("EDT (after DST) 08:30 -> 12:30Z", ev$starts_at_utc[ev$release_type == "producer-price-index"] == "2026-03-09T12:30:00Z")
check("November EST 10:00 -> 15:00Z", eastern_to_utc(as.Date("2026-11-17"), "10:00") == "2026-11-17T15:00:00Z")
check("July EDT 10:00 -> 14:00Z", eastern_to_utc(as.Date("2026-07-07"), "10:00") == "2026-07-07T14:00:00Z")

## --- Clock parsing ---------------------------------------------------------------------------------------------
check("12:00 PM is noon, 12:15 AM is 00:15", parse_clock("12:00 PM")$time == "12:00" && parse_clock("12:15 AM")$time == "00:15")
check("garbage time is flagged, not guessed", is.na(parse_clock("sometime")$time) && !is.na(parse_clock("sometime")$issue))

## --- Failure modes ---------------------------------------------------------------------------------------------
check("truncated BLS response is rejected", fails(bls_parse_annual(fx("bls_truncated.html"), 2026), "truncated"))
check("changed BLS layout fails loudly", fails(bls_parse_annual(fx("bls_changed_layout.html"), 2026), "layout changed"))
check("complete ICS parses", nrow(bls_parse_ics(fx("bls_ok.ics"))) == 2)
check("truncated ICS is rejected", fails(bls_parse_ics(fx("bls_truncated.ics")), "complete|unbalanced"))
check("BLS User-Agent requires a contact email", { old <- Sys.getenv("CALENDAR_CONTACT_EMAIL"); Sys.unsetenv("CALENDAR_CONTACT_EMAIL"); r <- fails(bls_user_agent(), "CALENDAR_CONTACT_EMAIL"); if (nzchar(old)) Sys.setenv(CALENDAR_CONTACT_EMAIL = old); r })

## --- BEA parsing ---------------------------------------------------------------------------------------------
b <- bea_parse_schedule(fx("bea_full.html"), 2026, "https://www.bea.gov/news/schedule/full")
bn <- normalize_events(b, "2026-01-01T00:00:00Z", "snap-test")
check("BEA year header resolved", bea_page_year(fx("bea_full.html")) == 2026L)
check("BEA wrong year is rejected", fails(bea_parse_schedule(fx("bea_wrong_year.html"), 2026, "u"), "shows year 2027"))
gdp <- bn[bn$release_type == "gdp", ]
check("GDP estimate stages identified (advance, second, third, updated)", setequal(gdp$estimate_stage, c("advance", "second", "third", "updated")))
check("GDP stage ids are distinct for the same quarter", length(unique(gdp$event_id)) == nrow(gdp))
check("combined official title stays one event", sum(grepl("Industries, Corporate Profits, State GDP", bn$official_title)) == 1)
check("BEA reference period parsed from title", bn$reference_period[bn$official_title == "GDP (Advance Estimate), 4th Quarter and Year 2025"] == "4th Quarter and Year 2025")
check("linked releases keep their own source_url; others get the schedule page",
      bn$source_url[grepl("Advance", bn$official_title)] == "https://www.bea.gov/news/2026/gdp-advance-q4-2025" &&
        bn$source_url[grepl("Second Estimate", bn$official_title)] == "https://www.bea.gov/news/schedule/full")
trade <- bn[bn$release_type == "trade-goods-services", ]
check("same-day releases of one family have distinct ids", nrow(trade) == 2 && length(unique(trade$event_id)) == 2)
check("BEA date TBA retained with TBA status", with(bn[bn$official_title == "Future Satellite Account, 2025", ], schedule_status == "TBA" && is.na(release_date) && is.na(release_time)))
check("BEA unmatched types visible", "experimental-super-intelligence-economic-statistics" %in% bn$release_type)
check("BEA source_kind preserved", setequal(unique(bn$source_kind), c("press", "article", "data")))
u <- normalize_events(bea_parse_schedule(fx("bea_undated_tba.html"), 2027, "u"), "2027-01-01T00:00:00Z", "snap-test")
ut <- u[is.na(u$release_date), ]
check("BEA undated 'To Be Announced <month>' rows kept as TBA with no date or time (2027 layout)",
      nrow(u) == 3 && nrow(ut) == 2 && all(ut$schedule_status == "TBA") && all(is.na(ut$release_time)) && all(is.na(ut$starts_at_utc)) &&
        length(validate_events(u, "BEA", 2027)$errors) == 0)
check("BEA target month kept as YYYY-MM on undated rows only, never as a date",
      setequal(ut$target_month, c("2027-11", "2027-04")) && all(is.na(u$target_month[!is.na(u$release_date)])))
check("target month on a dated event is a validation error",
      { bad <- u; bad$target_month[!is.na(bad$release_date)] <- "2027-12"; any(grepl("dated event", validate_events(bad, "BEA", 2027)$errors)) })
check("BEA row with no date and no TBA text still fails loudly", fails(bea_parse_schedule(fx("bea_undated_unknown.html"), 2027, "u"), "layout changed"))

## --- Validation ------------------------------------------------------------------------------------------------
v <- validate_events(ev, "BLS", 2026, months_found = c("January 2026", "March 2026"))
check("incomplete BLS month coverage is an error", any(grepl("12 month headings", v$errors)) && any(grepl("no events in months", v$errors)))
dup <- rbind(ev, ev[1, ])
check("duplicate source rows and ids are errors", any(grepl("duplicate source rows", validate_events(dup, "BLS", 2026)$errors)) && any(grepl("non-unique", validate_events(dup, "BLS", 2026)$errors)))
check("wrong-year dates are an error", any(grepl("expected only 2027", validate_events(ev, "BLS", 2027)$errors)))
prev <- ev[rep(seq_len(nrow(ev)), 3), ]; prev$event_id <- paste0(prev$event_id, rep(1:3, each = nrow(ev)))
check("large event loss is an error", any(grepl("fell from", validate_events(ev, "BLS", 2026, previous = prev)$errors)))
check("empty import is an error", length(validate_events(ev[0, ], "BLS", 2026)$errors) > 0)

## --- Diffs: rescheduling, additions, missing ≠ canceled, ambiguity ---------------------------------------------
old <- ev; new <- ev
new$release_date[new$release_type == "consumer-price-index"] <- "2026-03-12"       # rescheduled
new <- new[new$release_type != "real-earnings", ]                                    # dropped from the new response
new <- rbind(new, transform(ev[ev$release_type == "producer-price-index", ][1, ], event_id = "bls:brand-new:2026", official_title = "A New Release"))
d <- diff_events(new, old)
check("reschedule keeps identity and reports a changed date", any(d$changed$event_id == "bls:consumer-price-index:february-2026" & d$changed$field == "release_date"))
check("dropped release reported as missing, not canceled", nrow(d$missing) == 1 && grepl("real-earnings", d$missing$event_id))
check("new release reported as added", nrow(d$added) == 1 && d$added$official_title == "A New Release")
amb <- diff_events(rbind(new, new[1, ]), old)
check("repeated ids are ambiguous, never silently merged", length(amb$ambiguous) == 1)
check("first import has no previous", !diff_events(ev, NULL)$has_previous)

## --- Cross-checks are advisory -------------------------------------------------------------------------------
x <- bls_cross_check(ev, bls_parse_ics(fx("bls_ok.ics")), 2026)
check("BLS ICS cross-check runs and reports advisory differences", is.character(x))

## --- Coverage and build ------------------------------------------------------------------------------------------
tmp <- tempfile("caltest"); dir.create(tmp)
dir.create(file.path(tmp, "jobs")); writeLines("ok", file.path(tmp, "jobs", "page.html"))
write_cov <- function(rows) { p <- file.path(tmp, "cov.csv"); writeLines(c(paste(COVERAGE_COLS, collapse = ","), rows), p); p }
cov <- read_coverage(write_cov("BLS,employment-situation,Employment Situation,jobs/page.html,October 2026,Draft"), tmp)
mk_snap <- function(events, agency, id) { events$snapshot_id <- id; list(manifest = list(agency = agency, year = 2026, snapshot_id = id, retrieved_at = "2026-11-06T00:00:00Z"), events = events) }
cal1 <- assemble_calendar(list(mk_snap(ev, "BLS", "snap-a")), NULL, cov)
es <- cal1$events[cal1$events$release_type == "employment-situation", ]
check("coverage maps by family and discloses period/status", es$covered && es$analysis_label == "Latest available analysis: October 2026 · Draft")
check("uncovered releases stay uncovered but present", sum(!cal1$events$covered) == nrow(ev) - 1)
check("coverage pointing at a missing page is a build error", fails(read_coverage(write_cov("BLS,employment-situation,Employment Situation,jobs/missing.html,October 2026,Draft"), tmp), "do not exist"))
check("coverage needs period and status", fails(read_coverage(write_cov("BLS,employment-situation,Employment Situation,jobs/page.html,,"), tmp), "analysis_period"))
cal1b <- assemble_calendar(list(mk_snap(ev, "BLS", "snap-a")), NULL, cov)
check("rebuild of the same inputs is identical", identical(cal1$content_hash, cal1b$content_hash))
cov2 <- cov; cov2$analysis_period <- "November 2026"
check("coverage change alone changes content (offline rebuild picks it up)", !identical(assemble_calendar(list(mk_snap(ev, "BLS", "snap-a")), NULL, cov2)$content_hash, cal1$content_hash))
# Refreshing only BEA keeps BLS from the current calendar.
cur_path <- file.path(tmp, "current.json"); write_calendar_json(cal1, cur_path)
cur <- load_calendar_json(cur_path)
cal2 <- assemble_calendar(list(mk_snap(bn, "BEA", "snap-b")), cur, cov)
check("one-agency refresh retains the other agency's data", sum(cal2$events$agency == "BLS") == nrow(ev) && sum(cal2$events$agency == "BEA") == nrow(bn))
check("agencies record per-agency retrieval snapshots", setequal(names(cal2$agencies), c("BEA", "BLS")))
check("same agency-year selected twice is rejected", fails(assemble_calendar(list(mk_snap(ev, "BLS", "x"), mk_snap(ev, "BLS", "y")), NULL, cov), "same agency and year"))
out <- file.path(tmp, "built.json"); write_calendar_json(cal2, out)
check("built file validates", length(validate_built(out, tmp, nrow(cal2$events))) == 0)
check("build accepts a current calendar that predates target_month",
      { old_cur <- list(agencies = list(BLS = list(retrieved_at = list(`2026` = "x"), snapshot_id = list(`2026` = "snap-old"))),
                        events = transform(as.data.frame(ev[, setdiff(c(EVENT_COLS, "starts_at_utc"), "target_month")]), snapshot_id = "snap-old"))
        r <- assemble_calendar(list(list(manifest = list(agency = "BEA", year = 2027, retrieved_at = "y", snapshot_id = "snap-u"), events = u)), old_cur,
                               read_coverage(write_cov(""), tmp))
        nrow(r$events) == nrow(ev) + nrow(u) && "target_month" %in% names(r$events) })
check("built file with wrong count fails validation", length(validate_built(out, tmp, 1)) > 0)

## --- Canonical release URLs ----------------------------------------------------------------------------------
write_urls <- function(rows) { p <- file.path(tmp, "urls.csv"); writeLines(c(paste(RELEASE_URL_COLS, collapse = ","), rows), p); p }
rurls <- read_release_urls(write_urls(c("BLS,producer-price-index,https://www.bls.gov/ppi/", "BEA,gdp,https://www.bea.gov/data/gdp/gross-domestic-product")))
cal_u <- assemble_calendar(list(mk_snap(ev, "BLS", "snap-a"), mk_snap(bn, "BEA", "snap-b")), NULL, cov, rurls)
check("BLS release uses canonical release_url from release_urls.csv",
      cal_u$events$release_url[cal_u$events$release_type == "producer-price-index"] == "https://www.bls.gov/ppi/")
check("BEA published release keeps specific news URL while future BEA release gets canonical landing page",
      cal_u$events$release_url[grepl("Advance", cal_u$events$official_title)] == "https://www.bea.gov/news/2026/gdp-advance-q4-2025" &&
        cal_u$events$release_url[grepl("Second Estimate", cal_u$events$official_title)] == "https://www.bea.gov/data/gdp/gross-domestic-product")
check("unmapped release falls back to source_url",
      cal_u$events$release_url[cal_u$events$release_type == "real-earnings"] == cal_u$events$source_url[cal_u$events$release_type == "real-earnings"])
check("duplicate release_urls row is rejected", fails(read_release_urls(write_urls(c("BLS,ppi,https://www.bls.gov/ppi/", "BLS,ppi,https://www.bls.gov/ppi/"))), "duplicate"))
check("real release_urls.csv validates cleanly", nrow(read_release_urls(file.path(cal, "config", "release_urls.csv"))) >= 70)

cat(sprintf("\n%d passed, %d failed\n", n_pass, n_fail))
if (n_fail) quit(status = 1)
