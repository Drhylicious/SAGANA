-- Notify staff when someone requests password reset assistance.
-- Run once in the Supabase SQL editor. Safe to re-run.
--
-- Replaces request_password_assistance() (same signature and the same
-- no-enumeration behaviour: still returns void whether or not the username
-- exists, still silent on a duplicate pending request). The only addition: when
-- a NEW pending request is created, every active Manager and Officer gets a
-- notification that opens the Requests tab of Manage Accounts.
-- notify_staff() is an existing helper (supabase_schema_phase2_notification_completeness.sql).

CREATE OR REPLACE FUNCTION public.request_password_assistance(p_username TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id UUID;
  v_name    TEXT;
  v_user    TEXT := lower(trim(p_username));
BEGIN
  SELECT user_id, COALESCE(NULLIF(trim(full_name), ''), username)
    INTO v_user_id, v_name
  FROM user_information
  WHERE username = v_user;

  IF v_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM password_reset_requests
    WHERE user_id = v_user_id AND status = 'pending'
  ) THEN
    INSERT INTO password_reset_requests (user_id, username)
    VALUES (v_user_id, v_user);

    PERFORM public.notify_staff(
      'system',
      'Password Help Request',
      v_name || ' (' || v_user || ') asked for help with their password.',
      '/admin/members/farmer-accounts?tab=requests'
    );
  END IF;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.request_password_assistance(TEXT) TO anon, authenticated;

-- Live updates for the red dots (ignore the error if already a member).
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.password_reset_requests;
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verify: expect true, true
SELECT pg_get_functiondef('public.request_password_assistance(text)'::regprocedure) ILIKE '%notify_staff%' AS notifies_staff,
       EXISTS (SELECT 1 FROM pg_publication_tables
               WHERE pubname = 'supabase_realtime' AND tablename = 'password_reset_requests') AS realtime_on;
