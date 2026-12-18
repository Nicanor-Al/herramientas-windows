<#
.SYNOPSIS
    Diagnostico de red por capas: encuentra DONDE falla la conexion.

.DESCRIPTION
    Revisa en orden, de lo mas cercano a lo mas lejano:
      1. Adaptador     : placa de red o WiFi conectada (y senal del WiFi).
      2. Configuracion : IP valida, puerta de enlace y servidores DNS.
      3. Router        : responde al ping la puerta de enlace.
      4. Internet      : se llega a internet por IP (sin depender del DNS).
      5. DNS           : se resuelven nombres (con tu DNS y con uno publico).
      6. Web           : una pagina responde lo esperado (detecta proxy o
                         portal cautivo, como el WiFi de un hotel).

    Al final da un veredicto en una linea y ofrece las soluciones tipicas.
    El diagnostico NO necesita permisos de administrador; algunas soluciones
    si (renovar IP, reiniciar adaptador, resetear la pila de red) y las pide
    solo cuando las elegis.

    Cada diagnostico se guarda en .\logs\ y se puede copiar al portapapeles
    para pegarlo en un chat o un ticket.

.PARAMETER Destinos
    Destinos de internet para el ping. Por defecto 8.8.8.8 y 1.1.1.1.

.PARAMETER NombrePrueba
    Nombre a resolver en la prueba de DNS. Por defecto www.google.com.

.PARAMETER SoloDiagnostico
    Muestra el diagnostico y termina, sin el menu de soluciones.

.EXAMPLE
    .\DiagnosticoRed.bat

.EXAMPLE
    .\DiagnosticoRed.bat -SoloDiagnostico
