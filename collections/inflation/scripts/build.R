# Run from repository root: Rscript collections/inflation/scripts/build.R [--cpi-run-id RUN] [--pce-run-id RUN] [--pce-build-id BUILD] [--eci-run-id RUN] [--rehearsal]
# OFFLINE. A mixed-vintage build: each input is the newest saved vintage of its kind, so the build can be re-run the minute any one
# upstream release lands while every other series stays at its latest cached vintage.
#   - inputs/: the newest dated file of each kind, all downloaded by scripts/refresh.R (FRED zip, Cleveland, FRED extras, SF Fed, NY Fed).
#   - PCE contributions: contribution_table.csv from the canonical PCE build (--pce-build-id, else collections/pce/work/latest.txt).
#   - CPI: the canonical CPI run (--cpi-run-id, else collections/cpi/work/latest.txt, else the newest complete non-rehearsal run).
#     Its CUSR0000SA0 and CUSR0000SA0L1E replace FRED CPIAUCSL and CPILFESL (the same BLS series) for every month the run covers,
#     and extend the monthly frame past the FRED zip's last month. Other FRED columns are NA in the appended months.
#   - PCE: the canonical PCE run (--pce-run-id, else collections/pce/work/latest.txt, else the newest complete non-rehearsal run). Its
#     U20404 DPCERG/DPCCRG, U20405 DPCERC and T20806 DPCERX replace FRED PCEPI, PCEPILFE, PCE and PCEC96 (same BEA series; $ millions
#     converted to FRED's $ billions) for every month the run covers, by the same rule as CPI.
#   - ECI: the canonical ECI run (--eci-run-id, else collections/eci/work/latest.txt, else the newest complete non-rehearsal run). Its
#     CIS2020000000000I replaces FRED ECIWAG (same BLS series) for every quarter the run covers.
# A rehearsal CPI, PCE or ECI run (or --rehearsal) marks the build as a rehearsal, which the editor never publishes, and leaves latest.txt alone.
# Prints "Run: <id>" and "Build: <id>" for scripts/release.sh; writes collections/inflation/work/latest.txt after a successful real build.
suppressPackageStartupMessages(library(tidyverse))
source("collections/_shared/R/utils.R")
source("collections/_shared/R/registry.R")
`%||%` <- function(a, b) if (is.null(a)) b else a
args <- commandArgs(trailingOnly=TRUE)
getarg <- function(k) { i <- which(args==k); if (length(i)) args[i+1] else NULL }
root <- "collections/inflation"
inputs <- file.path(root,"inputs")
read_input <- function(name) read_csv(file.path(inputs,name), show_col_types=FALSE)
# The refresh scripts save each download under a new dated name; use the newest file of each kind (names sort by date).
newest_input <- function(pattern) { f <- sort(list.files(inputs,pattern=pattern)); if (!length(f)) stop("No input matching ",pattern," in ",inputs); tail(f,1) }
stamp_of <- function(name, re) sub(re, "\\1", name)   # the date stamp in a dated input name

source("collections/_shared/R/upstream.R")   # upstream_run(), verified_file()

fred_zip <- newest_input("^fred-[0-9]{8}T[0-9]{4}Z\\.zip$")
archive <- file.path(inputs,fred_zip)
fred <- function(freq) read_csv(unz(archive,paste0(freq,".csv")), show_col_types=FALSE) |>
  rename(date=observation_date) |> arrange(date)
m <- fred("monthly")
q <- fred("quarterly")
stopifnot(!anyDuplicated(m$date), !anyDuplicated(q$date),
          all(diff(year(m$date)*12+month(m$date))==1))

# ---- Splice canonical agency runs onto the FRED frames ---------------------------------------------------------------------------
# FRED republishes these agency series unchanged, so the agency run is the same series at a newer (or equal) vintage. Rule, per column:
# for every period the run covers, the run's published value wins (it carries any revision or seasonal-factor update, and keeps a
# published gap such as October 2025 CPI as NA); FRED supplies only periods the run does not cover; periods past the FRED zip are
# appended (other FRED columns NA there). The message reports, per column, the largest |run - FRED| over the overlap (0 = same vintage).
splice <- function(frame, run_data, label, by = "month") {
  cols <- setdiff(names(run_data), "date"); stopifnot(!anyDuplicated(run_data$date), all(cols %in% names(frame)))
  ov <- inner_join(select(frame, date, all_of(cols)), run_data, by = "date", suffix = c(".fred", ".run"))
  gap <- map_dbl(cols, \(k) suppressWarnings(max(abs(ov[[paste0(k, ".fred")]] - ov[[paste0(k, ".run")]]), na.rm = TRUE)))
  message(label, ": max |run - FRED| over the overlap: ", paste(cols, signif(gap, 3), sep = " ", collapse = ", "))
  last <- max(run_data$date[rowSums(!is.na(select(run_data, -date))) > 0])
  grid <- tibble(date = seq(min(frame$date), max(max(frame$date), last), by = by))
  out <- grid |> left_join(frame, by = "date") |> left_join(rename_with(run_data, ~paste0(.x, ".run"), -date), by = "date")
  for (k in cols) out[[k]] <- if_else(out$date %in% run_data$date, out[[paste0(k, ".run")]], out[[k]])
  select(out, -ends_with(".run"))
}
# CPI: FRED CPIAUCSL and CPILFESL are BLS CUSR0000SA0 and CUSR0000SA0L1E. The run's published `value` is used, not `value_interp`.
cpi_run <- upstream_run("cpi", getarg("--cpi-run-id"))
cpi_map <- c(CUSR0000SA0="CPIAUCSL", CUSR0000SA0L1E="CPILFESL")
cpi_bls <- read_csv(verified_file(cpi_run,"cpi_weighted.csv.gz"), col_select=c(series_id,period,date,value),
                    col_types=cols(.default="c"), progress=FALSE) |>
  filter(series_id %in% names(cpi_map), grepl("^M(0[1-9]|1[0-2])$", period)) |>
  transmute(date=as.Date(date), key=unname(cpi_map[series_id]), value=as.numeric(value)) |>
  pivot_wider(names_from=key, values_from=value) |> arrange(date)
