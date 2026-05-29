CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END;
$$ LANGUAGE plpgsql SET search_path = public;

CREATE TABLE public.payment_methods (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE,
  label_ar text NOT NULL,
  label_fr text NOT NULL,
  label_en text NOT NULL,
  description text,
  icon text NOT NULL DEFAULT 'CreditCard',
  is_enabled boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.payment_methods ENABLE ROW LEVEL SECURITY;

CREATE POLICY "public reads enabled methods"
ON public.payment_methods FOR SELECT
USING (is_enabled = true OR has_role(auth.uid(), 'super_admin'::app_role) OR has_role(auth.uid(), 'admin'::app_role));

CREATE POLICY "admins manage payment methods"
ON public.payment_methods FOR ALL
USING (has_role(auth.uid(), 'super_admin'::app_role) OR has_role(auth.uid(), 'admin'::app_role))
WITH CHECK (has_role(auth.uid(), 'super_admin'::app_role) OR has_role(auth.uid(), 'admin'::app_role));

CREATE TRIGGER update_payment_methods_updated_at
BEFORE UPDATE ON public.payment_methods
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

INSERT INTO public.payment_methods (code, label_ar, label_fr, label_en, icon, sort_order) VALUES
  ('slickpay', 'SlickPay (دفع إلكتروني CIB / EDahabia)', 'SlickPay (paiement CIB / EDahabia)', 'SlickPay (CIB / EDahabia online)', 'Zap', 1),
  ('ccp', 'CCP / بريد الجزائر', 'CCP / Algérie Poste', 'CCP / Algeria Post', 'Banknote', 2),
  ('baridimob', 'BaridiMob', 'BaridiMob', 'BaridiMob', 'Smartphone', 3),
  ('edahabia', 'EDahabia / CIB', 'EDahabia / CIB', 'EDahabia / CIB', 'CreditCard', 4);