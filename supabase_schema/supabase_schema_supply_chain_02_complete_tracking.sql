-- ============================================================================
-- SAGANA — Supply Chain Management: Complete Tracking & Batch Traceability
--
-- FOR YOUR REVIEW — NOT APPLIED. Safe to re-run (idempotent).
--
-- WHAT THIS SCRIPT DOES (READ-ONLY FUNCTIONS ONLY):
--   1. Connects Free Distribution (`program_distribution`) to the farmer's
--      resulting `inventory_batches.batch_number` (via `harvest_records.source_program_member_id`)
--      so Related Movements links Cooperative Stock -> Free Distribution -> Farmer Sale / Rotten/Lost.
--   2. Adds DA-AMAD Ginger Market Linking sales (`market_linking_sale`).
--   3. Adds Farmer Informal (off-app) sales (`informal_sale`).
--   4. Adds Rotten/Lost tracking (`rotten_lost`) for:
--      - Farmer harvest batches (`batch_shelf_life.spoiled_kg > 0`)
--      - Cooperative inventory stock reductions / write-offs (`inventory_transactions` < 0)
--   5. Keeps `get_supply_chain_records()` and `get_supply_chain_totals()` strictly
--      read-only and restricted to staff (`public.is_staff()`).
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.get_supply_chain_records(timestamptz, timestamptz) CASCADE;
DROP FUNCTION IF EXISTS public._supply_chain_records_base(timestamptz, timestamptz);

