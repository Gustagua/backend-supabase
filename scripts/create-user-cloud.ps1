# ============================================================
# Script: Crear usuario en Supabase (interactivo)
# ============================================================
# Uso: .\scripts\create-user-cloud.ps1
#
# Permite crear dos tipos de usuarios:
#   - Worker  (piletero, admin, supervisor, etc.) → worker.profiles
#   - Cliente (cuenta individual o empresa)        → clients.cuentas
# ============================================================

$ErrorActionPreference = 'Stop'

# ─── Helpers de UI ───────────────────────────────────────────

function Write-Title {
    param([string]$Text)
    $line = '─' * ($Text.Length + 4)
    Write-Host ""
    Write-Host "  ┌$line┐" -ForegroundColor DarkCyan
    Write-Host "  │  $Text  │" -ForegroundColor Cyan
    Write-Host "  └$line┘" -ForegroundColor DarkCyan
    Write-Host ""
}

function Read-Required {
    param([string]$Prompt)
    do {
        $val = Read-Host "  $Prompt"
    } while ([string]::IsNullOrWhiteSpace($val))
    return $val.Trim()
}

function Read-Optional {
    param([string]$Prompt)
    $val = Read-Host "  $Prompt (enter para omitir)"
    return $val.Trim()
}

function Select-One {
    param([string]$Prompt, [string[]]$Options)
    Write-Host "  $Prompt" -ForegroundColor Yellow
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host "    [$($i + 1)] $($Options[$i])"
    }
    do {
        $raw = Read-Host "  Opción"
        $n = 0
        $valid = [int]::TryParse($raw.Trim(), [ref]$n) -and $n -ge 1 -and $n -le $Options.Count
    } while (-not $valid)
    return $n - 1   # retorna índice 0-based
}

function Select-Many {
    param([string]$Prompt, [string[]]$Options, [switch]$Required)
    Write-Host ""
    Write-Host "  $Prompt" -ForegroundColor Yellow
    Write-Host "  (números separados por coma, ej: 1,3  |  0 = ninguno)" -ForegroundColor DarkGray
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host "    [$($i + 1)] $($Options[$i])"
    }
    do {
        $raw = Read-Host "  Selección"
        if ($raw.Trim() -eq '0') { 
            if ($Required) {
                Write-Host "  Debés elegir al menos una opción." -ForegroundColor Red
                $idxs = @()
            } else {
                return @()
            }
        } else {
            $idxs = $raw -split ',' | ForEach-Object {
                $n = 0
                if ([int]::TryParse($_.Trim(), [ref]$n) -and $n -ge 1 -and $n -le $Options.Count) { $n - 1 }
            } | Where-Object { $null -ne $_ }
            $idxs = @($idxs | Select-Object -Unique)
        }
    } while ($Required -and $idxs.Count -eq 0)
    return $idxs
}

function Read-SecurePassword {
    do {
        $p1 = Read-Host "  Contraseña (mín. 6 caracteres)" -AsSecureString
        $p2 = Read-Host "  Confirmar contraseña"           -AsSecureString
        $s1 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
                  [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1))
        $s2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
                  [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2))
        if ($s1 -ne $s2)      { Write-Host "  ✗ Las contraseñas no coinciden." -ForegroundColor Red; $s1 = '' }
        if ($s1.Length -lt 6) { Write-Host "  ✗ Mínimo 6 caracteres."          -ForegroundColor Red; $s1 = '' }
    } while ([string]::IsNullOrEmpty($s1))
    return $s1
}

function Build-Headers {
    param([string]$Key, [string]$Profile = '', [switch]$Read)
    $h = @{
        'Authorization' = "Bearer $Key"
        'apikey'        = $Key
        'Content-Type'  = 'application/json'
        'Prefer'        = 'return=representation'
    }
    if ($Profile) {
        if ($Read) { $h['Accept-Profile']  = $Profile }
        else       { $h['Content-Profile'] = $Profile }
    }
    return $h
}

function Invoke-Rest {
    param([string]$Method, [string]$Uri, [hashtable]$Headers, [string]$Body = '')
    $params = @{ Method = $Method; Uri = $Uri; Headers = $Headers; ErrorAction = 'Stop' }
    if ($Body) { $params['Body'] = $Body }
    return Invoke-RestMethod @params
}

# ─── Inicio ──────────────────────────────────────────────────

Clear-Host
Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║     GUSTAGUA  ·  Crear usuario en la nube   ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════╝" -ForegroundColor Cyan

