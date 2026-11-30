-- ============================================================================
-- Audit Fix: Backfill missing route_on_tap on existing notifications
-- ============================================================================
-- Run this script manually in Supabase SQL Editor.
-- It sets route_on_tap for any existing notifications where route_on_tap IS NULL
-- based on recipient role and notification type/title.
-- ============================================================================

UPDATE public.notifications n
SET route_on_tap = CASE
  WHEN ur.role IN ('admin', 'officer') THEN
    CASE n.type
      WHEN 'order' THEN '/admin/marketplace/orders'
      WHEN 'listing' THEN '/admin/listings/pending'
      WHEN 'listing_submitted' THEN '/admin/listings/pending'
      WHEN 'loan' THEN '/admin/loans'
      WHEN 'loan_overdue' THEN '/admin/loans'
      WHEN 'price' THEN '/admin/prices'
      WHEN 'crop_request' THEN '/admin/crops/requests'
      WHEN 'cooperative_offer' THEN '/admin/marketplace/offer-to-cooperative'
      WHEN 'program' THEN '/admin/programs'
      WHEN 'capital' THEN '/admin/reports/contributions'
      WHEN 'member_pending' THEN '/admin/farmers'
      WHEN 'member_registered' THEN '/admin/farmers'
      WHEN 'member_updated' THEN '/admin/farmers'
      WHEN 'member_approved' THEN '/admin/farmers'
      WHEN 'member_rejected' THEN '/admin/farmers'
      WHEN 'low_stock' THEN '/admin/inventory'
      WHEN 'stock_depleted' THEN '/admin/inventory'
      ELSE '/admin/dashboard'
    END
  WHEN ur.role = 'buyer' THEN
    CASE n.type
      WHEN 'order' THEN '/buyer/orders'
      WHEN 'price' THEN '/buyer/prices'
      ELSE '/buyer/browse'
    END
  ELSE
    CASE n.type
      WHEN 'order' THEN '/farmer/profile/orders'
      WHEN 'listing' THEN '/farmer/marketplace'
      WHEN 'loan' THEN '/farmer/profile/loans'
      WHEN 'loan_overdue' THEN '/farmer/profile/loans'
      WHEN 'price' THEN '/farmer/market-rates'
      WHEN 'crop_request' THEN '/farmer/harvest/crops'
      WHEN 'cooperative_offer' THEN '/farmer/profile/cooperative-offers'
      WHEN 'program' THEN '/farmer/profile/programs/enrolled'
      WHEN 'capital' THEN '/farmer/profile/contribution'
      ELSE '/farmer/dashboard'
    END
END
FROM public.user_roles ur
WHERE n.user_id = ur.user_id
  AND n.route_on_tap IS NULL;
