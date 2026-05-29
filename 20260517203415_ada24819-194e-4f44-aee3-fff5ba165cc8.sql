
-- Notifications table
CREATE TABLE public.notifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  type TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT,
  link TEXT,
  ref_id UUID,
  read_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

CREATE POLICY "super_admin views notifications"
  ON public.notifications FOR SELECT
  USING (public.has_role(auth.uid(), 'super_admin'));

CREATE POLICY "super_admin updates notifications"
  ON public.notifications FOR UPDATE
  USING (public.has_role(auth.uid(), 'super_admin'));

CREATE INDEX idx_notifications_created_at ON public.notifications (created_at DESC);

-- Trigger: notify super-admin on new admin_request
CREATE OR REPLACE FUNCTION public.notify_on_admin_request()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email TEXT;
BEGIN
  SELECT email INTO v_email FROM public.profiles WHERE id = NEW.user_id;
  INSERT INTO public.notifications (type, title, body, link, ref_id)
  VALUES (
    'admin_request',
    'طلب انضمام جديد: ' || NEW.role_requested::text,
    COALESCE(v_email, '') || ' — ' || COALESCE(NEW.reason, ''),
    '/admin/requests',
    NEW.id
  );
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_notify_admin_request
AFTER INSERT ON public.admin_requests
FOR EACH ROW EXECUTE FUNCTION public.notify_on_admin_request();

-- Approve / Reject helpers (only super_admin can call)
CREATE OR REPLACE FUNCTION public.approve_admin_request(_request_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_req public.admin_requests;
BEGIN
  IF NOT public.has_role(auth.uid(), 'super_admin') THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  SELECT * INTO v_req FROM public.admin_requests WHERE id = _request_id AND status = 'pending';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request not found or already processed';
  END IF;

  INSERT INTO public.user_roles (user_id, role)
  VALUES (v_req.user_id, v_req.role_requested)
  ON CONFLICT (user_id, role) DO NOTHING;

  UPDATE public.admin_requests
  SET status = 'approved', reviewed_at = now(), reviewer_id = auth.uid()
  WHERE id = _request_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.reject_admin_request(_request_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.has_role(auth.uid(), 'super_admin') THEN
    RAISE EXCEPTION 'forbidden';
  END IF;

  UPDATE public.admin_requests
  SET status = 'rejected', reviewed_at = now(), reviewer_id = auth.uid()
  WHERE id = _request_id AND status = 'pending';
END;
$$;

-- Ensure user_roles has unique constraint (needed for ON CONFLICT)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'user_roles_user_id_role_key'
  ) THEN
    ALTER TABLE public.user_roles ADD CONSTRAINT user_roles_user_id_role_key UNIQUE (user_id, role);
  END IF;
END $$;
