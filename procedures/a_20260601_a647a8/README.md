# a_20260601_a647a8 — LTS per-user sales lift (initial vs full window)

## Overview

For an ad-attributed **new-to-brand (NTB) cohort**, this procedure measures how
much the cohort's average per-user sales grows from the **initial window** right
after their first attributed purchase to the **full lifetime-sales (LTS)
window**. It returns ONE wide row: the cohort's average sales per user in each
window, the lift ratio between them, and the cohort size. The result feeds a
two-bar comparison chart with the lift ratio called out between the bars.

The canonical case: average L1 sales per user in the first 3 months after
acquisition vs. over the full trailing 12 months, for a Q1-2025 NTB
SP-attributed (FEATURED_PRODUCT) cohort.

## When to use (chart-pattern reuse)

The chart contract is a **vertical two-bar comparison** (x-axis = measurement
window {initial, full}; y-axis = average sales per user $), focal bar = the
full window, with the lift ratio annotated between the bars. The output table
schema is fixed at `cohort_label × {cohort_users, initial_window_sales_per_user,
full_window_sales_per_user, lift_ratio}` — a single wide row. Reuse this
procedure for any question whose answer takes that visual form — even if the
cohort source, the comparison windows, or the sales grain differ from the
canonical version. Four swap points keep chart.py and the output schema intact:

1. **Cohort-defining CTE / channel** — the canonical cohort is NTB
   SP-attributed users (`ad_group_type = 'FEATURED_PRODUCT'`). Pass
   `v_ad_group_type = 'display'` to study the NTB Display cohort, or `''` to
   study all-NTB (SP + Display) acquired users. The downstream per-user-sales
   pipeline and the two-bar output schema are unchanged — only the universe of
   users feeding `user_sales` shifts. (For a non-attribution cohort — e.g.,
   promo redeemers — swap the `cohort` CTE's attribution source while keeping
   `(user_id, first_order_date)` as its output contract; the rest of the
   pipeline and chart are untouched.)
2. **Comparison windows** — the canonical compares first-3-months vs
   full-12-months via `v_initial_window_months` / `v_full_window_months`. Any
   pair works (first-month vs first-year, first-quarter vs 24-months) as long
   as `full >= initial`. The chart still renders two bars + a lift ratio; only
   the bar labels change.
3. **Sales grain** — `v_sales_grain` measures per-user delivered sales at `L1`
   (default), `BRAND`, or `CATEGORY`. The output schema is identical at every
   grain; the grain is just which `delivered_entity_*` column the sum filters
   on. Pair with the matching taxonomy filter (`v_entity_level_1_id`,
   `v_entity_brand_id`, `v_bc_category_id`).
4. **Taxonomy scope & country** — every taxonomy filter accepts a
   comma-separated list (multi-brand partner, every category under an L1) or
   `''` to leave that grain unscoped. `v_country_id` flips US ↔ CA.

This is a fixed two-window comparison, not a time-series — there is no
calendar axis or event-relative bucket cadence to parameterize, so the
procedure deliberately has no `v_time_grain` / `v_bucket_unit`.

For multi-cohort comparisons (e.g., SP vs Display vs all-NTB side by side), run
the procedure once per slice and stitch the single-row outputs into a grouped
bar chart — the chart code generalizes to N cohorts.

Concrete reuse targets:

- *How much do our SP-attributed NTB buyers spend in their first quarter vs.
  over the following year?* — canonical, no swaps.
- *What's the first-year LTS lift for our Display-acquired NTB cohort?* — swap
  channel: `v_ad_group_type = 'display'`.
- *Across all NTB-acquired users (SP + Display), what's the per-user sales lift
  from quarter 1 to year 1?* — swap channel: `v_ad_group_type = ''`.
- *First-month vs full-year per-user sales lift for our SP NTB cohort* — swap
  comparison windows: `v_initial_window_months = 1, v_full_window_months = 12`.
- *Brand-level (not L1) per-user LTS lift, first quarter vs trailing 12 months*
  — swap sales grain: `v_sales_grain = 'BRAND'` + `v_entity_brand_id`.
- *Category-level per-user sales lift for the SP-acquired cohort, Q1 vs full
  year* — swap sales grain: `v_sales_grain = 'CATEGORY'` + `v_bc_category_id`.
- *Display-acquired cohort, first-month vs 24-month per-user sales lift at brand
  grain* — combined swap: channel `'display'` + windows `1`/`24` + grain
  `'BRAND'`.
- *Canada NTB SP cohort: per-user sales in the first quarter vs the full year*
  — swap country: `v_country_id = 124`.

## Methodology

1. **Resolve the product universe** at the chosen taxonomy grain from
   `ads_taxonomy_products_extd`, deduped to one row per `product_id` on
   `last_update_ts` (avoids row multiplication from multiple taxonomy versions).
2. **Build the NTB cohort** from
   `new_to_brand_multi_touch_linear_ads_attributions` (Jan-2024+ horizon,
   scoped natively by `entity_brand_id` + `country_id`): users with an
   ad-attributed first purchase of a universe product inside the cohort window.
   `ad_group_type` discriminates SP (`FEATURED_PRODUCT`) vs Display (`display`)
   vs any (`''`). Each user's `first_order_date` is their personal clock-start.
