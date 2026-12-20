# Copias de seguridad de la base (fuera de Supabase)

Decisiones de Cristian (18/12/2026), issue #14: plan **gratuito** de Supabase (sin Pro ni PITR), copias **propias, cifradas, en un bucket de R2 aparte** con su propio token, **4 semanales y 3 mensuales**, y **solo datos, nunca las fotos**.

## Qué se copia y qué no

| Entra | No entra |
|---|---|
| Datos de los esquemas `worker`, `clients`, `pileteria`, `stock`, `trabajos`, `notifications`, `audit` y `public` | El esquema como fuente de verdad: sale de `supabase/migrations/`. La copia lleva igual `esquema.sql` como referencia (para detectar cambios hechos a mano en el panel) |
| Datos de `auth` (usuarios, identidades, sesiones…), sin `auth.schema_migrations` | **Fotos y archivos**: los bytes de Storage no están en Postgres. Las fotos van por R2 con su propio criterio (una por pileta y semana pasados 90 días, papelera de 7 días) |
| Datos de `storage` (buckets y la **metadata** de `storage.objects`: nombre, bucket, tamaño), sin `storage.migrations` | **Vault** (`vault.secrets`: `cron_secret`, `imagenes_hosts_permitidos`…): son secretos y, además, están cifrados con una clave que no sale de Supabase. Hay que volver a cargarlos (ver «Restaurar», paso 3) |
| Secuencias (los `id` siguen donde estaban) | **El registro de cambios de catálogos** (`pileteria.sync_changes` y `pileteria.sync_retencion`): guardan ids de transacción del cluster de origen, que en otro proyecto no significan nada. Tras restaurar quedan vacíos y los teléfonos bajan los catálogos una vez (ver `docs/sync-catalogos.md`) |
| | Configuración de Auth, secretos de las Edge Functions y GUC (`app.settings.*`): se vuelven a cargar a mano |

**La copia no lleva fotos**: ni sus bytes (no están en Postgres) ni archivos de Storage. Sí lleva la metadata de `storage.objects` (información, no imágenes) y las URLs de las fotos de `pileteria.reporte_imagenes`; decisión del agente de decisiones (§2, por el precedente «Rot. copias» de Cristian), http://localhost:3000/Gustagua/backend-supabase/issues/14#issuecomment-3029. Por defecto `BACKUP_INCLUIR_STORAGE_OBJECTS=1`; con `0` se saca también la metadata.

## Qué es una copia

Un archivo `gustagua-db-AAAAMMDD-HHMMSS.tar.enc` (UTC) en el bucket:

- `semanal/…`: una por corrida; se conservan las **4** más nuevas.
- `mensual/…`: la primera corrida de cada mes se guarda también acá; se conservan las **3** más nuevas.

Adentro (cifrado con AES-256-CBC, clave derivada con PBKDF2 de la frase de `BACKUP_CLAVE_ARCHIVO`): `datos.dump` (formato custom de `pg_dump`, solo datos), `esquema.sql`, `conteos.tsv` y `secuencias.tsv` (filas por tabla y valor de cada secuencia), `MANIFIESTO.txt` y `SHA256SUMS`.

**La frase de cifrado es el único modo de abrir una copia. Si se pierde, las copias no sirven.** Guardala en el gestor de contraseñas de Cristian, **aparte** del token de R2 (con el token solo, un tercero no puede leer las copias). Nunca va al repo.

## Qué tiene que existir (lo hace Cristian)

1. Un **bucket de R2 aparte** del de las fotos, solo para estas copias (sin acceso público).
2. Un **token de R2 propio** de ese bucket (lectura y escritura de objetos).
3. La **frase de cifrado** (larga, al azar) en el gestor de contraseñas y en el archivo del job.
4. La **cadena de conexión** a la base con el rol `postgres` (Supabase, Connect). El plan gratuito entrega la conexión directa solo por IPv6: si el host del job no tiene IPv6, usá la cadena del **Session pooler** (puerto 5432).

Si la cadena no trae `sslmode`, los scripts agregan `sslmode=require`: ni la clave ni los datos viajan sin cifrar.

Todo esto va en un archivo de variables **fuera del repo** (`scripts/backup.env.example` es el molde).

## Cómo corre

Imagen propia (`dockerfile.backup`): cliente Postgres 17, `openssl` y `curl`. El cliente de `dockerfile.dev` es el 15 y `pg_dump` no vuelca un servidor más nuevo. Se construye una vez:

