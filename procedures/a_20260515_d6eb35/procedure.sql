-- =============================================================================
-- Procedure: SANDBOX_DB.DANIELHAN.a_20260515_d6eb35
-- Purpose:   For one or more "target" campaigns, return the SKUs they advertise
--            that are ALSO currently advertised by other currently-active
--            campaigns belonging to a comparison account (typically the same
--            account that owns the target campaigns).
--
--            "Currently advertised" = SP campaigns with workflow_state='active'
--            (joined through ad_groups -> ad_group_bids -> ad_group_bid_skus,
--            all 'active' and non-deleted) PLUS Display campaigns with
--            enabled=TRUE (latest daily snapshot from
--            ads.etl.display_ad_group_to_products_mapping within
--            v_display_snapshot_lookback_days).
--
--            Each output row is one product, with arrays naming the OTHER
--            campaigns within the account scope that also advertise it.
--
-- Output:    product_id, taxonomy (name/brand/L1/category), num_other_campaigns,
--            other_campaign_ids[], other_campaign_names[], other_campaign_types[].
--
-- SAMPLE CALL:
--   USE ROLE IC_ENG_ROLE;
--   USE WAREHOUSE DEVELOPER_XL_WH;
--   USE SCHEMA SANDBOX_DB.DANIELHAN;
--   CALL SANDBOX_DB.DANIELHAN.a_20260515_d6eb35(
--       '330532',  -- v_target_campaign_ids (CSV; one or more required)
--       334,       -- v_account_id           (Hershey)
--       840,       -- v_country_id           (US)
--       7,         -- v_display_snapshot_lookback_days
--       '',        -- v_brand_ids            (no output filter on brand)
--       ''         -- v_category_ids         (no output filter on category)
--   );

USE ROLE IC_ENG_ROLE;
USE WAREHOUSE DEVELOPER_XL_WH;
USE SCHEMA SANDBOX_DB.DANIELHAN;

