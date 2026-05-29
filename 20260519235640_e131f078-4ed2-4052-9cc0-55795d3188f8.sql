
-- App settings singleton
CREATE TABLE IF NOT EXISTS public.app_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id = true),
  cm_can_view_revenue boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);

INSERT INTO public.app_settings (id) VALUES (true) ON CONFLICT DO NOTHING;

ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;

CREATE POLICY "anyone authenticated reads settings"
ON public.app_settings FOR SELECT
TO authenticated
USING (true);

CREATE POLICY "super_admin updates settings"
ON public.app_settings FOR UPDATE
USING (has_role(auth.uid(), 'super_admin'::app_role))
WITH CHECK (has_role(auth.uid(), 'super_admin'::app_role));

-- Daily revenue logs
CREATE TABLE IF NOT EXISTS public.daily_revenue_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  date date NOT NULL UNIQUE,
  bri_duo_mop_amount integer NOT NULL DEFAULT 0,
  ssb_amount integer NOT NULL DEFAULT 0,
  flikzi_amount integer NOT NULL DEFAULT 0,
  hand_to_hand_amount integer NOT NULL DEFAULT 0,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_daily_revenue_logs_date ON public.daily_revenue_logs(date DESC);

ALTER TABLE public.daily_revenue_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage revenue logs"
ON public.daily_revenue_logs FOR ALL
USING (has_role(auth.uid(), 'super_admin'::app_role) OR has_role(auth.uid(), 'admin'::app_role))
WITH CHECK (has_role(auth.uid(), 'super_admin'::app_role) OR has_role(auth.uid(), 'admin'::app_role));

CREATE POLICY "cm reads revenue logs if enabled"
ON public.daily_revenue_logs FOR SELECT
USING (
  has_role(auth.uid(), 'community_manager'::app_role)
  AND EXISTS (SELECT 1 FROM public.app_settings WHERE id = true AND cm_can_view_revenue = true)
);

CREATE TRIGGER trg_daily_revenue_logs_updated
BEFORE UPDATE ON public.daily_revenue_logs
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_app_settings_updated
BEFORE UPDATE ON public.app_settings
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
