
CREATE TABLE public.login_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email_hash text NOT NULL,
  success boolean NOT NULL DEFAULT false,
  attempted_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_login_attempts_lookup ON public.login_attempts(email_hash, attempted_at DESC);

ALTER TABLE public.login_attempts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "anyone can insert attempts"
  ON public.login_attempts FOR INSERT
  WITH CHECK (true);

CREATE POLICY "anyone can read recent attempts"
  ON public.login_attempts FOR SELECT
  USING (attempted_at > now() - interval '1 hour');

-- function to check lockout: returns failed-count in last 15 min
CREATE OR REPLACE FUNCTION public.check_login_lockout(_email_hash text)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)::int FROM public.login_attempts
  WHERE email_hash = _email_hash
    AND success = false
    AND attempted_at > now() - interval '15 minutes';
$$;
