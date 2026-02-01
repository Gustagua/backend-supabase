# =============================================================================
# Script: test-notifications.ps1
# Descripcion: Ejecuta tests de las Edge Functions de notificaciones
# =============================================================================
# Uso:
#   .\test-notifications.ps1                    # Ejecuta todos los tests
#   .\test-notifications.ps1 -Test status       # Solo test de status
#   .\test-notifications.ps1 -Test notify       # Solo test de envio
#   .\test-notifications.ps1 -Test overdue      # Solo test de tareas atrasadas
#   .\test-notifications.ps1 -Test escalation   # Solo test de escalamiento
# =============================================================================

param(
    [Parameter()]
    [ValidateSet("all", "status", "notify", "overdue", "escalation")]
    [string]$Test = "all",
    
    [Parameter()]
    [string]$BaseUrl = "http://127.0.0.1:54321",
    
    [Parameter()]
    [string]$ServiceKey = ""
)

# Colores para output
function Write-Success($msg) { Write-Host "[OK] $msg" -ForegroundColor Green }
function Write-Err($msg) { Write-Host "[ERROR] $msg" -ForegroundColor Red }
function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Section($msg) { 
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  $msg" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
}

# Obtener service key si no se proporciono
if (-not $ServiceKey) {
    # Intentar leer del .env o config local
    $envFile = Join-Path $PSScriptRoot "..\docker\.env"
    if (Test-Path $envFile) {
        $envContent = Get-Content $envFile | Where-Object { $_ -match "^SERVICE_ROLE_KEY=" }
        if ($envContent) {
            $ServiceKey = ($envContent -split "=", 2)[1].Trim()
        }
    }
    
    # Default para desarrollo local de Supabase
    if (-not $ServiceKey) {
        $ServiceKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU"
        Write-Info "Usando service key de desarrollo local"
    }
}

$headers = @{
    "Authorization" = "Bearer $ServiceKey"
    "Content-Type" = "application/json"
}

$testFunctionUrl = "$BaseUrl/functions/v1/test-notifications"
$results = @{
    passed = 0
    failed = 0
    errors = @()
}

# =============================================================================
# TEST: Status (verificar que la funcion esta activa)
# =============================================================================
function Test-Status {
    Write-Section "TEST: Status"
    
    try {
        $response = Invoke-RestMethod -Uri "$testFunctionUrl/status" -Method Get -Headers $headers
        
        if ($response.status -eq "ok") {
            Write-Success "Funcion test-notifications activa"
            Write-Host "  Channels disponibles: $($response.channels -join ', ')" -ForegroundColor Gray
            Write-Host "  Timestamp: $($response.timestamp)" -ForegroundColor Gray
            $script:results.passed++
        } else {
            Write-Err "Status inesperado: $($response | ConvertTo-Json)"
            $script:results.failed++
        }
    } catch {
        Write-Err "Error conectando a test-notifications: $_"
        $script:results.failed++
        $script:results.errors += "Status: $_"
    }
}

# =============================================================================
# TEST: Notify (enviar notificacion de prueba)
# =============================================================================
function Test-Notify {
    Write-Section "TEST: Notify (envio de notificacion)"
    
    $body = @{
        recipient_id = "00000000-0000-0000-0000-000000000001"
        channels = @("inapp")
        title = "Test desde PowerShell"
        body = "Esta es una notificacion de prueba ejecutada desde el script de testing."
        priority = "normal"
        data = @{
            test = $true
            timestamp = (Get-Date -Format "o")
        }
    } | ConvertTo-Json -Depth 3
    
    try {
        $response = Invoke-RestMethod -Uri "$testFunctionUrl/notify" -Method Post -Headers $headers -Body $body
        
        if ($response.test_results) {
            Write-Success "Notificacion de prueba enviada"
            
            foreach ($result in $response.test_results) {
                if ($result.simulated) {
                    $icon = "[SIM]"
                } elseif ($result.success) {
                    $icon = "[OK]"
                } else {
                    $icon = "[ERR]"
                }
                Write-Host "  $icon Canal $($result.channel): $($result.message)" -ForegroundColor Gray
            }
            
            $script:results.passed++
        } else {
            Write-Err "Respuesta inesperada: $($response | ConvertTo-Json)"
            $script:results.failed++
        }
    } catch {
        Write-Err "Error enviando notificacion: $_"
        $script:results.failed++
        $script:results.errors += "Notify: $_"
    }
}

# =============================================================================
# TEST: Overdue (simular verificacion de tareas atrasadas)
# =============================================================================
function Test-Overdue {
    Write-Section "TEST: Overdue (tareas atrasadas)"
    
    try {
        $response = Invoke-RestMethod -Uri "$testFunctionUrl/overdue" -Method Post -Headers $headers -Body "{}"
        
        if ($null -ne $response.overdue_tasks_found) {
            Write-Success "Verificacion de tareas atrasadas completada"
            Write-Host "  Tareas atrasadas encontradas: $($response.overdue_tasks_found)" -ForegroundColor Gray
            Write-Host "  Notificaciones simuladas: $($response.notifications_simulated)" -ForegroundColor Gray
            
            if ($response.sample_tasks -and $response.sample_tasks.Count -gt 0) {
                Write-Host ""
                Write-Host "  Ejemplos de tareas:" -ForegroundColor Gray
                $response.sample_tasks | Select-Object -First 3 | ForEach-Object {
                    Write-Host "    - $($_.tarea_nombre) en $($_.piscina_nombre) ($($_.dias_atraso) dias)" -ForegroundColor DarkGray
                }
            }
            
            $script:results.passed++
        } else {
            Write-Err "Respuesta inesperada: $($response | ConvertTo-Json)"
            $script:results.failed++
        }
    } catch {
        Write-Err "Error verificando tareas atrasadas: $_"
        $script:results.failed++
        $script:results.errors += "Overdue: $_"
    }
}

