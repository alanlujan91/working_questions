---
title: Can We See the Effects of AI?
answer: Aggregate employment has barely moved around major AI launches, while young college graduates face a tougher market whose timing predates generative AI.
---
For now, we can't see a large aggregate effect of AI. Look below to see prime-age (25-54) employment and participation rates alongside major releases of ChatGPT and Claude, and you will see no discernible effect.

{{chart aieffects/aieffects-model-releases}}

However, slicing more narrowly, we can start to see some things in the labor market. Using GitHub Copilot AI adoption as an instrument, [Raymond and Dillon (2026)](https://www.lindseyrraymond.com/assets/LaborDemand_6Nov2026.pdf) find AI usage reduces the hiring of entry-level coders, though they do not find an overall lower level of technical headcount, implying a shift towards experience and broader responsibilities.

We won't do anything that pyrotechnic here, but here are some things I'm watching.

## Are AI-exposed occupations losing jobs?

Let's put this up top because I'll be referencing it. Using trailing 12-month averages from IPUMS CPS microdata (so not seasonally adjusted and with a lag from jobs day), the interactive scatter below plots occupation-level employment growth against the Anthropic Economic Index [observed AI exposure score](https://huggingface.co/datasets/Anthropic/EconomicIndex/blob/main/robot_exposure/robot_exposure_occupations.csv). As opposed to other, more theoretical measures, this one uses O*NET tasks against observed Claude usage.

Click any occupation bubble or row to see which major group it belongs to and inspect its longer-term 12-month average employment level alongside its year-over-year growth rate.

{{embed lab/ai-occupations}}

An overall regression (weighted or not) finds no significant relationship. However, comparing occupations within the same major job category—that is, having major-occupation fixed effects—finds a statistically significant negative slope of -1.51 percentage points per 10 points of AI exposure from October 2025 to October 2026 (p < 0.001; -1.37, p = 0.03 for detailed occupations), and controlling for each occupation’s pre-2025 growth trend leaves the estimate unchanged (-1.57, p < 0.001). That within-group drop also holds when adding industry-sector controls, and it does not appear in a pre-ChatGPT placebo over December 2020 to November 2022 (-0.73, p = 0.29).

## Are young college graduates losing ground relative to the overall market?

{{chart ipums/ipums-young-unemployment-relative}}

If AI is making it harder to get a first job, young college graduates are one of the first places we’d see it. Historically young people's unemployment, like most categories, has a pretty consistent ratio with the overall unemployment rate. Yet there's a sharp split now. For graduates ages 22–27, the ratio climbed from 1.04 in September 2019 to 1.28 in September 2026, averaging the latest 12 observed months each time. For peers without a bachelor’s degree, it barely moved, from 1.65 to 1.67. The group with the higher unemployment rate and the group losing ground are different.

{{chart aieffects/aieffects-young-college-predicted}}

To get a sense of the numbers here, using pre-pandemic log-log relationships (1992–2019) to predict group unemployment from the overall rate makes the divergence concrete. For college graduates ages 22–27, the trailing 12-month unemployment rate stood at 5.6% through September 2026 against a predicted 3.4%, a gap of 2.3 percentage points that began opening up well before recent model releases. I first introduced this regression-miss approach for young college graduates on my Substack in [Young College Graduate Unemployment Is Worse Than the Slowdown Explains](https://newsletter.mikekonczal.com/p/young-college-graduate-unemployment) (January 2026).

{{chart aieffects/aieffects-unrate-misses}}

Most other demographic groups still track the overall unemployment rate closely, based on pre-pandemic log-log relationships trained on 1994–2019 BLS data. Over the six months through November 2026, workers ages 25 and older with at least a bachelor’s degree posted the largest positive miss, averaging 2.6% against a predicted 1.9% (+0.68 percentage points). Meanwhile, Black workers (-1.16 points), Hispanic workers (-0.76 points), and adults without a high school diploma (-1.16 points) had lower unemployment than historical patterns would predict.

{{chart aieffects/aieffects-age-misses}}

Breaking those residuals down by single-year age bands in IPUMS CPS microdata through September 2026 shows where the gap sits. The 3- and 6-month views adjust for seasonality with calendar-month fixed effects trained on 1992–2019; the 12-month view uses the unadjusted trailing 12-month average rate at the latest endpoint. Across all three windows, the miss spikes among the youngest college graduates: around age 22, college-educated unemployment ran 2.8 percentage points above projection over the past six months (and 3.4 points on the unadjusted 12-month average), compared with 0.4 points for high-school-plus peers without a bachelor’s degree.

One should notice from earlier graphics that the timing of when this was introduced doesn't fit AI exactly. It does have a closer fit with remote work. Remote work occupations, however, are closely tied to occupations with high exposure to AI. Exploring that more will be done in future updates to this question. Stay tuned!