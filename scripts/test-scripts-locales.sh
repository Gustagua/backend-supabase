#!/usr/bin/env bash
# Pruebas de los scripts de entorno local (create-debug-user.sh, reset-supabase.sh, send-test-notification.sh, create-user.sh,
# setup-fcm-secrets.sh) contra la base de $PG* (la del check), con un `curl` y una `supabase` falsos: sin red ni claves reales.
# Deja la base como la encontró (borra el usuario de debug que crea). Parte de bin/check.sh y del CI.
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
T="$(mktemp -d)"
fallos=0
n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
mal() { n=$((n + 1)); fallos=$((fallos + 1)); echo "not ok $n - $1"; [ -z "${2:-}" ] || echo "$2" | sed 's/^/#   /'; }
tiene() { if printf '%s\n' "$SAL" | grep -qF -- "$1"; then ok "$2"; else mal "$2 (falta «$1»)" "$SAL"; fi; }
no_tiene() { if printf '%s\n' "$SAL" | grep -qF -- "$1"; then mal "$2 (no debería estar «$1»)" "$SAL"; else ok "$2"; fi; }
# sale_con <código> "<descripción>": el código de salida de la última corrida ($COD)
sale_con() { if [ "$COD" = "$1" ]; then ok "$2"; else mal "$2 (salió $COD, se esperaba $1)" "$SAL"; fi; }
sale_mal() { if [ "$COD" != 0 ]; then ok "$1"; else mal "$1 (salió 0)" "$SAL"; fi; }
correr() { SAL="$("$@" 2>&1)"; COD=$?; }
sql() { psql -v ON_ERROR_STOP=1 -q -t -A "$@"; }
limpiar_debug() { sql -c "DELETE FROM auth.users WHERE email = 'debug@debug.com'" >/dev/null 2>&1 || true; }
trap 'limpiar_debug; rm -rf "$T"' EXIT
limpiar_debug

# ---------------------------------------------------------------- estructura del repo
SAL="$(find scripts -name '*.ps1')"
[ -z "$SAL" ] && ok "sin .ps1 en scripts/" || mal "no debe haber .ps1 en scripts/" "$SAL"
if [ -e scripts/migration ]; then mal "scripts/migration/ se archivó en un tag (docs/historico.md)"; else ok "scripts/migration/ ya no está en el árbol"; fi
# Ninguna clave escrita: ni el JWT demo de Supabase ni cualquier JWT (eyJ…) en los scripts de entorno local.
SAL="$(grep -lE 'eyJ[A-Za-z0-9_-]{10,}\.' scripts/*.sh 2>/dev/null || true)"
[ -z "$SAL" ] && ok "ningún script .sh trae un JWT escrito" || mal "hay JWT escritos en: $SAL"
for s in local-lib create-debug-user reset-supabase send-test-notification create-user setup-fcm-secrets; do
  correr bash -n "scripts/$s.sh"; sale_con 0 "$s.sh: sintaxis bash válida"
done
for s in create-debug-user reset-supabase send-test-notification create-user setup-fcm-secrets; do
  correr bash "scripts/$s.sh" --ayuda; sale_con 0 "$s.sh --ayuda sale con 0"
  tiene "Uso" "$s.sh --ayuda explica el uso"
done

# ---------------------------------------------------------------- usuario de debug (base sin Auth)
unset SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY
correr bash scripts/create-debug-user.sh
sale_con 0 "create-debug-user.sh crea el usuario en la base sin Auth"
tiene "Login: debug@debug.com / debug" "create-debug-user.sh informa el login"
[ "$(sql -c "SELECT count(*) FROM auth.users WHERE email = 'debug@debug.com'")" = 1 ] && ok "hay un usuario debug@debug.com en auth.users" || mal "no quedó el usuario en auth.users"
[ "$(sql -c "SELECT encrypted_password = extensions.crypt('debug', encrypted_password) FROM auth.users WHERE email = 'debug@debug.com'")" = t ] \
  && ok "la contraseña es «debug» (bcrypt)" || mal "la contraseña no coincide"
[ "$(sql -c "SELECT count(*) FROM worker.profiles WHERE email = 'debug@debug.com' AND activo")" = 1 ] && ok "tiene perfil activo en worker.profiles" || mal "sin perfil"
[ "$(sql -c "SELECT string_agg(r.codigo, ',' ORDER BY r.codigo) FROM worker.user_roles ur JOIN worker.roles r ON r.id = ur.role_id JOIN auth.users u ON u.id = ur.user_id WHERE u.email = 'debug@debug.com'")" = piletero ] \
  && ok "solo tiene el rol piletero" || mal "los roles no son solo piletero"