CREATE FUNCTION public._supply_chain_records_base(
  p_from timestamptz DEFAULT NULL,
  p_to   timestamptz DEFAULT NULL
)
RETURNS TABLE (
  record_key         text,
  stage              text,
  record_type        text,
  direction          text,
  occurred_at        timestamptz,
  is_confirmed       boolean,
  item_name          text,
  category           text,
  quantity           numeric,
  unit               text,
  inventory_id       uuid,
  item_source        text,
  from_name          text,
  from_role          text,
  to_name            text,
  to_role            text,
  farmer_name        text,
  program_name       text,
  reference_label    text,
  batch_number       text,
  fulfillment_method text,
  fulfillment_status text,
  ref_type           text,
  ref_id             uuid
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
WITH
nm AS (
  SELECT user_id, full_name FROM user_information
),
rl AS (
  SELECT DISTINCT ON (user_id) user_id, role FROM user_roles ORDER BY user_id, role
),
io AS (
  SELECT ci.id, ci.item_name, ci.category, ci.unit,
         COALESCE(f.full_name, NULLIF(btrim(ci.source), '')) AS origin,
         (ci.source_farmer_id IS NOT NULL)                   AS from_farmer
    FROM cooperative_inventory ci
    LEFT JOIN nm f ON f.user_id = ci.source_farmer_id
),
rec AS (
  -- 1. SUPPLIER / INVENTORY SOURCE: manual restock into Cooperative Inventory.
  SELECT 'tx:' || t.id::text, 'source', 'inventory_restock', 'incoming',
         t.created_at, TRUE,
         io.item_name, io.category, abs(t.quantity)::numeric, io.unit, io.id, io.origin,
         io.origin,
         CASE WHEN io.from_farmer THEN 'farmer' ELSE 'supplier' END,
         NULL::text, 'cooperative',
         CASE WHEN io.from_farmer THEN io.origin END,
         NULL::text, NULL::text, NULL::text, NULL::text, NULL::text,
         'inventory_transaction', t.id
    FROM inventory_transactions t
    JOIN io ON io.id = t.inventory_id
   WHERE t.transaction_type = 'restock'
     AND t.quantity > 0
     AND COALESCE(t.reference_type, 'manual') NOT IN ('program_return', 'cooperative_offer')

  UNION ALL
  -- 2. PROGRAM: Free Distribution benefit handed out (linked to farmer batch if Harvested Produce).
  SELECT 'dist:' || pm.id::text, 'program', 'program_distribution', 'outgoing',
         pm.distributed_at, TRUE,
         COALESCE(pm.distributed_item_name, io.item_name), io.category,
         pm.quantity_given::numeric, COALESCE(pm.distributed_unit, io.unit),
         pm.inventory_item_id, io.origin,
         NULL::text, 'cooperative',
         f.full_name, 'farmer',
         COALESCE(f.full_name, CASE WHEN io.from_farmer THEN io.origin END),
         cp.program_name,
         NULL::text, ib.batch_number, NULL::text, NULL::text,
         'program_member', pm.id
    FROM program_members pm
    JOIN cooperative_programs cp ON cp.id = pm.program_id
    LEFT JOIN io ON io.id = pm.inventory_item_id
    LEFT JOIN nm f ON f.user_id = pm.farmer_id
    LEFT JOIN harvest_records hr ON hr.source_program_member_id = pm.id
    LEFT JOIN inventory_batches ib ON ib.harvest_record_id = hr.id
   WHERE pm.distributed_at IS NOT NULL
     AND COALESCE(pm.quantity_given, 0) > 0

  UNION ALL
  -- 3. OFFER TO COOPERATIVE: farmer harvest received into Cooperative Inventory.
  SELECT 'offer:' || o.id::text, 'offer', 'cooperative_purchase', 'incoming',
         b.received_at, TRUE,
         io.item_name, io.category, b.original_quantity::numeric, b.unit,
         b.inventory_id, io.origin,
         COALESCE(b.source_farmer_name, f.full_name), 'farmer',
         NULL::text, 'cooperative',
         COALESCE(b.source_farmer_name, f.full_name),
         NULL::text,
         'OFFER-' || upper(left(replace(o.id::text, '-', ''), 8)),
         b.source_batch_number, NULL::text, o.status,
         'cooperative_offer', o.id
    FROM cooperative_harvest_batches b
    JOIN cooperative_purchase_offers o ON o.id = b.offer_id
    JOIN io ON io.id = b.inventory_id
    LEFT JOIN nm f ON f.user_id = o.farmer_id

  UNION ALL
  -- 4a. CONSUMER: Cooperative Product Sales order (member buys cooperative stock).
  SELECT 'coop-order:' || p.id::text, 'consumer', 'cooperative_sale', 'outgoing',
         COALESCE(p.completed_at, p.requested_at), (p.status = 'completed'),
         COALESCE(p.item_name, io.item_name), io.category,
         p.quantity::numeric, COALESCE(p.unit, io.unit),
         pp.inventory_item_id, io.origin,
         NULL::text, 'cooperative',
         f.full_name, 'farmer',
         CASE WHEN io.from_farmer THEN io.origin END,
         COALESCE(p.program_name, cp.program_name),
         p.order_number, NULL::text,
         p.fulfillment_method, p.status,
         'program_purchase', p.id
    FROM program_product_purchases p
    JOIN program_products pp ON pp.id = p.product_id
    LEFT JOIN io ON io.id = pp.inventory_item_id
    LEFT JOIN cooperative_programs cp ON cp.id = p.program_id
    LEFT JOIN nm f ON f.user_id = p.farmer_id
   WHERE p.status <> 'cancelled'

  UNION ALL
  -- 4b. CONSUMER: Farmer Marketplace order.
  SELECT 'order:' || o.id::text, 'consumer', 'marketplace_sale', 'outgoing',
         COALESCE(o.received_at, o.created_at), (o.status = 'completed'),
         l.crop_name,
         (SELECT cm.category FROM crop_master cm WHERE lower(cm.crop_name) = lower(l.crop_name) LIMIT 1),
         o.quantity_kg::numeric, COALESCE(NULLIF(o.unit, ''), 'kg'),
         NULL::uuid, sf.full_name,
         sf.full_name, 'farmer',
         bf.full_name, COALESCE(rl.role::text, 'buyer'),
         sf.full_name,
         NULL::text,
         o.order_number, ib.batch_number,
         COALESCE(o.fulfillment_method, 'pickup'), o.status,
         'order', o.id
    FROM orders o
    JOIN marketplace_listings l ON l.id = o.listing_id
    LEFT JOIN inventory_batches ib ON ib.id = l.inventory_batch_id
    LEFT JOIN nm sf ON sf.user_id = l.farmer_id
    LEFT JOIN nm bf ON bf.user_id = o.buyer_id
    LEFT JOIN rl ON rl.user_id = o.buyer_id
   WHERE o.status NOT IN ('cancelled', 'rejected')

  UNION ALL
  -- 4c. CONSUMER: DA-AMAD Ginger Market Linking completed sales.
  SELECT 'ml-sale:' || mls.id::text, 'consumer', 'market_linking_sale', 'outgoing',
         mls.completed_at, TRUE,
         COALESCE(ib.crop_name, mlp.crop_name, 'Ginger'),
         (SELECT cm.category FROM crop_master cm WHERE lower(cm.crop_name) = lower(COALESCE(ib.crop_name, mlp.crop_name, 'Ginger')) LIMIT 1),
         mls.confirmed_volume_kg::numeric,
         COALESCE(NULLIF(mlp.unit, ''), NULLIF(ib.unit, ''), 'kg'),
         NULL::uuid, sf.full_name,
         sf.full_name, 'farmer',
         COALESCE(NULLIF(btrim(mls.buyer_name), ''), 'Buyer'), 'buyer',
         sf.full_name,
         'DA-AMAD Market Linking',
         'ML-' || upper(left(replace(mls.program_id::text, '-', ''), 8)),
         ib.batch_number,
         NULL::text, 'completed',
         'market_linking_sale', mls.id
    FROM market_linking_sales mls
    JOIN market_linking_programs mlp ON mlp.id = mls.program_id
    LEFT JOIN inventory_batches ib ON ib.id = COALESCE(mls.inventory_batch_id, mlp.inventory_batch_id)
    LEFT JOIN nm sf ON sf.user_id = mlp.farmer_id

  UNION ALL
  -- 4d. CONSUMER: Farmer Informal (off-app) sales.
  SELECT 'informal:' || isale.id::text, 'consumer', 'informal_sale', 'outgoing',
         isale.sale_date, TRUE,
         COALESCE(ib.crop_name, isale.crop_name),
         (SELECT cm.category FROM crop_master cm WHERE lower(cm.crop_name) = lower(COALESCE(ib.crop_name, isale.crop_name)) LIMIT 1),
         isale.quantity_kg::numeric,
         COALESCE(NULLIF(isale.unit, ''), NULLIF(ib.unit, ''), 'kg'),
         NULL::uuid, sf.full_name,
         sf.full_name, 'farmer',
         COALESCE(NULLIF(btrim(isale.buyer_name), ''), 'Direct Buyer'), 'buyer',
         sf.full_name,
         NULL::text,
         'INF-' || upper(left(replace(isale.id::text, '-', ''), 8)),
         ib.batch_number,
         NULL::text, 'completed',
         'informal_sale', isale.id
    FROM informal_sales isale
    LEFT JOIN inventory_batches ib ON ib.id = isale.inventory_batch_id
    LEFT JOIN nm sf ON sf.user_id = isale.farmer_id

  UNION ALL
  -- 5a. OTHER: Cooperative inventory items issued to a Farmer on a loan.
  SELECT 'tx:' || t.id::text, 'other', 'loan_issue', 'outgoing',
         t.created_at, TRUE,
         io.item_name, io.category, abs(t.quantity)::numeric, io.unit, io.id, io.origin,
         NULL::text, 'cooperative',
         f.full_name, 'farmer',
         CASE WHEN io.from_farmer THEN io.origin END,
         NULL::text,
         fl.reference_no, NULL::text, NULL::text, NULL::text,
         'loan', fl.id
    FROM inventory_transactions t
    JOIN farmer_loans fl ON fl.id = t.reference_id
    JOIN io ON io.id = t.inventory_id
    LEFT JOIN nm f ON f.user_id = fl.farmer_id
   WHERE t.transaction_type = 'loan_issued'
     AND t.reference_type = 'loan'

  UNION ALL
  -- 5b. OTHER: Rotten/Lost — Farmer harvest batches with recorded spoilage.
  SELECT 'rotten-batch:' || bsl.batch_id::text, 'other', 'rotten_lost', 'outgoing',
         COALESCE(bsl.updated_at, ib.updated_at, ib.created_at), TRUE,
         ib.crop_name,
         (SELECT cm.category FROM crop_master cm WHERE lower(cm.crop_name) = lower(ib.crop_name) LIMIT 1),
         bsl.spoiled_kg::numeric,
         COALESCE(NULLIF(ib.unit, ''), 'kg'),
         NULL::uuid, sf.full_name,
         sf.full_name, 'farmer',
         'Rotten/Lost', 'rotten_lost',
         sf.full_name,
         NULL::text,
         ib.batch_number, ib.batch_number, NULL::text, 'rotten_lost',
         'inventory_batch', ib.id
    FROM batch_shelf_life bsl
    JOIN inventory_batches ib ON ib.id = bsl.batch_id
    LEFT JOIN nm sf ON sf.user_id = ib.farmer_id
   WHERE bsl.spoiled_kg > 0

  UNION ALL
  -- 5c. OTHER: Rotten/Lost — Cooperative inventory spoilage / write-off adjustments.
  SELECT 'tx-loss:' || t.id::text, 'other', 'rotten_lost', 'outgoing',
         t.created_at, TRUE,
         io.item_name, io.category, abs(t.quantity)::numeric, io.unit, io.id, io.origin,
         NULL::text, 'cooperative',
         'Rotten/Lost', 'rotten_lost',
         CASE WHEN io.from_farmer THEN io.origin END,
         NULL::text, NULL::text, NULL::text, NULL::text, 'rotten_lost',
         'inventory_transaction', t.id
    FROM inventory_transactions t
    JOIN io ON io.id = t.inventory_id
   WHERE t.quantity < 0
     AND t.transaction_type IN ('spoilage', 'rotten', 'expired', 'write_off', 'adjustment')
)
SELECT r.*
  FROM rec AS r(record_key, stage, record_type, direction, occurred_at, is_confirmed,
                item_name, category, quantity, unit, inventory_id, item_source,
                from_name, from_role, to_name, to_role, farmer_name, program_name,
                reference_label, batch_number, fulfillment_method, fulfillment_status,
                ref_type, ref_id)
 WHERE public.is_staff()
   AND (p_from IS NULL OR r.occurred_at >= p_from)
   AND (p_to   IS NULL OR r.occurred_at <  p_to)
 ORDER BY r.occurred_at DESC, r.record_key;
$$;

REVOKE ALL ON FUNCTION public._supply_chain_records_base(timestamptz, timestamptz) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.get_supply_chain_records(
  p_from timestamptz DEFAULT NULL,
  p_to   timestamptz DEFAULT NULL
)
RETURNS TABLE (
  record_key         text,
  stage              text,
  record_type        text,
  direction          text,
  occurred_at        timestamptz,
  is_confirmed       boolean,
  item_name          text,
  category           text,
  quantity           numeric,
  unit               text,
  inventory_id       uuid,
  item_source        text,
  from_name          text,
  from_role          text,
  to_name            text,
  to_role            text,
  farmer_name        text,
  program_name       text,
  reference_label    text,
  batch_number       text,
  fulfillment_method text,
  fulfillment_status text,
  ref_type           text,
  ref_id             uuid,
  item_type          text,
  crop_name          text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT b.*,
         COALESCE(
           ci.item_type,
           CASE
             WHEN b.record_type IN ('marketplace_sale', 'market_linking_sale', 'informal_sale', 'rotten_lost')
              AND b.inventory_id IS NULL
             THEN 'harvested_produce'
           END
         ),
         COALESCE(
           cm.crop_name,
           CASE
             WHEN b.record_type IN ('marketplace_sale', 'market_linking_sale', 'informal_sale', 'rotten_lost')
              AND b.inventory_id IS NULL
             THEN b.item_name
           END
         )
    FROM public._supply_chain_records_base(p_from, p_to) AS b
    LEFT JOIN public.cooperative_inventory ci ON ci.id = b.inventory_id
    LEFT JOIN public.crop_master cm ON cm.id = ci.crop_master_id;
$$;

REVOKE ALL ON FUNCTION public.get_supply_chain_records(timestamptz, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_supply_chain_records(timestamptz, timestamptz) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_supply_chain_totals(p_year integer DEFAULT NULL)
RETURNS TABLE (incoming bigint, outgoing bigint, in_progress bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH y AS (
    SELECT COALESCE(p_year, EXTRACT(YEAR FROM (now() AT TIME ZONE 'Asia/Manila'))::integer) AS yr
  )
  SELECT
    count(*) FILTER (WHERE r.direction = 'incoming' AND r.is_confirmed),
    count(*) FILTER (WHERE r.direction = 'outgoing' AND r.is_confirmed),
    count(*) FILTER (WHERE NOT r.is_confirmed)
  FROM y
  CROSS JOIN LATERAL public.get_supply_chain_records(
    make_timestamptz(y.yr,     1, 1, 0, 0, 0, 'Asia/Manila'),
    make_timestamptz(y.yr + 1, 1, 1, 0, 0, 0, 'Asia/Manila')
  ) r;
$$;

REVOKE ALL ON FUNCTION public.get_supply_chain_totals(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_supply_chain_totals(integer) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
