-- Notebook layout: 'pages' (a stack of US-Letter pages, the only kind so far)
-- or 'infinite' (one canvas that grows as you write). Chosen when the
-- notebook is created and never changed afterwards: the sync upsert and the
-- PATCH allow-list both leave it alone. Every existing row is a 'pages' one.
ALTER TABLE hnotes ADD COLUMN layout TEXT NOT NULL DEFAULT 'pages'
  CONSTRAINT hnotes_layout_check CHECK (layout IN ('pages', 'infinite'));
