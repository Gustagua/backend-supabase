/**
 * NOTIFICATIONS INBOX - Lectura de notificaciones inapp
 * 
 * API para que los usuarios lean y gestionen sus notificaciones.
 * Usado por las apps Flutter para mostrar el inbox de notificaciones.
 * 
 * Endpoints:
 *   GET  /notifications-inbox           - Listar notificaciones del usuario
 *   GET  /notifications-inbox/unread    - Contar no leídas
 *   POST /notifications-inbox/read      - Marcar como leída(s)
 *   POST /notifications-inbox/read-all  - Marcar todas como leídas
 *   DELETE /notifications-inbox/:id     - Eliminar notificación
 * 
 * Autenticación: Requiere JWT del usuario (no service key)
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { reportError } from "../_shared/error-reporter.ts";
import { CODIGO_CUENTA_DESACTIVADA, consultarCuentaActiva } from "../_shared/cuenta_activa.ts";
import { conCors } from "../_shared/cors.ts";
import { leerCuerpo, validar } from "../_shared/validation.ts";
import { listaQuerySchema, marcarLeidasSchema } from "./schema.ts";

// ============================================================================
// TYPES
// ============================================================================

interface NotificationItem {
  id: number;
  title: string;
  body: string;
  priority: string;
  category: string | null;
  action_url: string | null;
  data: Record<string, unknown>;
  read_at: string | null;
  created_at: string;
}

interface InboxResponse {
  success: boolean;
  notifications?: NotificationItem[];
  unread_count?: number;
  total?: number;
  error?: string;
}

// ============================================================================
// CORS
// ============================================================================

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30).
const corsHeaders = {
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// HELPERS
// ============================================================================

function jsonResponse(data: unknown, status = 200): Response {
  return new Response(
    JSON.stringify(data),
    { status, headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

function errorResponse(message: string, status = 400): Response {
  return jsonResponse({ success: false, error: message }, status);
}

// ============================================================================
// HANDLERS
// ============================================================================

/**
 * Listar notificaciones del usuario autenticado.
 * 
 * Query params:
 *   - limit: número máximo (default 20, max 100)
 *   - offset: paginación
 *   - unread_only: solo no leídas
 *   - category: filtrar por categoría
 */
async function handleList(req: Request, userId: string): Promise<Response> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  const url = new URL(req.url);
  const paginacion = validar(listaQuerySchema, {
    limit: url.searchParams.get("limit") || undefined,
    offset: url.searchParams.get("offset") || undefined,
  });
  if (!paginacion.ok) {
    return errorResponse(paginacion.error);
  }
  const { limit, offset } = paginacion.value;
  const unreadOnly = url.searchParams.get("unread_only") === "true";
  const category = url.searchParams.get("category");
  
  // Construir query
  let query = supabase
    .schema("notifications")
    .from("notifications")
    .select("id, title, body, priority, category, action_url, data, read_at, created_at", { count: "exact" })
    .eq("recipient_id", userId)
    .contains("channels", ["inapp"]) // Solo notificaciones con canal inapp
    .order("created_at", { ascending: false })
    .range(offset, offset + limit - 1);
  
  if (unreadOnly) {
    query = query.is("read_at", null);
  }
  
  if (category) {
    query = query.eq("category", category);
  }
  
  const { data: notifications, count, error } = await query;
  
  if (error) {
    console.error("Error fetching notifications:", error);
    return errorResponse(error.message, 500);
  }
  
  // Contar no leídas
  const { count: unreadCount } = await supabase
    .schema("notifications")
    .from("notifications")
    .select("*", { count: "exact", head: true })
    .eq("recipient_id", userId)
    .contains("channels", ["inapp"])
    .is("read_at", null);
  
  return jsonResponse({
    success: true,
    notifications: notifications || [],
    unread_count: unreadCount || 0,
    total: count || 0,
  });
}

/**
 * Obtener conteo de no leídas (lightweight endpoint para badges).
 */
async function handleUnreadCount(userId: string): Promise<Response> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  const { count, error } = await supabase
    .schema("notifications")
    .from("notifications")
    .select("*", { count: "exact", head: true })
    .eq("recipient_id", userId)
    .contains("channels", ["inapp"])
    .is("read_at", null);
  
  if (error) {
    return errorResponse(error.message, 500);
  }
  
  return jsonResponse({
    success: true,
    unread_count: count || 0,
  });
}

/**
 * Marcar notificación(es) como leída(s).
 * 
 * Body: { ids: [1, 2, 3] } o { id: 1 }
 */
