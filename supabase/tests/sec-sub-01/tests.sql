-- SEC-SUB-01: pruebas de RLS sobre public.subscriptions.
-- Se ejecutan contra PostgreSQL local (nunca producción). Cada caso informa
-- PASS/FAIL; el script termina con error si algún caso falla.
\set ON_ERROR_STOP on
SET client_min_messages = notice;

CREATE TEMP TABLE _results (n serial, name text, ok boolean, detail text);
GRANT ALL ON _results TO anon, authenticated, service_role;
GRANT USAGE ON SEQUENCE _results_n_seq TO anon, authenticated, service_role;

-- Cada caso se ejecuta en un bloque que SIEMPRE se revierte (el estado no se
-- contamina entre casos). Se registra si la sentencia funcionó (y cuántas filas
-- afectó) o con qué SQLSTATE falló.
CREATE FUNCTION pg_temp.run_case(r text, uid uuid, q text, OUT succeeded boolean, OUT nrows int, OUT state text, OUT msg text)
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE format('SET LOCAL ROLE %I', r);
    PERFORM set_config('request.jwt.claim.sub', coalesce(uid::text, ''), true);
    EXECUTE q;
    GET DIAGNOSTICS nrows = ROW_COUNT;
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = '__rollback__';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = 'P0001' AND SQLERRM = '__rollback__' THEN
      succeeded := true; state := NULL; msg := NULL;
    ELSE
      succeeded := false; nrows := NULL; state := SQLSTATE; msg := left(SQLERRM, 80);
    END IF;
  END;
  RESET ROLE;
END $$;

-- Espera que la sentencia FALLE con uno de los SQLSTATE indicados
-- (42501 = RLS / permiso denegado; 23505 = unicidad).
CREATE FUNCTION pg_temp.expect_fail(name text, r text, uid uuid, q text, states text[] DEFAULT ARRAY['42501']) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE c record;
BEGIN
  SELECT * INTO c FROM pg_temp.run_case(r, uid, q);
  INSERT INTO _results(name, ok, detail) VALUES (name,
    (NOT c.succeeded) AND c.state = ANY(states),
    CASE WHEN c.succeeded THEN 'se ejecutó sin error (filas=' || c.nrows || ')' ELSE c.state || ' ' || c.msg END);
END $$;

-- Espera que la sentencia FUNCIONE y afecte exactamente `expected` filas.
CREATE FUNCTION pg_temp.expect_ok(name text, r text, uid uuid, q text, expected int) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE c record;
BEGIN
  SELECT * INTO c FROM pg_temp.run_case(r, uid, q);
  INSERT INTO _results(name, ok, detail) VALUES (name,
    c.succeeded AND c.nrows = expected,
    CASE WHEN c.succeeded THEN 'filas=' || c.nrows || ' esperado=' || expected ELSE c.state || ' ' || c.msg END);
END $$;

