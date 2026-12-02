-- =============================================================================
-- SAGANA: Module 2 Revisions (Crop Requests & Batch Ownership Guard)
-- =============================================================================
-- 1. Crop Request Approval: Keep Approve-only workflow; do NOT require
--    storage_life_days on crop_requests before approval (Staff assigns Storage
--    Life afterward in Crop Management).
-- 2. update_batch_available_quantity: Add SET search_path = public and enforce
--    farmer_id = auth.uid() ownership check.
-- =============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public._crop_request_require_shelf_life()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_shelf INTEGER;
BEGIN
  SELECT cm.shelf_life_days INTO v_shelf
  FROM crop_master cm
  WHERE lower(btrim(cm.crop_name)) = lower(btrim(NEW.requested_name))
  LIMIT 1;

  IF COALESCE(NEW.shelf_life_days, v_shelf) IS NULL THEN
    RAISE EXCEPTION 'CROP_SHELF_LIFE_REQUIRED: Set the shelf life of % before approving this request.',
      COALESCE(NEW.requested_name, 'this crop');
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._crop_request_require_shelf_life() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._crop_master_require_shelf_life()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_days INTEGER;
  v_name TEXT;
BEGIN
  SELECT cm.shelf_life_days, cm.crop_name INTO v_days, v_name
  FROM crop_master cm WHERE cm.id = NEW.id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF v_days IS NULL THEN
    RAISE EXCEPTION 'CROP_SHELF_LIFE_REQUIRED: Set the shelf life of % before saving it.',
      COALESCE(v_name, 'this crop');
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._crop_master_require_shelf_life() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.update_batch_available_quantity(
  p_batch_id UUID,
  p_new_available_kg DECIMAL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_farmer_id UUID;
  v_quantity_kg DECIMAL;
  v_available_kg DECIMAL;
  v_sold_kg DECIMAL;
  v_new_status TEXT;
BEGIN
  SELECT farmer_id, quantity_kg, available_kg, sold_kg
    INTO v_farmer_id, v_quantity_kg, v_available_kg, v_sold_kg
    FROM public.inventory_batches
    WHERE id = p_batch_id
    FOR UPDATE;

  IF v_quantity_kg IS NULL THEN
    RAISE EXCEPTION 'Batch not found';
  END IF;

  IF v_farmer_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'You can only update your own harvest batches.';
  END IF;

  IF p_new_available_kg < 0 THEN
    RAISE EXCEPTION 'Available quantity cannot be negative';
  END IF;

  IF p_new_available_kg > v_available_kg THEN
    RAISE EXCEPTION 'Available quantity (%) cannot exceed the current available amount of % kg. Increasing available stock isn''t supported here — % kg of this batch is committed to an active listing, cooperative offer, or market linking reservation, and is restored automatically when that reservation ends.',
      p_new_available_kg, v_available_kg, (v_quantity_kg - v_sold_kg - v_available_kg);
  END IF;

  IF p_new_available_kg <= 0 THEN
    v_new_status := CASE WHEN v_sold_kg >= v_quantity_kg THEN 'sold_out' ELSE 'reserved' END;
  ELSIF p_new_available_kg < v_quantity_kg * 0.15 THEN
    v_new_status := 'low_stock';
  ELSE
    v_new_status := 'available';
  END IF;

  UPDATE public.inventory_batches
    SET available_kg = p_new_available_kg, status = v_new_status
    WHERE id = p_batch_id AND farmer_id = auth.uid();
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_batch_available_quantity(UUID, DECIMAL) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
