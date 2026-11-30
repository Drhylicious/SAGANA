-- ============================================================================
-- SAGANA — System-Wide Audit Fix 03:
--   1. Strictly Manager-only Settings (Cooperative Details, Delivery Settings,
--      and Capital Share Settings) — Officers (Manage or View-Only) read only.
--   2. Complete Rotten/Lost Spoilage Auto-Cancellation across ALL non-completed
--      statuses and selling channels (Marketplace Orders, Offer to Cooperative,
--      DA-AMAD Market Linking; Informal Sales are already completed on insert
--      and blocked from new entries on expired/rotten batches).
--
-- EXECUTION ORDER: Run #3 (after audit_fix_01 and audit_fix_02) in the
-- Supabase SQL Editor. NOT APPLIED AUTOMATICALLY. Safe to re-run (idempotent).
-- ============================================================================

BEGIN;

-- ============================================================================
-- PART 1: STRICTLY MANAGER-ONLY SETTINGS
--   Cooperative Details, Delivery Settings, and Capital Share Settings
-- ============================================================================

-- ── 1a. Cooperative Details: save_cooperative_details() — Manager only ──────
CREATE OR REPLACE FUNCTION public.save_cooperative_details(
  p_sitio_purok    TEXT,
  p_address_notes  TEXT,
  p_latitude       DOUBLE PRECISION,
  p_longitude      DOUBLE PRECISION,
  p_contact_number TEXT
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  d                 cooperative_details%ROWTYPE;
  v_digits          TEXT;
  v_contact         TEXT := NULLIF(btrim(COALESCE(p_contact_number, '')), '');
  v_pin_changed     BOOLEAN;
  v_contact_changed BOOLEAN;
BEGIN
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'NOT_ALLOWED: Only the Manager can change the Cooperative Details.';
  END IF;

  IF (p_latitude IS NULL) <> (p_longitude IS NULL) THEN
    RAISE EXCEPTION 'The map pin needs both a latitude and a longitude.';
  END IF;

  IF v_contact IS NOT NULL THEN
    v_digits := regexp_replace(v_contact, '[^0-9]', '', 'g');
    IF length(v_digits) < 7 OR length(v_digits) > 13 THEN
      RAISE EXCEPTION 'Enter a valid contact number.';
    END IF;
    IF EXISTS (
      SELECT 1
        FROM user_information ui
        JOIN user_roles ur ON ur.user_id = ui.user_id
       WHERE ur.role IN ('admin', 'officer')
         AND ui.phone_number IS NOT NULL
         AND length(regexp_replace(ui.phone_number, '[^0-9]', '', 'g')) >= 7
         AND right(regexp_replace(ui.phone_number, '[^0-9]', '', 'g'), 10) = right(v_digits, 10)
    ) THEN
      RAISE EXCEPTION 'PERSONAL_NUMBER: This is the phone number of a Manager or Officer account. Enter the cooperative''s own number.';
    END IF;
  END IF;

  SELECT * INTO d FROM cooperative_details WHERE id FOR UPDATE;
  v_pin_changed     := (d.latitude, d.longitude) IS DISTINCT FROM (p_latitude, p_longitude);
  v_contact_changed := d.contact_number IS DISTINCT FROM v_contact;

  UPDATE cooperative_details
     SET sitio_purok            = NULLIF(btrim(COALESCE(p_sitio_purok, '')), ''),
         address_notes          = NULLIF(btrim(COALESCE(p_address_notes, '')), ''),
         latitude               = p_latitude,
         longitude              = p_longitude,
         contact_number         = v_contact,
         contact_is_placeholder = (v_contact IS NULL),
         contact_verified_at    = CASE WHEN v_contact_changed THEN NULL ELSE contact_verified_at END,
         contact_verified_by    = CASE WHEN v_contact_changed THEN NULL ELSE contact_verified_by END,
         updated_by             = auth.uid()
   WHERE id;

  -- Changing the map pin or official contact number switches Delivery off until re-verified.
  IF v_pin_changed OR v_contact_changed THEN
    UPDATE delivery_settings
       SET delivery_enabled = FALSE,
           updated_by       = auth.uid(),
           updated_at       = NOW()
     WHERE id AND delivery_enabled;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.save_cooperative_details(TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_cooperative_details(TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TEXT) TO authenticated;

-- ── 1b. Cooperative Details: verify_cooperative_contact() — Manager only ────
CREATE OR REPLACE FUNCTION public.verify_cooperative_contact()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  d cooperative_details%ROWTYPE;
BEGIN
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'NOT_ALLOWED: Only the Manager can verify the cooperative contact number.';
  END IF;

  SELECT * INTO d FROM cooperative_details WHERE id FOR UPDATE;
  IF d.contact_number IS NULL OR d.contact_is_placeholder THEN
    RAISE EXCEPTION 'Enter the official contact number first.';
  END IF;

  UPDATE cooperative_details
     SET contact_verified_at = NOW(),
         contact_verified_by = auth.uid(),
         updated_by          = auth.uid()
   WHERE id;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_cooperative_contact() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.verify_cooperative_contact() TO authenticated;

-- ── 1c. Delivery Settings: save_delivery_fee_bands() — Manager only ─────────
CREATE OR REPLACE FUNCTION public.save_delivery_fee_bands(
  p_bands   jsonb,
  p_is_demo boolean DEFAULT FALSE
) RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  r          RECORD;
  v_prev_max NUMERIC := NULL;
  v_version  INTEGER;
  v_n        INTEGER := 0;
BEGIN
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'NOT_ALLOWED: Only the Manager can change the delivery fee rates.';
  END IF;

  IF p_bands IS NULL OR jsonb_typeof(p_bands) <> 'array' OR jsonb_array_length(p_bands) = 0 THEN
    RAISE EXCEPTION 'BANDS_INVALID: Add at least one distance band.';
  END IF;

  FOR r IN
    SELECT (b ->> 'min_km')::numeric AS min_km,
           (b ->> 'max_km')::numeric AS max_km,
           (b ->> 'fee')::numeric    AS fee
      FROM jsonb_array_elements(p_bands) b
     ORDER BY (b ->> 'min_km')::numeric
  LOOP
    v_n := v_n + 1;
    IF r.min_km IS NULL OR r.max_km IS NULL OR r.fee IS NULL OR r.max_km <= r.min_km OR r.fee < 0 THEN
      RAISE EXCEPTION 'BANDS_INVALID: Each band needs a start, a larger end and a fee of zero or more.';
    END IF;
    IF v_prev_max IS NULL AND r.min_km <> 0 THEN
      RAISE EXCEPTION 'BANDS_INVALID: The first band must start at 0 km.';
    END IF;
    IF v_prev_max IS NOT NULL AND r.min_km <> v_prev_max THEN
      RAISE EXCEPTION 'BANDS_INVALID: Bands must follow each other with no gap and no overlap (a band starts where the last one ends).';
    END IF;
    v_prev_max := r.max_km;
  END LOOP;

  SELECT COALESCE(max(set_version), 0) + 1 INTO v_version FROM delivery_fee_bands;
  UPDATE delivery_fee_bands SET is_current = FALSE WHERE is_current;
  INSERT INTO delivery_fee_bands (set_version, min_km, max_km, fee, is_demo, is_current, created_by)
  SELECT v_version,
         (b ->> 'min_km')::numeric,
         (b ->> 'max_km')::numeric,
         (b ->> 'fee')::numeric,
         COALESCE(p_is_demo, FALSE),
         TRUE,
         auth.uid()
    FROM jsonb_array_elements(p_bands) b;

  UPDATE delivery_settings
     SET delivery_enabled = FALSE,
         updated_by       = auth.uid(),
         updated_at       = NOW()
   WHERE id AND delivery_enabled;

  RETURN v_version;
END;
$$;
REVOKE ALL ON FUNCTION public.save_delivery_fee_bands(jsonb, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_delivery_fee_bands(jsonb, boolean) TO authenticated;

-- ── 1d. Delivery Settings: set_delivery_enabled() — Manager only ────────────
CREATE OR REPLACE FUNCTION public.set_delivery_enabled(p_enabled boolean)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_missing text[];
  s         delivery_settings%ROWTYPE;
BEGIN
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'NOT_ALLOWED: Only the Manager can switch Delivery on or off.';
  END IF;

  SELECT * INTO s FROM delivery_settings WHERE id FOR UPDATE;
  IF p_enabled THEN
    v_missing := public._delivery_missing();
    IF COALESCE(array_length(v_missing, 1), 0) > 0 THEN
      RAISE EXCEPTION 'DELIVERY_NOT_READY: Delivery cannot be switched on yet. Still missing: %',
        array_to_string(v_missing, ', ');
    END IF;
  ELSIF NOT s.pickup_enabled THEN
    RAISE EXCEPTION 'ONE_METHOD_REQUIRED: Delivery cannot be switched off while Pickup is off. Switch Pickup on first.';
  END IF;

  UPDATE delivery_settings
     SET delivery_enabled = p_enabled,
         enabled_at       = CASE WHEN p_enabled THEN NOW() ELSE enabled_at END,
         enabled_by       = CASE WHEN p_enabled THEN auth.uid() ELSE enabled_by END,
         updated_by       = auth.uid(),
         updated_at       = NOW()
   WHERE id;
END;
$$;
REVOKE ALL ON FUNCTION public.set_delivery_enabled(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_delivery_enabled(boolean) TO authenticated;

-- ── 1e. Delivery Settings: set_pickup_enabled() — Manager only ──────────────
CREATE OR REPLACE FUNCTION public.set_pickup_enabled(p_enabled boolean)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  s delivery_settings%ROWTYPE;
BEGIN
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'NOT_ALLOWED: Only the Manager can switch Pickup on or off.';
  END IF;

  SELECT * INTO s FROM delivery_settings WHERE id FOR UPDATE;
  IF NOT p_enabled AND NOT (s.delivery_enabled AND COALESCE(array_length(public._delivery_missing(), 1), 0) = 0) THEN
    RAISE EXCEPTION 'ONE_METHOD_REQUIRED: Pickup cannot be switched off while Delivery is off. Switch Delivery on first.';
  END IF;

  UPDATE delivery_settings
     SET pickup_enabled = p_enabled,
         updated_by     = auth.uid(),
         updated_at     = NOW()
   WHERE id;
END;
$$;
REVOKE ALL ON FUNCTION public.set_pickup_enabled(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_pickup_enabled(boolean) TO authenticated;

-- ── 1f. Capital Share Settings RLS + remove all Manager-only targets from Officer gate
DROP POLICY IF EXISTS "capital_share_rates: staff update" ON public.capital_share_rates;
DROP POLICY IF EXISTS "capital_share_rates: manager update" ON public.capital_share_rates;
CREATE POLICY "capital_share_rates: manager update"
  ON public.capital_share_rates FOR UPDATE
  USING (public.is_manager())
  WITH CHECK (public.is_manager());

-- Ensure no Officer module is granted write access to these Manager-only settings.
DO $$
BEGIN
  IF to_regclass('public.staff_permission_targets') IS NOT NULL THEN
    DELETE FROM public.staff_permission_targets
     WHERE (kind = 'rpc' AND name IN (
              'save_cooperative_details',
              'verify_cooperative_contact',
              'save_delivery_fee_bands',
              'set_delivery_enabled',
              'set_pickup_enabled'
            ))
        OR (kind = 'table' AND name IN (
              'capital_share_rates',
              'cooperative_details',
              'delivery_settings',
              'delivery_fee_bands'
            ));
  END IF;
END $$;

-- ============================================================================
-- PART 2: SPOILAGE (ROTTEN OR LOST) AUTO-CANCELLATION ACROSS ALL NON-COMPLETED
--         STATUSES & TRANSACTION CHANNELS
-- ============================================================================

-- ── 2a. Marketplace Orders transition trigger: allow rotten cancel from ANY non-completed status
CREATE OR REPLACE FUNCTION public._orders_require_receipt()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_method TEXT;
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;

  -- When a harvest batch is marked Rotten or Lost, cancel ANY order not yet Completed
  -- (pending, approved, ready_for_pickup, out_for_delivery, delivered).
  IF NEW.status = 'cancelled'
     AND OLD.status NOT IN ('completed', 'cancelled', 'rejected')
     AND COALESCE(current_setting('sagana.shelf_rotten', true), '') = 'on' THEN
    RETURN NEW;
  END IF;

  v_method := COALESCE(NEW.fulfillment_method, 'pickup');

  IF NOT (
       (OLD.status = 'pending'          AND NEW.status IN ('approved', 'cancelled'))
    OR (OLD.status = 'approved'         AND NEW.status = 'ready_for_pickup'  AND v_method = 'pickup')
    OR (OLD.status = 'approved'         AND NEW.status = 'out_for_delivery'  AND v_method = 'delivery')
    OR (OLD.status = 'out_for_delivery' AND NEW.status = 'delivered')
    OR (OLD.status = 'ready_for_pickup' AND NEW.status = 'completed'         AND v_method = 'pickup')
    OR (OLD.status = 'delivered'        AND NEW.status = 'completed')
  ) THEN
    RAISE EXCEPTION 'An order cannot move from % to % (% order).', OLD.status, NEW.status, v_method;
  END IF;

  IF NEW.status = 'completed' THEN
    IF current_setting('sagana.order_receipt', true) IS DISTINCT FROM NEW.id::text THEN
      RAISE EXCEPTION 'An order is completed when the buyer confirms they received it (or staff complete it with a reason and a photo).';
    END IF;
    IF NEW.payment_status IS DISTINCT FROM 'paid' THEN
      RAISE EXCEPTION 'PAYMENT_NOT_RECORDED: An order is completed only after the payment is recorded.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- ── 2b. Offer to Cooperative transition trigger: allow rotten cancel from ANY non-completed status
CREATE OR REPLACE FUNCTION public._coop_offer_status_flow()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.status IS NOT DISTINCT FROM NEW.status THEN
    RETURN NEW;
  END IF;

  -- When a harvest batch is marked Rotten or Lost, cancel ANY offer not yet Completed
  -- (pending, approved, delivered).
  IF NEW.status = 'cancelled'
     AND OLD.status NOT IN ('completed', 'confirmed', 'declined', 'cancelled')
     AND COALESCE(current_setting('sagana.shelf_rotten', true), '') = 'on' THEN
    RETURN NEW;
  END IF;

  IF NOT (
       (OLD.status = 'pending'   AND NEW.status IN ('approved', 'declined', 'cancelled'))
    OR (OLD.status = 'approved'  AND NEW.status = 'delivered')
    OR (OLD.status = 'delivered' AND NEW.status = 'completed')
  ) THEN
    RAISE EXCEPTION 'An offer cannot move from % to %.', OLD.status, NEW.status;
  END IF;
  RETURN NEW;
END;
$$;

-- ── 2c. Market Linking triggers: permit rotten-batch cancellation cleanly ───
CREATE OR REPLACE FUNCTION public.guard_market_linking_cancel()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.status = 'cancelled' AND OLD.status IS DISTINCT FROM 'cancelled'
     AND auth.uid() IS NOT NULL
     AND COALESCE(current_setting('sagana.ml_cancel_ok', true), '') <> '1'
     AND COALESCE(current_setting('sagana.shelf_rotten', true), '') <> 'on' THEN
    RAISE EXCEPTION 'A Market Linking request can only be cancelled after the farmer asks and the cooperative approves.';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_market_linking_sale()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;

  IF NEW.status = 'buyer_found' THEN
    IF NEW.buyer_name IS NULL OR btrim(NEW.buyer_name) = '' THEN
      RAISE EXCEPTION 'Enter the buyer''s name before recording a buyer.';
    END IF;
  ELSIF NEW.status = 'completed' THEN
    IF COALESCE(current_setting('sagana.shelf_rotten', true), '') <> 'on'
       AND (NEW.price_per_kg IS NULL OR NEW.price_per_kg <= 0) THEN
      RAISE EXCEPTION 'The agreed price per kg must be set (greater than 0) before a sale is completed.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- ── 2d. Canonical report_batch_rotten(): cancel ALL non-completed transactions
CREATE OR REPLACE FUNCTION public.report_batch_rotten(
  p_batch_id UUID,
  p_note     TEXT DEFAULT NULL
) RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid               UUID := auth.uid();
  v_role              TEXT;
  v_status            TEXT;
  b                   inventory_batches%ROWTYPE;
  l                   marketplace_listings%ROWTYPE;
  o                   RECORD;
  cpo                 RECORD;
  ml                  RECORD;
  v_released          NUMERIC := 0;
  v_listing_cancel_kg NUMERIC := 0;
  v_listing_rotten_kg NUMERIC := 0;
  v_kept_kg           NUMERIC := 0;
  v_loss              NUMERIC := 0;
  v_adjusted          NUMERIC := 0;
  v_name              TEXT;
  v_buyer_role        TEXT;
  v_buyer_route       TEXT;
  v_cancelled_orders  INTEGER := 0;
  v_cancelled_offers  INTEGER := 0;
  v_cancelled_ml      INTEGER := 0;
  v_note_clean        TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_cancel_note       TEXT;
  v_extra_parts       TEXT[] := ARRAY[]::TEXT[];
  v_staff_body        TEXT;
  v_ml_buyer_info     TEXT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT role, status INTO v_role, v_status FROM user_roles WHERE user_id = v_uid;
  IF v_role IS DISTINCT FROM 'farmer' OR v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Only an active Farmer account can report a loss.';
  END IF;

  SELECT * INTO b FROM inventory_batches WHERE id = p_batch_id AND farmer_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This batch was not found in your inventory.';
  END IF;

  SELECT full_name INTO v_name FROM user_information WHERE user_id = v_uid;

  v_cancel_note :=
    'Cancelled because the harvest batch (' || b.crop_name || ', ' || b.batch_number ||
    ') was marked as Rotten or Lost.' ||
    CASE WHEN v_note_clean IS NOT NULL THEN ' Farmer note: ' || v_note_clean ELSE '' END;

  PERFORM set_config('sagana.shelf_rotten', 'on', true);

  -- 1) MARKETPLACE ORDERS: cancel EVERY order that is not yet Completed
  --    (pending, approved, ready_for_pickup, out_for_delivery, delivered).
  FOR l IN
    SELECT * FROM marketplace_listings
     WHERE inventory_batch_id = b.id
       AND status IN ('pending_review', 'approved', 'sold', 'withdrawn')
       FOR UPDATE
  LOOP
    v_listing_cancel_kg := 0;

    FOR o IN
      SELECT ord.id, ord.buyer_id, ord.quantity_kg, ord.order_number, ord.status
        FROM orders ord
       WHERE ord.listing_id = l.id
         AND ord.status NOT IN ('completed', 'cancelled', 'rejected')
         FOR UPDATE
    LOOP
      UPDATE orders
         SET status       = 'cancelled',
             cancelled_by = 'farmer',
             notes        = v_cancel_note
       WHERE id = o.id;

      v_listing_cancel_kg := v_listing_cancel_kg + o.quantity_kg;
      v_cancelled_orders  := v_cancelled_orders + 1;

      SELECT ur.role INTO v_buyer_role FROM user_roles ur WHERE ur.user_id = o.buyer_id LIMIT 1;
      v_buyer_route := CASE
        WHEN v_buyer_role = 'farmer' THEN '/farmer/profile/orders/detail'
        ELSE '/buyer/orders/detail'
      END;

      INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap, route_extra)
      VALUES (
        o.buyer_id,
        'order',
        'Order Cancelled — Harvest Marked Rotten or Lost',
        'Your order ' || COALESCE(o.order_number, '') ||
          CASE WHEN COALESCE(o.order_number, '') <> '' THEN ' ' ELSE '' END ||
          'for ' || b.crop_name || ' (' || o.quantity_kg || ' ' || COALESCE(b.unit, 'kg') ||
          ') was automatically cancelled because the harvest batch (' || b.batch_number ||
          ') was marked as Rotten or Lost.' ||
          CASE WHEN v_note_clean IS NOT NULL THEN ' Farmer note: ' || v_note_clean ELSE '' END ||
          ' Please choose another available product.',
        FALSE,
        NOW(),
        v_buyer_route,
        o.id::text
      );
    END LOOP;

    v_listing_rotten_kg := COALESCE(l.remaining_kg, 0) + v_listing_cancel_kg;

    IF l.status IN ('pending_review', 'approved') OR v_listing_rotten_kg > 0 THEN
      -- Only already-Completed orders remain on this listing.
      SELECT COALESCE(SUM(ord.quantity_kg), 0)
        INTO v_kept_kg
        FROM orders ord
       WHERE ord.listing_id = l.id
         AND ord.status = 'completed';

      -- Cancel any pending edit or shelf-life review requests for this listing.
      UPDATE listing_edit_requests
         SET status        = 'cancelled',
             reviewed_at   = NOW(),
             review_reason = v_cancel_note
       WHERE listing_id = l.id AND status = 'pending';

      IF v_kept_kg > 0 THEN
        UPDATE marketplace_listings
           SET status       = 'sold',
               volume_kg    = v_kept_kg,
               remaining_kg = 0
         WHERE id = l.id;
      ELSE
        UPDATE marketplace_listings
           SET status       = 'withdrawn',
               remaining_kg = 0
         WHERE id = l.id;
      END IF;

      INSERT INTO listing_shelf_life (
        listing_id, farmer_id, unavailable, unavailable_since,
        discount_applied_on, discount_percent, pre_discount_price,
        rotten_at, rotten_kg
      )
      VALUES (
        l.id, v_uid, FALSE, NULL,
        NULL, NULL, NULL,
        NOW(), v_listing_rotten_kg
      )
      ON CONFLICT (listing_id) DO UPDATE
        SET unavailable         = FALSE,
            unavailable_since   = NULL,
            discount_applied_on = NULL,
            discount_percent    = NULL,
            pre_discount_price  = NULL,
            rotten_at           = NOW(),
            rotten_kg           = listing_shelf_life.rotten_kg + v_listing_rotten_kg,
            updated_at          = NOW();

      v_released := v_released + v_listing_rotten_kg;
    END IF;
  END LOOP;

  -- 2) OFFER TO COOPERATIVE: cancel EVERY offer that is not yet Completed
  --    (pending, approved, delivered) and notify cooperative staff.
  FOR cpo IN
    SELECT * FROM cooperative_purchase_offers
     WHERE inventory_batch_id = b.id
       AND status NOT IN ('completed', 'confirmed', 'declined', 'cancelled')
       FOR UPDATE
  LOOP
    UPDATE cooperative_purchase_offers
       SET status       = 'cancelled',
           admin_notes  = v_cancel_note,
           confirmed_at = COALESCE(confirmed_at, NOW())
     WHERE id = cpo.id;

    INSERT INTO cooperative_offer_events
      (offer_id, round, action, actor_role, actor_id, price_per_kg, quantity_kg, note)
    VALUES
      (cpo.id, cpo.negotiation_round, 'cancelled', 'farmer', v_uid,
       NULLIF(COALESCE(cpo.agreed_price_per_kg, cpo.current_price_per_kg, cpo.asking_price_per_kg), 0),
       cpo.offered_quantity_kg,
       v_cancel_note);

    PERFORM public.notify_staff(
      'order',
      'Cooperative Offer Cancelled — Harvest Marked Rotten or Lost',
      COALESCE(v_name, 'A farmer') || '''s cooperative offer for ' || cpo.offered_quantity_kg || ' ' ||
        COALESCE(b.unit, 'kg') || ' of ' || b.crop_name || ' (' || b.batch_number ||
        ') was automatically cancelled because the harvest batch was marked as Rotten or Lost.' ||
        CASE WHEN v_note_clean IS NOT NULL THEN ' Farmer note: ' || v_note_clean ELSE '' END,
      '/admin/marketplace/offer-to-cooperative'
    );

    v_released         := v_released + cpo.offered_quantity_kg;
    v_cancelled_offers := v_cancelled_offers + 1;
  END LOOP;

  -- 3) DA-AMAD MARKET LINKING: cancel EVERY request not yet Completed
  --    (requested, submitted, buyer_found). If partial sales were already
  --    Completed, keep the completed sales and cancel all remaining unsold stock.
  PERFORM set_config('sagana.ml_cancel_ok', '1', true);
  FOR ml IN
    SELECT * FROM market_linking_programs
     WHERE inventory_batch_id = b.id
       AND status NOT IN ('completed', 'cancelled')
       FOR UPDATE
  LOOP
    v_released     := v_released + COALESCE(ml.reserved_kg, 0);
    v_cancelled_ml := v_cancelled_ml + 1;

    IF COALESCE(ml.sold_kg, 0) > 0 THEN
      UPDATE market_linking_programs
         SET reserved_kg          = 0,
             status               = 'completed',
             completed_at         = COALESCE(completed_at, NOW()),
             cancellation_status  = 'approved',
             cancellation_reason  = v_cancel_note,
             notes                = v_cancel_note,
             cancellation_reviewed_at = NOW()
       WHERE id = ml.id;
    ELSE
      UPDATE market_linking_programs
         SET reserved_kg              = 0,
             status                   = 'cancelled',
             cancellation_status      = 'approved',
             cancellation_reason      = v_cancel_note,
             notes                    = v_cancel_note,
             cancellation_reviewed_at = NOW()
       WHERE id = ml.id;
    END IF;

    v_ml_buyer_info := CASE
      WHEN NULLIF(btrim(COALESCE(ml.buyer_name, '')), '') IS NOT NULL THEN
        ' Affected buyer: ' || btrim(ml.buyer_name) ||
        CASE WHEN NULLIF(btrim(COALESCE(ml.buyer_contact, '')), '') IS NOT NULL
             THEN ' (' || btrim(ml.buyer_contact) || ')'
             ELSE '' END || '.'
      ELSE ''
    END;

    PERFORM public.notify_staff(
      'order',
      'Market Linking Cancelled — Harvest Marked Rotten or Lost',
      COALESCE(v_name, 'A farmer') || '''s Market Linking request for ' || b.crop_name ||
        ' (' || b.batch_number || ') was automatically cancelled because the harvest batch was marked as Rotten or Lost.' ||
        v_ml_buyer_info ||
        CASE WHEN v_note_clean IS NOT NULL THEN ' Farmer note: ' || v_note_clean ELSE '' END,
      '/admin/marketplace/market-linking'
    );
  END LOOP;
  PERFORM set_config('sagana.ml_cancel_ok', '0', true);

  -- 4) Reconcile ALL remaining uncompleted batch stock into adjusted_kg & spoiled_kg.
  --    (Informal Sales are already completed upon entry and remain in b.sold_kg.)
  v_loss := round(
    GREATEST(b.quantity_kg - b.sold_kg - b.adjusted_kg, 0),
    2
  );
  IF v_loss <= 0 AND (v_cancelled_orders + v_cancelled_offers + v_cancelled_ml) = 0 THEN
    PERFORM set_config('sagana.shelf_rotten', 'off', true);
    RAISE EXCEPTION 'Nothing is left in this batch to report as a loss.';
  END IF;

  IF v_loss > 0 THEN
    v_adjusted := b.adjusted_kg + v_loss;
    UPDATE inventory_batches
       SET available_kg = 0,
           adjusted_kg  = v_adjusted,
           status       = CASE WHEN b.sold_kg + v_adjusted >= b.quantity_kg THEN 'sold_out' ELSE 'reserved' END
     WHERE id = b.id;

    UPDATE stock_movements
       SET note = 'Reported as rotten/lost'
     WHERE batch_id = b.id AND txid = txid_current() AND movement_type = 'adjusted';

    INSERT INTO batch_shelf_life (batch_id, farmer_id, spoiled_kg, spoiled_at, hold)
    VALUES (b.id, v_uid, v_loss, NOW(), FALSE)
    ON CONFLICT (batch_id) DO UPDATE
      SET spoiled_kg   = batch_shelf_life.spoiled_kg + EXCLUDED.spoiled_kg,
          spoiled_at   = NOW(),
          hold         = FALSE,
          notified_for = batch_shelf_life.expires_on,
          updated_at   = NOW();

    PERFORM public._shelf_life_event(b.id, 'reported_rotten', NULL, v_loss, NULL, NULL, NULL, NULL, NULL, v_note_clean);
  END IF;

  IF v_cancelled_orders > 0 THEN
    v_extra_parts := array_append(v_extra_parts, v_cancelled_orders || ' Marketplace order(s)');
  END IF;
  IF v_cancelled_offers > 0 THEN
    v_extra_parts := array_append(v_extra_parts, v_cancelled_offers || ' Offer(s) to Cooperative');
  END IF;
  IF v_cancelled_ml > 0 THEN
    v_extra_parts := array_append(v_extra_parts, v_cancelled_ml || ' Market Linking request(s)');
  END IF;

  v_staff_body := COALESCE(v_name, 'A farmer') || ' marked ' || v_loss || ' ' || COALESCE(b.unit, 'kg') || ' of ' ||
    b.crop_name || ' (' || b.batch_number || ') as Rotten or Lost.';
  IF cardinality(v_extra_parts) > 0 THEN
    v_staff_body := v_staff_body || ' Automatically cancelled: ' || array_to_string(v_extra_parts, ', ') || '.';
  END IF;
  IF v_note_clean IS NOT NULL THEN
    v_staff_body := v_staff_body || ' Farmer note: ' || v_note_clean;
  END IF;

  PERFORM public.notify_staff('listing', 'Harvest Marked Rotten or Lost', v_staff_body, '/admin/reports');

  PERFORM set_config('sagana.shelf_rotten', 'off', true);
  RETURN v_loss;
END;
$$;
REVOKE ALL ON FUNCTION public.report_batch_rotten(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_batch_rotten(UUID, TEXT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