-- Espera que la sentencia quede BLOQUEADA: o falla con 42501, o no afecta filas
-- (sin privilegio UPDATE en producción → 42501; en una instalación limpia sin
-- REVOKE, la ausencia de política UPDATE deja 0 filas o 42501 según la sentencia).
CREATE FUNCTION pg_temp.expect_blocked(name text, r text, uid uuid, q text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE c record;
BEGIN
  SELECT * INTO c FROM pg_temp.run_case(r, uid, q);
  INSERT INTO _results(name, ok, detail) VALUES (name,
    (c.succeeded AND c.nrows = 0) OR ((NOT c.succeeded) AND c.state = '42501'),
    CASE WHEN c.succeeded THEN 'filas=' || c.nrows ELSE c.state || ' ' || c.msg END);
END $$;

-- Usuarios ficticios. Se insertan sin disparar triggers de usuario: en el modo
-- "limpia" el esquema incluye create_subscription_on_signup, que crearía filas
-- Free para todos y alteraría los casos (en producción ese trigger no existe).
SET session_replication_role = replica;
INSERT INTO auth.users(id) VALUES
  ('11111111-1111-1111-1111-111111111111'),  -- A: sin fila
  ('22222222-2222-2222-2222-222222222222'),  -- B: sin fila (víctima)
  ('33333333-3333-3333-3333-333333333333'),  -- C: con fila free existente
  ('44444444-4444-4444-4444-444444444444');  -- D: fila pro con cliente Stripe ficticio (la crea el superusuario, como haría el backend)
SET session_replication_role = origin;
INSERT INTO public.subscriptions(user_id, plan_type, status)
  VALUES ('33333333-3333-3333-3333-333333333333', 'free', 'active');
INSERT INTO public.subscriptions(user_id, plan_type, status, stripe_customer_id)
  VALUES ('44444444-4444-4444-4444-444444444444', 'pro_monthly', 'active', 'cus_test');

BEGIN;
-- ── Negativos: authenticated (usuario A, sin fila) ───────────────────────
SELECT pg_temp.expect_fail('A no puede insertar pro_monthly', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','pro_monthly','active')$q$);
SELECT pg_temp.expect_fail('A no puede insertar pro_yearly', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','pro_yearly','active')$q$);
SELECT pg_temp.expect_fail('A no puede insertar lifetime', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','lifetime','active')$q$);
SELECT pg_temp.expect_fail('A no puede insertar free con status trialing', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','free','trialing')$q$);
SELECT pg_temp.expect_fail('A no puede insertar stripe_customer_id', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, stripe_customer_id) VALUES ('11111111-1111-1111-1111-111111111111','free','active','cus_fake')$q$);
SELECT pg_temp.expect_fail('A no puede insertar stripe_subscription_id', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, stripe_subscription_id) VALUES ('11111111-1111-1111-1111-111111111111','free','active','sub_fake')$q$);
SELECT pg_temp.expect_fail('A no puede insertar stripe_price_id', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, stripe_price_id) VALUES ('11111111-1111-1111-1111-111111111111','free','active','price_fake')$q$);
SELECT pg_temp.expect_fail('A no puede insertar current_period_start', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, current_period_start) VALUES ('11111111-1111-1111-1111-111111111111','free','active', now())$q$);
SELECT pg_temp.expect_fail('A no puede insertar current_period_end', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, current_period_end) VALUES ('11111111-1111-1111-1111-111111111111','free','active', now() + interval '1 year')$q$);
SELECT pg_temp.expect_fail('A no puede insertar cancel_at_period_end=true', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, cancel_at_period_end) VALUES ('11111111-1111-1111-1111-111111111111','free','active', true)$q$);
SELECT pg_temp.expect_fail('A no puede insertar cancelled_at', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, cancelled_at) VALUES ('11111111-1111-1111-1111-111111111111','free','active', now())$q$);
SELECT pg_temp.expect_fail('A no puede insertar trial_end', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status, trial_end) VALUES ('11111111-1111-1111-1111-111111111111','free','active', now() + interval '30 days')$q$);
SELECT pg_temp.expect_fail('A no puede insertar una fila para B', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('22222222-2222-2222-2222-222222222222','free','active')$q$);
SELECT pg_temp.expect_fail('A no puede insertar Pro para B', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('22222222-2222-2222-2222-222222222222','lifetime','active')$q$);
SELECT pg_temp.expect_blocked('A no puede hacer UPSERT a pro (INSERT ... ON CONFLICT DO UPDATE)', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','pro_monthly','active')
     ON CONFLICT (user_id) DO UPDATE SET plan_type = 'pro_monthly'$q$);

-- ── Negativos: usuario C (con fila free existente) ───────────────────────
SELECT pg_temp.expect_blocked('C no puede hacer UPSERT free→lifetime sobre su fila', 'authenticated', '33333333-3333-3333-3333-333333333333',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('33333333-3333-3333-3333-333333333333','free','active')
     ON CONFLICT (user_id) DO UPDATE SET plan_type = 'lifetime'$q$);
