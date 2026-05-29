
-- Extend payment_methods with mode + instructions + accounts + receipt flags
ALTER TABLE public.payment_methods
  ADD COLUMN IF NOT EXISTS mode text NOT NULL DEFAULT 'auto',
  ADD COLUMN IF NOT EXISTS instructions_ar text,
  ADD COLUMN IF NOT EXISTS instructions_fr text,
  ADD COLUMN IF NOT EXISTS instructions_en text,
  ADD COLUMN IF NOT EXISTS accounts jsonb NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS requires_receipt boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS requires_reference boolean NOT NULL DEFAULT false;

ALTER TABLE public.payment_methods
  DROP CONSTRAINT IF EXISTS payment_methods_mode_check;
ALTER TABLE public.payment_methods
  ADD CONSTRAINT payment_methods_mode_check CHECK (mode IN ('auto','manual'));

-- Mark SlickPay as auto, the others as manual + sensible defaults
UPDATE public.payment_methods SET mode='auto' WHERE code='slickpay';
UPDATE public.payment_methods
   SET mode='manual', requires_receipt=true, requires_reference=true
 WHERE code IN ('baridimob','flexy');

-- Seed BaridiMob/CCP account details if empty
UPDATE public.payment_methods
   SET label_ar='BaridiMob / CCP',
       label_fr='BaridiMob / CCP',
       label_en='BaridiMob / CCP',
       icon='Banknote',
       accounts = COALESCE(NULLIF(accounts,'[]'::jsonb), '[
         {"title":"BaridiMob","fields":[{"label":"RIP","value":"00799999004284882571"}]},
         {"title":"CCP","fields":[{"label":"Account","value":"42848825"},{"label":"Key","value":"71"},{"label":"الاسم","value":"MR-DJELAT KHALIL"}]}
       ]'::jsonb)
 WHERE code='baridimob';

-- Ensure Vodafone Cash is NOT present (per user request)
DELETE FROM public.payment_methods WHERE code IN ('vodafone','vodafone_cash');

-- Single-row checkout settings
CREATE TABLE IF NOT EXISTS public.checkout_settings (
  id boolean PRIMARY KEY DEFAULT true,
  require_name boolean NOT NULL DEFAULT true,
  show_email boolean NOT NULL DEFAULT true,
  require_email boolean NOT NULL DEFAULT true,
  show_phone boolean NOT NULL DEFAULT true,
  require_phone boolean NOT NULL DEFAULT true,
  show_whatsapp boolean NOT NULL DEFAULT true,
  require_whatsapp boolean NOT NULL DEFAULT true,
  show_wilaya boolean NOT NULL DEFAULT false,
  require_wilaya boolean NOT NULL DEFAULT false,
  show_city boolean NOT NULL DEFAULT false,
  require_city boolean NOT NULL DEFAULT false,
  whatsapp_help_number text,
  instagram_url text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT checkout_settings_singleton CHECK (id = true)
);

ALTER TABLE public.checkout_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "public reads checkout settings" ON public.checkout_settings;
CREATE POLICY "public reads checkout settings"
  ON public.checkout_settings FOR SELECT
  USING (true);

DROP POLICY IF EXISTS "admins manage checkout settings" ON public.checkout_settings;
CREATE POLICY "admins manage checkout settings"
  ON public.checkout_settings FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

INSERT INTO public.checkout_settings (id) VALUES (true) ON CONFLICT (id) DO NOTHING;

DROP TRIGGER IF EXISTS update_checkout_settings_updated_at ON public.checkout_settings;
CREATE TRIGGER update_checkout_settings_updated_at
  BEFORE UPDATE ON public.checkout_settings
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Order columns for manual payment proof
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_receipt_url text,
  ADD COLUMN IF NOT EXISTS payment_reference text,
  ADD COLUMN IF NOT EXISTS customer_whatsapp text;

-- Storage bucket for receipts (private)
INSERT INTO storage.buckets (id, name, public)
  VALUES ('payment-receipts','payment-receipts', false)
  ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "anyone can upload receipts" ON storage.objects;
CREATE POLICY "anyone can upload receipts"
  ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'payment-receipts');

DROP POLICY IF EXISTS "admins read receipts" ON storage.objects;
CREATE POLICY "admins read receipts"
  ON storage.objects FOR SELECT
  USING (bucket_id = 'payment-receipts' AND (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')));