stopifnot(all(cpi_map %in% names(cpi_bls)))
# Guard against rolling a vintage back: a FRED download made AFTER the run was retrieved that disagrees with it means the run is the older
# vintage (e.g. latest.txt names an old run). Say so loudly; the run still wins, as documented, so a release never mixes rules silently.
vintage_check <- function(run, run_data, label) {
  fred_t <- as.POSIXct(stamp_of(fred_zip,"^fred-([0-9]{8}T[0-9]{4})Z\\.zip$"), format="%Y%m%dT%H%M", tz="UTC")
  run_t <- as.POSIXct(run$manifest$retrieved_utc, format="%Y-%m-%dT%H:%M:%SZ", tz="UTC")
  cols <- setdiff(names(run_data), "date"); ov <- inner_join(select(m, date, any_of(cols)), run_data, by="date", suffix=c(".f",".r"))
  # FRED publishes indexes to 3 decimals and PCE / PCEC96 levels ($bn) to 1, so a difference within that rounding is the same vintage.
  tol <- \(k) if (k %in% c("PCE", "PCEC96")) 0.051 else 0.0005
  if (!is.na(run_t) && fred_t > run_t && any(map_lgl(cols, \(k) any(abs(ov[[paste0(k,".f")]]-ov[[paste0(k,".r")]]) > tol(k), na.rm=TRUE))))
    message("WARNING: ", label, " run ", run$id, " (retrieved ", run$manifest$retrieved_utc, ") is OLDER than ", fred_zip,
            " and differs from it; the older run's values are used. Pass a newer --", tolower(label), "-run-id if that is wrong.")
}
vintage_check(cpi_run, cpi_bls, "CPI")
m <- splice(m, cpi_bls, paste0("CPI splice (run ", cpi_run$id, ", ", cpi_run$source, ") over ", fred_zip))
# PCE: BEA NIPA series by table and code (the same series FRED republishes). Levels in $ millions become FRED's $ billions.
pce_run <- upstream_run("pce", getarg("--pce-run-id"))
pce_raw_path <- verified_file(pce_run, "pce_tables.csv.gz")
pce_tables <- read_csv(pce_raw_path, show_col_types = FALSE)
pce_map <- tribble(~TableId, ~SeriesCode, ~fred, ~scale,
  "U20404", "DPCERG", "PCEPI", 1, "U20404", "DPCCRG", "PCEPILFE", 1, "U20405", "DPCERC", "PCE", 1e-3, "T20806", "DPCERX", "PCEC96", 1e-3)
pce_bea <- pce_tables |> inner_join(pce_map, by = c("TableId", "SeriesCode")) |> distinct(date, fred, .keep_all = TRUE) |>
  transmute(date = as.Date(date), fred, value = Value * scale) |> pivot_wider(names_from = fred, values_from = value) |> arrange(date)
stopifnot(all(pce_map$fred %in% names(pce_bea)))
vintage_check(pce_run, pce_bea, "PCE")
m <- splice(m, pce_bea, paste0("PCE splice (run ", pce_run$id, ", ", pce_run$source, ")"))
stopifnot(!anyDuplicated(m$date), all(diff(year(m$date)*12+month(m$date))==1))
# ECI: FRED ECIWAG is BLS CIS2020000000000I. The run dates a quarter by its last month; FRED by its first.
eci_run <- upstream_run("eci", getarg("--eci-run-id"))
eci_bls <- read_csv(verified_file(eci_run, "series_long.csv"), col_types = cols(.default = "c"), progress = FALSE) |>
  filter(series_id == "CIS2020000000000I", grepl("^Q0[1-4]$", period)) |>
  transmute(date = floor_date(as.Date(date), "quarter"), ECIWAG = as.numeric(value)) |> arrange(date)
