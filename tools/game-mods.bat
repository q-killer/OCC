@echo off
rem Install widescreen fixes for Mafia and SimCity 3000, and UZDoom for The Ultimate DOOM, with backups.
rem "game-mods.bat restore" puts everything back.  Log: logs\game-mods.txt
if /i "%~1"=="restore" (powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0game-mods.ps1" -Restore) else (powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0game-mods.ps1")
pause
