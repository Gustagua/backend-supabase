// Tests de la lógica pura de check-overdue-tasks (issue #51). Sin red ni Supabase.
import assert from 'node:assert/strict';
import type { NotificationRule, OverdueTask } from '../_shared/notification-types.ts';
import { avisadoDesde, findApplicableRule, getPriorityFromDays, getRecipientIds, repetirCadaHoras } from './overdue.ts';

const REGLAS: NotificationRule[] = [
  { dias_atraso_min: 1, dias_atraso_max: 2, destinatarios: ['piletero'], canales: ['inapp'], repetir_cada_horas: 24 },
  {
    dias_atraso_min: 3,
    dias_atraso_max: 6,
    destinatarios: ['piletero', 'supervisor'],
    canales: ['inapp', 'whatsapp'],
    repetir_cada_horas: 12,
  },
  {
    dias_atraso_min: 7,
    dias_atraso_max: null,
    destinatarios: ['piletero', 'supervisor', 'admin'],
    canales: ['inapp', 'whatsapp', 'email'],
    repetir_cada_horas: null,
  },
];

const tarea = (cambios: Partial<OverdueTask> = {}): OverdueTask => ({
  tarea_piscina_id: 1,
  tarea_id: 1,
  tarea_nombre: 'Barrefondo',
  piscina_id: 1,
  piscina_nombre: 'Principal',
  cuenta_id: 'c1',
  cuenta_nombre: 'Hotel',
  tipo_frecuencia: 'cada_x_dias',
  obligatorio: false,
  ultima_ejecucion: null,
  dias_atraso: 1,
  prioridad: null,
  notificacion_enabled: true,
  notificacion_reglas: REGLAS,
  piletero_ids: ['p1', 'p2'],
  supervisor_ids: ['s1'],
  admin_ids: ['a1', 'p1'],
  ...cambios,
});

Deno.test('findApplicableRule: elige la regla por días de atraso', () => {
  assert.equal(findApplicableRule(tarea({ dias_atraso: 1 }))?.dias_atraso_min, 1);
  assert.equal(findApplicableRule(tarea({ dias_atraso: 2 }))?.dias_atraso_min, 1);
  assert.equal(findApplicableRule(tarea({ dias_atraso: 3 }))?.dias_atraso_min, 3);
  assert.equal(findApplicableRule(tarea({ dias_atraso: 6 }))?.dias_atraso_min, 3);
  assert.equal(findApplicableRule(tarea({ dias_atraso: 7 }))?.dias_atraso_min, 7);
  // «Nunca hecha»: la función SQL devuelve 999 y cae en la regla abierta.
  assert.equal(findApplicableRule(tarea({ dias_atraso: 999 }))?.dias_atraso_min, 7);
});

Deno.test('findApplicableRule: sin regla si no aplica o la config está apagada o rota', () => {
  assert.equal(findApplicableRule(tarea({ dias_atraso: 0 })), null);
  assert.equal(findApplicableRule(tarea({ notificacion_enabled: false })), null);
  assert.equal(findApplicableRule(tarea({ notificacion_reglas: [] })), null);
  assert.equal(findApplicableRule(tarea({ notificacion_reglas: null as unknown as NotificationRule[] })), null);
  assert.equal(findApplicableRule(tarea({ notificacion_reglas: { a: 1 } as unknown as NotificationRule[] })), null);
});

Deno.test('findApplicableRule: una regla mal armada se ignora y no tira la corrida', () => {
  const rotas = [
    null,
    'texto',
    { dias_atraso_min: 'uno', dias_atraso_max: null, destinatarios: ['piletero'], canales: ['inapp'] },
    { dias_atraso_min: 1, dias_atraso_max: null, canales: ['inapp'] },
    { dias_atraso_min: 1, dias_atraso_max: null, destinatarios: ['piletero'] },
    ...REGLAS,
  ] as unknown as NotificationRule[];
  assert.equal(findApplicableRule(tarea({ notificacion_reglas: rotas, dias_atraso: 4 }))?.dias_atraso_min, 3);
});

Deno.test('findApplicableRule: dias_atraso_max ausente cuenta como sin tope', () => {
  const sinTope = [{ dias_atraso_min: 2, destinatarios: ['piletero'], canales: ['inapp'] }] as unknown as NotificationRule[];
  assert.equal(findApplicableRule(tarea({ notificacion_reglas: sinTope, dias_atraso: 50 }))?.dias_atraso_min, 2);
});

