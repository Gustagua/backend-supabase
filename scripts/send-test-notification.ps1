# ============================================================================
# send-test-notification.ps1 - Envía notificación de prueba
# ============================================================================
#
# Uso:
#   .\send-test-notification.ps1                    # Interactivo
#   .\send-test-notification.ps1 -UserId <uuid>     # A usuario específico
#   .\send-test-notification.ps1 -Interactive       # Menú interactivo
#
# Ejemplos:
#   .\send-test-notification.ps1 -Channels inapp,push
#   .\send-test-notification.ps1 -Channels push -Priority high
#   .\send-test-notification.ps1 -Interactive
# ============================================================================

param(
    [Parameter()]
    [string]$UserId = "",
    
    [Parameter()]
    [string]$Title = "Notificación de prueba",
    
    [Parameter()]
    [string]$Body = "Esta es una notificación de prueba enviada desde PowerShell",
    
    [Parameter()]
    [ValidateSet("low", "normal", "high", "critical")]
    [string]$Priority = "normal",
    
    [Parameter()]
    [string]$Category = "system",
    
    [Parameter()]
    [string]$Channels = "inapp",
    
    [Parameter()]
    [switch]$Interactive,
    
    [Parameter()]
    [string]$SupabaseUrl = "http://127.0.0.1:54321"
)

$ErrorActionPreference = "Stop"

# Token de servicio (local dev)
$ServiceToken = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU"

$Headers = @{
    "Authorization" = "Bearer $ServiceToken"
    "apikey" = $ServiceToken
    "Content-Type" = "application/json"
    "Prefer" = "return=representation"
}

Write-Host "=== SEND TEST NOTIFICATION ===" -ForegroundColor Cyan

# Menú interactivo si se solicita
if ($Interactive) {
    Write-Host ""
    Write-Host "--- Modo Interactivo ---" -ForegroundColor Yellow
    Write-Host ""
    
    # Seleccionar usuario
    Write-Host "Buscando usuarios..." -ForegroundColor Yellow
    try {
        $allProfiles = Invoke-RestMethod -Uri "$SupabaseUrl/rest/v1/profiles?select=id,nombre,email&limit=10" -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
        
        Write-Host ""
        Write-Host "Usuarios disponibles:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $allProfiles.Count; $i++) {
            Write-Host "  [$($i+1)] $($allProfiles[$i].nombre) <$($allProfiles[$i].email)>"
        }
        Write-Host ""
        
        $selection = Read-Host "Selecciona usuario (1-$($allProfiles.Count))"
        $UserId = $allProfiles[[int]$selection - 1].id
        
        Write-Host "  ✓ Usuario: $($allProfiles[[int]$selection - 1].nombre)" -ForegroundColor Green
    } catch {
        Write-Host "Error: $_" -ForegroundColor Red
        exit 1
    }
    
    # Seleccionar canales
    Write-Host ""
    Write-Host "Canales disponibles:" -ForegroundColor Cyan
    Write-Host "  [1] inapp"
    Write-Host "  [2] push"
    Write-Host "  [3] inapp + push"
    Write-Host ""
    
    $channelSelection = Read-Host "Selecciona canal(es) (1-3)"
    switch ($channelSelection) {
        "1" { $Channels = "inapp" }
        "2" { $Channels = "push" }
        "3" { $Channels = "inapp,push" }
        default { $Channels = "inapp" }
    }
    
    Write-Host "  ✓ Canales: $Channels" -ForegroundColor Green
    
    # Seleccionar prioridad
    Write-Host ""
    Write-Host "Prioridades disponibles:" -ForegroundColor Cyan
    Write-Host "  [1] low"
    Write-Host "  [2] normal"
    Write-Host "  [3] high"
    Write-Host "  [4] critical"
    Write-Host ""
    
    $prioritySelection = Read-Host "Selecciona prioridad (1-4, default: 2)"
    switch ($prioritySelection) {
        "1" { $Priority = "low" }
        "2" { $Priority = "normal" }
        "3" { $Priority = "high" }
        "4" { $Priority = "critical" }
        default { $Priority = "normal" }
    }
    
    Write-Host "  ✓ Prioridad: $Priority" -ForegroundColor Green
    
    # Título y cuerpo
    Write-Host ""
    $Title = Read-Host "Título (default: 'Notificación de prueba')"
    if ([string]::IsNullOrEmpty($Title)) { $Title = "Notificación de prueba" }
    
    $Body = Read-Host "Cuerpo (default: 'Enviada desde script')"
    if ([string]::IsNullOrEmpty($Body)) { $Body = "Enviada desde script" }
    
    Write-Host "  ✓ Título: $Title" -ForegroundColor Green
    Write-Host "  ✓ Cuerpo: $Body" -ForegroundColor Green
}