q <- splice(q, eci_bls, paste0("ECI splice (run ", eci_run$id, ", ", eci_run$source, ")"), by = "quarter")
rehearsal <- "--rehearsal" %in% args || any(map_lgl(list(cpi_run, pce_run, eci_run), \(r) isTRUE(r$manifest$rehearsal)))
last_month <- function(x, d=m$date) format(max(d[!is.na(x)]), "%Y-%m")
registry <- load_registry(getwd(),"inflation")
run_id <- new_id("run")
build_id <- new_id("build")
# Build into a hidden staging directory and rename it into place only after every check has passed: a failed build leaves no
# build-* directory behind (the editor would count a newer broken build as "newer data failed validation" and refuse to refresh questions).
final_out <- file.path(root,"work/builds",build_id)
out <- file.path(root,"work/builds",paste0(".staging-",build_id))
create_immutable_dir(out)
# (Top-level on.exit() never runs in Rscript; an error handler does. The staging name is never scanned by the editor either way.)
options(error=function() { if (dir.exists(out)) unlink(out, recursive=TRUE); quit(status=1, save="no") })
results <- list()
stamp <- format(Sys.time(),"%Y-%m-%dT%H:%M:%SZ",tz="UTC")
emit <- function(key,type,subtitle,caption,data,date,fields) {
  id <- paste0("inflation-",key)
  path <- file.path(out,"charts",id)
  dir.create(path,recursive=TRUE)
  spec <- c(list(schema=1L,id=id,type=type,title=registry[[id]]$title_neutral,
                 subtitle=subtitle,caption=caption),fields)
  write_json_pretty(spec,file.path(path,"spec.json"))
  write_csv(data,file.path(path,"data.csv"))
  write_json_pretty(list(id=id,latest_observation=date),file.path(path,"metadata.json"))
  results[[id]] <<- list(status="built",summary=list(latest_observation=as.character(date)))
}
pct <- function(x,k) 100*(x/lag(x,k)-1)
# Quarterly frame: a quarter's average exists only when all three months do (n()==3 and no NA), so a spliced CPI month adds a CPI
# quarter only when the quarter completes. inflation-policy also needs FEDFUNDS, UNRATE and NROU for that quarter (drop_na), so it
# extends only when the FRED inputs catch up; CPI alone cannot move it.
quarterly <- m |> group_by(date=floor_date(date,"quarter")) |>
  summarise(across(c(UNRATE,FEDFUNDS,PCEPILFE,PCEPI,CPIAUCSL,CPILFESL,PCE,PCEC96),
                   ~ if(n()==3) mean(.x) else NA_real_),.groups="drop") |>
  left_join(q,by="date")
sep_file <- newest_input("^fred-extra-[0-9]{8}-FEDTARMDLR\\.csv$")
sep_q <- read_input(sep_file) |>
  transmute(date = floor_date(as.Date(observation_date), "quarter"),
            rstar_sep = as.numeric(FEDTARMDLR) - 2) |>
  filter(!is.na(rstar_sep)) |>
  group_by(date) |>
  summarise(rstar_sep = last(rstar_sep), .groups = "drop")
policy <- quarterly |> arrange(date) |> transmute(date, actual = FEDFUNDS,
  actual_lag1 = lag(FEDFUNDS, 1),
  gap = NROU - UNRATE,
  gap_chg4 = (NROU - UNRATE) - lag(NROU - UNRATE, 4),
  core_pce = pct(PCEPILFE, 4), headline_pce = pct(PCEPI, 4),
  core_cpi = pct(CPILFESL, 4), headline_cpi = pct(CPIAUCSL, 4)) |>
  left_join(sep_q, by = "date") |>
  arrange(date) |>
  fill(rstar_sep, .direction = "down") |>
  filter(date >= as.Date("2012-01-01")) |>
  drop_na()
emit("policy","taylor_rule","Quarterly effective and rule-implied federal funds rates, percent.",
     "Federal Reserve Board, CBO, BEA, and BLS via FRED. Neutral real rate defaults to the FOMC SEP longer-run federal funds median (FEDTARMDLR) minus 2%, starting in 2012 (2020 Q1 carries forward 2019 Q4). Assumes 2.3% CPI equals 2% PCE. Mike Konczal.",policy,max(policy$date),
     list(data=policy,
          windows=list(list(id="2019",label="Since 2019",start="2019-01-01"),
                       list(id="2012",label="Since 2012",start="2012-01-01")),
          default_window="2019"))
line <- function(id,data,labels,sub,cap,suffix="%",extra=list()) {
  data <- filter(data,date>=as.Date("2000-01-01")) |> drop_na()
  series <- map(seq_along(labels),function(i) list(key=names(data)[i+1],label=labels[i],
                     color=c("#205871","#aa4938","#727132")[i]))
  emit(id,"line",sub,cap,data,max(data$date),c(list(series=series,data=data,y=list(decimals=1,suffix=suffix)),extra))
}
spending <- quarterly |> transmute(date,across(c(PCE,PCEC96,PCEPI),~100*log(.x/lag(.x,4))))
stopifnot(max(abs(with(spending,PCE-PCEC96-PCEPI)),na.rm=TRUE)<0.1)
line("spending",spending,c("Nominal PCE","Real PCE","PCE prices"),"Four-quarter change, log points.",
     "BEA via FRED, seasonally adjusted. Mike Konczal.", " log pts")
wages <- quarterly |> transmute(date,wage=pct(ECIWAG,4), benchmark=2+100*((OPHNFB/lag(OPHNFB,40))^(1/10)-1))
line("wages",wages,c("Private wages","2% + productivity trend"),"Four-quarter wage growth and trend-based benchmark, percent. Shading shows whether wages are above or below benchmark.",
     "BLS via FRED, seasonally adjusted. Productivity trend spans ten years. Mike Konczal.",
     extra=list(difference_fill=list(opacity=0.14)))