async function handleMarkRead(req: Request, userId: string): Promise<Response> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  const cuerpo = await leerCuerpo(req, marcarLeidasSchema);
  if (!cuerpo.ok) {
    return errorResponse(cuerpo.error);
  }
  const { ids } = cuerpo.value;
  
  const { error, count } = await supabase
    .schema("notifications")
    .from("notifications")
    .update({ read_at: new Date().toISOString() })
    .eq("recipient_id", userId)
    .in("id", ids)
    .is("read_at", null); // Solo actualizar las que no están leídas
  
  if (error) {
    return errorResponse(error.message, 500);
  }
  
  return jsonResponse({
    success: true,
    marked_read: count || 0,
  });
}

/**
 * Marcar todas las notificaciones como leídas.
 */
async function handleMarkAllRead(userId: string): Promise<Response> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  const { error, count } = await supabase
    .schema("notifications")
    .from("notifications")
    .update({ read_at: new Date().toISOString() })
    .eq("recipient_id", userId)
    .contains("channels", ["inapp"])
    .is("read_at", null);
  
  if (error) {
    return errorResponse(error.message, 500);
  }
  
  return jsonResponse({
    success: true,
    marked_read: count || 0,
  });
}

/**
 * Eliminar una notificación (soft delete: marcar como dismissed).
 */
async function handleDelete(notificationId: number, userId: string): Promise<Response> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  // En lugar de borrar, actualizamos un campo dismissed_at
  // Esto permite auditoría y recuperación
  const { error, count } = await supabase
    .schema("notifications")
    .from("notifications")
    .update({ 
      dismissed_at: new Date().toISOString(),
      read_at: new Date().toISOString(), // También marcar como leída
    })
    .eq("id", notificationId)
    .eq("recipient_id", userId); // Seguridad: solo el dueño puede eliminar
  
  if (error) {
    return errorResponse(error.message, 500);
  }
  
  if (count === 0) {
    return errorResponse("Notification not found or not owned by user", 404);
  }
  
  return jsonResponse({ success: true });
}

// ============================================================================
// MAIN HANDLER
// ============================================================================

Deno.serve(conCors(async (req: Request) => {
  // CORS
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  
  // Extraer JWT del header Authorization
  const authHeader = req.headers.get("Authorization");
  if (!authHeader || !authHeader.startsWith("Bearer ")) {
    return errorResponse("Missing or invalid Authorization header", 401);
  }
  
  const jwt = authHeader.replace("Bearer ", "");
  
  // Verificar JWT y obtener user_id
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
  const supabaseAuth = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: `Bearer ${jwt}` } },
  });
  
  const { data: { user }, error: authError } = await supabaseAuth.auth.getUser();
  
  if (authError || !user) {
    return errorResponse("Invalid or expired token", 401);
  }
  
  const userId = user.id;

  // Cuenta desactivada (#103): las consultas de abajo van con la service role, que salta la RLS.
  try {
    if (!(await consultarCuentaActiva(supabaseAuth))) {
      return errorResponse(CODIGO_CUENTA_DESACTIVADA, 403);
    }
  } catch (error) {
    console.error("cuenta_activa error:", error);
    await reportError(error, { function: 'notifications-inbox', req });
    return errorResponse("Internal error", 500);
  }
  
  // Routing
  const url = new URL(req.url);
  const pathParts = url.pathname.split("/").filter(Boolean);
  const endpoint = pathParts[pathParts.length - 1] || "";
  
  try {
    // GET /notifications-inbox
    if (req.method === "GET" && (endpoint === "notifications-inbox" || endpoint === "")) {
      return await handleList(req, userId);
    }
    
    // GET /notifications-inbox/unread
    if (req.method === "GET" && endpoint === "unread") {
      return await handleUnreadCount(userId);
    }
    
    // POST /notifications-inbox/read
    if (req.method === "POST" && endpoint === "read") {
      return await handleMarkRead(req, userId);
    }
    
    // POST /notifications-inbox/read-all
    if (req.method === "POST" && endpoint === "read-all") {
      return await handleMarkAllRead(userId);
    }
    
    // DELETE /notifications-inbox/:id
    if (req.method === "DELETE" && !isNaN(parseInt(endpoint))) {
      return await handleDelete(parseInt(endpoint), userId);
    }
    
    return errorResponse(`Unknown endpoint: ${endpoint}`, 404);
    
  } catch (error) {
    console.error("Handler error:", error);
    await reportError(error, { function: 'notifications-inbox', req });
    return errorResponse(
      error instanceof Error ? error.message : "Internal error",
      500
    );
  }
}));