SELECT pg_temp.expect_fail('C no puede insertar una segunda fila (unicidad)', 'authenticated', '33333333-3333-3333-3333-333333333333',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('33333333-3333-3333-3333-333333333333','free','active')$q$, ARRAY['23505']);
SELECT pg_temp.expect_blocked('C no puede hacer UPDATE de su plan', 'authenticated', '33333333-3333-3333-3333-333333333333',
  $q$UPDATE public.subscriptions SET plan_type = 'lifetime' WHERE user_id = '33333333-3333-3333-3333-333333333333'$q$);
SELECT pg_temp.expect_ok('C: DELETE de su fila no afecta filas (sin política DELETE)', 'authenticated', '33333333-3333-3333-3333-333333333333',
  $q$DELETE FROM public.subscriptions WHERE user_id = '33333333-3333-3333-3333-333333333333'$q$, 0);

-- ── Negativos: anon ──────────────────────────────────────────────────────
SELECT pg_temp.expect_fail('anon no puede insertar free', 'anon', NULL,
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('22222222-2222-2222-2222-222222222222','free','active')$q$);
SELECT pg_temp.expect_fail('anon no puede insertar pro', 'anon', NULL,
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('22222222-2222-2222-2222-222222222222','pro_monthly','active')$q$);

-- ── Positivo: el flujo legítimo del cliente ──────────────────────────────
SELECT pg_temp.expect_ok('A puede insertar su fila Free limpia (mismo payload que useSubscription.js)', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','free','active')$q$, 1);
SELECT pg_temp.expect_ok('C puede leer su propia fila', 'authenticated', '33333333-3333-3333-3333-333333333333',
  $q$SELECT 1 FROM public.subscriptions WHERE user_id = '33333333-3333-3333-3333-333333333333'$q$, 1);
SELECT pg_temp.expect_ok('A inserta Free y la lee en la misma operación (INSERT ... RETURNING, como .select().single())', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$INSERT INTO public.subscriptions(user_id, plan_type, status) VALUES ('11111111-1111-1111-1111-111111111111','free','active') RETURNING *$q$, 1);
SELECT pg_temp.expect_ok('C ve solo su fila (no la de D)', 'authenticated', '33333333-3333-3333-3333-333333333333',
  $q$SELECT 1 FROM public.subscriptions$q$, 1);
SELECT pg_temp.expect_ok('A no ve la fila de C', 'authenticated', '11111111-1111-1111-1111-111111111111',
  $q$SELECT 1 FROM public.subscriptions WHERE user_id = '33333333-3333-3333-3333-333333333333'$q$, 0);

-- ── Positivo: service_role (webhook de Stripe / subscription-manage) ─────
SELECT pg_temp.expect_ok('service_role puede actualizar el plan de C (webhook)', 'service_role', NULL,
  $q$UPDATE public.subscriptions SET plan_type = 'pro_monthly', stripe_customer_id = 'cus_test', current_period_end = now() + interval '1 month'
     WHERE user_id = '33333333-3333-3333-3333-333333333333'$q$, 1);
SELECT pg_temp.expect_ok('service_role puede bajar a free (subscription-manage)', 'service_role', NULL,
  $q$UPDATE public.subscriptions SET plan_type = 'free', stripe_subscription_id = NULL, stripe_price_id = NULL, current_period_end = NULL
     WHERE user_id = '33333333-3333-3333-3333-333333333333'$q$, 1);
SELECT pg_temp.expect_ok('service_role puede actualizar por stripe_customer_id', 'service_role', NULL,
  $q$UPDATE public.subscriptions SET status = 'past_due' WHERE stripe_customer_id = 'cus_test'$q$, 1);
COMMIT;

-- Resultado
SELECT n, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM _results ORDER BY n;
DO $$
DECLARE f int; t int;
BEGIN
  SELECT count(*) FILTER (WHERE NOT ok), count(*) INTO f, t FROM _results;
  RAISE NOTICE 'TOTAL: % casos, % fallidos', t, f;
  IF f > 0 THEN RAISE EXCEPTION 'SEC-SUB-01: % caso(s) fallaron', f; END IF;
END $$;
