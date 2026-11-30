-- =============================================================================
-- SAGANA: Shelf-Life S07 — All Four Selling Channels
-- (Marketplace, Offer to Cooperative, Informal Sale, DA-AMAD Market Linking)
-- =============================================================================
-- Fixes:
-- 1. Day 6 (1 day before expiry):
--    - Notify BOTH Farmer and Staff for any active batch with remaining stock
--      across all 4 channels (not only Marketplace).
-- 2. Day 7 (expiry date):
--    - Apply configured discount ONLY to Marketplace listings.
--    - No discount for Offer to Cooperative, Informal Sale, or Market Linking.
-- 3. Day 8 (past expiry):
--    - Marketplace: mark listing unavailable (existing behavior).
--    - Offer to Cooperative (pending, approved), Informal Sale (available_kg > 0),
--      and DA-AMAD Market Linking (Waiting for Buyer / Buyer Found):
--      set batch_shelf_life.hold = TRUE so inspection is required before
--      continuing, while preserving previous statuses.
--    - Completed/Delivered/Declined/Cancelled offers and Completed Market
--      Linking harvests are NOT affected.
-- =============================================================================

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

  -- 2. Day 7 (on the expiry date): discount published Marketplace listings only.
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

  -- 3b. Day 8 (past expiry): Put batch on hold for Offer to Cooperative
  --     (pending, approved), Informal Sale (available_kg > 0), and
  --     DA-AMAD Market Linking (Waiting for Buyer / Buyer Found).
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