CREATE OR REPLACE PROCEDURE SANDBOX_DB.DANIELHAN.a_20260515_d6eb35(
    v_target_campaign_ids            VARCHAR,
    v_account_id                     BIGINT,
    v_country_id                     BIGINT  DEFAULT 840,
    v_display_snapshot_lookback_days INTEGER DEFAULT 7,
    v_brand_ids                      VARCHAR DEFAULT '',
    v_category_ids                   VARCHAR DEFAULT ''
)
RETURNS TABLE (
    product_id            NUMBER,
    product_name          VARCHAR,
    product_brand_name    VARCHAR,
    l1_category           VARCHAR,
    product_category      VARCHAR,
    num_other_campaigns   NUMBER,
    other_campaign_ids    ARRAY,
    other_campaign_names  ARRAY,
    other_campaign_types  ARRAY
)
LANGUAGE SQL
AS $$
DECLARE
    res RESULTSET DEFAULT (
        WITH
        -- Materialize CSV inputs into row sets so the WHERE filters can use IN.
        target_campaign_id_list AS (
            SELECT TRIM(value::VARCHAR)::NUMBER AS campaign_id
            FROM TABLE(FLATTEN(INPUT => SPLIT(:v_target_campaign_ids, ',')))
            WHERE TRIM(value::VARCHAR) <> ''
        ),
        brand_id_list AS (
            SELECT TRIM(value::VARCHAR) AS entity_brand_id
            FROM TABLE(FLATTEN(INPUT => SPLIT(:v_brand_ids, ',')))
            WHERE TRIM(value::VARCHAR) <> ''
        ),
        category_id_list AS (
            SELECT TRIM(value::VARCHAR) AS bc_category_id
            FROM TABLE(FLATTEN(INPUT => SPLIT(:v_category_ids, ',')))
            WHERE TRIM(value::VARCHAR) <> ''
        ),

        -- Step 1: All currently-active campaigns owned by the comparison account.
        account_active_campaigns AS (
            SELECT
                c.id           AS campaign_id,
                c.name         AS campaign_name,
                c.campaign_type,
                c.uuid         AS campaign_uuid
            FROM rds.ads_production.campaigns c
            WHERE 1 = 1
              AND c.account_id    = :v_account_id
              AND c.exchange_name IS NULL  -- IC marketplace only (exclude off-platform/exchange campaigns)
              AND (
                  (c.campaign_type = 'featured_product' AND c.workflow_state = 'active')
                  OR
                  (c.campaign_type = 'display'          AND c.enabled        = TRUE)
              )
        ),

        -- Step 2a: SP campaign -> product mappings (current, non-deleted SKUs).
        sp_campaign_products AS (
            SELECT DISTINCT
                ag.campaign_id,
                bs.product_id
            FROM instadata.rds_data.ad_groups               ag
            INNER JOIN instadata.rds_data.ad_group_bids     agb ON agb.ad_group_id    = ag.id
            INNER JOIN instadata.rds_data.ad_group_bid_skus bs  ON bs.ad_group_bid_id = agb.id
            WHERE 1 = 1
              AND ag.campaign_id IN (
                  SELECT campaign_id
                  FROM account_active_campaigns
                  WHERE campaign_type = 'featured_product'
              )
              AND bs.workflow_state  = 'active'
              AND agb.workflow_state = 'active'
              AND ag.workflow_state  = 'active'
              AND bs.deleted_at IS NULL
        ),

        -- Step 2b: Display campaign -> product mappings (latest daily snapshot
        -- per (campaign, ad_group) within v_display_snapshot_lookback_days).
        display_latest_snapshot AS (
            SELECT
                campaign_id,
                display_ad_group_id,
                brand_page_products              AS bp_products,
                carousel_products                AS cp_products,
                related_products_for_measurement AS rp_products
            FROM ads.etl.display_ad_group_to_products_mapping
            WHERE 1 = 1
              AND campaign_id IN (
                  SELECT campaign_id
                  FROM account_active_campaigns
                  WHERE campaign_type = 'display'
              )
              AND event_date_pt >= DATEADD('day', -:v_display_snapshot_lookback_days, CURRENT_DATE())
            QUALIFY ROW_NUMBER() OVER (
                PARTITION BY campaign_id, display_ad_group_id
                ORDER BY event_date_pt DESC
            ) = 1
        ),

        display_campaign_products AS (
            SELECT DISTINCT campaign_id, f.value::NUMBER AS product_id
            FROM display_latest_snapshot, LATERAL FLATTEN(input => bp_products) f
            UNION
            SELECT DISTINCT campaign_id, f.value::NUMBER AS product_id
            FROM display_latest_snapshot, LATERAL FLATTEN(input => cp_products) f
            UNION
            SELECT DISTINCT campaign_id, f.value::NUMBER AS product_id
            FROM display_latest_snapshot, LATERAL FLATTEN(input => rp_products) f
        ),

        -- Step 3: Union SP + Display product mappings for ALL currently-active
        -- campaigns in the account scope.
        all_campaign_products AS (
            SELECT campaign_id, product_id FROM sp_campaign_products
            UNION
            SELECT campaign_id, product_id FROM display_campaign_products
        ),

        -- Step 4: Distinct products advertised by the TARGET campaign(s).
        target_products AS (
            SELECT DISTINCT product_id
            FROM all_campaign_products
            WHERE campaign_id IN (SELECT campaign_id FROM target_campaign_id_list)
        ),

        -- Step 5: For products that overlap, list the OTHER campaigns (not the
        -- targets) within the account scope that also advertise them.
        other_campaign_products AS (
            SELECT
                acp.product_id,
                COUNT(DISTINCT acp.campaign_id)         AS num_other_campaigns,
                ARRAY_AGG(DISTINCT acp.campaign_id)     AS other_campaign_ids,
                ARRAY_AGG(DISTINCT aac.campaign_name)   AS other_campaign_names,
                ARRAY_AGG(DISTINCT aac.campaign_type)   AS other_campaign_types
            FROM all_campaign_products acp
            INNER JOIN account_active_campaigns aac USING (campaign_id)
            WHERE acp.campaign_id NOT IN (SELECT campaign_id FROM target_campaign_id_list)
            GROUP BY acp.product_id
        ),

        -- Step 6: Product taxonomy lookup (deduped to latest version per product
        -- — see ~/.claude/docs/data_dict/_index.md for the multiple-taxonomy-
        -- versions-per-product gotcha).
        prod_tax AS (
            SELECT
                product_id,
                product_name,
                product_brand_name,
                entity_brand_id,
                bc_category_id,
                l1_category,
                product_category
            FROM instadata.etl.ads_taxonomy_products_extd
            WHERE country_id = :v_country_id
            QUALIFY ROW_NUMBER() OVER (PARTITION BY product_id ORDER BY last_update_ts DESC) = 1
        )

        -- Final: products advertised by the target campaign(s) that are ALSO
        -- advertised by another currently-active campaign in the account scope,
        -- with optional restriction to specific brands/categories on the OUTPUT.
        SELECT
            tp.product_id::NUMBER             AS product_id,
            pt.product_name::VARCHAR          AS product_name,
            pt.product_brand_name::VARCHAR    AS product_brand_name,
            pt.l1_category::VARCHAR           AS l1_category,
            pt.product_category::VARCHAR      AS product_category,
            ocp.num_other_campaigns::NUMBER   AS num_other_campaigns,
            ocp.other_campaign_ids            AS other_campaign_ids,
            ocp.other_campaign_names          AS other_campaign_names,
            ocp.other_campaign_types          AS other_campaign_types
        FROM target_products tp
        INNER JOIN other_campaign_products ocp ON ocp.product_id = tp.product_id
        LEFT JOIN  prod_tax                 pt ON pt.product_id  = tp.product_id
        WHERE 1 = 1
          AND (:v_brand_ids    = '' OR pt.entity_brand_id::VARCHAR IN (SELECT entity_brand_id FROM brand_id_list))
          AND (:v_category_ids = '' OR pt.bc_category_id::VARCHAR  IN (SELECT bc_category_id  FROM category_id_list))
        ORDER BY ocp.num_other_campaigns DESC, pt.product_brand_name, tp.product_id
    );
BEGIN
    RETURN TABLE(res);
END;
$$;
