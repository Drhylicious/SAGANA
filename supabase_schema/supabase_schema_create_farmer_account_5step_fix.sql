  -- ============================================================================
  -- SAGANA — Fix: create_farmer_account() 404 / 5-Step Signature & Officer Flow
  -- ============================================================================
  -- Root cause of 404 (Not Found) on POST /rest/v1/rpc/create_farmer_account:
  --   AddMemberRepository.createMember() calls create_farmer_account() with the
  --   29-parameter 5-step signature (name components, farm details, documents,
  --   and agreement flags), while the database still had an older overload.
  --   PostgREST returns 404 (PGRST202) when parameter names do not match any
  --   function in the schema cache.
  --
  -- What this script does (idempotent, single transaction):
  --   1. Drops all previous overloads of public.create_farmer_account.
  --   2. Recreates public.create_farmer_account(...) matching the 29-parameter
  --      5-step AddMemberRepository call.
  --   3. Preserves Manager vs Officer behavior:
  --        • Manager-created -> status = 'active' (auto-approved), is_verified = TRUE
  --        • Officer-created -> status = 'pending' (requires Manager approval),
  --          is_verified = FALSE, notifies Managers at /admin/farmers.
  --   4. Reloads the PostgREST schema cache.
  -- ============================================================================

  BEGIN;

  -- ─── 0. Allow Officers (with Members = manage) & Managers to upload to staff_uploads/ ──
  -- is_platform_admin() relies on the PostgREST transaction setting
  -- sagana.members_manage = 'on', which Supabase Storage does not set, so
  -- Storage uploads by Officers failed with 400 (RLS violation). Check
  -- staff_can_manage('members') directly here.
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
          AND (
            EXISTS (
              SELECT 1 FROM public.user_roles
              WHERE user_id = auth.uid() AND role = 'admin'
            )
            OR (
              EXISTS (
                SELECT 1 FROM public.user_roles
                WHERE user_id = auth.uid() AND role = 'officer'
              )
              AND public.staff_can_manage('members')
            )
          )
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
          AND (
            EXISTS (
              SELECT 1 FROM public.user_roles
              WHERE user_id = auth.uid() AND role = 'admin'
            )
            OR (
              EXISTS (
                SELECT 1 FROM public.user_roles
                WHERE user_id = auth.uid() AND role = 'officer'
              )
              AND public.staff_can_manage('members')
            )
          )
        )
      )
    );

  -- ─── 1. Drop any old overloads of create_farmer_account ─────────────────────
  DO $$
  DECLARE
    v_sig TEXT;
  BEGIN
    FOR v_sig IN
      SELECT oid::regprocedure::text
      FROM pg_proc
      WHERE pronamespace = 'public'::regnamespace
        AND proname = 'create_farmer_account'
    LOOP
      EXECUTE 'DROP FUNCTION IF EXISTS ' || v_sig;
    END LOOP;
  END;
  $$;

  -- ─── 2. Create the 5-step create_farmer_account() ───────────────────────────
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
      CASE WHEN COALESCE(p_bylaws_agreed, false) THEN NOW() ELSE NULL END,
      CASE WHEN COALESCE(p_orientation_agreed, false) THEN NOW() ELSE NULL END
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
  END IF;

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

  COMMIT;

  SELECT pg_notify('pgrst', 'reload schema');

  -- Verification: should return 1 row with the 29-parameter signature and
  -- authenticated=X/postgres in proacl:
  SELECT oid::regprocedure AS signature, proacl
  FROM pg_proc
  WHERE pronamespace = 'public'::regnamespace
    AND proname = 'create_farmer_account';
