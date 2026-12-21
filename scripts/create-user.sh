#!/usr/bin/env bash
# Crea un usuario worker (piletero, admin, supervisor...) o una cuenta de cliente (con su usuario de acceso opcional) por la
# API de Supabase, en el entorno local o en la nube. Reemplaza a create-user-cloud.ps1 (que era interactivo: acá todo va por opciones).
# Para dar de alta workers en producción también existe la Edge Function `create-worker` (admin, con su JWT).
#
# Uso:
#   bash scripts/create-user.sh worker --email <e> --nombre <n> [--apellido <a>] [--telefono <t>] \
#        [--roles piletero,admin,supervisor_pileteria,gestor_stock] [--cuentas <uuid>,<uuid>]
#   bash scripts/create-user.sh cliente --tipo individual|empresa|interno --nombre <n> [--razon-social <r>] [--cuit <c>] \
#        [--direccion <d>] [--telefono <t>] [--email-cuenta <e>] [--servicios pileteria,trabajos,stock] \
#        [--usuario-email <e>] [--no-titular] [--permisos pileteria.ver,stock.ver]
#   Común: --nube (en vez del entorno local) · --si (no preguntar «¿Crear?»)
#
# Contraseña: variable USER_PASSWORD, o la pide sin eco en una terminal (nunca por opción: se vería en `ps`).
# Entorno local: URL y clave de `supabase status`. Nube: SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY del proyecto, en variables
# de entorno (la service_role NO se escribe en ningún archivo del repo).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/local-lib.sh"

uso() { sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
[ $# -gt 0 ] || { uso; exit 1; }
TIPO_USUARIO="$1"; shift
case "$TIPO_USUARIO" in worker | cliente) ;; -h | --ayuda | --help) uso; exit 0 ;; *) uso >&2; die "El primer argumento es worker o cliente (vino '$TIPO_USUARIO')." ;; esac

EMAIL=""; NOMBRE=""; APELLIDO=""; TELEFONO=""; ROLES="piletero"; CUENTAS=""
TIPO_CUENTA=""; RAZON=""; CUIT=""; DIRECCION=""; EMAIL_CUENTA=""; SERVICIOS=""; USUARIO_EMAIL=""; TITULAR=true; PERMISOS=""
NUBE=0; SI=0
while [ $# -gt 0 ]; do
  case "$1" in
    --email) EMAIL="${2:?falta el valor de $1}"; shift 2 ;;
    --nombre) NOMBRE="${2:?falta el valor de $1}"; shift 2 ;;
    --apellido) APELLIDO="${2:?falta el valor de $1}"; shift 2 ;;
    --telefono) TELEFONO="${2:?falta el valor de $1}"; shift 2 ;;
    --roles) ROLES="${2:?falta el valor de $1}"; shift 2 ;;
    --cuentas) CUENTAS="${2:?falta el valor de $1}"; shift 2 ;;
    --tipo) TIPO_CUENTA="${2:?falta el valor de $1}"; shift 2 ;;
    --razon-social) RAZON="${2:?falta el valor de $1}"; shift 2 ;;
    --cuit) CUIT="${2:?falta el valor de $1}"; shift 2 ;;
    --direccion) DIRECCION="${2:?falta el valor de $1}"; shift 2 ;;
    --email-cuenta) EMAIL_CUENTA="${2:?falta el valor de $1}"; shift 2 ;;
    --servicios) SERVICIOS="${2:?falta el valor de $1}"; shift 2 ;;
    --usuario-email) USUARIO_EMAIL="${2:?falta el valor de $1}"; shift 2 ;;
    --no-titular) TITULAR=false; shift ;;
    --permisos) PERMISOS="${2:?falta el valor de $1}"; shift 2 ;;
    --nube) NUBE=1; shift ;;
    --si) SI=1; shift ;;
    -h | --ayuda | --help) uso; exit 0 ;;
    *) uso >&2; die "Opción desconocida: $1" ;;
  esac
done

