@echo off
rem Why does the mouse misclick? Drivers, mouse software and Windows click settings. Read-only.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0mouse-check.ps1"
pause
