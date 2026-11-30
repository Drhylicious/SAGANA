-- ─────────────────────────────────────────────────────────────────────────────
-- supabase_schema_farmer_5step_application.sql
--
-- Implements the 5-step Farmer Application Process across:
--   1. Farmer Self-Registration (register_account)
--   2. Manager / Officer Create Farmer Member (create_farmer_account)
--   3. Pending Applicant Edit & Resubmission (update_pending_farmer_application)
--
-- Steps:
--   1. Personal Information
--   2. Farm Information (replaces Address Information; Primary Crops optional)
--   3. Upload Documents (Proof of Residency, Proof of Farming, Valid ID)
--   4. Membership Agreement (Bylaws/Rules + Orientation + ₱100/month office notice)
--   5. Summary
--
-- SAFETY NOTICE:
--   - All currently approved ('active') Farmer accounts are left UNCHANGED.
--   - Existing Pending / Draft / Disapproved Farmer applicants keep their status
--     and have any legacy registration address copied into farmer_profiles.farm_*
--     so no pending application data is lost.
-- ─────────────────────────────────────────────────────────────────────────────

-- 1. Extend farmer_profiles with document uploads & membership agreement timestamps
ALTER TABLE public.farmer_profiles
  ADD COLUMN IF NOT EXISTS proof_of_residency_url  TEXT,
  ADD COLUMN IF NOT EXISTS proof_of_residency_name TEXT,
  ADD COLUMN IF NOT EXISTS proof_of_farming_url    TEXT,
  ADD COLUMN IF NOT EXISTS proof_of_farming_name   TEXT,
  ADD COLUMN IF NOT EXISTS valid_id_url            TEXT,
  ADD COLUMN IF NOT EXISTS valid_id_name           TEXT,
  ADD COLUMN IF NOT EXISTS bylaws_agreed_at        TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS orientation_agreed_at   TIMESTAMPTZ;

-- 2. Storage bucket for membership documents (PDF, Word, Images — max 10 MB)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'membership_documents',
  'membership_documents',
  true,
  10485760,
  ARRAY[
    'application/pdf',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'image/jpeg',
    'image/png',
    'image/webp'
  ]
)
ON CONFLICT (id) DO UPDATE SET
  public = true,
  file_size_limit = 10485760,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Membership docs authenticated read" ON storage.objects;
CREATE POLICY "Membership docs authenticated read"
  ON storage.objects FOR SELECT
  USING (bucket_id = 'membership_documents' AND auth.uid() IS NOT NULL);

DROP POLICY IF EXISTS "Membership docs owner or staff upload" ON storage.objects;
CREATE POLICY "Membership docs owner or staff upload"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'membership_documents'
    AND auth.uid() IS NOT NULL
    AND (
      (storage.foldername(name))[1] = auth.uid()::text
      OR (
        (storage.foldername(name))[1] = 'staff_uploads'
        AND is_platform_admin()
      )
    )
  );

DROP POLICY IF EXISTS "Membership docs owner or staff update" ON storage.objects;
CREATE POLICY "Membership docs owner or staff update"
  ON storage.objects FOR UPDATE
  USING (
    bucket_id = 'membership_documents'
    AND auth.uid() IS NOT NULL
    AND (
      (storage.foldername(name))[1] = auth.uid()::text
      OR (
        (storage.foldername(name))[1] = 'staff_uploads'
        AND is_platform_admin()
      )
    )
  );

-- 3. Preserve approved Farmer accounts; migrate existing Pending/Draft/Rejected
--    applicants' legacy registration address into farmer_profiles.farm_* so
--    no pending application loses its location data.
UPDATE public.farmer_profiles fp
SET
  farm_street   = COALESCE(NULLIF(trim(fp.farm_street), ''), ba.street),
  farm_building = COALESCE(NULLIF(trim(fp.farm_building), ''), ba.building),
  farm_house_no = COALESCE(NULLIF(trim(fp.farm_house_no), ''), ba.house_no),
  farm_address  = COALESCE(NULLIF(trim(fp.farm_address), ''), ba.address_line)