table_chart <- function(key,data,date,labels,sub,cap) {
  columns <- map2(names(data)[-1],labels,~list(key=.x,label=.y,decimals=2))
  emit(key,"table",sub,cap,data,date,list(row_key=names(data)[1],row_header=names(data)[1],columns=columns,rows=data))
}
pce_build <- upstream_build("pce", getarg("--pce-build-id"))
contrib_path <- verified_build_file(pce_build, "contribution_table.csv")
contrib_raw <- read_csv(contrib_path, show_col_types=FALSE)
contrib_month <- unique(contrib_raw$latest_month)
stopifnot(length(contrib_month)==1L, identical(contrib_month, pce_build$manifest$reference_month))
rehearsal <- rehearsal || isTRUE(pce_build$manifest$rehearsal)   # a rehearsal PCE build never feeds a publishable build
contrib <- contrib_raw |>
  select(Category=row,past_1_month,past_3_months,past_6_months,past_12_months) |> mutate(across(-Category,~100*.x))
table_chart("contributions",contrib,paste0(contrib_month,"-01"),c("1 month","3 months","6 months","12 months"),
 "Annualized contributions to PCE inflation, percentage points. Total row in percent.",
 "BEA, seasonally adjusted. Contributions use lagged expenditure shares and may not sum to total. Mike Konczal.")
cle_file <- newest_input("^cleveland-[0-9]{8}\\.csv$")
cle <- read_input(cle_file) |> rename(date=observation_date)
annual <- function(x) 100*expm1(zoo::rollapplyr(log1p(x/100),12,mean,fill=NA))
# Independent 12-month values for the seven original measures, every month: the cross-check below compares each table row against these.
measures <- m |> left_join(cle,by="date") |> transmute(date,
 'Headline PCE'=pct(PCEPI,12),'Core PCE'=pct(PCEPILFE,12),'Dallas trimmed-mean PCE'=PCETRIM12M159SFRBDAL,
 'Headline CPI'=pct(CPIAUCSL,12),'Core CPI'=pct(CPILFESL,12),
 'Cleveland median CPI'=annual(MEDCPIM158SFRBCLE),'Cleveland trimmed-mean CPI'=annual(TRMMEANCPIM158SFRBCLE))
# Interactive table: 1, 3, 6 and 12-month changes, each annualized (the 12-month is the plain 12-month change), plus the monthly history
# that the chart behind each row draws. Index levels compound as (x_t / x_{t-k})^(12/k) - 1. The Cleveland and Atlanta Feds publish one-month
# annualized rates, so k of them are geometrically averaged. Six measures come from the thirteen in "Cherry-picking the wrong inflation"
# (Datawrapper aLaNO): the seven above plus the GDP deflator, non-housing core PCE services, SF Fed cyclical core PCE, NY Fed MCT and the two
# Atlanta Fed sticky-price CPIs. The Dallas, SF Fed and NY Fed series are published as one rate each, so only the 12-month column is filled.
#
# MIXED-VINTAGE RULE (also written to the build manifest as measures_vintage_rule): each row reports ITS OWN latest month, the newest month
# with a 12-month value for that measure, not the newest month all measures share. On CPI day the CPI rows show the new month while the
# PCE rows stay at the latest PCE month. Every row carries `as_of`; rows behind the table's newest month get a history note naming their month.
# The table's date (ref_date) is the newest row month. Every input is trimmed to the last month of the spliced monthly frame.
table_end <- max(m$date)
windows <- c(1,3,6,12)
from_level <- function(x,k) 100*((x/lag(x,k))^(12/k)-1)
from_rates <- function(r,k) 100*expm1(zoo::rollapplyr(log1p(r/100),k,mean,fill=NA))
fred_extra <- function(id) read_input(newest_input(paste0("^fred-extra-[0-9]{8}-",id,"\\.csv$"))) |> rename(date=observation_date)
# GDP deflator is quarterly: place each quarter at its last month and annualize over 1, 2 and 4 quarters (the 3, 6 and 12-month columns).
gdp <- fred_extra("GDPDEF") |> transmute(date=date %m+% months(2),
  q3=100*((GDPDEF/lag(GDPDEF,1))^4-1), q6=100*((GDPDEF/lag(GDPDEF,2))^2-1), q12=100*(GDPDEF/lag(GDPDEF,4)-1))
# SF Fed publishes the cyclical component's 12-month rate ("2026m9"); NY Fed MCT is the point estimate (4th column of the sheet, the middle of its 68% band).
sf <- read_input(newest_input("^sffed-cyclical-core-pce-[0-9]{8}\\.csv$")) |>
  transmute(date=as.Date(paste0(sub("m.*","",trimws(`Year-month`)),"-",sprintf("%02d",as.integer(sub(".*m","",`Year-month`))),"-01")),sf=`Cyclical inflation`)
mct <- read_csv(file.path(inputs,newest_input("^nyfed-mct-[0-9]{8}\\.csv$")),skip=4,col_names=FALSE,show_col_types=FALSE) |>
  transmute(date=as.Date(X2),mct=as.numeric(X4)) |> drop_na()
mc <- m |> left_join(cle,by="date") |> filter(date<=table_end) |>
  left_join(gdp,by="date") |> left_join(sf,by="date") |> left_join(mct,by="date") |>
  left_join(fred_extra("IA001260M"),by="date") |> left_join(fred_extra("STICKCPIM159SFRBATL"),by="date") |> left_join(fred_extra("CORESTICKM159SFRBATL"),by="date")
