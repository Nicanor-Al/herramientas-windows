@echo off
rem ============================================================
rem  Lanzador del menu de limpieza. Usalo con doble clic.
rem  Abre limpieza.ps1 (en esta misma carpeta) sin tener que
rem  cambiar la politica de ejecucion de PowerShell.
rem  El script pide permisos de administrador (aviso de UAC).
rem
rem  Parametros opcionales (se pasan tal cual al script):
rem    Limpieza.bat -Todo -Simulacion
rem    Limpieza.bat -Todo -SinConfirmar
rem ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0limpieza.ps1" %*
