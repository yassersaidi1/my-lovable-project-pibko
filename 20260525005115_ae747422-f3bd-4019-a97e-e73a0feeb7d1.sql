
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
    INSERT INTO public.order_items (order_id, product_id, product_slug, product_name,
      plan_label, unit_price_cents, qty, billing_interval)
    VALUES (
      v_order_id, v_product.id, it->>'slug', it->>'name',
      it->>'plan', (it->>'price')::int, COALESCE((it->>'qty')::int,1),
      it->>'billing_interval'
    );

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
