-- A Creem provider subscription must map to at most one VITALOOP billing row.
-- Preserves the full history, including canceled/archived subscriptions.
CREATE UNIQUE INDEX IF NOT EXISTS idx_vitaloop_creem_subscription_id_unique
  ON public.subscriptions (creem_subscription_id)
  WHERE creem_subscription_id IS NOT NULL
    AND billing_provider = 'creem';
