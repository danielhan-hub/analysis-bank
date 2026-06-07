| analysis_id | summary | chart_eligible |
|---|---|---|
| a_20260503_c2e602 | Per-combo NTB conversion table over {SP, Display, SUAS}, lift vs SP-only baseline | true |
| a_20260506_065c82 | Monthly cumulative SP ROAS for a fixed clicker cohort across the chart window | true |
| a_20260506_85b279 | Brand cohort opportunity composition: 5-cohort 100% stacked column with NTB pool highlighted | true |
| a_20260506_873149 | Ad-driven cohort cumulative brand repeat by NTX segment over 12 weeks at 2-week buckets | true |
| a_20260506_c0eb08 | Promotion-redeemer cohort cumulative brand repeat by 3-segment split over forward window | true |
| a_20260511_1c68bb | SP cumulative ROAS combo chart (cum sales/spend bars + cum ROAS line) by date bucket for a clicker cohort. Output: bucket × {sales,spend,cum_sales,cum_spend,cum_roas}. Swap cohort CTE, bucket cadence, or cohort window. | true |
| a_20260515_d6eb35 | Cross-campaign SKU overlap within an account: for target campaign(s), list every product they advertise that is ALSO currently advertised by other active SP/Display campaigns in the same account. Output is a product-level table with arrays of other_campaign_ids/names/types. Swap points: target campaign list, comparison account, country, display snapshot lookback, optional brand/category output filter — all preserve the same product-overlap inventory shape. | false |
| a_20260601_a647a8 | Two-bar LTS per-user-sales-lift comparison (initial window vs full LTS window, avg $/user) for an ad-attributed NTB cohort, with a lift ratio. Output is one wide row: cohort_label x {cohort_users, initial_window_sales_per_user, full_window_sales_per_user, lift_ratio}. Swap channel (SP/Display/any), comparison windows, sales grain (L1/brand/category), and country without breaking the chart or schema. | true |
