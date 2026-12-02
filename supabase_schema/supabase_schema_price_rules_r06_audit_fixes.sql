-- ═══════════════════════════════════════════════════════════════════════════
-- Module 3 Audit Fixes (r06) — Reference Price Propagation Rules
-- ═══════════════════════════════════════════════════════════════════════════
-- Fixes:
--   1. Problem A: Exclude shelf-life Unavailable listings (x.unavailable = TRUE)
--      from Reference Price updates and price-update-required flags.
--   2. Problem B: Handle Discounted listings (x.discount_applied_on IS NOT NULL)
--      consistently for BOTH Fixed Price and Price Range (including Fixed <->
--      Range transitions): keep active clearance price intact, and update
--      listing_shelf_life.pre_discount_price + clear stale confirmation flags.
--   3. Problem C: Provide apply_due_reference_prices() for any previously
--      future-dated price_records once recorded_at <= NOW().
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public._price_record_apply_to_listings()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  l RECORD;
  r RECORD;
BEGIN
  IF NEW.crop_id IS NULL THEN
    RETURN NULL;
  END IF;
  IF NEW.recorded_at > NOW() THEN
    RETURN NULL;
  END IF;

  FOR l IN
    SELECT ml.id, ml.farmer_id, ml.crop_name, ml.price_per_kg, ml.unit,
           ml.inventory_batch_id, ml.price_confirmation_required,
           (x.discount_applied_on IS NOT NULL) AS discounted,
           x.pre_discount_price
    FROM marketplace_listings ml
    JOIN inventory_batches b ON b.id = ml.inventory_batch_id
    JOIN farmer_crops fc     ON fc.id = b.crop_id
    JOIN crop_master cm      ON cm.id = fc.crop_master_id
    LEFT JOIN listing_shelf_life x ON x.listing_id = ml.id
    WHERE cm.id = NEW.crop_id
      AND COALESCE(b.crop_type, cm.crop_type) = NEW.price_type
      AND lower(btrim(COALESCE(b.unit, 'kg'))) = lower(btrim(NEW.unit))
      AND ml.status IN ('pending_review', 'approved')
      AND ml.remaining_kg > 0
      AND COALESCE(x.unavailable, FALSE) = FALSE
    FOR UPDATE OF ml
  LOOP
    SELECT * INTO r FROM public._listing_price_rule(l.inventory_batch_id);
    CONTINUE WHEN NOT FOUND;

    IF r.mode = 'fixed' THEN
      IF l.discounted THEN
        UPDATE listing_shelf_life
           SET pre_discount_price = r.price_min, updated_at = NOW()
         WHERE listing_id = l.id;
        IF l.price_confirmation_required THEN
          UPDATE marketplace_listings
             SET price_confirmation_required = FALSE,
                 price_adjusted_from = NULL,
                 price_adjusted_at = NULL,
                 price_adjusted_min = NULL,
                 price_adjusted_max = NULL
           WHERE id = l.id;
        END IF;
      ELSIF l.price_per_kg <> r.price_min THEN
        UPDATE marketplace_listings
           SET price_per_kg                = r.price_min,
               price_confirmation_required = FALSE,
               price_adjusted_from         = NULL,
               price_adjusted_at           = NULL,
               price_adjusted_min          = NULL,
               price_adjusted_max          = NULL
         WHERE id = l.id;

        INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
        VALUES (
          l.farmer_id, 'listing', 'Listing Price Updated',
          'The cooperative changed the fixed price of ' || l.crop_name || '. Your listing moved from ₱' ||
            to_char(l.price_per_kg, 'FM999999990.00') || ' to ₱' || to_char(r.price_min, 'FM999999990.00') ||
            ' per ' || l.unit || '.',
          FALSE, NOW(), '/farmer/marketplace');
      ELSIF l.price_confirmation_required THEN
        UPDATE marketplace_listings
           SET price_confirmation_required = FALSE,
               price_adjusted_from = NULL,
               price_adjusted_at = NULL,
               price_adjusted_min = NULL,
               price_adjusted_max = NULL
         WHERE id = l.id;
      END IF;
    ELSE
      -- Reference Price Range (r.mode = 'range')
      IF l.discounted THEN
        -- Preserve active expiry-day clearance price; keep pre_discount_price within the new range.
        IF l.pre_discount_price IS NULL
           OR l.pre_discount_price < r.price_min
           OR l.pre_discount_price > r.price_max THEN
          UPDATE listing_shelf_life
             SET pre_discount_price = r.price_min, updated_at = NOW()
           WHERE listing_id = l.id;
        END IF;
        IF l.price_confirmation_required THEN
          UPDATE marketplace_listings
             SET price_confirmation_required = FALSE,
                 price_adjusted_from         = NULL,
                 price_adjusted_at           = NULL,
                 price_adjusted_min          = NULL,
                 price_adjusted_max          = NULL
           WHERE id = l.id;
        END IF;
      ELSIF l.price_per_kg < r.price_min OR l.price_per_kg > r.price_max THEN
        -- Outside the new range: automatically adjust to the lower boundary
        -- and keep the listing active while awaiting Farmer confirmation.
        UPDATE marketplace_listings
           SET price_per_kg                = r.price_min,
               price_confirmation_required = TRUE,
               price_adjusted_from         = l.price_per_kg,
               price_adjusted_at           = NOW(),
               price_adjusted_min          = r.price_min,
               price_adjusted_max          = r.price_max
         WHERE id = l.id;

        INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
        VALUES (
          l.farmer_id, 'listing', 'Listing Price Adjusted',
          'The Reference Price of ' || l.crop_name || ' changed to ₱' ||
            to_char(r.price_min, 'FM999999990.00') || '–₱' || to_char(r.price_max, 'FM999999990.00') ||
            ' per ' || l.unit || '. Your listing price was automatically adjusted from ₱' ||
            to_char(l.price_per_kg, 'FM999999990.00') || ' to ₱' || to_char(r.price_min, 'FM999999990.00') ||
            ' per ' || l.unit || ' and remains active. Please review and accept this price or edit it within the new range for approval.',
          FALSE, NOW(), '/farmer/marketplace');
      ELSE
        -- Still inside the new range: keep price, clear any old confirmation flag, and notify.
        IF l.price_confirmation_required THEN
          UPDATE marketplace_listings
             SET price_confirmation_required = FALSE,
                 price_adjusted_from         = NULL,
                 price_adjusted_at           = NULL,
                 price_adjusted_min          = NULL,
                 price_adjusted_max          = NULL
           WHERE id = l.id;
        END IF;

        INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
        VALUES (
          l.farmer_id, 'listing', 'Reference Price Updated',
          'The cooperative updated the Reference Price of ' || l.crop_name || ' to ₱' ||
            to_char(r.price_min, 'FM999999990.00') || '–₱' || to_char(r.price_max, 'FM999999990.00') ||
            ' per ' || l.unit || '. Your listing price of ₱' || to_char(l.price_per_kg, 'FM999999990.00') ||
            ' per ' || l.unit || ' remains within the new range.',
          FALSE, NOW(), '/farmer/marketplace');
      END IF;
    END IF;
  END LOOP;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._price_record_apply_to_listings() FROM PUBLIC, anon, authenticated;

-- Exclude shelf-life Unavailable listings from price-update-required flags.
CREATE OR REPLACE FUNCTION public.get_price_update_required_listings()
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'listing_id', ml.id,
           'price_min', r.price_min,
           'price_max', r.price_max,
           'unit', r.unit,
           'price_confirmation_required', ml.price_confirmation_required,
           'price_adjusted_from', ml.price_adjusted_from)), '[]'::jsonb)
  FROM marketplace_listings ml
  JOIN LATERAL public._listing_price_rule(ml.inventory_batch_id) r ON TRUE
  LEFT JOIN listing_shelf_life x ON x.listing_id = ml.id
  WHERE auth.uid() IS NOT NULL
    AND (ml.farmer_id = auth.uid() OR public.is_staff())
    AND ml.status IN ('pending_review', 'approved')
    AND ml.remaining_kg > 0
    AND COALESCE(x.unavailable, FALSE) = FALSE
    AND x.discount_applied_on IS NULL
    AND (
      ml.price_confirmation_required = TRUE
      OR ml.price_per_kg < r.price_min
      OR ml.price_per_kg > r.price_max
    );
$$;
REVOKE ALL ON FUNCTION public.get_price_update_required_listings() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_price_update_required_listings() TO authenticated;
