-- ============================================================================
-- SAGANA — Farmer Pending Edit Listing IDs RPC
-- ============================================================================
-- listing_edit_requests has RLS restricted to staff ("listing_edit_requests:
-- staff reads") so Farmers cannot see reviewer identities directly.
-- This SECURITY DEFINER RPC returns only the authenticated Farmer's own
-- listing IDs that currently have a 'pending' edit request, so the Farmer's
-- My Listings screen can show them as Pending Approval consistently with
-- the Staff Side.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_my_pending_edit_listing_ids()
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(DISTINCT r.listing_id), '[]'::jsonb)
  FROM public.listing_edit_requests r
  WHERE r.farmer_id = auth.uid()
    AND r.status = 'pending';
$$;

REVOKE ALL ON FUNCTION public.get_my_pending_edit_listing_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_pending_edit_listing_ids() TO authenticated;
