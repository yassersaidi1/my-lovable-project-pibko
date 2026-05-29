
CREATE OR REPLACE FUNCTION public.process_order_deliveries(_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE
  v_order public.orders;
  v_item record;
  v_product public.products;
  v_assigned int := 0;
  v_pending int := 0;
  v_failed  int := 0;
  v_account public.sub_accounts;
  v_email   text;
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id = _order_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'order_not_found'; END IF;

  IF NOT (v_order.user_id = auth.uid()
          OR has_role(auth.uid(),'super_admin')
          OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  IF v_order.status <> 'paid' THEN
    RETURN jsonb_build_object('assigned',0,'pending',0,'skipped','not_paid');
  END IF;

  v_email := COALESCE(v_order.customer_email,
                      (SELECT email FROM public.profiles WHERE id = v_order.user_id));

  FOR v_item IN
    SELECT oi.* FROM public.order_items oi WHERE oi.order_id = _order_id
  LOOP
    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id;
    CONTINUE WHEN v_product.id IS NULL;

    IF v_product.delivery_type = 'auto_account' THEN
      BEGIN
        SELECT * INTO v_account FROM public.sub_accounts
         WHERE product_id = v_product.id
           AND status IN ('available','in_use')
           AND in_use_count < max_concurrency
         ORDER BY (status='available') DESC, in_use_count ASC, created_at ASC
         LIMIT 1 FOR UPDATE SKIP LOCKED;
        IF NOT FOUND THEN
          v_failed := v_failed + 1;
          INSERT INTO public.account_deliveries (order_id, delivery_type, recipient_email, subject, email_status)
          VALUES (_order_id, 'auto_email', v_email, 'No account available for ' || v_product.name, 'failed_no_stock');
          CONTINUE;
        END IF;

        UPDATE public.sub_accounts
           SET in_use_count = in_use_count + 1,
               status = 'in_use',
               last_order_id = _order_id
         WHERE id = v_account.id;

        INSERT INTO public.account_deliveries (order_id, sub_account_id, delivery_type, recipient_email, subject, email_status)
        VALUES (_order_id, v_account.id, 'auto_email', v_email,
                'Your ' || v_product.name || ' account is ready', 'queued');
        v_assigned := v_assigned + 1;
      END;
    ELSIF v_product.delivery_type = 'customer_account' THEN
      INSERT INTO public.customer_sub_accounts (product_id, order_id, customer_id, status)
      VALUES (v_product.id, _order_id, v_order.user_id, 'pending');
      INSERT INTO public.account_deliveries (order_id, delivery_type, recipient_email, subject, email_status)
      VALUES (_order_id, 'customer_account', v_email,
              'Please submit your account for ' || v_product.name, 'awaiting_customer');
      v_pending := v_pending + 1;
    END IF;
  END LOOP;

  RETURN jsonb_build_object('assigned', v_assigned, 'pending', v_pending, 'failed', v_failed);
END $$;

-- Admin helpers
CREATE OR REPLACE FUNCTION public.update_sub_account_status(_id uuid, _status text)
RETURNS public.sub_accounts
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_row public.sub_accounts;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  IF _status NOT IN ('available','in_use','suspended','banned') THEN
    RAISE EXCEPTION 'invalid_status';
  END IF;
  UPDATE public.sub_accounts SET status = _status WHERE id = _id RETURNING * INTO v_row;
  RETURN v_row;
END $$;

CREATE OR REPLACE FUNCTION public.set_customer_sub_account_status(
  _id uuid, _status text, _admin_note text DEFAULT NULL
) RETURNS public.customer_sub_accounts
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_row public.customer_sub_accounts;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  IF _status NOT IN ('pending','activated','failed','refunded') THEN
    RAISE EXCEPTION 'invalid_status';
  END IF;
  UPDATE public.customer_sub_accounts
     SET status = _status,
         admin_note = COALESCE(_admin_note, admin_note),
         activated_by = CASE WHEN _status='activated' THEN auth.uid() ELSE activated_by END,
         activated_at = CASE WHEN _status='activated' THEN now() ELSE activated_at END
   WHERE id = _id
  RETURNING * INTO v_row;

  IF _status = 'activated' THEN
    INSERT INTO public.account_deliveries (order_id, customer_sub_account_id, delivery_type, recipient_email, subject, email_status, actor_id)
    SELECT v_row.order_id, v_row.id, 'customer_account', p.email,
           'Your subscription is activated', 'queued', auth.uid()
      FROM public.profiles p WHERE p.id = v_row.customer_id;
  END IF;

  RETURN v_row;
END $$;
