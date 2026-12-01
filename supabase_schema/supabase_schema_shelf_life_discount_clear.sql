-- ============================================================================
-- SAGANA — Clear Shelf-Life Discount on Price Edit & Enforce Reference Price
--          Rules on Still-Good Restore
-- ============================================================================
-- Fixes:
--   1. When Staff approves a farmer's Edit Listing that changes the price
--      (without a shelf-life extension), clear the system-applied discount
--      fields on listing_shelf_life so the listing no longer displays as
--      "Discounted" with the old pre-discount hint.
--   2. When a Farmer confirms "Still Good" (confirm_batch_still_good) on a
--      Fixed Reference Price listing, always restore to the Fixed Reference
--      Price; on a Range Reference Price listing, validate against [min, max]
--      (not the old discounted_floor).
--   3. In get_listing_price_rule(), do not expose discounted_floor once a
--      listing is already Unavailable (being restored).
-- ============================================================================

-- 1) Clear system-applied discount when an approved Edit Listing changes price
CREATE OR REPLACE FUNCTION public._listing_edit_clear_discount()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE listing_shelf_life
     SET discount_applied_on = NULL,
         discount_percent    = NULL,
         pre_discount_price  = NULL,
         updated_at          = NOW()
   WHERE listing_id = NEW.listing_id
     AND discount_applied_on IS NOT NULL;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._listing_edit_clear_discount() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_listing_edit_clear_discount ON public.listing_edit_requests;
CREATE TRIGGER trg_listing_edit_clear_discount
  AFTER UPDATE OF status ON public.listing_edit_requests
  FOR EACH ROW
  WHEN (NEW.status = 'approved'
        AND OLD.status IS DISTINCT FROM 'approved'
        AND NEW.proposed_shelf_life_days IS NULL
        AND NEW.proposed_price IS DISTINCT FROM NEW.original_price)
  EXECUTE FUNCTION public._listing_edit_clear_discount();

