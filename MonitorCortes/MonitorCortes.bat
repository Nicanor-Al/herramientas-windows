@echo off
rem ============================================================
rem  Monitor de cortes de red. Doble clic para empezar.
rem  Apreta Q para terminar y ver el resumen.
rem  No necesita permisos de administrador.
rem
rem  Ejemplos:
rem    MonitorCortes.bat -Horas 8
rem    MonitorCortes.bat -Destinos "10.0.0.5,www.google.com"
rem ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0monitor-cortes.ps1" %*
echo.
pause
