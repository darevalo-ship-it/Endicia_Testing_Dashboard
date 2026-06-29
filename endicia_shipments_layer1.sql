-- =============================================================================
-- Layer 1 curated model: THRIVE_DB.STAGING.ENDICIA_SHIPMENTS
-- =============================================================================
-- Owner: Data & Business Analytics
-- Source: DAASITY_DB.ENDICIA.HISTORICAL_REPORTS  (Daasity Excel integration)
-- Grain : one row per USPS/Endicia shipping label (TRANSACTION_TYPE = 'Print')
--
-- What this model does (cleanup the raw Daasity landing table needs before BI):
--   1. Strips the wrapping single-quotes off TRACKING_NUMBER  ('9400..' -> 9400..)
--   2. Parses dates that arrive in TWO formats from Excel:
--        a) 'YYYY-MM-DD' text   b) Excel serial numbers (e.g. 46042.44)
--   3. Joins shipment -> UOS.FULFILLMENTS (by cleaned tracking #, 99.7% match)
--                     -> UOS.ORDERS       (order code, source, customer)
--   4. Derives transit_days, is_delivered, is_misshipped
--   5. DROPS PII (destination name / street address / phone / email) by design
--
-- Validated (read-only) 2026-06-29:
--   1,557,403 rows | 99.7% matched to an order | 1,119,805 distinct customers
--   $6,870,997.84 total postage | 3.93 avg transit days | 0 unparseable dates
--
-- NOTE: requires a role with CREATE TABLE on THRIVE_DB.STAGING (e.g. THRIVE_DATA_ROLE).
--       CLAUDE_READ_ONLY cannot create objects here.
--       Adjustments / Purchase / Funding rows are intentionally EXCLUDED — those are
--       postage-account financial movements and belong in a separate finance view.
-- =============================================================================

CREATE OR REPLACE TABLE THRIVE_DB.STAGING.ENDICIA_SHIPMENTS
COMMENT = 'Layer 1 curated Endicia/USPS shipment model (Print rows). Cleaned tracking, dual-format date parsing, derived delivery metrics, joined to UOS orders/customers via tracking number. PII (name/street/phone/email) dropped. WIP staging - not yet QA-approved for dashboards.'
AS
WITH endicia AS (
    SELECT
        UNIQUE_ID                                                       AS endicia_unique_id,
        TRIM(TRACKING_NUMBER, '''')                                     AS tracking_number,
        CASE WHEN REFERENCE_3 ILIKE 'SO-%' THEN REFERENCE_3 END         AS netsuite_so_number,
        TRANSACTION_TYPE                                                AS transaction_type,
        MAIL_CLASS                                                      AS mail_class,
        PACKAGE_TYPE                                                    AS package_type,
        -- dual-format date parse: ISO text first, else Excel serial (days since 1899-12-30)
        COALESCE(
            TRY_TO_DATE(LEFT(TRANSACTION_DATE_PT, 10), 'YYYY-MM-DD'),
            CASE WHEN TRY_TO_DOUBLE(TRANSACTION_DATE_PT) IS NOT NULL
                 THEN DATEADD('day', FLOOR(TRY_TO_DOUBLE(TRANSACTION_DATE_PT))::INT, TO_DATE('1899-12-30')) END
        )                                                               AS transaction_date,
        COALESCE(
            TRY_TO_DATE(LEFT(POSTMARK_DATE, 10), 'YYYY-MM-DD'),
            CASE WHEN TRY_TO_DOUBLE(POSTMARK_DATE) IS NOT NULL
                 THEN DATEADD('day', FLOOR(TRY_TO_DOUBLE(POSTMARK_DATE))::INT, TO_DATE('1899-12-30')) END
        )                                                               AS postmark_date,
        COALESCE(
            TRY_TO_DATE(LEFT(DELIVERY_DATE, 10), 'YYYY-MM-DD'),
            CASE WHEN TRY_TO_DOUBLE(DELIVERY_DATE) IS NOT NULL
                 THEN DATEADD('day', FLOOR(TRY_TO_DOUBLE(DELIVERY_DATE))::INT, TO_DATE('1899-12-30')) END
        )                                                               AS delivery_date,
        TRANSACTION_AMOUNT                                              AS postage_cost,
        WEIGHT_LB                                                       AS weight_lb,
        ZONE                                                            AS zone,
        DIM_WEIGHT                                                      AS dim_weight,
        PACKAGE_LENGTH                                                  AS package_length,
        PACKAGE_WIDTH                                                   AS package_width,
        PACKAGE_HEIGHT                                                  AS package_height,
        TRY_TO_DOUBLE(DECLARED_VALUE)                                   AS declared_value,
        ORIGIN_ZIP                                                      AS origin_zip,
        DESTINATION_ZIP                                                 AS destination_zip,
        DESTINATION_CITY                                                AS destination_city,
        DESTINATION_STATE                                               AS destination_state,
        DESTINATION_COUNTRY                                             AS destination_country,
        DELIVERY_STATUS_CODE                                           AS delivery_status_code,
        DELIVERY_STATUS_DESCRIPTION                                     AS delivery_status_description,
        REFUND_STATUS                                                   AS refund_status,
        __SYNCED_AT                                                     AS source_synced_at
    FROM DAASITY_DB.ENDICIA.HISTORICAL_REPORTS
    WHERE TRANSACTION_TYPE = 'Print'
),
fulfillments AS (   -- one row per tracking number (dedupe Shopify fulfillment fan-out)
    SELECT TRACKING_NUMBER, ORDER_ID
    FROM DAASITY_DB.UOS.FULFILLMENTS
    WHERE TRACKING_NUMBER IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY TRACKING_NUMBER ORDER BY UPDATED_AT DESC NULLS LAST) = 1
),
orders AS (
    SELECT ORDER_ID, ORDER_CODE, ORDER_SOURCE, CUSTOMER_ID, ORDER_DATE
    FROM DAASITY_DB.UOS.ORDERS
    QUALIFY ROW_NUMBER() OVER (PARTITION BY ORDER_ID ORDER BY ORDER_DATE DESC NULLS LAST) = 1
)
SELECT
    e.endicia_unique_id,
    e.tracking_number,
    e.netsuite_so_number,
    o.ORDER_ID                                            AS order_id,
    o.ORDER_CODE                                          AS order_code,
    o.ORDER_SOURCE                                        AS order_source,
    o.CUSTOMER_ID                                         AS customer_id,
    o.ORDER_DATE::DATE                                    AS order_date,
    (f.TRACKING_NUMBER IS NOT NULL)                       AS matched_to_order,
    e.transaction_type,
    e.mail_class,
    e.package_type,
    e.transaction_date,
    e.postmark_date,
    e.delivery_date,
    DATEDIFF('day', e.transaction_date, e.delivery_date) AS transit_days,
    (e.delivery_status_description ILIKE 'DELIVERED%')    AS is_delivered,
    (e.delivery_status_description ILIKE 'MIS-SHIPPED%')  AS is_misshipped,
    e.postage_cost,
    e.weight_lb,
    e.zone,
    e.dim_weight,
    e.package_length,
    e.package_width,
    e.package_height,
    e.declared_value,
    e.origin_zip,
    e.destination_zip,
    e.destination_city,
    e.destination_state,
    e.destination_country,
    e.delivery_status_code,
    e.delivery_status_description,
    e.refund_status,
    e.source_synced_at,
    CURRENT_TIMESTAMP()                                   AS model_built_at
FROM endicia e
LEFT JOIN fulfillments f ON e.tracking_number = f.TRACKING_NUMBER
LEFT JOIN orders       o ON f.ORDER_ID = o.ORDER_ID;

-- =============================================================================
-- Post-build validation (run after CREATE; expect the numbers in the header)
-- =============================================================================
-- SELECT COUNT(*) rows, ROUND(100.0*COUNT_IF(matched_to_order)/COUNT(*),1) pct_matched,
--        COUNT(DISTINCT customer_id) customers, ROUND(SUM(postage_cost),2) postage,
--        ROUND(AVG(transit_days),2) avg_transit, COUNT_IF(transaction_date IS NULL) bad_dates
-- FROM THRIVE_DB.STAGING.ENDICIA_SHIPMENTS;
