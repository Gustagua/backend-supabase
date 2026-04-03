/**
 * CANAL: PUSH NOTIFICATIONS (FCM v1 HTTP API)
 * 
 * Envía push notifications via Firebase Cloud Messaging usando la API v1.
 * Requiere:
 * - FCM_SERVICE_ACCOUNT: JSON de la cuenta de servicio de Firebase (secret)
 * - FCM_PROJECT_ID: ID del proyecto de Firebase
 * - El usuario debe tener un push_token guardado en user_preferences
 * 
 * @see https://firebase.google.com/docs/cloud-messaging/migrate-v1
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { BaseChannelHandler } from "../../_shared/sendable.ts";
import { ChannelResult, NotificationPayload, Channel, Priority } from "../../_shared/notification-types.ts";

// Cache del access token para reutilizar mientras sea válido
let cachedAccessToken: { token: string; expiresAt: number } | null = null;

/**
 * Genera un JWT para autenticarse con Google OAuth2.
 */
async function createSignedJWT(serviceAccount: ServiceAccountKey): Promise<string> {
  const header = {
    alg: 'RS256',
    typ: 'JWT',
  };
  
  const now = Math.floor(Date.now() / 1000);
  const payload = {
    iss: serviceAccount.client_email,
    sub: serviceAccount.client_email,
    aud: 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: now + 3600, // 1 hora
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
  };
  
  const encodedHeader = base64UrlEncode(JSON.stringify(header));
  const encodedPayload = base64UrlEncode(JSON.stringify(payload));
  const signatureInput = `${encodedHeader}.${encodedPayload}`;
  
  // Importar la clave privada
  const privateKey = await importPrivateKey(serviceAccount.private_key);
  
  // Firmar con RS256
  const signature = await crypto.subtle.sign(
    { name: 'RSASSA-PKCS1-v1_5' },
    privateKey,
    new TextEncoder().encode(signatureInput)
  );
  
  const encodedSignature = base64UrlEncode(signature);
  
  return `${signatureInput}.${encodedSignature}`;
}

/**
 * Importa una clave privada PEM para uso con Web Crypto API.
 */
async function importPrivateKey(pem: string): Promise<CryptoKey> {
  // Limpiar el PEM
  const pemHeader = '-----BEGIN PRIVATE KEY-----';
  const pemFooter = '-----END PRIVATE KEY-----';
  const pemContents = pem
    .replace(pemHeader, '')
    .replace(pemFooter, '')
    .replace(/\s/g, '');
  
  // Decodificar base64 a ArrayBuffer
  const binaryDer = Uint8Array.from(atob(pemContents), c => c.charCodeAt(0));
  
  return crypto.subtle.importKey(
    'pkcs8',
    binaryDer,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign']
  );
}

/**
 * Codifica a base64url (sin padding).
 */
function base64UrlEncode(input: string | ArrayBuffer): string {
  let base64: string;
  if (typeof input === 'string') {
    base64 = btoa(input);
  } else {
    const bytes = new Uint8Array(input);
    let binary = '';
    for (let i = 0; i < bytes.byteLength; i++) {
      binary += String.fromCharCode(bytes[i]);
    }
    base64 = btoa(binary);
  }
  return base64.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

interface ServiceAccountKey {
  type: string;
  project_id: string;
  private_key_id: string;
  private_key: string;
  client_email: string;
  client_id: string;
  auth_uri: string;
  token_uri: string;
}

/**
 * Obtiene un access token de Google OAuth2 usando JWT.
 */
async function getAccessToken(serviceAccount: ServiceAccountKey): Promise<string> {
  // Verificar si hay token cacheado válido (con 5 min de margen)
  if (cachedAccessToken && cachedAccessToken.expiresAt > Date.now() + 300000) {
    return cachedAccessToken.token;
  }
  
  const jwt = await createSignedJWT(serviceAccount);
  
  const response = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: jwt,
    }),
  });
  
  if (!response.ok) {
    const error = await response.text();
    throw new Error(`OAuth2 token request failed: ${error}`);
  }
  
  const data = await response.json();
  
  // Cachear el token
  cachedAccessToken = {
    token: data.access_token,
    expiresAt: Date.now() + (data.expires_in * 1000),
  };
  
  return data.access_token;
}

/**
 * Mapea prioridad de Gustagua a prioridad de FCM/APNs.
 */
