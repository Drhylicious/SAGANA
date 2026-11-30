-- ============================================================================
-- SAGANA — System-Wide Audit Fix 02: RLS, Officer Parity, RPCs & Accountability
--
-- EXECUTION ORDER: Run #2 of 2 in the Supabase SQL Editor (after audit_fix_01).
-- NOT APPLIED AUTOMATICALLY. Safe to re-run (idempotent).
--
-- FIXES INCLUDED:
--   [C8]  capital_share_rates UPDATE policy: strictly Manager-only
--         (public.is_manager()); Officers with View or Manage access may
--         only read Capital Share Settings.
--   [H8]  Staff Accountability & Notifications:
--         - Attach trg_audit_staff_change to cooperative_stock_lots.
--         - Add send_inactivity_reminders() SECURITY DEFINER RPC (replaces
--           direct client insert to notifications that failed Officer RLS).
--         - Fix notification_staff_module(): map /admin/buyers% -> marketplace
--           and /admin/loan-items% -> dashboard.
--   [H11] Add mark_loan_as_paid() SECURITY DEFINER RPC (FOR UPDATE lock,
--         already-paid guard, staff_can_manage('loans'), farmer notice).
--   [H14] Fix fn_notify_buyer_order_pending() route (/farmer/profile/orders),
--         fix notification_default_route() farmer order route & remove
--         hardcoded 'Ginger%' match, and allow Order Pending Review self-notice
--         in notifications_before_insert().
--   [H19] Restore server-side 5-step validation & initial member_status_events
--         row in create_farmer_account(), and add farm/area/years validation
--         in update_pending_farmer_application().
--   [H20] Revoke/drop unguarded legacy delete_inventory_batch(uuid).
--   [L3]  Explicit REVOKE/GRANT on clear_must_change_password().
--   [L]   reactivate_member(): accurate Manager vs Officer actor label.
-- ============================================================================

BEGIN;

-- ── [C8] Restrict capital_share_rates UPDATE strictly to Manager only ────────
DROP POLICY IF EXISTS "capital_share_rates: staff update" ON public.capital_share_rates;
DROP POLICY IF EXISTS "capital_share_rates: manager update" ON public.capital_share_rates;
CREATE POLICY "capital_share_rates: manager update"
  ON public.capital_share_rates FOR UPDATE
  USING (public.is_manager())
  WITH CHECK (public.is_manager());

-- ── [H8a] Attach Staff Accountability audit trigger to cooperative_stock_lots
DO $$
BEGIN
  IF to_regclass('public.cooperative_stock_lots') IS NOT NULL
     AND to_regprocedure('public.audit_staff_change()') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_audit_staff_change ON public.cooperative_stock_lots;
    CREATE TRIGGER trg_audit_staff_change
      AFTER INSERT OR UPDATE OR DELETE ON public.cooperative_stock_lots
      FOR EACH ROW EXECUTE FUNCTION public.audit_staff_change('inventory', '');
  END IF;
END $$;