only12 <- function(x) function(k) if(k==12) x else rep(NA_real_,nrow(mc))
hist_src <- list(
 'Headline PCE'=function(k) from_level(mc$PCEPI,k), 'Core PCE'=function(k) from_level(mc$PCEPILFE,k),
 'Headline CPI'=function(k) from_level(mc$CPIAUCSL,k), 'Core CPI'=function(k) from_level(mc$CPILFESL,k),
 'Non-housing core PCE services'=function(k) from_level(mc$IA001260M,k),
 'Cleveland median CPI'=function(k) from_rates(mc$MEDCPIM158SFRBCLE,k),
 'Dallas trimmed-mean PCE'=only12(mc$PCETRIM12M159SFRBDAL),
 'Cleveland trimmed-mean CPI'=function(k) from_rates(mc$TRMMEANCPIM158SFRBCLE,k),
 'Implicit GDP price deflator'=function(k) switch(as.character(k),"1"=rep(NA_real_,nrow(mc)),"3"=mc$q3,"6"=mc$q6,"12"=mc$q12),
 'SF Fed cyclical core PCE'=only12(mc$sf),
 'NY Fed multivariate core trend PCE'=only12(mc$mct),
 'Atlanta sticky-price CPI'=function(k) from_rates(mc$STICKCPIM159SFRBATL,k),
 'Atlanta core sticky-price CPI'=function(k) from_rates(mc$CORESTICKM159SFRBATL,k))
# Rows on when the table loads; the rest sit in the Measures menu (Mike, 2026-11-30).
shown <- c('Headline PCE','Core PCE','Headline CPI','Core CPI','Non-housing core PCE services','Cleveland median CPI','Dallas trimmed-mean PCE')
stopifnot(setequal(names(hist_src)[names(hist_src) %in% names(measures)],setdiff(names(measures),"date")), all(shown %in% names(hist_src)))
row_as_of <- map(hist_src, function(f) { ok <- !is.na(f(12)); if (any(ok)) max(mc$date[ok]) else as.Date(NA) })
if (any(map_lgl(row_as_of, is.na))) stop("No 12-month value for: ", paste(names(row_as_of)[map_lgl(row_as_of,is.na)], collapse=", "))
ref_date <- max(do.call(c, row_as_of))
month_label <- function(d) format(d, "%B %Y")
since <- mc$date>=as.Date("2015-01-01")
# The 2% line is the Fed's PCE inflation goal. It stays on the three PCE rows the table started with and is not drawn for any added measure (Mike, 2026-11-30).
pce_based <- c('Headline PCE','Core PCE','Dallas trimmed-mean PCE')
history <- list(dates=format(mc$date[since]),windows=windows,
  series=map(hist_src,function(f) setNames(map(windows,function(k) round(f(k)[since],3)),windows)),
  ref=setNames(as.list(rep(2,length(pce_based))),pce_based),
  bridge=list('Implicit GDP price deflator'),    # quarterly: draw a line between quarter-end points
  notes=list(
   'Dallas trimmed-mean PCE'="The Dallas Fed publishes the 12-month rate only.",
   'SF Fed cyclical core PCE'="The SF Fed publishes the 12-month rate only.",
   'NY Fed multivariate core trend PCE'="The NY Fed publishes one trend estimate, shown in the 12-month column.",
   'Implicit GDP price deflator'="Quarterly, so there is no 1-month column. The 3 and 6-month columns annualize one and two quarters."))
for (nm in names(row_as_of)) if (row_as_of[[nm]] < ref_date)
  history$notes[[nm]] <- trimws(paste(history$notes[[nm]] %||% "", paste0("Latest data: ", month_label(row_as_of[[nm]]), ".")))
tab <- imap_dfr(hist_src,function(f,nm) {
  v <- map_dbl(windows,~f(.x)[mc$date==row_as_of[[nm]]]); names(v) <- paste0("m",windows); as_tibble_row(c(Measure=nm,as.list(v))) }) |>
  mutate(across(-Measure,as.numeric),show=Measure %in% shown,as_of=format(do.call(c,row_as_of[Measure])))
orig <- intersect(names(hist_src),names(measures))
stopifnot(map_lgl(orig, \(nm) abs(tab$m12[tab$Measure==nm]-measures[[nm]][measures$date==row_as_of[[nm]]])<1e-9))
emit("measures","table","Percent change over the past 1, 3, 6 and 12 months, annualized. Each row shows its own latest month.",
 "BEA, BLS and the Federal Reserve Banks of Atlanta, Cleveland, Dallas, New York and San Francisco. Mike Konczal.",tab,ref_date,
 list(row_key="Measure",row_header="Measure",
      columns=map(windows,~list(key=paste0("m",.x),label=paste(.x,if(.x==1)"month" else "months"),decimals=2,window=.x)),
      rows=tab,history=history))
