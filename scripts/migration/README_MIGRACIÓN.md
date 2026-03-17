# Migración de Datos: GMGustagua → gustagua

**Sistema completo de migración de datos desde la aplicación legada GMGustagua a la nueva arquitectura gustagua (Supabase multi-tenant).**

## 🎯 Lo que hace

- ✅ Extrae datos de GMGustagua (Supabase) en lotes
- ✅ Transforma hoteles → cuentas (1:1 individual)
- ✅ Transforma pileteros → workers (con auth.users)
- ✅ Transforma reportes y normaliza stock a 9 items
- ✅ Valida integridad referencial
- ✅ Preview (dry-run) antes de ejecutar
- ✅ Idempotencia con `client_local_id` (no crea duplicados)
- ✅ Recuperación automática si falla

## 📦 Instalación

### 1. Requisitos

- Python 3.8+
- pip

### 2. Instalar dependencias

```bash
cd scripts/migration
pip install -r requirements.txt
```

### 3. Configurar credenciales

```bash
# Copiar plantilla
cp .env.example .env

# Editar con tus credenciales (ver abajo)
nano .env
```

## ⚙️ Configuración (.env)

Edita `.env` con las URLs y keys de tus proyectos Supabase:

```bash
# ========================================================================
# BD VIEJA (Supabase - GMGustagua)
# ========================================================================

GM_SUPABASE_URL=https://bvieueuhkpkaxgvbunjl.supabase.co
GM_SUPABASE_KEY=eyJhbGc... (tu anon key)

# ========================================================================
# BD NUEVA (Supabase - gustagua)
# ========================================================================

GUSTAGUA_SUPABASE_URL=https://your-gustagua-project.supabase.co
GUSTAGUA_SUPABASE_KEY=eyJhbGc... (tu anon key)

# ========================================================================
# RESTO DE CONFIGURACIÓN (opcional)
# ========================================================================

BATCH_SIZE=500              # Tamaño de lotes
LOG_LEVEL=INFO              # DEBUG, INFO, WARNING, ERROR
```

### Dónde obtener las keys

1. **GMGustagua (BD vieja)**:
   - Ve a https://bvieueuhkpkaxgvbunjl.supabase.co
   - Settings → API
   - Copia "anon key"

2. **gustagua (BD nueva)**:
   - Ve a tu proyecto gustagua en Supabase
   - Settings → API
   - Copia "anon key"

## 🚀 Uso

### Opción 1: Migración Completa (Recomendado)

Ejecuta todas las fases automáticamente:

```bash
python migration.py full
```

Esto hará:
1. **Extract**: Lee datos de BD vieja
2. **Transform**: Convierte formato
3. **Validate**: Verifica integridad
4. **Preview**: Muestra qué se va a insertar (con confirmación)
5. **Execute**: Inserta en BD nueva
6. **Verify**: Verifica resultado

### Opción 2: Fases Individuales

```bash
# 1. Solo extraer datos (sin cambios en BD)
python migration.py extract

# 2. Extraer + Transformar
python migration.py transform

# 3. Extraer + Transformar + Validar
python migration.py validate

# 4. Previsualiizar (dry-run, sin cambios) - TÚ CONFIRMAS ANTES DE INSERTAR
python migration.py preview

# 5. Ejecutar migración (INSERTARÁ DATOS)
python migration.py execute

# 6. Verificar resultado
python migration.py verify
```

### Opción 3: Script Rápido en Bash

```bash
chmod +x quickstart.sh
./quickstart.sh install    # Instalar dependencias
./quickstart.sh preview    # Previsualiizar
./quickstart.sh execute    # Ejecutar
./quickstart.sh verify     # Verificar
```

## 📊 Estructura de la Migración

### Hoteles → Cuentas (1:1)

```
Legacy (GMGustagua):
  hotel(15 hoteles)
    ↓
Nueva (gustagua):
  clients.cuentas(15 cuentas tipo='individual')
```

### Pileteros → Workers

```
Legacy:
  piletero(42 pileteros con email y contraseña)
    ↓
Nueva:
  auth.users (42 usuarios con password temporal)
  worker.profiles (42 profilescon nombre/email/metadata)
```

*Las contraseñas temporales se generan aleatoriamente. Los pileteros deben cambiarlas al primer login.*

### Piscinas

```
Legacy:
  pileta(128 piscinas asociadas a hoteles)
    ↓
Nueva:
  pileteria.piscinas(128 piscinas asociadas a cuentas)
```

### Reportes + Mediciones

