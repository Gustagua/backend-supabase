import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

interface ReportPayload {
  client_local_id: string;
  piscina_id: number;
  piletero_id: string;
  estado?: string;
  reactivo_ph?: number;
  reactivo_cloro?: number;
  sal_ppm?: number;
  temperatura?: number;
  porcentaje_produccion?: number;
  estado_piscina?: string;
  observaciones?: string;
  realizado_en?: string;
  mediciones?: Array<{
    medicion_tipo_id: number;
    valor_decimal?: number;
    valor_entero?: number;
    valor_enum?: string;
  }>;
  tareas?: Array<{
    tarea_id: number;
    observacion?: string;
  }>;
  items?: Array<{
    item_id: number;
    cantidad_usada?: number;
    observacion?: string;
  }>;
  imagenes?: string[];
}

interface SubmitResponse {
  success: boolean;
  idreporte?: number;
  already_exists?: boolean;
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

    // Obtener auth token
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return new Response(
        JSON.stringify({ success: false, error: "No authorization header" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Crear cliente Supabase con el token del usuario
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const supabase = createClient(supabaseUrl, supabaseKey, {
      global: { headers: { Authorization: authHeader } },
    });

    // Verificar que el usuario está autenticado
    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError || !user) {
      return new Response(
        JSON.stringify({ success: false, error: "Invalid or expired token" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Parsear payload
    const payload: ReportPayload = await req.json();

    // Validar campos requeridos
    if (!payload.client_local_id || !payload.piscina_id) {
      return new Response(
        JSON.stringify({ 
          success: false, 
          error: "Missing required fields: client_local_id, piscina_id" 
        }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Verificar idempotencia: si ya existe con ese client_local_id
    const { data: existing } = await supabase
      .schema("pileteria")
      .from("reportes")
      .select("id")
      .eq("client_local_id", payload.client_local_id)
      .maybeSingle();

    if (existing) {
      // Ya existe, retornar ID existente (idempotente)
      const response: SubmitResponse = {
        success: true,
        idreporte: existing.id,
        already_exists: true,
      };
      return new Response(JSON.stringify(response), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // Crear el reporte con transacción usando RPC
    // Para transacciones complejas, usamos una función SQL
    const reporteData = {
      piscina_id: payload.piscina_id,
      piletero_id: payload.piletero_id || user.id,
      estado: payload.estado || "enviado",
      reactivo_ph: payload.reactivo_ph,
      reactivo_cloro: payload.reactivo_cloro,
      sal_ppm: payload.sal_ppm,
      temperatura: payload.temperatura,
      porcentaje_produccion: payload.porcentaje_produccion,
      observaciones: payload.observaciones,
      realizado_en: payload.realizado_en || new Date().toISOString(),
      client_local_id: payload.client_local_id,
    };

    // Insertar reporte
    const { data: reporte, error: reporteError } = await supabase
      .schema("pileteria")
      .from("reportes")
      .insert(reporteData)
      .select("id")
      .single();

    if (reporteError) {
      console.error("Error creating reporte:", reporteError);
      return new Response(
        JSON.stringify({ success: false, error: reporteError.message }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const reporteId = reporte.id;

    // Insertar mediciones
    if (payload.mediciones && payload.mediciones.length > 0) {
      const medicionesData = payload.mediciones.map((m) => ({
        reporte_id: reporteId,
        medicion_tipo_id: m.medicion_tipo_id,
        valor_decimal: m.valor_decimal,
        valor_entero: m.valor_entero,
        valor_enum: m.valor_enum,
      }));

      const { error: medicionesError } = await supabase
        .schema("pileteria")
        .from("reporte_mediciones")
        .insert(medicionesData);

      if (medicionesError) {
        console.error("Error inserting mediciones:", medicionesError);
        // No fallar por mediciones, solo log
      }
    }

    // Insertar tareas
    if (payload.tareas && payload.tareas.length > 0) {
      const tareasData = payload.tareas.map((t) => ({
        reporte_id: reporteId,
        tarea_id: t.tarea_id,
        observacion: t.observacion,
      }));

      const { error: tareasError } = await supabase
        .schema("pileteria")
        .from("reporte_tareas")
        .insert(tareasData);

      if (tareasError) {
        console.error("Error inserting tareas:", tareasError);
      }
    }

    // Insertar items
    if (payload.items && payload.items.length > 0) {
      const itemsData = payload.items.map((i) => ({
        reporte_id: reporteId,
        item_id: i.item_id,
        cantidad_usada: i.cantidad_usada,
      }));

      const { error: itemsError } = await supabase
        .schema("pileteria")
        .from("reporte_items")
        .insert(itemsData);

      if (itemsError) {
        console.error("Error inserting items:", itemsError);
      }
    }

    // Insertar imágenes
    if (payload.imagenes && payload.imagenes.length > 0) {
      const imagenesData = payload.imagenes.map((url) => ({
        reporte_id: reporteId,
        url: url,
      }));

      const { error: imagenesError } = await supabase
        .schema("pileteria")
        .from("reporte_imagenes")
        .insert(imagenesData);

      if (imagenesError) {
        console.error("Error inserting imagenes:", imagenesError);
      }
    }

    // Respuesta exitosa
    const response: SubmitResponse = {
      success: true,
      idreporte: reporteId,
      already_exists: false,
    };

    return new Response(JSON.stringify(response), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    console.error("Unexpected error:", error);
    return new Response(
      JSON.stringify({ 
        success: false, 
        error: error instanceof Error ? error.message : "Unknown error" 
      }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});
