CREATE TABLE IF NOT EXISTS public.platform_sheet_config (
  platform text PRIMARY KEY CHECK (platform IN ('prime','crunchyroll')),
  spreadsheet_id text,
  sheet_name text NOT NULL DEFAULT 'Sheet1',
  enabled boolean NOT NULL DEFAULT true,
  last_pulled_at timestamptz,
  last_pull_error text,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.platform_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  platform text NOT NULL CHECK (platform IN ('prime','crunchyroll')),
  email text NOT NULL,
  password text NOT NULL DEFAULT '',
  region text,
  problem_type text NOT NULL DEFAULT 'none',
  notes text,
  sheet_row_number integer,
  last_sync_source text NOT NULL DEFAULT 'system',
  last_synced_at timestamptz,
  deleted_at timestamptz,
  delete_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (platform, email)
);

CREATE INDEX IF NOT EXISTS idx_platform_accounts_platform_status
  ON public.platform_accounts(platform, deleted_at);

CREATE TABLE IF NOT EXISTS public.platform_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL REFERENCES public.platform_accounts(id) ON DELETE CASCADE,
  slot_number integer NOT NULL,
  customer_name text,
  phone text,
  customer_email text,
  sale_date date,
  duration_days integer,
  end_date date,
  source_platform text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (account_id, slot_number)
);

CREATE INDEX IF NOT EXISTS idx_platform_profiles_account
  ON public.platform_profiles(account_id);

ALTER TABLE public.platform_sheet_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_accounts    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_profiles    ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage platform_sheet_config" ON public.platform_sheet_config
  FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

CREATE POLICY "admins manage platform_accounts" ON public.platform_accounts
  FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

CREATE POLICY "admins manage platform_profiles" ON public.platform_profiles
  FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

INSERT INTO public.platform_sheet_config (platform, spreadsheet_id, sheet_name, enabled)
VALUES
  ('prime',       '1Afd344-unwgbfzhoYTorsLKWY7zurOT3-aDsrhIJI14', 'Sheet1', true),
  ('crunchyroll', '1OtaZyzZ8Ldbl-fax0vMFis3BTuBvvUPwECOLXARVIkc', 'Sheet1', true)
ON CONFLICT (platform) DO UPDATE
  SET spreadsheet_id = EXCLUDED.spreadsheet_id;

CREATE OR REPLACE FUNCTION public.platform_touch_updated_at()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END;
$$;

CREATE OR REPLACE FUNCTION public.platform_profiles_compute_end_date()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.sale_date IS NOT NULL AND NEW.duration_days IS NOT NULL THEN
    NEW.end_date := NEW.sale_date + (NEW.duration_days || ' days')::interval;
  ELSE
    NEW.end_date := NULL;
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_platform_accounts_updated
  BEFORE UPDATE ON public.platform_accounts
  FOR EACH ROW EXECUTE FUNCTION public.platform_touch_updated_at();

CREATE TRIGGER trg_platform_profiles_compute
  BEFORE INSERT OR UPDATE ON public.platform_profiles
  FOR EACH ROW EXECUTE FUNCTION public.platform_profiles_compute_end_date();

CREATE TRIGGER trg_platform_sheet_config_updated
  BEFORE UPDATE ON public.platform_sheet_config
  FOR EACH ROW EXECUTE FUNCTION public.platform_touch_updated_at();