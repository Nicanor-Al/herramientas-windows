<#
.SYNOPSIS
    Monitor de cortes de red: registra cada corte con hora, duracion y responsable.

.DESCRIPTION
    Cada pocos segundos hace ping al router (puerta de enlace) y a destinos de
    internet. En lugar de guardar cada ping, registra solo los CAMBIOS:
    cuando se corta, cuando vuelve y cuanto duro.

    Como clasifica un corte:
      - Red local : el router no responde (cable, WiFi, switch o el router mismo).
      - Proveedor : el router responde, pero ningun destino de internet.
      - Sin internet (causa sin determinar): cuando no se puede chequear el router.

    Para evitar falsos cortes:
      - Hay corte solo si fallan TODOS los destinos de internet.
      - Hacen falta varias fallas seguidas (-FallasParaCorte) para declararlo.
      - Si el router no responde ping desde el inicio pero internet si (comun en
        redes de empresa), el chequeo del router se desactiva.

    No necesita permisos de administrador.
    Se termina con la tecla Q (o Ctrl+C) y muestra un resumen.

    Archivos en .\logs\:
      cortes_<fecha_hora>.log : detalle de la sesion.
      cortes.csv              : todos los cortes de todas las sesiones (para Excel).

.PARAMETER Destinos
    Destinos de internet a probar. Por defecto 8.8.8.8 (Google) y 1.1.1.1 (Cloudflare).
    Acepta nombres o IPs, separados por comas.

.PARAMETER Router
    IP del router. Si no se indica, se detecta sola.

.PARAMETER SinRouter
    No chequea el router (los cortes quedan como "causa sin determinar").

.PARAMETER Intervalo
    Segundos entre cada prueba. Por defecto 2.

.PARAMETER FallasParaCorte
    Fallas seguidas para declarar un corte. Por defecto 3.

.PARAMETER Horas
    Cuantas horas monitorear. 0 (por defecto) = hasta que lo cortes con Q.

.EXAMPLE
    .\MonitorCortes.bat
    Monitorea hasta que aprietes Q.

.EXAMPLE
    .\MonitorCortes.bat -Horas 8
    Una jornada laboral.

.EXAMPLE
    .\MonitorCortes.bat -Destinos "10.0.0.5,www.google.com"
    Si la red de la empresa bloquea los destinos por defecto.
