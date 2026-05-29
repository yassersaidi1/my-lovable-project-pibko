-- 1. Add encrypted password column
ALTER TABLE public.customer_sub_accounts
  ADD COLUMN IF NOT EXISTS provided_account_password_encrypted text;

-- 2. Extend status check via comment (statuses managed in app):
-- pending | account_submitted | in_activation | activated | failed | refunded

-- 3. Buyer submits their account details (only on their own pending row)
CREATE OR REPLACE FUNCTION public.submit_customer_sub_account(
  _id uuid,
  _email text,
  _password text DEFAULT NULL,
  _region text DEFAULT NULL,
  _note text DEFAULT NULL
)
RETURNS public.customer_sub_accounts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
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

  -- Notify admins
  INSERT INTO public.notifications (type, title, body, link, ref_id)
  VALUES (
    'customer_account_submitted',
    'Customer submitted account for activation',
    COALESCE(_email, ''),
    '/admin/activations',
    v_row.id
  );

  RETURN v_row;
END $$;

-- 4. Admin reveals decrypted password (audited)
CREATE OR REPLACE FUNCTION public.get_customer_sub_account_password(_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE v_pw text; v_email text; v_order uuid;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  SELECT
    CASE WHEN provided_account_password_encrypted IS NULL THEN NULL
         ELSE pgp_sym_decrypt(decode(provided_account_password_encrypted,'base64'), public._sub_accounts_key())::text END,
    provided_account_email, order_id
  INTO v_pw, v_email, v_order
  FROM public.customer_sub_accounts WHERE id = _id;

  INSERT INTO public.account_deliveries (order_id, customer_sub_account_id, delivery_type, recipient_email, subject, actor_id)
  VALUES (v_order, _id, 'password_view', v_email, 'Customer password viewed by admin', auth.uid());

  RETURN v_pw;
END $$;