FROM public.user_roles ur
JOIN LATERAL (
  SELECT street, building, house_no, address_line
  FROM public.buyer_addresses
  WHERE user_id = ur.user_id
  ORDER BY is_default DESC, created_at ASC
  LIMIT 1
) ba ON TRUE
WHERE fp.user_id = ur.user_id
  AND ur.role = 'farmer'
  AND ur.status IN ('pending', 'draft', 'rejected')
  AND (
    NULLIF(trim(fp.farm_address), '') IS NULL
    OR NULLIF(trim(fp.farm_street), '') IS NULL
  );

-- 4. Replace register_account() with 5-step Farmer support (no buyer_addresses insert)
DROP FUNCTION IF EXISTS public.register_account(
  text, text, text, text, text, text, text, text, date, text, text, text, text
);
DROP FUNCTION IF EXISTS public.register_account(
  text, text, text, text, text, text, text, text, date, text,
  text, text, text, text, numeric, integer, text, text[],
  text, text, text, text, text, text, boolean, boolean
);

CREATE FUNCTION public.register_account(
  p_role                    text,
  p_surname                 text,
  p_first_name              text,
  p_username                text,
  p_middle_initial          text      DEFAULT NULL,
  p_suffix                  text      DEFAULT NULL,
  p_phone_number            text      DEFAULT NULL,
  p_contact_email           text      DEFAULT NULL,
  p_date_of_birth           date      DEFAULT NULL,
  p_gender                  text      DEFAULT NULL,
  p_farm_name               text      DEFAULT NULL,
  p_farm_street             text      DEFAULT NULL,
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
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_surname       text;
  v_first         text;
  v_mi            text;
  v_suffix        text;
  v_name          text;
  v_username      text := lower(trim(coalesce(p_username, '')));
  v_auth_email    text;
  v_phone         text;
  v_email         text;
  v_farm_name     text := NULLIF(trim(coalesce(p_farm_name, '')), '');
  v_farm_street   text := NULLIF(trim(coalesce(p_farm_street, '')), '');
  v_farm_building text := NULLIF(trim(coalesce(p_farm_building, '')), '');
  v_farm_house_no text := NULLIF(trim(coalesce(p_farm_house_no, '')), '');
  v_ownership     text := NULLIF(trim(coalesce(p_farm_ownership_type, '')), '');
  v_farm_line     text;
  v_status        text;
  v_code          text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF p_role IS NULL OR p_role NOT IN ('farmer', 'buyer') THEN
    RAISE EXCEPTION 'Invalid account type';
  END IF;
  IF EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = v_uid) THEN
    RAISE EXCEPTION 'This account is already set up';
  END IF;

  v_surname := public.normalize_name_part(p_surname, 'Surname');
  v_first   := public.normalize_name_part(p_first_name, 'First name');
  v_mi      := public.normalize_middle_initial(p_middle_initial);
  v_suffix  := public.normalize_name_suffix(p_suffix);
  IF v_surname IS NULL THEN
    RAISE EXCEPTION 'Please enter your surname.';
  END IF;
  IF v_first IS NULL THEN
    RAISE EXCEPTION 'Please enter your first name.';
  END IF;
  v_name := public.compose_full_name(v_first, v_mi, v_surname, v_suffix);

  IF v_username !~ '^[a-z0-9._-]{3,30}$' THEN
    RAISE EXCEPTION 'Username must be 3 to 30 characters: letters, numbers, dots, underscores or hyphens.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.user_information WHERE lower(trim(username)) = v_username) THEN
    RAISE EXCEPTION 'This username is already taken.';
  END IF;
  SELECT lower(email) INTO v_auth_email FROM auth.users WHERE id = v_uid;
  IF v_auth_email IS DISTINCT FROM v_username || '@sagana.local' THEN
    RAISE EXCEPTION 'The username does not match the account that was just created.';
  END IF;

  IF NULLIF(trim(coalesce(p_phone_number, '')), '') IS NOT NULL THEN
    v_phone := public.normalize_ph_mobile(p_phone_number);
    IF v_phone IS NULL THEN
      RAISE EXCEPTION 'Please enter a valid Philippine mobile number.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.user_information ui
      WHERE public.normalize_ph_mobile(ui.phone_number) = v_phone
    ) THEN
      RAISE EXCEPTION 'This phone number is already used by another account.';
    END IF;
  END IF;

  v_email := NULLIF(lower(trim(coalesce(p_contact_email, ''))), '');
  IF v_email IS NOT NULL THEN
    IF NOT public.is_valid_email(v_email) THEN
      RAISE EXCEPTION 'Please enter a valid email address.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.user_information ui
      WHERE lower(trim(ui.contact_email)) = v_email
    ) THEN
      RAISE EXCEPTION 'This email address is already used by another account.';
    END IF;
  END IF;

  IF p_role = 'farmer' THEN
    IF p_date_of_birth IS NULL THEN
      RAISE EXCEPTION 'Date of birth is required.';
    END IF;
    IF p_date_of_birth > (CURRENT_DATE - INTERVAL '18 years') THEN
      RAISE EXCEPTION 'You must be at least 18 years old to register as a cooperative member.';
    END IF;
    IF p_gender IS NULL OR p_gender NOT IN ('male', 'female', 'prefer_not_to_say') THEN
      RAISE EXCEPTION 'Please select a gender.';
    END IF;
    IF v_farm_name IS NULL THEN
      RAISE EXCEPTION 'Farm name is required.';
    END IF;
    IF v_farm_street IS NULL OR v_farm_house_no IS NULL THEN
      RAISE EXCEPTION 'Farm street and house number are required.';
    END IF;
    IF p_land_area_hectares IS NULL OR p_land_area_hectares <= 0 THEN
      RAISE EXCEPTION 'Land area must be greater than zero.';
    END IF;
    IF p_years_farming IS NULL OR p_years_farming < 0 THEN
      RAISE EXCEPTION 'Years of farming is required.';
    END IF;
    IF v_ownership IS NULL THEN
      RAISE EXCEPTION 'Land ownership type is required.';
    END IF;
    IF NULLIF(trim(coalesce(p_proof_of_residency_url, '')), '') IS NULL
       OR NULLIF(trim(coalesce(p_proof_of_farming_url, '')), '') IS NULL
       OR NULLIF(trim(coalesce(p_valid_id_url, '')), '') IS NULL THEN
      RAISE EXCEPTION 'All three required membership documents must be uploaded.';
    END IF;
    IF NOT COALESCE(p_bylaws_agreed, false)
       OR NOT COALESCE(p_orientation_agreed, false) THEN
      RAISE EXCEPTION 'Please agree to the cooperative bylaws and pre-membership orientation.';
    END IF;
  END IF;

  v_status := CASE p_role WHEN 'farmer' THEN 'pending' ELSE 'active' END;

  INSERT INTO public.user_roles (user_id, role, status, application_attempts)
  VALUES (v_uid, p_role, v_status, CASE WHEN p_role = 'farmer' THEN 1 ELSE 0 END);

  INSERT INTO public.user_information (
    user_id, full_name, surname, first_name, middle_initial, suffix,
    phone_number, contact_email, username
  ) VALUES (
    v_uid, v_name, v_surname, v_first, v_mi, v_suffix,
    v_phone, v_email, v_username
  );

  IF p_role = 'farmer' THEN
    v_farm_line := concat_ws(', ', v_farm_house_no, v_farm_building, v_farm_street,
                             'Payanas', 'Torrijos', 'Marinduque', 'MIMAROPA Region', '4903');

    INSERT INTO public.farmer_profiles (
      user_id, is_verified, date_of_birth, gender,
      farm_name, farm_address, farm_street, farm_building, farm_house_no,
      land_area_hectares, years_farming, farm_ownership_type,
      proof_of_residency_url, proof_of_residency_name,
      proof_of_farming_url, proof_of_farming_name,
      valid_id_url, valid_id_name,
      bylaws_agreed_at, orientation_agreed_at
    ) VALUES (
      v_uid, FALSE, p_date_of_birth, p_gender,
      v_farm_name, v_farm_line, v_farm_street, v_farm_building, v_farm_house_no,
      p_land_area_hectares, p_years_farming, v_ownership,
      p_proof_of_residency_url, p_proof_of_residency_name,
      p_proof_of_farming_url, p_proof_of_farming_name,
      p_valid_id_url, p_valid_id_name,
      NOW(), NOW()
    );

    IF COALESCE(array_length(p_primary_crops, 1), 0) > 0 THEN
      PERFORM set_config('app.bypass_active_farmer_gate', 'true', true);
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
      PERFORM set_config('app.bypass_active_farmer_gate', 'false', true);
    END IF;

    INSERT INTO public.member_status_events (member_id, from_status, to_status, reason, actor_id)
    VALUES (v_uid, NULL, 'pending', 'Registered - awaiting Manager review', v_uid);

    INSERT INTO public.notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
    SELECT ur.user_id, 'member_pending', 'New Membership Application',
           v_name || ' registered and needs review.', FALSE, NOW(), '/admin/farmers'
    FROM public.user_roles ur WHERE ur.role = 'admin';
  ELSE
    INSERT INTO public.buyer_profiles (user_id) VALUES (v_uid);
  END IF;

  v_code := public.issue_member_identifier(v_uid, p_role, NULL);

  RETURN jsonb_build_object('user_id', v_uid, 'member_code', v_code, 'status', v_status);
