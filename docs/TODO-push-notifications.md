# Push Notifications (FCM/APNs)

## Estado: IMPLEMENTADO ✅

## Implementación

Las notificaciones push están implementadas usando Firebase Cloud Messaging (FCM) con la API v1 HTTP.

### Arquitectura

```
┌─────────────────────────────────────────────────────────────┐
│                      BACKEND                                 │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  1. Edge Function detecta evento                            │
│  2. Inserta en notifications (channels: '{inapp,push}')     │
│  3. notify/channels/push.ts envía via FCM v1 API            │
│  4. OAuth2 con Service Account para autenticación           │
│                                                              │
└─────────────────────────────────────────────────────────────┘
                          │
                          ▼
┌─────────────────────────────────────────────────────────────┐
│                  FCM v1 HTTP API                            │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  - Endpoint: fcm.googleapis.com/v1/projects/{id}/messages   │
│  - Auth: OAuth2 Bearer token (JWT signed con service acc)   │
│  - Soporta Android + iOS nativamente                        │
│  - Maneja tokens inválidos automáticamente                  │
│                                                              │
└─────────────────────────────────────────────────────────────┘
                          │
                          ▼
┌─────────────────────────────────────────────────────────────┐
│                      CLIENTE                                │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  1. firebase_messaging obtiene token FCM                    │
│  2. Token se guarda via notifications.register_push_token   │
│  3. Soporta múltiples dispositivos (max 5)                  │
│  4. flutter_local_notifications muestra en foreground       │
│  5. Deep linking desde notificación                         │
│                                                              │
└─────────────────────────────────────────────────────────────┘
```

### Un token, un solo usuario (#93)

El token FCM es del teléfono, no de la persona. Al registrar un token (`public.register_push_token`), el servidor lo
quita de cualquier otro usuario que lo tuviera (`push_token` y `push_tokens` de `notifications.user_preferences`).
Si en ese teléfono entra otro piletero, el anterior deja de recibir sus avisos aunque haya cerrado sesión sin señal
y su baja nunca haya llegado. Migración `20261221180000`, test `supabase/tests/9k_token_notificaciones_un_usuario.sql`.

## Configuración Requerida

### 1. Firebase Console

1. Crear proyecto en [Firebase Console](https://console.firebase.google.com)
2. Agregar app Android: `com.gustagua.gpg`
3. Agregar app iOS: `com.gustagua.gpg`
4. Descargar archivos de configuración:
   - Android: `google-services.json` → `apps/pileteria/gpg-mobile/android/app/`
   - iOS: `GoogleService-Info.plist` → `apps/pileteria/gpg-mobile/ios/Runner/`

### 2. Service Account (Backend)

1. En Firebase Console → Project Settings → Service accounts
2. Generate new private key (JSON)
3. Configurar secrets en Supabase:

```bash
# Desarrollo local
supabase secrets set FCM_PROJECT_ID=gustagua-gpg
supabase secrets set FCM_SERVICE_ACCOUNT='{"type":"service_account",...}'

# Producción
# Configurar en dashboard de Supabase → Edge Functions → Secrets
```

### 3. iOS: Certificado APNs

1. Apple Developer Portal → Certificates → APNs Key
2. Subir la key (.p8) a Firebase Console → Project Settings → Cloud Messaging → APNs Authentication Key

## Archivos Implementados

### Backend
- [supabase/functions/notify/channels/push.ts](../../supabase/functions/notify/channels/push.ts) - Handler FCM v1
- [supabase/migrations/20260202100001_push_tokens_multi_device.sql](../../supabase/migrations/20260202100001_push_tokens_multi_device.sql) - Schema

### Cliente (GPG Mobile)
- [lib/infra/notifications/push_notification_service.dart](../../apps/pileteria/gpg-mobile/lib/infra/notifications/push_notification_service.dart) - Servicio FCM
- [android/app/build.gradle.kts](../../apps/pileteria/gpg-mobile/android/app/build.gradle.kts) - Plugin Google Services
- [android/app/src/main/AndroidManifest.xml](../../apps/pileteria/gpg-mobile/android/app/src/main/AndroidManifest.xml) - Permisos y canales
- [ios/Runner/AppDelegate.swift](../../apps/pileteria/gpg-mobile/ios/Runner/AppDelegate.swift) - Firebase + Messaging delegate
- [ios/Runner/Info.plist](../../apps/pileteria/gpg-mobile/ios/Runner/Info.plist) - Background modes

## Checklist

### Backend
- [x] Implementar FCM v1 API (OAuth2 + JWT)
- [x] Soporte múltiples dispositivos por usuario
- [x] Limpieza automática de tokens inválidos
- [x] Migración para push_tokens array
- [x] Funciones register/unregister_push_token
- [ ] Configurar secrets FCM en producción

### Cliente Android
- [x] Agregar dependencias (firebase_core, firebase_messaging)
- [x] Plugin com.google.gms.google-services
- [x] AndroidManifest: permisos, canales, intent-filter
- [x] Reemplazar google-services.json con el real

### Cliente iOS
- [x] AppDelegate con Firebase + MessagingDelegate
- [x] Info.plist: remote-notification background mode
- [x] Reemplazar GoogleService-Info.plist con el real
- [ ] Configurar APNs key en Firebase Console

### Testing
- [ ] Test envío desde Edge Function
- [ ] Test recepción con app en foreground
- [ ] Test recepción con app en background
- [ ] Test recepción con app cerrada
- [ ] Test deep linking

## Uso

### Enviar push notification

```typescript
// Desde Edge Function
await supabase.functions.invoke('notify', {
  body: {
    recipient_id: userId,
    title: 'Tarea atrasada',
    body: 'Piscina Hotel Sol necesita mantenimiento',
    channels: ['inapp', 'push'],  // ← Incluir 'push'
    priority: 'high',
    action_url: '/piscinas/123',
    data: { piscina_id: 123 },
  }
});
```

### Registrar token (cliente)

```dart
// Automático al iniciar app y después del login
await PushNotificationService.instance.initialize();
await PushNotificationService.instance.syncTokenWithServer();
```

## Dependencias

| Paquete | Versión | Uso |
|---------|---------|-----|
| firebase_core | ^3.8.1 | Inicialización Firebase |
| firebase_messaging | ^15.1.6 | FCM client |
| flutter_local_notifications | ^18.0.1 | Mostrar en foreground |

## Limitaciones Conocidas

1. **iOS Simulator**: No soporta push notifications (usar dispositivo real)
2. **Rate limits FCM**: 1000 mensajes/min por proyecto (suficiente para GPG)
3. **Token refresh**: FCM puede cambiar tokens; el cliente lo maneja automáticamente
