#!/usr/bin/env bash
# Pruebas de los scripts del pipeline de despliegue (docs/deploy.md): migraciones-destructivas.sh, promover.sh y
# verificar-migraciones-remotas.sh. Las dos primeras corren sobre repos git temporales (nunca tocan el repo ni su remoto);
# la tercera necesita la base de $PG* (la del check) y deja la base como estaba.
set -uo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fallos=0
n=0

ok() { n=$((n + 1)); echo "ok $n - $1"; }
mal() { n=$((n + 1)); fallos=$((fallos + 1)); echo "not ok $n - $1"; [ -z "${2:-}" ] || echo "$2" | sed 's/^/#   /'; }
# espera "<código esperado> <descripción> <comando…>"
espera() {
  local cod="$1" desc="$2"; shift 2
  local salida real
  salida="$("$@" 2>&1)"; real=$?
  if [ "$real" = "$cod" ]; then ok "$desc"; else mal "$desc (salió $real, se esperaba $cod)" "$salida"; fi
  ULTIMA="$salida"
}
contiene() { if printf '%s' "$ULTIMA" | grep -qF -- "$1"; then ok "$2"; else mal "$2 (falta «$1»)" "$ULTIMA"; fi; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# ---------------------------------------------------------------- supabase/config.toml (lo lee la integración Git de Supabase)
# La integración despliega SOLO las Edge Functions declaradas en config.toml: cada carpeta de supabase/functions/ tiene que estar declarada.
sin_declarar=""
for d in "$REPO"/supabase/functions/*/; do
  f="$(basename "$d")"
  case "$f" in _*) continue ;; esac
  grep -qE "^\[functions\.$f\]" "$REPO/supabase/config.toml" || sin_declarar="$sin_declarar $f"
done
if [ -z "$sin_declarar" ]; then ok "todas las Edge Functions están declaradas en supabase/config.toml"; else mal "Edge Functions sin declarar en supabase/config.toml (la integración Git no las despliega):$sin_declarar"; fi
# Ninguna migración lleva escrita la URL de un proyecto de Supabase (<ref>.supabase.co): sale de Vault o de la configuración (issue #17).
con_url="$(grep -rlE '[a-z0-9]{20}\.supabase\.(co|in)' "$REPO/supabase/migrations" 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
if [ -z "$con_url" ]; then ok "ninguna migración trae la URL de un proyecto de Supabase escrita a mano"; else mal "migraciones con la URL de un proyecto de Supabase escrita a mano (usar Vault, ver docs/deploy.md): $con_url"; fi
# La migración de reset de catálogos (neutralizada en el issue #17) no borra nada: la guarda la acepta sin marca.
if bash "$REPO/scripts/migraciones-destructivas.sh" "$REPO/supabase/migrations/20260316190000_draft_reset_catalogos_y_normaliza_propiedades.sql" >/dev/null 2>&1; then ok "20260316190000_draft_reset_* no tiene borrados"; else mal "20260316190000_draft_reset_* volvió a tener DELETE/TRUNCATE/DROP sin marca"; fi
# La CLI tiene que poder leer el config.toml del repo (si no, la integración falla antes de aplicar nada). Sin conexión: el error esperado es de red.
if command -v supabase >/dev/null 2>&1; then
  salida="$(cd "$REPO" && supabase db push --dry-run --db-url 'postgresql://u:p@127.0.0.1:1/x?sslmode=disable' 2>&1)"
  if printf '%s' "$salida" | grep -qiE 'no longer supported|invalid config|failed to parse config|decoding failed'; then mal "la Supabase CLI rechaza supabase/config.toml" "$salida"; else ok "la Supabase CLI lee supabase/config.toml (sin error de configuración)"; fi
else
  echo "# sin la Supabase CLI: se omite la prueba de lectura de config.toml"
fi

# ---------------------------------------------------------------- migraciones-destructivas.sh
G="$REPO/scripts/migraciones-destructivas.sh"
M="$T/mig"; mkdir -p "$M"
cat > "$M/ok_aditiva.sql" <<'SQL'
-- DELETE FROM en un comentario no cuenta
/* TRUNCATE tampoco, ni en bloque */
create table public.t (id int);
alter table public.t add column nombre text;
create or replace function public.limpiar() returns void language plpgsql as $fn$
begin
  delete from public.t;
  truncate public.t;
end;
$fn$;
drop function if exists public.vieja();
drop policy if exists p on public.t;
SQL
printf 'DELETE FROM public.t WHERE id = 1;\n' > "$M/malo_delete.sql"
printf 'create table x(a int);\ntruncate table x;\n' > "$M/malo_truncate.sql"
printf 'DROP TABLE public.t;\n' > "$M/malo_drop_table.sql"
printf 'alter table public.t\n  drop column nombre;\n' > "$M/malo_drop_column.sql"
printf 'drop schema viejo cascade;\n' > "$M/malo_drop_schema.sql"
printf 'alter table public.t alter column id type bigint;\n' > "$M/malo_tipo.sql"
printf 'do $$ begin delete from public.t; end $$;\n' > "$M/malo_do.sql"
printf -- '-- migracion-destructiva: catálogo duplicado, se conserva una fila por código\ndelete from public.t where id > 1;\n' > "$M/marcado.sql"
printf -- '-- migracion-destructiva:\ndelete from public.t;\n' > "$M/marca_sin_motivo.sql"

espera 0 "migración aditiva con DELETE solo en comentarios y en cuerpo de función pasa" bash "$G" "$M/ok_aditiva.sql"
for f in delete truncate drop_table drop_column drop_schema tipo do; do
  espera 1 "migración destructiva sin marca falla ($f)" bash "$G" "$M/malo_$f.sql"
done
contiene "línea 1: DELETE FROM" "el hallazgo dice la línea y la sentencia"
espera 0 "con la marca y el motivo pasa" bash "$G" "$M/marcado.sql"
espera 1 "la marca sin motivo no vale" bash "$G" "$M/marca_sin_motivo.sql"
export PR_LABELS="ola-1, migracion-destructiva"
espera 0 "con el label del PR pasa" bash "$G" "$M/malo_delete.sql"
export PR_LABELS="ola-1,proceso"
espera 1 "otros labels no alcanzan" bash "$G" "$M/malo_delete.sql"
unset PR_LABELS
espera 2 "un archivo que no existe es error de uso" bash "$G" "$M/no_existe.sql"

# --base: solo cuenta lo que el HEAD tiene y la base no (las migraciones viejas con DELETE no se miran).
R="$T/repo-base"; mkdir -p "$R/scripts" "$R/supabase/migrations"
cp "$G" "$R/scripts/"
printf 'delete from public.viejo;\n' > "$R/supabase/migrations/20260101000000_vieja.sql"
git -C "$R" init -q -b develop && git -C "$R" add -A && git -C "$R" commit -q -m base
git -C "$R" checkout -q -b feature/x
printf 'alter table public.t add column z int;\n' > "$R/supabase/migrations/20260102000000_nueva_ok.sql"
git -C "$R" add -A && git -C "$R" commit -q -m ok
espera 0 "--base ignora las migraciones viejas y acepta las nuevas aditivas" bash "$R/scripts/migraciones-destructivas.sh" --base develop
printf 'truncate public.t;\n' > "$R/supabase/migrations/20260103000000_nueva_mala.sql"
git -C "$R" add -A && git -C "$R" commit -q -m mala
espera 1 "--base falla con una migración nueva destructiva" bash "$R/scripts/migraciones-destructivas.sh" --base develop
contiene "20260103000000_nueva_mala.sql" "nombra la migración nueva y no la vieja"
espera 2 "--base con una referencia inexistente es error" bash "$R/scripts/migraciones-destructivas.sh" --base no-existe

# ---------------------------------------------------------------- promover.sh
git init -q --bare -b develop "$T/remoto.git"
P="$T/trabajo"; git clone -q "$T/remoto.git" "$P" 2>/dev/null
mkdir -p "$P/scripts"; cp "$REPO/scripts/promover.sh" "$P/scripts/"
git -C "$P" checkout -q -b develop
echo 1 > "$P/a"; git -C "$P" add -A; git -C "$P" commit -q -m c1
echo 2 > "$P/a"; git -C "$P" commit -q -am c2
git -C "$P" push -q origin develop
PR="bash $P/scripts/promover.sh"
espera 2 "sin ambiente es error de uso" $PR
espera 2 "ambiente desconocido es error de uso" $PR qa
espera 1 "production sin rama staging en el remoto falla" $PR production
espera 0 "--dry-run no crea nada" $PR staging --dry-run
if git -C "$T/remoto.git" rev-parse -q --verify refs/heads/staging >/dev/null; then mal "--dry-run no tiene que crear la rama staging"; else ok "--dry-run no creó la rama staging"; fi
espera 0 "promover a staging (rama nueva)" $PR staging
sha_dev="$(git -C "$T/remoto.git" rev-parse develop)"
[ "$(git -C "$T/remoto.git" rev-parse staging)" = "$sha_dev" ] && ok "staging quedó en la punta de develop" || mal "staging no quedó en develop"
tags="$(git -C "$T/remoto.git" tag -l 'promover/staging@*')"
[ "$(printf '%s\n' "$tags" | grep -cE '^promover/staging@[0-9]{8}-[0-9]{4}$')" = 1 ] && ok "el tag promover/staging@aaaammdd-hhmm quedó en el remoto" || mal "tag de staging" "$tags"
espera 1 "promover lo mismo otra vez falla (nada para promover)" $PR staging
# develop avanza, staging no: se promueve un commit puntual; uno que no es de develop se rechaza.
echo 3 > "$P/a"; git -C "$P" commit -q -am c3; git -C "$P" push -q origin develop
sha_c3="$(git -C "$P" rev-parse HEAD)"
git -C "$P" checkout -q -b otra "$sha_dev"; echo x > "$P/b"; git -C "$P" add -A; git -C "$P" commit -q -m ajeno; sha_ajeno="$(git -C "$P" rev-parse HEAD)"; git -C "$P" checkout -q develop
espera 1 "un commit que no está en develop se rechaza" $PR staging --commit "$sha_ajeno"
espera 0 "promover production desde staging" $PR production
[ "$(git -C "$T/remoto.git" rev-parse production)" = "$sha_dev" ] && ok "production quedó en staging" || mal "production no quedó en staging"
# staging se desvía (no avance rápido): se rechaza sin forzar.
git -C "$P" push -q origin "$sha_ajeno:refs/heads/staging" -f
espera 1 "si staging no es ancestro del commit, no se fuerza" $PR staging
[ "$(git -C "$T/remoto.git" rev-parse staging)" = "$sha_ajeno" ] && ok "staging quedó intacto" || mal "staging fue modificado"
espera 1 "el commit tiene que estar en la rama de origen" $PR production --commit "$sha_c3"

# ---------------------------------------------------------------- verificar-migraciones-remotas.sh
V="$REPO/scripts/verificar-migraciones-remotas.sh"
if command -v psql >/dev/null 2>&1 && psql -Atqc 'select 1' >/dev/null 2>&1; then
  F="$T/migs"; mkdir -p "$F"
  : > "$F/20260101000000_a.sql"; : > "$F/20260102000000_b.sql"; : > "$F/20260103000000_c.sql"
  psql -v ON_ERROR_STOP=1 -q <<'SQL' >/dev/null
create schema if not exists supabase_migrations;
create table supabase_migrations.schema_migrations (version text primary key);
insert into supabase_migrations.schema_migrations values ('20260101000000'), ('20260102000000'), ('20260103000000');
SQL
  export MIGRACIONES_DIR="$F"
  espera 0 "historial remoto igual al del repo coincide" bash "$V"
  contiene "coincide (3 migraciones" "informa la cantidad"
  psql -q -c "delete from supabase_migrations.schema_migrations where version = '20260103000000'"
  espera 1 "una migración sin aplicar en el remoto se detecta" bash "$V"
  contiene "NO aplicadas en el remoto" "dice qué falta"
  contiene "20260103000000" "nombra la migración que falta"
  psql -q -c "insert into supabase_migrations.schema_migrations values ('20260103000000'), ('20269999999999')"
  espera 1 "una migración aplicada a mano en el remoto se detecta" bash "$V"
  contiene "NO en el repo" "dice qué sobra"
  espera 2 "una URL que no es postgresql:// es error de uso" env DATABASE_URL=mysql://x bash "$V"
  espera 2 "no poder conectar es error de lectura, no «coincide»" env DATABASE_URL='postgresql://u:p@127.0.0.1:1/x?sslmode=disable' bash "$V"
  unset MIGRACIONES_DIR
  psql -q -c 'drop schema supabase_migrations cascade' >/dev/null
else
  echo "# sin psql o sin base en \$PG*: se omite la prueba de verificar-migraciones-remotas.sh"
fi

# ---------------------------------------------------------------- el check FALLA si un test falla (SYNC-15)
# El CI solo sirve si un test roto lo pone en rojo: se prueba con tests rotos de mentira, fuera de supabase/tests y supabase/functions.
# pgTAP: pg_prove tiene que salir distinto de 0 con un test fallido, con un plan que no coincide y con un error de SQL; y 0 con uno bueno.
if command -v pg_prove >/dev/null 2>&1 && psql -Atqc 'select 1' >/dev/null 2>&1; then
  G="$T/falla"; mkdir -p "$G"
  printf 'SELECT plan(1);\nSELECT ok(true, $$bien$$);\nSELECT * FROM finish();\n' > "$G/bueno.sql"
  printf 'SELECT plan(1);\nSELECT ok(false, $$mal$$);\nSELECT * FROM finish();\n' > "$G/fallido.sql"
  printf 'SELECT plan(2);\nSELECT ok(true, $$uno$$);\nSELECT * FROM finish();\n' > "$G/plan.sql"
  printf 'SELECT plan(1);\nSELECT esto_no_existe();\nSELECT * FROM finish();\n' > "$G/error.sql"
  espera 0 "pg_prove sale 0 con un test bueno" pg_prove "$G/bueno.sql"
  espera 1 "pg_prove sale distinto de 0 con un test fallido" pg_prove "$G/fallido.sql"
  espera 1 "pg_prove sale distinto de 0 si el plan no coincide" pg_prove "$G/plan.sql"
  espera 1 "pg_prove sale distinto de 0 con un error de SQL" pg_prove "$G/error.sql"
else
  echo "# sin pg_prove o sin base en \$PG*: se omite la prueba de que pgTAP rompe el check"
fi
# scripts/db-test.sh y bin/check.sh no pueden tragarse ese código de salida.
if grep -q 'set -euo pipefail' scripts/db-test.sh && grep -q 'set -euo pipefail' bin/check.sh \
   && ! grep -E 'pg_prove|deno test|db-test\.sh' scripts/db-test.sh bin/check.sh | grep -qE '\|\| *(true|:)|\| *tee|^[^#]*; *true'; then
  ok "db-test.sh y check.sh cortan en el primer error (set -e, sin «|| true» en los tests)"
else
  mal "db-test.sh o check.sh se tragan el código de salida de los tests"
fi
# Deno: `deno test` tiene que salir distinto de 0 con un test fallido (en el CI el job trae deno; el contenedor `cli` no).
if command -v deno >/dev/null 2>&1; then
  D="$T/falla-deno"; mkdir -p "$D"
  printf "Deno.test('bien', () => {});\n" > "$D/bueno_test.ts"
  printf "Deno.test('mal', () => { throw new Error('roto de mentira'); });\n" > "$D/fallido_test.ts"
  espera 0 "deno test sale 0 con un test bueno" deno test --allow-env "$D/bueno_test.ts"
  espera 1 "deno test sale distinto de 0 con un test fallido" deno test --allow-env "$D/fallido_test.ts"
  espera 1 "deno test sale distinto de 0 si no encuentra tests" deno test --allow-env "$D/no-hay/"
else
  echo "# sin deno en este contenedor: se omite la prueba de que Deno rompe el check (corre en el CI)"
fi

echo "1..$n"
if [ "$fallos" -gt 0 ]; then echo "FALLARON $fallos de $n pruebas del pipeline de despliegue" >&2; exit 1; fi
echo "pipeline de despliegue: $n pruebas ok"
