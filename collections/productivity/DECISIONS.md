# Productivity and Costs: decisions

Choices made when the collection was built (2026-12-13), and the ones most open to criticism.

## Data

- **BLS API, not the `pr` flat files.** The API serves every needed series with catalog titles, which confirmed each ID. The flat files would add the
  dollar levels of the nonfinancial corporate components (see the decomposition below) but need a contact-email User-Agent and are not needed.
- **Index levels, not BLS's rounded growth rates**, for every multi-quarter change. The one exception is the quarterly bars, which plot BLS's
  published annual-rate change so the headline matches the release. Four-quarter changes computed from the index match BLS's published year-over-year
  rates to one decimal (2026 Q3: productivity 2.4, unit labor costs 1.8).
- **Average hourly earnings** are averaged over the three months of each quarter, complete quarters only.

## Reference periods

- **Pre-pandemic trend: 2007 Q4 to 2019 Q4**, peak to peak of the last full business cycle (1.5 percent a year). A 2010s-only window would start in a
  recovery; a 2000 start would include the tail of the IT boom. The trend is anchored at 2019 Q4. The "gap above trend" is sensitive to this choice,
  and that is where criticism will land.
- **Eras** run fourth quarter to fourth quarter: 1948 to 1973, 1973 to 1995, 1995 to 2004, 2004 to 2019, plus two windows ending at the reference
  quarter: since 2019 Q4 and since 2022 Q4 (Mike, 2026-12-13: "2019 to now" and "2023 to now"; 2023 to now is read as growth from the end of 2022).
  Productivity fell during 2022, so the 2022 Q4 window partly measures a rebound. The briefing says so.

## Wage benchmark

- 2 percent plus productivity growth is the pay growth that holds unit labor costs at 2 percent. Two productivity rates are drawn, the 2007 to 2019
  trend and the pace since 2019 Q4, because the conclusion depends on which you believe.
- Not adjusted for the wedge between consumer and output prices or for each wage measure's own drift against PCE inflation, which is what Furman and
  Powell's table does. Their adjustment is a possible later refinement; the caption and text call the benchmark a rough guide.

## Unit labor costs and prices

- Modeled on Furman and Powell (PIIE, 2022): nonfarm business unit labor costs and the output price deflator, both 2019 Q4 = 100. Their GDI-adjusted
  "optimistic" series is not drawn.
- By construction, labor share = unit labor costs / output price, so the gap between the lines is the labor share's change. The tests check that the
  two routes agree.
- In the current vintage, prices passed unit labor costs in 2021 Q4. Furman and Powell's August 2022 piece, on the data then, had labor costs well
  ahead. Revisions changed the picture; the briefing describes the current data.

## Nonfinancial corporate price decomposition

- The API serves unit labor costs, unit nonlabor costs, unit profits and the price only as indexes (2017 = 100). Their dollar identity (price =
  ULC + unit nonlabor costs + unit profits) implies P = sL*ULC + sN*UNLC + sP*UP, with s the 2017 dollar shares. The shares are recovered by least
  squares through the origin over all quarters. On the first run: labor 0.586, nonlabor 0.285, profits 0.129, summing to 1.000, with the largest
  residual 0.0009 index points. The build stops if the residual exceeds 0.05 points or the shares miss 1 by more than 0.002.
- Contributions are accounting, not causation: profits are the residual. The briefing says so.

## Labor share

- The API serves only the index (2017 = 100). The percentage levels are in BLS's workbook, which the labor-share Lab piece imports. The chart
  caption states the base year, since the subtitle cannot carry a year under the chart-text check.

## Productivity and pay

- Three lines, 1973 Q4 = 100: productivity; hourly compensation over the output price deflator (computed); BLS real hourly compensation (consumer
  prices). Productivity minus the output-price line is the labor share's change; the gap between the two pay lines is the consumer/output price
  wedge. Compensation is an all-worker average including benefits, so this is not EPI's median-wage chart and shows a smaller gap than it.

## Known display limit

- The shared renderer draws each column one month wide, so quarterly bars are thin (as in ECI and GDP). Fixing it means an additive renderer option
  and a `rebuild-site`. Not done here.
