# Herramientas de mantenimiento para Windows

Scripts de PowerShell para automatizar el mantenimiento de una PC con Windows: limpieza, backup, programación semanal, diagnóstico de red por capas y monitoreo de cortes. Se integran con [informe-salud-pc](https://github.com/Nicanor-Al/informe-salud-pc), que genera un informe de salud con un modelo de IA local.

Cada herramienta tiene un `.bat` para usarla con doble clic y un `.ps1` con la lógica, comentado para que se pueda leer y modificar.

## Herramientas

### 🧹 LimpiezaWindows

Menú interactivo de limpieza. Cada opción **primero analiza** (cuántos archivos y cuánto espacio liberaría) y pide confirmación antes de borrar.

| Opción | Qué limpia |
|---|---|
| 1 | Temporales del usuario (`%TEMP%`) |
| 2 | Temporales de Windows (`C:\Windows\Temp`) |
| 3 | Papelera de reciclaje |
| 4 | Caché de Windows Update (detiene y reinicia los servicios) |
| 5 | Componentes de Windows con `DISM /StartComponentCleanup` |
| 6 | Todo lo básico (1 a 4) |

- **Modo simulación** (tecla `S` o `-Simulacion`): analiza sin borrar nada.
- **Modo desatendido**: `-Todo -SinConfirmar`, con `-DISM No|Si|Mensual`.
- Los archivos en uso se saltean sin cortar el script.
- Nunca borra en una ruta vacía ni en la raíz de un disco.
- Log diario con rotación a 30 días, y un resumen en `logs/ultimo_resultado.json` que lee el informe de salud.

```powershell
.\Limpieza.bat                                   # menú
.\Limpieza.bat -Todo -Simulacion                 # ver cuánto liberaría
.\Limpieza.bat -Todo -SinConfirmar -DISM Mensual # lo que usa la tarea programada
```

### 💾 Backup

Backup **espejo** a OneDrive con `robocopy`. Cada PC guarda en su propia carpeta: `OneDrive\Backups\<nombre-de-la-PC>\`, respetando la ruta original.

- Si una carpeta de origen no existe o está vacía, **no se espeja**, para no vaciar el backup por error.
- Excluye lo que se regenera o pesa de más: `node_modules`, entornos de Python, modelos de IA (`.gguf`, `.safetensors`, `.ckpt`).
- `-Simulacion` muestra qué copiaría y cuánto pesa, sin tocar nada.
- `-SoloPrimeraSemana`: con una tarea semanal, el backup corre una vez por mes.
- Resumen en `logs/ultimo_backup.json`.

```powershell
.\Backup.bat -Simulacion
.\Backup.bat
.\Backup.bat -Origenes "C:\Users\yo\Documents,D:\Fotos"   # en otra PC
```

> ⚠️ Es un espejo: lo que se borra en el origen también se borra del backup en la siguiente copia. La papelera y el historial de versiones de OneDrive dan un margen para recuperar archivos.

### 🔍 DiagnosticoRed

Encuentra **dónde** falla la conexión revisando la red por capas, de lo más cercano a lo más lejano:

| Capa | Qué revisa |
|---|---|
| Adaptador | Cable o WiFi conectado; en WiFi, red, señal, banda y canal |
| Configuración | IP válida (detecta la 169.254.x.x de "sin DHCP"), puerta de enlace y DNS |
| Router | Responde la puerta de enlace, con latencia y pérdida |
| Internet (IP) | Salida a internet sin depender del DNS |
| DNS | Resolución de nombres con tu DNS y con uno público, para comparar |
| Web | Página de prueba de Microsoft (detecta proxy o portal cautivo) |

- Da un **veredicto en una línea**: por ejemplo, "Falla del proveedor: el router responde, pero no hay salida a internet".
- Ofrece soluciones y marca la recomendada: vaciar caché DNS, renovar IP, reiniciar el adaptador o resetear la pila de red.
- El diagnóstico **no necesita permisos de administrador**; las soluciones que sí los necesitan los piden solo al elegirlas.
- Guarda cada diagnóstico en `logs/` y lo copia al portapapeles con `C`, para pegarlo en un chat o un ticket.

```powershell
.\DiagnosticoRed.bat
.\DiagnosticoRed.bat -SoloDiagnostico
```

### 📡 MonitorCortes

Registra los cortes de red con hora, duración y responsable. Hace ping cada pocos segundos al router y a internet, pero guarda **solo los cambios** (cuándo se cortó y cuándo volvió), no cada ping.

- Clasifica cada corte: **red local** (el router no responde) o **proveedor** (el router responde, internet no).
- Evita falsos cortes: prueba dos destinos (`8.8.8.8` y `1.1.1.1`) y pide varias fallas seguidas.
- Si el router no responde ping desde el inicio (habitual en redes de empresa), desactiva ese chequeo.
- **No necesita permisos de administrador.**
- Con `Q` termina y muestra un resumen: cantidad de cortes, tiempo sin servicio y corte más largo.
- Historial en `logs/cortes.csv`, listo para abrir en Excel.

```powershell
.\MonitorCortes.bat                                    # hasta apretar Q
.\MonitorCortes.bat -Horas 8                           # una jornada
.\MonitorCortes.bat -Destinos "10.0.0.5,www.google.com" # si la red bloquea los destinos por defecto
```

## Mantenimiento semanal automático

`LimpiezaWindows/programar-mantenimiento.ps1` crea la tarea **"Mantenimiento semanal PC"** en el Programador de tareas (carpeta `\Herramientas\`). Cada domingo a las 20:00 ejecuta:

1. **Backup** a OneDrive, solo el primer domingo del mes.
2. **Limpieza** básica; DISM solo el primer domingo del mes.
3. **Informe de salud** de la semana, que incluye la sección "Última limpieza".

```powershell
# PowerShell como administrador, una sola vez:
cd C:\herramientas\LimpiezaWindows
powershell -ExecutionPolicy Bypass -File .\programar-mantenimiento.ps1 -RutaInforme 'C:\IA\Proyectos\salud-pc\informe_salud.ps1'

# Probarla sin esperar al domingo:
Start-ScheduledTask -TaskPath '\Herramientas\' -TaskName 'Mantenimiento semanal PC'

# Quitarla:
powershell -ExecutionPolicy Bypass -File .\programar-mantenimiento.ps1 -Quitar
```

Opciones: `-Dia Friday`, `-Hora 21:30`, `-SinBackup`, `-ArgumentosInforme '-Horas 168 -Abrir'`.

Si una PC está apagada a la hora programada, la tarea corre apenas se encienda.

## Requisitos

- Windows 10 u 11 con Windows PowerShell 5.1 (viene instalado).
- Permisos de administrador para la limpieza y para crear la tarea programada. El script los pide solo.
- OneDrive con la sesión iniciada para el backup.

## Estructura

```
herramientas/
├── LimpiezaWindows/
│   ├── Limpieza.bat                  # lanzador con doble clic
│   ├── limpieza.ps1                  # menú y tareas de limpieza
│   └── programar-mantenimiento.ps1   # crea la tarea semanal
├── Backup/
│   ├── Backup.bat
│   └── backup.ps1
├── DiagnosticoRed/
│   ├── DiagnosticoRed.bat
│   └── diagnostico-red.ps1
└── MonitorCortes/
    ├── MonitorCortes.bat
    └── monitor-cortes.ps1
```

Los logs se generan en `logs/` dentro de cada herramienta y no se suben al repositorio.

## Notas de diseño

- **¿Por qué `.bat` + `.ps1`?** Windows no ejecuta `.ps1` con doble clic y bloquea los scripts por defecto. El `.bat` los lanza con `-ExecutionPolicy Bypass` solo para esa ejecución, sin cambiar la configuración del sistema.
- **¿Por qué DISM una vez por mes?** Windows ya ejecuta esa limpieza por su cuenta. Correrla cada semana tarda mucho y casi no libera espacio extra.
- Los scripts usan `Set-StrictMode` para que los errores aparezcan en lugar de pasar en silencio.