# =============================================================================
# TEST: Escalation (probar logica de escalamiento)
# =============================================================================
function Test-Escalation {
    Write-Section "TEST: Escalation (reglas de escalamiento)"
    
    $testCases = @(
        @{ dias = 1; expected_roles = @("piletero"); expected_channels = @("inapp") },
        @{ dias = 3; expected_roles = @("piletero", "supervisor"); expected_channels = @("inapp", "whatsapp") },
        @{ dias = 7; expected_roles = @("piletero", "supervisor", "admin"); expected_channels = @("inapp", "whatsapp", "email") }
    )
    
    foreach ($case in $testCases) {
        $body = @{
            dias_atraso = $case.dias
            reglas = @(
                @{ dias_atraso_min = 1; dias_atraso_max = 2; destinatarios = @("piletero"); canales = @("inapp") },
                @{ dias_atraso_min = 3; dias_atraso_max = 6; destinatarios = @("piletero", "supervisor"); canales = @("inapp", "whatsapp") },
                @{ dias_atraso_min = 7; dias_atraso_max = $null; destinatarios = @("piletero", "supervisor", "admin"); canales = @("inapp", "whatsapp", "email") }
            )
        } | ConvertTo-Json -Depth 4
        
        try {
            $response = Invoke-RestMethod -Uri "$testFunctionUrl/escalation" -Method Post -Headers $headers -Body $body
            
            $rolesMatch = ($response.destinatarios | Sort-Object) -join "," -eq ($case.expected_roles | Sort-Object) -join ","
            $channelsMatch = ($response.canales | Sort-Object) -join "," -eq ($case.expected_channels | Sort-Object) -join ","
            
            if ($rolesMatch -and $channelsMatch) {
                Write-Success "Escalamiento para $($case.dias) dia(s): destinatarios=$($response.destinatarios -join ','), canales=$($response.canales -join ',')"
                $script:results.passed++
            } else {
                Write-Err "Escalamiento para $($case.dias) dia(s) incorrecto"
                Write-Host "  Esperado: roles=[$($case.expected_roles -join ',')], canales=[$($case.expected_channels -join ',')]" -ForegroundColor Gray
                Write-Host "  Obtenido: roles=[$($response.destinatarios -join ',')], canales=[$($response.canales -join ',')]" -ForegroundColor Gray
                $script:results.failed++
            }
        } catch {
            Write-Err "Error en test de escalamiento ($($case.dias) dias): $_"
            $script:results.failed++
            $script:results.errors += "Escalation ($($case.dias) dias): $_"
        }
    }
}

# =============================================================================
# EJECUCION PRINCIPAL
# =============================================================================

Write-Host ""
Write-Host "================================================================" -ForegroundColor Magenta
Write-Host "    GUSTAGUA - Test Suite: Sistema de Notificaciones" -ForegroundColor Magenta
Write-Host "================================================================" -ForegroundColor Magenta
Write-Host ""
Write-Info "Base URL: $BaseUrl"
Write-Info "Test Function: $testFunctionUrl"
Write-Host ""

# Ejecutar tests segun el parametro
switch ($Test) {
    "status"     { Test-Status }
    "notify"     { Test-Notify }
    "overdue"    { Test-Overdue }
    "escalation" { Test-Escalation }
    "all"        { 
        Test-Status
        Test-Notify
        Test-Overdue
        Test-Escalation
    }
}

# =============================================================================
# RESUMEN
# =============================================================================

Write-Section "RESUMEN"

$total = $results.passed + $results.failed
if ($total -gt 0) {
    $passRate = [math]::Round(($results.passed / $total) * 100, 1)
} else {
    $passRate = 0
}

if ($results.failed -eq 0) {
    Write-Host "  Tests pasados:  $($results.passed)/$total ($passRate%)" -ForegroundColor Green
} else {
    Write-Host "  Tests pasados:  $($results.passed)/$total ($passRate%)" -ForegroundColor Yellow
}

if ($results.failed -gt 0) {
    Write-Host "  Tests fallidos: $($results.failed)" -ForegroundColor Red
} else {
    Write-Host "  Tests fallidos: $($results.failed)" -ForegroundColor Green
}

if ($results.errors.Count -gt 0) {
    Write-Host ""
    Write-Host "  Errores:" -ForegroundColor Red
    foreach ($err in $results.errors) {
        Write-Host "    - $err" -ForegroundColor DarkRed
    }
}

Write-Host ""

# Exit code para CI/CD
if ($results.failed -gt 0) {
    exit 1
}
exit 0