EXCEPTION
  WHEN unique_violation THEN
    IF SQLERRM ILIKE '%username%' THEN
      RAISE EXCEPTION 'This username is already taken.';
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.register_account(
  text, text, text, text, text, text, text, text, date, text,
  text, text, text, text, numeric, integer, text, text[],
  text, text, text, text, text, text, boolean, boolean
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_account(
  text, text, text, text, text, text, text, text, date, text,
  text, text, text, text, numeric, integer, text, text[],
  text, text, text, text, text, text, boolean, boolean
) TO authenticated;

-- 5. Replace create_farmer_account() with 5-step support & Officer vs Manager approval
DROP FUNCTION IF EXISTS public.create_farmer_account(
  text, text, text, text, text, text, text, date, text, numeric, numeric, text[], text, integer,
  text, text, text
);
DROP FUNCTION IF EXISTS public.create_farmer_account(
  text, text, text, text, text, text, text, date, text, numeric, numeric, text[], text, integer,
  text, text, text, text, numeric, integer, text,
  text, text, text, text, text, text, boolean, boolean
);

CREATE FUNCTION public.create_farmer_account(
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
  v_by_officer    boolean := is_officer();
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
  IF NOT is_platform_admin() THEN
    RAISE EXCEPTION 'Unauthorized';
  END IF;
  IF NOT has_staff_permission(auth.uid(), 'members', 'manage') THEN
    RAISE EXCEPTION 'View-only access: you cannot add members.';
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
    RAISE EXCEPTION 'Member must be at least 18 years old';
  END IF;

  IF p_gender IS NOT NULL
     AND p_gender NOT IN ('male', 'female', 'prefer_not_to_say') THEN
    RAISE EXCEPTION 'Invalid gender value';
  END IF;

  IF v_farm_name IS NULL THEN
    RAISE EXCEPTION 'Farm name is required.';
  END IF;
  IF v_farm_street IS NULL OR v_farm_house_no IS NULL THEN
    RAISE EXCEPTION 'Farm street and house number are required.';
  END IF;
  IF p_land_area_hectares IS NULL OR p_land_area_hectares <= 0 THEN
    RAISE EXCEPTION 'Land area must be greater than zero.';
  END IF;
  IF p_years_farming IS NULL OR p_years_farming < 0 THEN
    RAISE EXCEPTION 'Years of farming is required.';
  END IF;
  IF v_ownership IS NULL THEN
    RAISE EXCEPTION 'Land ownership type is required.';
  END IF;
  IF NULLIF(trim(coalesce(p_proof_of_residency_url, '')), '') IS NULL
     OR NULLIF(trim(coalesce(p_proof_of_farming_url, '')), '') IS NULL
     OR NULLIF(trim(coalesce(p_valid_id_url, '')), '') IS NULL THEN
    RAISE EXCEPTION 'All three required membership documents must be uploaded.';
  END IF;
  IF NOT COALESCE(p_bylaws_agreed, false)
     OR NOT COALESCE(p_orientation_agreed, false) THEN
    RAISE EXCEPTION 'Membership agreement and orientation confirmation are required.';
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

  -- Manager-created: active (auto-approved). Officer-created: pending (requires Manager approval).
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
    SELECT v_user_id, cm.crop_name,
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
    ON CONFLICT (farmer_id, crop_name) DO NOTHING;
    PERFORM set_config('app.bypass_active_farmer_gate', 'false', true);
  END IF;

  PERFORM public.issue_member_identifier(v_user_id, 'farmer', p_membership_year);

  IF v_by_officer THEN
    SELECT full_name INTO v_creator FROM user_information WHERE user_id = auth.uid();
    INSERT INTO notifications (user_id, type, title, body, is_read, created_at, route_on_tap)
    SELECT ur.user_id, 'member_pending', 'New Membership Application',
           v_name || ' was created by ' || COALESCE(v_creator, 'an Officer')
           || ' and needs your approval.',
           FALSE, NOW(), '/admin/farmers'
    FROM user_roles ur WHERE ur.role = 'admin';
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

-- 6. Pending / Disapproved Farmer Applicant update helper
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
  v_farm_building text := NULLIF(trim(coalesce(p_farm_building, '')), '');
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT status INTO v_status FROM public.user_roles WHERE user_id = v_uid;
  IF v_status NOT IN ('pending', 'draft', 'rejected') THEN
    RAISE EXCEPTION 'Only pending or disapproved applications can be updated here.';
  END IF;

  v_farm_line := concat_ws(', ', trim(coalesce(p_farm_house_no, '')), v_farm_building,
                           trim(coalesce(p_farm_street, '')),
                           'Payanas', 'Torrijos', 'Marinduque', 'MIMAROPA Region', '4903');

  UPDATE public.farmer_profiles
  SET
    farm_name               = trim(p_farm_name),
    farm_address            = v_farm_line,
    farm_street             = trim(p_farm_street),
    farm_building           = v_farm_building,
    farm_house_no           = trim(p_farm_house_no),
    land_area_hectares      = p_land_area_hectares,
    years_farming           = p_years_farming,
    farm_ownership_type     = trim(p_farm_ownership_type),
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

-- 7. Allow unauthenticated (anon) applicants on RegisterScreen to read active
-- crops from Crop Management and active farm ownership types.
GRANT SELECT ON public.crop_master TO anon;
DROP POLICY IF EXISTS "crop_master: anon reads active" ON public.crop_master;
CREATE POLICY "crop_master: anon reads active"
  ON public.crop_master FOR SELECT TO anon
  USING (is_active = TRUE);

GRANT SELECT ON public.farm_ownership_types TO anon;
DROP POLICY IF EXISTS "farm_ownership_types: anon reads active" ON public.farm_ownership_types;
CREATE POLICY "farm_ownership_types: anon reads active"
  ON public.farm_ownership_types FOR SELECT TO anon
  USING (is_active = TRUE);

DROP POLICY IF EXISTS "farmer_crops: approved farmers only (read)" ON public.farmer_crops;
DROP POLICY IF EXISTS "farmer_crops: farmer reads own" ON public.farmer_crops;
CREATE POLICY "farmer_crops: farmer reads own"
  ON public.farmer_crops FOR SELECT TO authenticated
  USING (auth.uid() = farmer_id);

-- 8. Allow register_account() and update_pending_farmer_application() (both
-- SECURITY DEFINER) to write the applicant's Primary Crops to farmer_crops
-- without weakening trg_active_farmer_write for direct client writes.
CREATE OR REPLACE FUNCTION public.enforce_active_farmer_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid    uuid := auth.uid();
  v_role   text;
  v_status text;
BEGIN
  IF current_setting('app.bypass_active_farmer_gate', true) = 'true' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;

  IF v_uid IS NOT NULL THEN
    SELECT role, status INTO v_role, v_status FROM public.user_roles WHERE user_id = v_uid;
    IF v_role = 'farmer' AND v_status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION '%', CASE v_status
        WHEN 'pending'   THEN 'Your membership is pending approval. This feature is available once the SP3 Manager approves your application.'
        WHEN 'rejected'  THEN 'Your membership application was disapproved. This feature is not available to you.'
        WHEN 'suspended' THEN 'Your account is suspended. This feature is not available right now.'
        ELSE 'Please finish and submit your membership application first.'
      END;
    END IF;
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

NOTIFY pgrst, 'reload schema';
