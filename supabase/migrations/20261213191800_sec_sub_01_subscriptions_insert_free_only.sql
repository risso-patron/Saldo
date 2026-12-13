-- SEC-SUB-01: restringir el INSERT de public.subscriptions a una suscripción Free limpia.
--
-- Problema: la política "Users can insert own subscription" solo exige
-- auth.uid() = user_id, por lo que un usuario autenticado sin fila podía
-- insertarse plan_type 'pro_monthly' | 'pro_yearly' | 'lifetime' o campos de Stripe.
--
-- Alcance: solo la política INSERT. No cambia SELECT, UPDATE, DELETE, grants,
-- triggers ni funciones. Los cambios de plan legítimos siguen haciéndose con
-- service_role (stripe-webhook.js, subscription-manage.js), que omite RLS.
--
-- El cliente (src/hooks/useSubscription.js) inserta exactamente
-- { user_id, plan_type: 'free', status: 'active' } y el resto de columnas
-- toma sus valores por defecto (NULL / FALSE), por lo que sigue funcionando.

BEGIN;

DROP POLICY IF EXISTS "Users can insert own subscription" ON public.subscriptions;

CREATE POLICY "Users can insert own free subscription" ON public.subscriptions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = user_id
    AND plan_type = 'free'
    AND status = 'active'
    AND stripe_customer_id IS NULL
    AND stripe_subscription_id IS NULL
    AND stripe_price_id IS NULL
    AND current_period_start IS NULL
    AND current_period_end IS NULL
    AND coalesce(cancel_at_period_end, false) = false
    AND cancelled_at IS NULL
    AND trial_end IS NULL
  );

COMMIT;