-- 2) Do not carry discounted_floor onto Unavailable listings in get_listing_price_rule
CREATE OR REPLACE FUNCTION public.get_listing_price_rule(
  p_batch_id   UUID,
  p_listing_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r       RECORD;
  v_floor NUMERIC;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NULL;
  END IF;
  IF NOT public.is_staff()
     AND NOT EXISTS (SELECT 1 FROM inventory_batches b WHERE b.id = p_batch_id AND b.farmer_id = auth.uid()) THEN
    RETURN NULL;
  END IF;

  SELECT * INTO r FROM public._listing_price_rule(p_batch_id);
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  IF p_listing_id IS NOT NULL THEN
    SELECT ml.price_per_kg INTO v_floor
    FROM marketplace_listings ml
    JOIN listing_shelf_life x ON x.listing_id = ml.id
    WHERE ml.id = p_listing_id
      AND x.discount_applied_on IS NOT NULL
      AND NOT x.unavailable
      AND ml.price_per_kg < r.price_min;
  END IF;

  RETURN jsonb_build_object(
    'mode', r.mode, 'price_min', r.price_min, 'price_max', r.price_max,
    'unit', r.unit, 'discounted_floor', v_floor);
END;
$$;
REVOKE ALL ON FUNCTION public.get_listing_price_rule(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_listing_price_rule(UUID, UUID) TO authenticated;

-- 3) On Still-Good restore (proposed_shelf_life_days IS NOT NULL), validate
--    against the normal Reference Price rule (no discounted_floor), because
--    approving the restore clears the shelf-life discount.
CREATE OR REPLACE FUNCTION public._listing_edit_price_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_batch UUID;
  v_floor NUMERIC;
BEGIN
  IF NEW.proposed_price IS NOT DISTINCT FROM NEW.original_price
     AND NEW.proposed_shelf_life_days IS NULL THEN
    RETURN NEW;
  END IF;
  SELECT ml.inventory_batch_id INTO v_batch FROM marketplace_listings ml WHERE ml.id = NEW.listing_id;
  IF NEW.proposed_shelf_life_days IS NULL
     AND EXISTS (SELECT 1 FROM listing_shelf_life x
                 WHERE x.listing_id = NEW.listing_id AND x.discount_applied_on IS NOT NULL) THEN
    v_floor := NEW.original_price;
  END IF;
  PERFORM public._assert_listing_price(v_batch, NEW.proposed_price, v_floor);
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._listing_edit_price_guard() FROM PUBLIC, anon, authenticated;

-- 4) In confirm_batch_still_good, lock Fixed Reference Price restores to the
--    Fixed Reference Price instead of keeping a discounted or arbitrary price.
CREATE OR REPLACE FUNCTION public.confirm_batch_still_good(
  p_batch_id UUID,
  p_days     INTEGER,
  p_price    NUMERIC DEFAULT NULL
) RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     UUID := auth.uid();
  v_role    TEXT;
  v_status  TEXT;
  b         inventory_batches%ROWTYPE;
  s         batch_shelf_life%ROWTYPE;
  l         RECORD;
  r_rule    RECORD;
  v_has_rule BOOLEAN := FALSE;
  v_today   DATE := public._ph_today();
  v_price   NUMERIC;
  v_request UUID;
  v_sent    INTEGER := 0;
  v_name    TEXT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  SELECT role, status INTO v_role, v_status FROM user_roles WHERE user_id = v_uid;
  IF v_role IS DISTINCT FROM 'farmer' OR v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Only an active Farmer account can confirm a harvest.';
  END IF;

  SELECT * INTO b FROM inventory_batches WHERE id = p_batch_id AND farmer_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This batch was not found in your inventory.';
  END IF;
  IF p_days IS NULL OR p_days < 1 OR p_days > 365 THEN
    RAISE EXCEPTION 'Enter the remaining shelf life as a whole number of days, from 1 to 365.';
  END IF;
  IF b.available_kg + b.reserved_kg <= 0 THEN
    RAISE EXCEPTION 'Nothing is left in this batch to confirm.';
  END IF;

  SELECT * INTO s FROM batch_shelf_life WHERE batch_id = b.id FOR UPDATE;
  IF NOT FOUND THEN
    INSERT INTO batch_shelf_life (batch_id, farmer_id) VALUES (b.id, v_uid) RETURNING * INTO s;
  END IF;

  SELECT * INTO r_rule FROM public._listing_price_rule(b.id);
  v_has_rule := FOUND;

  FOR l IN
    SELECT ml.*, x.pre_discount_price, x.discount_applied_on, x.unavailable
    FROM marketplace_listings ml
    JOIN listing_shelf_life x ON x.listing_id = ml.id
    WHERE ml.inventory_batch_id = b.id
      AND ml.status = 'approved'
      AND ml.remaining_kg > 0
      AND (x.unavailable OR x.discount_applied_on IS NOT NULL)
    ORDER BY ml.created_at
    FOR UPDATE OF ml
  LOOP
    IF EXISTS (SELECT 1 FROM listing_edit_requests r
               WHERE r.listing_id = l.id AND r.status = 'pending'
                 AND r.proposed_shelf_life_days IS NOT NULL) THEN
      RAISE EXCEPTION 'Your shelf-life update for this listing is already waiting for approval.';
    END IF;

    IF v_has_rule AND r_rule.mode = 'fixed' THEN
      v_price := r_rule.price_min;
    ELSE
      v_price := COALESCE(p_price, l.pre_discount_price, l.price_per_kg);
    END IF;

    IF v_price <= 0 THEN
      RAISE EXCEPTION 'Enter a price greater than zero.';
    END IF;
    IF v_price <> round(v_price, 2) THEN
      RAISE EXCEPTION 'Use at most 2 decimal places for the price.';
    END IF;
    IF v_price > 99999999.99 THEN
      RAISE EXCEPTION 'The price is too large.';
    END IF;

    UPDATE listing_edit_requests
       SET status = 'cancelled', reviewed_at = NOW(),
           review_reason = 'Replaced by a shelf-life review.'
     WHERE listing_id = l.id AND status = 'pending';

    INSERT INTO listing_edit_requests (
      listing_id, farmer_id, unit,
      original_quantity, original_price, original_description, original_photo_url,
      proposed_quantity, proposed_price, proposed_description, proposed_photo_url,
      proposed_shelf_life_days
    ) VALUES (
      l.id, v_uid, l.unit,
      l.volume_kg, l.price_per_kg, l.description, l.photo_url,
      l.volume_kg, v_price, btrim(COALESCE(l.description, '')), NULL,
      p_days
    ) RETURNING id INTO v_request;

    PERFORM public._wf_log('listing', l.id, 'edit_requested', l.status, l.status, NULL,
      jsonb_build_object('request_id', v_request, 'unit', l.unit, 'shelf_life_days', p_days,
        'changes', jsonb_strip_nulls(jsonb_build_object(
          'price', CASE WHEN v_price <> l.price_per_kg
                        THEN jsonb_build_object('from', l.price_per_kg, 'to', v_price) END))));

    PERFORM public._shelf_life_event(b.id, 'review_requested', l.id, l.remaining_kg, p_days,
                                     s.expires_on, v_today + p_days, l.price_per_kg, v_price);
    v_sent := v_sent + 1;
  END LOOP;

  IF v_sent > 0 THEN
    UPDATE batch_shelf_life SET confirmed_at = NOW(), updated_at = NOW() WHERE batch_id = b.id;
    SELECT full_name INTO v_name FROM user_information WHERE user_id = v_uid;
    PERFORM public.notify_staff(
      'listing',
      'Shelf-Life Review for Approval',
      COALESCE(v_name, 'A farmer') || ' checked their ' || b.crop_name || ' (' || b.batch_number ||
        ') and says it is still good for ' || p_days || ' more day(s). Review the listing''s price and shelf life.',
      '/admin/marketplace/pending');
    RETURN 'submitted';
  END IF;

  UPDATE batch_shelf_life
     SET shelf_life_days = p_days,
         starts_on       = v_today,
         expires_on      = v_today + p_days,
         hold            = FALSE,
         confirmed_at    = NOW(),
         notified_for    = NULL,
         updated_at      = NOW()
   WHERE batch_id = b.id;

  UPDATE listing_shelf_life x
     SET unavailable = FALSE, unavailable_since = NULL, updated_at = NOW()
   WHERE x.unavailable
     AND x.listing_id IN (SELECT ml.id FROM marketplace_listings ml
                          WHERE ml.inventory_batch_id = b.id AND ml.status = 'pending_review');

  PERFORM public._shelf_life_event(b.id, 'confirmed_good', NULL, b.available_kg + b.reserved_kg,
                                   p_days, s.expires_on, v_today + p_days);
  RETURN 'applied';
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_batch_still_good(UUID, INTEGER, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_batch_still_good(UUID, INTEGER, NUMERIC) TO authenticated;

-- 5) Prevent process_shelf_life() from re-applying the same expiry-day
--    discount after an approved Edit Listing cleared it on the same day.
CREATE OR REPLACE FUNCTION public.process_shelf_life()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_today     DATE := public._ph_today();
  v_pct       NUMERIC;
  r           RECORD;
  v_new_price NUMERIC;
  v_reminded  INTEGER := 0;
  v_discount  INTEGER := 0;
  v_unavail   INTEGER := 0;
  v_held      INTEGER := 0;
