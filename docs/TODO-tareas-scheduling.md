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

## Fase 4: Notificaciones 🔔

### 4.1 Infraestructura de Notificaciones (factorizada)
- [ ] **Crear** tabla `notifications.pending_notifications`
  ```sql
  CREATE TABLE notifications.pending_notifications (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tipo TEXT NOT NULL,           -- 'tarea_atrasada', 'reporte_observado', etc.
    canal TEXT NOT NULL,          -- 'push', 'whatsapp', 'email'
    destinatario_id UUID,         -- FK worker.profiles o clients.cuenta_usuarios
    destinatario_info JSONB,      -- { "email": "...", "telefono": "..." }
    payload JSONB NOT NULL,       -- Datos específicos del tipo
    estado TEXT DEFAULT 'pending', -- 'pending', 'sent', 'failed', 'cancelled'
    intentos INTEGER DEFAULT 0,
    ultimo_intento_at TIMESTAMPTZ,
    error_message TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    scheduled_for TIMESTAMPTZ     -- NULL = enviar inmediatamente
  );
  ```

- [ ] **Crear** schema `notifications` si no existe

### 4.2 Edge Function: Detector de Atrasos
- [ ] **Crear** `supabase/functions/check-overdue-tasks/`
  - Llama a `pileteria.get_tareas_atrasadas()`
  - Agrupa por cuenta/supervisor
  - Inserta en `notifications.pending_notifications`
  - **No envía directamente** (solo encola)

- [ ] **Configurar** cron (cada 12h): `0 8,20 * * *`

### 4.3 Edge Function: Dispatcher de Notificaciones
- [ ] **Crear** `supabase/functions/dispatch-notifications/`
  - Lee de `pending_notifications` WHERE estado = 'pending'
  - Según `canal`:
    - `push` → Firebase/Expo Push
    - `whatsapp` → API WhatsApp Business
    - `email` → Resend/SendGrid
  - Actualiza estado a 'sent' o 'failed'
  - Manejo de reintentos con backoff

- [ ] **Configurar** cron (cada 5 min): `*/5 * * * *`

### 4.4 Configuración de Canales por Usuario
- [ ] **Evaluar** si se necesita tabla de preferencias de notificación
  - Por ahora: supervisores reciben por email, pileteros por push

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
