<#
.SYNOPSIS
    Backup espejo de carpetas importantes a OneDrive, con robocopy.

.DESCRIPTION
    Copia cada carpeta de origen a OneDrive\Backups\<nombre de la PC>\, respetando
    la ruta original (por ejemplo C:\IA\Proyectos -> ...\Backups\PC\IA\Proyectos).

    Es un ESPEJO: el destino queda identico al origen. Si borras un archivo en C:,
    tambien se borra del backup en la siguiente copia. La papelera y el historial
    de versiones de OneDrive te dan un margen para recuperar cosas.

    Protecciones:
      - Si una carpeta de origen no existe o esta vacia, NO se espeja (evita
        vaciar el backup por error, por ejemplo si moviste la carpeta).
      - El destino no puede estar dentro de un origen, ni al reves.
      - Se excluyen carpetas y archivos que se regeneran solos o pesan demasiado
        (entornos de Python, node_modules, modelos de IA).

    Cada ejecucion queda en .\logs\ y el resumen en .\logs\ultimo_backup.json.

.PARAMETER Origenes
    Carpetas a respaldar.

.PARAMETER Destino
    Carpeta destino. Por defecto: <tu OneDrive>\Backups\<nombre de la PC>.

.PARAMETER Simulacion
    Muestra que copiaria y cuanto pesa, sin copiar ni borrar nada (robocopy /L).
    Conviene usarlo la primera vez para ver si entra en tu OneDrive.

.PARAMETER SoloPrimeraSemana
    Solo ejecuta el backup si hoy es dia 1 a 7 del mes. Con una tarea semanal,
    equivale a un backup mensual.

.PARAMETER SinPausa
    No espera Enter al terminar (para la tarea programada).

.EXAMPLE
    .\backup.ps1 -Simulacion

.EXAMPLE
    .\backup.ps1 -SoloPrimeraSemana -SinPausa

.EXAMPLE
    Backup.bat -Origenes "C:\Users\Nico\Documents,D:\Fotos" -Simulacion
    En otra PC: indica sus carpetas, separadas por comas.
