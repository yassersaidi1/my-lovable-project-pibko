-- ============ INVOICES ============
CREATE TABLE public.invoices (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  invoice_number TEXT NOT NULL UNIQUE DEFAULT public.next_invoice_number(),
  order_id UUID REFERENCES public.orders(id) ON DELETE SET NULL,
  customer_name TEXT,
  customer_email TEXT,
  customer_phone TEXT,
  issue_date TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(),
  due_date TIMESTAMP WITH TIME ZONE,
  subtotal_cents INTEGER NOT NULL DEFAULT 0,
  tax_cents INTEGER NOT NULL DEFAULT 0,
  discount_cents INTEGER NOT NULL DEFAULT 0,
  total_cents INTEGER NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'DZD',
  status TEXT NOT NULL DEFAULT 'paid', -- paid | unpaid | refunded
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now()
);

CREATE INDEX idx_invoices_order ON public.invoices(order_id);
CREATE INDEX idx_invoices_status ON public.invoices(status);
CREATE INDEX idx_invoices_issued ON public.invoices(issue_date DESC);

ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage invoices" ON public.invoices
FOR ALL USING (
  public.has_role(auth.uid(), 'super_admin') OR public.has_role(auth.uid(), 'admin')
) WITH CHECK (
  public.has_role(auth.uid(), 'super_admin') OR public.has_role(auth.uid(), 'admin')
);

CREATE POLICY "users view own invoices" ON public.invoices
FOR SELECT USING (
  EXISTS (SELECT 1 FROM public.orders o WHERE o.id = invoices.order_id AND o.user_id = auth.uid())
);

CREATE TRIGGER invoices_set_updated_at
BEFORE UPDATE ON public.invoices
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ INVOICE ITEMS ============
CREATE TABLE public.invoice_items (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  invoice_id UUID NOT NULL REFERENCES public.invoices(id) ON DELETE CASCADE,
  product_id UUID,
  product_name TEXT NOT NULL,
  description TEXT,
  qty INTEGER NOT NULL DEFAULT 1,
  unit_price_cents INTEGER NOT NULL DEFAULT 0,
  amount_cents INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now()
);

CREATE INDEX idx_invoice_items_invoice ON public.invoice_items(invoice_id);

ALTER TABLE public.invoice_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins manage invoice items" ON public.invoice_items
FOR ALL USING (
  public.has_role(auth.uid(), 'super_admin') OR public.has_role(auth.uid(), 'admin')
) WITH CHECK (
  public.has_role(auth.uid(), 'super_admin') OR public.has_role(auth.uid(), 'admin')
);

CREATE POLICY "users view own invoice items" ON public.invoice_items
FOR SELECT USING (
  EXISTS (
    SELECT 1 FROM public.invoices i
    JOIN public.orders o ON o.id = i.order_id
    WHERE i.id = invoice_items.invoice_id AND o.user_id = auth.uid()
  )
);

-- ============ INVOICE AUDIT LOG ============
CREATE TABLE public.invoice_audit_log (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  invoice_id UUID NOT NULL REFERENCES public.invoices(id) ON DELETE CASCADE,
  actor_id UUID,
  action TEXT NOT NULL, -- created | status_changed | edited | pdf_generated | refunded
  details JSONB,
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now()
);

CREATE INDEX idx_invoice_audit_invoice ON public.invoice_audit_log(invoice_id);

ALTER TABLE public.invoice_audit_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY "admins view audit" ON public.invoice_audit_log
FOR SELECT USING (
  public.has_role(auth.uid(), 'super_admin') OR public.has_role(auth.uid(), 'admin')
);

CREATE POLICY "admins insert audit" ON public.invoice_audit_log
FOR INSERT WITH CHECK (
  public.has_role(auth.uid(), 'super_admin') OR public.has_role(auth.uid(), 'admin')
);

-- ============ AUTO-CREATE INVOICE FROM PAID ORDER ============
CREATE OR REPLACE FUNCTION public.create_invoice_from_order()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_invoice_id UUID;
BEGIN
  IF NEW.status = 'paid' THEN
    -- Avoid duplicate invoice for the same order
    IF EXISTS (SELECT 1 FROM public.invoices WHERE order_id = NEW.id) THEN
      RETURN NEW;
    END IF;

    INSERT INTO public.invoices (
      invoice_number, order_id, customer_name, customer_email, customer_phone,
      issue_date, subtotal_cents, total_cents, currency, status, created_by
    ) VALUES (
      NEW.invoice_number, NEW.id, NEW.customer_name, NEW.customer_email, NEW.customer_phone,
      NEW.created_at, NEW.amount_cents, NEW.amount_cents, NEW.currency, 'paid', NEW.user_id
    ) RETURNING id INTO v_invoice_id;

    INSERT INTO public.invoice_items (invoice_id, product_id, product_name, qty, unit_price_cents, amount_cents)
    SELECT v_invoice_id, oi.product_id, oi.product_name || ' — ' || oi.plan_label,
           oi.qty, oi.unit_price_cents, oi.unit_price_cents * oi.qty
    FROM public.order_items oi WHERE oi.order_id = NEW.id;

    INSERT INTO public.invoice_audit_log (invoice_id, actor_id, action, details)
    VALUES (v_invoice_id, NEW.user_id, 'created', jsonb_build_object('source', 'auto_from_order'));
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_create_invoice_from_order
AFTER INSERT ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.create_invoice_from_order();

-- ============ BACKFILL EXISTING PAID ORDERS ============
INSERT INTO public.invoices (
  invoice_number, order_id, customer_name, customer_email, customer_phone,
  issue_date, subtotal_cents, total_cents, currency, status, created_by, created_at
)
SELECT o.invoice_number, o.id, o.customer_name, o.customer_email, o.customer_phone,
       o.created_at, o.amount_cents, o.amount_cents, o.currency, o.status, o.user_id, o.created_at
FROM public.orders o
WHERE o.status = 'paid'
  AND NOT EXISTS (SELECT 1 FROM public.invoices i WHERE i.order_id = o.id);

INSERT INTO public.invoice_items (invoice_id, product_id, product_name, qty, unit_price_cents, amount_cents)
SELECT i.id, oi.product_id, oi.product_name || ' — ' || oi.plan_label,
       oi.qty, oi.unit_price_cents, oi.unit_price_cents * oi.qty
FROM public.invoices i
JOIN public.order_items oi ON oi.order_id = i.order_id
WHERE NOT EXISTS (SELECT 1 FROM public.invoice_items ii WHERE ii.invoice_id = i.id);