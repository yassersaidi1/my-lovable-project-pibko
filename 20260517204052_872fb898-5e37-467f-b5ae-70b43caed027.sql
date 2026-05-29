
-- Products catalog
CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,
  name text NOT NULL,
  brand text NOT NULL DEFAULT '',
  category text NOT NULL DEFAULT 'ai',
  category_label text NOT NULL DEFAULT '',
  short text NOT NULL DEFAULT '',
  description text NOT NULL DEFAULT '',
  features jsonb NOT NULL DEFAULT '[]'::jsonb,
  plans jsonb NOT NULL DEFAULT '[]'::jsonb, -- [{label, price, oldPrice?, billing_interval?: 'month'|'year'|null}]
  color text NOT NULL DEFAULT '#10a37f',
  badge text,
  rating numeric NOT NULL DEFAULT 5,
  reviews integer NOT NULL DEFAULT 0,
  cover_url text,
  demo_url text,
  is_subscription boolean NOT NULL DEFAULT true,
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;

CREATE POLICY "public reads active products" ON public.products
FOR SELECT USING (is_active = true OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "admins manage products" ON public.products
FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE TRIGGER trg_products_updated
BEFORE UPDATE ON public.products
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Invoice number sequence
CREATE SEQUENCE IF NOT EXISTS public.invoice_seq START 1000;

CREATE OR REPLACE FUNCTION public.next_invoice_number()
RETURNS text LANGUAGE sql VOLATILE SET search_path = public AS $$
  SELECT 'INV-' || to_char(now(),'YYYY') || '-' || lpad(nextval('public.invoice_seq')::text, 6, '0');
$$;

-- Orders
CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  invoice_number text NOT NULL UNIQUE DEFAULT public.next_invoice_number(),
  status text NOT NULL DEFAULT 'paid', -- pending|paid|refunded|failed
  amount_cents integer NOT NULL,
  currency text NOT NULL DEFAULT 'DZD',
  provider text NOT NULL DEFAULT 'demo',
  provider_ref text,
  customer_name text,
  customer_email text,
  customer_phone text,
  payment_method text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;

CREATE POLICY "users view own orders" ON public.orders
FOR SELECT USING (auth.uid() = user_id OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "users insert own orders" ON public.orders
FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY "admins manage orders" ON public.orders
FOR UPDATE USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE INDEX idx_orders_user ON public.orders(user_id);
CREATE INDEX idx_orders_created ON public.orders(created_at DESC);

-- Order items
CREATE TABLE public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  product_slug text NOT NULL,
  product_name text NOT NULL,
  plan_label text NOT NULL,
  unit_price_cents integer NOT NULL,
  qty integer NOT NULL DEFAULT 1,
  billing_interval text -- month|year|null
);

ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY "view own order items" ON public.order_items
FOR SELECT USING (
  EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_id AND
    (o.user_id = auth.uid() OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  )
);

CREATE POLICY "insert own order items" ON public.order_items
FOR INSERT WITH CHECK (
  EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_id AND o.user_id = auth.uid())
);

CREATE INDEX idx_order_items_order ON public.order_items(order_id);

-- Subscriptions (one per paid subscription item)
CREATE TABLE public.subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  product_slug text NOT NULL,
  plan_label text NOT NULL,
  billing_interval text, -- month|year
  status text NOT NULL DEFAULT 'active', -- active|canceled|past_due
  current_period_start timestamptz NOT NULL DEFAULT now(),
  current_period_end timestamptz,
  order_id uuid REFERENCES public.orders(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "view own subs" ON public.subscriptions
FOR SELECT USING (auth.uid() = user_id OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "admins manage subs" ON public.subscriptions
FOR ALL USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE INDEX idx_subs_user ON public.subscriptions(user_id);

-- RPC: create a demo/sandbox checkout (no real payment)
CREATE OR REPLACE FUNCTION public.create_demo_order(
  _items jsonb,
  _customer jsonb DEFAULT '{}'::jsonb,
  _payment_method text DEFAULT 'demo'
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_order_id uuid;
  v_total integer := 0;
  it jsonb;
  v_product public.products;
  v_period_end timestamptz;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF jsonb_array_length(_items) = 0 THEN
    RAISE EXCEPTION 'empty_cart';
  END IF;

  FOR it IN SELECT * FROM jsonb_array_elements(_items) LOOP
    v_total := v_total + ((it->>'price')::int) * COALESCE((it->>'qty')::int, 1);
  END LOOP;

  INSERT INTO public.orders (user_id, status, amount_cents, currency, provider,
    customer_name, customer_email, customer_phone, payment_method)
  VALUES (
    v_uid, 'paid', v_total, 'DZD', 'demo',
    _customer->>'name', COALESCE(_customer->>'email',(SELECT email FROM profiles WHERE id=v_uid)),
    _customer->>'phone', _payment_method
  )
  RETURNING id INTO v_order_id;

  FOR it IN SELECT * FROM jsonb_array_elements(_items) LOOP
    SELECT * INTO v_product FROM public.products WHERE slug = it->>'slug';
    INSERT INTO public.order_items (order_id, product_id, product_slug, product_name,
      plan_label, unit_price_cents, qty, billing_interval)
    VALUES (
      v_order_id, v_product.id, it->>'slug', it->>'name',
      it->>'plan', (it->>'price')::int, COALESCE((it->>'qty')::int,1),
      it->>'billing_interval'
    );

    -- create subscription if product is subscription
    IF v_product.id IS NULL OR v_product.is_subscription THEN
      v_period_end := CASE
        WHEN it->>'billing_interval' = 'year' THEN now() + interval '1 year'
        WHEN it->>'billing_interval' = 'month' THEN now() + interval '1 month'
        ELSE now() + interval '1 month'
      END;
      INSERT INTO public.subscriptions (user_id, product_id, product_slug, plan_label,
        billing_interval, status, current_period_end, order_id)
      VALUES (v_uid, v_product.id, it->>'slug', it->>'plan',
        COALESCE(it->>'billing_interval','month'), 'active', v_period_end, v_order_id);
    END IF;
  END LOOP;

  -- notify admin
  INSERT INTO public.notifications (type, title, body, link, ref_id)
  VALUES ('new_order', 'طلب جديد', 'مبلغ: ' || v_total || ' دج', '/admin/sales', v_order_id);

  RETURN v_order_id;
END;
$$;

-- Cancel subscription (user can cancel own)
CREATE OR REPLACE FUNCTION public.cancel_subscription(_sub_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.subscriptions
  SET status = 'canceled'
  WHERE id = _sub_id
    AND (user_id = auth.uid() OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));
END;
$$;
