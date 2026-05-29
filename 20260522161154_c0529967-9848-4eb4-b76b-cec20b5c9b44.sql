ALTER TABLE public.yintflix_accounts
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS delete_reason TEXT;

CREATE INDEX IF NOT EXISTS idx_yintflix_accounts_deleted_at
  ON public.yintflix_accounts(deleted_at);