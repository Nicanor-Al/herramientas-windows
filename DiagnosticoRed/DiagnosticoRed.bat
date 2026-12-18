@echo off
rem ============================================================
rem  Diagnostico de red por capas. Doble clic para usarlo.
rem  El diagnostico no necesita permisos de administrador;
rem  algunas soluciones si, y las pide solo cuando las elegis.
rem
rem  Solo diagnostico, sin menu:
rem    DiagnosticoRed.bat -SoloDiagnostico
rem ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0diagnostico-red.ps1" %*