correr bash scripts/create-debug-user.sh
sale_con 0 "create-debug-user.sh es idempotente (segunda corrida)"
[ "$(sql -c "SELECT count(*) FROM auth.users WHERE email = 'debug@debug.com'")" = 1 ] && ok "sigue habiendo un solo usuario" || mal "se duplicó el usuario"
correr bash scripts/create-debug-user.sh --todos-los-roles
sale_con 0 "create-debug-user.sh --todos-los-roles"
[ "$(sql -c "SELECT count(*) FROM worker.user_roles ur JOIN auth.users u ON u.id = ur.user_id WHERE u.email = 'debug@debug.com'")" = "$(sql -c "SELECT count(*) FROM worker.roles WHERE activo")" ] \
  && ok "tiene todos los roles activos" || mal "no tiene todos los roles activos"
correr bash scripts/create-debug-user.sh --no-existe
sale_mal "una opción desconocida corta"

# ---------------------------------------------------------------- nunca contra algo que no sea local
correr env DB_URL='postgresql://postgres:x@db.abcdefghij.supabase.co:5432/postgres' bash scripts/create-debug-user.sh
sale_mal "create-debug-user.sh se niega con una base en la nube"
tiene "solo corre contra el entorno local" "avisa que es solo local (base)"
correr env SUPABASE_URL='https://abcdefghij.supabase.co' SUPABASE_SERVICE_ROLE_KEY=clave bash scripts/create-debug-user.sh
sale_mal "create-debug-user.sh se niega con una API en la nube"
tiene "solo corre contra el entorno local" "avisa que es solo local (API)"
correr env SUPABASE_URL='https://abcdefghij.supabase.co' SUPABASE_SERVICE_ROLE_KEY=clave bash scripts/send-test-notification.sh --simular
sale_mal "send-test-notification.sh se niega con una API en la nube"

# ---------------------------------------------------------------- curl y supabase falsos
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
# curl falso: registra la llamada en $FAKE_LOG y responde según $FAKE_RESP (líneas «MÉTODO ruta código cuerpo»; la primera que calce).
metodo=GET; url=""; out=""; datos=""; cab=(); mostrar=0
while [ $# -gt 0 ]; do
  case "$1" in
    -X) metodo="$2"; shift 2 ;; -o) out="$2"; shift 2 ;; -w) mostrar=1; shift 2 ;; -H) cab+=("$2"); shift 2 ;;
    --data-binary) datos="$2"; shift 2 ;; --max-time) shift 2 ;; -*) shift ;; *) url="$1"; shift ;;
  esac
done
ruta="${url#*://}"; ruta="/${ruta#*/}"
{ echo "$metodo $ruta"; for h in "${cab[@]}"; do echo "  H $h"; done; [ -z "$datos" ] || echo "  D $datos"; } >> "$FAKE_LOG"
codigo=200; cuerpo=""
while IFS= read -r l; do
  [ -n "$l" ] || continue
  m="${l%% *}"; r="${l#* }"; p="${r%% *}"; r="${r#* }"; c="${r%% *}"; b="${r#* }"; [ "$b" != "$c" ] || b=""
  if [ "$m" = "$metodo" ] && case "$ruta" in $p*) true ;; *) false ;; esac; then codigo="$c"; cuerpo="$b"; break; fi
done <<< "${FAKE_RESP:-}"
[ -z "$out" ] || [ "$out" = /dev/null ] || printf '%s' "$cuerpo" > "$out"
[ "$mostrar" = 0 ] || printf '%s' "$codigo"
case "$codigo" in 2??) exit 0 ;; *) [ "$mostrar" = 1 ] && exit 0 || exit 22 ;; esac
EOF
cat > "$T/bin/supabase" <<'EOF'
#!/usr/bin/env bash
# supabase falso: registra los argumentos y, para `secrets set --env-file`, copia el archivo.
echo "supabase $*" >> "$FAKE_LOG"
if [ "${1:-}" = secrets ] && [ "${2:-}" = set ] && [ "${3:-}" = --env-file ]; then cp "$4" "$FAKE_LOG.env"; fi
exit "${FAKE_SUPABASE_COD:-1}"
EOF
chmod +x "$T/bin/curl" "$T/bin/supabase"
export FAKE_LOG="$T/log"
: > "$FAKE_LOG"
PATH_REAL="$PATH"
USO_FALSO() { PATH="$T/bin:$PATH_REAL"; }
USO_REAL() { PATH="$PATH_REAL"; }