Deno.test('días de atraso desde el vencimiento (#82): el escalamiento cuenta días reales de retraso', () => {
  // `dias_atraso` ya viene de la base como «días pasados desde que venció» (hoy − (última ejecución + período)):
  //   semanal hecha hace 8 días → 1, diaria hecha anteayer → 1, cada 2 semanas hecha hace 15 → 1, mensual vencida hace 1 día → 1.
  // Hecha en el último período (diaria hecha ayer → 0) no figura entre las atrasadas, y si llegara con 0 no hay regla.
  assert.equal(findApplicableRule(tarea({ dias_atraso: 0 })), null);
  assert.equal(getPriorityFromDays(0), 'low');

  // Semanal: venció hace 1 día (hecha hace 8) → primera regla; hace 3 (hecha hace 10) → segunda; hace 7 (hecha hace 14) → tercera.
  const semanal = (diasHecha: number) => tarea({ tipo_frecuencia: 'semanal', dias_atraso: diasHecha - 7 });
  assert.equal(findApplicableRule(semanal(8))?.dias_atraso_min, 1);
  assert.equal(getPriorityFromDays(semanal(8).dias_atraso), 'normal');
  assert.equal(findApplicableRule(semanal(9))?.dias_atraso_min, 1);
  assert.equal(findApplicableRule(semanal(10))?.dias_atraso_min, 3);
  assert.equal(getPriorityFromDays(semanal(10).dias_atraso), 'high');
  assert.equal(findApplicableRule(semanal(13))?.dias_atraso_min, 3);
  assert.equal(findApplicableRule(semanal(14))?.dias_atraso_min, 7);
  assert.equal(getPriorityFromDays(semanal(14).dias_atraso), 'critical');

  // Diaria: hecha anteayer → 1 día de atraso → primera regla (antes, hecha ayer ya contaba como 1).
  assert.equal(findApplicableRule(tarea({ tipo_frecuencia: 'diaria', dias_atraso: 1 }))?.dias_atraso_min, 1);
});

Deno.test('getRecipientIds: une los roles de la regla sin repetir', () => {
  const t = tarea();
  assert.deepEqual(getRecipientIds(t, ['piletero']), ['p1', 'p2']);
  assert.deepEqual(getRecipientIds(t, ['piletero', 'supervisor']), ['p1', 'p2', 's1']);
  // 'p1' es piletero y admin: se avisa una sola vez.
  assert.deepEqual(getRecipientIds(t, ['piletero', 'supervisor', 'admin']), ['p1', 'p2', 's1', 'a1']);
});

Deno.test('getRecipientIds: listas ausentes, vacías o con huecos y roles desconocidos', () => {
  const t = tarea({
    piletero_ids: null as unknown as string[],
    supervisor_ids: ['', 's1'],
    admin_ids: undefined as unknown as string[],
  });
  assert.deepEqual(getRecipientIds(t, ['piletero', 'supervisor', 'admin']), ['s1']);
  assert.deepEqual(getRecipientIds(t, ['cliente' as never]), []);
});

Deno.test('getPriorityFromDays', () => {
  assert.equal(getPriorityFromDays(0), 'low');
  assert.equal(getPriorityFromDays(1), 'normal');
  assert.equal(getPriorityFromDays(2), 'normal');
  assert.equal(getPriorityFromDays(3), 'high');
  assert.equal(getPriorityFromDays(6), 'high');
  assert.equal(getPriorityFromDays(7), 'critical');
  assert.equal(getPriorityFromDays(999), 'critical');
});

Deno.test('repetirCadaHoras: número, null y valores raros', () => {
  const con = (v: unknown) => repetirCadaHoras({ ...REGLAS[0], repetir_cada_horas: v as number });
  assert.equal(con(24), 24);
  assert.equal(con(0), 0);
  assert.equal(con(null), null);
  assert.equal(con(undefined), null);
  assert.equal(con('12'), 12); // el JSONB puede traer el número como texto
  assert.equal(con('doce'), null);
  assert.equal(con(-5), null);
  assert.equal(con(Number.NaN), null);
});

const AHORA = new Date('2026-12-21T12:00:00Z');

Deno.test('avisadoDesde: con repetir_cada_horas cuenta solo la ventana', () => {
  const regla = REGLAS[0]; // 24 h
  assert.equal(avisadoDesde(regla, null, AHORA).toISOString(), '2026-12-20T12:00:00.000Z');
  // Última ejecución vieja: manda la ventana.
  assert.equal(avisadoDesde(regla, '2026-12-01T10:00:00Z', AHORA).toISOString(), '2026-12-20T12:00:00.000Z');
  // Distinta ventana por regla.
  assert.equal(avisadoDesde(REGLAS[1], null, AHORA).toISOString(), '2026-12-21T00:00:00.000Z');
});

Deno.test('avisadoDesde: los avisos de antes de la última ejecución no cuentan', () => {
  // Se hizo hace 2 horas; la ventana de 24 h llegaría a ayer, pero lo anterior a la ejecución es de otro atraso.
  assert.equal(avisadoDesde(REGLAS[0], '2026-12-21T10:00:00Z', AHORA).toISOString(), '2026-12-21T10:00:00.000Z');
});

Deno.test('avisadoDesde: «solo una vez» cuenta todo el atraso actual', () => {
  const unaVez = REGLAS[2];
  assert.equal(avisadoDesde(unaVez, '2026-12-05T09:30:00Z', AHORA).toISOString(), '2026-12-05T09:30:00.000Z');
  // Nunca hecha: cuenta todo lo que haya.
  assert.equal(avisadoDesde(unaVez, null, AHORA).getTime(), 0);
  // Fecha ilegible: se trata como nunca hecha (no rompe).
  assert.equal(avisadoDesde(unaVez, 'no-es-fecha', AHORA).getTime(), 0);
});

Deno.test('avisadoDesde: repetir_cada_horas = 0 avisa en cada corrida', () => {
  const cero = { ...REGLAS[0], repetir_cada_horas: 0 };
  assert.equal(avisadoDesde(cero, null, AHORA).getTime(), AHORA.getTime());
});
