import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { crearHandler } from './handler.ts';

const url = () => Deno.env.get('SUPABASE_URL') ?? '';

const clienteDeUsuario = (authHeader: string) =>
  createClient(url(), Deno.env.get('SUPABASE_ANON_KEY') ?? '', {
    global: { headers: { Authorization: authHeader } },
  });

Deno.serve(crearHandler({
  async getUser(authHeader) {
    const { data: { user }, error } = await clienteDeUsuario(authHeader).auth.getUser();
    return error || !user ? null : { id: user.id };
  },

  async esAdmin(authHeader) {
    const { data, error } = await clienteDeUsuario(authHeader).rpc('has_any_role', {
      role_codes: ['admin'],
    });
    if (error) {
      console.error('create-worker: has_any_role falló:', error.message);
      return null;
    }
    return data === true;
  },

  async crear(input, creadoPor) {
    // Cliente con service_role para crear usuarios: solo se llega acá siendo admin.
    const admin = createClient(url(), Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '', {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    // 1. Usuario en auth.users
    const { data: authData, error: authError } = await admin.auth.admin.createUser({
      email: input.email,
      password: input.password,
      email_confirm: true,
    });
    if (authError || !authData.user) {
      return { ok: false, error: authError?.message ?? 'Error creando usuario', status: 400 };
    }
    const userId = authData.user.id;

    // Deshace todo: el perfil, los roles y las cuentas caen por ON DELETE CASCADE.
    const rollback = async (error: string) => {
      await admin.auth.admin.deleteUser(userId);
      return { ok: false as const, error, status: 500 };
    };

    // 2. Perfil
    const { error: profileError } = await admin.schema('worker').from('profiles').insert({
      id: userId,
      nombre: input.nombre,
      apellido: input.apellido,
      email: input.email,
      telefono: input.telefono,
      activo: true,
    });
    if (profileError) {
      await admin.auth.admin.deleteUser(userId);
      return { ok: false, error: `Error creando perfil: ${profileError.message}`, status: 400 };
    }

    // 3. Roles (ya validados contra la lista permitida)
    if (input.roles.length > 0) {
      const { data: rolesData, error: rolesError } = await admin
        .schema('worker')
        .from('roles')
        .select('id, codigo')
        .in('codigo', input.roles)
        .eq('activo', true);
      if (rolesError || !rolesData || rolesData.length !== input.roles.length) {
        return rollback('No se pudieron resolver los roles pedidos; no se creó el trabajador');
      }
      const { error: urError } = await admin.schema('worker').from('user_roles').insert(
        rolesData.map((r: { id: number }) => ({
          user_id: userId,
          role_id: r.id,
          granted_by: creadoPor,
        })),
      );
      if (urError) return rollback('No se pudieron asignar los roles; no se creó el trabajador');
    }

    // 4. Cuentas
    if (input.cuentas.length > 0) {
      const { error: ucError } = await admin.schema('worker').from('user_cuentas').insert(
        input.cuentas.map((cuentaId) => ({
          user_id: userId,
          cuenta_id: cuentaId,
          es_principal: false,
        })),
      );
      if (ucError) return rollback('No se pudieron asignar las cuentas; no se creó el trabajador');
    }

    return { ok: true, userId };
  },
}));
