-- One-time welcome "Congratulations" for newly onboarded accounts.
-- Run once in the Supabase SQL editor. Safe to re-run.
--
-- user_information.welcome_shown: false for an account that has not yet seen its
-- welcome. Every account that exists when this runs is marked true, so only
-- accounts created AFTER this script (new Buyers, Officers, Farmers) get one.
-- (The backfill runs only the first time, when the column is added.)
--
-- claim_welcome_congrats() returns true exactly once for the signed-in user:
--   * Buyer / Officer / Farmer only (the Manager never gets one);
--   * a Farmer only once approved (user_roles.status = 'active'). A Farmer who
--     registered or was added by an Officer is pending until the Manager approves,
--     and reaches the dashboard only after tapping Continue to SAGANA;
--   * a password reset or password change never touches this flag.

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'user_information'
      AND column_name = 'welcome_shown'
  ) THEN
    ALTER TABLE public.user_information
      ADD COLUMN welcome_shown boolean NOT NULL DEFAULT false;
    UPDATE public.user_information SET welcome_shown = true;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.claim_welcome_congrats()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid    uuid := auth.uid();
  v_role   text;
  v_status text;
  v_hit    boolean;
BEGIN
  IF v_uid IS NULL THEN
    RETURN false;
  END IF;

  SELECT role, status INTO v_role, v_status FROM user_roles WHERE user_id = v_uid;
  IF v_role IS NULL OR v_role NOT IN ('buyer', 'officer', 'farmer') THEN
    RETURN false;
  END IF;
  IF v_role = 'farmer' AND v_status IS DISTINCT FROM 'active' THEN
    RETURN false;
  END IF;

  UPDATE user_information
     SET welcome_shown = true
   WHERE user_id = v_uid AND welcome_shown = false
  RETURNING true INTO v_hit;

  RETURN COALESCE(v_hit, false);
END;
$$;

REVOKE ALL ON FUNCTION public.claim_welcome_congrats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_welcome_congrats() TO authenticated;

NOTIFY pgrst, 'reload schema';

-- Verify: expect one row, welcome_shown true for every pre-existing account
SELECT count(*) FILTER (WHERE welcome_shown) AS already_welcomed,
       count(*) FILTER (WHERE NOT welcome_shown) AS still_owed
FROM public.user_information;
