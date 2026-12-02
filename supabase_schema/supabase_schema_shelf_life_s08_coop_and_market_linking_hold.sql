-- ============================================================================
-- SAGANA — Shelf-Life S08: Offer to Cooperative & DA-AMAD Market Linking Hold
-- ============================================================================
-- 1. Adds _batch_is_on_shelf_hold(batch_id) helper.
-- 2. Guards Offer to Cooperative RPCs (counter, accept, deliver) when the
--    linked harvest batch is On Hold / past shelf life.
-- 3. Adds Farmer-only cancellation request workflow for Accepted ('approved')
--    Coop Offers that expire before delivery:
--      - request_cooperative_offer_cancellation(offer_id, reason) [Farmer]
--      - approve_cooperative_offer_cancellation(offer_id)         [Staff, approve only]
-- 4. Guards DA-AMAD Market Linking RPCs (save_market_linking_buyer_details,
--    record_market_linking_sale, complete_market_linking) when the linked
--    Ginger batch is On Hold / past shelf life.
-- ============================================================================

BEGIN;

-- ═══ 1. Shared helper: is the batch currently On Hold / past shelf life? ═════
CREATE OR REPLACE FUNCTION public._batch_is_on_shelf_hold(p_batch_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN p_batch_id IS NULL THEN FALSE
    ELSE EXISTS (
      SELECT 1
      FROM public.batch_shelf_life s
      WHERE s.batch_id = p_batch_id
        AND (
          COALESCE(s.hold, FALSE)
          OR (s.expires_on IS NOT NULL AND s.expires_on < public._ph_today())
        )
    )
  END;
$$;
REVOKE ALL ON FUNCTION public._batch_is_on_shelf_hold(UUID) FROM PUBLIC, anon, authenticated;

-- ═══ 2. Offer to Cooperative: cancellation request columns & flow ═══════════
ALTER TABLE public.cooperative_purchase_offers
  ADD COLUMN IF NOT EXISTS cancellation_requested_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS cancellation_reason       TEXT;

CREATE OR REPLACE FUNCTION public._coop_offer_status_flow()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.status IS NOT DISTINCT FROM NEW.status THEN
    RETURN NEW;
  END IF;

  -- When a harvest batch is marked Rotten or Lost, only pre-delivery offers
  -- (pending, approved) may be cancelled. Delivered and Completed offers stay intact.
  IF NEW.status = 'cancelled'
     AND OLD.status IN ('pending', 'approved')
     AND COALESCE(current_setting('sagana.shelf_rotten', true), '') = 'on' THEN
    RETURN NEW;
  END IF;

  -- Staff-approved cancellation of an expired Accepted ('approved') offer.
  IF NEW.status = 'cancelled'
     AND OLD.status = 'approved'
     AND COALESCE(current_setting('sagana.coop_cancel_ok', true), '') = '1' THEN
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

-- ═══ 3. Guard Coop Offer counter / accept / deliver when On Hold ════════════
CREATE OR REPLACE FUNCTION public.counter_cooperative_offer(
  p_offer_id        UUID,
  p_price_per_kg    NUMERIC,
  p_expected_round  INTEGER,
  p_note            TEXT DEFAULT NULL
) RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_offer  RECORD;
  v_side   TEXT;
  v_round  INTEGER;
  v_name   TEXT;
BEGIN
  SELECT * INTO v_offer FROM cooperative_purchase_offers WHERE id = p_offer_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooperative offer not found.';
  END IF;

  v_side := CASE
    WHEN auth.uid() = v_offer.farmer_id THEN 'farmer'
    WHEN public.is_staff() THEN 'cooperative'
  END;
  IF v_side IS NULL THEN
    RAISE EXCEPTION 'You are not allowed to respond to this offer.';
  END IF;
  IF v_offer.status <> 'pending' THEN
    RAISE EXCEPTION 'This negotiation is already closed.';
  END IF;
  IF public._batch_is_on_shelf_hold(v_offer.inventory_batch_id) THEN
    RAISE EXCEPTION 'This offer is on hold because the harvest batch is past its shelf life. Inspect the produce in Manage Inventory first.';
  END IF;
  IF p_expected_round IS DISTINCT FROM v_offer.negotiation_round THEN
    RAISE EXCEPTION 'This offer was updated. Please refresh and review the latest price.';
  END IF;
  IF v_side = v_offer.last_proposed_by THEN
    RAISE EXCEPTION 'You already proposed the latest price. Wait for the other side to respond.';
  END IF;
  IF p_price_per_kg IS NULL OR p_price_per_kg <= 0 THEN
    RAISE EXCEPTION 'Enter a price per kg greater than zero.';
  END IF;
  IF p_price_per_kg > 100000 THEN
    RAISE EXCEPTION 'That price is too high. Please check it.';
  END IF;
  IF v_offer.current_price_per_kg IS NOT NULL AND p_price_per_kg = v_offer.current_price_per_kg THEN
    RAISE EXCEPTION 'That is already the current price. Accept it, or propose a different price.';
  END IF;

  v_round := v_offer.negotiation_round + 1;

  UPDATE cooperative_purchase_offers
  SET current_price_per_kg = p_price_per_kg,
      last_proposed_by     = v_side,
      negotiation_round    = v_round
  WHERE id = p_offer_id;

  INSERT INTO cooperative_offer_events
    (offer_id, round, action, actor_role, actor_id, price_per_kg, quantity_kg, note)
  VALUES
    (p_offer_id, v_round, 'countered', v_side, auth.uid(), p_price_per_kg,
     v_offer.offered_quantity_kg, NULLIF(btrim(p_note), ''));

  IF v_side = 'cooperative' THEN
    PERFORM public._coop_offer_notify_farmer(
      v_offer.farmer_id,
      'Cooperative Counteroffer',
      'SP3 proposed ' || public._coop_offer_peso(p_price_per_kg) || '/kg for your ' ||
        v_offer.crop_name || '. Open it to accept or reply.'
    );
  ELSE
    SELECT full_name INTO v_name FROM user_information WHERE user_id = v_offer.farmer_id;
    PERFORM public._coop_offer_notify_staff(
      'Farmer Counteroffer',
      COALESCE(v_name, 'A farmer') || ' proposed ' || public._coop_offer_peso(p_price_per_kg) ||
        '/kg for ' || v_offer.crop_name || '.'
    );
  END IF;

  RETURN v_round;
END;
$$;
REVOKE ALL ON FUNCTION public.counter_cooperative_offer(UUID, NUMERIC, INTEGER, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.counter_cooperative_offer(UUID, NUMERIC, INTEGER, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.accept_cooperative_offer(
  p_offer_id        UUID,
  p_expected_round  INTEGER,
  p_note            TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_offer   RECORD;
  v_side    TEXT;
  v_qty     NUMERIC;
  v_amount  NUMERIC;
  v_staff   UUID;
  v_name    TEXT;
BEGIN
  SELECT * INTO v_offer FROM cooperative_purchase_offers WHERE id = p_offer_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooperative offer not found.';
  END IF;

  v_side := CASE
    WHEN auth.uid() = v_offer.farmer_id THEN 'farmer'
    WHEN public.is_staff() THEN 'cooperative'
  END;
  IF v_side IS NULL THEN
    RAISE EXCEPTION 'You are not allowed to respond to this offer.';
  END IF;
  IF v_offer.status <> 'pending' THEN
    RAISE EXCEPTION 'This negotiation is already closed.';
  END IF;
  IF public._batch_is_on_shelf_hold(v_offer.inventory_batch_id) THEN
    RAISE EXCEPTION 'This offer is on hold because the harvest batch is past its shelf life. Inspect the produce in Manage Inventory first.';
  END IF;
  IF p_expected_round IS DISTINCT FROM v_offer.negotiation_round THEN
    RAISE EXCEPTION 'This offer was updated. Please refresh and review the latest price.';
  END IF;
  IF v_side = v_offer.last_proposed_by THEN
    RAISE EXCEPTION 'You proposed the latest price. The other side has to accept it.';
  END IF;
  IF v_offer.current_price_per_kg IS NULL THEN
    RAISE EXCEPTION 'No price has been proposed yet. Propose a price first.';
  END IF;

  v_qty    := v_offer.offered_quantity_kg;
  v_amount := round(v_offer.current_price_per_kg * v_qty, 2);

  IF v_side = 'cooperative' THEN
    v_staff := auth.uid();
  ELSE
    SELECT actor_id INTO v_staff
    FROM cooperative_offer_events
    WHERE offer_id = p_offer_id AND actor_role = 'cooperative' AND actor_id IS NOT NULL
    ORDER BY created_at DESC, id DESC
    LIMIT 1;
  END IF;

  UPDATE cooperative_purchase_offers
  SET status                = 'approved',
      confirmed_quantity_kg = v_qty,
      confirmed_amount      = v_amount,
      agreed_price_per_kg   = v_offer.current_price_per_kg,
      confirmed_by          = v_staff,
      confirmed_at          = NOW(),
      approved_at           = NOW()
  WHERE id = p_offer_id;

  INSERT INTO cooperative_offer_events
    (offer_id, round, action, actor_role, actor_id, price_per_kg, quantity_kg, note)
  VALUES
    (p_offer_id, v_offer.negotiation_round, 'accepted', v_side, auth.uid(),
     v_offer.current_price_per_kg, v_qty, NULLIF(btrim(p_note), ''));

  IF v_side = 'cooperative' THEN
    PERFORM public._coop_offer_notify_farmer(
      v_offer.farmer_id,
      'Cooperative Accepted Your Offer',
      'SP3 accepted your ' || v_qty || ' kg ' || v_offer.crop_name || ' at ' ||
        public._coop_offer_peso(v_offer.current_price_per_kg) || '/kg (total ' ||
        public._coop_offer_peso(v_amount) || '). Deliver it to the cooperative and upload a photo.'
    );
  ELSE
    SELECT full_name INTO v_name FROM user_information WHERE user_id = v_offer.farmer_id;
    PERFORM public._coop_offer_notify_staff(
      'Farmer Accepted the Price',
      COALESCE(v_name, 'A farmer') || ' accepted ' || public._coop_offer_peso(v_offer.current_price_per_kg) ||
        '/kg for ' || v_qty || ' kg ' || v_offer.crop_name || '. Waiting for the delivery.'
    );
  END IF;

  RETURN p_offer_id;
END;
$$;
REVOKE ALL ON FUNCTION public.accept_cooperative_offer(UUID, INTEGER, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_cooperative_offer(UUID, INTEGER, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.deliver_cooperative_offer(
  p_offer_id  UUID,
  p_photo_url TEXT,
  p_note      TEXT DEFAULT NULL
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_offer RECORD;
  v_name  TEXT;
BEGIN
  SELECT * INTO v_offer FROM cooperative_purchase_offers WHERE id = p_offer_id FOR UPDATE;
  IF NOT FOUND OR v_offer.farmer_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Cooperative offer not found.';
  END IF;
  IF v_offer.status = 'delivered' THEN
    RAISE EXCEPTION 'You already marked this offer as delivered.';
  END IF;
  IF v_offer.status <> 'approved' THEN
    RAISE EXCEPTION 'Only an accepted offer can be marked as delivered (current status: %).', v_offer.status;
  END IF;
  IF public._batch_is_on_shelf_hold(v_offer.inventory_batch_id) THEN
    RAISE EXCEPTION 'This offer is on hold because the harvest batch is past its shelf life. Inspect the produce in Manage Inventory before delivering.';
  END IF;
  IF p_photo_url IS NULL OR btrim(p_photo_url) = '' OR btrim(p_photo_url) NOT ILIKE 'http%' THEN
    RAISE EXCEPTION 'Upload a photo of the delivery first.';
  END IF;

  UPDATE cooperative_purchase_offers
     SET status = 'delivered',
         delivery_photo_url = btrim(p_photo_url),
         delivery_note = NULLIF(btrim(p_note), ''),
         delivered_at = NOW()
   WHERE id = p_offer_id;

  INSERT INTO cooperative_offer_events
    (offer_id, round, action, actor_role, actor_id, price_per_kg, quantity_kg, note)
  VALUES
    (p_offer_id, v_offer.negotiation_round, 'delivered', 'farmer', auth.uid(),
     v_offer.agreed_price_per_kg, v_offer.offered_quantity_kg, NULLIF(btrim(p_note), ''));

  SELECT full_name INTO v_name FROM user_information WHERE user_id = v_offer.farmer_id;
  PERFORM public._coop_offer_notify_staff(
    'Cooperative Delivery to Confirm',
    COALESCE(v_name, 'A farmer') || ' delivered ' || v_offer.offered_quantity_kg || ' kg ' ||
      v_offer.crop_name || '. Check it and confirm receipt.'
  );
END;
$$;
REVOKE ALL ON FUNCTION public.deliver_cooperative_offer(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.deliver_cooperative_offer(UUID, TEXT, TEXT) TO authenticated;

-- ═══ 4. Farmer-only cancellation request for Accepted On-Hold Coop Offers ═══
CREATE OR REPLACE FUNCTION public.request_cooperative_offer_cancellation(
  p_offer_id UUID,
  p_reason   TEXT DEFAULT NULL
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_offer RECORD;
  v_name  TEXT;
BEGIN
  SELECT * INTO v_offer FROM cooperative_purchase_offers WHERE id = p_offer_id FOR UPDATE;
  IF NOT FOUND OR v_offer.farmer_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Cooperative offer not found.';
  END IF;
  IF v_offer.status <> 'approved' THEN
    RAISE EXCEPTION 'Only an accepted offer that is on hold can request cancellation.';
  END IF;
  IF NOT public._batch_is_on_shelf_hold(v_offer.inventory_batch_id) THEN
    RAISE EXCEPTION 'This offer is not on hold. Deliver it as agreed or check your inventory.';
  END IF;
  IF v_offer.cancellation_requested_at IS NOT NULL THEN
    RAISE EXCEPTION 'You already submitted a cancellation request for this offer.';
  END IF;

  UPDATE cooperative_purchase_offers
     SET cancellation_requested_at = NOW(),
         cancellation_reason       = NULLIF(btrim(COALESCE(p_reason, '')), '')
   WHERE id = p_offer_id;

  SELECT full_name INTO v_name FROM user_information WHERE user_id = v_offer.farmer_id;
  PERFORM public._coop_offer_notify_staff(
    'Offer Cancellation Requested',
    COALESCE(v_name, 'A farmer') || ' requested to cancel their expired ' ||
      v_offer.offered_quantity_kg || ' ' || COALESCE(v_offer.unit, 'kg') || ' ' ||
      v_offer.crop_name || ' offer.'
  );
END;
$$;
REVOKE ALL ON FUNCTION public.request_cooperative_offer_cancellation(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_cooperative_offer_cancellation(UUID, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_cooperative_offer_cancellation(
  p_offer_id UUID
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_offer RECORD;
  v_note  TEXT;
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Unauthorized: only a Manager or Officer can approve a cancellation request.';
  END IF;

  SELECT * INTO v_offer FROM cooperative_purchase_offers WHERE id = p_offer_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooperative offer not found.';
  END IF;
  IF v_offer.status <> 'approved' THEN
    RAISE EXCEPTION 'This offer is already closed (%).', v_offer.status;
  END IF;
  IF v_offer.cancellation_requested_at IS NULL THEN
    RAISE EXCEPTION 'The farmer has not requested cancellation for this offer.';
  END IF;

  v_note := COALESCE(
    NULLIF(btrim(COALESCE(v_offer.cancellation_reason, '')), ''),
    'Cancellation requested by farmer (expired before delivery).'
  );

  PERFORM set_config('sagana.coop_cancel_ok', '1', true);
  UPDATE cooperative_purchase_offers
     SET status      = 'cancelled',
         admin_notes = COALESCE(NULLIF(btrim(COALESCE(admin_notes, '')), ''), v_note)
   WHERE id = p_offer_id;
  PERFORM set_config('sagana.coop_cancel_ok', '0', true);

  IF v_offer.inventory_batch_id IS NOT NULL THEN
    PERFORM public._release_batch_reservation(v_offer.inventory_batch_id, v_offer.offered_quantity_kg);
  END IF;

  INSERT INTO cooperative_offer_events
    (offer_id, round, action, actor_role, actor_id, price_per_kg, quantity_kg, note)
  VALUES
    (p_offer_id, v_offer.negotiation_round, 'cancelled', 'cooperative', auth.uid(),
     v_offer.agreed_price_per_kg, v_offer.offered_quantity_kg, v_note);

  PERFORM public._coop_offer_notify_farmer(
    v_offer.farmer_id,
    'Offer Cancellation Approved',
    'Your cancellation request for ' || v_offer.offered_quantity_kg || ' ' ||
      COALESCE(v_offer.unit, 'kg') || ' ' || v_offer.crop_name || ' was approved.'
  );
END;
$$;
REVOKE ALL ON FUNCTION public.approve_cooperative_offer_cancellation(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_cooperative_offer_cancellation(UUID) TO authenticated;

-- ═══ 5. Guard DA-AMAD Market Linking RPCs when Ginger batch is On Hold ══════
CREATE OR REPLACE FUNCTION public.save_market_linking_buyer_details(
  p_program_id    UUID,
  p_buyer_name    TEXT,
  p_buyer_contact TEXT,
  p_buyer_email   TEXT DEFAULT NULL,
  p_buyer_address TEXT DEFAULT NULL
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_prog market_linking_programs%ROWTYPE;
  v_name TEXT    := NULLIF(btrim(COALESCE(p_buyer_name, '')), '');
  v_tel  TEXT    := NULLIF(btrim(COALESCE(p_buyer_contact, '')), '');
  v_mail TEXT    := NULLIF(btrim(COALESCE(p_buyer_email, '')), '');
  v_addr TEXT    := NULLIF(btrim(COALESCE(p_buyer_address, '')), '');
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Unauthorized: only a Manager or Officer can save buyer details';
  END IF;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Enter the buyer''s full name.';
  END IF;
  IF v_tel IS NULL THEN
    RAISE EXCEPTION 'Enter the buyer''s contact number.';
  END IF;
  IF v_mail IS NOT NULL AND v_mail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid e-mail address, or leave it blank.';
  END IF;

  SELECT * INTO v_prog FROM market_linking_programs WHERE id = p_program_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Market linking request not found';
  END IF;
  IF v_prog.status NOT IN ('submitted', 'buyer_found') THEN
    RAISE EXCEPTION 'This request is already closed (%), so the buyer details cannot be changed.', v_prog.status;
  END IF;
  IF public._batch_is_on_shelf_hold(v_prog.inventory_batch_id) THEN
    RAISE EXCEPTION 'This request is on hold because the Ginger batch is past its shelf life. Wait for the farmer to inspect the produce.';
  END IF;

  UPDATE market_linking_programs
     SET buyer_name     = v_name,
         buyer_contact  = v_tel,
         buyer_email    = v_mail,
         buyer_address  = v_addr,
         buyer_found_at = COALESCE(buyer_found_at, NOW()),
         status         = 'buyer_found'
   WHERE id = v_prog.id;
END;
$$;
REVOKE ALL ON FUNCTION public.save_market_linking_buyer_details(UUID, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_market_linking_buyer_details(UUID, TEXT, TEXT, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_market_linking_sale(
  p_program_id   UUID,
  p_quantity_kg  NUMERIC,
  p_price_per_kg NUMERIC,
  p_notes        TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_prog       market_linking_programs%ROWTYPE;
  v_batch      inventory_batches%ROWTYPE;
  v_remaining  NUMERIC;
  v_from_res   NUMERIC;
  v_extra      NUMERIC;
  v_new_sold   NUMERIC;
  v_done       BOOLEAN;
  v_sale_id    UUID;
  v_total      NUMERIC;
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Unauthorized: only a Manager or Officer can record a Market Linking sale';
  END IF;

  IF p_quantity_kg IS NULL OR p_quantity_kg <= 0 THEN
    RAISE EXCEPTION 'Enter the quantity purchased (greater than zero).';
  END IF;
  IF p_quantity_kg <> round(p_quantity_kg, 2) THEN
    RAISE EXCEPTION 'Use at most 2 decimal places for the quantity.';
  END IF;
  IF p_price_per_kg IS NULL OR p_price_per_kg <= 0 THEN
    RAISE EXCEPTION 'Enter the agreed selling price (greater than zero).';
  END IF;
  IF p_price_per_kg <> round(p_price_per_kg, 2) THEN
    RAISE EXCEPTION 'Use at most 2 decimal places for the price.';
  END IF;

  SELECT * INTO v_prog FROM market_linking_programs WHERE id = p_program_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Market linking request not found';
  END IF;
  IF v_prog.status NOT IN ('submitted', 'buyer_found') THEN
    RAISE EXCEPTION 'This request is already closed (%), so no more sales can be recorded.', v_prog.status;
  END IF;
  IF public._batch_is_on_shelf_hold(v_prog.inventory_batch_id) THEN
    RAISE EXCEPTION 'This request is on hold because the Ginger batch is past its shelf life. Wait for the farmer to inspect the produce.';
  END IF;
  IF v_prog.buyer_name IS NULL OR btrim(v_prog.buyer_name) = '' THEN
    RAISE EXCEPTION 'Save the buyer''s details before completing the sale.';
  END IF;
  IF v_prog.inventory_batch_id IS NULL THEN
    RAISE EXCEPTION 'This request is not linked to a harvest batch.';
  END IF;
  IF v_prog.volume_kg IS NULL THEN
    RAISE EXCEPTION 'This request has no submitted quantity.';
  END IF;

  v_remaining := v_prog.volume_kg - v_prog.sold_kg;
  IF p_quantity_kg > v_remaining THEN
    RAISE EXCEPTION 'That is more than this request has left (% remaining).', v_remaining;
  END IF;

  SELECT * INTO v_batch FROM inventory_batches WHERE id = v_prog.inventory_batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Linked inventory batch not found';
  END IF;

  v_from_res := LEAST(v_prog.reserved_kg, p_quantity_kg);
  v_extra    := p_quantity_kg - v_from_res;

  IF v_extra > 0 AND v_batch.available_kg < v_extra THEN
    RAISE EXCEPTION 'Not enough available stock in the batch (% available, % needed).',
      v_batch.available_kg, v_extra;
  END IF;

  v_total := round(p_quantity_kg * p_price_per_kg, 2);

  INSERT INTO market_linking_sales (
    program_id, batch_id, farmer_id, buyer_name, buyer_contact,
    quantity_kg, price_per_kg, total_amount, notes, recorded_by
  )
  VALUES (
    v_prog.id, v_prog.inventory_batch_id, v_prog.farmer_id,
    v_prog.buyer_name, v_prog.buyer_contact,
    p_quantity_kg, p_price_per_kg, v_total,
    NULLIF(btrim(COALESCE(p_notes, '')), ''), auth.uid()
  )
  RETURNING id INTO v_sale_id;

  v_new_sold := v_prog.sold_kg + p_quantity_kg;
  v_done     := v_new_sold >= v_prog.volume_kg;

  UPDATE market_linking_programs
     SET sold_kg       = v_new_sold,
         reserved_kg   = GREATEST(0, reserved_kg - v_from_res),
         price_per_kg  = p_price_per_kg,
         buyer_notes   = COALESCE(NULLIF(btrim(COALESCE(p_notes, '')), ''), buyer_notes),
         completed_at  = CASE WHEN v_done THEN NOW() ELSE completed_at END,
         status        = CASE WHEN v_done THEN 'completed' ELSE status END
   WHERE id = v_prog.id;

  IF v_extra > 0 THEN
    UPDATE inventory_batches
       SET available_kg = available_kg - v_extra
     WHERE id = v_prog.inventory_batch_id;
  END IF;

  PERFORM public.reconcile_after_market_linking_sale(v_prog.inventory_batch_id, p_quantity_kg);

  IF v_done THEN
    PERFORM public._ml_release_reserved(v_prog.id);
  END IF;

  INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
  VALUES (
    v_prog.farmer_id, 'system',
    CASE WHEN v_done THEN 'Ginger Sale Completed' ELSE 'Ginger Sale Recorded' END,
    p_quantity_kg || ' kg of ' || v_prog.crop_name || ' was sold to ' || btrim(v_prog.buyer_name) ||
      ' at ' || p_price_per_kg || ' per kg (total ' || v_total || ').' ||
      CASE WHEN v_done THEN ''
           ELSE ' ' || (v_prog.volume_kg - v_new_sold) || ' kg is still in your request.' END,
    FALSE, NOW(), '/farmer/profile/market-linking'
  );

  RETURN v_sale_id;
END;
$$;
REVOKE ALL ON FUNCTION public.record_market_linking_sale(UUID, NUMERIC, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_market_linking_sale(UUID, NUMERIC, NUMERIC, TEXT) TO authenticated;

COMMIT;