-- ── [H8b] SECURITY DEFINER RPC for Analytics inactivity reminders ────────────
CREATE OR REPLACE FUNCTION public.send_inactivity_reminders(
  p_farmer_ids UUID[],
  p_title      TEXT,
  p_body       TEXT
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER := 0;
  v_actor_name TEXT;
  v_actor_role TEXT;
BEGIN
  IF NOT (public.is_staff() AND public.staff_can_manage('reports')) THEN
    RAISE EXCEPTION 'Only the Manager or an Officer with Reports Manage access can send inactivity reminders.';
  END IF;

  IF p_farmer_ids IS NULL OR COALESCE(array_length(p_farmer_ids, 1), 0) = 0 THEN
    RETURN 0;
  END IF;

  IF NULLIF(btrim(COALESCE(p_title, '')), '') IS NULL
     OR NULLIF(btrim(COALESCE(p_body, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Title and message are required.';
  END IF;

  INSERT INTO public.notifications (user_id, type, title, body, is_read, route_on_tap)
  SELECT DISTINCT ur.user_id,
         'system',
         btrim(p_title),
         btrim(p_body),
         FALSE,
         '/farmer/harvest'
    FROM unnest(p_farmer_ids) AS fid
    JOIN public.user_roles ur
      ON ur.user_id = fid
     AND ur.role = 'farmer'
     AND ur.status = 'active';

  GET DIAGNOSTICS v_count = ROW_COUNT;

  SELECT ui.full_name, ur.role
    INTO v_actor_name, v_actor_role
    FROM public.user_roles ur
    LEFT JOIN public.user_information ui ON ui.user_id = ur.user_id
   WHERE ur.user_id = auth.uid()
   LIMIT 1;

  INSERT INTO public.admin_activity_log (
    admin_id, actor_name, actor_role, module, action_type, description,
    table_name, operation, reference_label, new_values, source
  )
  VALUES (
    auth.uid(),
    COALESCE(v_actor_name, 'Staff'),
    COALESCE(v_actor_role, 'admin'),
    'reports',
    'reminder_sent',
    'Sent inactivity reminder to ' || v_count || ' farmer(s).',
    'notifications',
    'INSERT',
    btrim(p_title),
    jsonb_build_object('recipient_count', v_count, 'title', btrim(p_title)),
    'db'
  );

  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.send_inactivity_reminders(UUID[], TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.send_inactivity_reminders(UUID[], TEXT, TEXT) TO authenticated;

-- ── [H11] Guarded SECURITY DEFINER RPC for mark_loan_as_paid ─────────────────
CREATE OR REPLACE FUNCTION public.mark_loan_as_paid(
  p_loan_id UUID,
  p_reason  TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_loan  public.farmer_loans%ROWTYPE;
  v_stamp TEXT;
  v_notes TEXT;
BEGIN
  IF NOT (public.is_staff() AND public.staff_can_manage('loans')) THEN
    RAISE EXCEPTION 'Only the Manager or an Officer with Loans Manage access can settle a loan.';
  END IF;

  SELECT * INTO v_loan FROM public.farmer_loans WHERE id = p_loan_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan not found.';
  END IF;
  IF v_loan.status = 'paid' THEN
    RAISE EXCEPTION 'This loan is already paid.';
  END IF;

  v_stamp := '[Marked as paid manually on ' || to_char(NOW() AT TIME ZONE 'Asia/Manila', 'YYYY-MM-DD') ||
    CASE WHEN NULLIF(btrim(COALESCE(p_reason, '')), '') IS NOT NULL
         THEN ': ' || btrim(p_reason)
         ELSE '' END || ']';
  v_notes := CASE
    WHEN NULLIF(btrim(COALESCE(v_loan.notes, '')), '') IS NULL THEN v_stamp
    ELSE v_loan.notes || E'\n' || v_stamp
  END;

  UPDATE public.farmer_loans
     SET amount_paid         = v_loan.total_value,
         status              = 'paid',
         notes               = v_notes,
         notified_overdue_at = NULL,
         updated_at          = NOW()
   WHERE id = p_loan_id;

  INSERT INTO public.notifications (user_id, type, title, body, is_read, route_on_tap)
  VALUES (
    v_loan.farmer_id,
    'loan',
    'Loan Marked as Paid',
    'Your loan ' || COALESCE(v_loan.reference_no, '') || ' has been marked as fully settled.',
    FALSE,
    '/farmer/profile/loans'
  );
END;
$$;
REVOKE ALL ON FUNCTION public.mark_loan_as_paid(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_loan_as_paid(UUID, TEXT) TO authenticated;

DO $$
BEGIN
  IF to_regclass('public.staff_permission_targets') IS NOT NULL THEN
    INSERT INTO public.staff_permission_targets (kind, name, module)
    VALUES
      ('rpc', 'send_inactivity_reminders', 'reports'),
      ('rpc', 'mark_loan_as_paid',         'loans')
    ON CONFLICT (kind, name) DO UPDATE SET module = EXCLUDED.module;
  END IF;
END $$;

-- ── [H8c + H14] Fix notification module mapping, default routes & self-notice
CREATE OR REPLACE FUNCTION public.notification_staff_module(p_route text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE
    WHEN p_route IS NULL                                   THEN NULL
    WHEN p_route = '/admin/dashboard'                      THEN NULL
    WHEN p_route LIKE '/admin/loans%'                      THEN 'loans'
    WHEN p_route LIKE '/admin/loan-items%'                 THEN 'dashboard'
    WHEN p_route LIKE '/admin/farmers/market-linking%'     THEN 'marketplace'
    WHEN p_route LIKE '/admin/buyers%'                     THEN 'marketplace'
    WHEN p_route LIKE '/admin/farmers%'
      OR p_route LIKE '/admin/members%'                    THEN 'members'
    WHEN p_route LIKE '/admin/marketplace%'
      OR p_route LIKE '/admin/listings%'                   THEN 'marketplace'
    WHEN p_route LIKE '/admin/programs%'
      OR p_route LIKE '/admin/crops%'
      OR p_route LIKE '/admin/inventory%'
      OR p_route LIKE '/admin/prices%'                     THEN 'dashboard'
    WHEN p_route LIKE '/admin/reports%'                    THEN 'reports'
    ELSE NULL
  END;
$$;

CREATE OR REPLACE FUNCTION public.notification_default_route(
  p_user_id uuid, p_type text, p_title text
) RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM user_roles WHERE user_id = p_user_id LIMIT 1;

  IF v_role = 'farmer' THEN
    RETURN CASE
      WHEN p_title ILIKE 'Benefit Distributed%'            THEN '/farmer/profile/received-items'
      WHEN p_title ILIKE 'Join Request Closed%'            THEN '/farmer/profile/programs'
      WHEN p_type = 'program'                              THEN '/farmer/profile/programs/enrolled'
      WHEN p_type IN ('loan', 'loan_overdue')              THEN '/farmer/profile/loans'
      WHEN p_title ILIKE 'BOD Meeting%'                    THEN '/farmer/profile/loans'
      WHEN p_title ILIKE '%Market Linking%'
        OR p_title ILIKE '%DA-AMAD%'
        OR p_title ILIKE '%Buyer Found%'
        OR p_title ILIKE 'Cancellation%'                   THEN '/farmer/profile/market-linking'
      WHEN p_title ILIKE 'Account Created%'
        OR p_type IN ('member_approved', 'member_rejected', 'member_updated')
                                                           THEN '/farmer/profile'
      WHEN p_type = 'cooperative_offer'                    THEN '/farmer/profile/cooperative-offers'
      WHEN p_type = 'order'                                THEN '/farmer/profile/orders'
      WHEN p_type = 'listing'                              THEN '/farmer/marketplace'
      WHEN p_type = 'crop_request'                         THEN '/farmer/harvest/crops'
      WHEN p_type = 'capital'                              THEN '/farmer/profile/contribution'
      WHEN p_type = 'price'                                THEN '/farmer/analytics'
      WHEN p_type IN ('low_stock', 'stock_depleted')       THEN '/farmer/harvest/inventory'
      ELSE '/farmer/dashboard'
    END;
  ELSIF v_role = 'buyer' THEN
    RETURN CASE
      WHEN p_type = 'order' THEN '/buyer/orders'
      WHEN p_type = 'price' THEN '/buyer/prices'
      ELSE '/buyer/browse'
    END;
  ELSIF v_role IN ('admin', 'officer') THEN
    RETURN CASE
      WHEN p_type = 'listing_submitted'                    THEN '/admin/listings/pending'
      WHEN p_title ILIKE 'Harvest Loss%'                   THEN '/admin/reports'
      WHEN p_title ILIKE '%Market Linking%'
        OR p_title ILIKE '%DA-AMAD%'                       THEN '/admin/farmers/market-linking'
      WHEN p_type = 'listing'                              THEN '/admin/listings/pending'
      WHEN p_title ILIKE 'New Join Request%'
        OR p_title ILIKE 'New Program Enrollment%'         THEN '/admin/programs/enrollment-requests'
      WHEN p_title ILIKE 'New Program Purchase%'           THEN '/admin/marketplace/orders'
      WHEN p_type = 'program'                              THEN '/admin/programs'
      WHEN p_type = 'order'                                THEN '/admin/marketplace/orders'
      WHEN p_title ILIKE 'New Loan Request%'               THEN '/admin/loans/requests'
      WHEN p_type IN ('loan', 'loan_overdue')
        OR p_title ILIKE 'BOD Meeting%'                    THEN '/admin/loans'
      WHEN p_type IN ('low_stock', 'stock_depleted')       THEN '/admin/inventory'
      WHEN p_type = 'cooperative_offer'                    THEN '/admin/marketplace/offer-to-cooperative'
      WHEN p_type = 'crop_request'                         THEN '/admin/crops/requests'
      WHEN p_type IN ('member_pending', 'member_registered', 'member_updated')
                                                           THEN '/admin/farmers'
      WHEN p_title ILIKE 'Account Created%'                THEN '/admin/profile'
      ELSE '/admin/dashboard'
    END;
  END IF;

  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.notification_default_route(uuid, text, text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION public.notifications_before_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role   TEXT;
  v_status TEXT;
  v_module TEXT;
BEGIN
  SELECT role, status INTO v_role, v_status
  FROM user_roles WHERE user_id = NEW.user_id LIMIT 1;

  -- 1. Inactive staff never receive notifications.
  IF v_role IN ('admin', 'officer') AND COALESCE(v_status, '') <> 'active' THEN
    RETURN NULL;
  END IF;

  -- 2. Suppress self-notifications EXCEPT explicit order-submission confirmations.
  IF auth.uid() IS NOT NULL
     AND NEW.user_id = auth.uid()
     AND NOT (NEW.type = 'order' AND NEW.title = 'Order Pending Review') THEN
    RETURN NULL;
  END IF;

  -- 3. Deduplicate identical notices within 5 seconds.
  IF EXISTS (
    SELECT 1 FROM notifications n
    WHERE n.user_id = NEW.user_id
      AND n.type = NEW.type
      AND n.title = NEW.title
      AND n.body = NEW.body
      AND n.created_at > NOW() - INTERVAL '5 seconds'
  ) THEN
    RETURN NULL;
  END IF;

  -- 4. Every notification has a valid route.
  IF NEW.route_on_tap IS NULL OR btrim(NEW.route_on_tap) = '' THEN
    NEW.route_on_tap := public.notification_default_route(NEW.user_id, NEW.type, NEW.title);
  END IF;

  -- 5. View-Only Officers do not receive actionable tab notifications.
  IF v_role = 'officer' THEN
    v_module := public.notification_staff_module(NEW.route_on_tap);
    IF v_module IS NOT NULL AND NOT public.staff_can_manage(v_module, NEW.user_id) THEN
      RETURN NULL;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_notify_buyer_order_pending()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_crop  TEXT;
  v_role  TEXT;
  v_route TEXT;
BEGIN
  SELECT crop_name INTO v_crop FROM marketplace_listings WHERE id = NEW.listing_id;
  SELECT role INTO v_role FROM user_roles WHERE user_id = NEW.buyer_id;
  v_route := CASE WHEN v_role = 'farmer' THEN '/farmer/profile/orders' ELSE '/buyer/orders' END;

  INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
  VALUES (
    NEW.buyer_id,
    'order',
    'Order Pending Review',
    'Your order for ' || COALESCE(v_crop, 'produce') || ' was placed and is pending review.',
    FALSE,
    NOW(),
    v_route
  );
  RETURN NEW;
END;
$$;

-- Fix any existing stored notifications pointing to broken /farmer/orders
UPDATE public.notifications
   SET route_on_tap = '/farmer/profile/orders'
 WHERE route_on_tap = '/farmer/orders';

-- ── [H19] Restore 5-step validations in update_pending_farmer_application ────
CREATE OR REPLACE FUNCTION public.update_pending_farmer_application(
  p_farm_name               text,
  p_farm_street             text,
  p_farm_building           text      DEFAULT NULL,
  p_farm_house_no           text      DEFAULT NULL,
  p_land_area_hectares      numeric   DEFAULT NULL,
  p_years_farming           integer   DEFAULT NULL,
  p_farm_ownership_type     text      DEFAULT NULL,
  p_primary_crops           text[]    DEFAULT ARRAY[]::text[],
  p_proof_of_residency_url  text      DEFAULT NULL,
  p_proof_of_residency_name text      DEFAULT NULL,
  p_proof_of_farming_url    text      DEFAULT NULL,
  p_proof_of_farming_name   text      DEFAULT NULL,
  p_valid_id_url            text      DEFAULT NULL,
  p_valid_id_name           text      DEFAULT NULL,
  p_bylaws_agreed           boolean   DEFAULT false,
  p_orientation_agreed      boolean   DEFAULT false
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_status        text;
  v_farm_line     text;
  v_farm_name     text := NULLIF(trim(coalesce(p_farm_name, '')), '');
  v_farm_street   text := NULLIF(trim(coalesce(p_farm_street, '')), '');
  v_farm_building text := NULLIF(trim(coalesce(p_farm_building, '')), '');
  v_farm_house_no text := NULLIF(trim(coalesce(p_farm_house_no, '')), '');
  v_ownership     text := NULLIF(trim(coalesce(p_farm_ownership_type, '')), '');
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT status INTO v_status FROM public.user_roles WHERE user_id = v_uid;
  IF v_status NOT IN ('pending', 'draft', 'rejected') THEN
    RAISE EXCEPTION 'Only pending or disapproved applications can be updated here.';
  END IF;

  IF v_farm_name IS NULL THEN
    RAISE EXCEPTION 'Please enter the farm name.';
  END IF;
  IF v_farm_street IS NULL THEN
    RAISE EXCEPTION 'Please enter the farm street.';
  END IF;
  IF v_farm_house_no IS NULL THEN
    RAISE EXCEPTION 'Please enter the farm house number.';
  END IF;
  IF p_land_area_hectares IS NULL OR p_land_area_hectares <= 0 THEN
    RAISE EXCEPTION 'Land area must be greater than zero.';
  END IF;
  IF p_years_farming IS NULL OR p_years_farming < 0 THEN
    RAISE EXCEPTION 'Years farming must be zero or greater.';
  END IF;
  IF v_ownership IS NULL THEN
    RAISE EXCEPTION 'Please select a farm ownership type.';
  END IF;

  v_farm_line := concat_ws(', ', v_farm_house_no, v_farm_building, v_farm_street,
                           'Payanas', 'Torrijos', 'Marinduque', 'MIMAROPA Region', '4903');

  UPDATE public.farmer_profiles
  SET
    farm_name               = v_farm_name,
    farm_address            = v_farm_line,
    farm_street             = v_farm_street,
    farm_building           = v_farm_building,
    farm_house_no           = v_farm_house_no,
    land_area_hectares      = p_land_area_hectares,
    years_farming           = p_years_farming,
    farm_ownership_type     = v_ownership,
    proof_of_residency_url  = COALESCE(NULLIF(trim(coalesce(p_proof_of_residency_url, '')), ''), proof_of_residency_url),
    proof_of_residency_name = COALESCE(NULLIF(trim(coalesce(p_proof_of_residency_name, '')), ''), proof_of_residency_name),
    proof_of_farming_url    = COALESCE(NULLIF(trim(coalesce(p_proof_of_farming_url, '')), ''), proof_of_farming_url),
    proof_of_farming_name   = COALESCE(NULLIF(trim(coalesce(p_proof_of_farming_name, '')), ''), proof_of_farming_name),
    valid_id_url            = COALESCE(NULLIF(trim(coalesce(p_valid_id_url, '')), ''), valid_id_url),
    valid_id_name           = COALESCE(NULLIF(trim(coalesce(p_valid_id_name, '')), ''), valid_id_name),
    bylaws_agreed_at        = CASE WHEN COALESCE(p_bylaws_agreed, false) THEN COALESCE(bylaws_agreed_at, NOW()) ELSE bylaws_agreed_at END,
    orientation_agreed_at   = CASE WHEN COALESCE(p_orientation_agreed, false) THEN COALESCE(orientation_agreed_at, NOW()) ELSE orientation_agreed_at END
  WHERE user_id = v_uid;

  PERFORM set_config('app.bypass_active_farmer_gate', 'true', true);
  DELETE FROM public.farmer_crops WHERE farmer_id = v_uid;
  IF COALESCE(array_length(p_primary_crops, 1), 0) > 0 THEN
    INSERT INTO public.farmer_crops (farmer_id, crop_name, category, crop_master_id)
    SELECT v_uid, cm.crop_name,
           CASE
             WHEN cm.category IN ('Grain', 'Legume', 'Root & Spice Crop', 'Fruit', 'Tree Crop', 'Vegetable', 'Other')
               THEN cm.category
             ELSE 'Other'
           END,
           cm.id
    FROM public.crop_master cm
    WHERE cm.is_active = TRUE
      AND EXISTS (
        SELECT 1 FROM unnest(p_primary_crops) AS x
        WHERE lower(trim(x)) = lower(trim(cm.crop_name))
      )
    ON CONFLICT (farmer_id, crop_name) DO NOTHING;
  END IF;
  PERFORM set_config('app.bypass_active_farmer_gate', 'false', true);
END;
$$;
REVOKE ALL ON FUNCTION public.update_pending_farmer_application(
  text, text, text, text, numeric, integer, text, text[],
  text, text, text, text, text, text, boolean, boolean
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_pending_farmer_application(
  text, text, text, text, numeric, integer, text, text[],
  text, text, text, text, text, text, boolean, boolean
) TO authenticated;

-- ── [H19b] Restore 5-step validation & status event in create_farmer_account ─
CREATE OR REPLACE FUNCTION public.create_farmer_account(
  p_username                text,
  p_password                text,
  p_surname                 text,
  p_first_name              text,
  p_middle_initial          text      DEFAULT NULL,
  p_suffix                  text      DEFAULT NULL,
  p_phone_number            text      DEFAULT NULL,
  p_date_of_birth           date      DEFAULT NULL,
  p_gender                  text      DEFAULT NULL,
  p_share_value_per_unit    numeric   DEFAULT 2000,
  p_initial_contribution    numeric   DEFAULT 0,
  p_initial_crops           text[]    DEFAULT ARRAY[]::text[],
  p_contact_email           text      DEFAULT NULL,
  p_membership_year         integer   DEFAULT NULL,
  p_farm_name               text      DEFAULT NULL,
  p_farm_street             text      DEFAULT NULL,
  p_farm_building           text      DEFAULT NULL,
  p_farm_house_no           text      DEFAULT NULL,
  p_land_area_hectares      numeric   DEFAULT NULL,
  p_years_farming           integer   DEFAULT NULL,
  p_farm_ownership_type     text      DEFAULT NULL,
  p_proof_of_residency_url  text      DEFAULT NULL,
  p_proof_of_residency_name text      DEFAULT NULL,
  p_proof_of_farming_url    text      DEFAULT NULL,
  p_proof_of_farming_name   text      DEFAULT NULL,
  p_valid_id_url            text      DEFAULT NULL,
  p_valid_id_name           text      DEFAULT NULL,
  p_bylaws_agreed           boolean   DEFAULT false,
  p_orientation_agreed      boolean   DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
  v_user_id       UUID;
  v_by_officer    boolean := EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = auth.uid() AND role = 'officer'
  );
  v_creator       text;
  v_username      TEXT := lower(trim(coalesce(p_username, '')));
  v_surname       TEXT;
  v_first         TEXT;
  v_mi            TEXT;
  v_suffix        TEXT;
  v_name          TEXT;
  v_email         TEXT;
  v_phone         TEXT;
  v_contact       TEXT := NULLIF(lower(trim(COALESCE(p_contact_email, ''))), '');
  v_farm_name     TEXT := NULLIF(trim(coalesce(p_farm_name, '')), '');
  v_farm_street   TEXT := NULLIF(trim(coalesce(p_farm_street, '')), '');
  v_farm_building TEXT := NULLIF(trim(coalesce(p_farm_building, '')), '');
  v_farm_house_no TEXT := NULLIF(trim(coalesce(p_farm_house_no, '')), '');
  v_ownership     TEXT := NULLIF(trim(coalesce(p_farm_ownership_type, '')), '');
  v_farm_line     TEXT;
BEGIN
  IF NOT (
    EXISTS (
      SELECT 1 FROM public.user_roles
      WHERE user_id = auth.uid() AND role = 'admin'
    )
    OR (v_by_officer AND public.staff_can_manage('members'))
  ) THEN
    RAISE EXCEPTION 'Unauthorized: you do not have permission to add members.';
  END IF;

  v_surname := public.normalize_name_part(p_surname, 'Surname');
  v_first   := public.normalize_name_part(p_first_name, 'First name');
  v_mi      := public.normalize_middle_initial(p_middle_initial);
  v_suffix  := public.normalize_name_suffix(p_suffix);
  IF v_surname IS NULL THEN RAISE EXCEPTION 'Please enter the surname.'; END IF;
  IF v_first IS NULL THEN RAISE EXCEPTION 'Please enter the first name.'; END IF;
  v_name := public.compose_full_name(v_first, v_mi, v_surname, v_suffix);

  IF v_username !~ '^[a-z0-9._-]{3,30}$' THEN
    RAISE EXCEPTION 'Username must be 3 to 30 characters: letters, numbers, dots, underscores or hyphens.';
  END IF;
  IF EXISTS (SELECT 1 FROM user_information WHERE lower(trim(username)) = v_username) THEN
    RAISE EXCEPTION 'This username is already taken.';
  END IF;

  IF p_date_of_birth IS NOT NULL
    AND p_date_of_birth > (CURRENT_DATE - INTERVAL '18 years') THEN
    RAISE EXCEPTION 'Member must be at least 18 years old';
  END IF;

  IF p_gender IS NOT NULL
    AND p_gender NOT IN ('male', 'female', 'prefer_not_to_say') THEN
    RAISE EXCEPTION 'Invalid gender value';
  END IF;

  -- 5-step required farm, document & agreement validations
  IF v_farm_name IS NULL THEN RAISE EXCEPTION 'Please enter the farm name.'; END IF;
  IF v_farm_street IS NULL THEN RAISE EXCEPTION 'Please enter the farm street.'; END IF;
  IF v_farm_house_no IS NULL THEN RAISE EXCEPTION 'Please enter the farm house number.'; END IF;
  IF p_land_area_hectares IS NULL OR p_land_area_hectares <= 0 THEN
    RAISE EXCEPTION 'Land area must be greater than zero.';
  END IF;
  IF p_years_farming IS NULL OR p_years_farming < 0 THEN
    RAISE EXCEPTION 'Years farming must be zero or greater.';
  END IF;
  IF v_ownership IS NULL THEN RAISE EXCEPTION 'Please select a farm ownership type.'; END IF;
  IF NULLIF(trim(coalesce(p_proof_of_residency_url, '')), '') IS NULL
     OR NULLIF(trim(coalesce(p_proof_of_farming_url, '')), '') IS NULL
     OR NULLIF(trim(coalesce(p_valid_id_url, '')), '') IS NULL THEN
    RAISE EXCEPTION 'All three membership documents are required.';
  END IF;
  IF NOT COALESCE(p_bylaws_agreed, false) OR NOT COALESCE(p_orientation_agreed, false) THEN
    RAISE EXCEPTION 'Membership bylaws and orientation agreements must be accepted.';
  END IF;

  IF NULLIF(trim(coalesce(p_phone_number, '')), '') IS NOT NULL THEN
    v_phone := public.normalize_ph_mobile(p_phone_number);
    IF v_phone IS NULL THEN
      RAISE EXCEPTION 'Please enter a valid Philippine mobile number.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM user_information ui
      WHERE public.normalize_ph_mobile(ui.phone_number) = v_phone
    ) THEN
      RAISE EXCEPTION 'This phone number is already used by another account.';
    END IF;
  END IF;

  IF v_contact IS NOT NULL THEN
    IF NOT public.is_valid_email(v_contact) THEN
      RAISE EXCEPTION 'Please enter a valid email address.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM user_information ui
      WHERE lower(trim(ui.contact_email)) = v_contact
    ) OR EXISTS (
      SELECT 1 FROM auth.users au
      WHERE lower(trim(au.email)) = v_contact
    ) THEN
      RAISE EXCEPTION 'This email address is already used by another account.';
    END IF;
  END IF;

  v_email := v_username || '@sagana.local';

  INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
    created_at, updated_at,
    confirmation_token, recovery_token, email_change, email_change_token_new,
    email_change_token_current, phone_change, phone_change_token,
    reauthentication_token
  ) VALUES (
    '00000000-0000-0000-0000-000000000000',
    gen_random_uuid(), 'authenticated', 'authenticated',
    v_email, crypt(p_password, gen_salt('bf', 10)), NOW(),
    '{"provider":"email","providers":["email"]}',
    json_build_object('full_name', v_name)::jsonb,
    NOW(), NOW(),
    '', '', '', '',
    '', '', '',
    ''
  )
  RETURNING id INTO v_user_id;

  INSERT INTO auth.identities (
    provider_id, user_id, identity_data, provider,
    last_sign_in_at, created_at, updated_at
  ) VALUES (
    v_user_id::text, v_user_id,
    jsonb_build_object(
      'sub', v_user_id::text,
      'email', v_email,
      'email_verified', false,
      'phone_verified', false
    ),
    'email', NOW(), NOW(), NOW()
  );

  INSERT INTO user_roles (user_id, role, status, must_change_password, application_attempts)
  VALUES (
    v_user_id,
    'farmer',
    CASE WHEN v_by_officer THEN 'pending' ELSE 'active' END,
    true,
    CASE WHEN v_by_officer THEN 1 ELSE 0 END
  );

  INSERT INTO user_information (
    user_id, full_name, surname, first_name, middle_initial, suffix,
    phone_number, username, contact_email
  ) VALUES (
    v_user_id, v_name, v_surname, v_first, v_mi, v_suffix,
    v_phone, v_username, v_contact
  );

  v_farm_line := concat_ws(', ', v_farm_house_no, v_farm_building, v_farm_street,
                          'Payanas', 'Torrijos', 'Marinduque', 'MIMAROPA Region', '4903');

  INSERT INTO farmer_profiles (
    user_id, is_verified, date_of_birth, gender,
    farm_name, farm_address, farm_street, farm_building, farm_house_no,
    land_area_hectares, years_farming, farm_ownership_type,
    proof_of_residency_url, proof_of_residency_name,
    proof_of_farming_url, proof_of_farming_name,
    valid_id_url, valid_id_name,
    bylaws_agreed_at, orientation_agreed_at
  ) VALUES (
    v_user_id, NOT v_by_officer, p_date_of_birth, p_gender,
    v_farm_name, v_farm_line, v_farm_street, v_farm_building, v_farm_house_no,
    p_land_area_hectares, p_years_farming, v_ownership,
    p_proof_of_residency_url, p_proof_of_residency_name,
    p_proof_of_farming_url, p_proof_of_farming_name,
    p_valid_id_url, p_valid_id_name,
    NOW(), NOW()
  );

  INSERT INTO member_capital_shares (farmer_id, share_value_per_unit, total_contribution)
  VALUES (v_user_id, COALESCE(p_share_value_per_unit, 2000), 0)
  ON CONFLICT (farmer_id) DO NOTHING;

  IF COALESCE(p_initial_contribution, 0) > 0 THEN
    INSERT INTO capital_contribution_events (farmer_id, amount, source, note, recorded_by)
    VALUES (v_user_id, p_initial_contribution, 'opening_balance',
            'Recorded at account creation', auth.uid());
  END IF;

  IF COALESCE(array_length(p_initial_crops, 1), 0) > 0 THEN
    PERFORM set_config('app.bypass_active_farmer_gate', 'true', true);
    INSERT INTO farmer_crops (farmer_id, crop_name, category, crop_master_id)
    SELECT DISTINCT ON (lower(trim(cm.crop_name)))
          v_user_id, cm.crop_name,
          CASE
            WHEN cm.category IN ('Grain', 'Legume', 'Root & Spice Crop', 'Fruit', 'Tree Crop', 'Vegetable', 'Other')
              THEN cm.category
            ELSE 'Other'
          END,
          cm.id
    FROM crop_master cm
    WHERE cm.is_active = TRUE
      AND EXISTS (
        SELECT 1 FROM unnest(p_initial_crops) AS x
        WHERE lower(trim(x)) = lower(trim(cm.crop_name))
      )
    ORDER BY lower(trim(cm.crop_name)), cm.sort_order, cm.created_at
    ON CONFLICT (farmer_id, crop_name) DO NOTHING;
    PERFORM set_config('app.bypass_active_farmer_gate', 'false', true);
  END IF;

  IF NOT v_by_officer THEN
    PERFORM public.issue_member_identifier(v_user_id, 'farmer', p_membership_year);
  ELSE
    INSERT INTO member_status_events (member_id, from_status, to_status, reason, actor_id)
    VALUES (v_user_id, NULL, 'pending', 'Application created by Officer', auth.uid());

    SELECT full_name INTO v_creator FROM user_information WHERE user_id = auth.uid();
    INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
    SELECT ur.user_id, 'member_pending', 'New Membership Application',
          v_name || ' was created by ' || COALESCE(v_creator, 'an Officer')
          || ' and needs your approval.',
          FALSE, NOW(), '/admin/farmers'
    FROM user_roles ur WHERE ur.role = 'admin' AND ur.status = 'active';
  END IF;

  RETURN v_user_id;
EXCEPTION
  WHEN unique_violation THEN
    IF SQLERRM ILIKE '%username%' THEN
      RAISE EXCEPTION 'This username is already taken.';
    END IF;
    RAISE;
END;
$function$;
REVOKE ALL ON FUNCTION public.create_farmer_account(
  text, text, text, text, text, text, text, date, text, numeric, numeric, text[], text, integer,
  text, text, text, text, numeric, integer, text,
  text, text, text, text, text, text, boolean, boolean
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_farmer_account(
  text, text, text, text, text, text, text, date, text, numeric, numeric, text[], text, integer,
  text, text, text, text, numeric, integer, text,
  text, text, text, text, text, text, boolean, boolean
) TO authenticated;

-- ── [H20 + L3 + L] Drop unguarded / retired RPCs, harden grants & actor label ─
DROP FUNCTION IF EXISTS public.delete_inventory_batch(uuid);

-- Remove retired Assistance / Harvest-Return referral RPCs (no longer used).
DROP FUNCTION IF EXISTS public.submit_assistance_request(uuid, jsonb, text, text);
DROP FUNCTION IF EXISTS public.cancel_my_assistance_request(uuid);
DROP FUNCTION IF EXISTS public.review_assistance_request(uuid, text, text);
DROP FUNCTION IF EXISTS public.get_my_assistance_options();
DROP FUNCTION IF EXISTS public.get_my_assistance_requests();
DROP FUNCTION IF EXISTS public.get_assistance_requests();
DROP FUNCTION IF EXISTS public.get_assistance_capital_check(uuid);

DO $$
BEGIN
  IF to_regprocedure('public.clear_must_change_password()') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.clear_must_change_password() FROM PUBLIC, anon;
    GRANT EXECUTE ON FUNCTION public.clear_must_change_password() TO authenticated;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.reactivate_member(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_status     TEXT;
  v_actor_role TEXT;
BEGIN
  IF NOT (public.is_staff() AND public.staff_can_manage('members')) THEN
    RAISE EXCEPTION 'Only authorized staff can reactivate a member.';
  END IF;

  SELECT status INTO v_status FROM user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Member not found';
  END IF;

  IF v_status <> 'suspended' THEN
    RAISE EXCEPTION 'Only a suspended member can be reactivated (current: %)', v_status;
  END IF;

  SELECT role INTO v_actor_role FROM user_roles WHERE user_id = auth.uid() LIMIT 1;

  UPDATE user_roles
  SET status = 'active',
      suspension_reason = NULL,
      suspended_until = NULL
  WHERE user_id = p_user_id;

  UPDATE member_restrictions
  SET status = 'closed',
      closed_at = now(),
      closed_by = auth.uid(),
      closed_by_name = (SELECT ui.full_name FROM user_information ui WHERE ui.user_id = auth.uid()),
      close_reason = 'Member reactivated'
  WHERE member_id = p_user_id AND status = 'active';

  INSERT INTO member_status_events (member_id, from_status, to_status, reason, actor_id)
  VALUES (
    p_user_id,
    v_status,
    'active',
    CASE WHEN v_actor_role = 'officer' THEN 'Reactivated by Officer' ELSE 'Reactivated by Manager' END,
    auth.uid()
  );

  INSERT INTO notifications (user_id, type, title, body, is_read, route_on_tap)
  VALUES (p_user_id, 'member_updated', 'Account Reactivated',
          'Your SP3 account has been reactivated. Welcome back!',
          false, '/farmer/profile');
END;
$function$;
REVOKE ALL ON FUNCTION public.reactivate_member(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reactivate_member(uuid) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