# ---------------------------------------------------------------- create-debug-user.sh con Auth (API admin)
USO_FALSO
: > "$FAKE_LOG"
export FAKE_RESP='GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 422 {"msg":"exists"}'
correr env SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_SERVICE_ROLE_KEY=clave-de-prueba bash scripts/create-debug-user.sh
sale_con 0 "create-debug-user.sh con Auth: sigue si el usuario ya existe (422)"
LOG="$(cat "$FAKE_LOG")"; SAL="$LOG"
tiene "POST /auth/v1/admin/users" "usa la API admin de Auth"
tiene "H Authorization: Bearer clave-de-prueba" "manda la clave que le dieron (la de \`supabase status\`), no una escrita"
tiene '"email_confirm":true' "crea el usuario con el email confirmado"
export FAKE_RESP='GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 500 {"msg":"boom"}'
correr env SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_SERVICE_ROLE_KEY=clave-de-prueba bash scripts/create-debug-user.sh
sale_mal "create-debug-user.sh con Auth: corta ante un error de Auth"
tiene "HTTP 500" "informa el código del error"
USO_REAL

# ---------------------------------------------------------------- send-test-notification.sh
DEBUG_ID="$(sql -c "SELECT id FROM auth.users WHERE email = 'debug@debug.com'")"
correr bash scripts/send-test-notification.sh --simular --title 'Hola "mundo" \ con barra' --channels inapp,push --priority high
sale_con 0 "send-test-notification.sh --simular sale con 0"
tiene "\"recipient_id\":\"$DEBUG_ID\"" "por defecto va al usuario debug"
tiene '"title":"Hola \"mundo\" \\ con barra"' "escapa comillas y barras del título en el JSON"
tiene '"channels":["inapp","push"]' "arma la lista de canales"
tiene '"priority":"high"' "manda la prioridad"
tiene "/functions/v1/notify" "apunta a la Edge Function notify"
correr bash scripts/send-test-notification.sh --simular --priority urgente
sale_mal "rechaza una prioridad desconocida"
correr bash scripts/send-test-notification.sh --simular --user-id no-es-uuid
sale_mal "rechaza un user-id que no es UUID"
correr bash scripts/send-test-notification.sh --simular --body $'dos\nlíneas'
sale_mal "rechaza un cuerpo con saltos de línea (no arma un JSON roto)"
USO_FALSO
: > "$FAKE_LOG"
export FAKE_RESP='POST /functions/v1/notify 200 {"success":true,"notification_id":"n1"}'
correr env SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_SERVICE_ROLE_KEY=clave-de-prueba bash scripts/send-test-notification.sh --user-id "$DEBUG_ID"
sale_con 0 "send-test-notification.sh llama a notify y sale con 0"
tiene '"notification_id":"n1"' "muestra la respuesta de notify"
SAL="$(cat "$FAKE_LOG")"
tiene "POST /functions/v1/notify" "hace el POST a notify"
tiene "H Authorization: Bearer clave-de-prueba" "usa la clave recibida"
export FAKE_RESP='POST /functions/v1/notify 500 {"error":"fcm"}'
correr env SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_SERVICE_ROLE_KEY=clave-de-prueba bash scripts/send-test-notification.sh --user-id "$DEBUG_ID"
sale_mal "send-test-notification.sh falla si notify responde 500"
USO_REAL

