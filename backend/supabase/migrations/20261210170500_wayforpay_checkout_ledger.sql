-- WayForPay: immutable merchant-initiated checkout authority and exactly-once
-- initial payment application. Never infer a paid customer from orderReference.
CREATE TABLE IF NOT EXISTS public.wayforpay_checkout_orders (
  order_reference text PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  plan text NOT NULL CHECK (plan IN ('monthly','yearly')),
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  currency text NOT NULL CHECK (currency = 'UAH'),
  merchant_account text NOT NULL CHECK (length(merchant_account) > 0),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','paid')),
  created_at timestamptz NOT NULL DEFAULT now(),
  paid_at timestamptz,
  CONSTRAINT wfp_order_amount_matches_plan CHECK (
    (plan = 'monthly' AND amount = 249.00) OR
    (plan = 'yearly' AND amount = 2499.00)
  ),
  CONSTRAINT wfp_paid_timestamp CHECK (
    (status = 'paid' AND paid_at IS NOT NULL) OR
    (status = 'pending' AND paid_at IS NULL)
  )
);
CREATE INDEX IF NOT EXISTS idx_wayforpay_orders_user ON public.wayforpay_checkout_orders(user_id,created_at DESC);
ALTER TABLE public.wayforpay_checkout_orders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.wayforpay_checkout_orders FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.wayforpay_checkout_orders TO service_role;

-- One transaction owns both the ledger lock and subscription write.
-- Only the backend service_role has EXECUTE. The callback cannot pass user_id,
-- plan, duration, or client-side price as authority.
CREATE OR REPLACE FUNCTION public.finalize_wayforpay_initial_payment(
    p_order_reference text, p_amount numeric, p_currency text,
    p_merchant_account text
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public
AS $body$
DECLARE
    rec public.wayforpay_checkout_orders%ROWTYPE;
    paid_end timestamptz;
    period_len interval;
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'service role required' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO rec FROM public.wayforpay_checkout_orders
    WHERE order_reference = p_order_reference FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'unknown_order';
    END IF;
    IF rec.amount <> p_amount OR rec.currency <> p_currency
       OR rec.merchant_account <> p_merchant_account THEN
        RETURN 'mismatched_order';
    END IF;
    IF rec.status = 'paid' THEN
        RETURN 'already_processed';
    END IF;
    IF rec.created_at < now() - interval '7 days' THEN
        RETURN 'expired_order';
    END IF;
    period_len := CASE WHEN rec.plan='yearly' THEN interval '1 year'
                       ELSE interval '1 month' END;
    paid_end := now() + period_len;

    -- Do not overwrite a customer's subscription managed by another provider.
    -- For the first accepted checkout of a new order, create a distinct
    -- WayForPay row. Unique order reference and row lock guarantee no replay.
    INSERT INTO public.subscriptions (
      user_id, plan_name, status, current_period_start,
      current_period_end, billing_provider, wayforpay_order_reference,
      wayforpay_regular_mode, cancel_at_period_end, started_at, updated_at
    ) VALUES (
      rec.user_id, 'personal', 'active', now(), paid_end, 'wayforpay',
      rec.order_reference, rec.plan, false, now(), now()
    );
    UPDATE public.wayforpay_checkout_orders SET status='paid',paid_at=now()
    WHERE order_reference=rec.order_reference;
    RETURN 'applied';
END
$body$;

REVOKE ALL ON FUNCTION public.finalize_wayforpay_initial_payment(text,numeric,text,text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_wayforpay_initial_payment(text,numeric,text,text)
    TO service_role;
