-- REVIEW-ONLY: generated from current Mac PROD schema, Cloud has no WayForPay order table.
-- IMPORTANT: requires Cloud PROD backup/rollback and approved migration before application.
-- No data, users, JWT keys, or secrets are included.
BEGIN;
SET LOCAL statement_timeout = '20s';
SET LOCAL lock_timeout = '5s';

CREATE TABLE IF NOT EXISTS public.wayforpay_checkout_orders (
    order_reference text NOT NULL,
    user_id uuid NOT NULL,
    plan text NOT NULL,
    amount numeric(12,2) NOT NULL,
    currency text NOT NULL,
    merchant_account text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    paid_at timestamp with time zone,
    CONSTRAINT wayforpay_checkout_orders_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT wayforpay_checkout_orders_currency_check CHECK ((currency = 'UAH'::text)),
    CONSTRAINT wayforpay_checkout_orders_merchant_account_check CHECK ((length(merchant_account) > 0)),
    CONSTRAINT wayforpay_checkout_orders_plan_check CHECK ((plan = ANY (ARRAY['monthly'::text, 'yearly'::text]))),
    CONSTRAINT wayforpay_checkout_orders_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'paid'::text]))),
    CONSTRAINT wfp_order_amount_matches_plan CHECK ((((plan = 'monthly'::text) AND (amount = 249.00)) OR ((plan = 'yearly'::text) AND (amount = 2499.00)))),
    CONSTRAINT wfp_paid_timestamp CHECK ((((status = 'paid'::text) AND (paid_at IS NOT NULL)) OR ((status = 'pending'::text) AND (paid_at IS NULL))))
);


--
-- Name: wayforpay_checkout_orders wayforpay_checkout_orders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wayforpay_checkout_orders
    ADD CONSTRAINT wayforpay_checkout_orders_pkey PRIMARY KEY (order_reference);


--
-- Name: idx_wayforpay_orders_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wayforpay_orders_user ON public.wayforpay_checkout_orders USING btree (user_id, created_at DESC);


--
-- Name: wayforpay_checkout_orders wayforpay_checkout_orders_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wayforpay_checkout_orders
    ADD CONSTRAINT wayforpay_checkout_orders_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: wayforpay_checkout_orders; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.wayforpay_checkout_orders ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.finalize_wayforpay_initial_payment(p_order_reference text, p_amount numeric, p_currency text, p_merchant_account text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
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
$function$;

-- Harden SECURITY DEFINER API access. Only trusted backend service_role may invoke.
REVOKE ALL ON TABLE public.wayforpay_checkout_orders FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.finalize_wayforpay_initial_payment(text,numeric,text,text) FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.wayforpay_checkout_orders TO service_role;
GRANT EXECUTE ON FUNCTION public.finalize_wayforpay_initial_payment(text,numeric,text,text) TO service_role;
COMMIT;