function mapPriority(priority?: Priority): { android: string; apns: string } {
  switch (priority) {
    case 'critical':
    case 'high':
      return { android: 'HIGH', apns: '10' };
    default:
      return { android: 'NORMAL', apns: '5' };
  }
}

export class PushHandler extends BaseChannelHandler {
  readonly channel: Channel = 'push';
  
  async send(
    supabase: SupabaseClient,
    notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    // 1. Obtener tokens push del usuario (puede tener múltiples dispositivos)
    const pushTokens = await this.getPushTokens(supabase, payload.recipient_id);
    
    if (pushTokens.length === 0) {
      return this.skipped('No push token configured');
    }
    
    // 2. Verificar configuración de FCM
    const serviceAccountB64 = Deno.env.get('FCM_SERVICE_ACCOUNT');
    const projectId = Deno.env.get('FCM_PROJECT_ID');
    
    if (!serviceAccountB64 || !projectId) {
      console.log(`[PUSH] FCM not configured. Would send to ${payload.recipient_id}: ${payload.title}`);
      return this.skipped('FCM not configured');
    }
    
    let serviceAccount: ServiceAccountKey;
    try {
      // FCM_SERVICE_ACCOUNT viene en base64 para evitar problemas con caracteres especiales
      const serviceAccountJson = atob(serviceAccountB64);
      console.log('[PUSH] Service account JSON length:', serviceAccountJson.length);
      serviceAccount = JSON.parse(serviceAccountJson);
      console.log('[PUSH] Service account loaded for project:', serviceAccount.project_id);
      console.log('[PUSH] Client email:', serviceAccount.client_email);
    } catch (e) {
      console.error('[PUSH] Invalid FCM_SERVICE_ACCOUNT (must be base64-encoded JSON):', e);
      return this.failed('Invalid FCM configuration');
    }
    
    // 3. Obtener access token de OAuth2
    let accessToken: string;
    try {
      accessToken = await getAccessToken(serviceAccount);
    } catch (err) {
      console.error('[PUSH] OAuth2 error:', err);
      return this.failed(`OAuth2 error: ${err instanceof Error ? err.message : 'Unknown'}`);
    }
    
    // 4. Enviar a todos los tokens (múltiples dispositivos)
    const fcmUrl = `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`;
    const priorities = mapPriority(payload.priority);
    
    let successCount = 0;
    let lastError: string | undefined;
    const messageIds: string[] = [];
    const invalidTokens: string[] = [];
    
    // Categorías que usan data-only push para permitir actualización in-place
    // en el dispositivo (la app controla el ID de la notificación local).
    const isDataOnly = payload.category === 'visitas';

    for (const token of pushTokens) {
      try {
        const dataPayload = {
          notification_id: notificationId.toString(),
          category: payload.category || '',
          action_url: payload.action_url || '',
          priority: payload.priority || 'normal',
          // Convertir data adicional a strings (FCM solo acepta strings)
          ...(payload.data ? Object.fromEntries(
            Object.entries(payload.data).map(([k, v]) => [k, String(v)])
          ) : {}),
          // Para data-only, incluir title/body en data para que la app los lea
          ...(isDataOnly ? { title: payload.title, body: payload.body } : {}),
        };

        const message = {
          message: {
            token: token,
            // Solo incluir notification key si NO es data-only
            ...(isDataOnly ? {} : {
              notification: {
                title: payload.title,
                body: payload.body,
              },
            }),
            data: dataPayload,
            // Configuración específica de Android
            android: {
              priority: priorities.android,
              ...(isDataOnly ? {} : {
                notification: {
                  channel_id: 'gpg_push_channel',
                  click_action: 'FLUTTER_NOTIFICATION_CLICK',
                  ...(payload.priority === 'critical' ? {
                    default_vibrate_timings: false,
                    vibrate_timings: ['0.5s', '0.5s', '0.5s'],
                  } : {}),
                },
              }),
            },
            // Configuración específica de iOS/APNs
            apns: {
              headers: {
                'apns-priority': priorities.apns,
              },
              payload: {
                aps: {
                  // Para data-only: no alert, solo content-available para despertar la app
                  ...(isDataOnly ? {
                    'content-available': 1,
                    'mutable-content': 1,
                  } : {
                    alert: {
                      title: payload.title,
                      body: payload.body,
                    },
                    sound: payload.priority === 'critical' ? 'critical' : 'default',
                    badge: 1,
                    'mutable-content': 1,
                  }),
                },
              },
            },
          },
        };
        
        const response = await fetch(fcmUrl, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Authorization': `Bearer ${accessToken}`,
          },
          body: JSON.stringify(message),
        });
        
        if (response.ok) {
          const result = await response.json();
          messageIds.push(result.name);
          successCount++;
        } else {
          const errorData = await response.json();
          const errorCode = errorData.error?.details?.[0]?.errorCode || errorData.error?.status;
          
          // Detectar tokens inválidos para limpieza
          if (errorCode === 'UNREGISTERED' || errorCode === 'INVALID_ARGUMENT') {
            invalidTokens.push(token);
            console.warn(`[PUSH] Invalid token detected for cleanup: ${token.substring(0, 20)}...`);
          }
          
          lastError = errorData.error?.message || `FCM error: ${response.status}`;
          console.error(`[PUSH] FCM error for token ${token.substring(0, 20)}...:`, lastError);
        }
      } catch (err) {
        lastError = err instanceof Error ? err.message : 'Unknown error';
        console.error(`[PUSH] Error sending to token ${token.substring(0, 20)}...:`, err);
      }
    }
    
    // 5. Limpiar tokens inválidos
    if (invalidTokens.length > 0) {
      await this.cleanupInvalidTokens(supabase, payload.recipient_id, invalidTokens);
    }
    
    // 6. Determinar resultado
    if (successCount === 0) {
      return this.failed(lastError || 'All tokens failed');
    }
    
    if (successCount < pushTokens.length) {
      // Envío parcial
      return {
        channel: this.channel,
        status: 'sent',
        provider_id: messageIds.join(','),
        error: `Sent to ${successCount}/${pushTokens.length} devices`,
      };
    }
    
    return this.success(messageIds.join(','));
  }
  
  async isConfiguredFor(supabase: SupabaseClient, userId: string): Promise<boolean> {
    const tokens = await this.getPushTokens(supabase, userId);
    return tokens.length > 0;
  }
  
  /**
   * Obtiene todos los push tokens de un usuario.
   * Soporta múltiples dispositivos.
   */
  private async getPushTokens(supabase: SupabaseClient, userId: string): Promise<string[]> {
    const { data } = await supabase
      .schema('notifications')
      .from('user_preferences')
      .select('push_token, push_tokens')
      .eq('user_id', userId)
      .single();
    
    if (!data) return [];
    
    const tokens: string[] = [];
    
    // Token único (legacy)
    if (data.push_token) {
      tokens.push(data.push_token);
    }
    
    // Array de tokens (múltiples dispositivos)
    if (Array.isArray(data.push_tokens)) {
      for (const t of data.push_tokens) {
        if (t && !tokens.includes(t)) {
          tokens.push(t);
        }
      }
    }
    
    return tokens;
  }
  
  /**
   * Elimina tokens inválidos de la DB.
   */
  private async cleanupInvalidTokens(
    supabase: SupabaseClient,
    userId: string,
    invalidTokens: string[]
  ): Promise<void> {
    try {
      // Obtener tokens actuales
      const { data } = await supabase
        .schema('notifications')
        .from('user_preferences')
        .select('push_token, push_tokens')
        .eq('user_id', userId)
        .single();
      
      if (!data) return;
      
      const updates: Record<string, unknown> = {};
      
      // Limpiar push_token si es inválido
      if (data.push_token && invalidTokens.includes(data.push_token)) {
        updates.push_token = null;
      }
      
      // Limpiar push_tokens array
      if (Array.isArray(data.push_tokens)) {
        const validTokens = (data.push_tokens as string[]).filter(
          (t: string) => !invalidTokens.includes(t)
        );
        if (validTokens.length !== data.push_tokens.length) {
          updates.push_tokens = validTokens.length > 0 ? validTokens : null;
        }
      }
      
      if (Object.keys(updates).length > 0) {
        await supabase
          .schema('notifications')
          .from('user_preferences')
          .update(updates)
          .eq('user_id', userId);
        
        console.log(`[PUSH] Cleaned up ${invalidTokens.length} invalid tokens for user ${userId}`);
      }
    } catch (err) {
      console.error('[PUSH] Error cleaning up invalid tokens:', err);
    }
  }
}

// Singleton export
export const pushHandler = new PushHandler();
