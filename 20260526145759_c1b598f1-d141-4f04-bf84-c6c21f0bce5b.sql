
-- 1) Enhance process_order_deliveries to update order status after processing
CREATE OR REPLACE FUNCTION public.process_order_deliveries(_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_order public.orders;
  v_item record;
  v_product public.products;
  v_assigned int := 0;
  v_pending int := 0;
  v_failed  int := 0;
  v_total_lines int := 0;
  v_account public.sub_accounts;
  v_email   text;
  v_new_status text;
  v_note text;
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id = _order_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'order_not_found'; END IF;

  IF NOT (v_order.user_id = auth.uid()
          OR has_role(auth.uid(),'super_admin')
          OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  IF v_order.status NOT IN ('paid') THEN
    RETURN jsonb_build_object('assigned',0,'pending',0,'skipped','not_paid');
  END IF;

  v_email := COALESCE(v_order.customer_email,
                      (SELECT email FROM public.profiles WHERE id = v_order.user_id));

  FOR v_item IN
    SELECT oi.* FROM public.order_items oi WHERE oi.order_id = _order_id
  LOOP
    v_total_lines := v_total_lines + 1;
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

  -- Decide new order status
  IF v_pending > 0 THEN
    v_new_status := 'awaiting_customer_account';
    v_note := 'بانتظار مشاركة العميل لمعلومات الحساب';
  ELSIF v_failed > 0 AND v_assigned = 0 THEN
    v_new_status := 'in_process';
    v_note := 'بانتظار توفر المخزون — Currently out of stock';
  ELSIF v_failed > 0 AND v_assigned > 0 THEN
    v_new_status := 'partially_completed';
    v_note := 'تم تسليم جزء من الطلب، الباقي بانتظار المخزون';
  ELSIF v_assigned > 0 THEN
    v_new_status := 'completed';
    v_note := 'تم تسليم الحساب تلقائياً';
  ELSE
    v_new_status := NULL; -- nothing to deliver (no matching product types)
  END IF;

  IF v_new_status IS NOT NULL AND v_new_status <> v_order.status THEN
    UPDATE public.orders
       SET status = v_new_status,
           status_note = v_note
     WHERE id = _order_id;
  END IF;

  RETURN jsonb_build_object(
    'assigned', v_assigned,
    'pending', v_pending,
    'failed', v_failed,
    'new_status', v_new_status
  );
END $function$;

-- 2) Trigger: auto-run delivery when an order becomes paid
CREATE OR REPLACE FUNCTION public.trg_auto_process_delivery()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $$
BEGIN
  IF NEW.status = 'paid' AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'paid') THEN
    PERFORM public.process_order_deliveries(NEW.id);
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS orders_auto_process_delivery ON public.orders;
CREATE TRIGGER orders_auto_process_delivery
AFTER INSERT OR UPDATE OF status ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.trg_auto_process_delivery();

-- 3) Customer submits their account → order goes to awaiting_activation
CREATE OR REPLACE FUNCTION public.submit_customer_sub_account(_id uuid, _email text, _password text DEFAULT NULL::text, _region text DEFAULT NULL::text, _note text DEFAULT NULL::text)
 RETURNS customer_sub_accounts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_row public.customer_sub_accounts;
BEGIN
  SELECT * INTO v_row FROM public.customer_sub_accounts WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found'; END IF;
  IF v_row.customer_id <> auth.uid() THEN RAISE EXCEPTION 'forbidden'; END IF;
  IF v_row.status NOT IN ('pending') THEN RAISE EXCEPTION 'already_submitted'; END IF;
  IF _email IS NULL OR length(trim(_email)) = 0 THEN RAISE EXCEPTION 'email_required'; END IF;

  UPDATE public.customer_sub_accounts
     SET provided_account_email = _email,
         provided_account_password_encrypted = CASE
           WHEN _password IS NULL OR length(_password) = 0 THEN NULL
           ELSE encode(pgp_sym_encrypt(_password, public._sub_accounts_key()), 'base64')
         END,
         region = COALESCE(_region, region),
         note   = COALESCE(_note, note),
         status = 'account_submitted',
         updated_at = now()
   WHERE id = _id
  RETURNING * INTO v_row;

  -- Move order to awaiting_activation
  IF v_row.order_id IS NOT NULL THEN
    UPDATE public.orders
       SET status = 'awaiting_activation',
           status_note = 'تم استلام معلومات الحساب — بانتظار التفعيل'
     WHERE id = v_row.order_id
       AND status IN ('awaiting_customer_account','in_process','paid','pending');
  END IF;

  INSERT INTO public.notifications (type, title, body, link, ref_id)
  VALUES (
    'customer_account_submitted',
    'Customer submitted account for activation',
    COALESCE(_email, ''),
    '/admin/activations',
    v_row.id
  );

  RETURN v_row;
END $function$;

-- 4) Admin activates customer sub_account → order completed
CREATE OR REPLACE FUNCTION public.set_customer_sub_account_status(_id uuid, _status text, _admin_note text DEFAULT NULL::text)
 RETURNS customer_sub_accounts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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

    IF v_row.order_id IS NOT NULL THEN
      UPDATE public.orders
         SET status = 'completed',
             status_note = 'تم تفعيل الاشتراك بنجاح'
       WHERE id = v_row.order_id;
    END IF;
  ELSIF _status = 'failed' THEN
    IF v_row.order_id IS NOT NULL THEN
      UPDATE public.orders
         SET status = 'failed',
             status_note = COALESCE(_admin_note,'فشل تفعيل الاشتراك')
       WHERE id = v_row.order_id;
    END IF;
  ELSIF _status = 'refunded' THEN
    IF v_row.order_id IS NOT NULL THEN
      UPDATE public.orders
         SET status = 'refunded',
             status_note = COALESCE(_admin_note,'تم استرجاع المبلغ')
       WHERE id = v_row.order_id;
    END IF;
  END IF;

  RETURN v_row;
END $function$;

-- 5) Auto-reject unpaid orders older than 1 hour
CREATE OR REPLACE FUNCTION public.auto_reject_unpaid_orders()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $$
DECLARE v_count int := 0;
BEGIN
  WITH upd AS (
    UPDATE public.orders
       SET status = 'rejected',
           status_note = 'لم يتم استلام الدفع خلال ساعة — Auto-rejected (payment timeout)'
     WHERE status IN ('pending','pending_payment')
       AND created_at < now() - interval '1 hour'
    RETURNING id
  )
  SELECT COUNT(*) INTO v_count FROM upd;
  RETURN v_count;
END $$;

-- 6) Schedule the background job (every 5 minutes)
CREATE EXTENSION IF NOT EXISTS pg_cron;

DO $$
BEGIN
  PERFORM cron.unschedule('auto_reject_unpaid_orders_5min');
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

SELECT cron.schedule(
  'auto_reject_unpaid_orders_5min',
  '*/5 * * * *',
  $$ SELECT public.auto_reject_unpaid_orders(); SELECT public.release_expired_sub_accounts(); $$
);