BEGIN
  SELECT expiry_discount_percent INTO v_pct FROM shelf_life_settings WHERE id;
  v_pct := COALESCE(v_pct, 0);

  -- 1. Day 6 (the day before expiry): notify BOTH Farmer and Staff for any
  --    active batch with remaining stock across all 4 channels.
  FOR r IN
    SELECT s.batch_id, s.farmer_id, s.expires_on, s.shelf_life_days,
           b.crop_name, b.batch_number,
           b.available_kg + b.reserved_kg AS left_kg
    FROM batch_shelf_life s
    JOIN inventory_batches b ON b.id = s.batch_id
    WHERE s.expires_on BETWEEN v_today AND v_today + 1
      AND s.notified_for IS DISTINCT FROM s.expires_on
      AND (b.available_kg + b.reserved_kg) > 0
      AND (
        b.available_kg > 0
        OR EXISTS (
          SELECT 1 FROM marketplace_listings ml
           WHERE ml.inventory_batch_id = s.batch_id
             AND ml.status IN ('pending_review', 'approved')
             AND ml.remaining_kg > 0
        )
        OR EXISTS (
          SELECT 1 FROM cooperative_purchase_offers co
           WHERE co.inventory_batch_id = s.batch_id
             AND co.status IN ('pending', 'approved')
        )
        OR EXISTS (
          SELECT 1 FROM market_linking_programs mlk
           WHERE mlk.inventory_batch_id = s.batch_id
             AND mlk.status IN ('requested', 'submitted', 'buyer_found', 'Buyer Found', 'Waiting for Buyer')
        )
      )
    FOR UPDATE OF s SKIP LOCKED
  LOOP
    UPDATE batch_shelf_life
       SET notified_for = r.expires_on,
           updated_at   = NOW()
     WHERE batch_id = r.batch_id;

    PERFORM public._shelf_life_notify_farmer(
      r.farmer_id, r.batch_id,
      'Check Your ' || r.crop_name,
      'Your ' || r.crop_name || ' (' || r.batch_number ||
        ') is nearing its shelf life. Please inspect your harvested ' || r.crop_name || '.'
    );

    PERFORM public.notify_staff(
      'listing',
      'Harvest Nearing Shelf Life: ' || r.crop_name,
      r.crop_name || ' (' || r.batch_number || ') is 1 day away from its shelf life (' ||
        to_char(r.expires_on, 'Mon DD, YYYY') || ').',
      '/admin/reports'
    );

    PERFORM public._shelf_life_event(
      r.batch_id, 'reminder_sent', NULL, r.left_kg, r.shelf_life_days, NULL, r.expires_on
    );
    v_reminded := v_reminded + 1;
  END LOOP;

  -- 2. Day 7 (on the expiry date): discount published Marketplace listings only,
  --    at most once per expiry date (so an approved price edit is not overwritten).
  IF v_pct > 0 THEN
    FOR r IN
      SELECT ml.id, ml.farmer_id, ml.crop_name, ml.price_per_kg, ml.unit, ml.remaining_kg,
             s.batch_id, s.expires_on
      FROM marketplace_listings ml
      JOIN batch_shelf_life s ON s.batch_id = ml.inventory_batch_id
      LEFT JOIN listing_shelf_life x ON x.listing_id = ml.id
      WHERE ml.status = 'approved'
        AND ml.remaining_kg > 0
        AND s.expires_on = v_today
        AND x.discount_applied_on IS DISTINCT FROM s.expires_on
        AND NOT COALESCE(x.unavailable, FALSE)
        AND NOT EXISTS (
          SELECT 1 FROM shelf_life_events e
          WHERE e.listing_id = ml.id
            AND e.event_type = 'discount_applied'
            AND e.new_expires_on = s.expires_on
        )
      FOR UPDATE OF ml SKIP LOCKED
    LOOP
      v_new_price := GREATEST(round(r.price_per_kg * (1 - v_pct / 100), 2), 0.01);

      INSERT INTO listing_shelf_life (listing_id, farmer_id, discount_applied_on, discount_percent, pre_discount_price)
      VALUES (r.id, r.farmer_id, r.expires_on, v_pct, r.price_per_kg)
      ON CONFLICT (listing_id) DO UPDATE
        SET discount_applied_on = EXCLUDED.discount_applied_on,
            discount_percent    = EXCLUDED.discount_percent,
            pre_discount_price  = EXCLUDED.pre_discount_price,
            updated_at          = NOW();

      PERFORM set_config('sagana.shelf_discount', '1', true);
      UPDATE marketplace_listings SET price_per_kg = v_new_price WHERE id = r.id;
      PERFORM set_config('sagana.shelf_discount', '0', true);

      PERFORM public._shelf_life_notify_farmer(
        r.farmer_id, r.batch_id,
        r.crop_name || ' Listing Discounted',
        'Your ' || r.crop_name || ' reached its shelf life today, so its Marketplace price was reduced by ' ||
          rtrim(to_char(v_pct, 'FM990.99'), '.') || '% (from ₱' || to_char(r.price_per_kg, 'FM999999990.00') ||
          ' to ₱' || to_char(v_new_price, 'FM999999990.00') || ' per ' || r.unit ||
          '). Check the produce: you can adjust the price or its shelf life (needs approval), or report it as rotten.');
      PERFORM public._shelf_life_event(r.batch_id, 'discount_applied', r.id, r.remaining_kg, NULL, NULL,
                                       r.expires_on, r.price_per_kg, v_new_price);
      v_discount := v_discount + 1;
    END LOOP;
  END IF;

  -- 3a. Day 8 (past expiry): Marketplace listings become unavailable.
  FOR r IN
    SELECT ml.id, ml.farmer_id, ml.crop_name, ml.remaining_kg, s.batch_id, s.expires_on
    FROM marketplace_listings ml
    JOIN batch_shelf_life s ON s.batch_id = ml.inventory_batch_id
    LEFT JOIN listing_shelf_life x ON x.listing_id = ml.id
    WHERE ml.status IN ('pending_review', 'approved')
      AND ml.remaining_kg > 0
      AND s.expires_on < v_today
      AND NOT COALESCE(x.unavailable, FALSE)
      AND NOT EXISTS (SELECT 1 FROM listing_edit_requests q
                      WHERE q.listing_id = ml.id AND q.status = 'pending'
                        AND q.proposed_shelf_life_days IS NOT NULL)
    FOR UPDATE OF ml SKIP LOCKED
  LOOP
    INSERT INTO listing_shelf_life (listing_id, farmer_id, unavailable, unavailable_since)
    VALUES (r.id, r.farmer_id, TRUE, NOW())
    ON CONFLICT (listing_id) DO UPDATE
      SET unavailable = TRUE, unavailable_since = NOW(), updated_at = NOW();

    PERFORM public._shelf_life_notify_farmer(
      r.farmer_id, r.batch_id,
      r.crop_name || ' Listing Unavailable',
      'Your ' || r.crop_name || ' is past its shelf life, so its Marketplace listing is now unavailable to buyers. ' ||
        'Check the produce: confirm it is still good (needs approval) to make it available again, or report it as rotten.');
    PERFORM public._shelf_life_event(r.batch_id, 'listing_unavailable', r.id, r.remaining_kg, NULL, NULL, r.expires_on);
    v_unavail := v_unavail + 1;
  END LOOP;

  -- 3b. Day 8 (past expiry): Put batch on hold for Offer to Cooperative,
  --     Informal Sale, and DA-AMAD Market Linking.
  FOR r IN
    SELECT s.batch_id, s.farmer_id, s.expires_on, b.crop_name, b.batch_number,
           b.available_kg + b.reserved_kg AS left_kg
    FROM batch_shelf_life s
    JOIN inventory_batches b ON b.id = s.batch_id
    WHERE s.expires_on < v_today
      AND NOT COALESCE(s.hold, FALSE)
      AND (b.available_kg + b.reserved_kg) > 0
      AND (
        b.available_kg > 0
        OR EXISTS (
          SELECT 1 FROM cooperative_purchase_offers co
           WHERE co.inventory_batch_id = s.batch_id
             AND co.status IN ('pending', 'approved')
        )
        OR EXISTS (
          SELECT 1 FROM market_linking_programs mlk
           WHERE mlk.inventory_batch_id = s.batch_id
             AND mlk.status IN ('requested', 'submitted', 'buyer_found', 'Buyer Found', 'Waiting for Buyer')
        )
      )
    FOR UPDATE OF s SKIP LOCKED
  LOOP
    UPDATE batch_shelf_life
       SET hold       = TRUE,
           updated_at = NOW()
     WHERE batch_id = r.batch_id;

    PERFORM public._shelf_life_notify_farmer(
      r.farmer_id, r.batch_id,
      r.crop_name || ' Needs Inspection',
      'Your ' || r.crop_name || ' (' || r.batch_number ||
        ') is past its shelf life and is now on hold. Inspect the produce to record a new shelf life or report it as Rotten/Lost.'
    );

    PERFORM public.notify_staff(
      'listing',
      'Harvest On Hold — Past Shelf Life: ' || r.crop_name,
      r.crop_name || ' (' || r.batch_number || ') is past its shelf life and is on hold pending farmer inspection.',
      '/admin/reports'
    );

    v_held := v_held + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'date', v_today,
    'reminded', v_reminded,
    'discounted', v_discount,
    'made_unavailable', v_unavail,
    'held_for_inspection', v_held
  );
END;
$$;
REVOKE ALL ON FUNCTION public.process_shelf_life() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_shelf_life() TO authenticated;

-- 6) Backfill: clear stale discount flags on existing listings whose price was
--    already restored/changed before this trigger was installed.
UPDATE public.listing_shelf_life x
   SET discount_applied_on = NULL,
       discount_percent    = NULL,
       pre_discount_price  = NULL,
       updated_at          = NOW()
  FROM public.marketplace_listings ml
 WHERE ml.id = x.listing_id
   AND x.discount_applied_on IS NOT NULL
   AND (
     (x.pre_discount_price IS NOT NULL AND ml.price_per_kg >= x.pre_discount_price)
     OR EXISTS (
       SELECT 1
       FROM public.listing_edit_requests r
       WHERE r.listing_id = x.listing_id
         AND r.status = 'approved'
         AND r.proposed_price IS DISTINCT FROM r.original_price
         AND r.reviewed_at::date >= x.discount_applied_on
     )
   );
