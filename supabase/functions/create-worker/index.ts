import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

interface CreateWorkerPayload {
  email: string;
  password: string;
  nombre: string;
  apellido?: string;
  telefono?: string;
  roles?: string[];  // códigos de roles: 'piletero', 'admin', etc.
  cuentas?: string[]; // UUIDs de cuentas a asignar
}

interface CreateWorkerResponse {
  success: boolean;
  user_id?: string;
  error?: string;
}

Deno.serve(async (req: Request) => {
  // Handle CORS preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    // Verificar método
    if (req.method !== "POST") {
      return new Response(
        JSON.stringify({ success: false, error: "Method not allowed" }),
        { status: 405, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Obtener auth token del usuario que hace la petición
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return new Response(
        JSON.stringify({ success: false, error: "No authorization header" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Verificar que el usuario tenga permisos (admin)
    const userClient = createClient(
      Deno.env.get("SUPABASE_URL") ?? "",
      Deno.env.get("SUPABASE_ANON_KEY") ?? "",
      { global: { headers: { Authorization: authHeader } } }
    );

    const { data: { user }, error: userError } = await userClient.auth.getUser();
    if (userError || !user) {
      return new Response(
        JSON.stringify({ success: false, error: "Invalid token" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Verificar que sea admin (o supervisor)
    // TODO: Implementar verificación de roles si se requiere
    // Por ahora cualquier usuario autenticado puede crear trabajadores

    // Parsear payload
    const payload: CreateWorkerPayload = await req.json();
    
    // Validaciones básicas
    if (!payload.email || !payload.password || !payload.nombre) {
      return new Response(
        JSON.stringify({ success: false, error: "email, password y nombre son requeridos" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Cliente admin con service_role para crear usuarios
    const adminClient = createClient(
      Deno.env.get("SUPABASE_URL") ?? "",
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
      { auth: { autoRefreshToken: false, persistSession: false } }
    );

    // 1. Crear usuario en auth.users
    const { data: authData, error: authError } = await adminClient.auth.admin.createUser({
      email: payload.email,
      password: payload.password,
      email_confirm: true, // Confirmar email automáticamente
    });

    if (authError || !authData.user) {
      return new Response(
        JSON.stringify({ success: false, error: authError?.message ?? "Error creando usuario" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const newUserId = authData.user.id;

    // 2. Crear perfil en worker.profiles
    const { error: profileError } = await adminClient
      .schema("worker")
      .from("profiles")
      .insert({
        id: newUserId,
        nombre: payload.nombre,
        apellido: payload.apellido || null,
        email: payload.email,
        telefono: payload.telefono || null,
        activo: true,
      });

    if (profileError) {
      // Si falla el perfil, intentar eliminar el usuario de auth
      await adminClient.auth.admin.deleteUser(newUserId);
      return new Response(
        JSON.stringify({ success: false, error: `Error creando perfil: ${profileError.message}` }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // 3. Asignar roles si se especificaron
    if (payload.roles && payload.roles.length > 0) {
      // Obtener IDs de roles por código
      const { data: rolesData, error: rolesError } = await adminClient
        .schema("worker")
        .from("roles")
        .select("id, codigo")
        .in("codigo", payload.roles);

      if (!rolesError && rolesData && rolesData.length > 0) {
        const roleInserts = rolesData.map((role: { id: number }) => ({
          user_id: newUserId,
          role_id: role.id,
          granted_by: user.id,
        }));

        await adminClient
          .schema("worker")
          .from("user_roles")
          .insert(roleInserts);
      }
    }

    // 4. Asignar cuentas si se especificaron
    if (payload.cuentas && payload.cuentas.length > 0) {
      const cuentaInserts = payload.cuentas.map((cuentaId: string) => ({
        user_id: newUserId,
        cuenta_id: cuentaId,
        es_principal: false,
      }));

      await adminClient
        .schema("worker")
        .from("user_cuentas")
        .insert(cuentaInserts);
    }

    const response: CreateWorkerResponse = {
      success: true,
      user_id: newUserId,
    };

    return new Response(
      JSON.stringify(response),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );

  } catch (error) {
    console.error("Error en create-worker:", error);
    return new Response(
      JSON.stringify({ success: false, error: String(error) }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});