# inflation-distribution was a PNG copied from the median_pce_inflation project (May 2026). It is held: no question page uses it (both
# embed the live inflation-distribution Lab piece), and a live version needs a renderer chart type sized by expenditure weight.
results[["inflation-distribution"]] <- list(status="held", reason=registry[["inflation-distribution"]]$hold_reason)
# Inflation breadth over time: share of CPI and PCE categories rising above or below 3%
# over the past 1, 3, 6, and 12 months (annualized for 1/3/6M), unweighted and spending-weighted.
# Uses the hash-verified schema-2 distribution artifact and mirrors InflationMath in piece.js:
# base-period weights at t-k+weight_offset (falling back to latest earlier weighted month),
# CPI SA for 1/3/6M with NSA fallback and NSA for 12M, PCE published BEA indexes, 90% coverage floor.
dist_dir <- "content/lab/inflation-distribution/data"
dist_json_path <- file.path(dist_dir, "distribution.json")
dist_meta <- jsonlite::fromJSON(file.path(dist_dir, "metadata.json"))
stopifnot(identical(sha256_file(dist_json_path), dist_meta$distribution_sha256))
dist_art <- jsonlite::fromJSON(dist_json_path, simplifyVector = TRUE)
compute_breadth <- function(m, threshold = 0.03) {
  months <- m$months
  n_m <- length(months)
  leaves <- m$items[m$items$kind != "headline", , drop = FALSE]
  n_i <- nrow(leaves)
  to_num <- function(x) { if (is.null(x)) rep(NA_real_, n_m) else as.numeric(x) }
  adj <- matrix(NA_real_, nrow = n_i, ncol = n_m)
  unadj <- matrix(NA_real_, nrow = n_i, ncol = n_m)
  wt <- matrix(NA_real_, nrow = n_i, ncol = n_m)
  for (i in seq_len(n_i)) {
    a_id <- leaves$adjusted[i]; u_id <- leaves$unadjusted[i]; id <- leaves$id[i]
    if (!is.na(a_id) && nzchar(a_id)) adj[i, ] <- to_num(m$index[[a_id]])
    if (!is.na(u_id) && nzchar(u_id)) unadj[i, ] <- to_num(m$index[[u_id]])
    wt[i, ] <- to_num(m$weights[[id]])
  }
  wt_tot <- as.numeric(m$weight_total)
  ks <- c(1L, 3L, 6L, 12L)
  pos_seq <- seq.int(13L, n_m)
  out <- tibble(date = as.Date(paste0(months[pos_seq], "-01")))
  for (k in ks) {
    ua <- ub <- wa <- wb <- rep(NA_real_, length(pos_seq))
    for (idx in seq_along(pos_seq)) {
      pos <- pos_seq[idx]; bp <- pos - k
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
      if (sum_base / base_total < 0.90) next
      rates <- (num[elig] / den[elig])^(12 / k) - 1
      w_norm <- w0[elig] / sum_base
      above <- rates > threshold
      below <- rates < threshold
      ua[idx] <- round(100 * mean(above), 1)
      ub[idx] <- round(100 * mean(below), 1)
      wa[idx] <- round(100 * sum(w_norm[above]), 1)
      wb[idx] <- round(100 * sum(w_norm[below]), 1)
    }
    out[[paste0("ua", k)]] <- ua; out[[paste0("ub", k)]] <- ub
    out[[paste0("wa", k)]] <- wa; out[[paste0("wb", k)]] <- wb
  }
  out
}
pack_breadth_raw <- function(m) {
  leaves <- m$items[m$items$kind != "headline", , drop = FALSE]
  n_i <- nrow(leaves); n_m <- length(m$months)
  to_vec <- function(x, digits) {
    if (is.null(x)) return(NULL)
    v <- as.numeric(x)
    round(v, digits)
  }
  a_list <- vector("list", n_i)
  u_list <- if (identical(m$series_rule, "single")) NULL else vector("list", n_i)
  w_list <- vector("list", n_i)
  for (i in seq_len(n_i)) {
    a_id <- leaves$adjusted[i]; u_id <- leaves$unadjusted[i]; id <- leaves$id[i]
    a_list[[i]] <- if (!is.na(a_id) && nzchar(a_id)) to_vec(m$index[[a_id]], 3) else NULL
    if (!is.null(u_list)) u_list[[i]] <- if (!is.na(u_id) && nzchar(u_id)) to_vec(m$index[[u_id]], 3) else NULL
    w_list[[i]] <- to_vec(m$weights[[id]], 5)
  }
  list(months = m$months, rule = m$series_rule, woff = as.integer(m$weight_offset),
       wtot = round(as.numeric(m$weight_total), 4), a = a_list, u = u_list, w = w_list)
}
breadth_cpi <- compute_breadth(dist_art$measures$CPI, 0.03)
breadth_pce <- compute_breadth(dist_art$measures$PCE, 0.03)
breadth_csv <- bind_rows(mutate(breadth_cpi, basket = "CPI", .before = 1),
                         mutate(breadth_pce, basket = "PCE", .before = 1))
breadth_latest <- max(max(breadth_cpi$date), max(breadth_pce$date))
emit("breadth", "inflation_breadth",
     "Share of CPI categories rising above 3% over the past 1, 3, 6, and 12 months (annualized), unweighted.",
     "BLS, CPI-U (182 categories), seasonally adjusted for 1–6M where available, unadjusted for 12M. Gaps mark months below 90% coverage. Mike Konczal.",
     breadth_csv, breadth_latest,
     list(
       threshold = 3,
       default_basket = "cpi",
       default_side = "above",
       default_weighting = "unweighted",
       default_series = list("m3"),
       baskets = list(
         cpi = list(
           label = "CPI",
           noun = "CPI categories",
           weight_noun = "CPI spending weight",
           caption = "BLS, CPI-U (182 categories), seasonally adjusted for 1–6M where available, unadjusted for 12M. Gaps mark months below 90% coverage. Mike Konczal.",
           windows = list(
             list(id = "2y", label = "Past 2 years", months = 24L),
             list(id = "5y", label = "Past 5 years", months = 60L),
             list(id = "10y", label = "Past 10 years", months = 120L),
             list(id = "max", label = "Max (2012)", start = NULL)
           ),
           default_window = "max",
           raw = pack_breadth_raw(dist_art$measures$CPI)
         ),
         pce = list(
           label = "PCE",
           noun = "PCE categories",
           weight_noun = "PCE spending weight",
           caption = "BEA, 177 PCE components. Gaps mark months below 90% coverage. Mike Konczal.",
           windows = list(
             list(id = "2y", label = "Past 2 years", months = 24L),
             list(id = "5y", label = "Past 5 years", months = 60L),
             list(id = "10y", label = "Past 10 years", months = 120L),
             list(id = "max", label = "Max (1977)", start = NULL)
           ),
           default_window = "10y",
           raw = pack_breadth_raw(dist_art$measures$PCE)
         )
       )
     ))
