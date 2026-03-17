# ============================================
# Script: Crear usuario de debug para desarrollo local
# ============================================
# Uso: .\scripts\create-debug-user.ps1
#
# Crea usuario debug@debug.com / debug usando la API admin de Supabase.
# Luego ejecuta el seed SQL para crear perfil y asignar rol.
# ============================================

$ErrorActionPreference = 'Stop'

# Configuracion
$SUPABASE_URL = 'http://localhost:54321'
$SERVICE_ROLE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU'
$DEBUG_EMAIL = 'debug@debug.com'
$DEBUG_PASSWORD = 'debug'

Write-Host '=== Creando usuario de debug ===' -ForegroundColor Cyan
Write-Host "Email: $DEBUG_EMAIL"
Write-Host "Password: $DEBUG_PASSWORD"
Write-Host ''

# 1. Verificar que Supabase esta corriendo
Write-Host 'Verificando conexion a Supabase...' -ForegroundColor Yellow
try {
    Invoke-RestMethod -Uri "$SUPABASE_URL/auth/v1/health" -Method Get -TimeoutSec 5 | Out-Null
    Write-Host 'OK Supabase Auth esta corriendo' -ForegroundColor Green
} catch {
    Write-Host "ERROR No se puede conectar a Supabase en $SUPABASE_URL" -ForegroundColor Red
    Write-Host 'Asegurate de que Docker esta corriendo y Supabase levantado.' -ForegroundColor Yellow
    exit 1
}

# 2. Crear usuario via API admin
Write-Host ''
Write-Host 'Creando usuario en auth.users...' -ForegroundColor Yellow

$body = @{
    email = $DEBUG_EMAIL
    password = $DEBUG_PASSWORD
    email_confirm = $true
} | ConvertTo-Json

$headers = @{
    Authorization = "Bearer $SERVICE_ROLE_KEY"
    apikey = $SERVICE_ROLE_KEY
    'Content-Type' = 'application/json'
}

try {
    $response = Invoke-RestMethod `
        -Uri "$SUPABASE_URL/auth/v1/admin/users" `
        -Method Post `
        -Headers $headers `
        -Body $body

    Write-Host 'OK Usuario creado exitosamente' -ForegroundColor Green
    Write-Host "ID: $($response.id)" -ForegroundColor Gray
} catch {
    $statusCode = $_.Exception.Response.StatusCode.value__
    if ($statusCode -eq 422) {
        Write-Host 'Usuario ya existe, continuando...' -ForegroundColor Yellow
    } else {
        Write-Host "ERROR creando usuario: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

# 3. Ejecutar seed SQL para crear perfil y roles
Write-Host ''
Write-Host 'Creando perfil y asignando rol de piletero...' -ForegroundColor Yellow

$seedPath = Join-Path $PSScriptRoot '..\supabase\seed\debug_user.sql'
if (Test-Path $seedPath) {
    Get-Content $seedPath | docker exec -i supabase_db_gustagua psql -U postgres
    Write-Host 'OK Perfil y rol asignados' -ForegroundColor Green
} else {
    Write-Host "ERROR No se encontro el archivo seed: $seedPath" -ForegroundColor Red
    exit 1
}

Write-Host ''
Write-Host '=== Usuario de debug listo ===' -ForegroundColor Cyan
Write-Host 'Puedes hacer login con:' -ForegroundColor Gray
Write-Host "Email: $DEBUG_EMAIL" -ForegroundColor White
Write-Host "Password: $DEBUG_PASSWORD" -ForegroundColor White
