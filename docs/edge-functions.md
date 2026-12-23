# Edge Functions

Documentación de las Supabase Edge Functions del proyecto Gustagua.

## Estructura Actual

```
supabase/functions/
├── _shared/                      # Código compartido
│   ├── notification-types.ts     # Tipos para notificaciones
│   ├── auth.ts                   # requireServerCaller: solo service role o x-cron-secret
│   ├── error-reporter.ts         # reportError / reportMessage hacia Sentry
│   └── sendable.ts               # Interfaz Sendable para canales
│
├── notify/                       # Gestor principal de notificaciones
│   ├── index.ts                  # Orquestador
│   └── channels/                 # Handlers por canal
│       ├── index.ts              # Registro de handlers
│       ├── inapp.ts              # InApp (DB)
│       ├── push.ts               # Push (FCM)
│       ├── email.ts              # Email (SendGrid/Resend)
│       ├── whatsapp.ts           # WhatsApp (Twilio)
│       └── sms.ts                # SMS (Twilio)
│
├── notifications-inbox/          # API para leer notificaciones
│   └── index.ts
│
├── check-overdue-tasks/          # Worker cron tareas atrasadas
│   └── index.ts
│
├── sign-upload/                  # Firma de subidas de fotos a R2 (solo v3: docs/sign-upload-v3.md)
│   └── index.ts, application/, domain/, infra/, providers/
│
├── sign-read/                    # Lectura firmada de fotos (links de corta duración: docs/sign-read.md)
│   └── index.ts, handler.ts, resolver.ts, r2_lectura.ts
│
├── archivar-fotos-historico/     # Archivado del histórico de fotos con papelera (solo servidor, dry_run por defecto: docs/archivado-historico.md)
│   └── index.ts, handler.ts, archivador.ts, r2_archivo.ts, repo_supabase.ts, config.ts
│
├── create-worker/                # Alta de trabajadores (solo admin)
│   └── index.ts, handler.ts, validate.ts
│
└── submit-reporte/               # Procesamiento de reportes
    └── index.ts
```

---

## Reporte de errores (Sentry)

Las funciones reportan sus errores a Sentry con `_shared/error-reporter.ts` (`reportError` / `reportMessage`), configurado por los secrets `SENTRY_DSN`, `SENTRY_ENVIRONMENT` y `SENTRY_RELEASE`. Sin `SENTRY_DSN` no se reporta y no falla nada. Qué se manda, cómo probarlo y el registro de los cron en `ops.cron_runs`: [`observabilidad.md`](./observabilidad.md).

---

## Validación de entradas y CORS (G-30)

