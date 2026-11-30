-- ============================================================
-- SAGANA — Staff Audit Fixes (Permissions & Accountability)
--
-- Apply in Supabase SQL Editor. Safe to re-run.
--
-- Covers:
--   1. Capital Share Settings: Manager-only UPDATE (Officers can view).
--   2. Broadcast Announcements: open to all Officers (remove from
--      staff_permission_targets so View-Only Dashboard Officers are not blocked).
--   3. Register newer RPCs in staff_permission_targets so View-Only Officers
--      are blocked at the database layer.
--   4. Create Officer Account & Set Officer Permissions: Manager-only.
--   5. Accountability trigger on program_sale_shares.
-- ============================================================

BEGIN;

-- 1. Capital Share Settings: Manager-only write, all staff read
DROP POLICY IF EXISTS "capital_share_rates: staff update" ON public.capital_share_rates;
CREATE POLICY "capital_share_rates: staff update"
  ON public.capital_share_rates FOR UPDATE
  USING (public.is_manager())
  WITH CHECK (public.is_manager());

-- 2. Broadcast Announcements: allow all Officers regardless of Dashboard access
DELETE FROM public.staff_permission_targets
 WHERE (kind = 'rpc' AND name = 'send_broadcast')
    OR (kind = 'table' AND name = 'broadcast_logs');

-- 3. Newer Staff RPCs: enforce module Manage permission
INSERT INTO public.staff_permission_targets (kind, name, module) VALUES
  ('rpc', 'restore_inventory_item', 'dashboard'),
  ('rpc', 'set_crop_request_shelf_life', 'dashboard'),
  ('rpc', 'set_crop_request_storage_life', 'dashboard'),
  ('rpc', 'record_program_share_payment', 'dashboard'),
  ('rpc', 'record_monthly_contribution_payment', 'members'),
  ('rpc', 'set_monthly_contribution_waiver', 'members')
ON CONFLICT (kind, name) DO UPDATE SET module = EXCLUDED.module;

