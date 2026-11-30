-- =============================================================================
-- SAGANA: Audit Fix 06 — DA-AMAD Market Linking & Offer to Cooperative
-- Rotten/Lost Workflow Enforcement
-- =============================================================================
-- 1. DA-AMAD Market Linking:
--    - Blocks report_batch_rotten() whenever the batch has an active
--      market_linking_programs row ('requested', 'submitted', 'buyer_found',
--      'Buyer Found', 'Waiting for Buyer'), regardless of remaining available_kg.
--    - Farmer must submit a cancellation request and wait for staff approval.
-- 2. Offer to Cooperative:
--    - Blocks report_batch_rotten() when the batch has a 'pending' offer
--      ('Needs Response' or 'Waiting for Farmer'). Farmer must decline the
--      offer first (with required decline notes).
--    - Does NOT auto-cancel 'approved' ('Accepted') or 'delivered' offers,
--      and protects their quantities from being marked rotten/lost.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.report_batch_rotten(
  p_batch_id UUID,
  p_note     TEXT DEFAULT NULL
) RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid                 UUID := auth.uid();
  v_role                TEXT;
  v_status              TEXT;
  b                     inventory_batches%ROWTYPE;
  l                     marketplace_listings%ROWTYPE;
  o                     RECORD;
  v_released            NUMERIC := 0;
  v_in_flight_kg        NUMERIC := 0;
  v_fulfillment_kg      NUMERIC := 0;
  v_active_ml_kg        NUMERIC := 0;
  v_has_active_ml       BOOLEAN := FALSE;
  v_has_pending_offer   BOOLEAN := FALSE;
  v_listing_cancel_kg   NUMERIC := 0;
  v_listing_rotten_kg   NUMERIC := 0;
  v_kept_kg             NUMERIC := 0;
  v_loss                NUMERIC := 0;
  v_adjusted            NUMERIC := 0;
  v_name                TEXT;
  v_buyer_role          TEXT;
  v_buyer_route         TEXT;
  v_cancelled_orders    INTEGER := 0;
  v_note_clean          TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_cancel_note         TEXT;
  v_staff_body          TEXT;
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

  -- 1) DA-AMAD MARKET LINKING: block if any active Market Linking entry exists.
  SELECT COALESCE(SUM(ml.reserved_kg), 0), COUNT(*) > 0
    INTO v_active_ml_kg, v_has_active_ml
    FROM market_linking_programs ml
   WHERE ml.inventory_batch_id = b.id
     AND ml.status IN ('requested', 'submitted', 'buyer_found', 'Buyer Found', 'Waiting for Buyer');

  IF v_has_active_ml THEN
    RAISE EXCEPTION 'This batch still has an active DA-AMAD Market Linking request. Submit a Market Linking cancellation request first; once staff approve it, you can record the harvest as Rotten or Lost.';
  END IF;

  -- 2) OFFER TO COOPERATIVE: block if any 'pending' offer exists
  --    (Needs Response or Waiting for Farmer). Farmer must decline first.
  SELECT EXISTS (
    SELECT 1
      FROM cooperative_purchase_offers co
     WHERE co.inventory_batch_id = b.id
       AND co.status = 'pending'
  ) INTO v_has_pending_offer;

  IF v_has_pending_offer THEN
    RAISE EXCEPTION 'This batch has an active Offer to Cooperative (Needs Response or Waiting for Farmer). Decline the offer with a reason first before recording it as Rotten or Lost.';
  END IF;

  SELECT full_name INTO v_name FROM user_information WHERE user_id = v_uid;

  v_cancel_note :=
    'Cancelled because the harvest batch (' || b.crop_name || ', ' || b.batch_number ||
    ') was marked as Rotten or Lost.' ||
    CASE WHEN v_note_clean IS NOT NULL THEN ' Farmer note: ' || v_note_clean ELSE '' END;

  PERFORM set_config('sagana.shelf_rotten', 'on', true);

  -- 3) MARKETPLACE ORDERS: cancel pre-fulfillment orders only (pending, approved).
  --    ready_for_pickup, out_for_delivery, delivered, and completed stay intact.
  FOR l IN
    SELECT * FROM marketplace_listings
     WHERE inventory_batch_id = b.id
       AND status IN ('pending_review', 'approved', 'sold')
       FOR UPDATE
  LOOP
    v_listing_cancel_kg := 0;

    FOR o IN
      SELECT ord.id, ord.buyer_id, ord.quantity_kg, ord.order_number
        FROM orders ord
       WHERE ord.listing_id = l.id
         AND ord.status IN ('pending', 'approved')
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
      SELECT COALESCE(SUM(ord.quantity_kg), 0)
        INTO v_kept_kg
        FROM orders ord
       WHERE ord.listing_id = l.id
         AND ord.status IN ('ready_for_pickup', 'out_for_delivery', 'delivered', 'completed');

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

  -- 4) Reconcile batch loss while protecting fulfillment (ready_for_pickup,
  --    out_for_delivery), Delivered orders, and Accepted/Delivered Cooperative offers.
  SELECT COALESCE(SUM(ord.quantity_kg), 0)
    INTO v_fulfillment_kg
    FROM orders ord
    JOIN marketplace_listings lst ON lst.id = ord.listing_id
   WHERE lst.inventory_batch_id = b.id
     AND ord.status IN ('ready_for_pickup', 'out_for_delivery');

  SELECT COALESCE(SUM(ord.quantity_kg), 0)
    INTO v_in_flight_kg
    FROM orders ord
    JOIN marketplace_listings lst ON lst.id = ord.listing_id
   WHERE lst.inventory_batch_id = b.id
     AND ord.status = 'delivered';

  v_in_flight_kg := v_in_flight_kg + COALESCE(v_fulfillment_kg, 0) + COALESCE((
    SELECT SUM(co.offered_quantity_kg)
      FROM cooperative_purchase_offers co
     WHERE co.inventory_batch_id = b.id
       AND co.status IN ('approved', 'delivered')
  ), 0);

  v_loss := round(
    GREATEST(b.quantity_kg - b.sold_kg - b.adjusted_kg - v_in_flight_kg, 0),
    2
  );
  IF v_loss <= 0 THEN
    PERFORM set_config('sagana.shelf_rotten', 'off', true);
    IF v_fulfillment_kg > 0 THEN
      RAISE EXCEPTION 'This batch has orders already in fulfillment (Ready for Pickup or Out for Delivery) and can no longer be reported as Rotten or Lost.';
    END IF;
    RAISE EXCEPTION 'Nothing is left in this batch to report as a loss.';
  END IF;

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

  v_staff_body := COALESCE(v_name, 'A farmer') || ' marked ' || v_loss || ' ' || COALESCE(b.unit, 'kg') || ' of ' ||
    b.crop_name || ' (' || b.batch_number || ') as Rotten or Lost.';
  IF v_cancelled_orders > 0 THEN
    v_staff_body := v_staff_body || ' Automatically cancelled: ' || v_cancelled_orders || ' Marketplace order(s).';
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