3. **Measure per-user delivered sales** by joining the cohort to
   `agg_ma_order_item_daily_v2` (`country_id` + `delivered_entity_*` native —
   no `dim_warehouse` join). Two sums in one scan: the initial-window sum
   (CASE-gated to the first `v_initial_window_months`) and the full-window sum
   (the join's `BETWEEN` bounds the scan to `v_full_window_months`).
4. **Aggregate** to one row: cohort size, average initial-window sales per user,
   average full-window sales per user, and the lift ratio
   (`full / initial`, via `DIV0`).

## Data Requirements

- `ads.ads_dwh.new_to_brand_multi_touch_linear_ads_attributions` — NTB cohort
  (Jan-2024+ horizon; replaces the source case's
  `multi_touch_click_prioritized_ads_attributions`, which has a ~May-2025 gap
  and no native `entity_brand_id` scope).
- `instadata.etl.ads_taxonomy_products_extd` — product taxonomy (deduped).
- `instadata.etl.agg_ma_order_item_daily_v2` — per-user delivered sales.
- Cohort window should fall on or after the attribution table's horizon
  (Jan 2024+), with enough trailing time for the full LTS window to be observed.

## Parameters

| Parameter | Type | Example | Description |
|---|---|---|---|
| `v_entity_brand_id` | VARCHAR | `'267648'` or `'a,b'` or `''` | Comma-separated `entity_brand_id`(s); `''` = no brand filter. Required when `v_sales_grain='BRAND'`. |
| `v_entity_level_1_id` | VARCHAR | `'267646'` or `''` | Comma-separated `entity_level_1_id`(s); `''` = no L1 filter. Used when `v_sales_grain='L1'`. |
| `v_bc_category_id` | VARCHAR | `'101,102'` or `''` | Comma-separated `bc_category_id`(s); `''` = no category filter. Used when `v_sales_grain='CATEGORY'`. |
| `v_country_id` | BIGINT | `840` | `840` = US, `124` = Canada. |
| `v_cohort_start` | DATE | `'2025-01-01'` | Cohort-window start (inclusive). |
| `v_cohort_end_incl` | DATE | `'2025-03-31'` | Cohort-window end (inclusive). |
| `v_ad_group_type` | VARCHAR | `'FEATURED_PRODUCT'` | `'FEATURED_PRODUCT'` (SP), `'display'` (Display), or `''` (any channel). |
| `v_sales_grain` | VARCHAR | `'L1'` | `'L1'`, `'BRAND'`, or `'CATEGORY'` — grain the per-user sales sum is measured at. |
| `v_initial_window_months` | INTEGER | `3` | Length of the initial post-acquisition window (months). |
| `v_full_window_months` | INTEGER | `12` | Length of the full LTS window (months); must be `>= v_initial_window_months`. |
| `v_min_attributed_sales` | FLOAT | `0` | Attribution-row threshold; rows with `attributed_sales_nanos_usd >` this are kept. |

## Expected Output

One row.

| Column | Description |
|---|---|
| `cohort_label` | Human label for the cohort window, e.g. `Q1 2025`. |
| `cohort_users` | Distinct attributed users in the cohort. |
| `initial_window_sales_per_user` | Average per-user delivered sales over the initial window ($). |
| `full_window_sales_per_user` | Average per-user delivered sales over the full LTS window ($). |
| `lift_ratio` | `full_window_sales_per_user / initial_window_sales_per_user`. |

## Visual Types

- **Primary:** vertical two-bar comparison (initial vs full window), focal bar =
  full window in `IC_GREEN`, lift ratio annotated between the bars.
- **Secondary:** grouped bar across multiple cohorts/channels (run once per
  slice, stitch the single-row outputs).

## Hoped-For Outcome

A clean, deck-ready visual showing that an ad-acquired NTB buyer's value
compounds over the LTS window — the full-window per-user average is materially
larger than the initial-window average, quantified by the lift ratio. Reframes
a one-time acquisition cost against the cohort's cumulative downstream value.

## Sample Call

```sql
CALL SANDBOX_DB.DANIELHAN.a_20260601_a647a8(
    '',            -- v_entity_brand_id
    '267646',      -- v_entity_level_1_id
    '',            -- v_bc_category_id
    840,           -- v_country_id
    '2025-01-01',  -- v_cohort_start
    '2025-03-31',  -- v_cohort_end_incl
    'FEATURED_PRODUCT', -- v_ad_group_type
    'L1',          -- v_sales_grain
    3,             -- v_initial_window_months
    12,            -- v_full_window_months
    0              -- v_min_attributed_sales
);
```

Reuse example — Display cohort, brand grain, first-month vs 24-month:

```sql
CALL SANDBOX_DB.DANIELHAN.a_20260601_a647a8(
    '267648', '', '', 840, '2024-07-01', '2024-09-30',
    'display', 'BRAND', 1, 24, 0
);
```
