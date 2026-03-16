# ============================================================================
# reset-supabase.ps1 - Reset completo de Supabase CLI local
# ============================================================================
#
# Este script:
#   1. Reinicia la base de datos con `supabase db reset`
#   2. Crea el usuario de debug via API de Auth
#   3. Ejecuta seeds adicionales (SQL files)
#   4. Inicia las Edge Functions con `supabase functions serve`
#
# Uso:
#   .\scripts\reset-supabase.ps1              # Reset completo
#   .\scripts\reset-supabase.ps1 -NoSeed      # Sin ejecutar seeds
#   .\scripts\reset-supabase.ps1 -NoDebugUser # Sin crear usuario debug
#   .\scripts\reset-supabase.ps1 -NoFunctions # Sin iniciar Edge Functions
#   .\scripts\reset-supabase.ps1 -SeedOnly    # Solo ejecutar seeds (sin reset)
#
# Requisitos:
#   - Supabase CLI instalado
#   - Supabase local corriendo (`supabase start`)
# ============================================================================

param(
    [switch]$NoSeed,
    [switch]$NoDebugUser,
    [switch]$NoFunctions,
    [switch]$SeedOnly,
    [switch]$Help
)

$ErrorActionPreference = "Stop"

# ============================================================================
# CONFIGURACION
# ============================================================================

# Supabase local URLs (defaults de CLI)
# Usar 127.0.0.1 evita problemas de resolucion local en algunos entornos Windows.
$SUPABASE_URL = "http://127.0.0.1:54321"
$SUPABASE_DB_URL = "postgresql://postgres:postgres@localhost:54322/postgres"

# Reintentos para checks de salud y comandos sensibles a reinicios transitorios.
$HEALTH_MAX_RETRIES = 24
$HEALTH_RETRY_SECONDS = 5
$DB_RESET_MAX_ATTEMPTS = 2

# Service Role Key (default de Supabase CLI local)
$SERVICE_ROLE_KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU"

# Usuario de debug
$DEBUG_EMAIL = "debug@debug.com"
$DEBUG_PASSWORD = "debug"

# Nombre del contenedor de DB (Supabase CLI usa este patron)
$DB_CONTAINER = "supabase_db_gustagua"

# ============================================================================
# ARCHIVOS SEED
# ============================================================================
# Anade aqui los archivos seed en el orden que deben ejecutarse.
# Los paths son relativos al directorio supabase/seed/
#
# NOTA: Supabase CLI solo ejecuta supabase/seed.sql automaticamente.
#       Estos seeds adicionales se ejecutan manualmente por este script.
# ============================================================================

$SEED_FILES = @(
    "debug_user.sql",
    "test_mediciones.sql"
    # Anadir mas seeds aqui:
    # "otro_seed.sql",
)

# ============================================================================
# FUNCIONES HELPER
# ============================================================================

function Write-Step {
    param([string]$Step, [string]$Message)
    Write-Host "[$Step] $Message" -ForegroundColor Yellow
}

function Write-Success {
    param([string]$Message)
    Write-Host "[OK] $Message" -ForegroundColor Green
}

function Write-Info {
    param([string]$Message)
    Write-Host "  $Message" -ForegroundColor Cyan
}

function Write-Err {
    param([string]$Message)
    Write-Host "[ERROR] $Message" -ForegroundColor Red
}

function Test-SupabaseRunning {
    try {
        $health = Invoke-RestMethod -Uri "$SUPABASE_URL/auth/v1/health" -Method Get -TimeoutSec 5
        return $true
    } catch {
        return $false
    }
}

function Wait-SupabaseHealthy {
    param(
        [int]$MaxRetries = $HEALTH_MAX_RETRIES,
        [int]$RetrySeconds = $HEALTH_RETRY_SECONDS
    )

    for ($i = 1; $i -le $MaxRetries; $i++) {
        if (Test-SupabaseRunning) {
            return $true
        }

        if ($i -lt $MaxRetries) {
            Write-Info "Esperando salud de Auth ($i/$MaxRetries)..."
            Start-Sleep -Seconds $RetrySeconds
        }
    }

    return $false
}

