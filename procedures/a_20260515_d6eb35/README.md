# a_20260515_d6eb35 — Cross-Campaign Product Overlap Within an Account

## Overview

For one or more "target" campaigns, identify the SKUs they advertise that
are **also** currently advertised by other currently-active campaigns
belonging to a comparison account (typically the same account that owns
the target campaigns). Each output row is one overlapping product, with
arrays naming the **other** campaigns within the account scope that also
push that SKU. Useful for spotting ad-creative duplication, internal
auction self-competition, and portfolio-level SKU coverage gaps.

"Currently advertised" combines:

- **SP** (Sponsored Product / `featured_product`) — campaigns with
  `workflow_state='active'`, joined through `ad_groups → ad_group_bids →
  ad_group_bid_skus`, all `active` and non-deleted.
- **Display** — campaigns with `enabled=TRUE`, latest daily snapshot per
  `(campaign_id, display_ad_group_id)` from
  `ads.etl.display_ad_group_to_products_mapping` within
  `v_display_snapshot_lookback_days`. Pulls SKUs from
  `brand_page_products`, `carousel_products`, and
  `related_products_for_measurement`.

IC marketplace only — `campaigns.exchange_name IS NULL` filter excludes
off-platform / exchange campaigns.

## When to use (chart-pattern reuse)

The output contract is a **product-overlap inventory table** (one row per
overlapping SKU; columns describe how many other campaigns advertise it
and name them via arrays). The output table schema is fixed at
`product × (taxonomy, num_other_campaigns, other_campaign_ids[],
other_campaign_names[], other_campaign_types[])`. There is no chart — the
analysis is consumed as a tabular pull, typically pasted into a slide or
joined to spend/sales for follow-up. Reuse this procedure for any
question whose answer is "which SKUs in this campaign / set of campaigns
are also being advertised elsewhere within the same portfolio?" — even if
the focal campaign(s), comparison portfolio (account), or country
differs from the canonical case. Five swap points keep the output schema
and downstream consumers intact:

1. **Target campaign(s)** — `v_target_campaign_ids` accepts a CSV. The
   canonical case used a single SP campaign (`'330532'`); the same
   procedure handles a brand's full SP+Display lineup
   (`'330532,322696,318467'`) or a single Display campaign without any
   shape change. The "target" set defines the SKUs to look UP; the
   account scope defines what to compare AGAINST.