rechazar_control EMAIL NOMBRE APELLIDO TELEFONO ROLES CUENTAS TIPO_CUENTA RAZON CUIT DIRECCION EMAIL_CUENTA SERVICIOS USUARIO_EMAIL PERMISOS
# lista_valida "<lista>" "<permitidos separados por espacio>" "<qué es>": cada elemento tiene que estar en los permitidos.
lista_valida() {
  local item rest="$1,"
  while [ -n "$rest" ]; do
    item="${rest%%,*}"; rest="${rest#*,}"
    [ -n "$item" ] || continue
    case " $2 " in *" $item "*) ;; *) die "$3 no válido: '$item' (permitidos: $2)." ;; esac
  done
}
email_valido() { [[ "$1" =~ ^[^@[:space:]\"\\]+@[^@[:space:]\"\\]+\.[^@[:space:]\"\\]+$ ]] || die "Email no válido: '$1'."; }

PERMISOS_EMPRESA="pileteria.ver pileteria.reportes pileteria.iot pileteria.incidentes trabajos.ver trabajos.presupuestos trabajos.aprobar stock.ver stock.comprar stock.historial"
if [ "$TIPO_USUARIO" = worker ]; then
  [ -n "$EMAIL" ] && [ -n "$NOMBRE" ] || die "worker necesita --email y --nombre."
  email_valido "$EMAIL"
  lista_valida "$ROLES" "piletero admin supervisor_pileteria gestor_stock" "Rol"
  if [ -n "$CUENTAS" ]; then
    for c in ${CUENTAS//,/ }; do es_uuid "$c" || die "Cuenta no válida (tiene que ser un UUID): '$c'."; done
  fi
else
  [ -n "$NOMBRE" ] || die "cliente necesita --nombre."
  case "$TIPO_CUENTA" in individual | empresa | interno) ;; *) die "cliente necesita --tipo individual, empresa o interno." ;; esac
  lista_valida "$SERVICIOS" "pileteria trabajos stock" "Servicio"
  [ -z "$EMAIL_CUENTA" ] || email_valido "$EMAIL_CUENTA"
  if [ -n "$USUARIO_EMAIL" ]; then
    email_valido "$USUARIO_EMAIL"
    if [ -z "$PERMISOS" ]; then
      if [ "$TIPO_CUENTA" = empresa ]; then PERMISOS="pileteria.ver"; else PERMISOS="pileteria.ver,trabajos.ver,stock.ver"; fi
    fi
    lista_valida "$PERMISOS" "$PERMISOS_EMPRESA" "Permiso"
  fi
fi

# Entorno
if [ "$NUBE" = 1 ]; then
  API_URL="${SUPABASE_URL:-}"; SERVICE_ROLE_KEY="${SUPABASE_SERVICE_ROLE_KEY:-}"; API_URL="${API_URL%/}"
  [ -n "$API_URL" ] && [ -n "$SERVICE_ROLE_KEY" ] || die "Para --nube definí SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY (variables de entorno, no archivos del repo)."
  case "$API_URL" in https://*) ;; *) die "SUPABASE_URL tiene que ser https:// en la nube (vino '$API_URL')." ;; esac
else
  resolver_entorno
  exigir_local
  [ -n "$API_URL" ] && [ -n "$SERVICE_ROLE_KEY" ] || die "Sin Supabase local: iniciá \`supabase start\` (leo \`supabase status\`) o definí SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY."
fi
echo "  Entorno: $API_URL"
curl -fsS --max-time 8 -o /dev/null -H "apikey: $SERVICE_ROLE_KEY" "$API_URL/auth/v1/health" || die "No se pudo conectar a $API_URL."

EMAIL_AUTH="$EMAIL"; [ "$TIPO_USUARIO" = worker ] || EMAIL_AUTH="$USUARIO_EMAIL"
echo
if [ "$TIPO_USUARIO" = worker ]; then
  echo "  Worker: $EMAIL ($NOMBRE${APELLIDO:+ $APELLIDO}) · roles: $ROLES${CUENTAS:+ · cuentas: $CUENTAS}"
else
  echo "  Cliente: $NOMBRE ($TIPO_CUENTA) · servicios: ${SERVICIOS:-(ninguno)}${USUARIO_EMAIL:+ · usuario: $USUARIO_EMAIL}"
fi
if [ "$SI" = 0 ]; then
  [ -t 0 ] || die "Sin terminal para confirmar: agregá --si."
  read -rp "  ¿Crear? (s/N) " r
  case "$r" in s | S | si | SI | Si) ;; *) echo "  Cancelado."; exit 0 ;; esac
fi

PASSWORD=""
if [ -n "$EMAIL_AUTH" ]; then
  PASSWORD="$(USER_PASSWORD="${USER_PASSWORD:-}" leer_password USER_PASSWORD "Contraseña de $EMAIL_AUTH")"
  [ "${#PASSWORD}" -ge 6 ] || die "La contraseña tiene que tener al menos 6 caracteres."
fi

crear_auth() { # <email> -> deja el id en $AUTH_ID
  api_llamar POST "$API_URL/auth/v1/admin/users" "{\"email\":\"$(json_esc "$1")\",\"password\":\"$(json_esc "$PASSWORD")\",\"email_confirm\":true}"
  case "$API_CODIGO" in
    200 | 201) AUTH_ID="$(printf '%s' "$API_CUERPO" | primer_id)"; es_uuid "$AUTH_ID" || die "Auth no devolvió el id del usuario." ;;
    422) die "El email '$1' ya existe en este proyecto." ;;
    *) die "Error de Auth (HTTP $API_CODIGO): $API_CUERPO" ;;
  esac
}
rest() { # <método> <ruta> <cuerpo> <perfil> [leer]
  local cab="Content-Profile: $4"; [ "${5:-}" != leer ] || cab="Accept-Profile: $4"
  api_llamar "$1" "$API_URL/rest/v1/$2" "$3" "$cab" 'Prefer: return=representation'
}