function Invoke-SqlFile {
    param([string]$FilePath)
    
    if (-not (Test-Path $FilePath)) {
        Write-Err "Archivo no encontrado: $FilePath"
        return $false
    }
    
    try {
        # Copiar archivo al contenedor y ejecutar con psql -f para preservar UTF-8
        # (PowerShell pipe corrompe bytes no-ASCII al pasar por stdin)
        $containerPath = "/tmp/$(Split-Path $FilePath -Leaf)"
        docker cp $FilePath "${DB_CONTAINER}:${containerPath}" 2>$null
        docker exec -e PGCLIENTENCODING=UTF8 $DB_CONTAINER psql -U postgres -d postgres -f $containerPath
        $exitCode = $LASTEXITCODE
        docker exec $DB_CONTAINER rm -f $containerPath 2>$null
        return $exitCode -eq 0
    } catch {
        Write-Err "Error ejecutando SQL: $_"
        return $false
    }
}

# ============================================================================
# MAIN
# ============================================================================

if ($Help) {
    Write-Host @"
Uso: .\reset-supabase.ps1 [opciones]

Opciones:
  -NoSeed        No ejecutar archivos seed
  -NoDebugUser   No crear usuario de debug
  -NoFunctions   No iniciar Edge Functions
  -SeedOnly      Solo ejecutar seeds (omitir reset de DB)
  -Help          Mostrar esta ayuda

Ejemplos:
  .\reset-supabase.ps1                    # Reset completo
  .\reset-supabase.ps1 -SeedOnly          # Solo seeds (DB ya reseteada)
  .\reset-supabase.ps1 -NoDebugUser       # Sin usuario debug
  .\reset-supabase.ps1 -NoFunctions       # Sin Edge Functions
"@
    exit 0
}

# Directorios
$ScriptDir = $PSScriptRoot
$RootDir = Split-Path $ScriptDir -Parent
$SupabaseDir = Join-Path $RootDir "supabase"
$SeedDir = Join-Path $SupabaseDir "seed"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "          RESET SUPABASE - CLI LOCAL                        " -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ----------------------------------------------------------------------------
# Verificar que Supabase esta corriendo
# ----------------------------------------------------------------------------
Write-Step "0/5" "Verificando Supabase CLI..."

if (-not (Wait-SupabaseHealthy)) {
    Write-Err "Supabase no esta corriendo en $SUPABASE_URL"
    Write-Host ""
    Write-Host "Inicia Supabase primero:" -ForegroundColor Yellow
    Write-Host "  cd $RootDir" -ForegroundColor White
    Write-Host "  supabase start" -ForegroundColor White
    exit 1
}
Write-Success "Supabase esta corriendo"
Write-Host ""

# ----------------------------------------------------------------------------
# PASO 1: Reset de base de datos
# ----------------------------------------------------------------------------
if (-not $SeedOnly) {
    Write-Step "1/5" "Reseteando base de datos..."
    Write-Info "Ejecutando: supabase db reset"
    
    Push-Location $RootDir
    try {
        $resetOk = $false

        for ($attempt = 1; $attempt -le $DB_RESET_MAX_ATTEMPTS; $attempt++) {
            # supabase db reset aplica migraciones automaticamente
            # y ejecuta seed.sql si existe
            supabase db reset --no-seed

            if ($LASTEXITCODE -eq 0) {
                $resetOk = $true
                break
            }

            if ($attempt -lt $DB_RESET_MAX_ATTEMPTS) {
                Write-Err "Intento $attempt/$DB_RESET_MAX_ATTEMPTS fallo en supabase db reset"
                Write-Info "Reintentando tras esperar salud de servicios..."
                Wait-SupabaseHealthy | Out-Null
                Start-Sleep -Seconds 5
            }
        }

        if (-not $resetOk) {
            Write-Err "Error en supabase db reset"
            exit 1
        }
        Write-Success "Base de datos reseteada y migraciones aplicadas"
    } finally {
        Pop-Location
    }
} else {
    Write-Step "1/5" "Reset omitido (-SeedOnly)"
}
Write-Host ""

