
-- 1. Add inventory columns to products
ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS track_inventory boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS stock_quantity integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS low_stock_threshold integer NOT NULL DEFAULT 5,
  ADD COLUMN IF NOT EXISTS allow_backorder boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS is_out_of_stock boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS availability_status text NOT NULL DEFAULT 'available',
  ADD COLUMN IF NOT EXISTS restock_note text;

ALTER TABLE public.products
  DROP CONSTRAINT IF EXISTS products_availability_status_check;
ALTER TABLE public.products
  ADD CONSTRAINT products_availability_status_check
  CHECK (availability_status IN ('available','out_of_stock','hidden','draft'));

-- 2. Tighten public read policy: hide drafts/hidden from non-admins
DROP POLICY IF EXISTS "public reads active products" ON public.products;
CREATE POLICY "public reads active products"
ON public.products
FOR SELECT
USING (
  ((is_active = true) AND availability_status NOT IN ('hidden','draft'))
  OR has_role(auth.uid(), 'super_admin'::app_role)
  OR has_role(auth.uid(), 'admin'::app_role)
);

-- 3. Helper: effective stock status
CREATE OR REPLACE FUNCTION public.product_stock_status(_product_id uuid)
RETURNS text
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  p public.products;
  v_avail int;
BEGIN
  SELECT * INTO p FROM public.products WHERE id = _product_id;
  IF NOT FOUND THEN RETURN 'unknown'; END IF;
  IF p.availability_status IN ('hidden','draft') THEN RETURN p.availability_status; END IF;
  IF p.is_out_of_stock OR p.availability_status = 'out_of_stock' THEN RETURN 'out_of_stock'; END IF;
  IF p.delivery_type = 'auto_account' THEN
    SELECT COALESCE(SUM(GREATEST(max_concurrency - in_use_count, 0)), 0) INTO v_avail
      FROM public.sub_accounts
     WHERE product_id = p.id AND status IN ('available','in_use');
    IF v_avail <= 0 THEN RETURN 'out_of_stock'; END IF;
    IF v_avail <= GREATEST(p.low_stock_threshold, 1) THEN RETURN 'low_stock'; END IF;
    RETURN 'in_stock';
  END IF;
  IF NOT p.track_inventory THEN RETURN 'in_stock'; END IF;
  IF p.stock_quantity <= 0 THEN
    IF p.allow_backorder THEN RETURN 'low_stock'; ELSE RETURN 'out_of_stock'; END IF;
  END IF;
  IF p.stock_quantity <= GREATEST(p.low_stock_threshold, 1) THEN RETURN 'low_stock'; END IF;
  RETURN 'in_stock';
END $$;

-- 4. Admin quick stock mutation
CREATE OR REPLACE FUNCTION public.adjust_product_stock(_product_id uuid, _delta integer)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE v_new int;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  UPDATE public.products
     SET stock_quantity = GREATEST(stock_quantity + _delta, 0),
         is_out_of_stock = CASE WHEN GREATEST(stock_quantity + _delta, 0) = 0 AND track_inventory AND NOT allow_backorder THEN true ELSE is_out_of_stock END
   WHERE id = _product_id
   RETURNING stock_quantity INTO v_new;
  RETURN v_new;
END $$;

