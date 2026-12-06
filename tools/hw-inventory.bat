@echo off
rem Hardware inventory of this PC (read-only, no admin). Report: logs\inventory\
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0hw-inventory.ps1"
pause
