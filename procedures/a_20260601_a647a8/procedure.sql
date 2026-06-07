USE ROLE IC_ENG_ROLE;
USE SCHEMA SANDBOX_DB.DANIELHAN;
USE WAREHOUSE DEVELOPER_XL_WH;

-- ----------------------------------------------------------------------------
-- Procedure: SANDBOX_DB.DANIELHAN.a_20260601_a647a8
-- Purpose:   "LTS (lifetime-sales) per-user lift" — a two-window per-user-average
--            comparison for an ad-attributed NTB cohort. Returns ONE wide row:
--            the cohort's average brand/L1/category sales per user in the
--            initial window after first purchase vs. over the full long window,
--            plus the lift ratio and cohort size. Feeds a two-bar chart
--            (initial-window avg vs full-window avg) with a lift-ratio callout.
--
-- Chart family: vertical two-bar comparison (measurement window × avg $/user),
--            focal bar = the long window; lift ratio annotated between the bars.
-- Output schema (fixed, 1 row):
--            cohort_label × {cohort_users, initial_window_sales_per_user,
--                            full_window_sales_per_user, lift_ratio}
--
-- Data sources:
--   - ads.ads_dwh.new_to_brand_multi_touch_linear_ads_attributions
--       (NTB cohort; Jan 2024+ horizon, scoped by entity_brand_id + country_id;
--        ad_group_type discriminates SP 'FEATURED_PRODUCT' vs Display 'display').
--       NOTE: this replaces the source case's
--       multi_touch_click_prioritized_ads_attributions, which has a ~May-2025
--       data gap and no native entity_brand_id scope — wrong source for an NTB
--       cohort whose window precedes May 2025. The NTB-linear table is the
--       dd-recommended source for pre-May-2025 NTB SP/Display cohorts.
--   - instadata.etl.ads_taxonomy_products_extd (product universe at the chosen
--       taxonomy grain; deduped by product_id on last_update_ts).
--   - instadata.etl.agg_ma_order_item_daily_v2 (per-user delivered sales;
--       country_id + delivered_entity_* native, no dim_warehouse join).
--
-- Parameters (taxonomy filters accept comma-separated lists OR '' = no filter):
--   v_entity_brand_id     CSV of entity_brand_id(s)        (e.g. '267648'; '' = any)
--   v_entity_level_1_id   CSV of entity_level_1_id(s)      (e.g. '267646'; '' = any)
--   v_bc_category_id      CSV of bc_category_id(s)         ('' = any)
--   v_country_id          840 (US) / 124 (CA)
--   v_cohort_start        cohort-window start (inclusive)
--   v_cohort_end_incl     cohort-window end   (inclusive)
--   v_ad_group_type       'FEATURED_PRODUCT' (SP) | 'display' (Display) | '' (any)
--   v_sales_grain         'L1' | 'BRAND' | 'CATEGORY' — which delivered-entity
--                          grain the per-user sales sum is measured at
--   v_initial_window_months  length of the initial post-acquisition window
--   v_full_window_months     length of the full LTS window (>= initial)
--   v_min_attributed_sales   attribution row threshold (default 0; rows with
--                            attributed_sales_nanos_usd strictly greater are kept)
--
-- SAMPLE CALL:
--   CALL SANDBOX_DB.DANIELHAN.a_20260601_a647a8(
--       '',            -- v_entity_brand_id
--       '267646',      -- v_entity_level_1_id
--       '',            -- v_bc_category_id
--       840,           -- v_country_id
--       '2025-01-01',  -- v_cohort_start
--       '2025-03-31',  -- v_cohort_end_incl
--       'FEATURED_PRODUCT', -- v_ad_group_type
--       'L1',          -- v_sales_grain
--       3,             -- v_initial_window_months
--       12,            -- v_full_window_months
--       0              -- v_min_attributed_sales
--   );
-- ----------------------------------------------------------------------------

CREATE OR REPLACE PROCEDURE SANDBOX_DB.DANIELHAN.a_20260601_a647a8(
    v_entity_brand_id       VARCHAR DEFAULT '',
    v_entity_level_1_id     VARCHAR DEFAULT '',
    v_bc_category_id        VARCHAR DEFAULT '',
    v_country_id            BIGINT  DEFAULT 840,
    v_cohort_start         DATE    DEFAULT '2025-01-01',
    v_cohort_end_incl      DATE    DEFAULT '2025-03-31',
    v_ad_group_type        VARCHAR DEFAULT 'FEATURED_PRODUCT',
    v_sales_grain          VARCHAR DEFAULT 'L1',
    v_initial_window_months INTEGER DEFAULT 3,
    v_full_window_months    INTEGER DEFAULT 12,
    v_min_attributed_sales  FLOAT   DEFAULT 0
)
RETURNS TABLE(
    cohort_label                  VARCHAR,
    cohort_users                  NUMBER,
    initial_window_sales_per_user FLOAT,
    full_window_sales_per_user    FLOAT,
    lift_ratio                    FLOAT
)
LANGUAGE SQL
AS
$$
DECLARE
    invalid_sales_grain  EXCEPTION (-20001,
        'v_sales_grain must be one of L1, BRAND, CATEGORY.');
    invalid_window_order EXCEPTION (-20002,
        'v_full_window_months must be >= v_initial_window_months, and both must be positive.');
    res RESULTSET;
