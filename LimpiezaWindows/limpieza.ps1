<#
.SYNOPSIS
    Menu de limpieza de Windows: temporales, papelera, cache de Windows Update y componentes (DISM).

.DESCRIPTION
    Cada opcion primero ANALIZA (cuantos archivos y cuanto espacio liberaria) y pide
    confirmacion antes de borrar. Todo queda registrado en la subcarpeta .\logs\.

    Los archivos en uso (bloqueados por algun programa) se saltean sin cortar el script.

.PARAMETER Todo
    Ejecuta las tareas 1 a 4 sin mostrar el menu (util para una tarea programada).

.PARAMETER SinConfirmar
    No pide confirmacion antes de borrar. Pensado para usar junto con -Todo.

.PARAMETER Simulacion
    Solo analiza y muestra lo que borraria. Nunca borra nada.

.PARAMETER DISM
    Que hacer con la limpieza de componentes (DISM) en el modo -Todo:
      No      -> no la ejecuta (valor por defecto).
      Si      -> la ejecuta siempre.
      Mensual -> la ejecuta solo si hoy es dia 1 a 7 del mes. Con una tarea
                 semanal, eso equivale a una vez por mes.

.EXAMPLE
    .\limpieza.ps1
    Abre el menu interactivo.

.EXAMPLE
    .\limpieza.ps1 -Todo -Simulacion
    Muestra cuanto liberaria cada tarea, sin borrar.

.EXAMPLE
    .\limpieza.ps1 -Todo -SinConfirmar
    Limpieza completa desatendida (correr como administrador).

.EXAMPLE
    .\limpieza.ps1 -Todo -SinConfirmar -DISM Mensual
    Lo que usa la tarea programada de mantenimiento semanal.
#>
[CmdletBinding()]
param(
    [switch]$Todo,
    [switch]$SinConfirmar,
    [switch]$Simulacion,
    [ValidateSet('No', 'Si', 'Mensual')]
    [string]$DISM = 'No'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# 1. Permisos de administrador
#    Windows\Temp, Windows Update y DISM los necesitan. Si no los tenemos,
#    el script se vuelve a abrir pidiendo elevacion (aparece el aviso de UAC).
# ---------------------------------------------------------------------------
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
$esAdmin   = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $esAdmin) {
    Write-Host 'Se necesitan permisos de administrador. Relanzando...' -ForegroundColor Yellow
    $argumentos = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($parametro in $PSBoundParameters.GetEnumerator()) {
        if ($parametro.Value -is [switch]) { $argumentos += "-$($parametro.Key)" }
        else { $argumentos += "-$($parametro.Key)", "$($parametro.Value)" }
    }
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argumentos
    }
    catch {
        Write-Host 'Cancelaste el permiso de administrador. No se hizo ningun cambio.' -ForegroundColor Red
        Start-Sleep -Seconds 3
    }
    exit
}

# ---------------------------------------------------------------------------
# 2. Estado y registro (log)
# ---------------------------------------------------------------------------
$script:ModoSimulacion = [bool]$Simulacion
$script:SinPreguntar   = [bool]$SinConfirmar
$script:TotalLiberado  = [int64]0

$carpetaLogs = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Path $carpetaLogs -Force | Out-Null
$script:ArchivoLog = Join-Path $carpetaLogs ('limpieza_{0:yyyy-MM-dd}.log' -f (Get-Date))

# Rotacion: se borran los logs de mas de 30 dias para que la carpeta no crezca sin fin.
Get-ChildItem -LiteralPath $carpetaLogs -Filter 'limpieza_*.log' -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

# Resumen de la ultima ejecucion, en JSON, para que otros scripts (el informe) lo lean.
$script:ArchivoResumen = Join-Path $carpetaLogs 'ultimo_resultado.json'
$script:ResultadoDISM  = 'No ejecutado'

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Mensaje,
        [ValidateSet('INFO', 'AVISO', 'ERROR')][string]$Nivel = 'INFO'
    )
    $linea = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $Nivel, $Mensaje
    Add-Content -LiteralPath $script:ArchivoLog -Value $linea -Encoding UTF8
}

# ---------------------------------------------------------------------------
# 3. Funciones de apoyo
# ---------------------------------------------------------------------------
function Format-Tamano {
    param([int64]$Bytes)
    if     ($Bytes -ge 1GB) { '{0:N2} GB' -f ($Bytes / 1GB) }
    elseif ($Bytes -ge 1MB) { '{0:N1} MB' -f ($Bytes / 1MB) }
    else                    { '{0:N0} KB' -f ($Bytes / 1KB) }
}