#>
[CmdletBinding()]
param(
    [string[]]$Destinos = @('8.8.8.8', '1.1.1.1'),
    [string]$NombrePrueba = 'www.google.com',
    [string]$DnsPublico = '8.8.8.8',
    [switch]$SoloDiagnostico
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Desde un .bat, una lista llega como un solo texto: se aceptan valores separados por comas.
$Destinos = @($Destinos | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$carpetaLogs = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Path $carpetaLogs -Force | Out-Null

# Rotacion: diagnosticos de mas de 60 dias
Get-ChildItem -LiteralPath $carpetaLogs -Filter 'diagnostico_*.txt' -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-60) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

$pinger = New-Object System.Net.NetworkInformation.Ping

$script:Resultados = New-Object System.Collections.Generic.List[object]
$script:Adaptador  = $null
$script:Veredicto  = $null
$script:TextoInforme = ''

# ---------------------------------------------------------------------------
# Funciones de apoyo
# ---------------------------------------------------------------------------
function Write-Paso {
    param([string]$Texto)
    Write-Host "  Probando: $Texto..." -ForegroundColor DarkGray
}

function Add-Resultado {
    param([string]$Capa, [ValidateSet('OK', 'AVISO', 'FALLA', 'OMITIDO')][string]$Estado, [string]$Detalle)
    $script:Resultados.Add([pscustomobject]@{ Capa = $Capa; Estado = $Estado; Detalle = $Detalle })
}

# Envia varios pings y devuelve recibidos, perdida y latencia promedio.
function Measure-Ping {
    param([string]$Destino, [int]$Cantidad = 4, [int]$TimeoutMs = 1000)
    $tiempos = @()
    for ($i = 0; $i -lt $Cantidad; $i++) {
        try {
            $respuesta = $pinger.Send($Destino, $TimeoutMs)
            if ($respuesta.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                $tiempos += [int]$respuesta.RoundtripTime
            }
        }
        catch { }
    }
    $promedio = -1
    if ($tiempos.Count -gt 0) { $promedio = [int](($tiempos | Measure-Object -Average).Average) }
    [pscustomobject]@{
        Destino    = $Destino
        Recibidos  = $tiempos.Count
        PerdidaPct = [int](100 * ($Cantidad - $tiempos.Count) / $Cantidad)
        PromedioMs = $promedio
    }
}

function Format-Ping {
    param($Ping)
    if ($Ping.Recibidos -eq 0) { return "$($Ping.Destino): sin respuesta" }
    return '{0}: {1} ms promedio, {2}% de perdida' -f $Ping.Destino, $Ping.PromedioMs, $Ping.PerdidaPct
}

# Busca el valor de un campo en la salida de netsh (sirve en Windows en espanol o ingles).
function Get-CampoNetsh {
    param([string[]]$Lineas, [string]$Patron)
    foreach ($linea in $Lineas) {
        if ($linea -match "^\s*(?:$Patron)\s*:\s*(.+?)\s*$") { return $Matches[1] }
    }
    return ''
}

function Resolve-Nombre {
    param([string]$Servidor)
    try {
        $parametros = @{ Name = $NombrePrueba; Type = 'A'; DnsOnly = $true; QuickTimeout = $true; ErrorAction = 'Stop' }
        if ($Servidor) { $parametros.Server = $Servidor }
        $registro = Resolve-DnsName @parametros | Where-Object { $_.Type -eq 'A' } | Select-Object -First 1
        if ($registro) { return [string]$registro.IPAddress }
    }
    catch { }
    return $null
}

# ---------------------------------------------------------------------------
# Diagnostico
# ---------------------------------------------------------------------------
function Invoke-Diagnostico {
    $script:Resultados.Clear()
    $script:Adaptador = $null
    $e = @{
        Adaptador = $false; EsWifi = $false; IP = $false; Gateway = $null
        GatewayOK = $false; InternetIP = $false; DnsLocal = $false; DnsPublico = $false
        Web = $false; Portal = $false
    }

    Write-Host ''
    Write-Host 'Diagnosticando la red (tarda unos 20 segundos)...' -ForegroundColor Cyan

    # --- 1. Adaptador -------------------------------------------------------
    Write-Paso 'adaptador de red'
    $ruta = $null
    try {
        $ruta = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object { $_.NextHop -ne '0.0.0.0' } |
            Sort-Object RouteMetric |
            Select-Object -First 1
    }
    catch { }

    $adaptador = $null
    if ($ruta) { $adaptador = Get-NetAdapter -InterfaceIndex $ruta.InterfaceIndex -ErrorAction SilentlyContinue }
    if (-not $adaptador) {
        $adaptador = Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
            Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
    }

    if (-not $adaptador -or $adaptador.Status -ne 'Up') {
        $fisicos = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)
        $detalle = if ($fisicos.Count -eq 0) { 'No se encontraron placas de red.' }
                   else { 'Ninguna conectada: ' + (($fisicos | ForEach-Object { "$($_.Name) ($($_.Status))" }) -join ', ') }
        Add-Resultado 'Adaptador' 'FALLA' $detalle
    }
    else {
        $script:Adaptador = $adaptador
        $e.Adaptador = $true
        $e.EsWifi = ($adaptador.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN|802\.11') -or ($adaptador.Name -match 'Wi-?Fi|WLAN')
        $tipo = if ($e.EsWifi) { 'WiFi' } else { 'Cable/otro' }
        Add-Resultado 'Adaptador' 'OK' ('{0} ({1}) - {2} - {3}' -f $adaptador.Name, $tipo, $adaptador.InterfaceDescription, $adaptador.LinkSpeed)

        if ($e.EsWifi) {
            $wlan = @(cmd.exe /c 'netsh wlan show interfaces 2>nul')
            $ssid  = Get-CampoNetsh $wlan 'SSID'
            $senal = Get-CampoNetsh $wlan 'Se.al|Signal'
            $banda = Get-CampoNetsh $wlan 'Banda|Band'
            $canal = Get-CampoNetsh $wlan 'Canal|Channel'
            $numeroSenal = 0
            if ($senal -match '(\d+)') { $numeroSenal = [int]$Matches[1] }
            $estadoWifi = if ($numeroSenal -ge 60) { 'OK' } else { 'AVISO' }
            $calidad = if ($numeroSenal -ge 80) { 'muy buena' } elseif ($numeroSenal -ge 60) { 'buena' } elseif ($numeroSenal -ge 40) { 'regular' } else { 'debil' }
            $detalleWifi = "Red: $ssid | Senal: $senal ($calidad)"
            if ($banda) { $detalleWifi += " | Banda: $banda" }
            if ($canal) { $detalleWifi += " | Canal: $canal" }
            Add-Resultado 'WiFi' $estadoWifi $detalleWifi
        }
    }

    # --- 2. Configuracion IP --------------------------------------------------
    Write-Paso 'configuracion IP'
    if (-not $e.Adaptador) {
        Add-Resultado 'Configuracion' 'OMITIDO' 'Sin adaptador conectado.'
    }
    else {
        $indice = $adaptador.InterfaceIndex
        $ip = Get-NetIPAddress -InterfaceIndex $indice -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
        $dnsObjeto = Get-DnsClientServerAddress -InterfaceIndex $indice -AddressFamily IPv4 -ErrorAction SilentlyContinue
        # @( if ... ) siempre devuelve una lista; un 'if' solo la desarmaria (vacia -> $null).
        $servidoresDns = @(if ($dnsObjeto) { $dnsObjeto.ServerAddresses })
        if ($ruta) { $e.Gateway = [string]$ruta.NextHop }

        if (-not $ip) {
            Add-Resultado 'Configuracion' 'FALLA' 'El adaptador no tiene direccion IPv4.'
        }
        elseif ($ip.IPAddress -like '169.254.*') {
            Add-Resultado 'Configuracion' 'FALLA' ("IP {0}: es automatica de Windows, el router no le asigno una (DHCP)." -f $ip.IPAddress)
        }
        else {
            $e.IP = $true
            $origen = if ("$($ip.PrefixOrigin)" -eq 'Dhcp') { 'asignada por DHCP' } else { 'configurada a mano' }
            $textoGateway = if ($e.Gateway) { $e.Gateway } else { 'NINGUNA' }
            $textoDns = if ($servidoresDns.Count -gt 0) { $servidoresDns -join ', ' } else { 'ninguno' }
            $estadoConfig = if ($e.Gateway) { 'OK' } else { 'FALLA' }
            Add-Resultado 'Configuracion' $estadoConfig ('IP {0}/{1} ({2}) | Puerta de enlace: {3} | DNS: {4}' -f `
                $ip.IPAddress, $ip.PrefixLength, $origen, $textoGateway, $textoDns)
        }
    }

    # --- 3. Router ------------------------------------------------------------
    Write-Paso 'router'
    if (-not ($e.IP -and $e.Gateway)) {
        Add-Resultado 'Router' 'OMITIDO' 'Sin IP valida o sin puerta de enlace.'
    }
    else {
        $pingRouter = Measure-Ping $e.Gateway
        $e.GatewayOK = $pingRouter.Recibidos -gt 0
        $limite = if ($e.EsWifi) { 30 } else { 10 }
        $estadoRouter = if (-not $e.GatewayOK) { 'FALLA' }
                        elseif ($pingRouter.PerdidaPct -gt 0 -or $pingRouter.PromedioMs -gt $limite) { 'AVISO' }
                        else { 'OK' }
        Add-Resultado 'Router' $estadoRouter (Format-Ping $pingRouter)
    }

    # --- 4. Internet por IP -----------------------------------------------------
    Write-Paso 'salida a internet'
    if (-not $e.IP) {
        Add-Resultado 'Internet (IP)' 'OMITIDO' 'Sin IP valida.'
    }
    else {
        $pings = @(foreach ($destino in $Destinos) { Measure-Ping $destino })
        $buenos = @($pings | Where-Object { $_.Recibidos -gt 0 })
        $e.InternetIP = $buenos.Count -gt 0
        $estadoInternet = if (-not $e.InternetIP) { 'FALLA' }
                          elseif (@($buenos | Where-Object { $_.PerdidaPct -gt 0 -or $_.PromedioMs -gt 100 }).Count -gt 0) { 'AVISO' }
                          else { 'OK' }
        Add-Resultado 'Internet (IP)' $estadoInternet (($pings | ForEach-Object { Format-Ping $_ }) -join ' | ')
    }

    # --- 5. DNS ---------------------------------------------------------------------
    Write-Paso 'DNS'
    if (-not $e.IP) {
        Add-Resultado 'DNS' 'OMITIDO' 'Sin IP valida.'
    }
    else {
        $ipLocal = Resolve-Nombre
        $ipPublico = Resolve-Nombre -Servidor $DnsPublico
        $e.DnsLocal = [bool]$ipLocal
        $e.DnsPublico = [bool]$ipPublico
        $textoLocal = if ($ipLocal) { "resuelve $NombrePrueba -> $ipLocal" } else { 'NO resuelve' }
        $textoPublico = if ($ipPublico) { 'resuelve' } else { 'no resuelve' }
        $estadoDns = if ($e.DnsLocal) { 'OK' } else { 'FALLA' }
        Add-Resultado 'DNS' $estadoDns ("Tu DNS: $textoLocal | DNS publico ($DnsPublico): $textoPublico")
    }

    # --- 6. Web -----------------------------------------------------------------------
    Write-Paso 'pagina web'
    if (-not $e.IP) {
        Add-Resultado 'Web' 'OMITIDO' 'Sin IP valida.'
    }
    else {
        try {
            $respuesta = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 8
            if ("$($respuesta.Content)".Trim() -eq 'Microsoft Connect Test') {
                $e.Web = $true
                Add-Resultado 'Web' 'OK' 'La pagina de prueba de Microsoft responde correctamente.'
            }
            else {
                $e.Portal = $true
                Add-Resultado 'Web' 'FALLA' 'Responde OTRA pagina: hay un portal de inicio de sesion (WiFi publico) o un proxy en el medio.'
            }
        }
        catch {
            Add-Resultado 'Web' 'FALLA' ("No responde: {0}" -f $_.Exception.Message)
        }
    }

    $script:Veredicto = Get-Veredicto $e
}

# ---------------------------------------------------------------------------
# Veredicto: la primera capa que falla explica el problema
# ---------------------------------------------------------------------------
function Get-Veredicto {
    param([hashtable]$e)
    $avisos = @($script:Resultados | Where-Object { $_.Estado -eq 'AVISO' } | ForEach-Object { "$($_.Capa): $($_.Detalle)" })

    $v = [ordered]@{ Nivel = 'FALLA'; Titulo = ''; Explicacion = ''; Recomendada = '' }

    if (-not $e.Adaptador) {
        $v.Titulo = 'Sin conexion fisica: no hay cable ni WiFi conectado.'
        $v.Explicacion = 'Revisa que el cable este enchufado en los dos extremos o que el WiFi este encendido y conectado a una red. Si es una notebook, revisa el modo avion.'
        $v.Recomendada = '3'
    }
    elseif (-not $e.IP) {
        $v.Titulo = 'La PC no obtuvo una IP valida del router (DHCP).'
        $v.Explicacion = 'Esta conectada, pero el router no le asigno direccion. Proba renovar la IP; si no funciona, reinicia el router. En una empresa puede ser un problema del servidor DHCP o del puerto del switch: avisale a quien maneje la red.'
        $v.Recomendada = '2'
    }
    elseif (-not $e.Gateway) {
        $v.Titulo = 'La PC tiene IP pero ninguna puerta de enlace.'
        $v.Explicacion = 'Sin puerta de enlace no puede salir de la red local. Si la IP esta configurada a mano, revisa esa configuracion; si es por DHCP, renova la IP.'
        $v.Recomendada = '2'
    }
    elseif ($e.Web) {
        if ($avisos.Count -gt 0) {
            $v.Nivel = 'AVISO'
            $v.Titulo = 'Internet funciona, con observaciones.'
            $v.Explicacion = 'Revisa los puntos marcados con [!!]: senal de WiFi baja, latencia alta o perdida de paquetes pueden causar lentitud o microcortes.'
        }
        else {
            $v.Nivel = 'OK'
            $v.Titulo = 'Todo funciona correctamente.'
            $v.Explicacion = 'Todas las capas responden. Si una pagina o programa puntual no anda, el problema esta en ese servicio y no en tu conexion.'
        }
        if (-not $e.InternetIP) {
            $v.Explicacion += ' Nota: internet no responde al ping pero la web si; es normal en redes que bloquean el ping (por ejemplo, de empresa).'
        }
    }
    elseif ($e.Portal) {
        $v.Titulo = 'Hay un portal de inicio de sesion o un proxy.'
        $v.Explicacion = 'Si estas en un WiFi publico (hotel, bar, aeropuerto), abri el navegador: deberia aparecer la pagina para aceptar condiciones o iniciar sesion. En una empresa, puede ser el proxy corporativo.'
    }
    elseif ($e.InternetIP -and -not $e.DnsLocal -and $e.DnsPublico) {
        $v.Titulo = 'Falla el DNS: hay internet, pero tu DNS no resuelve nombres.'
        $v.Explicacion = 'Las paginas no cargan porque no se traducen los nombres a direcciones. Proba vaciar la cache DNS. Si sigue, en casa podes cambiar el DNS del adaptador a 8.8.8.8 o 1.1.1.1; en una empresa, avisale a quien maneje la red (no lo cambies por tu cuenta).'
        $v.Recomendada = '1'
    }
    elseif ($e.InternetIP -and -not $e.DnsLocal) {
        $v.Titulo = 'No se resuelven nombres con ningun DNS.'
        $v.Explicacion = 'Hay salida por IP, pero ningun DNS responde. Puede ser un firewall que bloquea el DNS. Proba vaciar la cache DNS y renovar la IP.'
        $v.Recomendada = '1'
    }
    elseif ($e.InternetIP) {
        $v.Titulo = 'Hay internet y DNS, pero la web no responde.'
        $v.Explicacion = 'Algo en el medio bloquea el trafico web: un firewall, un proxy mal configurado o un antivirus. En una empresa, revisa la configuracion de proxy.'
    }
    elseif ($e.GatewayOK) {
        $v.Titulo = 'Falla del proveedor: el router responde, pero no hay salida a internet.'
        $v.Explicacion = 'Tu red local funciona. Reinicia el modem/router (desenchufalo 30 segundos). Si sigue, es del proveedor: llamalos, y si los cortes se repiten, deja corriendo MonitorCortes para tener el registro.'
    }
    else {
        $v.Titulo = 'Falla en la red local: el router no responde.'
        $v.Explicacion = 'La PC tiene IP pero no llega al router. Revisa el cable o la senal del WiFi y reinicia el router. Si estas en una empresa y el router no responde ping por configuracion, mira si la web carga; si no carga, avisale a quien maneje la red.'
        $v.Recomendada = '2'
    }

    if ($avisos.Count -gt 0 -and $v.Nivel -ne 'AVISO') {
        $v.Explicacion += ' Ademas hay observaciones marcadas con [!!].'
    }
    return [pscustomobject]$v
}

# ---------------------------------------------------------------------------
# Informe
# ---------------------------------------------------------------------------
function Show-Informe {
    $marcas  = @{ OK = '[OK]'; AVISO = '[!!]'; FALLA = '[XX]'; OMITIDO = '[--]' }
    $colores = @{ OK = 'Green'; AVISO = 'Yellow'; FALLA = 'Red'; OMITIDO = 'DarkGray' }

    $lineas = New-Object System.Collections.Generic.List[string]
    $lineas.Add(('DIAGNOSTICO DE RED - {0} - {1:dd/MM/yyyy HH:mm}' -f $env:COMPUTERNAME, (Get-Date)))
    $lineas.Add(('Usuario: {0}' -f $env:USERNAME))
    $lineas.Add('')

    Write-Host ''
    Write-Host '================ RESULTADO POR CAPAS ================' -ForegroundColor Cyan
    foreach ($r in $script:Resultados) {
        $texto = '{0} {1,-14} {2}' -f $marcas[$r.Estado], $r.Capa, $r.Detalle
        Write-Host $texto -ForegroundColor $colores[$r.Estado]
        $lineas.Add($texto)
    }

    $v = $script:Veredicto
    $colorVeredicto = switch ($v.Nivel) { 'OK' { 'Green' } 'AVISO' { 'Yellow' } default { 'Red' } }
    Write-Host ''
    Write-Host "VEREDICTO: $($v.Titulo)" -ForegroundColor $colorVeredicto
    Write-Host $v.Explicacion
    $lineas.Add('')
    $lineas.Add("VEREDICTO: $($v.Titulo)")
    $lineas.Add($v.Explicacion)

    $script:TextoInforme = $lineas -join "`r`n"
    $archivo = Join-Path $carpetaLogs ('diagnostico_{0:yyyy-MM-dd_HHmmss}.txt' -f (Get-Date))
    Set-Content -LiteralPath $archivo -Value $script:TextoInforme -Encoding UTF8
    Write-Host ''
    Write-Host "Informe guardado: $archivo" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# Soluciones
# ---------------------------------------------------------------------------
function Invoke-ComoAdmin {
    param([string]$Comando)
    $completo = "$Comando`nWrite-Host ''`nRead-Host 'Listo. Enter para cerrar esta ventana'"
    $codificado = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($completo))
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -ArgumentList '-NoProfile', '-EncodedCommand', $codificado
        return $true
    }
    catch {
        Write-Host 'Cancelaste el permiso de administrador. No se hizo ningun cambio.' -ForegroundColor Yellow
        return $false
    }
}

function Confirm-Accion {
    param([string]$Pregunta)
    $respuesta = Read-Host "$Pregunta (S/N)"
    return ($respuesta.Trim() -match '^(s|si|y|yes)$')
}

function Get-NombreAdaptador {
    if ($script:Adaptador) { return ($script:Adaptador.Name -replace "'", "''") }
    return $null
}

function Invoke-VaciarDns {
    Write-Host 'Vaciando la cache DNS...' -ForegroundColor Cyan
    $null = cmd.exe /c 'ipconfig /flushdns >nul 2>&1'
    if ($LASTEXITCODE -eq 0) {
        Write-Host 'Cache DNS vaciada.' -ForegroundColor Green
        return $true
    }
    Write-Host 'Hace falta permiso de administrador; se abre una ventana aparte.' -ForegroundColor Yellow
    return (Invoke-ComoAdmin 'ipconfig /flushdns')
}

function Invoke-RenovarIp {
    $nombre = Get-NombreAdaptador
    Write-Host 'Renovar la IP corta la conexion unos segundos.' -ForegroundColor Yellow
    if (-not (Confirm-Accion 'Continuar?')) { return $false }
    $comando = if ($nombre) { "ipconfig /release '$nombre'; ipconfig /renew '$nombre'" } else { 'ipconfig /release; ipconfig /renew' }
    return (Invoke-ComoAdmin $comando)
}

function Invoke-ReiniciarAdaptador {
    $nombre = Get-NombreAdaptador
    if (-not $nombre) {
        Write-Host 'No hay un adaptador detectado. Proba desactivar y activar el WiFi o reconectar el cable.' -ForegroundColor Yellow
        return $false
    }
    Write-Host "Se reinicia el adaptador '$nombre': la conexion se corta unos segundos." -ForegroundColor Yellow
    if (-not (Confirm-Accion 'Continuar?')) { return $false }
    return (Invoke-ComoAdmin "Restart-NetAdapter -Name '$nombre' -Confirm:`$false; Start-Sleep -Seconds 8; Write-Host 'Adaptador reiniciado.'")
}

function Invoke-ResetPila {
    Write-Host 'Resetea Winsock y la configuracion TCP/IP a valores de fabrica.' -ForegroundColor Yellow
    Write-Host 'Sirve cuando nada mas funciona. Necesita REINICIAR la PC despues.' -ForegroundColor Yellow
    Write-Host 'Si la IP esta configurada a mano, anotala antes: puede borrarse.' -ForegroundColor Yellow
    if (-not (Confirm-Accion 'Continuar?')) { return $false }
    $hecho = Invoke-ComoAdmin "netsh winsock reset; netsh int ip reset; Write-Host ''; Write-Host 'Listo. REINICIA LA PC para aplicar los cambios.' -ForegroundColor Yellow"
    if ($hecho) { Write-Host 'Reinicia la PC y volve a correr el diagnostico.' -ForegroundColor Yellow }
    return $false   # no tiene sentido repetir el diagnostico sin reiniciar
}

function Show-Menu {
    $recomendada = $script:Veredicto.Recomendada
    $opciones = [ordered]@{
        '1' = 'Vaciar cache DNS'
        '2' = 'Renovar IP (admin)'
        '3' = 'Reiniciar adaptador de red (admin)'
        '4' = 'Resetear pila de red (admin, requiere reiniciar)'
    }
    Write-Host ''
    Write-Host '---------------- SOLUCIONES ----------------' -ForegroundColor Cyan
    foreach ($clave in $opciones.Keys) {
        if ($clave -eq $recomendada) {
            Write-Host (' {0}) {1}   <- recomendada' -f $clave, $opciones[$clave]) -ForegroundColor Green
        }
        else {
            Write-Host (' {0}) {1}' -f $clave, $opciones[$clave])
        }
    }
    Write-Host ' R) Repetir diagnostico'
    Write-Host ' C) Copiar informe al portapapeles'
    Write-Host ' Q) Salir'
}

# ---------------------------------------------------------------------------
# Programa principal
# ---------------------------------------------------------------------------
try {
    Clear-Host
    Write-Host '=============================================' -ForegroundColor Cyan
    Write-Host '         DIAGNOSTICO DE RED POR CAPAS         ' -ForegroundColor Cyan
    Write-Host '=============================================' -ForegroundColor Cyan

    Invoke-Diagnostico
    Show-Informe

    if ($SoloDiagnostico) {
        Read-Host "`nEnter para cerrar" | Out-Null
        exit 0
    }

    $salir = $false
    do {
        Show-Menu
        $opcion = (Read-Host 'Elegi una opcion').Trim().ToUpper()
        $repetir = $false
        switch ($opcion) {
            '1' { $repetir = Invoke-VaciarDns }
            '2' { $repetir = Invoke-RenovarIp }
            '3' { $repetir = Invoke-ReiniciarAdaptador }
            '4' { $null = Invoke-ResetPila }
            'R' { $repetir = $true }
            'C' {
                Set-Clipboard -Value $script:TextoInforme
                Write-Host 'Informe copiado: pegalo con Ctrl+V en un chat, mail o ticket.' -ForegroundColor Green
            }
            'Q' { $salir = $true }
            default { Write-Host 'Opcion no valida.' -ForegroundColor Red }
        }
        if ($repetir -and $opcion -ne 'R') {
            $repetir = Confirm-Accion 'Repetir el diagnostico para ver si se soluciono?'
        }
        if ($repetir) {
            Invoke-Diagnostico
            Show-Informe
        }
    } until ($salir)
}
catch {
    Write-Host "Error inesperado: $($_.Exception.Message)" -ForegroundColor Red
    Read-Host 'Enter para cerrar' | Out-Null
    exit 1
}
