-- =============================================================================
-- SAGANA: Configurable Monthly Membership Contribution Amount
-- =============================================================================
-- Stores the required monthly membership contribution (default ₱100.00) in
-- public.capital_share_rates alongside the two Capital Share percentage rates.
--   * Manager-only updates: enforced by existing "capital_share_rates: manager update"
--     RLS policy (public.is_manager()).
--   * Public/pre-login read: get_membership_contribution_amount() is granted to
--     anon and authenticated so Step 4: Member Agreement on both Farmer
--     Registration and Staff Create Farmer Member reads the same configured amount.
-- =============================================================================

BEGIN;

ALTER TABLE public.capital_share_rates
  ADD COLUMN IF NOT EXISTS monthly_contribution_amount NUMERIC(10,2)
  NOT NULL DEFAULT 100.00;

ALTER TABLE public.capital_share_rates
  DROP CONSTRAINT IF EXISTS capital_share_rates_monthly_contribution_amount_check;

ALTER TABLE public.capital_share_rates
  ADD CONSTRAINT capital_share_rates_monthly_contribution_amount_check
  CHECK (monthly_contribution_amount > 0 AND monthly_contribution_amount <= 100000);

CREATE OR REPLACE FUNCTION public.get_membership_contribution_amount()
RETURNS NUMERIC
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT monthly_contribution_amount FROM public.capital_share_rates WHERE id = 1),
    100.00
  );
$$;

REVOKE ALL ON FUNCTION public.get_membership_contribution_amount() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_membership_contribution_amount() TO anon, authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
