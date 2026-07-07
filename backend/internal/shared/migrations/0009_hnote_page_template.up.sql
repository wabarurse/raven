-- Per-page procedural background template (blank white / blank dark / grid /
-- lined), rendered natively on-device. Defaults to 'blank'. The mobile client
-- is the single writer; desktop (view-only) ignores it (it renders composite
-- preview PNGs that already include the background).
ALTER TABLE hnote_pages ADD COLUMN template TEXT NOT NULL DEFAULT 'blank';
