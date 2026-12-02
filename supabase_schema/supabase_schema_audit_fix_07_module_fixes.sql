-- =============================================================================
-- SAGANA: System Audit Fixes (Modules 4 & 8)
-- =============================================================================
-- 1. Module 4: Block offer_batch_to_cooperative when batch is on shelf-life hold.
-- 2. Module 8: transition_overdue_loans uses Asia/Manila date & public.is_staff().
-- 3. Module 8: respond_to_da_amad_enrollment allows authorized staff (public.is_staff()).
-- =============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.offer_batch_to_cooperative(
  p_batch_id uuid,
  p_quantity_kg numeric,
  p_asking_price_per_kg numeric,
  p_note text DEFAULT NULL::text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_batch    RECORD;
  v_offer_id UUID;
  v_name     TEXT;
BEGIN
  PERFORM public.assert_feature_available('coop_offer');
  IF NOT EXISTS (SELECT 1 FROM user_roles WHERE user_id = auth.uid() AND role = 'farmer') THEN
    RAISE EXCEPTION 'Only farmer members can offer a harvest to the cooperative.';
  END IF;
  IF p_quantity_kg IS NULL OR p_quantity_kg <= 0 THEN
    RAISE EXCEPTION 'Enter a quantity greater than zero.';
  END IF;
  IF p_asking_price_per_kg IS NULL OR p_asking_price_per_kg <= 0 THEN
    RAISE EXCEPTION 'Enter your asking price per kg.';
  END IF;
  IF p_asking_price_per_kg > 100000 THEN
    RAISE EXCEPTION 'That asking price is too high. Please check it.';
  END IF;

  SELECT farmer_id, crop_name, is_coop_eligible INTO v_batch
  FROM inventory_batches WHERE id = p_batch_id FOR UPDATE;
  IF NOT FOUND OR v_batch.farmer_id <> auth.uid() THEN
    RAISE EXCEPTION 'This batch was not found in your inventory.';
  END IF;
  IF NOT COALESCE(v_batch.is_coop_eligible, FALSE) THEN
    RAISE EXCEPTION 'This crop is not eligible for cooperative purchase.';
  END IF;
  IF public._batch_is_on_shelf_hold(p_batch_id) THEN
    RAISE EXCEPTION 'This batch is on hold because it is past its shelf life. Inspect the produce in Manage Inventory first.';
  END IF;

  PERFORM public._apply_batch_reservation(p_batch_id, p_quantity_kg);

  INSERT INTO cooperative_purchase_offers (
    farmer_id, inventory_batch_id, crop_name, offered_quantity_kg,
    asking_price_per_kg, current_price_per_kg, last_proposed_by, negotiation_round
  ) VALUES (
    auth.uid(), p_batch_id, v_batch.crop_name, p_quantity_kg,
    p_asking_price_per_kg, p_asking_price_per_kg, 'farmer', 1
  ) RETURNING id INTO v_offer_id;

  INSERT INTO cooperative_offer_events
    (offer_id, round, action, actor_role, actor_id, price_per_kg, quantity_kg, note)
  VALUES
    (v_offer_id, 1, 'offered', 'farmer', auth.uid(), p_asking_price_per_kg, p_quantity_kg, NULLIF(btrim(p_note), ''));

  SELECT full_name INTO v_name FROM user_information WHERE user_id = auth.uid();
  PERFORM public._coop_offer_notify_staff(
    'New Cooperative Offer',
    COALESCE(v_name, 'A farmer') || ' offered ' || p_quantity_kg || ' ' || COALESCE((SELECT unit FROM public.inventory_batches WHERE id = p_batch_id), 'kg') || ' ' || v_batch.crop_name ||
      ' at ' || public._coop_offer_peso(p_asking_price_per_kg) || '/' || COALESCE((SELECT unit FROM public.inventory_batches WHERE id = p_batch_id), 'kg') || ' and needs a response.'
  );

  RETURN v_offer_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.transition_overdue_loans()
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_grace_days      INT;
  v_updated_count   INT;
  v_today_manila    DATE := (NOW() AT TIME ZONE 'Asia/Manila')::date;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_staff() THEN
    RAISE EXCEPTION 'Only staff or the scheduled maintenance job may call this function';
  END IF;

  SELECT grace_period_days INTO v_grace_days
  FROM loan_policy_settings WHERE id = 1;

  UPDATE farmer_loans
  SET status = 'overdue'
  WHERE status = 'active'
    AND next_payment_date IS NOT NULL
    AND next_payment_date < (v_today_manila - v_grace_days);

  GET DIAGNOSTICS v_updated_count = ROW_COUNT;
  RETURN v_updated_count;
END;
$$;

GRANT EXECUTE ON FUNCTION public.transition_overdue_loans() TO authenticated;

CREATE OR REPLACE FUNCTION public.respond_to_da_amad_enrollment(
  p_enrollment_id UUID,
  p_approve BOOLEAN,
  p_notes TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_farmer_id UUID;
  v_status TEXT;
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Unauthorized: only staff can review enrollments';
  END IF;

  SELECT farmer_id, status INTO v_farmer_id, v_status
  FROM da_amad_enrollments WHERE id = p_enrollment_id FOR UPDATE;

  IF v_farmer_id IS NULL THEN
    RAISE EXCEPTION 'Enrollment not found';
  END IF;
  IF v_status != 'pending' THEN
    RAISE EXCEPTION 'Enrollment already reviewed (status: %)', v_status;
  END IF;

  UPDATE da_amad_enrollments
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      reviewed_by = auth.uid(),
      reviewed_at = NOW(),
      admin_notes = p_notes
  WHERE id = p_enrollment_id;

  INSERT INTO notifications (user_id, type, title, body, is_read, created_at)
  VALUES (
    v_farmer_id,
    'system',
    CASE WHEN p_approve THEN 'Market Linking Enrollment Approved' ELSE 'Market Linking Enrollment Declined' END,
    CASE WHEN p_approve
      THEN 'You can now submit your Ginger harvest for sale through Market Linking.'
      ELSE COALESCE('Your enrollment was declined: ' || p_notes, 'Your enrollment was declined. You may submit a new request.')
    END,
    FALSE,
    NOW()
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.respond_to_da_amad_enrollment(UUID, BOOLEAN, TEXT) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
