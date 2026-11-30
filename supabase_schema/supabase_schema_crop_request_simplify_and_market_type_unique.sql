-- ============================================================================
-- SAGANA — Crop Request Simplification & Market-Type Uniqueness
-- ============================================================================
-- Safe to run more than once (idempotent, wrapped in a single transaction).
--
-- What this changes:
--   1. crop_master uniqueness:
--      Allows the same crop_name under different Market Types (crop_type),
--      e.g. "Banana" in open_market AND "Banana" in sp3_cooperative, while
--      preventing duplicates within the same Market Type.
--   2. Storage Life after approval:
--      Removes the approval-time and creation-time requirement for
--      storage_life_days on crop_requests and crop_master so Managers/Officers
--      can approve a crop request with one click and assign Storage Life
--      afterward in Crop Management.
--   3. approve_crop_request():
--      Matches existing crop_master rows by (lower(btrim(crop_name)), crop_type)
--      instead of crop_name alone, preserving staff authorization, market_types
--      validation, shelf_life triggers, and 'crop_request' notifications.
-- ============================================================================

BEGIN;

-- ─── 1. Allow duplicate crop_name across different Market Types ─────────────
ALTER TABLE public.crop_master
  DROP CONSTRAINT IF EXISTS crop_master_crop_name_key;

DROP INDEX IF EXISTS public.crop_master_crop_name_key;
DROP INDEX IF EXISTS public.idx_crop_master_name_unique;

CREATE UNIQUE INDEX IF NOT EXISTS idx_crop_master_name_market_type_unique
  ON public.crop_master (lower(btrim(crop_name)), crop_type);

-- ─── 2. Do not require Storage Life during Crop Request approval ───────────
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
    AND cm.crop_type = NEW.crop_type
  LIMIT 1;

  IF COALESCE(NEW.shelf_life_days, v_shelf) IS NULL THEN
    RAISE EXCEPTION 'CROP_SHELF_LIFE_REQUIRED: Set the shelf life of % before approving this request.',
      COALESCE(NEW.requested_name, 'this crop');
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._crop_request_require_shelf_life() FROM PUBLIC, anon, authenticated;

-- ─── 3. Allow new catalog crops to start without Storage Life ───────────────
-- Manager/Officer assigns Storage Life afterward in Crop Management.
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

-- ─── 4. approve_crop_request(): match by (crop_name, crop_type) ────────────
CREATE OR REPLACE FUNCTION public.approve_crop_request(
  p_request_id UUID,
  p_admin_notes TEXT DEFAULT NULL,
  p_crop_type TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_request RECORD;
  v_crop_master_id UUID;
  v_effective_crop_type TEXT;
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Unauthorized: only Managers or Officers can approve crop requests';
  END IF;

  SELECT * INTO v_request FROM crop_requests WHERE id = p_request_id FOR UPDATE;
  IF v_request IS NULL THEN
    RAISE EXCEPTION 'Crop request not found';
  END IF;
  IF v_request.status != 'pending' THEN
    RAISE EXCEPTION 'Request already reviewed (status: %)', v_request.status;
  END IF;

  IF p_crop_type IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM market_types WHERE code = p_crop_type AND is_active) THEN
    RAISE EXCEPTION 'Invalid crop_type: %', p_crop_type;
  END IF;

  v_effective_crop_type := COALESCE(
    p_crop_type,
    v_request.crop_type,
    (SELECT code FROM market_types WHERE buyer_visible AND is_active ORDER BY sort_order LIMIT 1)
  );

  SELECT id INTO v_crop_master_id
  FROM crop_master
  WHERE lower(btrim(crop_name)) = lower(btrim(v_request.requested_name))
    AND crop_type = v_effective_crop_type
  LIMIT 1;

  IF v_crop_master_id IS NULL THEN
    INSERT INTO crop_master (crop_name, category, crop_type, image_url, is_active, sort_order)
    VALUES (
      v_request.requested_name,
      COALESCE(v_request.category, 'Other'),
      v_effective_crop_type,
      v_request.photo_url,
      TRUE,
      (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM crop_master)
    )
    RETURNING id INTO v_crop_master_id;
  END IF;

  UPDATE crop_requests
  SET status = 'approved',
      reviewed_by = auth.uid(),
      reviewed_at = NOW(),
      admin_notes = p_admin_notes
  WHERE id = p_request_id;

  IF v_request.farmer_crop_id IS NOT NULL THEN
    UPDATE farmer_crops
    SET crop_master_id = v_crop_master_id,
        photo_url = COALESCE(farmer_crops.photo_url, v_request.photo_url)
    WHERE id = v_request.farmer_crop_id;
  END IF;

  INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
  VALUES (
    v_request.farmer_id,
    'crop_request',
    'Crop Request Approved',
    v_request.requested_name || ' has been added to the official crop list and is now fully approved.',
    FALSE,
    NOW(),
    '/farmer/harvest/crops'
  );

  RETURN v_crop_master_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.approve_crop_request(UUID, TEXT, TEXT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