**Validación.** Toda función con cuerpo lo valida con un esquema [zod](https://zod.dev) (`npm:zod`, versión fijada) antes de usarlo; nada se castea con `as`. Los helpers están en `_shared/validation.ts` (`leerCuerpo`, `leerJson`, `validar`) y el esquema de cada función en su `schema.ts` (o `validate.ts` / `domain/`). Un cuerpo que no es JSON, que no es un objeto o que no cumple el esquema da **400** con el mensaje del primer problema, en español y con el campo: `{ "success": false, "error": "recipient_id: tiene que ser un UUID" }` (cada función conserva el formato de error que ya tenía: `{success,error}`, `{error,code}`). Los campos desconocidos se ignoran. **Excepción documentada** (decisión del orquestador, 21/12/2026, por coherencia con el contrato de sync y el ADR-007): `sign-read` y `sign-upload` siguen respondiendo **422** `valor_fuera_de_rango` con `{codigo, mensaje, reintentable}` (`docs-organizacion/docs/contrato-sync.md` §4); el 400 vale para las demás funciones. El motor de sync clasifica por ese `codigo`.

| Función | Cuerpo validado |
|---|---|
| `create-worker` | `validate.ts` (email, password, nombre, roles, cuentas) |
| `notifications-inbox` | `POST /read`: `{ id }` o `{ ids }`; `GET`: `limit` y `offset` |
| `notify` | `/notify`, `/template`, `/batch` (`notify/schema.ts`) |
| `notify-ingreso` | el cuerpo del trigger de ingresos |
| `submit-reporte` | el reporte con sus mediciones, tareas, ítems e imágenes |
| `sign-upload` | `domain/upload_v3.ts` (`accion`, `foto_id`, `foto_id_nueva`, `reporte_local_id`, `bytes`, `tipo`) |
| `sign-read` | `{ id }` |
| `archivar-fotos-historico` | `{ dry_run?, limite? }` (opcional; `dry_run` es true salvo `false` explícito) |
| `check-overdue-tasks`, `check-overdue-visits` | no leen cuerpo |

**CORS.** Solo los navegadores aplican CORS: las apps nativas y el servidor no mandan `Origin`. Por eso solo las webs necesitan `Access-Control-Allow-Origin`, y la respuesta lo lleva **únicamente** si el `Origin` está en la lista del secret `CORS_ALLOWED_ORIGINS` (orígenes completos separados por coma, sin ruta: `https://panel.ejemplo.com,http://localhost:8080`). Sin el secret no se habilita ningún origen; el comodín `*` se ignora. Cada función envuelve su handler con `conCors(...)` (`_shared/cors.ts`), que quita el `Allow-Origin` que ponga el código y agrega `Vary: Origin`. El valor es uno por ambiente (sin dominios de preview); lo carga Cristian o infra con su OK antes de promover, y el dominio del panel sale de Cloudflare Pages. Cargarlo en cada proyecto de Supabase **antes de promover** (ver `docs/deploy.md`); en local, `supabase secrets` o `supabase/functions/.env`:

```bash
supabase secrets set CORS_ALLOWED_ORIGINS=https://<web de supervisores>
```

---

## 🔒 Autenticación servidor-a-servidor

`notify`, `notify-ingreso`, `check-overdue-tasks`, `check-overdue-visits` y `archivar-fotos-historico` **solo las invoca el servidor**
(`_shared/auth.ts`, `requireServerCaller`). Se acepta una de dos credenciales:

| Credencial | Cómo se manda | Dónde vive |
|---|---|---|
| Service role | `Authorization: Bearer <SUPABASE_SERVICE_ROLE_KEY>` | secret de la función (lo inyecta Supabase) |
| Secreto de cron | `x-cron-secret: <secreto>` | secret de la función `CRON_SECRET` y Vault `cron_secret` |

Sin credenciales: **401**. Con la anon key, un JWT de usuario o un secreto equivocado: **403**.
Falla cerrado: si no hay ninguna credencial configurada, nadie pasa. `notifications-inbox` no usa esto:
valida el JWT del usuario.

Alta del secreto (una vez por proyecto):

```sh
openssl rand -hex 32                                    # generar el valor
supabase secrets set CRON_SECRET=<valor>                # Edge Functions
```
```sql
select vault.create_secret('<valor>', 'cron_secret');   -- Vault, para pg_cron y los triggers
```

`notifications.invoke_check_overdue_tasks()`, `invoke_check_overdue_visits()` y el trigger
`notify_ingreso_supervisors()` mandan `x-cron-secret` (leído de Vault) además del `Authorization`.
Si falta el secreto en Vault, mandan solo la service role (la que ya usaban) y siguen funcionando.

---

## 📬 notify

**Gestor principal de notificaciones multicanal.**

### Endpoints

| Método | Path | Descripción |
|--------|------|-------------|
| POST | `/notify` | Enviar notificación directa |
| POST | `/notify/template` | Enviar usando template |
| POST | `/notify/batch` | Enviar múltiples notificaciones |

### Payload: Notificación Directa

```json
POST /functions/v1/notify
{
  "recipient_id": "uuid",
  "title": "Título de la notificación",
  "body": "Cuerpo del mensaje",
  "priority": "normal",           // low|normal|high|critical
  "channels": ["inapp", "push"],  // Canales a usar
  "category": "task_overdue",     // Para filtrado
  "action_url": "/piscinas/123",  // Deep link
  "data": { "extra": "data" },    // Datos adicionales
  "source": "worker:cron",        // Origen
  "source_ref": "tarea:456"       // Referencia
}
```

### Payload: Template

```json
POST /functions/v1/notify/template
{
  "template_code": "task_overdue",
  "recipient_id": "uuid",
  "variables": {
    "task_name": "Limpieza skimmers",
    "pool_name": "Piscina Principal"
  },
  "channels": ["inapp", "whatsapp"],  // Override canales del template
  "priority": "high"
}
```

### Respuesta

```json
{
  "success": true,
  "notification_id": 123,
  "channel_results": [
    { "channel": "inapp", "status": "sent" },
    { "channel": "push", "status": "sent", "provider_id": "fcm:abc123" }
  ]
}
```

### Arquitectura Modular

Cada canal implementa la interfaz `Sendable`:

```typescript
interface Sendable {
  send(supabase, notificationId, payload): Promise<ChannelResult>
  isConfiguredFor(payload): boolean
}
```

Agregar nuevo canal:
1. Crear `channels/nuevo.ts` implementando `Sendable`
2. Registrar en `channels/index.ts`
3. El orquestador lo usará automáticamente

### Variables de Entorno

| Variable | Canal | Descripción |
|----------|-------|-------------|
| `FCM_SERVER_KEY` | push | Firebase Cloud Messaging |
| `SENDGRID_API_KEY` | email | SendGrid |
| `RESEND_API_KEY` | email | Resend (alternativa) |
| `TWILIO_ACCOUNT_SID` | whatsapp/sms | Twilio |
| `TWILIO_AUTH_TOKEN` | whatsapp/sms | Twilio |
| `TWILIO_WHATSAPP_FROM` | whatsapp | Número WhatsApp |
| `TWILIO_SMS_FROM` | sms | Número SMS |

---

## 📥 notifications-inbox

**API para que usuarios lean sus notificaciones inapp.**

Requiere autenticación con JWT del usuario (no service key). Una cuenta desactivada recibe 403 `cuenta_desactivada` ([`cuentas-desactivadas.md`](./cuentas-desactivadas.md)).

### Endpoints

| Método | Path | Descripción |
|--------|------|-------------|
| GET | `/notifications-inbox` | Listar notificaciones |
| GET | `/notifications-inbox/unread` | Contar no leídas |
| POST | `/notifications-inbox/read` | Marcar como leída(s) |
| POST | `/notifications-inbox/read-all` | Marcar todas como leídas |
| DELETE | `/notifications-inbox/:id` | Eliminar notificación |

### Query Parameters (GET)

| Param | Tipo | Descripción |
|-------|------|-------------|
| `limit` | int | Máximo 100, default 20 |
| `offset` | int | Paginación |
| `unread_only` | bool | Solo no leídas |
| `category` | string | Filtrar por categoría |

### Ejemplo: Listar

```bash
GET /functions/v1/notifications-inbox?limit=20&unread_only=true
Authorization: Bearer <user_jwt>
```

```json
{
  "success": true,
  "notifications": [
    {
      "id": 123,
      "title": "Tarea atrasada",
      "body": "Limpieza skimmers en Piscina Principal...",
      "priority": "high",
      "category": "task_overdue",
      "action_url": "/piscinas/456/reportar",
      "read_at": null,
      "created_at": "2026-02-01T10:00:00Z"
    }
  ],
  "unread_count": 5,
  "total": 42
}
```

### Ejemplo: Marcar leídas

```bash
POST /functions/v1/notifications-inbox/read
Authorization: Bearer <user_jwt>
{ "ids": [123, 124, 125] }
```

---

## ⏰ check-overdue-tasks

**Worker cron que detecta tareas atrasadas y envía notificaciones.**

### Configuración Cron

```sql
-- En pg_cron (Supabase dashboard > Database > Extensions > pg_cron)
SELECT cron.schedule(
  'check-overdue-tasks',
  '0 */3 * * *',  -- Cada 3 horas
  $$SELECT net.http_post(
    url := 'https://your-project.supabase.co/functions/v1/check-overdue-tasks',
    headers := '{"Authorization": "Bearer YOUR_SERVICE_KEY"}'::jsonb
  )$$
);
```

### Qué tareas se consideran atrasadas

La función SQL `pileteria.get_tareas_atrasadas()` (solo `service_role`) evalúa el atraso **solo con
`notifications.task_notification_config`**: la frecuencia de la tarea se duplica ahí por trigger desde
`pileteria.tareas_piscina` (`tipo_frecuencia`, `intervalo`, `dias_semana`, `dia_del_mes`, `ultima_ejecucion`),
sin joins para decidir. Los joins a piscina, hotel y tarea son solo para los nombres y los destinatarios.

Cada tarea **vence** el día `última ejecución + período` y `dias_atraso` son los **días pasados desde que
venció**: `hoy − (última ejecución + período)`. Una tarea figura como atrasada desde 1 día de atraso (con 0 días
vence hoy y todavía no se avisa).

| `tipo_frecuencia` | Período (vence el día…) | Ejemplo |
|-------------------|-------------------------|---------|
| `diaria` | última ejecución + 1 día | hecha ayer → 0 días (no figura); anteayer → 1 |
| `cada_x_dias` | última ejecución + `intervalo` días | cada 3, hecha hace 4 → 1 |
| `semanal` | última ejecución + 7 días | hecha hace 8 → 1 |
| `cada_x_semanas` | última ejecución + `intervalo` × 7 días | cada 2 semanas, hecha hace 15 → 1 |
| `bisemanal` (deprecado) | última ejecución + `intervalo` × 14 días (equivale a `cada_x_semanas` con intervalo 2) | hecha hace 15 → 1 |
| `mensual` | última ejecución + 1 mes | hecha el 1° del mes pasado → días del mes en curso − 1 |
| `cada_x_meses` | última ejecución + `intervalo` meses | cada 2 meses, hecha hace 2 meses y 3 días → 3 |

Esta regla vive en **un solo lugar**: `pileteria.tarea_vencida(tipo_frecuencia, intervalo, ultima_ejecucion, hoy)`
(días de atraso ≥ 1, `999` si nunca se hizo, `NULL` si no está atrasada o no tiene frecuencia) con su ayudante
`pileteria.tarea_vence_el(...)`. `get_tareas_atrasadas()` solo la llama. Es el par de `TaskSchedule` de `lib-core`
y el test pgTAP `9l_tarea_vencida.sql` usa los mismos casos que `task_schedule_test.dart`: si cambia la regla, se
cambia en las dos capas y en las dos tablas de casos.

Los días se cuentan por fecha (sin la hora de la ejecución). Con meses, la suma sigue la de Postgres: si el mes
siguiente no tiene ese día, vence el último (hecha el 31 de enero, mensual → vence el 28 o 29 de febrero).

Nunca hecha (`ultima_ejecucion` nula) = atrasada, con `dias_atraso` = 999. Sin frecuencia, con la config apagada
(`enabled = false`) o con la asignación inactiva, no se lista. `dias_semana` y `dia_del_mes` se guardan pero
no cambian cuándo vence una tarea (no hay vencimiento por día fijo de la semana o del mes).
Como las reglas de escalamiento (abajo) cuentan estos días, cuentan **días reales de retraso**: la primera regla
(1-2 días) avisa a partir del primer día después del vencimiento.
Tests: `supabase/tests/9g_tareas_atrasadas_frecuencias.sql`.

### Lógica de Escalamiento

Cada `tareas_piscina` tiene una fila en `notifications.task_notification_config` con sus reglas
(`reglas`, JSONB). La regla aplicable es la primera cuyo rango `[dias_atraso_min, dias_atraso_max]` contiene los
días de atraso (`dias_atraso_max: null` = sin tope):

```json
{
  "enabled": true,
  "reglas": [
    {
      "dias_atraso_min": 1,
      "dias_atraso_max": 2,
      "destinatarios": ["piletero"],
      "canales": ["inapp"],
      "repetir_cada_horas": 24
    },
    {
      "dias_atraso_min": 3,
      "dias_atraso_max": 6,
      "destinatarios": ["piletero", "supervisor"],
      "canales": ["inapp", "whatsapp"],
      "repetir_cada_horas": 24
    },
    {
      "dias_atraso_min": 7,
      "dias_atraso_max": null,
      "destinatarios": ["piletero", "supervisor", "admin"],
      "canales": ["inapp", "whatsapp", "email"],
      "repetir_cada_horas": 12
    }
  ]
}
```

**Destinatarios:**
- `piletero`: Pileteros asignados a la cuenta
- `supervisor`: Supervisores asignados a la cuenta
- `admin`: Administradores del sistema

**Repetición (`repetir_cada_horas`, por regla):** el worker no avisa dos veces al mismo destinatario por la
misma tarea y **regla** dentro de ese plazo. Cada aviso guarda su regla en `notifications.source_ref`
(`tarea_piscina:<id>:regla:<dias_atraso_min>`) y solo cuentan los avisos de la misma regla: uno de un nivel
anterior no tapa el del nivel siguiente. Los avisos viejos, con `source_ref = tarea_piscina:<id>` a secas, no
cuentan para ninguna regla (al desplegar, un destinatario puede recibir una vez más el aviso de su nivel actual).
- Un número de horas: vuelve a avisar pasado ese plazo mientras siga atrasada.
- `null` (o ausente): **una sola vez por atraso y por regla**: cada nivel le llega una vez a cada destinatario
  aunque ya haya recibido avisos de un nivel anterior (con las reglas 1-2 cada 24 h, 3-6 cada 12 h y 7+ una sola
  vez, el día 7 el piletero y el supervisor reciben el aviso de 7+ por todos sus canales, email incluido). Los avisos anteriores a la última ejecución de la tarea no
  cuentan: si se hace y más adelante vuelve a atrasarse, se vuelve a avisar.
- Si no se puede consultar los avisos previos, no se manda (queda como error de la corrida, respuesta 207).

La lógica de reglas, destinatarios y repetición está en `check-overdue-tasks/overdue.ts` (tests en
`overdue_test.ts`).

### Invocación Manual

```bash
GET /functions/v1/check-overdue-tasks
Authorization: Bearer <service_key>
```

### Respuesta

```json
{
  "success": true,
  "tasks_found": 15,
  "notifications_sent": 12,
  "notifications_skipped": 3,
  "duration_ms": 1234,
  "errors": []
}
```

---

## 🧪 test-notifications (eliminada)

La función de pruebas `test-notifications` se **borró del repo** (G-03): cualquiera con la anon key podía
mandar notificaciones reales con ella, y `supabase functions deploy` la subía a producción con el resto.
Para probar el envío en local, usá `scripts/send-test-notification.sh` (llama a `notify` con la service role de `supabase status`).

---

## 📝 submit-reporte

**Procesa reportes de piletería enviados desde la app móvil.**

### Estado: 🚧 TODO

- [ ] Validación de datos
- [ ] Procesamiento de imágenes
- [ ] Actualización de última ejecución de tareas
- [ ] Notificación a supervisores (opcional)

---

## 👷 create-worker

Crea un trabajador (usuario de Auth, perfil, roles y cuentas). **Solo un admin** puede llamarla
(decisión de Cristian, 18/12/2026: solo un admin crea trabajadores y da roles, incluido `admin`).

Orden de los chequeos (falla cerrado): método (405), `Authorization` (401), JWT válido (401),
el que llama tiene el rol `admin` (RPC `has_any_role` con su propio JWT; si no: **403**, y si no se
pudo verificar: 500), y recién ahí el payload (400).

Payload (`POST`, JSON):

| Campo | Regla |
|---|---|
| `email`, `password`, `nombre` | requeridos; email con formato válido; contraseña de 8 a 72 caracteres |
| `apellido` | opcional, texto de hasta 200 caracteres |
| `telefono` | opcional; solo números, espacios, `+`, `-` y paréntesis, de 6 a 20 caracteres (vacío = sin teléfono). La misma regla la aplica la base en `worker.profiles` (disparador `trg_validar_telefono_perfil`, también para `update_worker_profile` y la auto-edición) |
| `roles` | opcional; cada código dentro de `admin`, `piletero`, `supervisor_pileteria`, `gestor_stock` (otro código: 400) |
| `cuentas` | opcional; lista de UUID de `clients.cuentas` |

Si falla el perfil, los roles o las cuentas, se borra el usuario creado (no quedan trabajadores a medias).
Código: `handler.ts` (flujo, con dependencias inyectadas), `validate.ts` (payload) e `index.ts` (cableado a Supabase);
tests en `handler_test.ts`.

---

## 🖼️ sign-read

Devuelve un link firmado de corta duración (`{url, expires_at}`) para ver una foto de reporte: se llama con el id de
`reporte_imagenes` y el JWT del usuario, y responde 403 si la RLS del reporte no le deja ver esa foto. Las fotos son
privadas (ADR-009): las apps piden el link cada vez que muestran una. Contrato, errores, variables y orden de
despliegue: [`sign-read.md`](./sign-read.md).

---

## 🗄️ archivar-fotos-historico

Archivado del histórico de fotos (#27): ejecuta el plan de `pileteria.plan_historico_fotos()` (una foto por pileta y semana pasados los 90 días), copia lo que elimina a `_papelera/` en R2 (7 días, regla de lifecycle) y lo registra. Solo el servidor la invoca; **`dry_run` por defecto**; usa un token de R2 propio (`R2_ARCHIVO_*`). El cron no está creado (lo aprueba Cristian). Contrato, garantías, variables, papelera, prueba en un bucket de prueba y cómo programarlo: [`archivado-historico.md`](./archivado-historico.md).

---

## Desarrollo Local

### Levantar funciones

```bash
# Terminal 1: Supabase local
cd docker && docker compose up -d

# Terminal 2: Servir funciones
supabase functions serve --env-file .env.local
```

### Probar endpoint

```bash
# Con curl
curl -X POST http://localhost:54321/functions/v1/notify \
  -H "Authorization: Bearer <service_key>" \
  -H "Content-Type: application/json" \
  -d '{"recipient_id": "...", "title": "Test", "body": "Mensaje"}'

# Con httpie
http POST localhost:54321/functions/v1/notify \
  Authorization:"Bearer <key>" \
  recipient_id=uuid title=Test body=Mensaje
```

### Logs

```bash
# Ver logs en tiempo real
supabase functions logs notify --follow
```

---

## Variables de Entorno

Crear `.env.local` para desarrollo:

```bash
# Requeridas (auto-inyectadas por Supabase)
SUPABASE_URL=http://localhost:54321
SUPABASE_ANON_KEY=...
SUPABASE_SERVICE_ROLE_KEY=...

# Opcionales para canales externos
FCM_SERVER_KEY=...
SENDGRID_API_KEY=...
TWILIO_ACCOUNT_SID=...
TWILIO_AUTH_TOKEN=...
TWILIO_WHATSAPP_FROM=whatsapp:+1234567890
TWILIO_SMS_FROM=+1234567890
```

---

## TODO

- [ ] `submit-reporte/index.ts` - Completar procesamiento de reportes
- [ ] `cleanup-notifications/index.ts` - Worker para limpiar notificaciones antiguas
- [ ] `sync-catalog/index.ts` - Delta sync para catálogos (GPG Mobile)
- [ ] Templates de notificación en DB
- [ ] Rate limiting por usuario
- [ ] Retry queue para canales fallidos
