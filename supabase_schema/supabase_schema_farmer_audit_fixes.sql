-- Farmer-side audit fixes:
-- Ensure top_harvested_crops and crop_cycle_volumes only sum the Farmer's own
-- ('self') harvests in kg, matching all app-side harvest queries.

BEGIN;

CREATE OR REPLACE VIEW public.top_harvested_crops AS
SELECT
  COALESCE(cm.crop_name, hr.crop_name) AS crop_name,
  SUM(hr.quantity_kg) AS total_kg
FROM public.harvest_records hr
LEFT JOIN public.farmer_crops fc ON fc.id = hr.crop_id
LEFT JOIN public.crop_master cm ON cm.id = fc.crop_master_id
WHERE hr.harvest_date >= NOW() - INTERVAL '90 days'
  AND hr.unit = 'kg'
  AND hr.source_type = 'self'
GROUP BY COALESCE(cm.crop_name, hr.crop_name);

CREATE OR REPLACE VIEW public.crop_cycle_volumes AS
SELECT
  COALESCE(cm.crop_name, hr.crop_name) AS crop_name,
  FLOOR(EXTRACT(EPOCH FROM (NOW() - hr.harvest_date)) / (30 * 86400))::INT AS cycle_index,
  SUM(hr.quantity_kg) AS cycle_volume_kg
FROM public.harvest_records hr
LEFT JOIN public.farmer_crops fc ON fc.id = hr.crop_id
LEFT JOIN public.crop_master cm ON cm.id = fc.crop_master_id
WHERE hr.harvest_date >= NOW() - INTERVAL '180 days'
  AND hr.unit = 'kg'
  AND hr.source_type = 'self'
GROUP BY COALESCE(cm.crop_name, hr.crop_name), cycle_index;

GRANT SELECT ON public.top_harvested_crops TO authenticated;
GRANT SELECT ON public.crop_cycle_volumes TO authenticated;

-- Ensure farmer_expenses publishes live INSERT/UPDATE/DELETE events to
-- staff screens (Farmer Details > Expenses and Expense Report).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
     WHERE pubname = 'supabase_realtime'
       AND schemaname = 'public'
       AND tablename = 'farmer_expenses'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.farmer_expenses;
  END IF;
END $$;

COMMIT;

NOTIFY pgrst, 'reload schema';
