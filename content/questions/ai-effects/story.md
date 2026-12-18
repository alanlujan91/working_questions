---
title: Can We See the Effects of AI?
answer: Aggregate employment has barely moved around major AI launches, while young college graduates face a tougher market whose timing predates generative AI.
---
For now, we can't see a large aggregate effect of AI. Look below to see prime-age (25-54) employment and participation rates alongside major releases of ChatGPT and Claude, and you will see no discernible effect.

{{chart aieffects/aieffects-model-releases}}

However, slicing more narrowly, we can start to see some things in the labor market. Using GitHub Copilot AI adoption as an instrument, [Raymond and Dillon (2026)](https://www.lindseyrraymond.com/assets/LaborDemand_6Nov2026.pdf) find AI usage reduces the hiring of entry-level coders, though they do not find an overall lower level of technical headcount, implying a shift towards experience and broader responsibilities.

We won't do anything that pyrotechnic here, but here are some things I'm watching.

## Are AI-exposed occupations losing jobs?

Let's put this up top because I'll be referencing it. Using trailing 12-month averages from IPUMS CPS microdata through October 2026 (not seasonally adjusted, and lagging jobs day), the interactive scatter plots occupation employment growth against a consensus 0–100 AI exposure index. Following the [Yale Budget Lab](https://budgetlab.yale.edu/) approach, the default metric takes the first principal component across four benchmarks—[Eloundou et al.](https://github.com/openai/GPTs-are-GPTs) (mean GPT β), [Felten et al.](https://github.com/AIOE-Data/AIOE) Language Modeling AIOE, [Microsoft Copilot](https://github.com/microsoft/working-with-ai) applicability, and Anthropic's [observed exposure](https://huggingface.co/datasets/Anthropic/EconomicIndex/blob/main/labor_market_impacts/job_exposure.csv)—so no single score carries all the weight. You can switch across all five metrics in the top dropdown, or color and filter by [OpenAI's four transition tiers](https://openai.com/signals/data-download/) to separate exposed jobs that could grow from those facing automation risk.

Click any occupation bubble or row to see its major group and inspect its 12-month average employment level alongside its year-over-year growth rate.

{{embed lab/ai-occupations}}

The takeaway from these regressions is simple: AI isn't causing broad job losses yet, only an early drag on routine roles within the same field, mostly office work, that depends on which score you use. An overall regression finds no negative relationship anywhere (+0.24 percentage points per standard deviation for minor groups, p = 0.67; +0.33 for detailed occupations, p = 0.64). Comparing occupations within the same major job category—major-group fixed effects—gives a negative slope on the consensus index of -2.26 percentage points per standard deviation for minor groups from October 2025 to October 2026 (p = 0.012, or -2.34, p = 0.020 controlling for pre-2025 growth), though it is statistically insignificant across detailed occupations (-2.17, p = 0.17) and shows a borderline negative slope in the 2020–22 pre-ChatGPT reopening window (-1.84, p = 0.068). That within-group signal is sharpest under Anthropic's observed usage metric (-2.14, p < 0.001 for minor groups; -2.50, p = 0.018 for detailed, with a clean -1.01, p = 0.32 placebo) and weakest under Eloundou, Copilot, and Felten (p = 0.08 to 0.90 with prior-trend controls); it also leans heavily on Office and Administrative Support, where desk-bound record clerks are shrinking while warehouse and delivery clerks grow. Splitting detailed occupations by OpenAI's transition tiers shows why raw exposure scores blur opposite forces: since November 2022, exposed occupations expected to grow with AI expanded 9.0%, compared with 2.0% for higher-automation-risk jobs, 2.1% for jobs likely to reorganize, and 4.1% for jobs facing less immediate change.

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