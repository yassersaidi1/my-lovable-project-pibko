
CREATE POLICY "cm manage yintflix_accounts" ON public.yintflix_accounts
  FOR ALL TO public
  USING (has_role(auth.uid(), 'community_manager'::app_role))
  WITH CHECK (has_role(auth.uid(), 'community_manager'::app_role));

CREATE POLICY "cm manage yintflix_profiles" ON public.yintflix_profiles
  FOR ALL TO public
  USING (has_role(auth.uid(), 'community_manager'::app_role))
  WITH CHECK (has_role(auth.uid(), 'community_manager'::app_role));
