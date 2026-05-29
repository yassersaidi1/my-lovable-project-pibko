
-- Extensions
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;

-- ============ Vault key for sub_accounts encryption ============
DO $$
DECLARE
  v_exists boolean;
BEGIN
  SELECT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'sub_accounts_enc_key') INTO v_exists;
  IF NOT v_exists THEN
    PERFORM vault.create_secret(encode(gen_random_bytes(32), 'hex'), 'sub_accounts_enc_key', 'Encryption key for sub_accounts passwords');
  END IF;
END $$;

-- ============ Extend products ============
ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS delivery_type text NOT NULL DEFAULT 'none' CHECK (delivery_type IN ('none','auto_account','customer_account')),
  ADD COLUMN IF NOT EXISTS delivery_instructions text,
  ADD COLUMN IF NOT EXISTS cooldown_hours integer NOT NULL DEFAULT 24;

-- ============ Extend app_settings ============
ALTER TABLE public.app_settings
  ADD COLUMN IF NOT EXISTS cm_can_view_deliveries boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS email_templates jsonb NOT NULL DEFAULT '{}'::jsonb;

-- ============ sub_accounts ============
CREATE TABLE IF NOT EXISTS public.sub_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  account_email text NOT NULL,
  password_encrypted text NOT NULL,
  region text,
  status text NOT NULL DEFAULT 'available' CHECK (status IN ('available','in_use','suspended','banned')),
  max_concurrency integer NOT NULL DEFAULT 1,
  in_use_count integer NOT NULL DEFAULT 0,
  last_order_id uuid,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sub_accounts_product ON public.sub_accounts(product_id);
CREATE INDEX IF NOT EXISTS idx_sub_accounts_status ON public.sub_accounts(status);

ALTER TABLE public.sub_accounts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage sub_accounts"
  ON public.sub_accounts FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE TRIGGER trg_sub_accounts_updated_at
  BEFORE UPDATE ON public.sub_accounts
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ customer_sub_accounts ============
CREATE TABLE IF NOT EXISTS public.customer_sub_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  order_id uuid,
  customer_id uuid NOT NULL,
  provided_account_email text,
  region text,
  note text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','activated','failed','refunded')),
  admin_note text,
  activated_by uuid,
  activated_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_customer_sub_accounts_order ON public.customer_sub_accounts(order_id);
CREATE INDEX IF NOT EXISTS idx_customer_sub_accounts_customer ON public.customer_sub_accounts(customer_id);
CREATE INDEX IF NOT EXISTS idx_customer_sub_accounts_status ON public.customer_sub_accounts(status);

ALTER TABLE public.customer_sub_accounts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage customer_sub_accounts"
  ON public.customer_sub_accounts FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "customer views own sub_account submissions"
  ON public.customer_sub_accounts FOR SELECT
  USING (customer_id = auth.uid()
         OR (has_role(auth.uid(),'community_manager')
             AND EXISTS (SELECT 1 FROM public.app_settings WHERE id=true AND cm_can_view_deliveries=true)));

CREATE POLICY "customer inserts own sub_account submission"
  ON public.customer_sub_accounts FOR INSERT
  WITH CHECK (customer_id = auth.uid());

CREATE POLICY "customer updates own pending submission"
  ON public.customer_sub_accounts FOR UPDATE
  USING (customer_id = auth.uid() AND status = 'pending')
  WITH CHECK (customer_id = auth.uid() AND status = 'pending');

CREATE TRIGGER trg_customer_sub_accounts_updated_at
  BEFORE UPDATE ON public.customer_sub_accounts
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ account_deliveries ============
CREATE TABLE IF NOT EXISTS public.account_deliveries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid,
  sub_account_id uuid REFERENCES public.sub_accounts(id) ON DELETE SET NULL,
  customer_sub_account_id uuid REFERENCES public.customer_sub_accounts(id) ON DELETE SET NULL,
  delivery_type text NOT NULL CHECK (delivery_type IN ('auto_email','customer_account','password_view','released')),
  recipient_email text,
  subject text,
  body_snippet text,
  email_status text,
  actor_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_account_deliveries_order ON public.account_deliveries(order_id);
CREATE INDEX IF NOT EXISTS idx_account_deliveries_created ON public.account_deliveries(created_at DESC);

ALTER TABLE public.account_deliveries ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins view deliveries"
  ON public.account_deliveries FOR SELECT
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')
         OR (has_role(auth.uid(),'community_manager')
             AND EXISTS (SELECT 1 FROM public.app_settings WHERE id=true AND cm_can_view_deliveries=true)));

