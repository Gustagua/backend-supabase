#!/usr/bin/env bash
# Funciones compartidas por backup.sh, backup-restaurar.sh y backup-prueba.sh (se hace `source`, no se ejecuta).
# Nunca imprimas BACKUP_DB_URL, la clave de cifrado ni las credenciales de R2: van a logs y a la salida del job.

# Qué se respalda: DATOS (el esquema sale de supabase/migrations). Esquemas de negocio + auth + storage.
# Se excluyen las tablas de control de migraciones de la plataforma (en un proyecto nuevo ya existen con sus propias filas).
BKP_ESQUEMAS_NEGOCIO="${BACKUP_ESQUEMAS:-worker clients pileteria stock trabajos notifications audit public}"
# pileteria.sync_changes y pileteria.sync_retencion guardan ids de transacción (xmin_w, purgado_hasta) del cluster que los escribió: no
# significan nada en otro (proyecto nuevo) y romperían los cursores de los teléfonos. No viajan; la restauración los deja en cero (ver backup-restaurar.sh).
BKP_EXCLUIDAS="auth.schema_migrations storage.migrations pileteria.sync_changes pileteria.sync_retencion"
# storage.objects guarda solo metadata (nombre, bucket, tamaño); los bytes de Storage no están en Postgres y no se copian.
if [ "${BACKUP_INCLUIR_STORAGE_OBJECTS:-1}" != "1" ]; then BKP_EXCLUIDAS="$BKP_EXCLUIDAS storage.objects"; fi
BKP_ESQUEMAS="$BKP_ESQUEMAS_NEGOCIO auth storage"

bkp_log() { echo "[backup] $*" >&2; }
bkp_die() { echo "[backup] ERROR: $*" >&2; exit 1; }

bkp_requerir() { for v in "$@"; do [ -n "${!v:-}" ] || bkp_die "falta la variable $v (ver docs/backups.md)"; done; }

# Normaliza una URL de conexión: tiene que ser postgres(ql)://… y, si no dice nada de TLS, se fuerza sslmode=require para que ni la clave
# ni los datos (auth, datos personales) viajen en texto plano hacia Supabase. Quien quiera otra cosa (la base local) lo escribe en la URL.
bkp_url_segura() {
  case "$1" in postgres://*|postgresql://*) ;; *) bkp_die "la conexión tiene que ser una URL postgresql://…" ;; esac
  case "$1" in
    *sslmode=*) printf '%s' "$1" ;;
    *\?*) printf '%s&sslmode=require' "$1" ;;
    *) printf '%s?sslmode=require' "$1" ;;
  esac
}

# El cliente tiene que ser de la misma versión mayor que el servidor o más nueva.
# Devuelve 0 si pg_dump puede volcar la base de $1 (URL de conexión), 1 si no.
bkp_cliente_compatible() {
  local servidor cliente
  servidor="$(psql "$1" -Atqc 'show server_version_num' 2>/dev/null)" || return 1
  servidor=$((servidor / 10000))
  cliente="$(pg_dump --version | sed -E 's/.* ([0-9]+)(\.[0-9]+)?.*/\1/')"
  [ "$cliente" -ge "$servidor" ]
}

# Lista de tablas respaldadas en $1 (URL): una por línea, `esquema.tabla`.
bkp_tablas() {
  psql "$1" -Atq -v ON_ERROR_STOP=1 -v esquemas="$(echo "$BKP_ESQUEMAS" | tr ' ' ',')" -v excluidas="$(echo "$BKP_EXCLUIDAS" | tr ' ' ',')" <<'SQL'
SELECT format('%I.%I', n.nspname, c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 'p') AND NOT c.relispartition
  AND n.nspname = ANY (string_to_array(:'esquemas', ','))
  AND format('%I.%I', n.nspname, c.relname) <> ALL (string_to_array(:'excluidas', ','))
ORDER BY 1;
SQL
}