if [ "$TIPO_USUARIO" = worker ]; then
  echo "  [1/4] Creando el usuario en Auth..."
  crear_auth "$EMAIL"
  echo "        Auth user: $AUTH_ID"
  echo "  [2/4] Creando el perfil de worker..."
  perfil="{\"id\":\"$AUTH_ID\",\"nombre\":\"$(json_esc "$NOMBRE")\",\"email\":\"$(json_esc "$EMAIL")\",\"activo\":true"
  [ -z "$APELLIDO" ] || perfil="$perfil,\"apellido\":\"$(json_esc "$APELLIDO")\""
  [ -z "$TELEFONO" ] || perfil="$perfil,\"telefono\":\"$(json_esc "$TELEFONO")\""
  rest POST profiles "$perfil}" worker
  case "$API_CODIGO" in
    2??) ;;
    *) api_llamar DELETE "$API_URL/auth/v1/admin/users/$AUTH_ID" ""; die "No se pudo crear el perfil (HTTP $API_CODIGO): $API_CUERPO. Deshice el usuario de Auth." ;;
  esac
  echo "  [3/4] Asignando roles..."
  rest GET "roles?codigo=in.($ROLES)&select=id,codigo" "" worker leer
  [[ "$API_CODIGO" == 2* ]] || die "No se pudieron leer los roles (HTTP $API_CODIGO): $API_CUERPO"
  # worker.roles.id es BIGINT (PostgREST lo da como número); si algún día fuera UUID, también sirve.
  roles_db="$API_CUERPO"
  fallos_roles=0
  for codigo in ${ROLES//,/ }; do
    fila="$(printf '%s' "$roles_db" | sed 's/},[[:space:]]*{/}\n{/g' | grep "\"codigo\" *: *\"$codigo\"" | head -n 1 || true)"
    rid="$(printf '%s' "$fila" | sed -n 's/.*"id" *: *"\{0,1\}\([0-9]\{1,\}\|[0-9a-fA-F-]\{36\}\)"\{0,1\}[,}].*/\1/p')"
    if [ -z "$rid" ]; then echo "        ! el rol $codigo no existe en worker.roles"; fallos_roles=$((fallos_roles + 1)); continue; fi
    case "$rid" in *[!0-9]*) rid_json="\"$rid\"" ;; *) rid_json="$rid" ;; esac
    rest POST user_roles "{\"user_id\":\"$AUTH_ID\",\"role_id\":$rid_json}" worker
    if [[ "$API_CODIGO" != 2* ]]; then echo "        ! no se pudo asignar el rol $codigo (HTTP $API_CODIGO)"; fallos_roles=$((fallos_roles + 1)); fi
  done
  [ "$fallos_roles" = 0 ] || die "El usuario $AUTH_ID quedó creado pero con $fallos_roles rol(es) sin asignar: revisalo (los roles se asignan a mano en worker.user_roles)."
  echo "        Roles: $ROLES"
  echo "  [4/4] Asignando cuentas..."
  principal=true
  for c in ${CUENTAS//,/ }; do
    rest POST user_cuentas "{\"user_id\":\"$AUTH_ID\",\"cuenta_id\":\"$c\",\"es_principal\":$principal}" worker
    [[ "$API_CODIGO" == 2* ]] || echo "        ! cuenta $c no asignada (HTTP $API_CODIGO)"
    principal=false
  done
  echo
  echo "  Worker creado."
  echo "  Email : $EMAIL"
  echo "  UserID: $AUTH_ID"
else
  echo "  [1/3] Creando la cuenta de cliente..."
  cuenta="{\"tipo\":\"$TIPO_CUENTA\",\"nombre\":\"$(json_esc "$NOMBRE")\",\"servicios_contratados\":$(json_array "$SERVICIOS"),\"activo\":true"
  [ -z "$RAZON" ] || cuenta="$cuenta,\"razon_social\":\"$(json_esc "$RAZON")\""
  [ -z "$CUIT" ] || cuenta="$cuenta,\"cuit\":\"$(json_esc "$CUIT")\""
  [ -z "$DIRECCION" ] || cuenta="$cuenta,\"direccion\":\"$(json_esc "$DIRECCION")\""
  [ -z "$TELEFONO" ] || cuenta="$cuenta,\"telefono\":\"$(json_esc "$TELEFONO")\""
  [ -z "$EMAIL_CUENTA" ] || cuenta="$cuenta,\"email\":\"$(json_esc "$EMAIL_CUENTA")\""
  rest POST cuentas "$cuenta}" clients
  [[ "$API_CODIGO" == 2* ]] || die "No se pudo crear la cuenta (HTTP $API_CODIGO): $API_CUERPO"
  CUENTA_ID="$(printf '%s' "$API_CUERPO" | primer_id)"
  es_uuid "$CUENTA_ID" || die "La API no devolvió el id de la cuenta."
  echo "        Cuenta: $CUENTA_ID"
  if [ -n "$USUARIO_EMAIL" ]; then
    echo "  [2/3] Creando el usuario en Auth..."
    crear_auth "$USUARIO_EMAIL"
    echo "        Auth user: $AUTH_ID"
    echo "  [3/3] Vinculando el usuario a la cuenta..."
    rest POST cuenta_usuarios "{\"cuenta_id\":\"$CUENTA_ID\",\"user_id\":\"$AUTH_ID\",\"es_titular\":$TITULAR,\"permisos\":$(json_array "$PERMISOS"),\"activo\":true}" clients
    [[ "$API_CODIGO" == 2* ]] || echo "        ! no se pudo vincular (HTTP $API_CODIGO): $API_CUERPO"
  fi
  echo
  echo "  Cliente creado."
  echo "  Cuenta ID: $CUENTA_ID"
  [ -z "${AUTH_ID:-}" ] || echo "  User ID  : $AUTH_ID"
fi