CREATE POLICY "admins insert deliveries"
  ON public.account_deliveries FOR INSERT
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

-- ============ banned_customer_emails ============
CREATE TABLE IF NOT EXISTS public.banned_customer_emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL UNIQUE,
  reason text,
  banned_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.banned_customer_emails ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage banned emails"
  ON public.banned_customer_emails FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

-- ============ Encryption helpers ============
CREATE OR REPLACE FUNCTION public._sub_accounts_key()
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public','vault'
AS $$
DECLARE v_key text;
BEGIN
  SELECT decrypted_secret INTO v_key FROM vault.decrypted_secrets WHERE name = 'sub_accounts_enc_key' LIMIT 1;
  IF v_key IS NULL THEN RAISE EXCEPTION 'encryption_key_missing'; END IF;
  RETURN v_key;
END $$;

CREATE OR REPLACE FUNCTION public.insert_sub_account(
  _product_id uuid, _account_email text, _password text, _region text DEFAULT NULL,
  _max_concurrency integer DEFAULT 1, _notes text DEFAULT NULL
) RETURNS public.sub_accounts
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_row public.sub_accounts;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  INSERT INTO public.sub_accounts (product_id, account_email, password_encrypted, region, max_concurrency, notes, created_by)
  VALUES (_product_id, _account_email,
          encode(pgp_sym_encrypt(_password, public._sub_accounts_key()), 'base64'),
          _region, _max_concurrency, _notes, auth.uid())
  RETURNING * INTO v_row;
  RETURN v_row;
END $$;

CREATE OR REPLACE FUNCTION public.update_sub_account_password(_id uuid, _password text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  UPDATE public.sub_accounts
     SET password_encrypted = encode(pgp_sym_encrypt(_password, public._sub_accounts_key()), 'base64')
   WHERE id = _id;
END $$;

CREATE OR REPLACE FUNCTION public.get_sub_account_password(_id uuid)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_pw text; v_email text;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  SELECT pgp_sym_decrypt(decode(password_encrypted,'base64'), public._sub_accounts_key())::text, account_email
    INTO v_pw, v_email
    FROM public.sub_accounts WHERE id = _id;
  INSERT INTO public.account_deliveries (sub_account_id, delivery_type, recipient_email, subject, actor_id)
  VALUES (_id, 'password_view', v_email, 'Password viewed by admin', auth.uid());
  RETURN v_pw;
END $$;

-- ============ assign_sub_account ============
CREATE OR REPLACE FUNCTION public.assign_sub_account(_order_id uuid, _product_id uuid)
RETURNS public.sub_accounts
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_row public.sub_accounts;
BEGIN
  -- caller must be admin OR be the owner of the order
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')
          OR EXISTS (SELECT 1 FROM public.orders WHERE id=_order_id AND user_id=auth.uid())) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  -- prefer available accounts, then in_use under concurrency cap
  SELECT * INTO v_row FROM public.sub_accounts
   WHERE product_id = _product_id
     AND status IN ('available','in_use')
     AND in_use_count < max_concurrency
   ORDER BY (status='available') DESC, in_use_count ASC, created_at ASC
   LIMIT 1 FOR UPDATE SKIP LOCKED;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'no_account_available';
  END IF;

  UPDATE public.sub_accounts
     SET in_use_count = in_use_count + 1,
         status = 'in_use',
         last_order_id = _order_id
   WHERE id = v_row.id
   RETURNING * INTO v_row;

  RETURN v_row;
END $$;

-- ============ release_expired_sub_accounts (cron-callable) ============
CREATE OR REPLACE FUNCTION public.release_expired_sub_accounts()
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_count int := 0; r record;
BEGIN
  FOR r IN
    SELECT sa.id, sa.last_order_id
      FROM public.sub_accounts sa
      JOIN public.orders o ON o.id = sa.last_order_id
      JOIN public.products p ON p.id = sa.product_id
     WHERE sa.status = 'in_use'
       AND o.status IN ('refunded','canceled')
       AND o.created_at < now() - (COALESCE(p.cooldown_hours,24) || ' hours')::interval
  LOOP
    UPDATE public.sub_accounts
       SET in_use_count = GREATEST(0, in_use_count - 1),
           status = CASE WHEN in_use_count - 1 <= 0 THEN 'available' ELSE 'in_use' END
     WHERE id = r.id;
    INSERT INTO public.account_deliveries (order_id, sub_account_id, delivery_type)
    VALUES (r.last_order_id, r.id, 'released');
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;
