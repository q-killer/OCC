@echo off
rem occ-tray.bat - Open Cruise Control's tray icon: set up (run now and at sign-in), run, uninstall or check. See occ-tray.ps1.
if "%~1"=="" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0occ-tray.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0occ-tray.ps1" -Mode %1
)
