@echo off
rem occ-terminal.bat - Open Cruise Control in a terminal (no browser needed). See openadapt\console.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\console.ps1" %*
