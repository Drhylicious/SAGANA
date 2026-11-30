-- ============================================================================
-- SAGANA — System-Wide Audit Fix 01: Live Production Blockers & Security
--
-- EXECUTION ORDER: Run #1 of 2 in the Supabase SQL Editor (before audit_fix_02).
-- NOT APPLIED AUTOMATICALLY. Safe to re-run (idempotent).
--
-- FIXES INCLUDED:
--   [C1] _trg_order_program_share(): replace non-existent NEW.total_amount
--        with NEW.total_price so Marketplace order completion stops crashing.
--   [C2] record_program_share_payment(): replace non-existent
--        public.has_module_access() with public.is_staff() AND
--        public.staff_can_manage('dashboard'), attach Staff Accountability
--        audit trigger on program_sale_shares, and notify the farmer.
--   [C3] get_program_history(): fix wrong column names (actor_name/actor_role
--        on admin_activity_log, submitted_at on program_enrollment_requests)
--        and restore member_removed entries.
--   [C4] membership_documents storage bucket: set public = false and restrict
--        SELECT RLS to document owner or cooperative staff (blocks Buyers and
--        other Farmers from listing/downloading applicants' Valid IDs).
--   [H1] _supply_chain_records_base(): CREATE OR REPLACE (preserving
--        get_supply_chain_totals dependency), include 'written_off' cooperative
--        spoilage, exclude generic 'adjustment' from Rotten/Lost, and remove
--        hardcoded 'Ginger' fallback.
--   [H2] get_program_distribution_summary(): check real market_linking_programs
--        statuses ('requested', 'submitted', 'buyer_found').
--   [H3] submit_loan_request(): remove obsolete query to dropped
--        program_failure_resolutions table / distribution_outcome column.
--   [H5] resolve_broadcast_recipients(): filter user_roles.status = 'active'
--        for outstanding_loans, specific_crop, specific_farmer, specific_buyer.
-- ============================================================================

BEGIN;

-- ── [C1] Fix Marketplace order completion trigger (NEW.total_price) ──────────
CREATE OR REPLACE FUNCTION public._trg_order_program_share()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_batch_id UUID;
  v_price    NUMERIC;
  v_gross    NUMERIC;
BEGIN
  IF NEW.status = 'completed' AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'completed') THEN
    SELECT ml.inventory_batch_id, ml.price_per_kg
      INTO v_batch_id, v_price
      FROM public.marketplace_listings ml
     WHERE ml.id = NEW.listing_id;

    v_gross := COALESCE(NEW.total_price, COALESCE(NEW.quantity_kg, 0) * COALESCE(v_price, 0));
    PERFORM public._record_program_share_for_batch(
      v_batch_id,
      'marketplace',
      NEW.id,
      NEW.quantity_kg,
      v_gross
    );
  END IF;
  RETURN NEW;
END;
$$;

