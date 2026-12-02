-- ═══════════════════════════════════════════════════════════════════════════
-- Historical Sample Harvest Data (2025) — Miku Nakano
-- ═══════════════════════════════════════════════════════════════════════════
-- Farmer ID:   5a9d502a-cbe4-4bf2-b89c-a6fc55534bcf
-- Farmer Name: Miku Nakano
--
-- Step 1: Remove any previously seeded SAMPLE_YOY_2025 rows.
-- Step 2: Insert 2025 sample harvest_records for Miku Nakano's approved crops.
-- ═══════════════════════════════════════════════════════════════════════════

DELETE FROM public.harvest_records
WHERE storage_location = 'SAMPLE_YOY_2025';

WITH sample_crops AS (
  SELECT
    fc.farmer_id,
    fc.id AS crop_id,
    COALESCE(cm.crop_name, fc.crop_name) AS crop_name,
    COALESCE(cm.category, 'Other') AS crop_category,
    ROW_NUMBER() OVER (ORDER BY fc.created_at ASC) AS rn
  FROM public.farmer_crops fc
  JOIN public.crop_master cm ON cm.id = fc.crop_master_id
  WHERE fc.farmer_id = '5a9d502a-cbe4-4bf2-b89c-a6fc55534bcf'
    AND cm.is_active = TRUE
  LIMIT 4
),
sample_dates AS (
  SELECT * FROM (VALUES
    (DATE '2025-01-18', 120.00),
    (DATE '2025-05-14', 145.00),
    (DATE '2025-10-12', 160.00),
    (DATE '2025-11-15', 135.00),
    (DATE '2025-12-02', 180.00)
  ) AS d(harvest_date, quantity_kg)
)
INSERT INTO public.harvest_records (
  farmer_id,
  crop_id,
  crop_name,
  crop_category,
  quantity_kg,
  batch_number,
  harvest_date,
  storage_location,
  unit,
  source_type
)
SELECT
  sc.farmer_id,
  sc.crop_id,
  sc.crop_name,
  sc.crop_category,
  sd.quantity_kg,
  'SAMPLE-2025-' || sc.rn || '-' || to_char(sd.harvest_date, 'YYYYMMDD'),
  sd.harvest_date,
  'SAMPLE_YOY_2025',
  'kg',
  'self'
FROM sample_crops sc
CROSS JOIN sample_dates sd;

-- Verify inserted rows for Miku Nakano:
SELECT crop_name, harvest_date, quantity_kg, batch_number
FROM public.harvest_records
WHERE farmer_id = '5a9d502a-cbe4-4bf2-b89c-a6fc55534bcf'
  AND storage_location = 'SAMPLE_YOY_2025'
ORDER BY crop_name, harvest_date;

-- ── Cleanup Query (run when done testing) ───────────────────────────────────
-- DELETE FROM public.harvest_records WHERE storage_location = 'SAMPLE_YOY_2025';
