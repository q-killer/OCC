@echo off
rem Close duplicate File Explorer windows and keep at most 5 (the ones you looked at last). See tidy-windows.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tidy-windows.ps1" %*
timeout /t 5 >nul
