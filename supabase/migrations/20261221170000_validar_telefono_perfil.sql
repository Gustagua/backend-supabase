-- =============================================================================
-- Migración: validar el teléfono del perfil (issue backend-supabase#94)
-- Origen: QA de front-pileteria-supervisores-web#39 (PR #51), P1. Decisión del orquestador (21/12/2026), por el mapa
-- de decisiones (validación de entradas): la misma regla que la web de supervisores.
--
-- Regla: `worker.profiles.telefono` acepta solo dígitos, espacios y los signos «+», «-», «(» y «)», con 6 a 20
-- caracteres. NULL y la cadena vacía se permiten (el teléfono es opcional). Si no, la escritura falla con
-- «El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).» (ERRCODE 23514).
--
-- Todas las escrituras de la columna pasan por el mismo disparador, así que la regla no depende del cliente:
--   · `public.update_worker_profile` (admin y supervisor de piletería),
--   · la auto-edición del perfil por PostgREST (GRANT UPDATE por columna, migración 20261218230000),
--   · el alta de `create-worker` (INSERT con service_role) y cualquier otra vía.
--
-- Los datos que ya existen no se tocan ni se validan: el disparador solo mira el teléfono cuando se inserta una
-- fila o cuando el valor CAMBIA. Un perfil con un teléfono viejo inválido se puede seguir editando en lo demás
-- (nombre, activo…); si se le cambia el teléfono, el nuevo valor sí debe cumplir la regla. (Por eso no es un
-- CHECK: un CHECK, aunque sea NOT VALID, se vuelve a evaluar en cada UPDATE de la fila.)
--
-- Reversión (solo hacia adelante; SQL para deshacerla a mano, en este orden):
--   DROP TRIGGER IF EXISTS trg_validar_telefono_perfil ON worker.profiles;
--   DROP FUNCTION IF EXISTS worker.validar_telefono_perfil();
-- =============================================================================

CREATE OR REPLACE FUNCTION worker.validar_telefono_perfil()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  -- Sin teléfono (NULL o vacío): permitido. En un UPDATE, si el valor no cambia no se valida (datos existentes).
  IF NEW.telefono IS NULL OR NEW.telefono = '' THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.telefono IS NOT DISTINCT FROM OLD.telefono THEN
    RETURN NEW;
  END IF;

  IF pg_catalog.char_length(NEW.telefono) NOT BETWEEN 6 AND 20
     OR NEW.telefono !~ '^[0-9 +()-]+$' THEN
    RAISE EXCEPTION 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

-- Función de disparador: nadie la llama a mano (los disparadores no requieren EXECUTE al dispararse).
REVOKE EXECUTE ON FUNCTION worker.validar_telefono_perfil() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION worker.validar_telefono_perfil() TO service_role;

COMMENT ON FUNCTION worker.validar_telefono_perfil() IS
  'Disparador de worker.profiles: el teléfono (si no es NULL ni vacío) solo tiene dígitos, espacios, +, - y paréntesis, de 6 a 20 caracteres. Solo valida en INSERT o cuando el valor cambia (los datos existentes no se tocan). Issue #94.';

DROP TRIGGER IF EXISTS trg_validar_telefono_perfil ON worker.profiles;
CREATE TRIGGER trg_validar_telefono_perfil
  BEFORE INSERT OR UPDATE OF telefono ON worker.profiles
  FOR EACH ROW EXECUTE FUNCTION worker.validar_telefono_perfil();
