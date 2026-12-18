<#
.SYNOPSIS
    Crea (o actualiza) la tarea programada "Mantenimiento semanal PC".

.DESCRIPTION
    La tarea ejecuta, en este orden:
      0) Si existe ..\Backup\backup.ps1: backup espejo a OneDrive, solo el
         primer domingo de cada mes (se puede omitir con -SinBackup).
      1) limpieza.ps1 -Todo -SinConfirmar -DISM Mensual
         (temporales, papelera, cache de Windows Update; DISM una vez por mes)
      2) Opcional: tu script de informe de salud, para que el informe
         refleje la PC ya limpia.

    Corre con tu usuario y con privilegios de administrador, solo cuando
    tu sesion esta iniciada. Si la PC estaba apagada a esa hora, se ejecuta
    apenas sea posible.

    Hay que ejecutar este script UNA sola vez, desde PowerShell como administrador.
    Volver a ejecutarlo reemplaza la tarea con la nueva configuracion.

.PARAMETER RutaInforme
    Ruta completa a tu script de informe de salud (.ps1, .bat o .exe).
    Si no se indica, la tarea solo hace la limpieza.

.PARAMETER ArgumentosInforme
    Parametros que se le pasan al informe. Por defecto: -Horas 168 -Abrir
    (analiza la semana completa y abre el resultado en el Bloc de notas).

.PARAMETER Dia
    Dia de la semana, en ingles (Monday ... Sunday). Por defecto: Sunday.

.PARAMETER Hora
    Hora de inicio en formato 24 h. Por defecto: 20:00.

.PARAMETER SinBackup
    No incluye el backup mensual en la tarea.

.PARAMETER Quitar
    Borra la tarea programada en lugar de crearla.

.EXAMPLE
    .\programar-mantenimiento.ps1 -RutaInforme 'C:\ruta\al\informe-salud.ps1'

.EXAMPLE
    .\programar-mantenimiento.ps1 -RutaInforme 'C:\ruta\al\informe-salud.ps1' -Dia Friday -Hora 21:30

.EXAMPLE
    .\programar-mantenimiento.ps1 -Quitar
#>
[CmdletBinding()]
param(
    [string]$RutaInforme,
    [string]$ArgumentosInforme = '-Horas 168 -Abrir',
    [ValidateSet('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')]
    [string]$Dia = 'Sunday',
    [ValidatePattern('^([01]?\d|2[0-3]):[0-5]\d$')]
    [string]$Hora = '20:00',
    [switch]$SinBackup,
    [switch]$Quitar
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$nombreTarea = 'Mantenimiento semanal PC'
$carpetaTarea = '\Herramientas\'

# --- Requiere administrador (para registrar una tarea con privilegios elevados) ---
$principalActual = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principalActual.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Abri PowerShell como administrador y volve a ejecutar este script.' -ForegroundColor Red
    exit 1
}

# --- Quitar la tarea ---
if ($Quitar) {
    if (Get-ScheduledTask -TaskName $nombreTarea -TaskPath $carpetaTarea -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $nombreTarea -TaskPath $carpetaTarea -Confirm:$false
        Write-Host "Tarea '$nombreTarea' eliminada." -ForegroundColor Green
    }
    else {
        Write-Host "No existe la tarea '$nombreTarea'." -ForegroundColor Yellow
    }
    exit 0
}

# --- Accion 1: limpieza ---
$rutaLimpieza = Join-Path $PSScriptRoot 'limpieza.ps1'
if (-not (Test-Path -LiteralPath $rutaLimpieza)) {
    throw "No encuentro limpieza.ps1 en $PSScriptRoot. Este script tiene que estar en la misma carpeta."
}

$acciones = @()

# --- Accion 0 (opcional): backup mensual ---
$rutaBackup = Join-Path (Split-Path -Parent $PSScriptRoot) 'Backup\backup.ps1'
if (-not $SinBackup -and (Test-Path -LiteralPath $rutaBackup)) {
    $acciones += New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory (Split-Path -Parent $rutaBackup) -Argument (
        '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -SoloPrimeraSemana -SinPausa' -f $rutaBackup
    )
    Write-Host "Incluye backup mensual: $rutaBackup"
}

$acciones += @(
    New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory $PSScriptRoot -Argument (
        '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Todo -SinConfirmar -DISM Mensual' -f $rutaLimpieza
    )
)

# --- Accion 2 (opcional): informe de salud ---
if ($RutaInforme) {
    if (-not (Test-Path -LiteralPath $RutaInforme -PathType Leaf)) {
        throw "No existe el archivo de informe: $RutaInforme"
    }
    $rutaInformeCompleta = (Resolve-Path -LiteralPath $RutaInforme).Path
    $carpetaInforme = Split-Path -Parent $rutaInformeCompleta

    if ([IO.Path]::GetExtension($rutaInformeCompleta) -eq '.ps1') {
        $acciones += New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory $carpetaInforme -Argument (
            '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" {1}' -f $rutaInformeCompleta, $ArgumentosInforme
        )
    }
    else {
        $acciones += New-ScheduledTaskAction -Execute $rutaInformeCompleta -WorkingDirectory $carpetaInforme -Argument $ArgumentosInforme
    }
}

# --- Cuando, con que usuario y con que reglas ---
$disparador = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $Dia -At $Hora

$usuario = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" `
    -LogonType Interactive -RunLevel Highest

$reglas = New-ScheduledTaskSettingsSet `
    -StartWhenAvailable `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Hours 2) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $nombreTarea -TaskPath $carpetaTarea `
    -Action $acciones -Trigger $disparador -Principal $usuario -Settings $reglas `
    -Description 'Limpieza semanal (DISM mensual) y luego informe de salud. Creada por programar-mantenimiento.ps1' `
    -Force | Out-Null

Write-Host "Tarea '$nombreTarea' creada en la carpeta Herramientas del Programador de tareas." -ForegroundColor Green
Write-Host "Se ejecuta los $Dia a las $Hora."
Write-Host ('Acciones: {0}' -f $acciones.Count)

# --- Aviso: posibles tareas de informe que quedarian duplicadas ---
if ($RutaInforme) {
    $nombreArchivo = Split-Path -Leaf $RutaInforme
    $duplicadas = @(
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
            $_.TaskPath -ne $carpetaTarea -and
            # Algunas tareas de Windows no ejecutan un programa (acciones COM) y no tienen
            # la propiedad Execute: se filtran antes para que el modo estricto no corte.
            @($_.Actions | Where-Object {
                $_.PSObject.Properties['Execute'] -and
                "$($_.Execute) $($_.Arguments)" -like "*$nombreArchivo*"
            }).Count -gt 0
        }
    )
    foreach ($tarea in $duplicadas) {
        Write-Host ("Ojo: la tarea '{0}{1}' tambien ejecuta {2}." -f $tarea.TaskPath, $tarea.TaskName, $nombreArchivo) -ForegroundColor Yellow
        Write-Host '     Deshabilitala para que el informe no corra dos veces:' -ForegroundColor Yellow
        Write-Host ("     Disable-ScheduledTask -TaskPath '{0}' -TaskName '{1}'" -f $tarea.TaskPath, $tarea.TaskName) -ForegroundColor Yellow
    }
}

Write-Host "`nPara probarla ahora mismo:"
Write-Host "  Start-ScheduledTask -TaskPath '$carpetaTarea' -TaskName '$nombreTarea'"