-- ── [C2] Fix record_program_share_payment() + audit + farmer notice ──────────
CREATE OR REPLACE FUNCTION public.record_program_share_payment(
  p_share_id UUID,
  p_notes    TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row       public.program_sale_shares%ROWTYPE;
  v_prog_name TEXT;
BEGIN
  IF NOT (public.is_staff() AND public.staff_can_manage('dashboard')) THEN
    RAISE EXCEPTION 'Only the Manager or an Officer with Dashboard Manage access can record program share payments.';
  END IF;

  SELECT * INTO v_row FROM public.program_sale_shares WHERE id = p_share_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Program share record not found.';
  END IF;
  IF v_row.status = 'paid' THEN
    RAISE EXCEPTION 'This cooperative share has already been marked as paid.';
  END IF;

  UPDATE public.program_sale_shares
     SET status      = 'paid',
         paid_at     = NOW(),
         recorded_by = auth.uid(),
         notes       = COALESCE(NULLIF(btrim(p_notes), ''), notes)
   WHERE id = p_share_id;

  SELECT cp.program_name INTO v_prog_name
    FROM public.cooperative_programs cp
   WHERE cp.id = v_row.program_id;

  INSERT INTO public.notifications (user_id, type, title, body, is_read, route_on_tap)
  VALUES (
    v_row.farmer_id,
    'program',
    'Cooperative Share Recorded',
    'Your cooperative share payment of ₱' || to_char(v_row.amount_owed, 'FM999,999,990.00') ||
      ' for ' || COALESCE(v_prog_name, 'your program') || ' has been marked as paid.',
    FALSE,
    '/farmer/profile/programs/enrolled'
  );
END;
$$;
REVOKE ALL ON FUNCTION public.record_program_share_payment(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_program_share_payment(UUID, TEXT) TO authenticated;

DO $$
BEGIN
  IF to_regclass('public.staff_permission_targets') IS NOT NULL THEN
    INSERT INTO public.staff_permission_targets (kind, name, module)
    VALUES
      ('rpc',   'record_program_share_payment', 'dashboard'),
      ('table', 'program_sale_shares',          'dashboard')
    ON CONFLICT (kind, name) DO UPDATE SET module = EXCLUDED.module;
  END IF;

  IF to_regclass('public.program_sale_shares') IS NOT NULL
     AND to_regprocedure('public.audit_staff_change()') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_audit_staff_change ON public.program_sale_shares;
    CREATE TRIGGER trg_audit_staff_change
      AFTER INSERT OR UPDATE OR DELETE ON public.program_sale_shares
      FOR EACH ROW EXECUTE FUNCTION public.audit_staff_change('programs', '');
  END IF;
END $$;

-- ── [H2] Fix get_program_distribution_summary() market linking statuses ──────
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
             'distributed_qty', round(COALESCE(pm.quantity_given, ib.quantity_kg), 2),
             'available_qty', round(ib.available_kg, 2),
             'reserved_qty', round(ib.reserved_kg, 2),
             'sold_qty', round(ib.sold_kg, 2),
             'rotten_qty', round(COALESCE(bsl.spoiled_kg, 0), 2),
             'listed_qty', round(COALESCE((
               SELECT sum(ml.remaining_kg)
                 FROM public.marketplace_listings ml
                WHERE ml.inventory_batch_id = ib.id
                  AND ml.status = 'approved'
                  AND ml.remaining_kg > 0
             ), 0), 2),
             'market_linking_active', EXISTS (
               SELECT 1
                 FROM public.market_linking_programs mlp
                WHERE mlp.inventory_batch_id = ib.id
                  AND mlp.status IN ('requested', 'submitted', 'buyer_found')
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

-- ── [C3] Fix get_program_history() column names & restore member_removed ─────
CREATE OR REPLACE FUNCTION public.get_program_history(p_program_id uuid)
RETURNS TABLE(
  out_at      timestamptz,
  out_type    text,
  out_actor   text,
  out_role    text,
  out_subject text,
  out_details jsonb
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Only a Manager or Officer can read a program history';
  END IF;

  RETURN QUERY
  WITH
  prog AS (SELECT * FROM cooperative_programs WHERE id = p_program_id),
  mem AS (
    SELECT pm.id, pm.enrolled_at, pm.farmer_id, ui.full_name
    FROM program_members pm
    LEFT JOIN user_information ui ON ui.user_id = pm.farmer_id
    WHERE pm.program_id = p_program_id
  ),
  act AS (SELECT a.id FROM program_activities a WHERE a.program_id = p_program_id),
  trail AS (
    SELECT l.* FROM admin_activity_log l
    WHERE l.source = 'db'
      AND (
        (l.table_name = 'cooperative_programs' AND l.record_id = p_program_id::text)
        OR (l.table_name = 'program_members'
            AND (l.record_id IN (SELECT m.id::text FROM mem m)
                 OR l.new_values ->> 'program_id' = p_program_id::text
                 OR l.old_values ->> 'program_id' = p_program_id::text))
        OR (l.table_name = 'program_activities'
            AND (l.record_id IN (SELECT a.id::text FROM act a)
                 OR l.new_values ->> 'program_id' = p_program_id::text
                 OR l.old_values ->> 'program_id' = p_program_id::text))
      )
  )

  SELECT p.created_at, 'program_created'::text, ui.full_name, ur.role, NULL::text,
         jsonb_build_object('name', p.program_name)
  FROM prog p
  LEFT JOIN user_information ui ON ui.user_id = p.created_by
  LEFT JOIN LATERAL (
    SELECT role FROM user_roles WHERE user_id = p.created_by LIMIT 1
  ) ur ON TRUE

  UNION ALL
  SELECT t.created_at, 'program_updated'::text, t.actor_name, t.actor_role, NULL::text,
         jsonb_build_object('old', t.old_values, 'new', t.new_values)
  FROM trail t
  WHERE t.table_name = 'cooperative_programs' AND t.action_type = 'updated'

  UNION ALL
  SELECT r.submitted_at, 'enrollment_requested'::text, f.full_name, 'farmer'::text, f.full_name, '{}'::jsonb
  FROM program_enrollment_requests r
  LEFT JOIN user_information f ON f.user_id = r.farmer_id
  WHERE r.program_id = p_program_id

  UNION ALL
  SELECT r.reviewed_at, 'enrollment_declined'::text, ui.full_name, ur.role, f.full_name,
         jsonb_build_object('notes', r.admin_notes)
  FROM program_enrollment_requests r
  LEFT JOIN user_information f ON f.user_id = r.farmer_id
  LEFT JOIN user_information ui ON ui.user_id = r.reviewed_by
  LEFT JOIN LATERAL (
    SELECT role FROM user_roles WHERE user_id = r.reviewed_by LIMIT 1
  ) ur ON TRUE
  WHERE r.program_id = p_program_id AND r.status = 'rejected' AND r.reviewed_at IS NOT NULL

  UNION ALL
  SELECT m.enrolled_at, 'member_enrolled'::text,
         COALESCE(t_ins.actor_name, ui.full_name),
         COALESCE(t_ins.actor_role, ur.role),
         m.full_name, '{}'::jsonb
  FROM mem m
  LEFT JOIN LATERAL (
    SELECT t.actor_name, t.actor_role FROM trail t
    WHERE t.table_name = 'program_members' AND t.record_id = m.id::text AND t.action_type = 'created'
    ORDER BY t.created_at LIMIT 1
  ) t_ins ON TRUE
  LEFT JOIN program_enrollment_requests er
    ON er.program_id = p_program_id AND er.farmer_id = m.farmer_id AND er.status = 'approved'
  LEFT JOIN user_information ui ON ui.user_id = er.reviewed_by
  LEFT JOIN LATERAL (
    SELECT role FROM user_roles WHERE user_id = er.reviewed_by LIMIT 1
  ) ur ON TRUE

  UNION ALL
  SELECT t.created_at, 'member_removed'::text, t.actor_name, t.actor_role,
         COALESCE(f.full_name, t.reference_label), '{}'::jsonb
  FROM trail t
  LEFT JOIN user_information f
    ON f.user_id::text = COALESCE(t.old_values ->> 'farmer_id', '')
  WHERE t.table_name = 'program_members' AND t.action_type = 'deleted'

  UNION ALL
  SELECT t.created_at, 'benefit_distributed'::text, t.actor_name, t.actor_role, m.full_name,
         jsonb_build_object('quantity', t.new_values -> 'quantity_given', 'item', t.new_values -> 'distributed_item_name')
  FROM trail t
  LEFT JOIN mem m ON m.id::text = t.record_id
  WHERE t.table_name = 'program_members' AND t.action_type = 'updated'
    AND t.old_values ->> 'distributed_at' IS NULL
    AND t.new_values ->> 'distributed_at' IS NOT NULL

  UNION ALL
  SELECT t.created_at, 'activity_' || t.action_type, t.actor_name, t.actor_role,
         COALESCE(t.new_values ->> 'title', t.old_values ->> 'title'),
         jsonb_build_object('old', t.old_values, 'new', t.new_values)
  FROM trail t
  WHERE t.table_name = 'program_activities'

  ORDER BY 1 DESC;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_program_history(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_program_history(uuid) TO authenticated;

-- ── [C4] Lock down membership_documents PII bucket (private + strict RLS) ───
UPDATE storage.buckets
   SET public = FALSE
 WHERE id = 'membership_documents';

DROP POLICY IF EXISTS "Membership docs authenticated read" ON storage.objects;
DROP POLICY IF EXISTS "Membership docs owner or staff read" ON storage.objects;
CREATE POLICY "Membership docs owner or staff read"
  ON storage.objects FOR SELECT
  USING (
    bucket_id = 'membership_documents'
    AND auth.uid() IS NOT NULL
    AND (
      (storage.foldername(name))[1] = auth.uid()::text
      OR public.is_staff()
    )
  );

DROP POLICY IF EXISTS "Membership docs owner or staff upload" ON storage.objects;
CREATE POLICY "Membership docs owner or staff upload"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'membership_documents'
    AND auth.uid() IS NOT NULL
    AND (
      (storage.foldername(name))[1] = auth.uid()::text
      OR (
        (storage.foldername(name))[1] = 'staff_uploads'
        AND public.is_staff()
        AND public.staff_can_manage('members')
      )
    )
  );

DROP POLICY IF EXISTS "Membership docs owner or staff update" ON storage.objects;
CREATE POLICY "Membership docs owner or staff update"
  ON storage.objects FOR UPDATE
  USING (
    bucket_id = 'membership_documents'
    AND auth.uid() IS NOT NULL
    AND (
      (storage.foldername(name))[1] = auth.uid()::text
      OR (
        (storage.foldername(name))[1] = 'staff_uploads'
        AND public.is_staff()
        AND public.staff_can_manage('members')
      )
    )
  );

-- ── [H1] Fix Supply Chain cooperative 'written_off' spoilage (no DROP break) ─
CREATE OR REPLACE FUNCTION public._supply_chain_records_base(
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
  -- 4c. CONSUMER: DA-AMAD Market Linking completed sales (no hardcoded crop name).
  SELECT 'ml-sale:' || mls.id::text, 'consumer', 'market_linking_sale', 'outgoing',
         mls.completed_at, TRUE,
         COALESCE(ib.crop_name, mlp.crop_name, 'Produce'),
         (SELECT cm.category FROM crop_master cm WHERE lower(cm.crop_name) = lower(COALESCE(ib.crop_name, mlp.crop_name, '')) LIMIT 1),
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
  -- 5c. OTHER: Rotten/Lost — Cooperative inventory spoilage / written_off lots.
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
     AND t.transaction_type IN ('written_off', 'spoilage', 'rotten', 'expired', 'write_off')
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

-- ── [H3] Fix submit_loan_request(): drop obsolete program_failure_resolutions ─
CREATE OR REPLACE FUNCTION public.submit_loan_request(
  p_items             jsonb,
  p_notes             text DEFAULT NULL::text,
  p_idempotency_key   text DEFAULT NULL::text,
  p_program_member_id uuid DEFAULT NULL::uuid
)
RETURNS TABLE(new_request_id uuid, new_request_no text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid        UUID := auth.uid();
  v_status     TEXT;
  v_item       JSONB;
  v_inv_id     UUID;
  v_qty        NUMERIC;
  v_price      NUMERIC;
  v_available  NUMERIC;
  v_name       TEXT;
  v_unit       TEXT;
  v_total      NUMERIC := 0;
  v_seen       UUID[] := ARRAY[]::UUID[];
  v_request    UUID;
  v_no         TEXT;
  v_existing   RECORD;
  v_farmer     TEXT;
BEGIN
  PERFORM public.assert_feature_available('loan_request');
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.';
  END IF;

  SELECT ur.status INTO v_status FROM user_roles ur WHERE ur.user_id = v_uid AND ur.role = 'farmer';
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Only a farmer can request a loan.';
  END IF;
  IF v_status <> 'active' THEN
    RAISE EXCEPTION 'Only an active cooperative member can request a loan (status: %).', v_status;
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT lr.id AS id, lr.request_no AS request_no INTO v_existing
      FROM loan_requests lr
     WHERE lr.idempotency_key = p_idempotency_key AND lr.farmer_id = v_uid;
    IF FOUND THEN
      RETURN QUERY SELECT v_existing.id, v_existing.request_no;
      RETURN;
    END IF;
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Choose at least one item.';
  END IF;
  IF jsonb_array_length(p_items) > 20 THEN
    RAISE EXCEPTION 'A request can have at most 20 items.';
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_inv_id := NULLIF(v_item->>'inventoryItemId', '')::UUID;
    v_qty    := (v_item->>'quantity')::NUMERIC;

    IF v_inv_id IS NULL THEN
      RAISE EXCEPTION 'Every item must be chosen from the loan catalog.';
    END IF;
    IF v_inv_id = ANY (v_seen) THEN
      RAISE EXCEPTION 'An item can appear only once in a request.';
    END IF;
    v_seen := v_seen || v_inv_id;

    IF v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Enter a quantity greater than zero.';
    END IF;
    IF v_qty <> round(v_qty, 2) THEN
      RAISE EXCEPTION 'Use at most 2 decimal places for a quantity.';
    END IF;

    SELECT ci.item_name, ci.unit, ci.quantity_on_hand, lim.unit_price
      INTO v_name, v_unit, v_available, v_price
      FROM loan_items_master lim
      JOIN cooperative_inventory ci ON ci.id = lim.inventory_item_id
     WHERE lim.inventory_item_id = v_inv_id AND lim.is_loan_eligible AND ci.is_active
     LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'This item is not available for loans.';
    END IF;
    IF v_available <= 0 THEN
      RAISE EXCEPTION '% is out of stock.', v_name;
    END IF;
    IF v_qty > v_available THEN
      RAISE EXCEPTION 'Not enough stock for %: % % available, % requested.',
        v_name, to_char(v_available, 'FM999,999,990.##'), v_unit, to_char(v_qty, 'FM999,999,990.##');
    END IF;

    v_total := v_total + round(v_qty * v_price, 2);
  END LOOP;

  IF v_total <= 0 THEN
    RAISE EXCEPTION 'The request total must be more than zero.';
  END IF;

  INSERT INTO loan_requests AS lr (farmer_id, status, total_value, notes, idempotency_key, program_member_id)
  VALUES (v_uid, 'pending', v_total, NULLIF(btrim(COALESCE(p_notes, '')), ''), p_idempotency_key, NULL)
  RETURNING lr.id, lr.request_no INTO v_request, v_no;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_inv_id := (v_item->>'inventoryItemId')::UUID;
    v_qty    := (v_item->>'quantity')::NUMERIC;
    SELECT ci.item_name, ci.unit, lim.unit_price INTO v_name, v_unit, v_price
      FROM loan_items_master lim
      JOIN cooperative_inventory ci ON ci.id = lim.inventory_item_id
     WHERE lim.inventory_item_id = v_inv_id
     LIMIT 1;
    INSERT INTO loan_request_items
      (request_id, inventory_item_id, item_name, unit, quantity, unit_price, line_total)
    VALUES
      (v_request, v_inv_id, v_name, v_unit, v_qty, v_price, round(v_qty * v_price, 2));
  END LOOP;

  PERFORM public._wf_log('loan_request', v_request, 'submitted', NULL, 'pending', NULL,
    jsonb_build_object('total', v_total, 'items', jsonb_array_length(p_items)));

  SELECT ui.full_name INTO v_farmer FROM user_information ui WHERE ui.user_id = v_uid;
  PERFORM public.notify_staff(
    'loan',
    'New Loan Request',
    COALESCE(v_farmer, 'A farmer') || ' requested a loan (' || v_no || ') worth ₱' ||
      to_char(v_total, 'FM999,999,990.00') || '. It is waiting for your review.',
    '/admin/loans/requests'
  );

  RETURN QUERY SELECT v_request, v_no;
END;
$function$;
REVOKE ALL ON FUNCTION public.submit_loan_request(jsonb, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_loan_request(jsonb, text, text, uuid) TO authenticated;

-- ── [H5] Fix resolve_broadcast_recipients() to enforce active status ─────────
CREATE OR REPLACE FUNCTION public.resolve_broadcast_recipients(
  p_recipient_type   TEXT,
  p_recipient_filter TEXT
)
RETURNS UUID[]
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ids UUID[];
BEGIN
  CASE p_recipient_type
    WHEN 'all_members' THEN
      SELECT array_agg(user_id) INTO v_ids
      FROM user_roles WHERE role = 'farmer' AND status = 'active';
    WHEN 'all_buyers' THEN
      SELECT array_agg(user_id) INTO v_ids
      FROM user_roles WHERE role = 'buyer' AND status = 'active';
    WHEN 'outstanding_loans' THEN
      SELECT array_agg(DISTINCT fl.farmer_id) INTO v_ids
      FROM farmer_loans fl
      JOIN user_roles ur ON ur.user_id = fl.farmer_id
      WHERE fl.status <> 'paid' AND ur.role = 'farmer' AND ur.status = 'active';
    WHEN 'specific_crop' THEN
      IF p_recipient_filter IS NOT NULL AND p_recipient_filter <> '' THEN
        SELECT array_agg(DISTINCT fc.farmer_id) INTO v_ids
        FROM farmer_crops fc
        JOIN user_roles ur ON ur.user_id = fc.farmer_id
        WHERE fc.crop_name ILIKE p_recipient_filter
          AND ur.role = 'farmer' AND ur.status = 'active';
      END IF;
    WHEN 'specific_farmer' THEN
      IF p_recipient_filter IS NOT NULL AND p_recipient_filter <> '' THEN
        SELECT array_agg(ur.user_id) INTO v_ids
        FROM user_roles ur
        WHERE ur.user_id = p_recipient_filter::UUID
          AND ur.role = 'farmer' AND ur.status = 'active';
      END IF;
    WHEN 'specific_buyer' THEN
      IF p_recipient_filter IS NOT NULL AND p_recipient_filter <> '' THEN
        SELECT array_agg(ur.user_id) INTO v_ids
        FROM user_roles ur
        WHERE ur.user_id = p_recipient_filter::UUID
          AND ur.role = 'buyer' AND ur.status = 'active';
      END IF;
    ELSE
      v_ids := NULL;
  END CASE;

  RETURN v_ids;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.resolve_broadcast_recipients(TEXT, TEXT) FROM PUBLIC, anon, authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
