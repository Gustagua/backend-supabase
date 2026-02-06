# =============================================================================
# Script: send-test-notification.ps1
# Descripcion: Envia una notificacion de prueba a un usuario (via Edge Function)
# =============================================================================
#
# MODOS DE USO:
#
#   Interactivo (default si no se pasa -UserId):
#     .\send-test-notification.ps1
#     .\send-test-notification.ps1 -Interactive
#
#   Directo (debug@debug.com por defecto):
#     .\send-test-notification.ps1 -UserId <uuid>
#     .\send-test-notification.ps1 -UserId <uuid> -Channels "inapp,push" -Priority high
#
#   Para tests automatizados usar: .\test-notifications.ps1
#
# REQUISITOS:
#   - Supabase local corriendo: supabase start
#   - Edge Functions corriendo: supabase functions serve --env-file supabase/.env.local
# =============================================================================

param(
    [string]$UserId = "",
    [string]$Title = "Notificacion de prueba",
    [string]$Body = "Esta es una notificacion de prueba",
    [ValidateSet("low", "normal", "high", "critical")]
    [string]$Priority = "normal",
    [string]$Category = "system",
    [string]$Channels = "inapp",
    [switch]$Interactive,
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

# Si no se proporciona UserId ni -Interactive, preguntar al usuario
if (-not $Interactive -and [string]::IsNullOrEmpty($UserId)) {
    Write-Host ""
    Write-Host "No se proporcionó UserId. ¿Modo interactivo? (S/n): " -NoNewline -ForegroundColor Yellow
    $answer = Read-Host
    if ($answer -ne 'n' -and $answer -ne 'N') {
        $Interactive = $true
    }
}

# Modo interactivo
if ($Interactive) {
    Write-Host ""
    Write-Host "--- Modo Interactivo ---" -ForegroundColor Yellow
    Write-Host ""
    
    # Listar usuarios
    Write-Host "Buscando usuarios..." -ForegroundColor Yellow
    try {
        $listUri = New-Object System.UriBuilder "$SupabaseUrl/rest/v1/profiles"
        $listUri.Query = 'select=id,nombre,email&limit=10'
        $allProfiles = Invoke-RestMethod -Uri $listUri.Uri -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
        
        Write-Host ""
        Write-Host "Usuarios disponibles:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $allProfiles.Count; $i++) {
            $nombre = $allProfiles[$i].nombre
            $email = $allProfiles[$i].email
            Write-Host "  [$($i+1)] $nombre ($email)"
        }
        Write-Host ""
        
        $selection = Read-Host "Selecciona usuario (1-$($allProfiles.Count))"
        $UserId = $allProfiles[[int]$selection - 1].id
        $selectedName = $allProfiles[[int]$selection - 1].nombre
        Write-Host "  OK Usuario: $selectedName" -ForegroundColor Green
    }
    catch {
        Write-Host "Error listando usuarios: $_" -ForegroundColor Red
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
    Write-Host "  OK Canales: $Channels" -ForegroundColor Green
    
    # Seleccionar prioridad
    Write-Host ""
    Write-Host "Prioridades:" -ForegroundColor Cyan
    Write-Host "  [1] low  [2] normal  [3] high  [4] critical"
    $prioritySelection = Read-Host "Selecciona prioridad (1-4, default: 2)"
    switch ($prioritySelection) {
        "1" { $Priority = "low" }
        "3" { $Priority = "high" }
        "4" { $Priority = "critical" }
        default { $Priority = "normal" }
    }
    Write-Host "  OK Prioridad: $Priority" -ForegroundColor Green
    
    # Titulo y cuerpo
    Write-Host ""
    $inputTitle = Read-Host "Titulo (Enter para default)"
    if (-not [string]::IsNullOrEmpty($inputTitle)) { $Title = $inputTitle }
    
    $inputBody = Read-Host "Cuerpo (Enter para default)"
    if (-not [string]::IsNullOrEmpty($inputBody)) { $Body = $inputBody }
}

Write-Host ""

# Si no hay UserId, buscar debug user
if ([string]::IsNullOrEmpty($UserId)) {
    Write-Host "Buscando usuario debug..." -ForegroundColor Yellow
    
    try {
        $uri = New-Object System.UriBuilder "$SupabaseUrl/rest/v1/profiles"
        $uri.Query = 'email=eq.debug@debug.com&select=id,nombre,email'
        $profiles = Invoke-RestMethod -Uri $uri.Uri -Method GET -Headers ($Headers + @{"Accept-Profile" = "worker"})
        
        if ($null -eq $profiles -or $profiles.Count -eq 0) {
            Write-Host "  No se encontro debug@debug.com" -ForegroundColor Red
            Write-Host "  Usa -Interactive para seleccionar usuario" -ForegroundColor Yellow
            exit 1
        }
        
        $UserId = $profiles[0].id
        Write-Host "  OK Usuario: $($profiles[0].nombre)" -ForegroundColor Green
    }
    catch {
        Write-Host "  Error: $_" -ForegroundColor Red
        exit 1
    }
}

# Validar UUID
$uuidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
if (-not ($UserId -match $uuidPattern)) {
    Write-Host "Error: UserId no es UUID valido: $UserId" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Enviando notificacion:" -ForegroundColor Yellow
Write-Host "  Destinatario: $UserId"
Write-Host "  Titulo: $Title"
Write-Host "  Cuerpo: $Body"
Write-Host "  Prioridad: $Priority"
Write-Host "  Canales: $Channels"
Write-Host ""

# Convertir canales a array
$channelsArray = @($Channels -split ',' | ForEach-Object { $_.Trim() })

# Crear payload para la Edge Function
$notification = @{
    recipient_id = $UserId
    title = $Title
    body = $Body
    priority = $Priority
    category = $Category
    channels = $channelsArray
    source = "manual"
    source_ref = "test-script"
}

$jsonBody = $notification | ConvertTo-Json

try {
    # Llamar a la Edge Function notify (NO insertar directamente)
    $notifyUrl = "$SupabaseUrl/functions/v1/notify"
    Write-Host "Llamando Edge Function: $notifyUrl" -ForegroundColor Gray
    
    $result = Invoke-RestMethod -Uri $notifyUrl -Method POST -Headers $Headers -Body $jsonBody
    
    Write-Host ""
    Write-Host "Notificacion enviada!" -ForegroundColor Green
    Write-Host "  Success: $($result.success)"
    Write-Host "  Notification ID: $($result.notification_id)"
    
    if ($result.channel_results) {
        Write-Host "  Resultados por canal:" -ForegroundColor Cyan
        foreach ($cr in $result.channel_results) {
            $statusColor = if ($cr.status -eq "sent" -or $cr.status -eq "delivered") { "Green" } else { "Yellow" }
            Write-Host "    - $($cr.channel): $($cr.status)" -ForegroundColor $statusColor
            if ($cr.error) {
                # Mensajes amigables para errores comunes
                $friendlyError = $cr.error
                if ($cr.error -match "No push tokens|no tokens|not registered") {
                    $friendlyError = "No hay dispositivos registrados para push (el usuario debe abrir la app)"
                }
                Write-Host "      $friendlyError" -ForegroundColor Yellow
            }
        }
    }
}
catch {
    $errorMsg = $_.ToString()
    
    # Detectar errores de conexion
    if ($errorMsg -match "Unable to connect|Connection refused|No such host") {
        Write-Host ""
        Write-Host "Error de conexion:" -ForegroundColor Red
        Write-Host "  Las Edge Functions no estan corriendo." -ForegroundColor Yellow
        Write-Host "  Ejecuta: supabase functions serve --env-file supabase/.env.local" -ForegroundColor Cyan
        exit 1
    }
    
    Write-Host "Error al enviar:" -ForegroundColor Red
    Write-Host "  $errorMsg" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "=== LISTO ===" -ForegroundColor Cyan
