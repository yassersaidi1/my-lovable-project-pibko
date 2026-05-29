
-- Add sync source tracking to prevent sync loops
ALTER TABLE public.yintflix_accounts
  ADD COLUMN IF NOT EXISTS last_sync_source text NOT NULL DEFAULT 'system'
    CHECK (last_sync_source IN ('system','sheet')),
  ADD COLUMN IF NOT EXISTS sheet_row_number integer;

-- Settings table for the master sheet config
CREATE TABLE IF NOT EXISTS public.yintflix_sheet_config (
  id boolean PRIMARY KEY DEFAULT true CHECK (id = true), -- singleton row
  spreadsheet_id text,
  sheet_name text NOT NULL DEFAULT 'Sheet1',
  last_pulled_at timestamptz,
  last_pull_error text,
  enabled boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.yintflix_sheet_config ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "admins manage yintflix_sheet_config" ON public.yintflix_sheet_config;
CREATE POLICY "admins manage yintflix_sheet_config"
  ON public.yintflix_sheet_config
  FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

DROP TRIGGER IF EXISTS yintflix_sheet_config_updated_at ON public.yintflix_sheet_config;
CREATE TRIGGER yintflix_sheet_config_updated_at
  BEFORE UPDATE ON public.yintflix_sheet_config
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Insert singleton if missing
INSERT INTO public.yintflix_sheet_config (id) VALUES (true)
ON CONFLICT (id) DO NOTHING;

-- Index on sheet_row_number for fast lookups
CREATE INDEX IF NOT EXISTS idx_yintflix_accounts_sheet_row
  ON public.yintflix_accounts (sheet_row_number);
