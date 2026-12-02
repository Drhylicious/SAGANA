-- ═══════════════════════════════════════════════════════════════════════════
-- Shelf-Life s08 — Keep Expired (Unavailable) Listings Visible to Buyers/Guests
-- ═══════════════════════════════════════════════════════════════════════════
-- Changes:
--   1. Drops the RESTRICTIVE RLS policy that hid shelf-life-unavailable
--      listings from Buyers. Purchasing remains blocked by the orders trigger
--      and place_order() RPC.
--   2. Reverses the s01 filter on public_marketplace_listings and
--      public_listed_crop_names so Guest browsing also sees Unavailable
--      listings as greyed-out cards.
--   3. Exposes public.get_unavailable_listing_ids() returning ONLY listing UUIDs
--      where listing_shelf_life.unavailable = TRUE (no shelf-life dates or
--      notes are exposed to Buyers or Guests).
-- ═══════════════════════════════════════════════════════════════════════════

-- 1) Allow Buyers to see approved listings that are shelf-life Unavailable
DROP POLICY IF EXISTS "marketplace_listings: shelf-life unavailable hidden"
  ON public.marketplace_listings;

-- 2) Restore guest browsing visibility for Unavailable listings
DO $unpatch$
DECLARE
  v_oid oid;
  v_def text;
  v_new text;
BEGIN
  FOR v_oid IN
    SELECT p.oid FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace
      AND p.proname IN ('public_marketplace_listings', 'public_listed_crop_names')
  LOOP
    v_def := pg_get_functiondef(v_oid);
    IF v_def NOT ILIKE '%_listing_shelf_unavailable%' THEN
      CONTINUE;
    END IF;
    v_new := regexp_replace(
      v_def,
      $p$\s+AND\s+NOT\s+public\._listing_shelf_unavailable\s*\(\s*ml\.id\s*\)$p$,
      '',
      'gi'
    );
    IF v_new IS DISTINCT FROM v_def THEN
      EXECUTE v_new;
    END IF;
  END LOOP;
END
$unpatch$;

-- 3) Safe boolean/ID list for Buyer & Guest UIs (no shelf-life metadata leaked)
CREATE OR REPLACE FUNCTION public.get_unavailable_listing_ids()
RETURNS UUID[]
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(array_agg(x.listing_id), ARRAY[]::UUID[])
  FROM public.listing_shelf_life x
  JOIN public.marketplace_listings ml ON ml.id = x.listing_id
  WHERE x.unavailable = TRUE
    AND ml.status = 'approved';
$$;

REVOKE ALL ON FUNCTION public.get_unavailable_listing_ids() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_unavailable_listing_ids() TO anon, authenticated;