```sh
docker compose -f compose.dev.yml build backup
```

Antes de la primera corrida real, validar el bucket y el token (sube, lista, baja y borra un archivo chico):

```sh
docker compose -f compose.dev.yml run --rm --no-deps \
  --env-from-file ~/.config/gustagua-backup/backup.env \
  -v ~/.config/gustagua-backup/clave:/secretos/clave:ro \
  backup bash scripts/backup.sh --probar-destino
```

La copia (sin `--probar-destino`) es el mismo comando con `bash scripts/backup.sh`. Si algo falla sale con código distinto de 0 y **no borra nada** (la rotación va después de verificar la subida).

### Programación semanal

Es un job de **infra** (una vez por semana, de madrugada, sin superponerse con otro): el comando de arriba, con las rutas reales. Debe avisar si sale con error y, al menos una vez al mes, alguien confirma que la copia más nueva tiene fecha de esta semana (`semanal/` del bucket).

## Restaurar (reconstruir la base)

Tiempo de referencia: minutos. La base de hoy es chica (cientos de filas por tabla).

1. **Proyecto nuevo** de Supabase (o la base local). Anotá su cadena de conexión.
2. **Aplicar las migraciones** en orden de nombre (`supabase/migrations/`), como en `scripts/db-migrate.sh`. Eso crea el esquema, las políticas RLS, las funciones y los catálogos.
3. **Volver a cargar los secretos** que no viajan en la copia: Vault (`cron_secret`, `imagenes_hosts_permitidos`; ver el README), secretos de las Edge Functions, `app.settings.*` y la configuración de Auth.
4. **Restaurar los datos** (vacía las tablas respaldadas del destino y carga la copia en una sola transacción; si falla, el destino queda como estaba). Para una copia local ya bajada:

   ```sh
   docker compose -f compose.dev.yml run --rm --no-deps \
     -e RESTAURAR_DB_URL='postgresql://postgres:<clave>@<host>:5432/postgres' \
     -e BACKUP_CLAVE_ARCHIVO=/secretos/clave -v ~/.config/gustagua-backup/clave:/secretos/clave:ro \
     -v <carpeta-con-la-copia>:/copias:ro \
     backup bash scripts/backup-restaurar.sh --confirmo-vaciar-destino /copias/gustagua-db-AAAAMMDD-HHMMSS.tar.enc
   ```

   Directo del bucket: pasá el origen como `r2:semanal/gustagua-db-….tar.enc` y las variables `R2_*` (con `--env-from-file`).
5. **Verificar**: el script compara al final las filas por tabla y las secuencias con las de la copia y lo informa. La copia se toma con la base en uso, así que unas pocas filas de diferencia son normales; muchas no. Después: entrar con un usuario de cada rol y abrir un reporte reciente.
6. **Apuntar las apps** al proyecto nuevo (URL y clave `anon` por `--dart-define`) y las Edge Functions (`supabase functions deploy`).

La carga usa `SET LOCAL session_replication_role = replica` para no disparar triggers ni validar FK fila por fila. Con el rol `postgres` de la base local está probado; en un proyecto hospedado hay que confirmarlo en el primer ensayo (si el rol no pudiera, el script falla antes de cargar nada y no deja cambios: se ensaya primero contra la base local o un proyecto de prueba).

## Prueba de restauración (en cada check)

`scripts/backup-prueba.sh` corre en `bin/check.sh` (y en el CI de PR): carga datos de prueba (usuario de `auth`, perfil, cuenta, piscinas, reportes, mediciones, bucket y objeto de Storage), hace una copia real, **vacía todas las tablas respaldadas**, intenta restaurar sin confirmación y con otra frase (tiene que rechazar sin tocar la base), restaura y exige **conteos y secuencias idénticos**. También simula 7 corridas en 5 meses y verifica la rotación (4 semanales, 3 mensuales) y el destino `--probar-destino`. Usa el destino `dir:<carpeta>` en lugar de R2.

Lo que esa prueba **no** cubre es R2 de verdad (no hay credenciales en el check): por eso la primera vez se corre `--probar-destino` contra el bucket real.

## Si hay que mover la rotación o el destino

`BACKUP_RETENER_SEMANALES`, `BACKUP_RETENER_MENSUALES` y `BACKUP_DESTINO` son configurables; cambiar la retención es una decisión de Cristian.
