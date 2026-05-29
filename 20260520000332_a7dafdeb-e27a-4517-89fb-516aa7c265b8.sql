
CREATE POLICY "cm inserts revenue logs if enabled"
ON public.daily_revenue_logs FOR INSERT
WITH CHECK (
  has_role(auth.uid(), 'community_manager'::app_role)
  AND EXISTS (SELECT 1 FROM public.app_settings WHERE id = true AND cm_can_view_revenue = true)
);

CREATE POLICY "cm updates revenue logs if enabled"
ON public.daily_revenue_logs FOR UPDATE
USING (
  has_role(auth.uid(), 'community_manager'::app_role)
  AND EXISTS (SELECT 1 FROM public.app_settings WHERE id = true AND cm_can_view_revenue = true)
)
WITH CHECK (
  has_role(auth.uid(), 'community_manager'::app_role)
  AND EXISTS (SELECT 1 FROM public.app_settings WHERE id = true AND cm_can_view_revenue = true)
);
