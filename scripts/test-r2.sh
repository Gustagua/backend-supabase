#!/usr/bin/env bash
# Pruebas de los scripts de medición de R2 (scripts/r2/, README ahí): análisis del inventario, cruce de huérfanos, limpieza de huérfanos, `inventario.sh` y
# `consultas.sh` (con un rclone y un psql falsos, sin red ni credenciales) y las consultas SQL contra la base de $PG* (la del check).
# Todo es de solo lectura: las consultas corren en una transacción READ ONLY sobre datos sintéticos que se deshacen (ROLLBACK).
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fallos=0
n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
mal() { n=$((n + 1)); fallos=$((fallos + 1)); echo "not ok $n - $1"; [ -z "${2:-}" ] || echo "$2" | sed 's/^/#   /'; }
# tiene "<texto>" "<descripción>" : la salida actual ($SAL) contiene la línea o el fragmento
tiene() { if printf '%s\n' "$SAL" | grep -qF -- "$1"; then ok "$2"; else mal "$2 (falta «$1»)" "$SAL"; fi; }
no_tiene() { if printf '%s\n' "$SAL" | grep -qF -- "$1"; then mal "$2 (no debería estar «$1»)" "$SAL"; else ok "$2"; fi; }

# ---------------------------------------------------------------- análisis del inventario
INV="$T/inv.csv"
cat > "$INV" <<'EOF'
aaaaaaaa-0000-0000-0000-000000000001/rep1/1700_a_0.jpg;3145728;2026-10-05 10:00:00
aaaaaaaa-0000-0000-0000-000000000001/rep1/1700_a_1.JPG;6291456;2026-10-20 11:00:00
bbbbbbbb-0000-0000-0000-000000000002/rep2/1700_b_0.jpg;2097152;2026-11-02 09:00:00
bbbbbbbb-0000-0000-0000-000000000002/rep2/1700_b_1.png;1048576;2026-11-15 09:00:00
bbbbbbbb-0000-0000-0000-000000000002/rep3/sin_extension;1048576;2026-11-16 10:00:00
legacy/foto.jpg;524288;2026-10-30 08:00:00
linea de basura sin formato
EOF
SAL="$(SALIDA="$T/out1" bash scripts/r2/analizar-inventario.sh "$INV" 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "analizar-inventario.sh sale con 0" || mal "analizar-inventario.sh salió $cod" "$SAL"
tiene "objetos: 6" "cuenta los objetos válidos"
tiene "tamano_total: 13.50 MB (14155776 bytes)" "tamaño total"
tiene "tamano_mediana: 1048576 bytes" "mediana"
tiene "tamano_p90: 6291456 bytes" "p90"
tiene "tamano_maximo: 6291456 bytes" "máximo"
tiene "líneas ignoradas (formato inesperado): 1" "cuenta las líneas con formato inesperado"
tiene "2026-10 objetos=3 MB=9.5" "MB del mes 2026-10"
tiene "2026-11 objetos=3 MB=4.0" "MB del mes 2026-11"
tiene "jpg objetos=4 MB=11.5" "tipo jpg (la extensión va en minúsculas)"
tiene "png objetos=1 MB=1.0" "tipo png"
tiene "(sin extension) objetos=1 MB=1.0" "objetos sin extensión"
tiene "2026-10 jpg objetos=3 MB=9.5" "histograma por mes y tipo"
tiene "cantidad=1 MB=6.0" "objetos de más de 5 MB"
if [ "$(cat "$T/out1/objetos-mayores-5mb.txt")" = "aaaaaaaa-0000-0000-0000-000000000001/rep1/1700_a_1.JPG;6291456" ]; then ok "lista los objetos grandes en el archivo de salida"; else mal "lista de objetos grandes distinta" "$(cat "$T/out1/objetos-mayores-5mb.txt")"; fi
tiene "9.0 MB objetos=2 aaaaaaaa" "top de usuarios, con el id recortado a 8 caracteres"
no_tiene "aaaaaaaa-0000" "el top de usuarios no muestra el id entero por defecto"
SAL="$(R2_IDS_COMPLETOS=1 SALIDA="$T/out1" bash scripts/r2/analizar-inventario.sh "$INV" 2>&1)"
tiene "aaaaaaaa-0000-0000-0000-000000000001" "R2_IDS_COMPLETOS=1 muestra el id entero"
# Claves v3 (reportes/<id>/…): el usuario es el segundo segmento, no «reportes».
cat > "$T/inv-v3.csv" <<'EOF'
reportes/cccccccc-0000-0000-0000-000000000003/rl1/f1.jpg;2097152;2026-12-01 10:00:00
reportes/cccccccc-0000-0000-0000-000000000003/rl2/f2.jpg;1048576;2026-12-02 10:00:00
reportes/dddddddd-0000-0000-0000-000000000004/rl3/f3.jpg;1048576;2026-12-03 10:00:00
_papelera/reportes/dddddddd-0000-0000-0000-000000000004/rl4/f4.jpg;1048576;2026-12-03 11:00:00
EOF
SAL="$(SALIDA="$T/out1v3" bash scripts/r2/analizar-inventario.sh "$T/inv-v3.csv" 2>&1)"
tiene "3.0 MB objetos=2 cccccccc" "claves v3: el top agrupa por el id del usuario y no por «reportes»"
tiene "2.0 MB objetos=2 dddddddd" "claves v3: lo de _papelera/ cuenta para su usuario"
no_tiene "objetos=4 reportes" "claves v3: no hay un «usuario» llamado reportes"
: > "$T/vacio.csv"
SAL="$(SALIDA="$T/out1" bash scripts/r2/analizar-inventario.sh "$T/vacio.csv" 2>&1)"; cod=$?
[ "$cod" = 0 ] && tiene "objetos: 0" "un inventario vacío no rompe" || mal "inventario vacío: salió $cod" "$SAL"
SAL="$(SALIDA="$T/out1" bash scripts/r2/analizar-inventario.sh "$T/no-existe.csv" 2>&1)"; cod=$?
[ "$cod" = 2 ] && ok "un inventario que no existe sale con 2" || mal "inventario inexistente: salió $cod" "$SAL"

