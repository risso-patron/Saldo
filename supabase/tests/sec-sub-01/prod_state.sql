-- Reproduce el estado de producción ANTERIOR a SEC-SUB-01, verificado con una
-- consulta de solo lectura al catálogo de producción el 2026-11-30:
--   * políticas: solo INSERT "Users can insert own subscription" (rol public,
--     WITH CHECK auth.uid() = user_id) y SELECT "Users can view own subscription";
--   * anon y authenticated SIN privilegio UPDATE (tabla y columnas);
--     conservan INSERT, SELECT, DELETE, REFERENCES, TRIGGER, TRUNCATE;
--   * service_role con UPDATE y BYPASSRLS;
--   * sin triggers en auth.users (run.sh quita create_subscription_on_signup).
-- SOLO PARA PRUEBAS LOCALES: sirve para comprobar que la migración corrige ese
-- estado. Nunca se aplica en producción.
DROP POLICY IF EXISTS "Users can insert own free subscription" ON public.subscriptions;
CREATE POLICY "Users can insert own subscription" ON public.subscriptions
  FOR INSERT WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update own subscription" ON public.subscriptions;
REVOKE UPDATE ON public.subscriptions FROM authenticated;
REVOKE UPDATE ON public.subscriptions FROM anon;
