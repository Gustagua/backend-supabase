# TODO: Sistema de Tareas Programadas

> **Documento de referencia**: [tareas-scheduling.md](tareas-scheduling.md)  
> **Última actualización**: 1 de febrero de 2026

> ⚠️ **DESARROLLO**: No hay usuarios en producción. Se puede:
> - Eliminar tablas directamente (no deprecar)
> - Cambiar schema sin migraciones de datos
> - Reinstalar app móvil para cambios de Hive

---

## Fase 1: Schema (Backend) 🗄️ ✅ COMPLETADA

- [x] Migración `20260201000001_unify_tareas_piscina.sql`
- [x] Trigger `trg_reporte_tareas_update_ultima`
- [x] Función `pileteria.get_tareas_atrasadas()`
- [x] Tabla `task_config` eliminada
- [x] Seeds actualizados para nuevo schema

---

## Fase 2: gustagua_core 📦 ✅ COMPLETADA

- [x] `TareaPiscina` actualizado con campos de scheduling
- [x] `TaskConfig` eliminado
- [x] Helpers: `tieneProgramacion`, `diasDesdeUltimaEjecucion`

---

## Fase 3: GPG Mobile 📱

### 3.1 Modelos Hive
- [ ] **Actualizar** `TareaPiscinaModel` (`infra/storage/adapters/`)
  - Agregar campos con `@HiveField`
  - Incrementar `schemaVersion`
  - Actualizar `toEntity()` / `fromEntity()`

- [ ] **Deprecar** `TaskConfigModel`
  - Dejar para backward compatibility de boxes existentes

### 3.2 Servicio de Scheduling
- [ ] **Crear** `TaskSchedulingService` (`domain/services/`)
  ```dart
  enum TaskClassification { overdue, today, upcoming, optional }
  
  class TaskSchedulingService {
    TaskClassification classify(TareaPiscina tarea, DateTime now);
    String? getProximaFechaDisplay(TareaPiscina tarea, DateTime now);
    bool isOverdue(TareaPiscina tarea, DateTime now);
    bool isDueToday(TareaPiscina tarea, DateTime now);
    DateTime? getNextDueDate(TareaPiscina tarea, DateTime from);
  }
  ```

### 3.3 Repository
- [ ] **Actualizar** `CatalogRepository`
  - Ajustar `getTareasByPiscina()` para incluir nuevos campos
  - Eliminar o deprecar `getTaskConfigs()`

- [ ] **Actualizar** `CatalogRepositoryImpl`
  - Ajustar sync para traer campos de frecuencia
  - Remover sync de `task_config`

### 3.4 UI - ReportFormView
- [ ] **Actualizar** sección de tareas con 3 grupos:
  1. 🔴 **Atrasadas** - Con indicador de días de atraso
  2. 📅 **Hoy** - Tareas programadas para hoy
  3. 📋 **Opcionales/Próximas** - Sin programar + próximos días con fecha

- [ ] **Diseño visual**:
  - Atrasadas: borde/fondo rojo suave, icono ⚠️
  - Hoy: borde/fondo azul, icono 📅
  - Opcionales: estilo normal, si tiene fecha mostrar "Mañana", "Miércoles", etc.

### 3.5 ViewModel
- [ ] **Actualizar** `ReportFormViewModel`
  - Inyectar `TaskSchedulingService`
  - Agrupar tareas por clasificación
  - Exponer `tareasAtrasadas`, `tareasHoy`, `tareasOpcionales`

---

## Fase 4: Notificaciones 🔔 ✅ BACKEND COMPLETADO

> **Documentación**: [edge-functions.md](edge-functions.md) | [notifications-inapp.md](../apps/gpg-mobile/notifications-inapp.md)

### 4.1 Infraestructura de Notificaciones ✅
- [x] **Schema `notifications`** creado con tablas:
  - `notifications` - Cola central de notificaciones
  - `notification_deliveries` - Tracking por canal
  - `user_preferences` - Preferencias por usuario
  - `templates` - Templates de mensajes predefinidos
  - `task_notification_config` - Configuración de escalamiento por tarea

- [x] **Migración consolidada**: `20260201100003_notifications_complete.sql`

