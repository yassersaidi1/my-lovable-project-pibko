
ALTER FUNCTION public.insert_sub_account(uuid, text, text, text, integer, text) SET search_path = public, extensions;
ALTER FUNCTION public.update_sub_account_password(uuid, text) SET search_path = public, extensions;
ALTER FUNCTION public.get_sub_account_password(uuid) SET search_path = public, extensions;
