
-- YIntflix CRM tables

CREATE TABLE public.yintflix_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL,
  password text NOT NULL DEFAULT '',
  platform text NOT NULL DEFAULT 'pibko' CHECK (platform IN ('pibko','orvix','other')),
  problem_type text NOT NULL DEFAULT 'none' CHECK (problem_type IN ('none','wrong_password','payment_issue','something_went_wrong','location_problem')),
  notes text,
  sheet_url text,
  last_synced_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.yintflix_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL REFERENCES public.yintflix_accounts(id) ON DELETE CASCADE,
  slot_number int NOT NULL CHECK (slot_number BETWEEN 1 AND 5),
  customer_name text,
  phone text,
  sale_date date,
  duration_days int,
  end_date date GENERATED ALWAYS AS (
    CASE WHEN sale_date IS NOT NULL AND duration_days IS NOT NULL
    THEN sale_date + duration_days ELSE NULL END
  ) STORED,
  source_platform text CHECK (source_platform IN ('whatsapp','instagram','facebook') OR source_platform IS NULL),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (account_id, slot_number)
);

CREATE INDEX idx_yintflix_profiles_account ON public.yintflix_profiles(account_id);
CREATE INDEX idx_yintflix_profiles_end_date ON public.yintflix_profiles(end_date);

ALTER TABLE public.yintflix_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.yintflix_profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage yintflix_accounts" ON public.yintflix_accounts
  FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "admins manage yintflix_profiles" ON public.yintflix_profiles
  FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE TRIGGER yintflix_accounts_updated_at BEFORE UPDATE ON public.yintflix_accounts
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER yintflix_profiles_updated_at BEFORE UPDATE ON public.yintflix_profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