#>
[CmdletBinding()]
param(
    [string[]]$Origenes = @(
        'C:\devops-vault',
        'C:\Vault Produccion Musical',
        'C:\IA\Proyectos'
    ),
    [string]$Destino,
    [string[]]$ExcluirCarpetas = @('node_modules', '.venv', 'venv', '__pycache__', '.cache', '.trash'),
    [string[]]$ExcluirArchivos = @('*.tmp', '~$*', '*.gguf', '*.safetensors', '*.ckpt'),
    [switch]$Simulacion,
    [switch]$SoloPrimeraSemana,
    [switch]$SinPausa
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Desde un .bat, una lista llega como un solo texto: se aceptan rutas separadas por comas.
$Origenes = @($Origenes | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

# ---------------------------------------------------------------------------
# Log y resumen
# ---------------------------------------------------------------------------
$carpetaLogs = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Path $carpetaLogs -Force | Out-Null
$archivoLog     = Join-Path $carpetaLogs ('backup_{0:yyyy-MM-dd}.log' -f (Get-Date))
# Robocopy escribe su detalle en otro archivo: usa otra codificacion (UTF-16).
$logRobocopy    = Join-Path $carpetaLogs ('backup_{0:yyyy-MM-dd}_detalle_robocopy.log' -f (Get-Date))
$archivoResumen = Join-Path $carpetaLogs 'ultimo_backup.json'

# Rotacion: logs de mas de 90 dias (el backup es mensual, asi quedan unos 3)
Get-ChildItem -LiteralPath $carpetaLogs -Filter 'backup_*.log' -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-90) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

function Write-Log {
    param([Parameter(Mandatory)][string]$Mensaje, [ValidateSet('INFO', 'AVISO', 'ERROR')][string]$Nivel = 'INFO')
    $linea = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $Nivel, $Mensaje
    Add-Content -LiteralPath $archivoLog -Value $linea -Encoding UTF8
    $color = switch ($Nivel) { 'ERROR' { 'Red' } 'AVISO' { 'Yellow' } default { 'Gray' } }
    Write-Host $Mensaje -ForegroundColor $color
}

function Exit-Script {
    param([int]$Codigo)
    if (-not $SinPausa) { Read-Host "`nEnter para cerrar" | Out-Null }
    exit $Codigo
}

# Devuelve $true si $Hija es igual a $Padre o esta dentro de el.
function Test-RutaDentro {
    param([string]$Hija, [string]$Padre)
    $h = $Hija.TrimEnd('\') + '\'
    $p = $Padre.TrimEnd('\') + '\'
    return $h.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)
}

# ---------------------------------------------------------------------------
# Modo mensual
# ---------------------------------------------------------------------------
if ($SoloPrimeraSemana -and (Get-Date).Day -gt 7) {
    Write-Log 'Backup salteado: modo mensual, solo corre los dias 1 a 7.'
    exit 0
}

# ---------------------------------------------------------------------------
# Destino
# ---------------------------------------------------------------------------
if (-not $Destino) {
    if (-not $env:OneDrive -or -not (Test-Path -LiteralPath $env:OneDrive)) {
        Write-Log 'No encuentro tu carpeta de OneDrive. Inicia sesion en OneDrive o indica -Destino.' 'ERROR'
        Exit-Script 1
    }
    $Destino = Join-Path $env:OneDrive "Backups\$env:COMPUTERNAME"
}
if ($Destino.TrimEnd('\').Length -le 3) {
    Write-Log "Destino no permitido (es la raiz de un disco): $Destino" 'ERROR'
    Exit-Script 1
}
foreach ($origen in $Origenes) {
    if ((Test-RutaDentro $Destino $origen) -or (Test-RutaDentro $origen $Destino)) {
        Write-Log "El destino y el origen se pisan: $origen <-> $Destino" 'ERROR'
        Exit-Script 1
    }
}
New-Item -ItemType Directory -Path $Destino -Force | Out-Null

Write-Log ('--- Inicio backup (simulacion: {0}) -> {1} ---' -f [bool]$Simulacion, $Destino)

# ---------------------------------------------------------------------------
# Copia
# ---------------------------------------------------------------------------
$resultados = @()
$huboErrores = $false

foreach ($origen in $Origenes) {
    $nombre = $origen

    if (-not (Test-Path -LiteralPath $origen -PathType Container)) {
        Write-Log "$nombre - NO EXISTE, se saltea (el backup anterior queda intacto)." 'AVISO'
        $resultados += [pscustomobject]@{ Origen = $origen; Resultado = 'No existe (salteado)' }
        continue
    }
    if (-not (Get-ChildItem -LiteralPath $origen -Force -ErrorAction SilentlyContinue | Select-Object -First 1)) {
        Write-Log "$nombre - ESTA VACIA, se saltea para no vaciar el backup." 'AVISO'
        $resultados += [pscustomobject]@{ Origen = $origen; Resultado = 'Vacia (salteada)' }
        continue
    }

    # C:\IA\Proyectos -> <Destino>\IA\Proyectos
    $relativo = $origen.Substring([IO.Path]::GetPathRoot($origen).Length)
    $destinoCarpeta = Join-Path $Destino $relativo

    Write-Host "`n== $nombre ==" -ForegroundColor Cyan
    $argumentos = @(
        $origen, $destinoCarpeta,
        '/MIR',            # espejo: copia lo nuevo/cambiado y borra lo que ya no esta
        '/R:1', '/W:1',    # si un archivo falla, reintenta 1 vez con 1 s de espera
        '/XJ',             # no sigue accesos directos de carpeta (evita bucles)
        '/MT:8',           # 8 hilos en paralelo
        '/NP', '/NDL', '/NFL',  # salida resumida: sin porcentajes ni listas largas
        "/UNILOG+:$logRobocopy", # detalle en su propio log (con soporte de acentos)
        '/TEE'             # y tambien lo muestra en pantalla
    )
    if ($ExcluirCarpetas) { $argumentos += '/XD'; $argumentos += $ExcluirCarpetas }
    if ($ExcluirArchivos) { $argumentos += '/XF'; $argumentos += $ExcluirArchivos }
    if ($Simulacion)      { $argumentos += '/L' }

    & robocopy.exe @argumentos | Out-Host
    $codigo = $LASTEXITCODE

    # Robocopy: 0 a 7 = exito (con o sin cambios); 8 o mas = hubo fallas.
    if ($codigo -ge 8) {
        $huboErrores = $true
        Write-Log "$nombre - ERROR (robocopy codigo $codigo). Revisa el log." 'ERROR'
        $resultados += [pscustomobject]@{ Origen = $origen; Resultado = "Error (codigo $codigo)" }
    }
    else {
        $texto = if ($Simulacion) { 'Simulado' } elseif ($codigo -eq 0) { 'Sin cambios' } else { 'OK' }
        Write-Log "$nombre - $texto (robocopy codigo $codigo)"
        $resultados += [pscustomobject]@{ Origen = $origen; Resultado = $texto }
    }
}

# ---------------------------------------------------------------------------
# Resumen
# ---------------------------------------------------------------------------
$estado = if ($huboErrores) { 'Con errores' } else { 'OK' }
[pscustomobject]@{
    Fecha      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Simulacion = [bool]$Simulacion
    Estado     = $estado
    Destino    = $Destino
    Detalle    = $resultados
} | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $archivoResumen -Encoding UTF8

Write-Log "--- Fin backup: $estado ---"
Write-Host "Log: $archivoLog" -ForegroundColor DarkGray
Write-Host "Detalle de robocopy: $logRobocopy" -ForegroundColor DarkGray
if ($Simulacion) {
    Write-Host 'Simulacion: no se copio nada. Mira la linea "Bytes" de cada resumen para saber cuanto ocupa.' -ForegroundColor Yellow
}

Exit-Script $(if ($huboErrores) { 1 } else { 0 })
