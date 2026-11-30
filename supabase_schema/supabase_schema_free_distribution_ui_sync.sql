-- ============================================================================
-- SAGANA — Free Distribution UI Sync (Shelf-Life Unavailable + Listed Qty)
--
-- FOR YOUR REVIEW — NOT APPLIED. Run manually in Supabase SQL Editor
-- AFTER `supabase_schema_free_distribution_share.sql`,
--       `supabase_schema_shelf_life_s01_foundation.sql`, and
--       `supabase_schema_audit_fix_01_live_blockers_and_security.sql`.
-- Safe to re-run (idempotent). Wrapped in a single transaction.
--
-- WHAT THIS SCRIPT DOES:
--   Updates `public.get_program_distribution_summary(p_program_id UUID)` so:
--     1. `listed_qty` excludes listings marked `listing_shelf_life.unavailable`.
--     2. Each `member_outcomes` entry includes shelf-life status fields:
--          - `distributed_at`
--          - `shelf_life_days`
--          - `expires_on`
--          - `shelf_hold`
--          - `listing_unavailable`
--          - `is_unavailable` (remaining > 0, not rotten/lost, and past
--            configured shelf life / held / listing unavailable)
--   All existing fields and cooperative share calculations remain intact.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.get_program_distribution_summary(p_program_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dist_qty    NUMERIC := 0;
  v_sold_qty    NUMERIC := 0;
  v_unsold_qty  NUMERIC := 0;
  v_rotten_qty  NUMERIC := 0;
  v_owed        NUMERIC := 0;
  v_paid        NUMERIC := 0;
  v_unpaid      NUMERIC := 0;
  v_shares      JSONB := '[]'::jsonb;
  v_outcomes    JSONB := '[]'::jsonb;
  v_today       DATE := public._ph_today();
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Only cooperative staff can view program distribution summaries.';
  END IF;

  SELECT COALESCE(sum(pm.quantity_given), 0)
    INTO v_dist_qty
    FROM public.program_members pm
   WHERE pm.program_id = p_program_id
     AND pm.distributed_at IS NOT NULL;

  SELECT COALESCE(sum(ib.sold_kg), 0),
         COALESCE(sum(ib.available_kg + ib.reserved_kg), 0),
         COALESCE(sum(COALESCE(bsl.spoiled_kg, 0)), 0),
         COALESCE(jsonb_agg(
           jsonb_build_object(
             'program_member_id', pm.id,
             'farmer_id', pm.farmer_id,
             'farmer_name', COALESCE(ui.full_name, 'Farmer'),
             'batch_id', ib.id,
             'batch_number', ib.batch_number,
             'crop_name', ib.crop_name,
             'unit', ib.unit,
             'distributed_at', pm.distributed_at,
             'distributed_qty', round(COALESCE(pm.quantity_given, ib.quantity_kg), 2),
             'available_qty', round(ib.available_kg, 2),
             'reserved_qty', round(ib.reserved_kg, 2),
             'sold_qty', round(ib.sold_kg, 2),
             'rotten_qty', round(COALESCE(bsl.spoiled_kg, 0), 2),
             'listed_qty', round(COALESCE((
               SELECT sum(ml.remaining_kg)
                 FROM public.marketplace_listings ml
                 LEFT JOIN public.listing_shelf_life lsl ON lsl.listing_id = ml.id
                WHERE ml.inventory_batch_id = ib.id
                  AND ml.status = 'approved'
                  AND ml.remaining_kg > 0
                  AND NOT COALESCE(lsl.unavailable, FALSE)
             ), 0), 2),
             'market_linking_active', EXISTS (
               SELECT 1
                 FROM public.market_linking_programs mlp
                WHERE mlp.inventory_batch_id = ib.id
                  AND mlp.status IN ('requested', 'submitted', 'buyer_found')
             ),
             'shelf_life_days', bsl.shelf_life_days,
             'expires_on', bsl.expires_on,
             'shelf_hold', COALESCE(bsl.hold, FALSE),
             'listing_unavailable', EXISTS (
               SELECT 1
                 FROM public.marketplace_listings ml
                 JOIN public.listing_shelf_life lsl ON lsl.listing_id = ml.id
                WHERE ml.inventory_batch_id = ib.id
                  AND ml.status IN ('pending_review', 'approved')
                  AND ml.remaining_kg > 0
                  AND COALESCE(lsl.unavailable, FALSE)
             ),
             'is_unavailable', (
               (ib.available_kg + ib.reserved_kg) > 0
               AND COALESCE(bsl.spoiled_kg, 0) <= 0
               AND (
                 COALESCE(bsl.hold, FALSE)
                 OR (bsl.expires_on IS NOT NULL AND bsl.expires_on < v_today)
                 OR EXISTS (
                   SELECT 1
                     FROM public.marketplace_listings ml
                     JOIN public.listing_shelf_life lsl ON lsl.listing_id = ml.id
                    WHERE ml.inventory_batch_id = ib.id
                      AND ml.status IN ('pending_review', 'approved')
                      AND ml.remaining_kg > 0
                      AND COALESCE(lsl.unavailable, FALSE)
                 )
               )
             )
           ) ORDER BY pm.distributed_at DESC NULLS LAST
         ), '[]'::jsonb)
    INTO v_sold_qty, v_unsold_qty, v_rotten_qty, v_outcomes
    FROM public.program_members pm
    JOIN public.harvest_records hr ON hr.source_program_member_id = pm.id
    JOIN public.inventory_batches ib ON ib.harvest_record_id = hr.id
    LEFT JOIN public.batch_shelf_life bsl ON bsl.batch_id = ib.id
    LEFT JOIN public.user_information ui ON ui.user_id = pm.farmer_id
   WHERE pm.program_id = p_program_id;

  SELECT COALESCE(sum(s.amount_owed), 0),
         COALESCE(sum(CASE WHEN s.status = 'paid' THEN s.amount_owed ELSE 0 END), 0),
         COALESCE(sum(CASE WHEN s.status = 'unpaid' THEN s.amount_owed ELSE 0 END), 0),
         COALESCE(jsonb_agg(
           jsonb_build_object(
             'id', s.id,
             'program_id', s.program_id,
             'program_member_id', s.program_member_id,
             'farmer_id', s.farmer_id,
             'farmer_name', COALESCE(ui.full_name, 'Farmer'),
             'batch_id', s.batch_id,
             'crop_name', ib.crop_name,
             'unit', ib.unit,
             'sale_channel', s.sale_channel,
             'quantity_sold', s.quantity_sold,
             'gross_amount', s.gross_amount,
             'share_percent', s.share_percent,
             'amount_owed', s.amount_owed,
             'status', s.status,
             'paid_at', s.paid_at,
             'notes', s.notes,
             'created_at', s.created_at
           ) ORDER BY (s.status = 'unpaid') DESC, s.created_at DESC
         ), '[]'::jsonb)
    INTO v_owed, v_paid, v_unpaid, v_shares
    FROM public.program_sale_shares s
    LEFT JOIN public.user_information ui ON ui.user_id = s.farmer_id
    LEFT JOIN public.inventory_batches ib ON ib.id = s.batch_id
   WHERE s.program_id = p_program_id;

  RETURN jsonb_build_object(
    'distributed_qty', round(v_dist_qty, 2),
    'sold_qty',        round(v_sold_qty, 2),
    'unsold_qty',      round(v_unsold_qty, 2),
    'rotten_qty',      round(v_rotten_qty, 2),
    'total_owed',      round(v_owed, 2),
    'total_paid',      round(v_paid, 2),
    'total_unpaid',    round(v_unpaid, 2),
    'shares',          v_shares,
    'member_outcomes', v_outcomes
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_program_distribution_summary(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_program_distribution_summary(UUID) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