2. **Comparison account scope** — `v_account_id` is the portfolio whose
   currently-active campaigns get scanned for overlap. Canonical case
   used the same account that owns the target campaigns ("am I
   double-pushing my own SKUs?"); the same procedure also answers
   "is my agency-managed account duplicating SKUs across its
   non-target campaigns?" by pointing at any account_id.
3. **Country** — `v_country_id` defaults to `840` (US). Set to `124`
   for Canada. The taxonomy CTE uses this to dedup
   `ads_taxonomy_products_extd` to one country's product universe.
4. **Display snapshot freshness window** — `v_display_snapshot_lookback_days`
   defaults to `7`. Lengthen for accounts whose display ad groups push
   data less frequently; shorten for tight "as of right now" snapshots.
5. **Optional output taxonomy restriction** — `v_brand_ids` and
   `v_category_ids` (both CSVs, both empty-by-default) restrict the
   final result rows to specific brands/categories without changing
   what counts as a "currently active" campaign. Useful when the target
   campaign spans many brands but you only want the overlap report for
   one of them.

For multi-target / multi-account comparisons (e.g., "for each of these
five SP campaigns, how many other Hershey campaigns also push their
SKUs?"), run the procedure once per target slice and stack — the output
schema absorbs additional rows without renaming.

Concrete reuse targets:

- *Which SKUs in campaign X are also pushed by other campaigns in the
  same account?* — canonical, no swaps.
- *For Reese's SP campaign 330532, list every other Hershey campaign
  that also advertises any of its products.* — canonical phrasing.
- *Which Reese's SKUs appear in multiple Hershey campaigns at once?* —
  swap target campaign list → all Reese's-branded SP+Display campaigns;
  add `v_brand_ids` filter for Reese's only.
- *Find product-level overlap across an agency-managed account's
  campaign portfolio.* — swap account_id → agency account; pass the
  agency's full active campaign list as targets.
- *Which SKUs from this Display campaign are also being pushed by SP
  campaigns in the same account?* — swap target campaign type from SP
  to Display (no SQL change, just a different campaign id in the CSV).
- *Identify SKUs causing internal auction self-competition for account
  Y.* — swap account_id; targets = campaigns suspected of duplication.
- *In Canada, which SKUs in this CMG campaign overlap with other
  campaigns in the same account?* — swap `v_country_id` → 124; same
  account/target shape.
- *Restrict the cross-campaign overlap report to only Snickers-branded
  SKUs.* — swap `v_brand_ids` → Snickers brand id; everything else
  canonical.

## Methodology

1. Materialize the CSV inputs (`v_target_campaign_ids`, `v_brand_ids`,
   `v_category_ids`) into row-set CTEs via `FLATTEN(SPLIT(...))` so the
   downstream filters can use `IN`. Empty strings bypass the optional
   brand/category filters.
2. Pull the universe of currently-active campaigns owned by the
   comparison account (`v_account_id`), keeping only IC-marketplace
   campaigns (`exchange_name IS NULL`) and applying the SP/Display
   active-state definitions described above.
3. Build the SP campaign → product map by joining `ad_groups`,
   `ad_group_bids`, and `ad_group_bid_skus` with all three workflow
   states `active` and `bs.deleted_at IS NULL`.
4. Build the Display campaign → product map: take the latest daily row
   per `(campaign_id, display_ad_group_id)` within
   `v_display_snapshot_lookback_days` from
   `ads.etl.display_ad_group_to_products_mapping`, then `LATERAL FLATTEN`
   the `brand_page_products`, `carousel_products`, and
   `related_products_for_measurement` arrays and `UNION`.
5. `UNION` the SP and Display campaign-product mappings into one
   `all_campaign_products` set.
6. Project `target_products` = distinct product_ids advertised by any
   campaign in `v_target_campaign_ids`.
7. For each product, aggregate the OTHER (non-target) campaigns within
   the account scope that also advertise it: count, plus arrays of
   campaign ids / names / types.
8. Left-join product taxonomy from `ads_taxonomy_products_extd`,
   deduped to the latest `last_update_ts` per `product_id` (mandatory —
   the table carries multiple taxonomy versions per product).
9. Apply optional brand/category filters on the final output.

## Data Requirements

| Source | Used for |
|---|---|
| `rds.ads_production.campaigns` | Account scope; campaign metadata; SP/Display active state. |
| `instadata.rds_data.ad_groups` | SP active-state filter. |
| `instadata.rds_data.ad_group_bids` | SP active-state filter. |
| `instadata.rds_data.ad_group_bid_skus` | SP campaign → product mapping; `deleted_at IS NULL`. |
| `ads.etl.display_ad_group_to_products_mapping` | Display campaign → product mapping (latest snapshot per ad group). |
| `instadata.etl.ads_taxonomy_products_extd` | Product names, brand, L1 category, product category; deduped via `QUALIFY ROW_NUMBER()`. |

No `dim_warehouse` join — `country_id` comes directly from
`ads_taxonomy_products_extd`, sidestepping the warehouse-multiplication
landmine flagged in `~/.claude/docs/data_dict/_index.md`.

## Parameters

| Parameter | Type | Example | Description |
|---|---|---|---|
| `v_target_campaign_ids` | VARCHAR (CSV) | `'330532'` or `'330532,322696,318467'` | Comma-separated campaign IDs whose SKUs to look up. Required (no default). |
| `v_account_id` | BIGINT | `334` (Hershey) | Comparison portfolio: the account whose currently-active campaigns get scanned for overlap. |
| `v_country_id` | BIGINT | `840` (US, default), `124` (Canada) | Country scope for the taxonomy lookup. |
| `v_display_snapshot_lookback_days` | INTEGER | `7` (default) | Days back to look in `display_ad_group_to_products_mapping` for the latest daily snapshot per ad group. |
| `v_brand_ids` | VARCHAR (CSV) | `''` (default = no filter), `'1267953'`, `'1267953,564770'` | Optional restriction of the OUTPUT rows to specific `entity_brand_id`(s). |
| `v_category_ids` | VARCHAR (CSV) | `''` (default = no filter), `'101,102'` | Optional restriction of the OUTPUT rows to specific `bc_category_id`(s). |

## Expected Output

| Column | Description |
|---|---|
| `product_id` | Instacart product id (NUMBER). |
| `product_name` | Product display name from `ads_taxonomy_products_extd`. |
| `product_brand_name` | Brand display name. |
| `l1_category` | Top-level taxonomy category (e.g., "Food"). |
| `product_category` | Granular product category (e.g., "Chocolate Candies"). |
| `num_other_campaigns` | Count of OTHER currently-active campaigns within the account scope that also advertise this product. |
| `other_campaign_ids` | ARRAY of those other campaign IDs. |
| `other_campaign_names` | ARRAY of those other campaign names (parallel ordering not guaranteed — `ARRAY_AGG DISTINCT`). |
| `other_campaign_types` | ARRAY of campaign types involved (subset of `{'featured_product','display'}`). |

Rows are ordered `num_other_campaigns DESC, product_brand_name, product_id`
so the most-overlapped SKUs surface at the top.

## Visual Types

- **Primary:** none — this is a tabular pull, intended to be exported to
  spreadsheet/slide or joined to spend/sales for downstream analysis.
  See `chart_skipped.md`.
- **Secondary:** if a chart is desired in a follow-up, the natural shape
  is a horizontal bar chart of `num_other_campaigns` per product (top N),
  or a heatmap of `product × other_campaign_id`. Neither is built in;
  build it ad hoc per case.

## Hoped-For Outcome

The analyst can identify SKUs with the highest portfolio-level overlap
(e.g., a Reese's King-size cup advertised by 3+ Hershey campaigns at
once), use that to flag potential internal auction self-competition,
spot ad-creative duplication across SP and Display, or quantify portfolio
coverage. The CSV typically becomes a stakeholder deliverable —
"these N SKUs are over-pushed across your portfolio; consider
consolidating."

## Sample Call

```sql
USE ROLE IC_ENG_ROLE;
USE WAREHOUSE DEVELOPER_XL_WH;
USE SCHEMA SANDBOX_DB.DANIELHAN;

CALL SANDBOX_DB.DANIELHAN.a_20260515_d6eb35(
    '330532',  -- v_target_campaign_ids (CSV; ≥1 required)
    334,       -- v_account_id (Hershey)
    840,       -- v_country_id (US)
    7,         -- v_display_snapshot_lookback_days
    '',        -- v_brand_ids (no output filter)
    ''         -- v_category_ids (no output filter)
);
```

Multi-target example (look up overlap across three Hershey SP campaigns,
restricting output to Reese's-branded SKUs only):

```sql
CALL SANDBOX_DB.DANIELHAN.a_20260515_d6eb35(
    '330532,322696,318467',  -- multi-campaign target
    334,                     -- Hershey
    840,
    7,
    '<reeses_entity_brand_id>',  -- restrict output to Reese's
    ''
);
```

Canada example:

```sql
CALL SANDBOX_DB.DANIELHAN.a_20260515_d6eb35(
    '<ca_target_campaign_id>',
    <ca_account_id>,
    124,  -- Canada
    7,
    '',
    ''
);
```