# Filas por tabla respaldada: `esquema.tabla<TAB>n`.
bkp_conteos() {
  psql "$1" -Atq -F $'\t' -v ON_ERROR_STOP=1 -v esquemas="$(echo "$BKP_ESQUEMAS" | tr ' ' ',')" -v excluidas="$(echo "$BKP_EXCLUIDAS" | tr ' ' ',')" <<'SQL'
SELECT t, (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM ' || t, false, true, '')))[1]::text
FROM (
  SELECT format('%I.%I', n.nspname, c.relname) AS t
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind IN ('r', 'p') AND NOT c.relispartition
    AND n.nspname = ANY (string_to_array(:'esquemas', ','))
    AND format('%I.%I', n.nspname, c.relname) <> ALL (string_to_array(:'excluidas', ','))
) x
ORDER BY t;
SQL
}

# Último valor de cada secuencia de los esquemas respaldados: `esquema.secuencia<TAB>valor` (vacío = sin usar).
bkp_secuencias() {
  psql "$1" -Atq -F $'\t' -v ON_ERROR_STOP=1 -v esquemas="$(echo "$BKP_ESQUEMAS" | tr ' ' ',')" <<'SQL'
SELECT format('%I.%I', schemaname, sequencename), coalesce(last_value::text, '')
FROM pg_sequences WHERE schemaname = ANY (string_to_array(:'esquemas', ',')) ORDER BY 1;
SQL
}

# ---------- Cifrado (AES-256-CBC con clave derivada por PBKDF2 desde la frase del archivo $BACKUP_CLAVE_ARCHIVO) ----------
bkp_cifrar() { openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -pass "file:$BACKUP_CLAVE_ARCHIVO" -in "$1" -out "$2"; }
bkp_descifrar() { openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass "file:$BACKUP_CLAVE_ARCHIVO" -in "$1" -out "$2"; }

# ---------- Destino: `r2` (bucket de R2 por la API S3, firmado con curl) o `dir:<ruta>` (carpeta; para pruebas) ----------
BKP_DESTINO="${BACKUP_DESTINO:-r2}"

bkp_destino_validar() {
  case "$BKP_DESTINO" in
    dir:?*) ;;
    r2) bkp_requerir R2_ACCOUNT_ID R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY ;;
    *) bkp_die "BACKUP_DESTINO inválido: '$BKP_DESTINO' (r2 o dir:<ruta>)" ;;
  esac
}

# curl firmado con SigV4 para R2 (región `auto`). Las credenciales van por un archivo de configuración efímero, no por argv.
# S3/R2 piden el encabezado x-amz-content-sha256: sha256 del cuerpo (el del vacío salvo que se pase otro en $BKP_SHA_CUERPO).
_bkp_r2() {
  local ep="${R2_ENDPOINT:-https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com}"
  local ruta="$1"; shift
  curl --fail-with-body -sS --aws-sigv4 'aws:amz:auto:s3' \
    -H "x-amz-content-sha256: ${BKP_SHA_CUERPO:-e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855}" \
    -K <(printf 'user = "%s:%s"\n' "$R2_ACCESS_KEY_ID" "$R2_SECRET_ACCESS_KEY") "$@" "$ep/$R2_BUCKET$ruta"
}

# bkp_dest_put <archivo> <clave>
bkp_dest_put() {
  case "$BKP_DESTINO" in
    dir:*) mkdir -p "$(dirname "${BKP_DESTINO#dir:}/$2")"; cp "$1" "${BKP_DESTINO#dir:}/$2" ;;
    r2) BKP_SHA_CUERPO="$(sha256sum "$1" | cut -d' ' -f1)" _bkp_r2 "/$2" -T "$1" -o /dev/null ;;
  esac
}

# bkp_dest_list <prefijo>: claves bajo el prefijo, una por línea, en orden (los nombres llevan la fecha, así que es cronológico).
bkp_dest_list() {
  case "$BKP_DESTINO" in
    dir:*) (cd "${BKP_DESTINO#dir:}" 2>/dev/null && find "$1" -type f 2>/dev/null | LC_ALL=C sort) || true ;;
    # El prefijo va con `/` codificado (%2F): SigV4 canoniza así la consulta y curl firma lo que recibe tal cual.
    r2) _bkp_r2 "?list-type=2&prefix=${1//\//%2F}" | grep -o '<Key>[^<]*</Key>' | sed -E 's#</?Key>##g' | LC_ALL=C sort ;;
  esac
}

# bkp_dest_del <clave>
bkp_dest_del() {
  case "$BKP_DESTINO" in
    dir:*) rm -f "${BKP_DESTINO#dir:}/$1" ;;
    r2) _bkp_r2 "/$1" -X DELETE -o /dev/null ;;
  esac
}

# bkp_dest_get <clave> <archivo>
bkp_dest_get() {
  case "$BKP_DESTINO" in
    dir:*) cp "${BKP_DESTINO#dir:}/$1" "$2" ;;
    r2) _bkp_r2 "/$1" -o "$2" ;;
  esac
}

# Rotación: lee claves ordenadas de más vieja a más nueva y escribe las que sobran, dejando las $1 más nuevas.
bkp_sobrantes() {
  case "$1" in ''|*[!0-9]*|0) bkp_die "retención inválida '$1' (entero >= 1)" ;; esac
  head -n "-$1"
}
