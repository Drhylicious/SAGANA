-- ═══════════════════════════════════════════════════════════════════════════
-- Module 3 Additional Requirement (r07) — Reference Price Change History
-- ═══════════════════════════════════════════════════════════════════════════
-- Records previous_price_mode and previous_price_max on every price_records
-- insert and exposes get_price_history_records() with staff actor names
-- for the Price Management history modal.
-- ═══════════════════════════════════════════════════════════════════════════

ALTER TABLE public.price_records
  ADD COLUMN IF NOT EXISTS previous_price_mode TEXT,
  ADD COLUMN IF NOT EXISTS previous_price_max  NUMERIC(10,2);

CREATE OR REPLACE FUNCTION public._price_record_capture_previous()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  prev RECORD;
BEGIN
  IF NEW.crop_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT pr.price, pr.price_mode, pr.price_max
    INTO prev
  FROM public.price_records pr
  WHERE pr.crop_id = NEW.crop_id
    AND pr.price_type = NEW.price_type
    AND lower(btrim(COALESCE(pr.unit, 'kg'))) = lower(btrim(COALESCE(NEW.unit, 'kg')))
    AND pr.recorded_at <= NEW.recorded_at
  ORDER BY pr.recorded_at DESC, pr.created_at DESC
  LIMIT 1;

  IF FOUND THEN
    NEW.previous_price      := COALESCE(NEW.previous_price, prev.price);
    NEW.previous_price_mode := COALESCE(NEW.previous_price_mode, prev.price_mode);
    NEW.previous_price_max  := COALESCE(NEW.previous_price_max, prev.price_max);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_price_records_capture_previous ON public.price_records;
CREATE TRIGGER trg_price_records_capture_previous
  BEFORE INSERT ON public.price_records
  FOR EACH ROW
  EXECUTE FUNCTION public._price_record_capture_previous();

-- Returns Reference Price change history with the staff member's display name.
CREATE OR REPLACE FUNCTION public.get_price_history_records(
  p_crop_id UUID DEFAULT NULL,
  p_limit   INT  DEFAULT 50
)
RETURNS TABLE (
  id                  UUID,
  crop_id             UUID,
  crop_name           TEXT,
  price               NUMERIC,
  unit                TEXT,
  price_type          TEXT,
  previous_price      NUMERIC,
  previous_price_mode TEXT,
  previous_price_max  NUMERIC,
  recorded_at         TIMESTAMPTZ,
  recorded_by         UUID,
  recorded_by_name    TEXT,
  source              TEXT,
  price_mode          TEXT,
  price_max           NUMERIC
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    pr.id,
    pr.crop_id,
    pr.crop_name,
    pr.price,
    pr.unit,
    pr.price_type,
    pr.previous_price,
    pr.previous_price_mode,
    pr.previous_price_max,
    pr.recorded_at,
    pr.recorded_by,
    NULLIF(btrim(concat_ws(' ', ui.first_name, ui.surname)), '') AS recorded_by_name,
    pr.source,
    pr.price_mode,
    pr.price_max
  FROM public.price_records pr
  LEFT JOIN public.user_information ui ON ui.user_id = pr.recorded_by
  WHERE public.is_staff()
    AND (p_crop_id IS NULL OR pr.crop_id = p_crop_id)
  ORDER BY pr.recorded_at DESC
  LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 200));
$$;
REVOKE ALL ON FUNCTION public.get_price_history_records(UUID, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_price_history_records(UUID, INT) TO authenticated;