# Core CPI vs. core PCE divergence: 12-month rates, long-run spread (CPI - PCE),
# market-based core PCE, and computer software & accessories (AI proxy) from the
# canonical PCE run + spliced CPILFESL. The CPI line runs to the newest CPI month; core PCE, market-based core PCE and the spread run to the
# PCE run's last month (spread is NA where either side is missing).
pce_div <- pce_tables |>
  filter(TableId == "U20404",
         SeriesCode %in% c("DPCCRG", "DPCXRG", "DCPSRG"),
         MetricName == "Fisher Price Index") |>
  select(date, SeriesCode, Value) |>
  pivot_wider(names_from = SeriesCode, values_from = Value) |>
  arrange(date) |>
  transmute(
    date,
    core_pce = round(pct(DPCCRG, 12), 2),
    mkt_core_pce = round(pct(DPCXRG, 12), 2),
    software_pce = round(pct(DCPSRG, 12), 2)
  )
cpi_div <- m |>
  arrange(date) |>
  transmute(date, core_cpi = round(pct(CPILFESL, 12), 2))
cpi_pce_gap <- full_join(pce_div, cpi_div, by = "date") |>
  arrange(date) |>
  mutate(spread = round(core_cpi - core_pce, 2)) |>
  filter(date >= as.Date("1960-01-01"))
avg_spread_11_19 <- round(mean(
  cpi_pce_gap$spread[cpi_pce_gap$date >= as.Date("2011-01-01") &
                     cpi_pce_gap$date <= as.Date("2019-12-01")],
  na.rm = TRUE
), 2)
emit("cpi-pce-gap", "line",
     "Twelve-month percent change in core CPI, core PCE, and market-based core PCE.",
     "BEA (U20404) and BLS (CPI-U), seasonally adjusted. October 2025 CPI omitted. Mike Konczal.",
     cpi_pce_gap, max(cpi_pce_gap$date[!is.na(cpi_pce_gap$core_pce) | !is.na(cpi_pce_gap$core_cpi)]),
     list(
       data = cpi_pce_gap,
       show_latest = TRUE,
       y = list(suffix = "%", decimals = 1L),
       series = list(
         list(key = "core_pce", label = "Core PCE", color = "#0f5c66"),
         list(key = "core_cpi", label = "Core CPI", color = "#d55e00"),
         list(key = "mkt_core_pce", label = "Market-based core PCE", color = "#e0a81e")
       ),
       windows = list(
         list(id = "2019", label = "Since 2019", start = "2019-01-01"),
         list(id = "2010", label = "Since 2010", start = "2010-01-01"),
         list(id = "1988", label = "Since 1988", start = "1988-01-01")
       ),
       default_window = "2019",
       ref_lines = list(list(value = 2, label = "2% Fed target", color = "#8b95a0")),
       views = list(
         list(
           label = "Core CPI vs. PCE",
           subtitle = "Twelve-month percent change in core CPI, core PCE, and market-based core PCE.",
           y = list(suffix = "%", decimals = 1L),
           windows = list(
             list(id = "2019", label = "Since 2019", start = "2019-01-01"),
             list(id = "2010", label = "Since 2010", start = "2010-01-01"),
             list(id = "1988", label = "Since 1988", start = "1988-01-01")
           ),
           default_window = "2019",
           ref_lines = list(list(value = 2, label = "2% Fed target", color = "#8b95a0")),
           series = list(
             list(key = "core_pce", label = "Core PCE", color = "#0f5c66"),
             list(key = "core_cpi", label = "Core CPI", color = "#d55e00"),
             list(key = "mkt_core_pce", label = "Market-based core PCE", color = "#e0a81e")
           )
         ),
         list(
           label = "CPI − PCE spread",
           subtitle = "Core CPI minus core PCE 12-month inflation rate, percentage points.",
           y = list(suffix = " pp", decimals = 2L, signed = TRUE),
           windows = list(
             list(id = "2010", label = "Since 2010", start = "2010-01-01"),
             list(id = "1960", label = "Since 1960", start = "1960-01-01")
           ),
           default_window = "2010",
           ref_lines = list(
             list(value = 0, label = "", color = "#16191d", solid = TRUE),
             list(value = avg_spread_11_19, label = paste0("2011–19 avg (+", avg_spread_11_19, " pp)"), color = "#8b95a0")
           ),
           series = list(
             list(key = "spread", label = "Core CPI minus core PCE", color = "#0f5c66")
           )
         ),
         list(
           label = "Software & AI spike",
           subtitle = "Twelve-month percent change in PCE computer software and accessories prices.",
           y = list(suffix = "%", decimals = 1L, signed = TRUE),
           windows = list(
             list(id = "2019", label = "Since 2019", start = "2019-01-01"),
             list(id = "2010", label = "Since 2010", start = "2010-01-01")
           ),
           default_window = "2019",
           ref_lines = list(list(value = 0, label = "", color = "#16191d", solid = TRUE)),
           series = list(
             list(key = "software_pce", label = "Computer software & accessories (PCE)", color = "#0f5c66")
           )
         )
       )
     ))
