# SEC-SUB-01: pruebas RLS de `public.subscriptions` (INSERT solo Free limpio)

Pruebas contra un PostgreSQL 17 local y efímero en Docker (`--network none`), con RLS real.
No usan producción ni ninguna credencial.

```bash
supabase/tests/sec-sub-01/run.sh migracion      # estado previo de producción + migración: 29/29 PASS
supabase/tests/sec-sub-01/run.sh limpia         # instalación nueva con subscriptions-schema.sql: 29/29 PASS
supabase/tests/sec-sub-01/run.sh coherencia     # la política INSERT de "limpia" y "migracion" es idéntica
supabase/tests/sec-sub-01/run.sh sin-migracion  # línea base vulnerable: fallan los 12 casos de escalada
```

## Qué carga

1. `bootstrap.sql`: emula lo que Supabase aporta (roles `anon`, `authenticated`,
   `service_role` con BYPASSRLS, `auth.users`, `auth.uid()` desde el claim `sub`,
   privilegios por defecto del esquema `public`).
2. `supabase/subscriptions-schema.sql` (esquema base del repo, ya con la política restrictiva).
3. Salvo en modo `limpia`: quita el trigger `create_subscription_on_signup` (no existe en
   producción) y carga `prod_state.sql`, que reproduce el estado de producción ANTERIOR a
   SEC-SUB-01 verificado por catálogo (política INSERT original, sin UPDATE para
   `anon`/`authenticated`). Es un fixture de prueba; nunca se aplica en producción.
4. En modo `migracion`: la migración `supabase/migrations/20261213191800_sec_sub_01_subscriptions_insert_free_only.sql`.
5. `tests.sql`: los usuarios ficticios se crean sin disparar triggers; cada caso corre en un subbloque que siempre se revierte; los negativos
   exigen el SQLSTATE concreto (42501 RLS/permiso, 23505 unicidad). UPDATE y UPSERT se
   aceptan como bloqueados con 42501 o 0 filas: en producción falla por falta de privilegio
   UPDATE; en una instalación limpia (sin `security-hardening.sql`) no hay política UPDATE.

## Diferencias con producción

- `auth.uid()` local lee `request.jwt.claim.sub`/`request.jwt.claims`; en Supabase lo
  rellena PostgREST desde el JWT. Mismo efecto sobre la política.
- No se prueba PostgREST: el cliente (`useSubscription.js`) hace `insert(...).select().single()`,
  equivalente a `INSERT ... RETURNING` (caso 24).
- `auth.users` local solo tiene `id`.
