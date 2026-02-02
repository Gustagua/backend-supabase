# Configuración de Firebase para Push Notifications

## Paso 1: Crear proyecto en Firebase Console

1. Ir a [Firebase Console](https://console.firebase.google.com)
2. Click en "Add project" o "Agregar proyecto"
3. Nombre: `gustagua-gpg` (o el que prefieras)
4. Deshabilitar Google Analytics (opcional para desarrollo)
5. Crear proyecto

## Paso 2: Agregar app Android

1. En el proyecto, click en el ícono de Android
2. Completar:
   - Package name: `com.gustagua.gpg`
   - App nickname: `GPGustagua Android`
   - SHA-1: (opcional, requerido para Google Sign-In)
3. Descargar `google-services.json`
4. Colocar en: `apps/pileteria/gpg-mobile/android/app/google-services.json`

## Paso 3: Agregar app iOS

1. En el proyecto, click en el ícono de iOS
2. Completar:
   - Bundle ID: `com.gustagua.gpg`
   - App nickname: `GPGustagua iOS`
3. Descargar `GoogleService-Info.plist`
4. Colocar en: `apps/pileteria/gpg-mobile/ios/Runner/GoogleService-Info.plist`
5. En Xcode, verificar que el archivo esté agregado al target Runner

## Paso 4: Configurar APNs (iOS)

Para que push funcione en iOS:

1. En [Apple Developer Portal](https://developer.apple.com):
   - Ir a Certificates, Identifiers & Profiles
   - Keys → Create new key
   - Habilitar "Apple Push Notifications service (APNs)"
   - Descargar el archivo .p8

2. En Firebase Console:
   - Project Settings → Cloud Messaging
   - iOS app → APNs Authentication Key
   - Upload el archivo .p8
   - Ingresar Key ID y Team ID

## Paso 5: Crear Service Account para Backend

1. En Firebase Console → Project Settings → Service accounts
2. Click en "Generate new private key"
3. Se descarga un JSON con las credenciales

## Paso 6: Configurar Secrets en Supabase

### Desarrollo local

```powershell
# En el directorio del proyecto
cd supabase

# Configurar project ID
supabase secrets set FCM_PROJECT_ID=gustagua-gpg

# Configurar service account (todo en una línea, escapar comillas)
$json = Get-Content path\to\service-account.json -Raw
supabase secrets set FCM_SERVICE_ACCOUNT=$json
```

### Producción

1. Ir a [Supabase Dashboard](https://app.supabase.com)
2. Seleccionar proyecto
3. Settings → Edge Functions → Secrets
4. Agregar:
   - `FCM_PROJECT_ID`: ID del proyecto Firebase
   - `FCM_SERVICE_ACCOUNT`: Contenido completo del JSON del service account

## Paso 7: Verificar configuración

### Test Android

```bash
cd apps/pileteria/gpg-mobile
flutter run -d android
```

En la app:
1. Hacer login
2. Revisar logs por "FCM token obtained"
3. Verificar en Supabase que el token se guardó en `notifications.user_preferences`

### Test iOS (requiere dispositivo real)

```bash
flutter run -d ios
```

El simulador de iOS no soporta push notifications.

## Troubleshooting

### Error: "No google-services.json found"
- Verificar que el archivo existe en `android/app/google-services.json`
- Ejecutar `flutter clean && flutter pub get`

### Error: "Firebase not configured for iOS"
- Verificar que `GoogleService-Info.plist` existe en `ios/Runner/`
- En Xcode, verificar que el archivo está en "Copy Bundle Resources"

### Error: "FCM not configured" en logs del backend
- Verificar que los secrets `FCM_PROJECT_ID` y `FCM_SERVICE_ACCOUNT` están configurados
- Verificar que el JSON del service account es válido

### Push no llega en iOS
- Verificar APNs key en Firebase Console
- Verificar que `remote-notification` está en UIBackgroundModes de Info.plist
- Usar dispositivo real (simulador no soporta push)

### Token no se guarda en Supabase
- Verificar que el usuario está autenticado
- Revisar RLS policies en `notifications.user_preferences`
- Revisar logs de error en el cliente