# ---------------------------------------------------------------- cruce de huérfanos
INV2="$T/inv2.csv"
cat > "$INV2" <<'EOF'
u1/r1/k1.jpg;1000;2026-10-01 10:00:00
u1/r1/k2.jpg;2000;2026-10-01 10:00:00
u1/r2/huerfano.jpg;4000;2026-10-02 10:00:00
u1/r2/reciente.jpg;5000;2026-12-20 10:00:00
u1/r3/vuelo.jpg;6000;2026-10-03 10:00:00
u1/r3/subida_vinculada.jpg;7000;2026-10-03 10:00:00
legacy/viejo.jpg;8000;2026-10-04 10:00:00
_papelera/u1/p.jpg;9000;2026-10-05 10:00:00
EOF
CL="$T/claves.txt"
cat > "$CL" <<'EOF'
imagen;vinculada;activa;cdn.test;clave;u1/r1/k1.jpg
imagen;vinculada;archivada;cdn.test;clave;u1/r1/k2.jpg
imagen;vinculada;activa;cdn.test;clave;u1/r9/falta.jpg
imagen;pendiente;activa;cdn.test;clave;u1/r8/pendiente.jpg
imagen;vinculada;activa;media.gustagua.com;url;legacy/viejo.jpg
imagen;vinculada;activa;media.gustagua.com;url;legacy/perdida.jpg
imagen;vinculada;activa;viejo.example.com;url;otra/ruta.jpg
subida;firmada;;cdn.test;clave;u1/r3/vuelo.jpg
subida;vinculada;;cdn.test;clave;u1/r3/subida_vinculada.jpg
EOF
SAL="$(R2_HOSTS=media.gustagua.com R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out2" bash scripts/r2/reconciliar.sh "$INV2" "$CL" 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "reconciliar.sh sale con 0" || mal "reconciliar.sh salió $cod" "$SAL"
tiene "objetos_en_r2: 7 (0.0 MB)  [fuera del cruce, prefijos ignorados: 1 objetos, 0.0 MB]" "ignora lo que está en _papelera/"
tiene "filas_en_la_base (reporte_imagenes): 7  [pendientes o descartadas, sin objeto por diseño: 1; archivadas: 1]" "cuenta filas, pendientes y archivadas"
tiene "total: 3 (0.0 MB)" "objetos sin fila: 3"
tiene "en_vuelo (subida registrada, sin vincular): 1" "separa lo que está en vuelo"
tiene "recientes (menos de 7 dias, pueden estar en vuelo): 1" "separa lo reciente"
tiene "huerfanos_candidatos (el resto): 1" "un solo candidato a huérfano"
tiene "filas_que_deberian_estar_en_R2: 4" "filas que deberían estar en R2 (con R2_HOSTS)"
tiene "filas_sin_objeto: 2" "filas sin objeto"
tiene "viejo.example.com: 1" "lista el host de otras URLs (Q10)"
no_tiene "AVISO: R2_HOSTS" "sin aviso cuando R2_HOSTS está definido"
H="$T/out2"
[ "$(cut -d';' -f1 "$H/huerfanos-candidatos.txt")" = "u1/r2/huerfano.jpg" ] && ok "huerfanos-candidatos.txt tiene solo el huérfano" || mal "huerfanos-candidatos.txt" "$(cat "$H/huerfanos-candidatos.txt")"
[ "$(sort "$H/filas-sin-objeto.txt" | tr '\n' ' ')" = "legacy/perdida.jpg u1/r9/falta.jpg " ] && ok "filas-sin-objeto.txt lista las dos filas sin objeto" || mal "filas-sin-objeto.txt" "$(cat "$H/filas-sin-objeto.txt")"
[ "$(wc -l < "$H/en-r2-sin-fila.txt" | tr -d ' ')" = 3 ] && ok "en-r2-sin-fila.txt tiene los 3 objetos sin fila" || mal "en-r2-sin-fila.txt" "$(cat "$H/en-r2-sin-fila.txt")"
# El borrado no existe en estos scripts: ningún comando de escritura de rclone ni de borrado.
SAL="$(R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out2" bash scripts/r2/reconciliar.sh "$INV2" "$CL" 2>&1)"
tiene "AVISO: R2_HOSTS sin definir" "sin R2_HOSTS avisa y no cuenta las URLs de otros hosts como sin objeto"
tiene "filas_que_deberian_estar_en_R2: 2" "sin R2_HOSTS solo cruza las filas con clave"
tiene "media.gustagua.com: 2" "sin R2_HOSTS lista también el host de R2"
# Formato de un export del SQL Editor (encabezado y comillas) y prefijo de la URL pública.
{ echo linea; sed 's/^\(.*\)$/"\1"/' "$CL"; } > "$T/claves-csv.txt"
SAL="$(R2_HOSTS=media.gustagua.com R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out3" bash scripts/r2/reconciliar.sh "$INV2" "$T/claves-csv.txt" 2>&1)"
tiene "filas_sin_objeto: 2" "acepta el CSV exportado del SQL Editor (encabezado y comillas)"
sed 's#;url;legacy/#;url;media/legacy/#' "$CL" > "$T/claves-pref.txt"
SAL="$(R2_HOSTS=media.gustagua.com R2_PREFIJO_URL=media R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out3" bash scripts/r2/reconciliar.sh "$INV2" "$T/claves-pref.txt" 2>&1)"
tiene "filas_sin_objeto: 2" "R2_PREFIJO_URL saca el prefijo de la ruta de la URL"
# Una base sin claves: todo lo viejo es candidato; y las listas de una corrida anterior no sobreviven.
: > "$T/claves-vacio.txt"
SAL="$(R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out2" bash scripts/r2/reconciliar.sh "$INV2" "$T/claves-vacio.txt" 2>&1)"
tiene "huerfanos_candidatos (el resto): 6" "con el archivo de claves vacío no se rompe y todo lo viejo es candidato"
[ ! -s "$T/out2/filas-sin-objeto.txt" ] && ok "las listas de una corrida anterior no sobreviven" || mal "filas-sin-objeto.txt quedó de la corrida anterior" "$(cat "$T/out2/filas-sin-objeto.txt")"

# ---------------------------------------------------------------- inventario.sh con un rclone falso
mkdir -p "$T/bin"
cat > "$T/bin/rclone" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$T/rclone.log"
case "\$1" in
  size) echo "Total objects: 6 (6)"; echo "Total size: 13.5 MiB" ;;
  lsf) cat "$INV" ;;
  *) echo "comando no permitido: \$1" >&2; exit 9 ;;
esac
EOF
chmod +x "$T/bin/rclone"
SAL="$(PATH="$T/bin:$PATH" R2_BUCKET=bucket-falso SALIDA="$T/out4" bash scripts/r2/inventario.sh 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "inventario.sh sale con 0 (rclone falso)" || mal "inventario.sh salió $cod" "$SAL"
tiene "tamano_total: 13.50 MB" "inventario.sh muestra el análisis"
[ -s "$T/out4/resumen-inventario.txt" ] && ok "inventario.sh guarda el resumen" || mal "falta resumen-inventario.txt"
if grep -qvE '^(size|lsf) ' "$T/rclone.log"; then mal "inventario.sh llamó a rclone con algo que no es size ni lsf" "$(cat "$T/rclone.log")"; else ok "inventario.sh usa solo «rclone size» y «rclone lsf»"; fi
# Con prefijo, rclone lista rutas relativas: el CSV tiene que llevar la clave completa (la de la base) y el cruce no marcar todo como huérfano.
cat > "$T/bin/rclone" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$T/rclone.log"
case "\$1" in
  size) echo "Total objects: 2 (2)" ;;
  lsf) printf '%s\n' 'uu/rl/f1.jpg;1000;2026-10-01 10:00:00' 'uu/rl/f2.jpg;2000;2026-10-01 10:00:00' ;;
  *) exit 9 ;;
