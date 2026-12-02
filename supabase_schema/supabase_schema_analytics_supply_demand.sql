-- ═══════════════════════════════════════════════════════════════════════════
-- Module 10 (Harvest Analytics) — Oversupply & Undersupply Balance View
-- ═══════════════════════════════════════════════════════════════════════════
-- Combines 30-day supply forecasts (crop_planting_forecast) with 90-day
-- multi-channel sales demand, unsold inventory, and spoiled stock so both
-- Staff and Farmers see Oversupply / Undersupply / Balanced Supply signals.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE VIEW public.crop_supply_demand_balance AS
WITH supply_90d AS (
  SELECT
    COALESCE(cm.crop_name, hr.crop_name) AS crop_name,
    COALESCE(SUM(hr.quantity_kg), 0)::NUMERIC AS harvested_kg_90d,
    COALESCE(SUM(ib.available_kg), 0)::NUMERIC AS available_stock_kg,
    COALESCE(SUM(COALESCE(bsl.spoiled_kg, 0)), 0)::NUMERIC AS spoiled_kg_90d
  FROM public.harvest_records hr
  LEFT JOIN public.farmer_crops fc ON fc.id = hr.crop_id
  LEFT JOIN public.crop_master cm ON cm.id = fc.crop_master_id
  LEFT JOIN public.inventory_batches ib ON ib.harvest_record_id = hr.id
  LEFT JOIN public.batch_shelf_life bsl ON bsl.batch_id = ib.id
  WHERE hr.harvest_date >= NOW() - INTERVAL '90 days'
    AND hr.unit = 'kg'
  GROUP BY COALESCE(cm.crop_name, hr.crop_name)
),
demand_channels AS (
  -- 1. Marketplace orders (approved / in fulfillment / delivered / completed)
  SELECT
    COALESCE(cm.crop_name, ml.crop_name) AS crop_name,
    o.quantity_kg::NUMERIC AS qty_kg
  FROM public.orders o
  JOIN public.marketplace_listings ml ON ml.id = o.listing_id
  LEFT JOIN public.inventory_batches ib ON ib.id = ml.inventory_batch_id
  LEFT JOIN public.farmer_crops fc ON fc.id = ib.crop_id
  LEFT JOIN public.crop_master cm ON cm.id = fc.crop_master_id
  WHERE o.created_at >= NOW() - INTERVAL '90 days'
    AND o.status IN ('approved', 'ready_for_pickup', 'out_for_delivery', 'delivered', 'completed')
    AND COALESCE(ml.unit, 'kg') = 'kg'

  UNION ALL

  -- 2. Accepted Offer to Cooperative sales
  SELECT
    COALESCE(cm.crop_name, mst.crop_name) AS crop_name,
    mst.quantity_kg::NUMERIC AS qty_kg
  FROM public.member_sales_transactions mst
  LEFT JOIN public.crop_master cm ON cm.id = mst.crop_id
  WHERE mst.transaction_date >= NOW() - INTERVAL '90 days'
    AND mst.status = 'confirmed'
    AND COALESCE(mst.unit, 'kg') = 'kg'

  UNION ALL

  -- 3. Informal / farm-gate sales
  SELECT
    COALESCE(cm.crop_name, inf.crop_name) AS crop_name,
    inf.quantity_kg::NUMERIC AS qty_kg
  FROM public.informal_sales inf
  LEFT JOIN public.farmer_crops fc ON fc.id = inf.crop_id
  LEFT JOIN public.crop_master cm ON cm.id = fc.crop_master_id
  WHERE inf.sold_at >= NOW() - INTERVAL '90 days'
    AND COALESCE(inf.unit, 'kg') = 'kg'

  UNION ALL

  -- 4. DA-AMAD Market Linking sales
  SELECT
    'Ginger'::TEXT AS crop_name,
    mls.quantity_kg::NUMERIC AS qty_kg
  FROM public.market_linking_sales mls
  WHERE mls.recorded_at >= NOW() - INTERVAL '90 days'
),
demand_90d AS (
  SELECT
    crop_name,
    (COALESCE(SUM(qty_kg), 0) / 3.0)::NUMERIC AS avg_monthly_demand_kg
  FROM demand_channels
  GROUP BY crop_name
)
SELECT
  cpf.crop_name,
  cpf.most_recent_cycle_kg,
  cpf.forecast_next_cycle_kg,
  cpf.trend,
  cpf.cycles_available,
  COALESCE(s.harvested_kg_90d, 0) AS harvested_kg_90d,
  COALESCE(s.available_stock_kg, 0) AS available_stock_kg,
  COALESCE(s.spoiled_kg_90d, 0) AS spoiled_kg_90d,
  ROUND(COALESCE(d.avg_monthly_demand_kg, 0), 1) AS avg_monthly_demand_kg,
  CASE
    WHEN COALESCE(d.avg_monthly_demand_kg, 0) > 0
    THEN ROUND(COALESCE(cpf.forecast_next_cycle_kg, cpf.most_recent_cycle_kg) / d.avg_monthly_demand_kg, 2)
    ELSE NULL
  END AS supply_demand_ratio,
  CASE
    WHEN COALESCE(s.harvested_kg_90d, 0) > 0
    THEN ROUND((COALESCE(s.available_stock_kg, 0) + COALESCE(s.spoiled_kg_90d, 0)) / s.harvested_kg_90d, 2)
    ELSE NULL
  END AS unsold_spoiled_rate,
  CASE
    WHEN cpf.cycles_available < 2
      OR (COALESCE(d.avg_monthly_demand_kg, 0) = 0 AND COALESCE(s.harvested_kg_90d, 0) = 0)
    THEN 'insufficient_data'
    WHEN (COALESCE(d.avg_monthly_demand_kg, 0) > 0
          AND COALESCE(cpf.forecast_next_cycle_kg, cpf.most_recent_cycle_kg) / d.avg_monthly_demand_kg >= 1.35)
      OR (COALESCE(s.harvested_kg_90d, 0) > 0
          AND (COALESCE(s.available_stock_kg, 0) + COALESCE(s.spoiled_kg_90d, 0)) / s.harvested_kg_90d >= 0.40
          AND cpf.trend IN ('stable', 'trending_up'))
    THEN 'oversupply'
    WHEN (COALESCE(d.avg_monthly_demand_kg, 0) > 0
          AND COALESCE(cpf.forecast_next_cycle_kg, cpf.most_recent_cycle_kg) / d.avg_monthly_demand_kg <= 0.80)
      OR (COALESCE(d.avg_monthly_demand_kg, 0) > 0
          AND COALESCE(s.available_stock_kg, 0) <= 0
          AND cpf.trend = 'trending_down')
    THEN 'undersupply'
    ELSE 'balanced'
  END AS balance_status
FROM public.crop_planting_forecast cpf
LEFT JOIN supply_90d s ON s.crop_name = cpf.crop_name
LEFT JOIN demand_90d d ON d.crop_name = cpf.crop_name;

GRANT SELECT ON public.crop_supply_demand_balance TO authenticated;
