# Endicia Historical Reports — UAT Review Bundle

Shipping economics & delivery-performance dashboard for the **Endicia / USPS historical reports**
integration, built for UAT and as a blueprint for the Looker build.

## What's in this bundle

| File | What it is |
|------|------------|
| `endicia-shipping-uat-dashboard.html` | Standalone dashboard. Open directly in any browser — no server, no dependencies, all CSS inlined. This is the visual blueprint to replicate in Looker. |
| `endicia_shipments_layer1.sql` | Deploy-ready DDL for the curated **Layer 1** model `THRIVE_DB.STAGING.ENDICIA_SHIPMENTS`. Needs a role with `CREATE` on `THRIVE_DB.STAGING` (e.g. `THRIVE_DATA_ROLE`) to run. |
| `README.md` | This file. |

## The data

- **Source:** `DAASITY_DB.ENDICIA.HISTORICAL_REPORTS` (Daasity Excel-file integration)
- **Grain:** one row per USPS shipping label (`TRANSACTION_TYPE = 'Print'`)
- **Coverage:** 1,557,403 shipments, 2025-11-20 → 2026-05-30, as of the 2026-06-23 sync
- **Join:** cleaned tracking number → `UOS.FULFILLMENTS` → `UOS.ORDERS` → `UOS.CUSTOMERS` — **99.7% matched**

## Headline numbers (all computed live from the source)

| Metric | Value |
|--------|-------|
| Shipping cost as % of merchandise revenue | **8.79%** ($6.76M postage / $76.97M revenue) |
| Total postage spend | $6.87M (1.56M labels) |
| Avg cost per order | $4.52 (avg order revenue $51.40) |
| Avg transit time | 4.0 days (86.6% delivered ≤ 5 days) |
| Mis-ship rate | 0.13% (2,025 shipments) |

## UAT caveats to confirm with Daasity

1. **Tracking numbers arrive wrapped in literal single-quotes** (`'9400…'`) — an Excel artifact; must be trimmed before any join.
2. **~5% of dates arrive as Excel serial numbers** (e.g. `46042.44`) instead of `YYYY-MM-DD` text. The model parses both.
3. **`REFERENCE_3` holds NetSuite Sales Order numbers** (`SO-########`). There's no NetSuite order source in UOS yet, so order linkage runs through the tracking number, not the SO number.

## Notes for reviewers

- **Delivered %** dips in recent months (Feb–May) because USPS final-delivery scans lag the last sync — newer shipments haven't logged a final scan yet. This is scan recency, **not** a service regression. For a clean on-time rate, filter to shipments older than ~10 days.
- **Privacy:** customer-level shipping data is confidential. Name / street address / phone are intentionally dropped from the curated model; the dashboard contains only aggregates.
- Each dashboard tile is annotated with its Looker viz type and LookML measure mapping so it can be rebuilt 1:1.