-- 4a. Set Officer Permissions: Manager-only
CREATE OR REPLACE FUNCTION public.set_officer_permissions(p_user_id uuid, p_permissions jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'Unauthorized';
  END IF;
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'Only the Manager can change Officer permissions.';
  END IF;
  IF p_user_id IS NULL OR NOT EXISTS (
       SELECT 1 FROM user_roles WHERE user_id = p_user_id AND role = 'officer') THEN
    RAISE EXCEPTION 'Permissions can only be set for an Officer account.';
  END IF;
  IF p_user_id = auth.uid() THEN
    RAISE EXCEPTION 'You cannot change your own access.';
  END IF;

  PERFORM public._apply_officer_permissions(p_user_id, p_permissions);

  RETURN public.get_officer_permissions(p_user_id);
END;
$$;
GRANT EXECUTE ON FUNCTION public.set_officer_permissions(uuid, jsonb) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.set_officer_permissions(uuid, jsonb) FROM anon;

-- 4b. Create Officer Account: Manager-only
CREATE OR REPLACE FUNCTION public.create_officer_account(
  p_username        text,
  p_password        text,
  p_surname         text,
  p_first_name      text,
  p_middle_initial  text    DEFAULT NULL,
  p_suffix          text    DEFAULT NULL,
  p_date_of_birth   date    DEFAULT NULL,
  p_gender          text    DEFAULT NULL,
  p_email           text    DEFAULT NULL,
  p_phone_number    text    DEFAULT NULL,
  p_permissions     jsonb   DEFAULT NULL,
  p_membership_year integer DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
  v_user_id  UUID;
  v_username TEXT := lower(trim(coalesce(p_username, '')));
  v_surname  TEXT;
  v_first    TEXT;
  v_mi       TEXT;
  v_suffix   TEXT;
  v_name     TEXT;
  v_email    TEXT;
  v_phone    TEXT;
  v_contact  TEXT := NULLIF(lower(trim(COALESCE(p_email, ''))), '');
BEGIN
  IF NOT public.is_manager() THEN
    RAISE EXCEPTION 'Unauthorized: only the Manager can create Officer accounts';
  END IF;

  v_surname := public.normalize_name_part(p_surname, 'Surname');
  v_first   := public.normalize_name_part(p_first_name, 'First name');
  v_mi      := public.normalize_middle_initial(p_middle_initial);
  v_suffix  := public.normalize_name_suffix(p_suffix);
  IF v_surname IS NULL THEN
    RAISE EXCEPTION 'Please enter the surname.';
  END IF;
  IF v_first IS NULL THEN
    RAISE EXCEPTION 'Please enter the first name.';
  END IF;
  v_name := public.compose_full_name(v_first, v_mi, v_surname, v_suffix);

  IF v_username !~ '^[a-z0-9._-]{3,30}$' THEN
    RAISE EXCEPTION 'Username must be 3 to 30 characters: letters, numbers, dots, underscores or hyphens.';
  END IF;
  IF EXISTS (SELECT 1 FROM user_information WHERE lower(trim(username)) = v_username) THEN
    RAISE EXCEPTION 'This username is already taken.';
  END IF;

  IF p_date_of_birth IS NOT NULL
     AND p_date_of_birth > (CURRENT_DATE - INTERVAL '18 years') THEN
    RAISE EXCEPTION 'Officer must be at least 18 years old';
  END IF;

  IF p_gender IS NOT NULL
     AND p_gender NOT IN ('male', 'female', 'prefer_not_to_say') THEN
    RAISE EXCEPTION 'Invalid gender value';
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
    ) THEN
      RAISE EXCEPTION 'This email address is already used by another account.';
    END IF;
  END IF;

  IF p_permissions IS NOT NULL AND jsonb_typeof(p_permissions) <> 'object' THEN
    RAISE EXCEPTION 'Permissions must be an object of module: level pairs.';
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
    jsonb_build_object('sub', v_user_id::text, 'email', v_email,
                       'email_verified', false, 'phone_verified', false),
    'email', NOW(), NOW(), NOW()
  );

  INSERT INTO user_roles (user_id, role, status, must_change_password)
  VALUES (v_user_id, 'officer', 'active', true);

  INSERT INTO user_information (
    user_id, full_name, surname, first_name, middle_initial, suffix,
    phone_number, username, contact_email
  ) VALUES (
    v_user_id, v_name, v_surname, v_first, v_mi, v_suffix,
    v_phone, v_username, v_contact
  );

  INSERT INTO officer_profiles (user_id, position, date_of_birth, gender)
  VALUES (v_user_id, NULL, p_date_of_birth, p_gender);

  PERFORM public._apply_officer_permissions(v_user_id, p_permissions, 'manage');

  PERFORM public.issue_member_identifier(v_user_id, 'officer', p_membership_year);

  RETURN v_user_id;
EXCEPTION
  WHEN unique_violation THEN
    IF SQLERRM ILIKE '%username%' THEN
      RAISE EXCEPTION 'This username is already taken.';
    END IF;
    RAISE;
END;
$function$;
REVOKE ALL ON FUNCTION public.create_officer_account(
  text, text, text, text, text, text, date, text, text, text, jsonb, integer
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_officer_account(
  text, text, text, text, text, text, date, text, text, text, jsonb, integer
) TO authenticated;

-- 5. Accountability trigger on program_sale_shares (if table exists)
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
     WHERE table_schema = 'public' AND table_name = 'program_sale_shares'
  ) THEN
    DROP TRIGGER IF EXISTS trg_audit_staff_change ON public.program_sale_shares;
    CREATE TRIGGER trg_audit_staff_change
      AFTER INSERT OR UPDATE OR DELETE ON public.program_sale_shares
      FOR EACH ROW EXECUTE FUNCTION public.audit_staff_change('dashboard', '');
  END IF;
END $$;

COMMIT;

NOTIFY pgrst, 'reload schema';
