
CREATE TABLE public.limited_offers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_slug text,
  product_id uuid,
  title text NOT NULL,
  subtitle text,
  badge text,
  image_url text,
  original_price_cents integer NOT NULL DEFAULT 0,
  discounted_price_cents integer NOT NULL DEFAULT 0,
  currency text NOT NULL DEFAULT 'DZD',
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz NOT NULL,
  max_stock integer,
  stock_left integer,
  status text NOT NULL DEFAULT 'active',
  cta_url text,
  sort_order integer NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.limited_offers ENABLE ROW LEVEL SECURITY;

CREATE POLICY "public reads active offers"
  ON public.limited_offers FOR SELECT
  USING (
    status = 'active' AND now() BETWEEN starts_at AND ends_at
    OR has_role(auth.uid(),'super_admin')
    OR has_role(auth.uid(),'admin')
  );

CREATE POLICY "admins manage offers"
  ON public.limited_offers FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE TRIGGER trg_limited_offers_updated_at
  BEFORE UPDATE ON public.limited_offers
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE INDEX idx_limited_offers_window ON public.limited_offers (status, ends_at);