# ─── 1. Entorno ──────────────────────────────────────────────

Write-Title "Entorno"

$envIdx = Select-One "¿En qué entorno?" @(
    "Local        (http://localhost:54321)",
    "Cloud        (URL del proyecto en env.local.json)"
)

if ($envIdx -eq 0) {
    $SUPABASE_URL     = 'http://localhost:54321'
    # Clave service_role estándar de Supabase local (no es secreta)
    $SERVICE_ROLE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU'
    Write-Host "  URL: $SUPABASE_URL" -ForegroundColor DarkGray
} else {
    $envFile = Join-Path $PSScriptRoot 'env.local.json'
    if (Test-Path $envFile) {
        $envData      = Get-Content $envFile -Raw | ConvertFrom-Json
        $SUPABASE_URL = $envData.SUPABASE_URL_PROD
        Write-Host "  URL: $SUPABASE_URL" -ForegroundColor DarkGray
    } else {
        $SUPABASE_URL = Read-Required "URL del proyecto Supabase (ej: https://xxxx.supabase.co)"
    }
    Write-Host ""
    Write-Host "  La SERVICE_ROLE_KEY la encontrás en:" -ForegroundColor DarkGray
    Write-Host "  Supabase Dashboard → Project Settings → API → service_role" -ForegroundColor DarkGray
    Write-Host ""
    $SERVICE_ROLE_KEY = Read-Required "SERVICE_ROLE_KEY"
}

# Verificar conexión
Write-Host ""
Write-Host "  Verificando conexión..." -ForegroundColor Yellow
try {
    Invoke-RestMethod -Uri "$SUPABASE_URL/auth/v1/health" -Method Get -TimeoutSec 8 | Out-Null
    Write-Host "  ✓ Conectado" -ForegroundColor Green
} catch {
    Write-Host "  ✗ No se pudo conectar a $SUPABASE_URL" -ForegroundColor Red
    Write-Host "  Error: $($_.Exception.Message)" -ForegroundColor DarkRed
    exit 1
}

$KEY = $SERVICE_ROLE_KEY

# ─── 2. Tipo de usuario ───────────────────────────────────────

Write-Title "Tipo de usuario"

$typeIdx = Select-One "¿Qué tipo de usuario querés crear?" @(
    "Worker  — Empleado de Gustagua (piletero, admin, supervisor...)",
    "Cliente — Cuenta de cliente (hotel, empresa, individual)"
)

# ═══════════════════════════════════════════════════════════════
#  FLUJO WORKER
# ═══════════════════════════════════════════════════════════════

