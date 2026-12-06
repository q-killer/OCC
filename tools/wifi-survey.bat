@echo off
rem Nearby Wi-Fi networks, channels and security (read-only, no admin). Report: logs\wifi-survey.txt
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wifi-survey.ps1"
pause
