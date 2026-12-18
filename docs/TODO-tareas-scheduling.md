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

## Fase 3: GPG Mobile 📱 ✅ COMPLETADA

### 3.1 Modelos Hive ✅
- [x] `TareaPiscinaModel` actualizado con campos de scheduling
  - Campos: `tipoFrecuencia`, `diasSemana`, `intervalo`, `prioridad`, `ultimaEjecucion`, `activo`
  - `schemaVersion = 2`
  - `toEntity()` / `fromEntity()` implementados

- [x] `TaskConfigModel` ya no existe (unificado en TareaPiscina)

### 3.2 Servicio de Scheduling ✅
- [x] `TaskSchedulingService` creado en `domain/services/`
  ```dart
  enum TaskClassification { overdue, today, upcoming, optional }
  
  class TaskSchedulingService {
    TaskClassification classify(TareaPiscina tarea, DateTime now);
    String? getProximaFechaDisplay(TareaPiscina tarea, DateTime now);
    bool isOverdue(TareaPiscina tarea, DateTime now);
    bool isDueToday(TareaPiscina tarea, DateTime now);
    DateTime? getNextDueDate(TareaPiscina tarea, DateTime from);
    int getDaysOverdue(TareaPiscina tarea, DateTime now);
    Map<TaskClassification, List<TareaPiscina>> groupByClassification(...);
  }
  ```

### 3.3 Repository ✅
- [x] `CatalogRepository.getTareasByPiscina()` incluye campos de scheduling
- [x] `TareaPiscina` en `gustagua_core` con helpers: `tieneProgramacion`, `diasDesdeUltimaEjecucion`

### 3.4 UI - ReportFormView ✅
- [x] Sección de tareas con 3 grupos visuales:
  1. 🔴 **Atrasadas** - Fondo/borde rojo suave, icono ⚠️, texto de días de atraso
  2. 📅 **Hoy** - Fondo/borde cyan, icono today
  3. 📋 **Opcionales** - Estilo normal con fecha próxima si aplica

### 3.5 ViewModel ✅
- [x] `ReportFormViewModel` actualizado:
  - `TaskSchedulingService` inyectado
  - Tareas agrupadas por clasificación
  - Getters: `tareasAtrasadas`, `tareasHoy`, `tareasOpcionales`, `tieneTareasAtrasadas`
  - `schedulingService` expuesto para info de fechas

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

### 4.5 Edge Function: test-notifications/ (eliminada, G-03)
- [x] Se borró: se desplegaba con el resto y era invocable con la anon key. Ver `docs/edge-functions.md`.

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
