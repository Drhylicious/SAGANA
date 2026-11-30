-- ============================================================================
-- SAGANA — Keep Status History (`member_status_events`) for Applicant Attempts Only
--
-- FOR YOUR REVIEW — NOT APPLIED. Safe to re-run (idempotent).
--
-- WHAT THIS SCRIPT DOES:
--   1. Removes any suspension/reactivation rows from `public.member_status_events`
--      so Status History only contains application-attempt events
--      (`pending` / `rejected`). Suspensions and restrictions live exclusively
--      in `member_suspensions` and `member_restrictions`.
--   2. Updates `suspend_member()` and `reactivate_member()` so future
--      suspensions/reactivations do not write into `member_status_events`.
-- ============================================================================

BEGIN;

DELETE FROM public.member_status_events
 WHERE to_status NOT IN ('pending', 'rejected');

CREATE OR REPLACE FUNCTION public.suspend_member(
  p_user_id uuid,
  p_reason text,
  p_suspended_until timestamp with time zone DEFAULT NULL::timestamp with time zone
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_status TEXT;
BEGIN
  IF NOT (is_platform_admin() OR (EXISTS (SELECT 1 FROM public.officer_profiles o WHERE o.user_id = auth.uid()) AND EXISTS (SELECT 1 FROM public.user_roles r WHERE r.user_id = p_user_id AND r.role = 'buyer'))) THEN
    RAISE EXCEPTION 'Unauthorized';
  END IF;
  IF EXISTS (SELECT 1 FROM public.user_roles r WHERE r.user_id = p_user_id AND r.role IN ('admin', 'officer')) THEN
    RAISE EXCEPTION 'Manager and Officer accounts cannot be suspended';
  END IF;
  IF p_reason IS NULL OR trim(p_reason) = '' THEN
    RAISE EXCEPTION 'A suspension reason is required';
  END IF;
  IF p_suspended_until IS NOT NULL AND p_suspended_until <= now() THEN
    RAISE EXCEPTION 'The reactivation date must be in the future';
  END IF;

  SELECT status INTO v_status FROM user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Member not found';
  END IF;

  UPDATE user_roles
     SET status = 'suspended',
         suspension_reason = trim(p_reason),
         suspended_until = p_suspended_until
   WHERE user_id = p_user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.reactivate_member(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_status TEXT;
BEGIN
  IF NOT (is_platform_admin() OR (EXISTS (SELECT 1 FROM public.officer_profiles o WHERE o.user_id = auth.uid()) AND EXISTS (SELECT 1 FROM public.user_roles r WHERE r.user_id = p_user_id AND r.role = 'buyer'))) THEN
    RAISE EXCEPTION 'Unauthorized';
  END IF;

  SELECT status INTO v_status FROM user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Member not found';
  END IF;
  IF v_status <> 'suspended' THEN
    RAISE EXCEPTION 'Only a suspended member can be reactivated (current: %)', v_status;
  END IF;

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

  INSERT INTO notifications (user_id, type, title, body, is_read, route_on_tap)
  VALUES (p_user_id, 'member_updated', 'Account Reactivated',
          'Your SP3 account has been reactivated. Welcome back!',
          false, '/farmer/profile');
END;
$function$;

COMMIT;
