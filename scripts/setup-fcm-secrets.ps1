# ============================================================================
# setup-fcm-secrets.ps1 - Configurar secrets de Firebase para Supabase local
# ============================================================================
#
# Este script configura los secrets FCM necesarios para que funcionen
# las notificaciones push en el ambiente local.
#
# Uso:
#   .\scripts\setup-fcm-secrets.ps1 -ServiceAccountPath "C:\path\to\service-account.json"
#   .\scripts\setup-fcm-secrets.ps1  # Pedirá el archivo interactivamente
#
# Requisitos:
#   - Supabase CLI instalado
#   - Supabase local corriendo (`supabase start`)
#   - Archivo service-account.json de Firebase
# ============================================================================

param(
    [Parameter()]
    [string]$ServiceAccountPath = "",
    
    [Parameter()]
    [string]$ProjectId = "gustagua-gpg"
)

$ErrorActionPreference = "Stop"

Write-Host "=== SETUP FCM SECRETS ===" -ForegroundColor Cyan
Write-Host ""

# Si no se proporciona ruta, pedir al usuario
if ([string]::IsNullOrEmpty($ServiceAccountPath)) {
    Write-Host "No se proporcionó ruta al service account." -ForegroundColor Yellow
    Write-Host "Búscalo en: Documentos\Gustagua\" -ForegroundColor Gray
    Write-Host ""
    
    $ServiceAccountPath = Read-Host "Ingresa la ruta completa al archivo service-account.json"
}

# Validar que el archivo existe
if (-not (Test-Path $ServiceAccountPath)) {
    Write-Host "Error: Archivo no encontrado: $ServiceAccountPath" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Cargando service account..." -ForegroundColor Yellow

# Cargar y validar JSON
try {
    $jsonContent = Get-Content $ServiceAccountPath -Raw
    $serviceAccount = $jsonContent | ConvertFrom-Json
    
    # Validar que es un service account válido
    if (-not $serviceAccount.type -or -not $serviceAccount.private_key) {
        throw "JSON inválido o no es un service account de Firebase"
    }
    
    Write-Host "  ✓ Service account cargado correctamente" -ForegroundColor Green
    Write-Host "  Proyecto: $($serviceAccount.project_id)" -ForegroundColor Gray
    Write-Host "  Email: $($serviceAccount.client_email)" -ForegroundColor Gray
    
} catch {
    Write-Host "Error al cargar JSON: $_" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Configurando secrets en Supabase local..." -ForegroundColor Yellow

# Configurar Project ID
try {
    Write-Host "  Configurando FCM_PROJECT_ID = '$ProjectId'..." -ForegroundColor Gray
    
    # Usar archivo temporal para evitar problemas de escaping en PowerShell
    $tempFile = New-TemporaryFile
    $jsonContent | Out-File -FilePath $tempFile -Force
    
    # Configurar el secret usando el archivo
    supabase secrets set FCM_PROJECT_ID=$ProjectId 2>&1 | Out-Null
    Write-Host "  ✓ FCM_PROJECT_ID configurado" -ForegroundColor Green
    
} catch {
    Write-Host "  Error: $_" -ForegroundColor Red
    exit 1
}

# Configurar Service Account (base64 para evitar problemas de sintaxis)
try {
    Write-Host "  Configurando FCM_SERVICE_ACCOUNT (base64)..." -ForegroundColor Gray
    
    # Codificar en base64
    $jsonBytes = [System.Text.Encoding]::UTF8.GetBytes($jsonContent)
    $jsonBase64 = [Convert]::ToBase64String($jsonBytes)
    
    # Configurar el secret
    supabase secrets set FCM_SERVICE_ACCOUNT=$jsonBase64 2>&1 | Out-Null
    Write-Host "  ✓ FCM_SERVICE_ACCOUNT configurado (encoded base64)" -ForegroundColor Green
    
} catch {
    Write-Host "  Error: $_" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Verificando configuración..." -ForegroundColor Yellow

try {
    $secrets = supabase secrets list 2>&1
    
    if ($secrets -match "FCM_PROJECT_ID" -and $secrets -match "FCM_SERVICE_ACCOUNT") {
        Write-Host "  ✓ Secrets configurados correctamente" -ForegroundColor Green
    } else {
        Write-Host "  ⚠ Advertencia: No se encontraron los secrets" -ForegroundColor Yellow
    }
    
} catch {
    Write-Host "  ⚠ No se pudo verificar los secrets: $_" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Nota: Es necesario reiniciar las Edge Functions para que los secrets" -ForegroundColor Gray
Write-Host "      tomen efecto. Ejecuta:" -ForegroundColor Gray
Write-Host ""
Write-Host "      supabase functions serve" -ForegroundColor Cyan
Write-Host ""
Write-Host "=== LISTO ===" -ForegroundColor Green