# ---- Manifests: reference month and retrieval time come from the inputs actually used ------------------------------------------
# reference_month = the newest month among the monthly headline series (CPI from the run, PCE price index from FRED/the PCE run): the
# month that triggered this build. Each input's own latest month is listed under `vintages`, so mixed vintages are explicit.
# retrieved_utc = the newest retrieval time among the upstream runs and the FRED zip (its name carries the download time).
vintages <- list(
  cpi = list(run_id=cpi_run$id, source=cpi_run$source, reference_month=cpi_run$manifest$reference_month, latest_month=last_month(m$CPIAUCSL),
             retrieved_utc=cpi_run$manifest$retrieved_utc, rehearsal=isTRUE(cpi_run$manifest$rehearsal)),
  pce = list(run_id=pce_run$id, source=pce_run$source, reference_month=pce_run$manifest$reference_month,
             latest_month=format(max(pce_div$date[!is.na(pce_div$core_pce)]),"%Y-%m"), retrieved_utc=pce_run$manifest$retrieved_utc,
             rehearsal=isTRUE(pce_run$manifest$rehearsal)),
  eci = list(run_id=eci_run$id, source=eci_run$source, reference_month=eci_run$manifest$reference_month,
             latest_quarter_start=format(max(eci_bls$date),"%Y-%m"), retrieved_utc=eci_run$manifest$retrieved_utc,
             rehearsal=isTRUE(eci_run$manifest$rehearsal)),
  fred = list(file=fred_zip, latest_month_fedfunds=last_month(m$FEDFUNDS), latest_month_unrate=last_month(m$UNRATE)),
  sep_rstar = list(file=sep_file, latest_quarter=format(max(sep_q$date), "%Y-%m")),
  cleveland = list(file=cle_file, latest_month=last_month(cle$MEDCPIM158SFRBCLE, cle$date)),
  contributions = list(pce_build_id=pce_build$id, source=pce_build$source, file="contribution_table.csv", latest_month=contrib_month,
                       sha256=sha256_file(contrib_path)),
  distribution_lab = list(file=dist_json_path, sha256=dist_meta$distribution_sha256),
  measures_as_of = lapply(row_as_of, \(d) format(d,"%Y-%m")))
reference_month <- max(vintages$cpi$latest_month, last_month(m$PCEPI))
fred_time <- format(as.POSIXct(stamp_of(fred_zip,"^fred-([0-9]{8}T[0-9]{4})Z\\.zip$"), format="%Y%m%dT%H%M", tz="UTC"), "%Y-%m-%dT%H:%M:%SZ")
retrieved <- max(fred_time, cpi_run$manifest$retrieved_utc, pce_run$manifest$retrieved_utc, eci_run$manifest$retrieved_utc)
vintage_rule <- paste("Each input is its newest saved vintage. CPI, PCE and ECI come from their canonical runs (the run wins wherever it",
  "covers a period); FRED supplies the other series.",
  "inflation-measures: each row reports its own latest month (as_of), so CPI rows can lead PCE rows.",
  "inflation-cpi-pce-gap: core CPI runs to the CPI run's last month; core PCE and the spread to the PCE run's last month.",
  "inflation-policy: a quarter appears only when every input has all three of its months.")
run <- file.path(root,"data/runs",run_id)
create_immutable_dir(run)
files <- list.files(inputs,full.names=TRUE)
upstream_sha <- list(cpi=sha256_file(file.path(cpi_run$dir,"cpi_weighted.csv.gz")), pce=sha256_file(pce_raw_path),
                     eci=sha256_file(file.path(eci_run$dir,"series_long.csv")))
write_json_pretty(list(status="complete",reference_month=reference_month,retrieved_utc=retrieved,rehearsal=rehearsal,vintages=vintages,
  upstream_sha256=upstream_sha,inputs_sha256=as.list(setNames(vapply(files,sha256_file,""),basename(files)))),file.path(run,"manifest.json"))
stopifnot(setequal(names(results),names(registry)))
write_json_pretty(list(build_id=build_id,run_id=run_id,reference_month=reference_month,built_at=stamp,
 retrieved_utc=retrieved,run_status="complete",rehearsal=rehearsal,vintages=vintages,vintage_rule=vintage_rule,results=results),file.path(out,"manifest.json"))
files <- list.files(out,recursive=TRUE)
writeLines(paste(vapply(file.path(out,files),sha256_file,""),files),file.path(out,"SHA256SUMS"))
if (!file.rename(out, final_out)) stop("Could not move the finished build into place: ", final_out)
# latest.txt names the newest releasable build: written atomically, only for a real (non-rehearsal) build that finished.
if (!rehearsal) { lt <- file.path(root,"work/latest.txt"); writeLines(paste0("run=",run_id," build=",build_id," ref=",reference_month), paste0(lt,".tmp"))
  stopifnot(file.rename(paste0(lt,".tmp"), lt)) }
print(tail(policy,1)); print(tail(drop_na(wages),1)); print(tail(drop_na(spending),1)); print(tab)
cat("\nRun:", run_id, "\nBuild:", build_id, if (rehearsal) "[REHEARSAL]", "\nReference month:", reference_month,
    "| CPI through", vintages$cpi$latest_month, "| PCE through", vintages$pce$latest_month, "\n")