```
Legacy:
  reporte(3,456 reportes con pH/Cloro/Sal)
    ↓
Nueva:
  pileteria.reportes(3,456 reportes con estado)
  pileteria.reporte_mediciones(10,368 mediciones normalizadas)
  pileteria.reporte_items(6,912 productos)
```

### Stock (Normalizado)

```
Legacy:
  producto + marca (múltiples combinaciones)
    ↓
Nueva:
  stock.items(9 canónicos: Sal, Cloro, pH+, pH-, Alguicida...)
  Con mapeo fuzzy por nombre
```

## 📋 Ejemplo de Ejecución

```bash
$ python migration.py full

╔═════════════════════════════════════════════════════════════╗
║     Migración GMGustagua → gustagua                        ║
╚═════════════════════════════════════════════════════════════╝

============================================================
  FASE 1: EXTRACCIÓN
============================================================

Conectando a bases de datos...
✓ Conectado a Supabase (BD vieja GMGustagua): https://bvieueuhkpkaxgvbunjl.supabase.co
✓ Conectado a Supabase (BD nueva gustagua): https://your-gustagua-project.supabase.co

Extrayendo hoteles...
  ✓ 15 hoteles
Extrayendo pileteros...
  ✓ 42 pileteros
Extrayendo piletas...
  ✓ 128 piletas
Extrayendo reportes...
  ✓ 3,456 reportes
  ✓ 6,912 productos en reportes
Extrayendo imágenes...
  ✓ 2,134 imágenes

✓ Extracción completada:
  ╔═══════════════════╦══════════╗
  ║ Entidad           ║ Cantidad ║
  ╠═══════════════════╬══════════╣
  ║ Hoteles           ║       15 ║
  ║ Pileteros         ║       42 ║
  ║ Piletas           ║      128 ║
  ║ Productos         ║      147 ║
  ║ Marcas            ║        6 ║
  ║ Reportes          ║    3,456 ║
  ║ Imágenes          ║    2,134 ║
  ╚═══════════════════╩══════════╝

============================================================
  FASE 2: TRANSFORMACIÓN
============================================================

Transformando hoteles...
  ✓ 15 cuentas
Transformando pileteros...
  ✓ 42 profiles
Transformando piletas...
  ✓ 128 piscinas
Transformando reportes...
  ✓ 3,456 reportes
  ✓ 10,368 mediciones
  ✓ 6,912 items en reportes
Transformando imágenes...
  ✓ 2,134 imágenes

✓ Transformación completada:
  ╔══════════════════╦══════════╗
  ║ Entidad          ║ Cantidad ║
  ╠══════════════════╬══════════╣
  ║ Cuentas          ║       15 ║
  ║ Auth Users       ║       42 ║
  ║ Profiles         ║       42 ║
  ║ Piscinas         ║      128 ║
  ║ Reportes         ║    3,456 ║
  ║ Mediciones       ║   10,368 ║
  ║ Imágenes         ║    2,134 ║
  ║ Items Stock      ║        9 ║
  ╚══════════════════╩══════════╝

============================================================
  FASE 3: VALIDACIÓN
============================================================

Validando integridad referencial...
Validando enumerados...
Validando campos requeridos...
Validando duplicados...

✓ Validación OK
⚠ 12 advertencias
  - Stock: 5 productos sin mapeo claro (fallback a sanitizer)
  - 2 reportes sin revisor (revisor_id será NULL)

============================================================
  FASE 4: PREVIEW (DRY-RUN)
============================================================

╔═════════════════════════════════════════════════════════════╗
║     MIGRATION PREVIEW (NO CHANGES WILL BE MADE)             ║
╚═════════════════════════════════════════════════════════════╝

📊 SUMMARY
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Cuentas/Hoteles              15
  Pileteros/Usuarios           42
  Piscinas                    128
  Reportes                  3,456
    ├─ Mediciones            10,368 (3 por reporte promedio)
    └─ Productos              6,912 (2 por reporte promedio)
  Imágenes                  2,134

⚠️  WARNINGS (12)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  • Stock: 5 productos sin mapeo claro (fallback a sanitizer)
  • 2 reportes sin revisor (revisor_id será NULL)

📝 TRANSFORMATION EXAMPLES
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

Hotel → Cuenta:
  Legacy Hotel [ID=5, "Hotel Espléndido"]
  → clients.cuentas [tipo='individual', nombre='Hotel Espléndido']

Piletero → Worker:
  Nombre: Juan Pérez
  Email: juan@example.com
  Profile ID: e5f6g7h8...

Reporte:
  Estado: bueno
  Realizado: 2025-03-17
  Mediciones: 3 tipos

════════════════════════════════════════════════════════════════
¿Continuar con la migración? (s/n): s

============================================================
  FASE 5: EJECUCIÓN
============================================================

Insertando cuentas...
  ✓ 15 cuentas insertadas
Insertando worker profiles...
  ✓ 42 profiles insertados
Insertando piscinas...
  ✓ 128 piscinas insertadas
Insertando reportes...
  ✓ 3,456 reportes insertados
  ✓ 10,368 mediciones (insertadas vía trigger)
  ✓ 2,134 imágenes (insertadas vía trigger)

✓ Ejecución completada

============================================================
  FASE 6: VERIFICACIÓN
============================================================

✓ VERIFICACIÓN COMPLETADA
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Entidad      Cantidad en BD
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Cuentas               15
Profiles              42
Piscinas             128
Reportes           3,456

✓ Migración completada exitosamente

📁 Logs guardados en: ./logs/

════════════════════════════════════════════════════════════════
✅ ¡Migración completada exitosamente!
════════════════════════════════════════════════════════════════
```

