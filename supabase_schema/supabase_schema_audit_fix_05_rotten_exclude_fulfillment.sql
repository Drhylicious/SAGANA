-- ============================================================================
-- SAGANA — System-Wide Audit Fix 05:
--   Exclude Fulfillment Stages (Ready for Pickup / Out for Delivery) from
--   Rotten/Lost Auto-Cancellation (Zero Data Rows Modified)
--
--   A. Marketplace Orders (Farmer & Buyer) and Cooperative Orders:
--      - Only 'pending' and 'approved' orders are auto-cancelled on Rotten/Lost.
--      - 'ready_for_pickup' and 'out_for_delivery' are fulfillment stages (the
--        produce has already been inspected/confirmed suitable). They are NOT
--        cancelled, and their stock is protected. Once all remaining stock is
--        in fulfillment/delivered/completed, the Farmer can no longer report
--        the batch as Rotten/Lost.
--      - 'delivered' and 'completed' remain untouched.
--   B. Offer to Cooperative:
--      - 'pending' (Needs Response / Waiting for Farmer) and 'approved'
--        (Accepted) are auto-cancelled on Rotten/Lost.
--      - 'delivered', 'completed', 'declined', and 'cancelled' remain untouched.
--   C. DA-AMAD Market Linking (Ginger):
--      - Requires Farmer cancellation request + Staff approval first.
--
-- SAFE TO RUN: Updates functions only. Idempotent (safe to re-run).
-- ============================================================================

BEGIN;

-- ── 1. Marketplace Orders transition trigger: only pending & approved on Rotten/Lost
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

  -- When a harvest batch is marked Rotten or Lost, only pre-fulfillment orders
  -- (pending, approved) may be auto-cancelled. Fulfillment (ready_for_pickup,
  -- out_for_delivery), Delivered, and Completed orders remain intact.
  IF NEW.status = 'cancelled'
     AND OLD.status IN ('pending', 'approved')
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

-- ── 2. Canonical report_batch_rotten():
--      - Auto-cancels pre-fulfillment Marketplace Orders (pending, approved) only.
--      - Preserves ready_for_pickup, out_for_delivery, delivered, and completed.
--      - Auto-cancels pre-delivery Offers to Cooperative (pending, approved).
--      - Preserves active DA-AMAD Market Linking requests (requires staff approval).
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
  cpo                   RECORD;
  v_released            NUMERIC := 0;
  v_in_flight_kg        NUMERIC := 0;
  v_fulfillment_kg      NUMERIC := 0;
  v_active_ml_kg        NUMERIC := 0;
  v_has_active_ml       BOOLEAN := FALSE;
  v_listing_cancel_kg   NUMERIC := 0;
  v_listing_rotten_kg   NUMERIC := 0;
  v_kept_kg             NUMERIC := 0;
  v_loss                NUMERIC := 0;
  v_adjusted            NUMERIC := 0;
  v_name                TEXT;
  v_buyer_role          TEXT;
  v_buyer_route         TEXT;
  v_cancelled_orders    INTEGER := 0;
  v_cancelled_offers    INTEGER := 0;
  v_note_clean          TEXT := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_cancel_note         TEXT;
  v_extra_parts         TEXT[] := ARRAY[]::TEXT[];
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

  SELECT full_name INTO v_name FROM user_information WHERE user_id = v_uid;

  v_cancel_note :=
    'Cancelled because the harvest batch (' || b.crop_name || ', ' || b.batch_number ||
    ') was marked as Rotten or Lost.' ||
    CASE WHEN v_note_clean IS NOT NULL THEN ' Farmer note: ' || v_note_clean ELSE '' END;

  PERFORM set_config('sagana.shelf_rotten', 'on', true);

  -- 1) MARKETPLACE ORDERS: cancel pre-fulfillment orders only (pending, approved).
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
      -- Preserve fulfillment (ready_for_pickup, out_for_delivery), Delivered, and Completed orders.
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

  -- 2) OFFER TO COOPERATIVE: cancel pre-delivery offers only (pending, approved).
  --    Delivered and Completed offers stay completely intact.
  FOR cpo IN
    SELECT * FROM cooperative_purchase_offers
     WHERE inventory_batch_id = b.id
       AND status IN ('pending', 'approved')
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

  -- 3) DA-AMAD MARKET LINKING: do NOT auto-cancel without staff approval.
  SELECT COALESCE(SUM(ml.reserved_kg), 0), COUNT(*) > 0
    INTO v_active_ml_kg, v_has_active_ml
    FROM market_linking_programs ml
   WHERE ml.inventory_batch_id = b.id
     AND ml.status IN ('requested', 'submitted', 'buyer_found');

  -- 4) Reconcile batch loss while protecting fulfillment (ready_for_pickup,
  --    out_for_delivery), Delivered orders, Delivered offers, and active Market Linking.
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
       AND co.status = 'delivered'
  ), 0) + COALESCE(v_active_ml_kg, 0);

  v_loss := round(
    GREATEST(b.quantity_kg - b.sold_kg - b.adjusted_kg - v_in_flight_kg, 0),
    2
  );
  IF v_loss <= 0 THEN
    PERFORM set_config('sagana.shelf_rotten', 'off', true);
    IF v_fulfillment_kg > 0 THEN
      RAISE EXCEPTION 'This batch has orders already in fulfillment (Ready for Pickup or Out for Delivery) and can no longer be reported as Rotten or Lost.';
    END IF;
    IF v_has_active_ml THEN
      RAISE EXCEPTION 'This batch still has an active DA-AMAD Market Linking request. Submit a Market Linking cancellation request first; once staff approve it, you can record the harvest as Rotten or Lost.';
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

  IF v_cancelled_orders > 0 THEN
    v_extra_parts := array_append(v_extra_parts, v_cancelled_orders || ' Marketplace order(s)');
  END IF;
  IF v_cancelled_offers > 0 THEN
    v_extra_parts := array_append(v_extra_parts, v_cancelled_offers || ' Offer(s) to Cooperative');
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
