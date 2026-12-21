#!/usr/bin/env bash
# Crea el usuario de debug del entorno LOCAL (debug@debug.com / debug), con su perfil y su rol de piletero.
# Reemplaza a create-debug-user.ps1. Idempotente: si el usuario ya existe, solo completa perfil y roles.
#
# Uso:
#   docker compose -p <carril> -f compose.dev.yml run --rm cli bash scripts/create-debug-user.sh           # base del check, sin Auth
#   bash scripts/create-debug-user.sh                                                                      # host con `supabase start`
#   bash scripts/create-debug-user.sh --todos-los-roles                                                    # además, todos los roles activos
#
# Cómo crea el usuario:
#   - Si Auth responde (SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY, o las de `supabase status`), usa la API admin de Auth.
#   - Si no hay API (la base de compose.dev.yml es Postgres solo, sin GoTrue), lo inserta directo en auth.users.
# Corre SOLO contra el entorno local: con una API o una base que no sean de esta máquina, corta (la contraseña es pública).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/local-lib.sh"

DEBUG_EMAIL='debug@debug.com'
DEBUG_PASSWORD='debug'
TODOS_LOS_ROLES=0

uso() { sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
for a in "$@"; do
  case "$a" in
    --todos-los-roles) TODOS_LOS_ROLES=1 ;;
    -h | --ayuda | --help) uso; exit 0 ;;
    *) uso >&2; die "Opción desconocida: $a" ;;
  esac
done

resolver_entorno
exigir_local

echo "=== Usuario de debug (local) ==="
echo "  Email: $DEBUG_EMAIL"
echo "  Password: $DEBUG_PASSWORD"

if api_disponible; then
  info "Auth responde en $API_URL: creo el usuario con la API admin."
  api_llamar POST "$API_URL/auth/v1/admin/users" \
    "{\"email\":\"$DEBUG_EMAIL\",\"password\":\"$DEBUG_PASSWORD\",\"email_confirm\":true}"
  case "$API_CODIGO" in
    200 | 201) info "Usuario creado." ;;
    422) info "El usuario ya existe, sigo." ;;
    *) die "No se pudo crear el usuario (HTTP $API_CODIGO): $API_CUERPO" ;;
  esac
else
  info "Auth no responde (base sin GoTrue): inserto el usuario directo en auth.users."
  psql_local -v email="$DEBUG_EMAIL" -v pass="$DEBUG_PASSWORD" <<'SQL'
SELECT set_config('debug.email', :'email', false) AS a, set_config('debug.pass', :'pass', false) AS b \gset
DO $$
DECLARE
  v_email text := current_setting('debug.email');
  v_pass text := current_setting('debug.pass');
  v_id uuid;
  cols text[] := ARRAY['id', 'aud', 'role', 'email', 'encrypted_password', 'raw_app_meta_data', 'raw_user_meta_data', 'created_at', 'updated_at'];
  vals text[];
  opcional record;
BEGIN
  SELECT id INTO v_id FROM auth.users WHERE email = v_email;
  IF v_id IS NOT NULL THEN
    RETURN;
  END IF;
  vals := ARRAY[
    'gen_random_uuid()', quote_literal('authenticated'), quote_literal('authenticated'), quote_literal(v_email),
    format('extensions.crypt(%L, extensions.gen_salt(%L))', v_pass, 'bf'),
    quote_literal('{"provider":"email","providers":["email"]}') || '::jsonb', quote_literal('{}') || '::jsonb', 'now()', 'now()'];
  -- Columnas que existen solo en el auth.users de un GoTrue completo (la base de pruebas trae un esquema reducido).
  FOR opcional IN
    SELECT c.column_name, x.valor
    FROM (VALUES
      ('instance_id', quote_literal('00000000-0000-0000-0000-000000000000') || '::uuid'),
      ('email_confirmed_at', 'now()'),
      ('confirmation_token', quote_literal('')), ('recovery_token', quote_literal('')),
      ('email_change_token_new', quote_literal('')), ('email_change', quote_literal(''))
    ) AS x (nombre, valor)
    JOIN information_schema.columns c ON c.table_schema = 'auth' AND c.table_name = 'users' AND c.column_name = x.nombre
  LOOP
    cols := cols || opcional.column_name::text;
    vals := vals || opcional.valor;
  END LOOP;
  EXECUTE format('INSERT INTO auth.users (%s) VALUES (%s) RETURNING id', array_to_string(cols, ', '), array_to_string(vals, ', ')) INTO v_id;
  IF to_regclass('auth.identities') IS NOT NULL THEN
    EXECUTE format(
      'INSERT INTO auth.identities (provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at) VALUES (%L, %L, %L::jsonb, %L, now(), now(), now())',
      v_id::text, v_id, jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true)::text, 'email');
  END IF;
END $$;
SQL
fi

USER_ID="$(psql_valor -c "SELECT id FROM auth.users WHERE email = '$DEBUG_EMAIL'")"
es_uuid "$USER_ID" || die "El usuario $DEBUG_EMAIL no quedó en auth.users."
info "ID: $USER_ID"

info "Creando perfil y asignando el rol de piletero (supabase/seed/debug_user.sql)..."
psql_local < "$LOCAL_REPO_DIR/supabase/seed/debug_user.sql"

if [ "$TODOS_LOS_ROLES" = 1 ]; then
  info "Asignando todos los roles activos..."
  psql_local <<SQL
INSERT INTO worker.user_roles (user_id, role_id)
SELECT '$USER_ID', id FROM worker.roles WHERE activo = true
ON CONFLICT (user_id, role_id) DO NOTHING;
SQL
fi

echo "=== Usuario de debug listo ==="
echo "  Login: $DEBUG_EMAIL / $DEBUG_PASSWORD"
