
-- Meetings table
CREATE TABLE public.meetings (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  title TEXT NOT NULL,
  agenda TEXT,
  scheduled_at TIMESTAMPTZ NOT NULL,
  duration_minutes INTEGER NOT NULL DEFAULT 30,
  location TEXT,
  meeting_link TEXT,
  status TEXT NOT NULL DEFAULT 'scheduled',
  assigned_to UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.meetings ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage meetings"
  ON public.meetings FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "assignee views own meetings"
  ON public.meetings FOR SELECT
  USING (assigned_to = auth.uid());

CREATE POLICY "assignee updates own meeting status"
  ON public.meetings FOR UPDATE
  USING (assigned_to = auth.uid())
  WITH CHECK (assigned_to = auth.uid());

CREATE TRIGGER trg_meetings_updated_at
  BEFORE UPDATE ON public.meetings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Extend invoice access for community managers
DROP POLICY IF EXISTS "admins manage invoices" ON public.invoices;
CREATE POLICY "staff manage invoices"
  ON public.invoices FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

DROP POLICY IF EXISTS "admins manage invoice items" ON public.invoice_items;
CREATE POLICY "staff manage invoice items"
  ON public.invoice_items FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

DROP POLICY IF EXISTS "admins view audit" ON public.invoice_audit_log;
CREATE POLICY "staff view audit"
  ON public.invoice_audit_log FOR SELECT
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

DROP POLICY IF EXISTS "admins insert audit" ON public.invoice_audit_log;
CREATE POLICY "staff insert audit"
  ON public.invoice_audit_log FOR INSERT
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin') OR has_role(auth.uid(),'community_manager'));

-- Allow CM to view orders so they can issue invoices
DROP POLICY IF EXISTS "users view own orders" ON public.orders;
CREATE POLICY "users view own orders"
  ON public.orders FOR SELECT
  USING (
    auth.uid() = user_id
    OR has_role(auth.uid(),'super_admin')
    OR has_role(auth.uid(),'admin')
    OR has_role(auth.uid(),'community_manager')
  );
