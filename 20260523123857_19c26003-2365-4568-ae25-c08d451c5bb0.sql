
-- Reviews table
CREATE TABLE IF NOT EXISTS public.product_reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_slug text NOT NULL,
  user_id uuid NOT NULL,
  rating int NOT NULL CHECK (rating BETWEEN 1 AND 5),
  comment text,
  display_name text,
  status text NOT NULL DEFAULT 'approved', -- pending|approved|rejected
  is_featured boolean NOT NULL DEFAULT false,
  helpful_count int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (product_slug, user_id)
);

CREATE INDEX IF NOT EXISTS idx_product_reviews_slug ON public.product_reviews(product_slug);
CREATE INDEX IF NOT EXISTS idx_product_reviews_status ON public.product_reviews(status);
CREATE INDEX IF NOT EXISTS idx_product_reviews_featured ON public.product_reviews(is_featured) WHERE is_featured = true;

ALTER TABLE public.product_reviews ENABLE ROW LEVEL SECURITY;

-- updated_at trigger
DROP TRIGGER IF EXISTS trg_product_reviews_updated_at ON public.product_reviews;
CREATE TRIGGER trg_product_reviews_updated_at
  BEFORE UPDATE ON public.product_reviews
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Anyone (incl. anon) can read approved reviews
CREATE POLICY "public reads approved reviews"
  ON public.product_reviews FOR SELECT
  USING (status = 'approved' OR user_id = auth.uid() OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

-- Only verified buyers (with a paid order containing this product_slug) can create
CREATE POLICY "verified buyers insert reviews"
  ON public.product_reviews FOR INSERT
  WITH CHECK (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.orders o
      JOIN public.order_items oi ON oi.order_id = o.id
      WHERE o.user_id = auth.uid()
        AND o.status = 'paid'
        AND oi.product_slug = product_reviews.product_slug
    )
  );

-- Users edit/delete own review
CREATE POLICY "users update own review"
  ON public.product_reviews FOR UPDATE
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid() AND status <> 'rejected');

CREATE POLICY "users delete own review"
  ON public.product_reviews FOR DELETE
  USING (user_id = auth.uid());

-- Admins full manage
CREATE POLICY "admins manage reviews"
  ON public.product_reviews FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));
