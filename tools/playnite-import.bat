@echo off
rem playnite-import.bat - put this PC's games into Playnite with box art (no plugin DLLs needed). See playnite\playnite-import.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0playnite\playnite-import.ps1" %*
pause
