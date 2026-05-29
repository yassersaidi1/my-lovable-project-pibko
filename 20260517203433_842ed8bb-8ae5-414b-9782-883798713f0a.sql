
REVOKE EXECUTE ON FUNCTION public.approve_admin_request(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.reject_admin_request(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.notify_on_admin_request() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_admin_request(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reject_admin_request(UUID) TO authenticated;
