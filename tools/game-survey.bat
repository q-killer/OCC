@echo off
rem Which games are installed and which mod tools they already have. Read-only, no admin.
rem Report: logs\games.txt
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0game-survey.ps1"
pause