function Confirm-Accion {
    param([string]$Pregunta)
    if ($script:SinPreguntar) { return $true }
    $respuesta = Read-Host "$Pregunta (S/N)"
    return ($respuesta.Trim() -match '^(s|si|y|yes)$')
}

function Get-EspacioLibreC {
    [int64](Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace
}

# Red de seguridad: nunca borrar dentro de una ruta vacia o de una raiz de disco.
function Assert-RutaSegura {
    param([string]$Ruta)
    if ([string]::IsNullOrWhiteSpace($Ruta) -or $Ruta.TrimEnd('\').Length -le 3) {
        throw "Ruta no permitida para limpieza: '$Ruta'"
    }
}

function Get-ResumenCarpeta {
    param([string[]]$Rutas)
    $archivos = @(
        foreach ($ruta in $Rutas) {
            if (Test-Path -LiteralPath $ruta) {
                Get-ChildItem -LiteralPath $ruta -Recurse -Force -File -ErrorAction SilentlyContinue
            }
        }
    )
    # Suma manual: con una carpeta vacia, Measure-Object en PowerShell 5.1
    # no devuelve la propiedad Sum y el modo estricto corta el script.
    $suma = [int64]0
    foreach ($archivo in $archivos) { $suma += $archivo.Length }
    [pscustomobject]@{
        Archivos = $archivos.Count
        Bytes    = [int64]$suma
    }
}

# Borra el CONTENIDO de cada carpeta (no la carpeta en si).
# Devuelve cuantos elementos no se pudieron borrar (normalmente, archivos en uso).
function Remove-ContenidoCarpeta {
    param([string[]]$Rutas)
    $fallidos = 0
    foreach ($ruta in $Rutas) {
        Assert-RutaSegura $ruta
        if (-not (Test-Path -LiteralPath $ruta)) { continue }
        foreach ($item in @(Get-ChildItem -LiteralPath $ruta -Force -ErrorAction SilentlyContinue)) {
            try {
                Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
            }
            catch {
                $fallidos++
            }
        }
    }
    return $fallidos
}

# Flujo comun: analizar -> mostrar -> confirmar -> borrar -> medir lo liberado.
function Invoke-LimpiezaCarpetas {
    param(
        [Parameter(Mandatory)][string]$Nombre,
        [Parameter(Mandatory)][string[]]$Rutas,
        [scriptblock]$AntesDeBorrar,
        [scriptblock]$DespuesDeBorrar
    )

    Write-Host "`n== $Nombre ==" -ForegroundColor Cyan
    $antes = Get-ResumenCarpeta -Rutas $Rutas
    Write-Host ('Encontrado: {0} archivos, {1}' -f $antes.Archivos, (Format-Tamano $antes.Bytes))

    if ($antes.Archivos -eq 0) {
        Write-Host 'Nada para limpiar.' -ForegroundColor Green
        return [int64]0
    }
    if ($script:ModoSimulacion) {
        Write-Host '[Simulacion] No se borro nada.' -ForegroundColor Yellow
        Write-Log "$Nombre - simulacion: $($antes.Archivos) archivos, $(Format-Tamano $antes.Bytes)"
        return [int64]0
    }
    if (-not (Confirm-Accion "Borrar estos archivos?")) {
        Write-Host 'Cancelado.' -ForegroundColor Yellow
        return [int64]0
    }

    if ($AntesDeBorrar) { & $AntesDeBorrar | Out-Null }
    try {
        $fallidos = Remove-ContenidoCarpeta -Rutas $Rutas
    }
    finally {
        # Se ejecuta aunque el borrado falle: por ejemplo, para volver a iniciar servicios.
        if ($DespuesDeBorrar) { & $DespuesDeBorrar | Out-Null }
    }

    $despues  = Get-ResumenCarpeta -Rutas $Rutas
    $liberado = [int64][math]::Max(0, $antes.Bytes - $despues.Bytes)

    Write-Host ('Liberado: {0}' -f (Format-Tamano $liberado)) -ForegroundColor Green
    if ($fallidos -gt 0) {
        Write-Host ("{0} elementos en uso se saltearon (es normal)." -f $fallidos) -ForegroundColor DarkGray
    }
    Write-Log "$Nombre - liberado $(Format-Tamano $liberado), en uso/salteados: $fallidos"
    return $liberado
}

# ---------------------------------------------------------------------------
# 4. Tareas
# ---------------------------------------------------------------------------
function Invoke-TemporalesUsuario {
    Invoke-LimpiezaCarpetas -Nombre 'Temporales del usuario' -Rutas @($env:TEMP)
}

function Invoke-TemporalesWindows {
    Invoke-LimpiezaCarpetas -Nombre 'Temporales de Windows' -Rutas @(Join-Path $env:windir 'Temp')
}

function Invoke-CacheWindowsUpdate {
    $script:ServiciosDetenidos = @()
    $detener = {
        foreach ($nombre in 'wuauserv', 'bits') {
            $servicio = Get-Service -Name $nombre -ErrorAction SilentlyContinue
            if ($servicio -and $servicio.Status -eq 'Running') {
                Stop-Service -Name $nombre -Force
                $script:ServiciosDetenidos += $nombre
            }
        }
    }
    $reiniciar = {
        # Solo se vuelven a iniciar los servicios que estaban corriendo antes.
        foreach ($nombre in $script:ServiciosDetenidos) {
            try { Start-Service -Name $nombre } catch { Write-Log "No se pudo reiniciar $nombre" 'ERROR' }
        }
    }
    Invoke-LimpiezaCarpetas -Nombre 'Cache de Windows Update' `
        -Rutas @(Join-Path $env:windir 'SoftwareDistribution\Download') `
        -AntesDeBorrar $detener -DespuesDeBorrar $reiniciar
}

function Invoke-Papelera {
    Write-Host "`n== Papelera de reciclaje ==" -ForegroundColor Cyan
    $shell = New-Object -ComObject Shell.Application
    $items = @($shell.NameSpace(10).Items())
    $bytes = [int64]0
    foreach ($item in $items) { $bytes += [int64]$item.Size }
    Write-Host ('Encontrado: {0} elementos, aprox. {1}' -f $items.Count, (Format-Tamano $bytes))

    if ($items.Count -eq 0) {
        Write-Host 'La papelera ya esta vacia.' -ForegroundColor Green
        return [int64]0
    }
    if ($script:ModoSimulacion) {
        Write-Host '[Simulacion] No se vacio la papelera.' -ForegroundColor Yellow
        Write-Log "Papelera - simulacion: $($items.Count) elementos, $(Format-Tamano $bytes)"
        return [int64]0
    }
    if (-not (Confirm-Accion 'Vaciar la papelera? (no se puede deshacer)')) {
        Write-Host 'Cancelado.' -ForegroundColor Yellow
        return [int64]0
    }
    try {
        Clear-RecycleBin -Force -ErrorAction Stop
        Write-Host ('Liberado: aprox. {0}' -f (Format-Tamano $bytes)) -ForegroundColor Green
        Write-Log "Papelera - vaciada, aprox. $(Format-Tamano $bytes)"
        return $bytes
    }
    catch {
        Write-Host "No se pudo vaciar la papelera: $($_.Exception.Message)" -ForegroundColor Red
        Write-Log "Papelera - error: $($_.Exception.Message)" 'ERROR'
        return [int64]0
    }
}

function Invoke-LimpiezaComponentes {
    Write-Host "`n== Limpieza de componentes de Windows (DISM) ==" -ForegroundColor Cyan
    Write-Host 'Quita versiones viejas de actualizaciones ya reemplazadas.'
    Write-Host 'Puede tardar de 5 a 20 minutos. No se puede cancelar a mitad de camino.' -ForegroundColor Yellow

    if ($script:ModoSimulacion) {
        Write-Host '[Simulacion] DISM no permite medir antes de ejecutar; no se hizo nada.' -ForegroundColor Yellow
        return [int64]0
    }
    if (-not (Confirm-Accion 'Ejecutar DISM ahora?')) {
        Write-Host 'Cancelado.' -ForegroundColor Yellow
        return [int64]0
    }

    $libreAntes = Get-EspacioLibreC
    & dism.exe /Online /Cleanup-Image /StartComponentCleanup
    $codigo = $LASTEXITCODE
    $liberado = [int64][math]::Max(0, (Get-EspacioLibreC) - $libreAntes)

    $script:ResultadoDISM = if ($codigo -eq 0) { 'OK' } else { "Error (codigo $codigo)" }
    if ($codigo -eq 0) {
        Write-Host ('Liberado: aprox. {0}' -f (Format-Tamano $liberado)) -ForegroundColor Green
        Write-Log "DISM - OK, aprox. $(Format-Tamano $liberado)"
    }
    else {
        Write-Host "DISM termino con codigo $codigo. Revisa C:\Windows\Logs\DISM\dism.log" -ForegroundColor Red
        Write-Log "DISM - codigo de salida $codigo" 'ERROR'
    }
    return $liberado
}

function Invoke-TodoBasico {
    $suma = [int64]0
    $suma += Invoke-TemporalesUsuario
    $suma += Invoke-TemporalesWindows
    $suma += Invoke-Papelera
    $suma += Invoke-CacheWindowsUpdate
    return $suma
}

# ---------------------------------------------------------------------------
# 5. Menu
# ---------------------------------------------------------------------------
function Show-Menu {
    Clear-Host
    $modo  = if ($script:ModoSimulacion) { 'SIMULACION (no borra nada)' } else { 'REAL' }
    $color = if ($script:ModoSimulacion) { 'Yellow' } else { 'Green' }
    Write-Host '=============================================' -ForegroundColor Cyan
    Write-Host '        HERRAMIENTA DE LIMPIEZA - WINDOWS     ' -ForegroundColor Cyan
    Write-Host '=============================================' -ForegroundColor Cyan
    Write-Host "Modo: $modo" -ForegroundColor $color
    Write-Host ('Espacio libre en C: {0}' -f (Format-Tamano (Get-EspacioLibreC)))
    Write-Host ''
    Write-Host ' 1) Temporales del usuario'
    Write-Host ' 2) Temporales de Windows'
    Write-Host ' 3) Papelera de reciclaje'
    Write-Host ' 4) Cache de Windows Update'
    Write-Host ' 5) Limpieza de componentes (DISM, lento)'
    Write-Host ' 6) Todo lo basico (1 a 4)'
    Write-Host ''
    Write-Host ' S) Activar/desactivar modo simulacion'
    Write-Host ' Q) Salir'
    Write-Host ''
}

Write-Log ('--- Inicio (simulacion: {0}) ---' -f $script:ModoSimulacion)

try {
    if ($Todo) {
        $script:TotalLiberado += Invoke-TodoBasico

        $correrDISM = ($DISM -eq 'Si') -or ($DISM -eq 'Mensual' -and (Get-Date).Day -le 7)
        if ($correrDISM) {
            $script:TotalLiberado += Invoke-LimpiezaComponentes
        }
        elseif ($DISM -eq 'Mensual') {
            Write-Log 'DISM - salteado (modo mensual: solo corre los dias 1 a 7)'
        }
    }
    else {
        $salir = $false
        do {
            Show-Menu
            $opcion = (Read-Host 'Elegi una opcion').Trim().ToUpper()
            $pausar = $true
            switch ($opcion) {
                '1' { $script:TotalLiberado += Invoke-TemporalesUsuario }
                '2' { $script:TotalLiberado += Invoke-TemporalesWindows }
                '3' { $script:TotalLiberado += Invoke-Papelera }
                '4' { $script:TotalLiberado += Invoke-CacheWindowsUpdate }
                '5' { $script:TotalLiberado += Invoke-LimpiezaComponentes }
                '6' { $script:TotalLiberado += Invoke-TodoBasico }
                'S' { $script:ModoSimulacion = -not $script:ModoSimulacion; $pausar = $false }
                'Q' { $salir = $true; $pausar = $false }
                default { Write-Host 'Opcion no valida.' -ForegroundColor Red }
            }
            if ($pausar) { Read-Host "`nEnter para volver al menu" | Out-Null }
        } until ($salir)
    }
}
catch {
    Write-Host "Error inesperado: $($_.Exception.Message)" -ForegroundColor Red
    Write-Log "Error inesperado: $($_.Exception.Message)" 'ERROR'
    if (-not $script:SinPreguntar) { Read-Host 'Enter para cerrar' | Out-Null }
    exit 1
}

$resumen = 'Total liberado en esta sesion: {0}' -f (Format-Tamano $script:TotalLiberado)
Write-Host "`n$resumen" -ForegroundColor Green
Write-Host "Registro: $script:ArchivoLog" -ForegroundColor DarkGray
Write-Log "$resumen --- Fin ---"

[pscustomobject]@{
    Fecha           = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Modo            = if ($Todo) { 'Automatico' } else { 'Menu' }
    Simulacion      = $script:ModoSimulacion
    BytesLiberados  = $script:TotalLiberado
    TextoLiberado   = Format-Tamano $script:TotalLiberado
    DISM            = $script:ResultadoDISM
    EspacioLibreC   = Format-Tamano (Get-EspacioLibreC)
} | ConvertTo-Json | Set-Content -LiteralPath $script:ArchivoResumen -Encoding UTF8

if ($Todo -and -not $script:SinPreguntar) { Read-Host 'Enter para cerrar' | Out-Null }
exit 0
