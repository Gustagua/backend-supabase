# Edge Functions

Guía para desarrollo de Supabase Edge Functions.

## Estructura

```
supabase/functions/
├── _shared/           # Código compartido entre funciones
│   ├── cors.ts
│   └── supabase-client.ts
├── hello/
│   └── index.ts
└── main/
    └── index.ts
```

## Crear Nueva Función

```bash
# Con Supabase CLI
supabase functions new nombre-funcion

# Estructura generada
supabase/functions/nombre-funcion/
└── index.ts
```

## Anatomía de una Function

```typescript
// supabase/functions/ejemplo/index.ts
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req) => {
  // Handle CORS preflight
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  try {
    // Crear cliente Supabase con token del usuario
    const supabase = createClient(
      Deno.env.get('SUPABASE_URL') ?? '',
      Deno.env.get('SUPABASE_ANON_KEY') ?? '',
      {
        global: {
          headers: { Authorization: req.headers.get('Authorization')! },
        },
      }
    )

    // Tu lógica aquí
    const { data, error } = await supabase
      .from('tabla')
      .select('*')

    if (error) throw error

    return new Response(
      JSON.stringify(data),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    )
  } catch (error) {
    return new Response(
      JSON.stringify({ error: error.message }),
      { 
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' }
      }
    )
  }
})
```

## Testing Local

```bash
# Levantar Supabase local (si no está)
cd docker && docker compose up -d

# Servir funciones localmente
supabase functions serve

# O una función específica
supabase functions serve nombre-funcion
```

## Invocar desde Flutter

```dart
final response = await supabase.functions.invoke(
  'nombre-funcion',
  body: {'param': 'value'},
);

if (response.error != null) {
  throw response.error!;
}

final data = response.data;
```

## Variables de Entorno

### Disponibles automáticamente
- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`
- `SUPABASE_SERVICE_ROLE_KEY`

### Agregar custom
```bash
# .env.local para desarrollo
echo "MI_VARIABLE=valor" >> supabase/.env.local

# En producción (dashboard o CLI)
supabase secrets set MI_VARIABLE=valor
```

## Casos de Uso Comunes

### Lógica de negocio compleja
Cuando la lógica es demasiado compleja para RLS o triggers.

### Integraciones externas
Llamadas a APIs de terceros (pagos, notificaciones).

### Procesamiento async
Tareas que no deben bloquear la respuesta al cliente.

### Agregaciones custom
Queries complejas que no se pueden hacer eficientemente desde el cliente.

## Best Practices

1. **Siempre validar input** - No confiar en datos del cliente
2. **Usar service_role con cuidado** - Bypassa RLS
3. **Manejar errores** - Retornar mensajes útiles
4. **Loggear** - `console.log()` aparece en logs de Supabase
5. **CORS** - Siempre incluir headers CORS
6. **Idempotencia** - Diseñar para retries seguros