### 4.2 Edge Function: notify/ (Dispatcher Modular) ✅
- [x] Arquitectura modular con **Sendable interface**
- [x] Handlers por canal en `notify/channels/`:
  - `inapp.ts` - Inserta en tabla notifications
  - `push.ts` - Firebase Cloud Messaging (estructura lista)
  - `email.ts` - SendGrid/Resend (estructura lista)
  - `whatsapp.ts` - Twilio (estructura lista)
  - `sms.ts` - Twilio (estructura lista)
- [x] Endpoints: `/notify`, `/notify/template`, `/notify/batch`

### 4.3 Edge Function: check-overdue-tasks/ ✅
- [x] Llama a `pileteria.get_tareas_atrasadas()`
- [x] Aplica reglas de escalamiento por días de atraso
- [x] Determina destinatarios (piletero/supervisor/admin) y canales
- [x] Evita spam con verificación de notificaciones recientes
- [x] Cron configurado: cada 3 horas (`0 */3 * * *`)

### 4.4 Edge Function: notifications-inbox/ ✅
- [x] API para leer notificaciones inapp del usuario
- [x] Endpoints: `GET /`, `GET /unread`, `POST /read`, `POST /read-all`, `DELETE /:id`
- [x] RLS: usuarios solo ven sus notificaciones

### 4.5 Edge Function: test-notifications/ ✅
- [x] Función dedicada para testing (separada de producción)
- [x] Script PowerShell: `scripts/test-notifications.ps1`

### 4.6 Pendiente: Integración GPG Mobile 📱
- [ ] **Implementar notificaciones inapp en Flutter**
  - Ver guía: [notifications-inapp.md](../apps/gpg-mobile/notifications-inapp.md)
  - Crear `NotificationsRepository` y `NotificationsViewModel`
  - Agregar badge en AppBar con contador de no leídas
  - Crear drawer/bottom sheet de notificaciones

- [ ] **Implementar push notifications**
  - Configurar Firebase Cloud Messaging en el proyecto
  - Guardar FCM token en `notifications.user_preferences`
  - Handler para notificaciones en foreground/background

---

## Fase 5: VPG Web (Supervisores) 🖥️

### 5.1 Dashboard de Tareas
- [ ] Vista de tareas atrasadas por hotel/piscina
- [ ] Filtros por prioridad, días de atraso

### 5.2 Calendario (futuro)
- [ ] Vista calendario con historial de tareas realizadas
- [ ] Indicadores visuales de cumplimiento

---

## Orden de Implementación Sugerido

```
Semana 1:
├── Fase 1.1: Migración SQL
├── Fase 1.2: Trigger
└── Fase 2.1: Actualizar modelos core

Semana 2:
├── Fase 3.1: Modelos Hive
├── Fase 3.2: TaskSchedulingService
└── Fase 3.3: Repository updates

Semana 3:
├── Fase 3.4: UI ReportFormView
├── Fase 3.5: ViewModel updates
└── Testing E2E

Semana 4+:
├── Fase 4: Sistema de notificaciones
└── Fase 5: VPG Web (si hay tiempo)
```

---

## Notas y Decisiones

### Clasificación de Tareas (UI)
- **Atrasadas**: `ultima_ejecucion` excede el período de frecuencia
- **Hoy**: Frecuencia indica que toca hoy (diaria, o día de semana coincide)
- **Próximas/Opcionales**: 
  - Sin frecuencia = siempre opcional
  - Con frecuencia pero no toca hoy = mostrar "Mañana", "Miércoles", etc.

### Notificaciones (canales)
- Factorizar en tabla `pending_notifications` + dispatcher
- Permite agregar canales fácilmente (push, whatsapp, email, slack, etc.)
- Retry automático con backoff

### Backward Compatibility
- No eliminar `task_config` inmediatamente
- Deprecar primero, eliminar en versión futura
- Hive: manejar migración de boxes existentes

---

## Checklist Pre-Deploy

- [ ] Migración SQL testeada en local
- [ ] Sync de catálogos funciona con nuevos campos
- [ ] UI muestra correctamente los 3 grupos de tareas
- [ ] Trigger actualiza `ultima_ejecucion` correctamente
- [ ] Edge functions desplegadas y con cron configurado
- [ ] Rollback plan documentado