if ($typeIdx -eq 0) {

    Write-Title "Datos del Worker"

    $email    = Read-Required "Email"
    $password = Read-SecurePassword
    $nombre   = Read-Required "Nombre"
    $apellido = Read-Optional "Apellido"
    $telefono = Read-Optional "Teléfono"

    # Roles disponibles
    $roleCodigos = @('piletero',  'admin',             'supervisor_pileteria',            'gestor_stock')
    $roleLabels  = @('Piletero  (campo, carga reportes)',
                     'Admin     (acceso total al sistema)',
                     'Supervisor Piletería (revisa reportes)',
                     'Gestor de Stock (administra inventario)')

    $roleIdxs = Select-Many "Roles a asignar:" $roleLabels -Required
    $rolesSeleccionados = @($roleIdxs | ForEach-Object { $roleCodigos[$_] })

    # ¿Asignar cuentas de clientes?
    Write-Host ""
    $asignarCuentas = Read-Host "  ¿Asignar cuentas de clientes a este worker? (s/N)"
    $cuentaIdsSeleccionadas = @()

    if ($asignarCuentas -imatch '^s') {
        Write-Host "  Cargando cuentas disponibles..." -ForegroundColor DarkGray
        try {
            $cuentasDisp = Invoke-Rest -Method Get `
                -Uri "$SUPABASE_URL/rest/v1/cuentas?activo=eq.true&select=id,nombre,tipo&order=nombre" `
                -Headers (Build-Headers -Key $KEY -Profile 'clients' -Read)

            if (@($cuentasDisp).Count -eq 0) {
                Write-Host "  (no hay cuentas registradas todavía)" -ForegroundColor Yellow
            } else {
                $cuentaLabels = @($cuentasDisp | ForEach-Object { "$($_.nombre)  [$($_.tipo)]" })
                $cuentaIdxs   = Select-Many "Cuentas a asignar:" $cuentaLabels
                $cuentaIdsSeleccionadas = @($cuentaIdxs | ForEach-Object { $cuentasDisp[$_].id })
            }
        } catch {
            Write-Host "  No se pudieron cargar las cuentas: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # ── Resumen ──
    Write-Title "Resumen — Worker"
    Write-Host "  Email    : $email"
    Write-Host "  Nombre   : $nombre$(if ($apellido) { " $apellido" })"
    if ($telefono) { Write-Host "  Teléfono : $telefono" }
    Write-Host "  Roles    : $($rolesSeleccionados -join ', ')"
    if ($cuentaIdsSeleccionadas.Count -gt 0) {
        Write-Host "  Cuentas  : $($cuentaIdsSeleccionadas.Count) cuenta(s) asignada(s)"
    }
    Write-Host ""
    $ok = Read-Host "  ¿Crear? (S/n)"
    if ($ok -imatch '^n') { Write-Host "  Cancelado." -ForegroundColor Yellow; exit 0 }

    # ── Crear auth user ──
    Write-Host ""
    Write-Host "  [1/4] Creando usuario en Auth..." -ForegroundColor Yellow
    $authBody = [ordered]@{ email = $email; password = $password; email_confirm = $true } | ConvertTo-Json
    try {
        $authResp = Invoke-Rest -Method Post `
            -Uri "$SUPABASE_URL/auth/v1/admin/users" `
            -Headers (Build-Headers -Key $KEY) `
            -Body $authBody
        $userId = $authResp.id
        Write-Host "       ✓ Auth user: $userId" -ForegroundColor Green
    } catch {
        $code = $_.Exception.Response.StatusCode.value__
        if ($code -eq 422) {
            Write-Host "  ✗ El email '$email' ya existe en este proyecto." -ForegroundColor Red
        } else {
            Write-Host "  ✗ Error Auth ($code): $($_.Exception.Message)" -ForegroundColor Red
        }
        exit 1
    }

    # ── Crear perfil worker ──
    Write-Host "  [2/4] Creando perfil worker..." -ForegroundColor Yellow
    $profileObj = [ordered]@{ id = $userId; nombre = $nombre; email = $email; activo = $true }
    if ($apellido) { $profileObj['apellido'] = $apellido }
    if ($telefono) { $profileObj['telefono'] = $telefono }

    try {
        Invoke-Rest -Method Post `
            -Uri "$SUPABASE_URL/rest/v1/profiles" `
            -Headers (Build-Headers -Key $KEY -Profile 'worker') `
            -Body ($profileObj | ConvertTo-Json) | Out-Null
        Write-Host "       ✓ Perfil creado" -ForegroundColor Green
    } catch {
        Write-Host "  ✗ Error perfil: $($_.Exception.Message)" -ForegroundColor Red
        # Rollback
        try { Invoke-Rest -Method Delete -Uri "$SUPABASE_URL/auth/v1/admin/users/$userId" -Headers (Build-Headers -Key $KEY) | Out-Null } catch {}
        exit 1
    }

    # ── Asignar roles ──
    if ($rolesSeleccionados.Count -gt 0) {
        Write-Host "  [3/4] Asignando roles..." -ForegroundColor Yellow
        $inCodigos = $rolesSeleccionados -join ','
        try {
            $rolesDB = Invoke-Rest -Method Get `
                -Uri "$SUPABASE_URL/rest/v1/roles?codigo=in.($inCodigos)&select=id,codigo" `
                -Headers (Build-Headers -Key $KEY -Profile 'worker' -Read)

            foreach ($r in @($rolesDB)) {
                $rb = [ordered]@{ user_id = $userId; role_id = $r.id } | ConvertTo-Json
                Invoke-Rest -Method Post `
                    -Uri "$SUPABASE_URL/rest/v1/user_roles" `
                    -Headers (Build-Headers -Key $KEY -Profile 'worker') `
                    -Body $rb | Out-Null
            }
            Write-Host "       ✓ Roles: $($rolesSeleccionados -join ', ')" -ForegroundColor Green
        } catch {
            Write-Host "       ! Roles no asignados: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  [3/4] Sin roles (omitido)" -ForegroundColor DarkGray
    }

    # ── Asignar cuentas ──
    if ($cuentaIdsSeleccionadas.Count -gt 0) {
        Write-Host "  [4/4] Asignando cuentas..." -ForegroundColor Yellow
        $esPrimero = $true
        foreach ($cid in $cuentaIdsSeleccionadas) {
            $cb = [ordered]@{ user_id = $userId; cuenta_id = $cid; es_principal = $esPrimero } | ConvertTo-Json
            try {
                Invoke-Rest -Method Post `
                    -Uri "$SUPABASE_URL/rest/v1/user_cuentas" `
                    -Headers (Build-Headers -Key $KEY -Profile 'worker') `
                    -Body $cb | Out-Null
            } catch {
                Write-Host "       ! cuenta $cid no asignada: $($_.Exception.Message)" -ForegroundColor Yellow
            }
            $esPrimero = $false
        }
        Write-Host "       ✓ $($cuentaIdsSeleccionadas.Count) cuenta(s) asignada(s)" -ForegroundColor Green
    } else {
        Write-Host "  [4/4] Sin cuentas (omitido)" -ForegroundColor DarkGray
    }

    Write-Host ""
    Write-Host "  ╔══════════════════════════════════════════════╗" -ForegroundColor Green
    Write-Host "  ║  ✓  Worker creado exitosamente               ║" -ForegroundColor Green
    Write-Host "  ╚══════════════════════════════════════════════╝" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Email  : $email" -ForegroundColor White
    Write-Host "  UserID : $userId" -ForegroundColor DarkGray
    Write-Host ""

# ═══════════════════════════════════════════════════════════════
#  FLUJO CLIENTE
# ═══════════════════════════════════════════════════════════════

} else {

    Write-Title "Datos de la Cuenta de Cliente"

    $tipoOpts   = @('individual', 'empresa', 'interno')
    $tipoLabels = @(
        "Individual  — Persona física con piscina(s)",
        "Empresa     — Hotel, country, complejo, etc.",
        "Interno     — Uso interno de Gustagua"
    )
    $tipoIdx    = Select-One "Tipo de cuenta:" $tipoLabels
    $tipoCuenta = $tipoOpts[$tipoIdx]

    $nombreCuenta = Read-Required "Nombre de la cuenta"
    $razonSocial  = Read-Optional "Razón social"
    $cuit         = Read-Optional "CUIT"
    $direccion    = Read-Optional "Dirección"
    $telCuenta    = Read-Optional "Teléfono"
    $emailCuenta  = Read-Optional "Email de la cuenta"

    $svcOpts   = @('pileteria', 'trabajos', 'stock')
    $svcLabels = @(
        "Piletería  (gestión de piscinas y reportes)",
        "Trabajos   (proyectos y órdenes de trabajo)",
        "Stock      (acceso al inventario)"
    )
    $svcIdxs   = Select-Many "Servicios contratados:" $svcLabels
    $servicios = @($svcIdxs | ForEach-Object { $svcOpts[$_] })

    # ¿Crear usuario de acceso?
    Write-Host ""
    $crearUser = Read-Host "  ¿Crear un usuario de acceso para esta cuenta? (S/n)"

    $userEmail = $null; $userPassword = $null; $esTitular = $false; $permisos = @()

    if (-not ($crearUser -imatch '^n')) {
        Write-Title "Usuario de la Cuenta"

        $userEmail    = Read-Required "Email del usuario"
        $userPassword = Read-SecurePassword

        $titInput  = Read-Host "  ¿Es titular de la cuenta? (S/n)"
        $esTitular = -not ($titInput -imatch '^n')

        if ($tipoCuenta -eq 'empresa') {
            $permOpts = @(
                'pileteria.ver', 'pileteria.reportes', 'pileteria.iot', 'pileteria.incidentes',
                'trabajos.ver',  'trabajos.presupuestos', 'trabajos.aprobar',
                'stock.ver',     'stock.comprar', 'stock.historial'
            )
            $permIdxs = Select-Many "Permisos del usuario:" $permOpts
            $permisos = @($permIdxs | ForEach-Object { $permOpts[$_] })
        } else {
            # Individual/Interno: acceso de lectura completo por defecto
            $permisos = @('pileteria.ver', 'trabajos.ver', 'stock.ver')
            Write-Host "  Permisos por defecto: $($permisos -join ', ')" -ForegroundColor DarkGray
        }
    }

    # ── Resumen ──
    Write-Title "Resumen — Cliente"
    Write-Host "  Tipo          : $tipoCuenta"
    Write-Host "  Nombre        : $nombreCuenta"
    if ($razonSocial) { Write-Host "  Razón social  : $razonSocial" }
    if ($cuit)        { Write-Host "  CUIT          : $cuit" }
    if ($direccion)   { Write-Host "  Dirección     : $direccion" }
    if ($telCuenta)   { Write-Host "  Teléfono      : $telCuenta" }
    if ($emailCuenta) { Write-Host "  Email cuenta  : $emailCuenta" }
    Write-Host "  Servicios     : $(if ($servicios.Count -gt 0) { $servicios -join ', ' } else { '(ninguno)' })"
    if ($userEmail) {
        Write-Host ""
        Write-Host "  Usuario email : $userEmail"
        Write-Host "  Titular       : $esTitular"
        Write-Host "  Permisos      : $($permisos -join ', ')"
    }
    Write-Host ""
    $ok = Read-Host "  ¿Crear? (S/n)"
    if ($ok -imatch '^n') { Write-Host "  Cancelado." -ForegroundColor Yellow; exit 0 }

    # ── Crear cuenta cliente ──
    Write-Host ""
    Write-Host "  [1/$(if ($userEmail) { 3 } else { 1 })] Creando cuenta de cliente..." -ForegroundColor Yellow

    $cuentaObj = [ordered]@{
        tipo                  = $tipoCuenta
        nombre                = $nombreCuenta
        servicios_contratados = $servicios
        activo                = $true
    }
    if ($razonSocial) { $cuentaObj['razon_social']  = $razonSocial }
    if ($cuit)        { $cuentaObj['cuit']           = $cuit }
    if ($direccion)   { $cuentaObj['direccion']      = $direccion }
    if ($telCuenta)   { $cuentaObj['telefono']       = $telCuenta }
    if ($emailCuenta) { $cuentaObj['email']          = $emailCuenta }

    try {
        $cuentaResp = Invoke-Rest -Method Post `
            -Uri "$SUPABASE_URL/rest/v1/cuentas" `
            -Headers (Build-Headers -Key $KEY -Profile 'clients') `
            -Body ($cuentaObj | ConvertTo-Json -Depth 5)
        $cuentaId = $cuentaResp.id
        Write-Host "       ✓ Cuenta: $cuentaId" -ForegroundColor Green
    } catch {
        Write-Host "  ✗ Error creando cuenta: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    $userIdCliente = $null

    if ($userEmail) {
        # ── Crear auth user ──
        Write-Host "  [2/3] Creando usuario en Auth..." -ForegroundColor Yellow
        $authBody = [ordered]@{ email = $userEmail; password = $userPassword; email_confirm = $true } | ConvertTo-Json
        try {
            $authResp      = Invoke-Rest -Method Post `
                -Uri "$SUPABASE_URL/auth/v1/admin/users" `
                -Headers (Build-Headers -Key $KEY) `
                -Body $authBody
            $userIdCliente = $authResp.id
            Write-Host "       ✓ Auth user: $userIdCliente" -ForegroundColor Green
        } catch {
            $code = $_.Exception.Response.StatusCode.value__
            if ($code -eq 422) {
                Write-Host "  ✗ El email '$userEmail' ya existe en este proyecto." -ForegroundColor Red
            } else {
                Write-Host "  ✗ Error Auth ($code): $($_.Exception.Message)" -ForegroundColor Red
            }
            exit 1
        }

        # ── Vincular usuario a cuenta ──
        Write-Host "  [3/3] Vinculando usuario a la cuenta..." -ForegroundColor Yellow
        $vinculoObj = [ordered]@{
            cuenta_id  = $cuentaId
            user_id    = $userIdCliente
            es_titular = $esTitular
            permisos   = $permisos
            activo     = $true
        }
        try {
            Invoke-Rest -Method Post `
                -Uri "$SUPABASE_URL/rest/v1/cuenta_usuarios" `
                -Headers (Build-Headers -Key $KEY -Profile 'clients') `
                -Body ($vinculoObj | ConvertTo-Json -Depth 5) | Out-Null
            Write-Host "       ✓ Vinculado $(if ($esTitular) { '(titular)' })" -ForegroundColor Green
        } catch {
            Write-Host "       ! No se pudo vincular: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    Write-Host ""
    Write-Host "  ╔══════════════════════════════════════════════╗" -ForegroundColor Green
    Write-Host "  ║  ✓  Cliente creado exitosamente              ║" -ForegroundColor Green
    Write-Host "  ╚══════════════════════════════════════════════╝" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Cuenta ID : $cuentaId" -ForegroundColor White
    if ($userIdCliente) {
        Write-Host "  User  ID  : $userIdCliente" -ForegroundColor DarkGray
        Write-Host "  Email     : $userEmail"     -ForegroundColor DarkGray
    }
    Write-Host ""
}