# ----------------------------------------------------------------------------
# PASO 2: Crear usuario de debug (ANTES de los seeds)
# ----------------------------------------------------------------------------
if (-not $NoDebugUser) {
    Write-Step "2/5" "Creando usuario de debug y asignando roles..."
    Write-Info "Email: $DEBUG_EMAIL"
    Write-Info "Password: $DEBUG_PASSWORD"
    
    $body = @{
        email = $DEBUG_EMAIL
        password = $DEBUG_PASSWORD
        email_confirm = $true
    } | ConvertTo-Json
    
    $headers = @{
        "Authorization" = "Bearer $SERVICE_ROLE_KEY"
        "apikey" = $SERVICE_ROLE_KEY
        "Content-Type" = "application/json"
    }
    
    try {
        $response = Invoke-RestMethod `
            -Uri "$SUPABASE_URL/auth/v1/admin/users" `
            -Method Post `
            -Headers $headers `
            -Body $body
        
        $userId = $response.id
        Write-Success "Usuario creado (ID: $userId)"
        
        # Crear perfil del trabajador
        Write-Info "Creando perfil de trabajador..."
        @"
INSERT INTO worker.profiles (id, nombre, apellido, email)
VALUES ('$userId', 'Debug', 'User', '$DEBUG_EMAIL')
ON CONFLICT (id) DO NOTHING;
"@ | docker exec -i $DB_CONTAINER psql -U postgres -d postgres 2>&1 | Out-Null
        
        # Asignar todos los roles
        Write-Info "Asignando todos los roles..."
        @"
INSERT INTO worker.user_roles (user_id, role_id)
SELECT '$userId', id FROM worker.roles WHERE activo = true
ON CONFLICT (user_id, role_id) DO NOTHING;
"@ | docker exec -i $DB_CONTAINER psql -U postgres -d postgres 2>&1 | Out-Null
        
        Write-Success "Todos los roles asignados al usuario debug"
        
    } catch {
        $statusCode = $_.Exception.Response.StatusCode.value__
        if ($statusCode -eq 422) {
            Write-Info "Usuario ya existe"
            Write-Info "Obteniendo ID del usuario existente..."
            
            # Intentar obtener el usuario existente
            try {
                $listHeaders = @{
                    "Authorization" = "Bearer $SERVICE_ROLE_KEY"
                    "apikey" = $SERVICE_ROLE_KEY
                }
                
                $users = Invoke-RestMethod `
                    -Uri "$SUPABASE_URL/auth/v1/admin/users?email=$DEBUG_EMAIL" `
                    -Method Get `
                    -Headers $listHeaders
                
                if ($users -and $users.users.Count -gt 0) {
                    $userId = $users.users[0].id
                    Write-Info "Usuario encontrado (ID: $userId)"
                    Write-Info "Asignando todos los roles..."
                    
                    # Asignar roles
                    @"
INSERT INTO worker.user_roles (user_id, role_id)
SELECT '$userId', id FROM worker.roles WHERE activo = true
ON CONFLICT (user_id, role_id) DO NOTHING;
"@ | docker exec -i $DB_CONTAINER psql -U postgres -d postgres 2>&1 | Out-Null
                    Write-Success "Todos los roles asignados al usuario debug"
                }
            } catch {
                Write-Err "No se pudo obtener el usuario existente: $_"
            }
        } else {
            Write-Err "Error creando usuario: $_"
        }
    }
} else {
    Write-Step "2/5" "Usuario debug omitido (-NoDebugUser)"
}
Write-Host ""

# ----------------------------------------------------------------------------
# PASO 3: Ejecutar seeds (DESPUES de crear el usuario)
# ----------------------------------------------------------------------------
if (-not $NoSeed) {
    Write-Step "3/5" "Ejecutando seeds..."
    
    $seedCount = $SEED_FILES.Count
    Write-Info "Seeds configurados: $seedCount"
    
    foreach ($seedFile in $SEED_FILES) {
        $seedPath = Join-Path $SeedDir $seedFile
        
        if (Test-Path $seedPath) {
            Write-Info "-> Ejecutando: $seedFile"
            
            if (Invoke-SqlFile $seedPath) {
                Write-Success "  $seedFile ejecutado"
            } else {
                Write-Err "  Error en $seedFile"
                # Continuar con los demas seeds
            }
        } else {
            Write-Host "  [WARN] Archivo no encontrado: $seedFile" -ForegroundColor Yellow
        }
    }
    Write-Success "Seeds completados"
} else {
    Write-Step "3/5" "Seeds omitidos (-NoSeed)"
}
Write-Host ""

# ----------------------------------------------------------------------------
# PASO 4: Verificacion final
# ----------------------------------------------------------------------------
Write-Step "4/5" "Verificacion final..."

# Verificar que la DB responde
try {
    $result = docker exec $DB_CONTAINER psql -U postgres -d postgres -c "SELECT 1" 2>$null
    Write-Success "Base de datos respondiendo"
} catch {
    Write-Err "La base de datos no responde"
}

Write-Host ""

# ----------------------------------------------------------------------------
# PASO 5: Iniciar Edge Functions
# ----------------------------------------------------------------------------
if (-not $NoFunctions) {
    Write-Step "5/5" "Iniciando Edge Functions..."
    
    # Verificar si existe archivo .env.local con secrets
    $envFile = Join-Path $SupabaseDir ".env.local"
    
    Push-Location $RootDir
    try {
        if (Test-Path $envFile) {
            Write-Info "Usando secrets de: supabase/.env.local"
            Write-Info "Ejecutando: supabase functions serve --env-file supabase/.env.local"
            
            # Iniciar con archivo de env (contiene FCM secrets, etc)
            Start-Process -FilePath "supabase" -ArgumentList "functions", "serve", "--env-file", "supabase/.env.local" -WindowStyle Hidden
        } else {
            Write-Host "  [WARN] No se encontro supabase/.env.local - secrets no disponibles" -ForegroundColor Yellow
            Write-Info "Ejecutando: supabase functions serve (sin secrets)"
            
            # Iniciar sin archivo de env
            Start-Process -FilePath "supabase" -ArgumentList "functions", "serve" -WindowStyle Hidden
        }
        
        Write-Success "Edge Functions iniciadas en background"
        Write-Info "Funciones disponibles en: $SUPABASE_URL/functions/v1/<function-name>"
    } catch {
        Write-Err "Error iniciando Edge Functions: $_"
    } finally {
        Pop-Location
    }
} else {
    Write-Step "5/5" "Edge Functions omitidas (-NoFunctions)"
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "                    RESET COMPLETADO!                       " -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "URLs disponibles:" -ForegroundColor Cyan
Write-Host "  API:          $SUPABASE_URL" -ForegroundColor White
Write-Host "  Studio:       http://localhost:54323" -ForegroundColor White
Write-Host "  DB:           postgresql://postgres:postgres@localhost:54322/postgres" -ForegroundColor White
if (-not $NoFunctions) {
    Write-Host "  Functions:    $SUPABASE_URL/functions/v1/" -ForegroundColor White
}
Write-Host ""
if (-not $NoDebugUser) {
    Write-Host "Usuario de debug:" -ForegroundColor Cyan
    Write-Host "  Email:    $DEBUG_EMAIL" -ForegroundColor White
    Write-Host "  Password: $DEBUG_PASSWORD" -ForegroundColor White
    Write-Host ""
}