# ---------------------------------------------------------------- create-user.sh
USO_FALSO
U1=11111111-1111-1111-1111-111111111111; R1=2; R2=1
C1=44444444-4444-4444-4444-444444444444
LOCAL_ENV=(env SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_SERVICE_ROLE_KEY=clave-de-prueba USER_PASSWORD=secreto123)
export FAKE_RESP="GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 200 {\"id\":\"$U1\",\"email\":\"ana@example.com\"}
POST /rest/v1/profiles 201 [{\"id\":\"$U1\"}]
GET /rest/v1/roles 200 [{\"id\":$R1,\"codigo\":\"piletero\"},{\"id\":$R2,\"codigo\":\"admin\"}]
POST /rest/v1/user_roles 201 []
POST /rest/v1/user_cuentas 201 []"
: > "$FAKE_LOG"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --apellido 'O"Brien' --roles piletero,admin --cuentas "$C1" --si
sale_con 0 "create-user.sh worker sale con 0"
tiene "Worker creado." "informa que creó el worker"
no_tiene "secreto123" "no imprime la contraseña"
no_tiene "clave-de-prueba" "no imprime la clave"
LOG="$(cat "$FAKE_LOG")"; SAL="$LOG"
tiene "\"id\":\"$U1\",\"nombre\":\"Ana\",\"email\":\"ana@example.com\",\"activo\":true,\"apellido\":\"O\\\"Brien\"" "el perfil lleva el id de Auth y escapa las comillas"
tiene "\"user_id\":\"$U1\",\"role_id\":$R1}" "asigna el rol piletero con su id numérico (worker.roles.id es BIGINT)"
tiene "\"user_id\":\"$U1\",\"role_id\":$R2}" "asigna el rol admin con su id numérico"
tiene "\"cuenta_id\":\"$C1\",\"es_principal\":true" "la primera cuenta es la principal"
tiene "H Content-Profile: worker" "escribe en el schema worker"
tiene '"password":"secreto123"' "crea el usuario de Auth con la contraseña del entorno"
export FAKE_RESP="GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 200 {\"id\":\"$U1\"}
POST /rest/v1/profiles 400 {\"message\":\"mal\"}
DELETE /auth/v1/admin/users/$U1 200 {}"
: > "$FAKE_LOG"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --si
sale_mal "create-user.sh worker falla si no se puede crear el perfil"
SAL="$(cat "$FAKE_LOG")"
tiene "DELETE /auth/v1/admin/users/$U1" "deshace el usuario de Auth si el perfil falla"
export FAKE_RESP='GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 422 {"msg":"exists"}'
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --si
sale_mal "create-user.sh worker avisa si el email ya existe"
tiene "ya existe" "dice que el email ya existe"
export FAKE_RESP="GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 200 {\"id\":\"$U1\"}
POST /rest/v1/profiles 201 []
GET /rest/v1/roles 200 [{\"id\":2,\"codigo\":\"piletero\"}]
POST /rest/v1/user_roles 201 []"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --roles piletero,admin --si
sale_mal "create-user.sh worker falla (no sale 0) si un rol no existe en worker.roles"
tiene "el rol admin no existe" "dice cuál rol falta"
export FAKE_RESP="GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 200 {\"id\":\"$U1\"}
POST /rest/v1/profiles 201 []
GET /rest/v1/roles 200 [{\"id\":2,\"codigo\":\"piletero\"}]
POST /rest/v1/user_roles 403 {\"message\":\"denegado\"}"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --si
sale_mal "create-user.sh worker falla si no se puede asignar un rol"
export FAKE_RESP='GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 422 {"msg":"exists"}'
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --roles superadmin --si
sale_mal "rechaza un rol que no existe"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email no-es-email --nombre Ana --si
sale_mal "rechaza un email inválido"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --cuentas no-uuid --si
sale_mal "rechaza una cuenta que no es UUID"
correr env SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_SERVICE_ROLE_KEY=clave-de-prueba bash scripts/create-user.sh worker --email ana@example.com --nombre Ana --si </dev/null
sale_mal "sin contraseña (ni variable ni terminal) corta"
export FAKE_RESP="GET /auth/v1/health 200 {}
POST /rest/v1/cuentas 201 [{\"id\":\"$C1\"}]
POST /auth/v1/admin/users 200 {\"id\":\"$U1\"}
POST /rest/v1/cuenta_usuarios 201 []"
: > "$FAKE_LOG"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh cliente --tipo empresa --nombre 'Hotel Sol' --cuit 30-1 --servicios pileteria,stock --usuario-email jefe@hotel.com --permisos pileteria.ver,stock.ver --no-titular --si
sale_con 0 "create-user.sh cliente sale con 0"
tiene "Cliente creado." "informa que creó el cliente"
SAL="$(cat "$FAKE_LOG")"
tiene '"servicios_contratados":["pileteria","stock"]' "la cuenta lleva los servicios"
tiene "\"cuenta_id\":\"$C1\",\"user_id\":\"$U1\",\"es_titular\":false,\"permisos\":[\"pileteria.ver\",\"stock.ver\"]" "vincula usuario y cuenta con los permisos"
tiene "H Content-Profile: clients" "escribe en el schema clients"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh cliente --tipo mixto --nombre X --si
sale_mal "rechaza un tipo de cuenta desconocido"
correr "${LOCAL_ENV[@]}" bash scripts/create-user.sh cliente --tipo empresa --nombre X --usuario-email a@b.com --permisos root --si
sale_mal "rechaza un permiso desconocido"
# nube: pide URL https y clave por variables, y no usa la clave de `supabase status`
correr env USER_PASSWORD=secreto123 bash scripts/create-user.sh worker --email a@b.com --nombre Ana --nube --si
sale_mal "--nube sin SUPABASE_URL ni clave corta"
correr env SUPABASE_URL=http://nube.example SUPABASE_SERVICE_ROLE_KEY=k USER_PASSWORD=secreto123 bash scripts/create-user.sh worker --email a@b.com --nombre Ana --nube --si
sale_mal "--nube exige https"
export FAKE_RESP="GET /auth/v1/health 200 {}
POST /auth/v1/admin/users 200 {\"id\":\"$U1\"}
POST /rest/v1/profiles 201 []
GET /rest/v1/roles 200 [{\"id\":7,\"codigo\":\"piletero\"}]
POST /rest/v1/user_roles 201 []"
correr env SUPABASE_URL=https://abcdefghij.supabase.co SUPABASE_SERVICE_ROLE_KEY=clave-nube USER_PASSWORD=secreto123 bash scripts/create-user.sh worker --email a@b.com --nombre Ana --nube --si
sale_con 0 "--nube con https y clave por variable crea el worker"
no_tiene "clave-nube" "no imprime la clave de la nube"
USO_REAL

# ---------------------------------------------------------------- setup-fcm-secrets.sh
USO_FALSO
printf '{"type":"service_account","private_key":"-----BEGIN PRIVATE KEY-----\\nAAAA\\n-----END PRIVATE KEY-----\\n"}\n' > "$T/sa.json"
: > "$FAKE_LOG"; rm -f "$FAKE_LOG.env"
correr env FAKE_SUPABASE_COD=0 bash scripts/setup-fcm-secrets.sh "$T/sa.json" mi-proyecto
sale_con 0 "setup-fcm-secrets.sh sale con 0"
SAL="$(cat "$FAKE_LOG")"
tiene "supabase secrets set --env-file" "carga los secrets por archivo (no por línea de comandos)"
no_tiene "BEGIN PRIVATE KEY" "el secreto no aparece en los argumentos"
SAL="$(cat "$FAKE_LOG.env" 2>/dev/null)"
tiene "FCM_PROJECT_ID=mi-proyecto" "manda el id del proyecto"
tiene "FCM_SERVICE_ACCOUNT=$(base64 < "$T/sa.json" | tr -d '\n')" "manda el service account en base64"
correr bash scripts/setup-fcm-secrets.sh "$T/no-existe.json"
sale_mal "falla si el archivo no existe"
echo '{"x":1}' > "$T/malo.json"
correr env FAKE_SUPABASE_COD=0 bash scripts/setup-fcm-secrets.sh "$T/malo.json"
sale_mal "falla si el archivo no parece un service account"
USO_REAL

# ---------------------------------------------------------------- reset-supabase.sh (seeds de prueba, en una transacción deshecha)
cat > "$T/bueno.sql" <<'EOSQL'
INSERT INTO stock.marcas (nombre, descripcion, activo) VALUES ('Marca de prueba reset', 'x', true);
EOSQL
echo 'SELECT 1/0;' > "$T/malo.sql"
CUENTA_MARCAS="SELECT count(*) FROM stock.marcas"
ANTES="$(sql -c "$CUENTA_MARCAS")"
correr env RESET_SEEDS="$T/bueno.sql" bash scripts/reset-supabase.sh --probar-seeds
sale_con 0 "reset-supabase.sh --probar-seeds corre un seed sano"
tiene "no quedó nada" "avisa que deshizo los seeds"
[ "$ANTES" = "$(sql -c "$CUENTA_MARCAS")" ] && ok "--probar-seeds no deja datos en la base" || mal "la base cambió"
correr env RESET_SEEDS="$T/malo.sql $T/bueno.sql" bash scripts/reset-supabase.sh --probar-seeds
sale_mal "un seed que falla hace terminar el reset con error"
tiene "Falló el seed $T/malo.sql" "nombra el seed que falló"
tiene "$T/bueno.sql" "los demás seeds se siguen corriendo"
correr env RESET_SEEDS="$T/no-existe.sql" bash scripts/reset-supabase.sh --probar-seeds
sale_mal "falla si el seed no existe"
correr bash scripts/reset-supabase.sh --solo-seeds --sin-seeds --sin-funciones
sale_con 0 "reset-supabase.sh --solo-seeds (usuario de debug, sin seeds) sale con 0"
tiene "RESET COMPLETADO" "llega al final"
USO_FALSO
correr env SUPABASE_ESPERA_INTENTOS=1 bash scripts/reset-supabase.sh --sin-seeds
sale_mal "reset-supabase.sh sin Supabase local corriendo corta (sin reintentar para siempre)"
USO_REAL

echo "1..$n"
[ "$fallos" = 0 ] || { echo "# $fallos de $n pruebas fallaron"; exit 1; }
echo "# $n pruebas ok"