Write-Host ""

# Si no se proporciona UserId, buscar el usuario debug
if ([string]::IsNullOrEmpty($UserId)) {
    Write-Host "Buscando usuario debug..." -ForegroundColor Yellow
    
    try {
        $profilesUrl = "$SupabaseUrl/rest/v1/profiles?email=eq.debug@debug.com&select=id,nombre,email"
        $profiles = Invoke-RestMethod -Uri $profilesUrl -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
        
        if ($profiles -and $profiles.Count -gt 0) {
            $UserId = $profiles[0].id
            Write-Host "  ✓ Usuario encontrado: $($profiles[0].nombre)" -ForegroundColor Green
        } else {
            Write-Host "  ✗ No se encontro usuario debug@debug.com" -ForegroundColor Red
            Write-Host ""
            Write-Host "Usuarios disponibles:" -ForegroundColor Yellow
            
            $allProfiles = Invoke-RestMethod -Uri "$SupabaseUrl/rest/v1/profiles?select=id,nombre,email&limit=10" -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
            foreach ($p in $allProfiles) {
                Write-Host "  - $($p.nombre) <$($p.email)>" -ForegroundColor Gray
            }
            
            Write-Host ""
            Write-Host "Uso: .\send-test-notification.ps1 -UserId <uuid> -Interactive" -ForegroundColor Yellow
            exit 1
        }
    } catch {
        Write-Host "  Error buscando usuarios: $_" -ForegroundColor Red
        exit 1
    }
}

# Validar que UserId es un UUID valido
if (-not ($UserId -match "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")) {
    Write-Host "Error: UserId no es un UUID valido: $UserId" -ForegroundColor Red
    exit 1
}

Write-Host "Enviando notificación:" -ForegroundColor Yellow
Write-Host "  Destinatario: $UserId"
Write-Host "  Título: $Title"
Write-Host "  Cuerpo: $Body"
Write-Host "  Prioridad: $Priority"
Write-Host "  Canales: $Channels"
Write-Host "  Categoría: $Category"
Write-Host ""

# Convertir string de canales a array
$channelsArray = @($Channels -split ',' | ForEach-Object { $_.Trim() })

# Insertar directamente en la tabla notifications
$notification = @{
    recipient_id = $UserId
    title = $Title
    body = $Body
    priority = $Priority
    category = $Category
    channels = $channelsArray
    status = "sent"
    source = "manual"
    source_ref = "test-script"
}

try {
    $insertUrl = "$SupabaseUrl/rest/v1/notifications"
    $result = Invoke-RestMethod -Uri $insertUrl -Method POST -Headers ($Headers + @{"Content-Profile" = "notifications"}) -Body $jsonBody
    
    Write-Host ""
    Write-Host "Notificacion enviada exitosamente!" -ForegroundColor Green
    Write-Host "  ID: $($result.id)"
    Write-Host "  Created: $($result.created_at)"
    
} catch {
    Write-Host ""
    Write-Host "Error al enviar notificacion:" -ForegroundColor Red
    Write-Host "  $_" -ForegroundColor Red
    
    if ($_.Exception.Response) {
        $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
        $responseBody = $reader.ReadToEnd()
        Write-Host "  Response: $responseBody" -ForegroundColor Red
    }
    exit 1
}

Write-Host ""
Write-Host "=== LISTO ===" -ForegroundColor Cyan
