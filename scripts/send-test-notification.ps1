# scripts/send-test-notification.ps1
# Envía una notificación de prueba a un usuario específico
# Uso: .\send-test-notification.ps1 [-UserId <uuid>] [-Title "Título"] [-Body "Cuerpo"]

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

# Si no se proporciona UserId, buscar el usuario debug
if ([string]::IsNullOrEmpty($UserId)) {
    Write-Host ""
    Write-Host "Buscando usuario debug..." -ForegroundColor Yellow
    
    try {
        $profilesUrl = "$SupabaseUrl/rest/v1/profiles?email=eq.debug@debug.com&select=id,nombre,email"
        $profiles = Invoke-RestMethod -Uri $profilesUrl -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
        
        if ($profiles -and $profiles.Count -gt 0) {
            $UserId = $profiles[0].id
            Write-Host "  Usuario encontrado: $($profiles[0].nombre) ($UserId)" -ForegroundColor Green
        } else {
            Write-Host "  No se encontro usuario debug@debug.com" -ForegroundColor Red
            Write-Host ""
            Write-Host "Usuarios disponibles:" -ForegroundColor Yellow
            
            $allProfiles = Invoke-RestMethod -Uri "$SupabaseUrl/rest/v1/profiles?select=id,nombre,email&limit=10" -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
            foreach ($p in $allProfiles) {
                Write-Host "  - $($p.nombre) <$($p.email)>: $($p.id)" -ForegroundColor Gray
            }
            
            Write-Host ""
            Write-Host "Uso: .\send-test-notification.ps1 -UserId <uuid>" -ForegroundColor Yellow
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

Write-Host ""
Write-Host "Enviando notificacion:" -ForegroundColor Yellow
Write-Host "  Destinatario: $UserId"
Write-Host "  Título: $Title"
Write-Host "  Cuerpo: $Body"
Write-Host "  Prioridad: $Priority"
Write-Host "  Categoría: $Category"

# Insertar directamente en la tabla notifications
$notification = @{
    recipient_id = $UserId
    title = $Title
    body = $Body
    priority = $Priority
    category = $Category
    channels = @("inapp")
    status = "sent"
    source = "manual"
    source_ref = "test-script"
}

$jsonBody = $notification | ConvertTo-Json -Compress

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
