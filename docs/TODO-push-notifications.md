# TODO: Push Notifications (FCM/APNs)

## Estado: PENDIENTE

## Prioridad: MEDIA

Las notificaciones push permiten enviar alertas instantáneas al dispositivo del usuario incluso cuando la app está cerrada.

## Por qué Push vs WorkManager

### Situación actual
- **WorkManager**: Sync de reportes en background ✅
- **Notificaciones locales**: Progreso de upload ✅
- **In-app notifications**: Tareas atrasadas, mensajes ✅

### Limitación
Las notificaciones **in-app** solo se ven cuando el usuario abre la app. Para alertas urgentes (tarea crítica atrasada), necesitamos **push**.

### Comparación

| Aspecto | WorkManager + Polling | Push (FCM/APNs) |
|---------|----------------------|-----------------|
| Costo | Gratis | FCM gratis, APNs $99/año |
| App cerrada | ⚠️ Limitado iOS | ✅ Funciona |
| Latencia | ~5-15 min | ~1-3 seg |
| Batería | Mayor consumo | Optimizado |
| iOS background | 30s máx | Sin límite |

## Arquitectura Propuesta

```
┌─────────────────────────────────────────────────────────────┐
│                      BACKEND                                 │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  1. Edge Function detecta evento                            │
│  2. Inserta en notifications (channels: '{inapp,push}')     │
│  3. Trigger llama a send-push Edge Function                 │
│  4. send-push envía a FCM (Android) / APNs (iOS)            │
│                                                              │
└─────────────────────────────────────────────────────────────┘
                          │
                          ▼
┌─────────────────────────────────────────────────────────────┐
│                    FCM / APNs                               │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  - Firebase Cloud Messaging (Android + iOS unificado)       │
│  - Maneja delivery, retry, batería                          │
│  - Envía a dispositivo del usuario                          │
│                                                              │
└─────────────────────────────────────────────────────────────┘
                          │
                          ▼
┌─────────────────────────────────────────────────────────────┐
│                      CLIENTE                                │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  1. App registra FCM token al login                         │
│  2. Token se guarda en user_preferences.push_token          │
│  3. firebase_messaging recibe notificación                  │
│  4. flutter_local_notifications muestra en barra            │
│  5. Tap abre app y navega a detalle                         │
│                                                              │
└─────────────────────────────────────────────────────────────┘
```

## Tareas

### Backend
- [ ] Configurar proyecto Firebase
- [ ] Agregar credenciales FCM a Supabase secrets
- [ ] Crear Edge Function `send-push`
- [ ] Trigger en tabla notifications para llamar send-push
- [ ] Actualizar check-overdue-tasks para usar channels: '{inapp,push}'

### Cliente
- [ ] Agregar dependencia `firebase_messaging`
- [ ] Configurar Firebase en Android (google-services.json)
- [ ] Configurar Firebase en iOS (GoogleService-Info.plist)
- [ ] Registrar FCM token al login
- [ ] Guardar token en user_preferences
- [ ] Handler para notificaciones en foreground/background
- [ ] Deep linking desde notificación a pantalla específica

### Testing
- [ ] Test envío desde Supabase a dispositivo
- [ ] Test recepción con app cerrada
- [ ] Test deep linking

## Estimación
- Backend: 4-6 horas
- Cliente: 6-8 horas
- Testing: 2-4 horas

## Dependencias
- Cuenta Firebase (gratuita)
- Apple Developer Program ($99/año) - solo si queremos iOS

## Alternativa sin costo iOS
Si no se tiene Apple Developer:
1. Solo Android con push
2. iOS usa polling más frecuente (cada 1-2 min cuando app en background)
3. Notificaciones críticas muestran banner al abrir app

## Referencias
- [Firebase Cloud Messaging](https://firebase.google.com/docs/cloud-messaging)
- [flutter_firebase_messaging](https://pub.dev/packages/firebase_messaging)
- [Supabase + FCM](https://supabase.com/docs/guides/functions/examples/push-notifications)
