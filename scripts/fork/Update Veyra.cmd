@echo off
rem Installs the latest release of this fork over this folder (see Update-Veyra.ps1).
rem Settings (runtime_local), runtime and media are kept.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Update-Veyra.ps1" %*
echo.
pause