esac
EOF
SAL="$(PATH="$T/bin:$PATH" R2_BUCKET=b R2_PREFIJO=/reportes/ SALIDA="$T/out4p" bash scripts/r2/inventario.sh 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "inventario.sh con R2_PREFIJO sale con 0" || mal "inventario.sh con prefijo salió $cod" "$SAL"
if [ "$(cut -d';' -f1 "$T/out4p/r2-inventario.csv" | tr '\n' ' ')" = "reportes/uu/rl/f1.jpg reportes/uu/rl/f2.jpg " ]; then ok "con R2_PREFIJO el CSV lleva la clave completa"; else mal "R2_PREFIJO: rutas del CSV" "$(cat "$T/out4p/r2-inventario.csv")"; fi
printf '%s\n' 'imagen;vinculada;activa;cdn.test;clave;reportes/uu/rl/f1.jpg' 'imagen;vinculada;activa;cdn.test;clave;reportes/uu/rl/f2.jpg' > "$T/claves-pref2.txt"
SAL="$(R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out4p" bash scripts/r2/reconciliar.sh "$T/out4p/r2-inventario.csv" "$T/claves-pref2.txt" 2>&1)"
tiene "total: 0 (0.0 MB)" "con R2_PREFIJO el cruce no marca objetos como huérfanos"
tiene "filas_sin_objeto: 0" "con R2_PREFIJO el cruce no marca filas sin objeto"
SAL="$(PATH="$T/bin:$PATH" SALIDA="$T/out4" bash scripts/r2/inventario.sh 2>&1)"; cod=$?
[ "$cod" != 0 ] && ok "inventario.sh exige R2_BUCKET" || mal "inventario.sh sin R2_BUCKET no falló" "$SAL"
# Guardas estáticas: ningún script de scripts/r2 puede escribir en el bucket ni llevar un secreto.
if grep -nE 'rclone +(copy|copyto|sync|move|moveto|delete|deletefile|purge|rmdirs|rmdir|mkdir|rcat|mount|touch|cleanup|settier|bisync|serve)' $(ls scripts/r2/*.sh | grep -v limpiar-huerfanos.sh); then mal "un script de scripts/r2 llama a un comando de rclone que escribe"; else ok "ningún script de scripts/r2 llama a un comando de rclone que escriba"; fi
if grep -rniE 'secret_access_key *=|access_key_id *=|service_role *=|eyJ[A-Za-z0-9_-]{20,}|postgres(ql)?://[^ ]*:[^ @]+@' scripts/r2/; then mal "scripts/r2 parece llevar un secreto"; else ok "scripts/r2 no lleva secretos"; fi
if grep -hvE '^\s*--' scripts/r2/sql/*.sql | tr 'A-Z' 'a-z' | grep -E '\b(insert|update|delete|drop|alter|create|truncate|grant|revoke|copy|vacuum|call|execute)\b'; then mal "una consulta de scripts/r2/sql no es de solo lectura"; else ok "las consultas de scripts/r2/sql son de solo lectura (sin DML ni DDL)"; fi

# ---------------------------------------------------------------- consultas.sh y reconciliar.sh con un psql falso (no se imprime la URL)
URL_FALSA='postgresql://usuario:clave-secreta@host.invalido:5432/postgres'
cat > "$T/bin/psql" <<EOF
#!/usr/bin/env bash
{ echo "ARGS: \$*"; echo "PGOPTIONS: \${PGOPTIONS:-}"; echo "PGDATABASE: \${PGDATABASE:-}"; } >> "$T/psql.log"
echo "(consulta simulada)"
EOF
chmod +x "$T/bin/psql"
SAL="$(PATH="$T/bin:$PATH" R2_DB_URL="$URL_FALSA" SALIDA="$T/out5" bash scripts/r2/consultas.sh 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "consultas.sh sale con 0 (psql falso)" || mal "consultas.sh salió $cod" "$SAL"
tiene "== 01 fotos por mes: Fotos por mes" "consultas.sh titula cada consulta"
tiene "== 12 estado de las fotos" "consultas.sh corre hasta la consulta 12"
no_tiene "90 claves db" "consultas.sh no corre la exportación de claves"
if grep -q '^PGOPTIONS: .*default_transaction_read_only=on' "$T/psql.log"; then ok "consultas.sh abre la sesión en solo lectura"; else mal "consultas.sh no fuerza default_transaction_read_only" "$(cat "$T/psql.log")"; fi
if printf '%s' "$SAL" | grep -q 'clave-secreta'; then mal "la cadena de conexión apareció en la salida"; else ok "la cadena de conexión no se imprime"; fi
SAL="$(PATH="$T/bin:$PATH" bash scripts/r2/consultas.sh 2>&1)"; cod=$?
[ "$cod" != 0 ] && ok "consultas.sh exige R2_DB_URL" || mal "consultas.sh sin R2_DB_URL no falló" "$SAL"
: > "$T/psql.log"
PATH="$T/bin:$PATH" R2_DB_URL="$URL_FALSA" R2_AHORA='2026-12-21 12:00:00' SALIDA="$T/out6" bash scripts/r2/reconciliar.sh "$INV2" > "$T/rec.out" 2>&1
if grep -q '^PGOPTIONS: .*default_transaction_read_only=on' "$T/psql.log" && ! grep -q 'clave-secreta' "$T/rec.out"; then ok "reconciliar.sh consulta la base en solo lectura y sin imprimir la URL"; else mal "reconciliar.sh: sesión no de solo lectura o URL impresa" "$(cat "$T/psql.log")"; fi


# ---------------------------------------------------------------- limpieza de huérfanos (limpiar-huerfanos.sh, backend-supabase#26)
# Es el único script de scripts/r2 que puede escribir en el bucket, y solo con «rclone copyto» (respaldo) y «rclone deletefile».
if grep -nE 'rclone +(copy|sync|move|moveto|delete|purge|rmdirs|rmdir|mkdir|rcat|mount|touch|cleanup|settier|bisync|serve)( |$)' scripts/r2/limpiar-huerfanos.sh; then mal "limpiar-huerfanos.sh llama a un comando de rclone que no debería"; else ok "limpiar-huerfanos.sh solo usa copyto y deletefile para escribir"; fi
if [ "$(grep -cE 'rclone +deletefile' scripts/r2/limpiar-huerfanos.sh)" = 1 ] && grep -E 'rclone +deletefile' scripts/r2/limpiar-huerfanos.sh | grep -q 'if rclone deletefile'; then ok "deletefile aparece una sola vez, en el bloque de borrado"; else mal "deletefile se usa fuera del bloque de borrado"; fi
LB="$T/lb"; mkdir -p "$LB/bin" "$LB/bucket"
NOW='2026-12-21 12:00:00'
# ruta;bytes;fecha  (ahora = 21/12 12:00: 7 días = 14/12 12:00; 3 días = 18/12 12:00)
cat > "$LB/inv.csv" <<'EOF'
u1/r1/k1.jpg;11;2026-10-01 10:00:00
u1/r2/huerfano.jpg;12;2026-10-02 10:00:00
u1/r2/reciente.jpg;13;2026-12-20 10:00:00
u1/r2/seis-dias.jpg;14;2026-12-15 12:00:00
u1/r3/vuelo-viejo.jpg;15;2026-12-10 10:00:00
u1/r3/vuelo-2dias.jpg;16;2026-12-19 10:00:00
u1/r3/vuelo-no-listado.jpg;17;2026-12-01 10:00:00
u1/r3/vuelo-listado-reciente.jpg;18;2026-12-20 10:00:00
u1/r3/vinculada.jpg;19;2026-10-03 10:00:00
legacy/viejo.jpg;20;2026-10-04 10:00:00
_papelera/u1/p.jpg;21;2026-10-05 10:00:00
EOF
cat > "$LB/claves.txt" <<'EOF'
imagen;vinculada;activa;cdn.test;clave;u1/r1/k1.jpg
imagen;vinculada;activa;media.gustagua.com;url;legacy/viejo.jpg
subida;firmada;;cdn.test;clave;u1/r3/vuelo-viejo.jpg
subida;firmada;;cdn.test;clave;u1/r3/vuelo-2dias.jpg
subida;firmada;;cdn.test;clave;u1/r3/vuelo-no-listado.jpg
subida;firmada;;cdn.test;clave;u1/r3/vuelo-listado-reciente.jpg
subida;vinculada;;cdn.test;clave;u1/r3/vinculada.jpg
EOF
# lo que la base lista como huérfano a los 3 días (incluye, a propósito, cosas que no pueden entrar al plan: una con fila, una vinculada, una reciente en R2)
printf '%s\n' u1/r3/vuelo-viejo.jpg u1/r3/vuelo-listado-reciente.jpg u1/r1/k1.jpg u1/r3/vinculada.jpg > "$LB/subidas.txt"
esperado_plan="sin-registro;u1/r2/huerfano.jpg;12;2026-10-02 10:00:00
subida-sin-vincular;u1/r3/vuelo-viejo.jpg;15;2026-12-10 10:00:00"
# informe: sin tocar nada
cat > "$LB/bin/rclone" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$LB/rclone-informe.log"; exit 9
EOF
chmod +x "$LB/bin/rclone"
SAL="$(PATH="$LB/bin:$PATH" R2_HOSTS=media.gustagua.com R2_AHORA="$NOW" SALIDA="$LB/o1" bash scripts/r2/limpiar-huerfanos.sh "$LB/inv.csv" "$LB/claves.txt" "$LB/subidas.txt" 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "limpiar-huerfanos.sh (informe) sale con 0" || mal "limpiar-huerfanos.sh salió $cod" "$SAL"
tiene "sin-registro: 1 objetos" "informe: un objeto sin registro"
tiene "subida-sin-vincular: 1 objetos" "informe: una subida sin vincular"
tiene "total: 2 objetos" "informe: el plan tiene 2 objetos"
tiene "MODO INFORME: no se borró nada" "informe: dice que no borró nada"
[ "$(cat "$LB/o1/plan-limpieza.txt")" = "$esperado_plan" ] && ok "sin falsos positivos: el plan solo tiene los 2 huérfanos reales (nada con fila, vinculado, reciente, de menos de 7 días ni de _papelera/)" || mal "plan distinto del esperado" "$(cat "$LB/o1/plan-limpieza.txt")"
[ ! -e "$LB/rclone-informe.log" ] && ok "el informe no llama a rclone" || mal "el informe llamó a rclone" "$(cat "$LB/rclone-informe.log")"
SAL="$(R2_AHORA="$NOW" SALIDA="$LB/o1b" bash scripts/r2/limpiar-huerfanos.sh "$LB/inv.csv" "$LB/claves.txt" 2>&1)"
tiene "AVISO: sin subidas-huerfanas.txt" "sin la lista de subidas avisa que no las considera"
tiene "total: 1 objetos" "sin la lista de subidas solo informa lo sin registro"
SAL="$(R2_DIAS_RECIENTE=3 R2_AHORA="$NOW" SALIDA="$LB/o1" bash scripts/r2/limpiar-huerfanos.sh "$LB/inv.csv" "$LB/claves.txt" 2>&1)"; cod=$?
[ "$cod" = 2 ] && ok "no deja bajar el mínimo de 7 días para lo sin registro" || mal "R2_DIAS_RECIENTE=3 no falló ($cod)" "$SAL"
SAL="$(R2_DIAS_SUBIDAS=2 R2_AHORA="$NOW" SALIDA="$LB/o1" bash scripts/r2/limpiar-huerfanos.sh "$LB/inv.csv" "$LB/claves.txt" 2>&1)"; cod=$?
[ "$cod" = 2 ] && ok "no deja bajar el plazo de 3 días de las subidas" || mal "R2_DIAS_SUBIDAS=2 no falló ($cod)" "$SAL"
SAL="$(SALIDA="$LB/o1" bash scripts/r2/limpiar-huerfanos.sh --borrar 2>&1)"; cod=$?
[ "$cod" = 2 ] && ok "--borrar sin --respaldo no hace nada" || mal "--borrar sin respaldo salió $cod" "$SAL"

# borrado, con un bucket de mentira (carpeta), un rclone que lo opera y un psql que devuelve las listas
rm -rf "$LB/bucket"; mkdir -p "$LB/bucket"
while IFS=';' read -r ruta bytes fecha; do mkdir -p "$LB/bucket/$(dirname "$ruta")"; head -c "$bytes" /dev/zero > "$LB/bucket/$ruta"; done < "$LB/inv.csv"
cat > "$LB/bin/rclone" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$LB/rclone.log"
B="$LB/bucket"
case "\$1" in
  size) echo "Total objects: 11" ;;
  lsf) while IFS=';' read -r r b f; do [ -f "\$B/\$r" ] && echo "\$r;\$b;\$f"; done < "$LB/inv.csv" ;;
  copyto) r="\${2#r2w:bucket-falso/}"; [ -f "\$B/\$r" ] || exit 1
          if [ "\$r" = "\${FALLAR_COPIA:-}" ]; then head -c 3 "\$B/\$r" > "\$3"; else cp "\$B/\$r" "\$3"; fi ;;
  deletefile) r="\${2#r2w:bucket-falso/}"; rm -f "\$B/\$r" ;;
  *) echo "comando no permitido: \$1" >&2; exit 9 ;;
esac
EOF
cat > "$LB/bin/psql" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *90_claves_db*) cat "$LB/claves.txt" ;;
  *91_subidas_huerfanas*) echo "ARGS: \$*" >> "$LB/psql91.log"; cat "$LB/subidas.txt" ;;
esac
EOF
chmod +x "$LB/bin/rclone" "$LB/bin/psql"
borrar() { PATH="$LB/bin:$PATH" R2_REMOTO=r2w R2_BUCKET=bucket-falso R2_DB_URL=postgresql://x@h/db R2_HOSTS=media.gustagua.com R2_AHORA="$NOW" SALIDA="$LB/o2" "$@" bash scripts/r2/limpiar-huerfanos.sh --borrar --respaldo "$LB/respaldo" 2>&1; }
existe() { [ -f "$LB/bucket/$1" ]; }
SAL="$(borrar env)"; cod=$?
[ "$cod" = 4 ] && ok "--borrar sin R2_CONFIRMO_BORRAR muestra el plan y no borra" || mal "sin confirmación salió $cod" "$SAL"
tiene "total: 2 objetos" "--borrar muestra el plan antes de pedir la confirmación"
SAL="$(borrar env R2_CONFIRMO_BORRAR=5)"; cod=$?
[ "$cod" = 4 ] && ok "una confirmación que no coincide con el plan no borra" || mal "confirmación errónea salió $cod" "$SAL"
SAL="$(borrar env R2_CONFIRMO_BORRAR=2 R2_BORRAR_TOPE=1)"; cod=$?
[ "$cod" = 3 ] && ok "un plan mayor que el tope no borra nada" || mal "tope: salió $cod" "$SAL"
if existe u1/r2/huerfano.jpg && existe u1/r3/vuelo-viejo.jpg; then ok "hasta acá no se borró nada del bucket"; else mal "se borró algo sin autorización completa"; fi
grep -q 'dias=3' "$LB/psql91.log" && ok "la limpieza pide a la base las subidas huérfanas con el plazo de 3 días" || mal "la consulta 91 no recibió dias=3" "$(cat "$LB/psql91.log" 2>/dev/null)"
SAL="$(borrar env R2_CONFIRMO_BORRAR=2 FALLAR_COPIA=u1/r3/vuelo-viejo.jpg)"; cod=$?
[ "$cod" = 0 ] && ok "--borrar con confirmación sale con 0 (un respaldo falla a propósito)" || mal "--borrar salió $cod" "$SAL"
if ! existe u1/r2/huerfano.jpg; then ok "borra el huérfano sin registro"; else mal "el huérfano sin registro sigue en el bucket"; fi
if existe u1/r3/vuelo-viejo.jpg; then ok "si el respaldo falla (tamaño distinto), no borra ese objeto"; else mal "borró un objeto sin respaldo verificado"; fi
for k in u1/r1/k1.jpg u1/r2/reciente.jpg u1/r2/seis-dias.jpg u1/r3/vuelo-2dias.jpg u1/r3/vuelo-no-listado.jpg u1/r3/vuelo-listado-reciente.jpg u1/r3/vinculada.jpg legacy/viejo.jpg _papelera/u1/p.jpg; do
  if existe "$k"; then ok "no toca $k"; else mal "borró $k, que no es huérfano"; fi
done
[ "$(wc -c < "$LB/respaldo/u1/r2/huerfano.jpg")" = 12 ] && ok "el respaldo del borrado tiene el objeto completo" || mal "falta el respaldo del huérfano"
[ ! -e "$LB/respaldo/u1/r3/vuelo-viejo.jpg" ] && ok "un respaldo incompleto se descarta" || mal "quedó un respaldo incompleto"
LOGB="$LB/o2/limpieza-huerfanos.log"
if grep -q ';borrado;sin-registro;u1/r2/huerfano.jpg;12;2026-10-02 10:00:00$' "$LOGB" && grep -q ';omitido-respaldo-fallido;subida-sin-vincular;u1/r3/vuelo-viejo.jpg;15;' "$LOGB"; then ok "registra lo borrado y lo omitido"; else mal "registro de la limpieza" "$(cat "$LOGB" 2>/dev/null)"; fi
SAL="$(borrar env R2_CONFIRMO_BORRAR=1)"; cod=$?
[ "$cod" = 0 ] && ok "segunda corrida (sin el fallo): borra el que faltaba" || mal "segunda corrida salió $cod" "$SAL"
if ! existe u1/r3/vuelo-viejo.jpg; then ok "la segunda corrida retoma lo que quedó"; else mal "vuelo-viejo.jpg sigue en el bucket"; fi
SAL="$(borrar env R2_CONFIRMO_BORRAR=0)"; cod=$?
if [ "$cod" = 0 ]; then tiene "nada para borrar" "tercera corrida: ya no hay nada para borrar"; else mal "tercera corrida salió $cod" "$SAL"; fi
if grep -E '^(copyto|deletefile) ' "$LB/rclone.log" | grep -vE '^(copyto|deletefile) r2w:bucket-falso/' >/dev/null; then mal "limpiar-huerfanos.sh tocó algo fuera del bucket indicado"; else ok "solo escribe en el bucket indicado"; fi
if grep -vE '^(size|lsf|copyto|deletefile) ' "$LB/rclone.log"; then mal "limpiar-huerfanos.sh llamó a un comando de rclone inesperado"; else ok "usa solo size, lsf, copyto y deletefile"; fi

# URLs viejas (GMG): con %20, con ?query y con prefijo se cruzan igual que la clave; si no coinciden, el informe avisa y --borrar se niega.
cat > "$LB/inv.csv" <<'EOT'
legacy/foto 1.jpg;10;2026-10-01 10:00:00
legacy/foto2.jpg;11;2026-10-01 10:00:00
fotos/u1/k.jpg;12;2026-10-01 10:00:00
fotos/u1/huerfano.jpg;13;2026-10-02 10:00:00
EOT
cat > "$LB/claves.txt" <<'EOT'
imagen;vinculada;activa;media.gustagua.com;url;legacy/foto%201.jpg
imagen;vinculada;activa;media.gustagua.com;url;legacy/foto2.jpg?v=3#x
imagen;vinculada;activa;media.gustagua.com;url;pub/fotos/u1/k.jpg
EOT
: > "$LB/subidas.txt"
rm -rf "$LB/bucket"; mkdir -p "$LB/bucket"
while IFS=';' read -r ruta bytes fecha; do mkdir -p "$LB/bucket/$(dirname "$ruta")"; head -c "$bytes" /dev/zero > "$LB/bucket/$ruta"; done < "$LB/inv.csv"
SAL="$(R2_HOSTS=media.gustagua.com R2_PREFIJO_URL=pub R2_AHORA="$NOW" SALIDA="$LB/o3" bash scripts/r2/limpiar-huerfanos.sh "$LB/inv.csv" "$LB/claves.txt" "$LB/subidas.txt" 2>&1)"
[ "$(cat "$LB/o3/plan-limpieza.txt")" = "sin-registro;fotos/u1/huerfano.jpg;13;2026-10-02 10:00:00" ] && ok "URLs con %20, ?query y prefijo (R2_PREFIJO_URL) coinciden con su objeto: no entran al plan" || mal "plan con URLs viejas" "$(cat "$LB/o3/plan-limpieza.txt")"
tiene "filas_con_url_sin_objeto: 0" "URLs viejas: todas encuentran su objeto"
no_tiene "AVISO: el cruce por URL no es confiable" "URLs viejas bien cruzadas: sin aviso"
SAL="$(R2_HOSTS=media.gustagua.com R2_AHORA="$NOW" SALIDA="$LB/o4" bash scripts/r2/limpiar-huerfanos.sh "$LB/inv.csv" "$LB/claves.txt" "$LB/subidas.txt" 2>&1)"
tiene "filas_con_url_sin_objeto: 1" "URL con prefijo sin R2_PREFIJO_URL: cuenta la fila que no encuentra su objeto"
tiene "AVISO: el cruce por URL no es confiable" "URL que no coincide: el informe avisa"
SAL="$(borrar env R2_CONFIRMO_BORRAR=2 R2_HOSTS=media.gustagua.com SALIDA="$LB/o5")"; cod=$?
[ "$cod" = 5 ] && ok "--borrar con una URL que no coincide con su objeto no borra nada" || mal "--borrar con URL dudosa salió $cod" "$SAL"
SAL="$(borrar env R2_CONFIRMO_BORRAR=2 R2_HOSTS= SALIDA="$LB/o6")"; cod=$?
[ "$cod" = 5 ] && ok "--borrar con fotos de solo URL y sin R2_HOSTS no borra nada" || mal "--borrar sin R2_HOSTS salió $cod" "$SAL"
if existe fotos/u1/k.jpg && existe "legacy/foto 1.jpg" && existe legacy/foto2.jpg && existe fotos/u1/huerfano.jpg; then ok "ningún objeto se borró con el cruce dudoso"; else mal "se borró algo con el cruce dudoso"; fi

# ---------------------------------------------------------------- backfill de bytes (backfill-bytes.sh, backend-supabase#67)
# Solo lee el inventario: ni rclone ni nada que escriba en el bucket. En la base solo hace un UPDATE acotado, y solo con --aplicar.
if grep -nE 'rclone|DELETE|INSERT +INTO|TRUNCATE|DROP ' scripts/r2/backfill-bytes.sh | grep -vE '^[0-9]+:#'; then mal "backfill-bytes.sh usa rclone o una escritura que no debería"; else ok "backfill-bytes.sh no usa rclone ni borra ni inserta"; fi
BB="$T/bb"; mkdir -p "$BB/bin"
cat > "$BB/inv.csv" <<'EOF'
u1/r1/a.jpg;1000;2026-10-01 10:00:00
u1/r1/b.jpg;2000;2026-10-01 10:00:00
u1/r1/c.jpg;3000;2026-10-01 10:00:00
u1/r1/d.jpg;4000;2026-10-01 10:00:00
legacy/foto 1.jpg;5000;2026-10-01 10:00:00
u1/r9/huerfano.jpg;6000;2026-10-02 10:00:00
_papelera/x.jpg;7000;2026-10-02 10:00:00
EOF
# id;bytes_original;bytes_actual;estado_archivo;host;via;ruta
cat > "$BB/fotos.txt" <<'EOF'
1;;;activa;cdn.test;clave;u1/r1/a.jpg
2;2000;2000;activa;cdn.test;clave;u1/r1/b.jpg
3;2999;;activa;cdn.test;clave;u1/r1/c.jpg
4;4000;;activa;cdn.test;clave;u1/r1/d.jpg
5;;;activa;media.gustagua.com;url;legacy/foto%201.jpg?v=2
6;;;activa;cdn.test;clave;u1/r8/falta.jpg
7;;;activa;viejo.example.com;url;otra/ruta.jpg
8;;;recomprimida;cdn.test;clave;u1/r1/a.jpg
EOF
SAL="$(R2_HOSTS=media.gustagua.com SALIDA="$BB/o1" bash scripts/r2/backfill-bytes.sh "$BB/inv.csv" "$BB/fotos.txt" 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "backfill-bytes.sh (dry-run) sale con 0" || mal "backfill-bytes.sh salió $cod" "$SAL"
tiene "inventario: 7 objetos (28000 bytes)" "backfill: total del inventario"
tiene "con fila de foto activa: 5 objetos (15000 bytes)" "backfill: objetos con fila"
tiene "sin fila de foto activa (huérfanos, _papelera/, otras): 2 objetos (13000 bytes)" "backfill: objetos sin fila (con el total, suman el inventario)"
tiene "fotos_vinculadas_activas: 7" "backfill: fotos activas (la recomprimida no entra)"
tiene "a completar: 3 (10000 bytes)" "backfill: a completar (incluye la URL con %20 y ?query)"
tiene "ya cargadas (nada que hacer): 1" "backfill: ya cargada"
tiene "no se tocan, ver backfill-distintos.txt): 1" "backfill: bytes distintos del inventario no se pisan"
tiene "sin objeto en el inventario (no se tocan, ver backfill-sin-objeto.txt): 1" "backfill: foto sin objeto"
tiene "con URL de otro host (no se cruzan): 1" "backfill: URL de otro host"
tiene "fotos_recomprimidas (no se tocan): 1" "backfill: la recomprimida no se toca"
tiene "bytes_original que sumaría la base tras el backfill: 14999" "backfill: control esperado"
tiene "MODO DRY-RUN: no se escribió nada" "backfill: por defecto es dry-run"
[ "$(cat "$BB/o1/plan-backfill-bytes.txt")" = "$(printf '1;1000\n4;4000\n5;5000')" ] && ok "backfill: el plan completa solo lo que falta" || mal "plan del backfill" "$(cat "$BB/o1/plan-backfill-bytes.txt")"
[ "$(cat "$BB/o1/backfill-distintos.txt")" = "3;2999;;3000" ] && ok "backfill: lista la foto con bytes distintos" || mal "backfill-distintos.txt" "$(cat "$BB/o1/backfill-distintos.txt")"
SAL="$(SALIDA="$BB/o1b" bash scripts/r2/backfill-bytes.sh "$BB/inv.csv" "$BB/fotos.txt" 2>&1)"
tiene "AVISO: R2_HOSTS sin definir" "backfill: sin R2_HOSTS avisa"
tiene "a completar: 2 (5000 bytes)" "backfill: sin R2_HOSTS no cruza las fotos que solo tienen URL"
# segunda corrida: la base ya tiene lo que el plan cargó
cat > "$BB/fotos2.txt" <<'EOF'
1;1000;1000;activa;cdn.test;clave;u1/r1/a.jpg
2;2000;2000;activa;cdn.test;clave;u1/r1/b.jpg
3;2999;;activa;cdn.test;clave;u1/r1/c.jpg
4;4000;4000;activa;cdn.test;clave;u1/r1/d.jpg
5;5000;5000;activa;media.gustagua.com;url;legacy/foto%201.jpg?v=2
6;;;activa;cdn.test;clave;u1/r8/falta.jpg
7;;;activa;viejo.example.com;url;otra/ruta.jpg
8;;;recomprimida;cdn.test;clave;u1/r1/a.jpg
EOF
SAL="$(R2_HOSTS=media.gustagua.com SALIDA="$BB/o2" bash scripts/r2/backfill-bytes.sh "$BB/inv.csv" "$BB/fotos2.txt" 2>&1)"
tiene "a completar: 0 (0 bytes)" "backfill: la segunda corrida no tiene nada que completar"
tiene "ya cargadas (nada que hacer): 4" "backfill: la segunda corrida ve todo cargado"
tiene "bytes_original que sumaría la base tras el backfill: 14999" "backfill: el control esperado no cambia en la segunda corrida"
[ ! -s "$BB/o2/plan-backfill-bytes.txt" ] && ok "backfill: el plan de la segunda corrida está vacío" || mal "plan de la segunda corrida" "$(cat "$BB/o2/plan-backfill-bytes.txt")"
# formato del SQL Editor (encabezado y comillas) e inventario vacío
{ echo linea; sed 's/^\(.*\)$/"\1"/' "$BB/fotos.txt"; } > "$BB/fotos-csv.txt"
SAL="$(R2_HOSTS=media.gustagua.com SALIDA="$BB/o3" bash scripts/r2/backfill-bytes.sh "$BB/inv.csv" "$BB/fotos-csv.txt" 2>&1)"
tiene "a completar: 3 (10000 bytes)" "backfill: acepta el CSV exportado del SQL Editor"
: > "$BB/vacio.csv"
SAL="$(SALIDA="$BB/o3" bash scripts/r2/backfill-bytes.sh "$BB/vacio.csv" "$BB/fotos.txt" 2>&1)"; cod=$?
[ "$cod" = 0 ] && tiene "a completar: 0 (0 bytes)" "backfill: con el inventario vacío no completa nada" || mal "inventario vacío salió $cod" "$SAL"
SAL="$(bash scripts/r2/backfill-bytes.sh --nada "$BB/inv.csv" "$BB/fotos.txt" 2>&1)"; cod=$?
[ "$cod" = 2 ] && ok "backfill: una opción desconocida falla" || mal "opción desconocida salió $cod" "$SAL"
SAL="$(SALIDA="$BB/o3" bash scripts/r2/backfill-bytes.sh --aplicar "$BB/inv.csv" "$BB/fotos.txt" 2>&1)"; cod=$?
[ "$cod" != 0 ] && ok "backfill: --aplicar exige R2_DB_URL" || mal "--aplicar sin R2_DB_URL no falló" "$SAL"
# con un psql falso: las lecturas van en solo lectura, la escritura es una transacción acotada y la URL no se imprime
cat > "$BB/bin/psql" <<EOF
#!/usr/bin/env bash
f=""; prev=""; for a in "\$@"; do [ "\$prev" = -f ] && f="\$a"; prev="\$a"; done
case "\$f" in
  *92_bytes_de_las_fotos*) echo "LECTURA PGOPTIONS=\${PGOPTIONS:-}" >> "$BB/psql.log"; cat "$BB/fotos.txt" ;;
  *) if [ -n "\$f" ] && grep -q plan_bytes "\$f"; then echo "ESCRITURA PGOPTIONS=\${PGOPTIONS:-}" >> "$BB/psql.log"; cp "\$f" "$BB/aplicar.sql"; echo 3
     else echo "LECTURA PGOPTIONS=\${PGOPTIONS:-}" >> "$BB/psql.log"; echo "\${BB_AHORA:-14999}"; fi ;;
esac
EOF
chmod +x "$BB/bin/psql"
bb() { PATH="$BB/bin:$PATH" R2_DB_URL="$URL_FALSA" R2_HOSTS=media.gustagua.com SALIDA="$BB/o4" "$@" bash scripts/r2/backfill-bytes.sh "$BB/inv.csv" 2>&1; }
: > "$BB/psql.log"
SAL="$(bb env)"; cod=$?
[ "$cod" = 0 ] && ok "backfill: el dry-run con base (psql falso) sale con 0" || mal "dry-run con base salió $cod" "$SAL"
if grep -q '^LECTURA PGOPTIONS=.*default_transaction_read_only=on' "$BB/psql.log" && ! grep -q ESCRITURA "$BB/psql.log"; then ok "backfill: el dry-run lee la base en solo lectura y no escribe"; else mal "backfill: el dry-run no fue de solo lectura" "$(cat "$BB/psql.log")"; fi
: > "$BB/psql.log"
SAL="$(PATH="$BB/bin:$PATH" R2_DB_URL="$URL_FALSA" R2_HOSTS=media.gustagua.com SALIDA="$BB/o4" bash scripts/r2/backfill-bytes.sh --aplicar "$BB/inv.csv" 2>&1)"; cod=$?
[ "$cod" = 0 ] && ok "backfill: --aplicar sale con 0 cuando el control coincide" || mal "--aplicar salió $cod" "$SAL"
tiene "filas completadas: 3 (de 3 en el plan)" "backfill: informa cuántas filas completó"
tiene "el control coincide." "backfill: el control de la base coincide con el inventario"
if printf '%s' "$SAL" | grep -q 'clave-secreta'; then mal "backfill: la cadena de conexión apareció en la salida"; else ok "backfill: la cadena de conexión no se imprime"; fi
if grep -q '^ESCRITURA PGOPTIONS=$' "$BB/psql.log"; then ok "backfill: la escritura va en una sesión que no es de solo lectura"; else mal "backfill: sesión de escritura" "$(cat "$BB/psql.log")"; fi
if grep -q '^BEGIN;' "$BB/aplicar.sql" && grep -q '^COMMIT;' "$BB/aplicar.sql" && grep -qx '1;1000' "$BB/aplicar.sql" && grep -q 'bytes_original IS NULL OR ri.bytes_actual IS NULL' "$BB/aplicar.sql" && grep -q "estado_archivo = 'activa'" "$BB/aplicar.sql"; then ok "backfill: una transacción, con el plan y solo sobre lo que sigue sin cargar"; else mal "backfill: SQL de la carga" "$(cat "$BB/aplicar.sql")"; fi
SAL="$(PATH="$BB/bin:$PATH" BB_AHORA=123 R2_DB_URL="$URL_FALSA" R2_HOSTS=media.gustagua.com SALIDA="$BB/o4" bash scripts/r2/backfill-bytes.sh --aplicar "$BB/inv.csv" 2>&1)"; cod=$?
[ "$cod" = 1 ] && tiene "EL CONTROL NO COINCIDE" "backfill: si el control no coincide, falla" || mal "control distinto salió $cod" "$SAL"

# ---------------------------------------------------------------- consultas SQL contra la base del check (datos sintéticos, ROLLBACK)
if ! command -v psql >/dev/null 2>&1 || ! psql -X -qAt -c 'select 1' >/dev/null 2>&1; then
  echo "# sin base alcanzable: se omiten las pruebas de las consultas SQL"
else
  U1='00000000-0000-0000-0000-0000000098f1'
  Q="$T/q.sql"
  {
    cat <<'SQL'
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000098f1');
INSERT INTO worker.profiles (id, nombre) VALUES ('00000000-0000-0000-0000-0000000098f1', 'PileteroR2');
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-0000000098f1', 'Cuenta R2');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9801, '10000000-0000-0000-0000-0000000098f1', 'Pisc 9801'), (9802, '10000000-0000-0000-0000-0000000098f1', 'Pisc 9802');
-- r1 y r2: misma semana (lunes 23/03/2020) de la piscina 9801; r3: otra semana en la 9802; r4: reciente (para «últimos 30 días»).
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado, observaciones, realizado_en, created_at) OVERRIDING SYSTEM VALUE VALUES
  (8801, 9801, '00000000-0000-0000-0000-0000000098f1', 'bueno', NULL, '2020-03-23 12:00-03', '2020-03-23 13:00-03'),
  (8802, 9801, '00000000-0000-0000-0000-0000000098f1', 'malo',  'x',  '2020-03-25 12:00-03', '2020-03-25 13:00-03'),
  (8803, 9802, '00000000-0000-0000-0000-0000000098f1', 'bueno', NULL, '2020-03-30 10:00-03', '2020-04-01 10:00-03'),
  (8804, 9802, '00000000-0000-0000-0000-0000000098f1', 'bueno', NULL, now() - interval '2 days', now() - interval '2 days' + interval '3 hours');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, bytes_original, bytes_actual, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7801, 8801, 'https://media.test/a/1.jpg', 1000, 1000, '2026-10-15 12:00-03'),
  (7802, 8801, 'https://media.test/a/2.jpg', 2500, 2500, '2026-10-15 12:00-03'),
  (7803, 8802, 'https://old.test/z.jpg',     NULL, NULL, '2026-11-30 22:00-03');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, clave, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7805, 8803, 'https://media.test/u1/rl/1_b.jpg', 'u1/rl/1_b.jpg', '2026-11-30 22:00-03');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, estado_foto, foto_id, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7804, 8803, NULL, 'pendiente', '00000000-0000-4000-8000-0000000098f4', '2026-11-30 22:00-03');
INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, reporte_local_id, clave, url, tipo, bytes_declarados, estado) VALUES
  ('00000000-0000-0000-0000-0000000098f1', '00000000-0000-4000-8000-0000000098f9', 'rl', 'u1/rl/1_a.jpg', 'https://media.test/u1/rl/1_a.jpg', 'image/jpeg', 1000, 'firmada');
INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, reporte_local_id, clave, url, tipo, bytes_declarados, estado, creada_en) VALUES
  ('00000000-0000-0000-0000-0000000098f1', '00000000-0000-4000-8000-0000000098fa', 'rl-vieja', 'u1/rl-vieja/1.jpg', 'https://media.test/u1/rl-vieja/1.jpg', 'image/jpeg', 1000, 'firmada', now() - interval '5 days'),
  ('00000000-0000-0000-0000-0000000098f1', '00000000-0000-4000-8000-0000000098fb', 'rl-2d', 'u1/rl-2d/1.jpg', 'https://media.test/u1/rl-2d/1.jpg', 'image/jpeg', 1000, 'firmada', now() - interval '2 days'),
  ('00000000-0000-0000-0000-0000000098f1', '00000000-0000-4000-8000-0000000098fc', 'rl-vinc', 'u1/rl-vinc/1.jpg', 'https://media.test/u1/rl-vinc/1.jpg', 'image/jpeg', 1000, 'vinculada', now() - interval '9 days');
SET TRANSACTION READ ONLY;
\set dias 3
SQL
    for f in scripts/r2/sql/*.sql; do echo "\\echo @@$(basename "$f" .sql | cut -d_ -f1)"; echo "\\i $f"; done
    echo 'ROLLBACK;'
  } > "$Q"
  OUT="$T/q.out"
  if psql -X -qAt -v ON_ERROR_STOP=1 -f "$Q" > "$OUT" 2> "$T/q.err"; then ok "las 17 consultas corren en una transacción de solo lectura"; else mal "las consultas fallaron" "$(cat "$T/q.err")"; fi
  sec() { awk -v m="@@$1" '$0 == m { f = 1; next } /^@@/ { f = 0 } f' "$OUT"; }
  # igual "<sección>" "<esperado, líneas separadas por \n>" "<descripción>"
  igual() { local real; real="$(sec "$1")"; if [ "$real" = "$(printf '%b' "$2")" ]; then ok "$3"; else mal "$3" "esperado: $(printf '%b' "$2")"$'\n'"real: $real"; fi; }
  igual 01 '2026-10|2\n2026-11|3' "01: fotos por mes (con el mes en hora de Argentina)"
  igual 02 '1|1\n2|2' "02: fotos por reporte"
  igual 03 'resumen||2|2.5|2.5|2.9|3\ntop|9801|||||3\ntop|9802|||||2' "03: fotos por piscina (resumen y top)"
  igual 04 '4|4|1.00' "04: reportes por día y piletero"
  igual 05 '1' "05: pileteros activos en 30 días"
  igual 06 'media.test|3|1\n(sin url)|1|0\nold.test|1|0' "06: host de las URLs"
  igual 07 'bueno|3|4\nmalo|1|1' "07: estado de los reportes con fotos"
  igual 08 '2|1.33' "08: piscinas y visitas por semana"
  igual 09 '5|2' "09: fotos del histórico (más de 90 días y semanas-piscina)"
  igual 10 'bueno|3\nmalo|1' "10: estado de la piscina por reporte"
  r11="$(sec 11)"
  if printf '%s' "$r11" | grep -qE '^02:00:00\|.*\|2 days\|0$'; then ok "11: retraso de sincronización"; else mal "11: retraso de sincronización" "$r11"; fi
  igual 12 'pendiente|activa|1|0|0|0\nvinculada|activa|4|2|3500|3500' "12: estado de las fotos (con los bytes registrados)"
  igual 13 '2026-10|2|2|0|3500|3500\n2026-11|2|0|2|0|0\nTOTAL|4|2|2|3500|3500' "13: control de bytes por mes (las pendientes no cuentan; el total al final)"
  r92="$(sec 92 | sort)"
  esp92="$(printf '%s\n' '7801;1000;1000;activa;media.test;url;a/1.jpg' '7802;2500;2500;activa;media.test;url;a/2.jpg' '7803;;;activa;old.test;url;z.jpg' '7805;;;activa;media.test;clave;u1/rl/1_b.jpg' | sort)"
  if [ "$r92" = "$esp92" ]; then ok "92: fotos vinculadas con su ruta y los bytes registrados (sin las pendientes)"; else mal "92: fotos con bytes" "esperado: $esp92"$'\n'"real: $r92"; fi
  igual 91 'u1/rl-vieja/1.jpg' "91: claves de las subidas sin vincular pasado el plazo de 3 días (no la de 2 días ni la vinculada)"
  r90="$(sec 90 | sort)"
  esp90="$(printf '%s\n' 'imagen;vinculada;activa;media.test;clave;u1/rl/1_b.jpg' 'imagen;vinculada;activa;media.test;url;a/1.jpg' 'imagen;vinculada;activa;media.test;url;a/2.jpg' 'imagen;vinculada;activa;old.test;url;z.jpg' 'subida;firmada;;media.test;clave;u1/rl/1_a.jpg' 'subida;firmada;;media.test;clave;u1/rl-vieja/1.jpg' 'subida;firmada;;media.test;clave;u1/rl-2d/1.jpg' 'subida;vinculada;;media.test;clave;u1/rl-vinc/1.jpg')"
  if [ "$r90" = "$(printf '%s\n' "$esp90" | grep -v '^$' | sort)" ]; then ok "90: claves de la base para el cruce (clave o ruta de la URL; sin las pendientes)"; else mal "90: claves de la base" "esperado: $esp90"$'\n'"real: $r90"; fi
  # lo que la consulta 90 produce es lo que reconciliar.sh sabe leer
  sec 90 > "$T/claves-sql.txt"
  SAL="$(SALIDA="$T/out7" R2_HOSTS=media.test bash scripts/r2/reconciliar.sh "$INV2" "$T/claves-sql.txt" 2>&1)"
  tiene "filas_en_la_base (reporte_imagenes): 4" "reconciliar.sh lee la salida de la consulta 90"
  # consultas.sh y reconciliar.sh contra la base real: la cadena de conexión sale de R2_DB_URL
  URL_REAL="postgresql://${PGUSER:-postgres}:${PGPASSWORD:-postgres}@${PGHOST:-localhost}:${PGPORT:-5432}/${PGDATABASE:-postgres}?sslmode=disable"
  SAL="$(R2_DB_URL="$URL_REAL" SALIDA="$T/out8" bash scripts/r2/consultas.sh 2>&1)"; cod=$?
  [ "$cod" = 0 ] && tiene "== 12 estado de las fotos" "consultas.sh corre contra la base con R2_DB_URL" || mal "consultas.sh contra la base salió $cod" "$SAL"
  SAL="$(R2_DB_URL="$URL_REAL" SALIDA="$T/out8" bash scripts/r2/reconciliar.sh "$INV2" 2>&1)"; cod=$?
  [ "$cod" = 0 ] && tiene "filas_en_la_base (reporte_imagenes)" "reconciliar.sh consulta la base con R2_DB_URL" || mal "reconciliar.sh contra la base salió $cod" "$SAL"

  # backfill-bytes.sh --aplicar contra la base real (backend-supabase#67): datos de prueba CONFIRMADOS que se borran al terminar.
  limpiar_bf() {
    psql -X -q -v ON_ERROR_STOP=1 > /dev/null 2>&1 <<'SQL'
DELETE FROM pileteria.reporte_imagenes WHERE id BETWEEN 7901 AND 7909;
DELETE FROM pileteria.reportes WHERE id = 8901;
DELETE FROM pileteria.piscinas WHERE id = 9901;
DELETE FROM clients.cuentas WHERE id = '10000000-0000-0000-0000-0000000099f1';
DELETE FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000099f1';
DELETE FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000099f1';
SQL
  }
  limpiar_bf
  if psql -X -q -v ON_ERROR_STOP=1 > "$T/bf-fix.out" 2>&1 <<'SQL'
INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000099f1');
INSERT INTO worker.profiles (id, nombre) VALUES ('00000000-0000-0000-0000-0000000099f1', 'PileteroBF');
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-0000000099f1', 'Cuenta BF');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES (9901, '10000000-0000-0000-0000-0000000099f1', 'Pisc 9901');
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado, observaciones, realizado_en, created_at) OVERRIDING SYSTEM VALUE VALUES
  (8901, 9901, '00000000-0000-0000-0000-0000000099f1', 'bueno', NULL, '2026-10-01 12:00-03', '2026-10-01 13:00-03');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, clave, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7901, 8901, 'https://media.test/bf/a.jpg', 'bf/a.jpg', '2026-10-01 13:00-03'),
  (7902, 8901, 'https://media.test/bf/b.jpg', 'bf/b.jpg', '2026-10-01 13:00-03'),
  (7903, 8901, 'https://media.test/bf/c.jpg', 'bf/c.jpg', '2026-10-01 13:00-03'),
  (7904, 8901, 'https://media.test/bf/sin-objeto.jpg', 'bf/sin-objeto.jpg', '2026-10-01 13:00-03');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, clave, bytes_original, bytes_actual, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7905, 8901, 'https://media.test/bf/ya.jpg', 'bf/ya.jpg', 5000, 5000, '2026-10-01 13:00-03');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, clave, estado_archivo, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7906, 8901, 'https://media.test/bf/recomprimida.jpg', 'bf/recomprimida.jpg', 'recomprimida', '2026-10-01 13:00-03');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, estado_foto, foto_id, created_at) OVERRIDING SYSTEM VALUE VALUES
  (7907, 8901, NULL, 'pendiente', '00000000-0000-4000-8000-0000000099f7', '2026-10-01 13:00-03');
SQL
  then
    cat > "$BB/inv-real.csv" <<'EOF'
bf/a.jpg;1111;2026-10-01 10:00:00
bf/b.jpg;2222;2026-10-01 10:00:00
bf/c.jpg;3333;2026-10-01 10:00:00
bf/ya.jpg;5000;2026-10-01 10:00:00
bf/recomprimida.jpg;40;2026-10-01 10:00:00
bf/pendiente.jpg;50;2026-10-01 10:00:00
EOF
    # una de las fotos ya tiene un valor a medias: el backfill no lo pisa
    psql -X -q -c "UPDATE pileteria.reporte_imagenes SET bytes_original = 3333 WHERE id = 7903" > /dev/null
    bfr() { R2_DB_URL="$URL_REAL" SALIDA="$BB/o5" bash scripts/r2/backfill-bytes.sh "$@" "$BB/inv-real.csv" 2>&1; }
    q() { psql -X -qAt -c "$1"; }
    SAL="$(bfr)"; cod=$?
    [ "$cod" = 0 ] && tiene "a completar: 3 (6666 bytes)" "backfill con la base real: el dry-run arma el plan (a, b y la mitad de c)" || mal "backfill dry-run con la base salió $cod" "$SAL"
    [ "$(q "SELECT count(bytes_original) FROM pileteria.reporte_imagenes WHERE id BETWEEN 7901 AND 7907")" = 2 ] && ok "backfill con la base real: el dry-run no escribe" || mal "el dry-run escribió en la base"
    SAL="$(bfr --aplicar)"; cod=$?
    [ "$cod" = 0 ] && tiene "filas completadas: 3 (de 3 en el plan)" "backfill con la base real: --aplicar completa las filas" || mal "backfill --aplicar con la base salió $cod" "$SAL"
    tiene "el control coincide." "backfill con la base real: el control de la base coincide"
    [ "$(q "SELECT id || ':' || COALESCE(bytes_original::text, '-') || ':' || COALESCE(bytes_actual::text, '-') FROM pileteria.reporte_imagenes WHERE id BETWEEN 7901 AND 7907 ORDER BY id" | tr '\n' ' ')" = "7901:1111:1111 7902:2222:2222 7903:3333:3333 7904:-:- 7905:5000:5000 7906:-:- 7907:-:- " ] && ok "backfill con la base real: carga original y actual; no toca la foto sin objeto, la recomprimida ni la pendiente" || mal "bytes tras el backfill" "$(q "SELECT id, bytes_original, bytes_actual FROM pileteria.reporte_imagenes WHERE id BETWEEN 7901 AND 7907 ORDER BY id")"
    SAL="$(bfr --aplicar)"; cod=$?
    [ "$cod" = 0 ] && tiene "nada para cargar" "backfill con la base real: la segunda corrida no cambia nada" || mal "segunda corrida con la base salió $cod" "$SAL"
    [ "$(q "SELECT count(*) FROM pileteria.reporte_imagenes WHERE id BETWEEN 7901 AND 7907 AND bytes_original IS NOT NULL")" = 4 ] && ok "backfill con la base real: tras la segunda corrida siguen las mismas 4 filas cargadas" || mal "la segunda corrida cambió filas"
    # el control de la consulta 13 (fila TOTAL) suma lo mismo que el script
    TOT="$(psql -X -qAt -f scripts/r2/sql/13_control_bytes_por_mes.sql | grep '^TOTAL|' | cut -d'|' -f5)"
    ESP="$(q "SELECT COALESCE(sum(bytes_original), 0) FROM pileteria.reporte_imagenes WHERE estado_foto = 'vinculada'")"
    [ "$TOT" = "$ESP" ] && ok "la consulta de control (fila TOTAL) suma los bytes cargados" || mal "consulta 13: TOTAL=$TOT, suma=$ESP"
  else
    mal "no se pudieron cargar los datos de prueba del backfill" "$(cat "$T/bf-fix.out")"
  fi
  limpiar_bf
fi

# ---------------------------------------------------------------- regla de lifecycle de la papelera (wrangler falso, sin red ni credenciales)
LC="$T/lifecycle"; mkdir -p "$LC"
cat > "$LC/wrangler" <<WRANGLER_FALSO
#!/usr/bin/env bash
# wrangler falso: guarda las reglas en un archivo y anota cada llamada
echo "\$*" >> "$LC/llamadas.log"
[ -z "\${LC_FALLA:-}" ] || { echo "no autenticado" >&2; exit 1; }
case "\$1 \$2 \$3" in
  "r2 bucket lifecycle")
    case "\$4" in
      list) cat "$LC/reglas.txt" ;;
      add) echo "name: \$7 prefix: \$9 expire-days: \${11}" >> "$LC/reglas.txt" ;;
      *) echo "subcomando no esperado: \$4" >&2; exit 9 ;;
    esac ;;
  *) echo "comando no esperado: \$*" >&2; exit 9 ;;
esac
WRANGLER_FALSO
chmod +x "$LC/wrangler"
lc() { WRANGLER="$LC/wrangler" R2_BUCKET=fotos-prueba bash scripts/r2/lifecycle-papelera.sh "$@" 2>&1; }
echo "name: otra-regla prefix: temporal/ expire-days: 30" > "$LC/reglas.txt"; : > "$LC/llamadas.log"
SAL="$(lc)"; cod=$?
[ "$cod" = 0 ] && ok "lifecycle: el informe sale con 0" || mal "lifecycle: informe salió $cod" "$SAL"
tiene "MODO INFORME: no se cambió nada" "lifecycle: por defecto solo informa"
tiene "borra lo que está bajo _papelera/ a los 7 días" "lifecycle: papelera de 7 días (decisión de Cristian)"
[ "$(cat "$LC/reglas.txt")" = "name: otra-regla prefix: temporal/ expire-days: 30" ] && ok "lifecycle: el informe no agrega nada" || mal "lifecycle: el informe cambió las reglas" "$(cat "$LC/reglas.txt")"
if grep -qE ' (set|replace|remove) ' "$LC/llamadas.log"; then mal "lifecycle: usó un subcomando que pisa o borra reglas" "$(cat "$LC/llamadas.log")"; else ok "lifecycle: nunca pisa ni borra reglas (solo list y add)"; fi
SAL="$(lc --aplicar)"; cod=$?
[ "$cod" = 0 ] && ok "lifecycle: --aplicar sale con 0" || mal "lifecycle: --aplicar salió $cod" "$SAL"
tiene "regla papelera-historico aplicada" "lifecycle: confirma la regla leyéndola de nuevo"
[ "$(cat "$LC/reglas.txt")" = "$(printf 'name: otra-regla prefix: temporal/ expire-days: 30\nname: papelera-historico prefix: _papelera/ expire-days: 7')" ] && ok "lifecycle: agrega la regla del prefijo _papelera/ a 7 días y deja las otras" || mal "lifecycle: reglas tras aplicar" "$(cat "$LC/reglas.txt")"
SAL="$(lc --aplicar)"; cod=$?
[ "$cod" = 0 ] && tiene "ya está en el bucket: no hago nada" "lifecycle: una segunda aplicación no cambia nada" || mal "lifecycle: segunda aplicación salió $cod" "$SAL"
[ "$(grep -c papelera-historico "$LC/reglas.txt")" = 1 ] && ok "lifecycle: la regla no se duplica" || mal "lifecycle: regla duplicada" "$(cat "$LC/reglas.txt")"
echo "name: otra-regla prefix: temporal/ expire-days: 30" > "$LC/reglas.txt"
SAL="$(PAPELERA_DIAS=30 lc --aplicar)"; cod=$?
[ "$cod" = 0 ] && grep -q 'prefix: _papelera/ expire-days: 30' "$LC/reglas.txt" && ok "lifecycle: PAPELERA_DIAS cambia el plazo" || mal "lifecycle: PAPELERA_DIAS" "$SAL"
SAL="$(PAPELERA_DIAS=0 lc)"; cod=$?
[ "$cod" = 2 ] && ok "lifecycle: un plazo de 0 días es un error de uso" || mal "lifecycle: plazo 0 salió $cod" "$SAL"
SAL="$(PAPELERA_DIAS=abc lc)"; cod=$?
[ "$cod" = 2 ] && ok "lifecycle: un plazo que no es número es un error de uso" || mal "lifecycle: plazo abc salió $cod" "$SAL"
SAL="$(WRANGLER="$LC/wrangler" bash scripts/r2/lifecycle-papelera.sh 2>&1)"; cod=$?
[ "$cod" = 2 ] && ok "lifecycle: sin R2_BUCKET es un error de uso" || mal "lifecycle: sin bucket salió $cod" "$SAL"
SAL="$(lc --nada)"; cod=$?
[ "$cod" = 2 ] && ok "lifecycle: una opción desconocida falla" || mal "lifecycle: opción desconocida salió $cod" "$SAL"
SAL="$(LC_FALLA=1 lc --aplicar)"; cod=$?
[ "$cod" = 1 ] && ok "lifecycle: si wrangler no puede leer las reglas, no aplica nada y falla" || mal "lifecycle: wrangler caído salió $cod" "$SAL"

echo "1..$n"
[ "$fallos" = 0 ] || { echo "# $fallos de $n pruebas fallaron"; exit 1; }
echo "# $n pruebas ok"