-- 5. Update create_demo_order to validate + decrement stock atomically
CREATE OR REPLACE FUNCTION public.create_demo_order(_items jsonb, _customer jsonb DEFAULT '{}'::jsonb, _payment_method text DEFAULT 'demo'::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_order_id uuid;
  v_total integer := 0;
  it jsonb;
  v_product public.products;
  v_period_end timestamptz;
  v_mode text;
  v_status text;
  v_qty int;
  v_avail int;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF jsonb_array_length(_items) = 0 THEN
    RAISE EXCEPTION 'empty_cart';
  END IF;

  -- Pre-validate stock for every line BEFORE creating the order
  FOR it IN SELECT * FROM jsonb_array_elements(_items) LOOP
    SELECT * INTO v_product FROM public.products WHERE slug = it->>'slug';
    IF NOT FOUND THEN CONTINUE; END IF;
    v_qty := COALESCE((it->>'qty')::int, 1);

    IF v_product.availability_status IN ('hidden','draft') THEN
      RAISE EXCEPTION 'product_unavailable:%', v_product.slug;
    END IF;
    IF v_product.is_out_of_stock OR v_product.availability_status = 'out_of_stock' THEN
      IF NOT v_product.allow_backorder THEN
        RAISE EXCEPTION 'out_of_stock:%', v_product.slug;
      END IF;
    END IF;
    IF v_product.delivery_type = 'auto_account' THEN
      SELECT COALESCE(SUM(GREATEST(max_concurrency - in_use_count, 0)), 0) INTO v_avail
        FROM public.sub_accounts
       WHERE product_id = v_product.id AND status IN ('available','in_use');
      IF v_avail < v_qty AND NOT v_product.allow_backorder THEN
        RAISE EXCEPTION 'out_of_stock:%', v_product.slug;
      END IF;
    ELSIF v_product.track_inventory THEN
      IF v_product.stock_quantity < v_qty AND NOT v_product.allow_backorder THEN
        RAISE EXCEPTION 'out_of_stock:%', v_product.slug;
      END IF;
    END IF;

    v_total := v_total + ((it->>'price')::int) * v_qty;
  END LOOP;

  SELECT mode INTO v_mode FROM public.payment_methods WHERE code = _payment_method;
  v_status := CASE WHEN v_mode = 'manual' THEN 'pending' ELSE 'paid' END;

  INSERT INTO public.orders (user_id, status, amount_cents, currency, provider,
    customer_name, customer_email, customer_phone, customer_whatsapp,
    payment_receipt_url, payment_reference, payment_method)
  VALUES (
    v_uid, v_status, v_total, 'DZD', 'demo',
    _customer->>'name', COALESCE(_customer->>'email',(SELECT email FROM profiles WHERE id=v_uid)),
    _customer->>'phone', NULLIF(_customer->>'whatsapp',''),
    NULLIF(_customer->>'payment_receipt_url',''), NULLIF(_customer->>'payment_reference',''),
    _payment_method
  )
  RETURNING id INTO v_order_id;

  FOR it IN SELECT * FROM jsonb_array_elements(_items) LOOP
    SELECT * INTO v_product FROM public.products WHERE slug = it->>'slug';
    v_qty := COALESCE((it->>'qty')::int, 1);

    INSERT INTO public.order_items (order_id, product_id, product_slug, product_name,
      plan_label, unit_price_cents, qty, billing_interval)
    VALUES (
      v_order_id, v_product.id, it->>'slug', it->>'name',
      it->>'plan', (it->>'price')::int, v_qty,
      it->>'billing_interval'
    );

    -- Decrement tracked stock on paid orders
    IF v_status = 'paid' AND v_product.id IS NOT NULL AND v_product.track_inventory
       AND v_product.delivery_type <> 'auto_account' THEN
      UPDATE public.products
         SET stock_quantity = GREATEST(stock_quantity - v_qty, 0),
             is_out_of_stock = CASE WHEN GREATEST(stock_quantity - v_qty, 0) = 0 AND NOT allow_backorder THEN true ELSE is_out_of_stock END
       WHERE id = v_product.id;
    END IF;

    IF v_status = 'paid' AND (v_product.id IS NULL OR v_product.is_subscription) THEN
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

  INSERT INTO public.notifications (type, title, body, link, ref_id)
  VALUES ('new_order', CASE WHEN v_status='pending' THEN 'طلب جديد بانتظار التحقق' ELSE 'طلب جديد' END,
    'مبلغ: ' || v_total || ' دج', '/admin/sales', v_order_id);

  RETURN v_order_id;
END;
$function$;

-- 6. Auto OOS flip for auto_account products when sub_accounts change
CREATE OR REPLACE FUNCTION public.refresh_auto_account_stock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_product_id uuid := COALESCE(NEW.product_id, OLD.product_id);
  v_avail int;
  v_threshold int;
BEGIN
  IF v_product_id IS NULL THEN RETURN COALESCE(NEW, OLD); END IF;
  SELECT COALESCE(SUM(GREATEST(max_concurrency - in_use_count, 0)), 0) INTO v_avail
    FROM public.sub_accounts
   WHERE product_id = v_product_id AND status IN ('available','in_use');
  SELECT low_stock_threshold INTO v_threshold FROM public.products WHERE id = v_product_id;
  IF v_avail <= 0 THEN
    UPDATE public.products SET is_out_of_stock = true WHERE id = v_product_id AND delivery_type = 'auto_account';
  ELSE
    UPDATE public.products SET is_out_of_stock = false WHERE id = v_product_id AND delivery_type = 'auto_account' AND is_out_of_stock = true;
  END IF;
  RETURN COALESCE(NEW, OLD);
END $$;

DROP TRIGGER IF EXISTS trg_refresh_auto_account_stock ON public.sub_accounts;
CREATE TRIGGER trg_refresh_auto_account_stock
AFTER INSERT OR UPDATE OR DELETE ON public.sub_accounts
FOR EACH ROW EXECUTE FUNCTION public.refresh_auto_account_stock();