#>
[CmdletBinding()]
param(
    [string[]]$Destinos = @('8.8.8.8', '1.1.1.1'),
    [string]$Router,
    [switch]$SinRouter,
    [ValidateRange(1, 60)][int]$Intervalo = 2,
    [ValidateRange(200, 5000)][int]$TimeoutMs = 1000,
    [ValidateRange(1, 20)][int]$FallasParaCorte = 3,
    [ValidateRange(0, 720)][double]$Horas = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Desde un .bat, una lista llega como un solo texto: se aceptan valores separados por comas.
$Destinos = @($Destinos | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

# ---------------------------------------------------------------------------
# Logs
# ---------------------------------------------------------------------------
$carpetaLogs = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Path $carpetaLogs -Force | Out-Null
$archivoLog = Join-Path $carpetaLogs ('cortes_{0:yyyy-MM-dd_HHmm}.log' -f (Get-Date))
$archivoCsv = Join-Path $carpetaLogs 'cortes.csv'

function Write-Log {
    param([Parameter(Mandatory)][string]$Mensaje, [string]$Color = 'Gray')
    $linea = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Mensaje
    Add-Content -LiteralPath $archivoLog -Value $linea -Encoding UTF8
    Write-Host $linea -ForegroundColor $Color
}

function Format-Duracion {
    param([TimeSpan]$Tiempo)
    if ($Tiempo.TotalHours -ge 1) { '{0} h {1} min' -f [int][math]::Floor($Tiempo.TotalHours), $Tiempo.Minutes }
    elseif ($Tiempo.TotalMinutes -ge 1) { '{0} min {1} s' -f $Tiempo.Minutes, $Tiempo.Seconds }
    else { '{0} s' -f [int]$Tiempo.TotalSeconds }
}

# ---------------------------------------------------------------------------
# Pruebas de red
# ---------------------------------------------------------------------------
$pinger = New-Object System.Net.NetworkInformation.Ping

# Devuelve la latencia en ms, o -1 si no hubo respuesta.
function Test-Ping {
    param([string]$Destino)
    try {
        $respuesta = $pinger.Send($Destino, $TimeoutMs)
        if ($respuesta.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
            return [int]$respuesta.RoundtripTime
        }
    }
    catch {
        # Nombre que no resuelve, red caida, etc.: cuenta como falla.
    }
    return -1
}

# Primera prueba de internet que responda (o -1 si fallan todas).
function Test-Internet {
    foreach ($destino in $Destinos) {
        $ms = Test-Ping $destino
        if ($ms -ge 0) { return $ms }
    }
    return -1
}

function Get-RouterPredeterminado {
    try {
        $ruta = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
            Where-Object { $_.NextHop -and $_.NextHop -ne '0.0.0.0' } |
            Sort-Object RouteMetric |
            Select-Object -First 1
        if ($ruta) { return [string]$ruta.NextHop }
    }
    catch { }
    return $null
}

# ---------------------------------------------------------------------------
# Preparacion
# ---------------------------------------------------------------------------
Clear-Host
$usarRouter = -not $SinRouter
if ($usarRouter -and -not $Router) { $Router = Get-RouterPredeterminado }
if ($usarRouter -and -not $Router) {
    Write-Host 'No pude detectar el router: los cortes quedan como "causa sin determinar".' -ForegroundColor Yellow
    $usarRouter = $false
}

if ($usarRouter) {
    $routerInicial   = Test-Ping $Router
    $internetInicial = Test-Internet
    if ($routerInicial -lt 0 -and $internetInicial -ge 0) {
        Write-Host "El router $Router no responde ping pero internet si (habitual en redes de empresa)." -ForegroundColor Yellow
        Write-Host 'Desactivo el chequeo del router para no registrar cortes falsos.' -ForegroundColor Yellow
        $usarRouter = $false
    }
}

Write-Host '=============================================' -ForegroundColor Cyan
Write-Host '            MONITOR DE CORTES DE RED          ' -ForegroundColor Cyan
Write-Host '=============================================' -ForegroundColor Cyan
Write-Host ('Router   : {0}' -f $(if ($usarRouter) { $Router } else { '(sin chequear)' }))
Write-Host ('Internet : {0}' -f ($Destinos -join ', '))
Write-Host ('Prueba cada {0} s; corte tras {1} fallas seguidas.' -f $Intervalo, $FallasParaCorte)
Write-Host ('Duracion : {0}' -f $(if ($Horas -gt 0) { "$Horas horas" } else { 'hasta que aprietes Q' }))
Write-Host "Log      : $archivoLog" -ForegroundColor DarkGray
Write-Host ''
Write-Log ('INICIO   Router: {0} | Destinos: {1}' -f $(if ($usarRouter) { $Router } else { 'sin chequear' }), ($Destinos -join ', ')) 'Cyan'

# ---------------------------------------------------------------------------
# Bucle principal
# ---------------------------------------------------------------------------
$enCorte        = $false
$fallasSeguidas = 0
$primeraFalla   = $null
$inicioCorte    = $null
$tipoCorte      = ''
$cortes         = New-Object System.Collections.Generic.List[object]
$inicioMonitor  = Get-Date
$finMonitor     = if ($Horas -gt 0) { $inicioMonitor.AddHours($Horas) } else { [datetime]::MaxValue }
$lineaAbierta   = $false   # hay una linea de estado sin salto de linea en pantalla

function Close-Corte {
    param([datetime]$Fin, [string]$Nota = '')
    $duracion = $Fin - $script:inicioCorte
    $corte = [pscustomobject]@{
        Inicio   = $script:inicioCorte.ToString('yyyy-MM-dd HH:mm:ss')
        Fin      = $Fin.ToString('yyyy-MM-dd HH:mm:ss')
        Segundos = [int]$duracion.TotalSeconds
        Duracion = Format-Duracion $duracion
        Tipo     = $script:tipoCorte
        Equipo   = $env:COMPUTERNAME
        Nota     = $Nota
    }
    $script:cortes.Add($corte)
    try {
        $corte | Export-Csv -LiteralPath $archivoCsv -Append -NoTypeInformation -UseCulture -Encoding UTF8
    }
    catch {
        # Pasa si el CSV esta abierto en Excel: el corte queda igual en el log.
        Write-Host ''
        Write-Log ('AVISO    No pude escribir en cortes.csv (esta abierto en Excel?). El corte quedo en este log.') 'Yellow'
    }
    return $duracion
}

try {
    while ((Get-Date) -lt $finMonitor) {
        $msRouter   = if ($usarRouter) { Test-Ping $Router } else { 0 }
        $msInternet = Test-Internet

        if ($msInternet -ge 0) {
            $fallasSeguidas = 0
            if ($enCorte) {
                if ($lineaAbierta) { Write-Host ''; $lineaAbierta = $false }
                $duracion = Close-Corte -Fin (Get-Date)
                Write-Log ("VOLVIO   Duracion: {0}" -f (Format-Duracion $duracion)) 'Green'
                $enCorte = $false
            }
        }
        else {
            $fallasSeguidas++
            if ($fallasSeguidas -eq 1) { $primeraFalla = Get-Date }

            if (-not $enCorte -and $fallasSeguidas -ge $FallasParaCorte) {
                $enCorte = $true
                $inicioCorte = $primeraFalla   # el corte empezo en la primera falla
                $tipoCorte = if (-not $usarRouter) { 'Sin internet (causa sin determinar)' }
                             elseif ($msRouter -lt 0) { 'Red local (el router no responde)' }
                             else { 'Proveedor (router OK, internet sin respuesta)' }
                if ($lineaAbierta) { Write-Host ''; $lineaAbierta = $false }
                Write-Log ("CORTE    $tipoCorte") 'Red'
            }
        }

        # Linea de estado (se reescribe en el mismo lugar)
        $textoRouter   = if (-not $usarRouter) { '-' } elseif ($msRouter -ge 0) { "$msRouter ms" } else { 'sin resp.' }
        $textoInternet = if ($msInternet -ge 0) { "$msInternet ms" } else { 'sin resp.' }
        $estado        = if ($enCorte) { 'EN CORTE' } elseif ($fallasSeguidas -gt 0) { 'FALLANDO' } else { 'OK' }
        $color         = if ($enCorte) { 'Red' } elseif ($fallasSeguidas -gt 0) { 'Yellow' } else { 'Green' }
        $estadoLinea   = "`r[{0:HH:mm:ss}] {1,-8} router: {2,-9} internet: {3,-9} cortes: {4}   (Q = salir) " -f `
                         (Get-Date), $estado, $textoRouter, $textoInternet, $cortes.Count
        Write-Host $estadoLinea -NoNewline -ForegroundColor $color
        $lineaAbierta = $true

        # Tecla Q para salir (solo si hay consola interactiva)
        $salir = $false
        try {
            while ([Console]::KeyAvailable) {
                if ([Console]::ReadKey($true).Key -eq 'Q') { $salir = $true }
            }
        }
        catch { }
        if ($salir) { break }

        Start-Sleep -Seconds $Intervalo
    }
}
finally {
    # Se ejecuta tambien con Ctrl+C.
    if ($lineaAbierta) { Write-Host '' }
    if ($enCorte) {
        $duracion = Close-Corte -Fin (Get-Date) -Nota 'Seguia cortado al cerrar el monitor'
        Write-Log ("FIN      Seguia cortado al cerrar ({0} hasta ahora)" -f (Format-Duracion $duracion)) 'Yellow'
    }

    $tiempoTotal = (Get-Date) - $inicioMonitor
    $segundosSinServicio = ($cortes | Measure-Object -Property Segundos -Sum -Maximum)
    $sumaSegundos = if ($cortes.Count -gt 0) { [int]$segundosSinServicio.Sum } else { 0 }
    $maximo       = if ($cortes.Count -gt 0) { [int]$segundosSinServicio.Maximum } else { 0 }

    Write-Host ''
    Write-Host '================ RESUMEN ================' -ForegroundColor Cyan
    Write-Log ('RESUMEN  Monitoreado: {0} | Cortes: {1} | Sin servicio: {2} | Mas largo: {3}' -f `
        (Format-Duracion $tiempoTotal), $cortes.Count,
        (Format-Duracion ([TimeSpan]::FromSeconds($sumaSegundos))),
        (Format-Duracion ([TimeSpan]::FromSeconds($maximo)))) 'Cyan'

    foreach ($grupo in ($cortes | Group-Object Tipo)) {
        Write-Log ("         {0}: {1}" -f $grupo.Name, $grupo.Count) 'Cyan'
    }
    if ($cortes.Count -gt 0) {
        Write-Host "Historial de cortes (para Excel): $archivoCsv" -ForegroundColor DarkGray
    }
}