## 📁 Archivos Generados

```
migration/
├── logs/
│   ├── migration_20250317_143200.log     # Log completo
│   ├── errors_20250317_143200.json       # Errores (si hay)
│   ├── validation_20250317_143200.json   # Resultado validación
│   └── verify_result_20250317_143200.json # Verificación post
│
└── .migration_checkpoints/
    └── checkpoint_batch.json             # Permiteresaudar si falla
```

## 🔍 Monitoreo

### Ver logs en tiempo real

```bash
# Ver último log
tail -f logs/migration_*.log

# Ver errores
cat logs/errors_*.json | jq

# Ver validación
cat logs/validation_*.json | jq
```

## ❌ Errores Comunes

### "GM_SUPABASE_URL y GM_SUPABASE_KEY requeridos"

**Solución**:
1. Editar `.env`
2. Completar con URLs y keys correctas
3. Verificar no hay espacios al inicio/fin

### "Conectando a BD vieja Supabase: Connection error"

**Solución**:
1. Verificar que `GM_SUPABASE_URL` es correcta
2. Verificar que `GM_SUPABASE_KEY` es válida
3. Verificar conexión a internet

### "Reporte referencia piscina inexistente"

**Causa**: Algunos reportes están huérfanos en BD vieja
**Solución**: Son registrados en warnings, migración continúa

### "client_local_ids duplicados"

**Causa**: Reintentar ejecución de reportes previos
**Solución**: Usa idempotencia - ignora duplicados automáticamente

## ✅ Checklist Post-Migración

- [ ] Revisar logs en `./logs/`
- [ ] Verificar conteos: `python migration.py verify`
- [ ] Login en gustagua con un piletero (usar password temporal)
- [ ] Cambiar password temporal al primer login
- [ ] Revisar reportes migrados
- [ ] Verificar que imágenes se ven correctamente
- [ ] Confirmar que no hay orphans en FK

## 🆘 Recovering from Failures

Si la migración falla:

```bash
# 1. Revisar error
cat logs/errors_*.json

# 2. Checkpoint guardado automáticamente en:
cat .migration_checkpoints/checkpoint_*.json

# 3. IDs insertados guardados en:
cat .migration_recovery/recovery_*.json

# 4. Reanudar (script detecta donde paró):
python migration.py full
```

## 📞 Soporte

Para reportar problemas:

1. Revisar `logs/migration_*.log`
2. Verificar `.env` está completo
3. Si persiste, crear issue con:
   - Error traceback
   - Línea del log relevant
   - BD que estás usando

## 🔐 Seguridad

- ✅ Contraseñas temporales generadas con `secrets.token_urlsafe()`
- ✅ `.env` está en `.gitignore` (no se comitea)
- ✅ Logs no incluyen passwords
- ✅ Transacciones atómicas por lote (100 registros)
- ✅ Retry con backoff exponencial

## 📝 Decisiones de Diseño

| Aspecto | Decisión | Razón |
|---------|----------|-------|
| Hoteles → Cuentas | 1:1 Individual | Mayor escalabilidad |
| Pileteros | Crear auth.users | Mejor integración con Supabase Auth |
| Stock | Normalizar a 9 items | Evita duplicados |
| Reportes | Migrar TODO | Auditoría completa |
| Idempotencia | client_local_id | Evita duplicados en re-runs |

---

**Versión**: 1.0
**Última actualización**: 2025-03-17
**Mantenedor**: Migration System
