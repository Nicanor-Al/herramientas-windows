@echo off
rem ============================================================
rem  Backup manual con doble clic (copia espejo a OneDrive).
rem
rem  Para ver primero que copiaria y cuanto pesa, sin copiar nada:
rem    Backup.bat -Simulacion
rem ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0backup.ps1" %*
