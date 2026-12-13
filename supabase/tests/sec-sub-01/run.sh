#!/usr/bin/env bash
# Pruebas RLS de SEC-SUB-01 en un PostgreSQL 17 local y efímero (Docker, sin red).
# Uso: supabase/tests/sec-sub-01/run.sh [modo]
#   migracion      (por defecto) estado previo de producción + migración
#   limpia         instalación nueva solo con supabase/subscriptions-schema.sql
#   sin-migracion  estado previo de producción SIN migración (línea base:
#                  se espera que fallen los 12 casos de escalada)
#   coherencia     compara la política INSERT resultante de "limpia" y "migracion"
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
MODE="${1:-migracion}"
MIGRATION="$REPO/supabase/migrations/20261213191800_sec_sub_01_subscriptions_insert_free_only.sql"
IMG="postgres:17"
NAMES=()
cleanup() { for n in "${NAMES[@]:-}"; do [ -n "$n" ] && docker rm -f "$n" >/dev/null 2>&1; done; true; }
trap cleanup EXIT

start_db() { # $1 = nombre
  docker run -d --rm --name "$1" -e POSTGRES_PASSWORD=local-test-only --network none "$IMG" >/dev/null
  NAMES+=("$1")
  for _ in $(seq 1 30); do docker exec "$1" pg_isready -U postgres >/dev/null 2>&1 && break; sleep 1; done
  sleep 1
}
psql_in() { local n="$1"; shift; docker exec -i "$n" psql -v ON_ERROR_STOP=1 -q -U postgres -d postgres "$@"; }

prepare() { # $1 = nombre, $2 = modo
  local n="$1" m="$2"
  psql_in "$n" < "$HERE/bootstrap.sql"
  psql_in "$n" < "$REPO/supabase/subscriptions-schema.sql"
  if [ "$m" != "limpia" ]; then
    # Producción no tiene el trigger de alta (eliminado en 7fc22f3).
    echo 'DROP TRIGGER IF EXISTS create_subscription_on_signup ON auth.users;' | psql_in "$n"
    psql_in "$n" < "$HERE/prod_state.sql"
    [ "$m" = "migracion" ] && psql_in "$n" < "$MIGRATION"
  fi
  true
}
policies() { docker exec "$1" psql -U postgres -tAc "select policyname||' | '||cmd||' | '||permissive||' | '||array_to_string(roles,',')||' | using='||coalesce(qual,'-')||' | check='||coalesce(with_check,'-') from pg_policies where schemaname='public' and tablename='subscriptions' order by 1"; }
privs() { docker exec "$1" psql -U postgres -tAc "select r||' ins='||has_table_privilege(r,'public.subscriptions','INSERT')||' upd='||has_table_privilege(r,'public.subscriptions','UPDATE')||' del='||has_table_privilege(r,'public.subscriptions','DELETE') from unnest(array['anon','authenticated','service_role']) r"; }

case "$MODE" in
  migracion|limpia|sin-migracion)
    N="secsub01-$$"; start_db "$N"
    echo "== modo: $MODE ($(docker exec "$N" psql -U postgres -tAc 'show server_version'))"
    prepare "$N" "$MODE"
    echo "== políticas"; policies "$N"
    echo "== privilegios"; privs "$N"
    echo "== pruebas"; psql_in "$N" < "$HERE/tests.sql"
    ;;
  coherencia)
    A="secsub01-limpia-$$"; B="secsub01-migr-$$"
    start_db "$A"; start_db "$B"
    prepare "$A" limpia; prepare "$B" migracion
    PA="$(policies "$A")"; PB="$(policies "$B")"
    echo "== limpia";    echo "$PA"
    echo "== migracion"; echo "$PB"
    if [ "$PA" = "$PB" ]; then echo "COHERENCIA: OK (políticas idénticas)"; else echo "COHERENCIA: DIFERENTES"; exit 1; fi
    ;;
  *) echo "modo desconocido: $MODE" >&2; exit 2 ;;
esac