BEGIN
    IF (UPPER(:v_sales_grain) NOT IN ('L1', 'BRAND', 'CATEGORY')) THEN
        RAISE invalid_sales_grain;
    END IF;
    IF (:v_initial_window_months <= 0
        OR :v_full_window_months <= 0
        OR :v_full_window_months < :v_initial_window_months) THEN
        RAISE invalid_window_order;
    END IF;

    res := (
        WITH brand_id_list AS (
            SELECT TRIM(value::VARCHAR) AS entity_brand_id
            FROM TABLE(FLATTEN(INPUT => SPLIT(:v_entity_brand_id, ',')))
            WHERE TRIM(value::VARCHAR) <> ''
        ),
        l1_id_list AS (
            SELECT TRIM(value::VARCHAR) AS entity_level_1_id
            FROM TABLE(FLATTEN(INPUT => SPLIT(:v_entity_level_1_id, ',')))
            WHERE TRIM(value::VARCHAR) <> ''
        ),
        category_id_list AS (
            SELECT TRIM(value::VARCHAR) AS bc_category_id
            FROM TABLE(FLATTEN(INPUT => SPLIT(:v_bc_category_id, ',')))
            WHERE TRIM(value::VARCHAR) <> ''
        ),

        -- Product universe at the chosen taxonomy grain (deduped to one row
        -- per product_id on recency). Used to scope the cohort's first-touch
        -- attribution rows to the brand/L1/category under study.
        product_universe AS (
            SELECT DISTINCT product_id
            FROM instadata.etl.ads_taxonomy_products_extd
            WHERE 1 = 1
              AND country_id = :v_country_id
              AND (:v_entity_brand_id   = '' OR entity_brand_id::VARCHAR
                   IN (SELECT entity_brand_id   FROM brand_id_list))
              AND (:v_entity_level_1_id = '' OR entity_level_1_id::VARCHAR
                   IN (SELECT entity_level_1_id FROM l1_id_list))
              AND (:v_bc_category_id    = '' OR bc_category_id::VARCHAR
                   IN (SELECT bc_category_id    FROM category_id_list))
            QUALIFY ROW_NUMBER() OVER (
                        PARTITION BY product_id
                        ORDER BY last_update_ts DESC) = 1
        ),

        -- Cohort: NTB ad-attributed users for the cohort window, with each
        -- user's first attributed order date (their personal clock-start for
        -- the LTS windows). ad_group_type discriminates SP vs Display vs any.
        cohort AS (
            SELECT
                a.user_id,
                MIN(a.order_item_created_date_time_pt::DATE) AS first_order_date
            FROM ads.ads_dwh.new_to_brand_multi_touch_linear_ads_attributions a
            INNER JOIN product_universe p
                ON a.order_item_product_id = p.product_id
            WHERE 1 = 1
              AND a.country_id = :v_country_id
              AND (:v_entity_brand_id = '' OR a.entity_brand_id::VARCHAR
                   IN (SELECT entity_brand_id FROM brand_id_list))
              AND (:v_ad_group_type = '' OR a.ad_group_type = :v_ad_group_type)
              AND a.order_item_created_date_time_pt >= :v_cohort_start
              AND a.order_item_created_date_time_pt <= :v_cohort_end_incl
              AND a.attributed_sales_nanos_usd > :v_min_attributed_sales
            GROUP BY a.user_id
        ),

        -- Per-user delivered sales at the chosen grain. Two sums in one scan:
        -- the initial-window sum (CASE-gated to first N months) and the full
        -- LTS-window sum. INNER JOIN to agg keeps only users with measurable
        -- post-acquisition delivered sales in the brand/L1/category.
        -- user_id cast to VARCHAR on both sides (attribution = VARCHAR,
        -- agg = NUMBER).
        user_sales AS (
            SELECT
                c.user_id AS user_id,
                COALESCE(SUM(CASE
                    WHEN aoi.delivered_date_pt
                         BETWEEN c.first_order_date
                             AND DATEADD(MONTH, :v_initial_window_months, c.first_order_date)
                    THEN aoi.final_charge_amt_usd ELSE 0 END), 0)::FLOAT AS initial_window_sales,
                COALESCE(SUM(aoi.final_charge_amt_usd), 0)::FLOAT        AS full_window_sales
            FROM cohort c
            INNER JOIN instadata.etl.agg_ma_order_item_daily_v2 aoi
                ON c.user_id::VARCHAR = aoi.user_id::VARCHAR
               AND aoi.country_id = :v_country_id
               AND aoi.delivered_date_pt
                       BETWEEN c.first_order_date
                           AND DATEADD(MONTH, :v_full_window_months, c.first_order_date)
               AND (
                     (UPPER(:v_sales_grain) = 'L1'
                      AND (:v_entity_level_1_id = ''
                           OR aoi.delivered_entity_level_1_id::VARCHAR
                              IN (SELECT entity_level_1_id FROM l1_id_list)))
                  OR (UPPER(:v_sales_grain) = 'BRAND'
                      AND (:v_entity_brand_id = ''
                           OR aoi.delivered_entity_brand_id::VARCHAR
                              IN (SELECT entity_brand_id FROM brand_id_list)))
                  OR (UPPER(:v_sales_grain) = 'CATEGORY'
                      AND (:v_bc_category_id = ''
                           OR aoi.delivered_entity_category_id::VARCHAR
                              IN (SELECT bc_category_id FROM category_id_list)))
                   )
            GROUP BY c.user_id
        )

        SELECT
            ('Q' || QUARTER(:v_cohort_start)::VARCHAR
                 || ' ' || YEAR(:v_cohort_start)::VARCHAR)::VARCHAR AS cohort_label,
            COUNT(DISTINCT user_id)::NUMBER                          AS cohort_users,
            AVG(initial_window_sales)::FLOAT                         AS initial_window_sales_per_user,
            AVG(full_window_sales)::FLOAT                            AS full_window_sales_per_user,
            DIV0(AVG(full_window_sales), AVG(initial_window_sales))::FLOAT AS lift_ratio
        FROM user_sales
    );

    RETURN TABLE(res);
END;
$$;

-- SAMPLE CALL:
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
