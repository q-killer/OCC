@echo off
rem What is on this network, read-only (no admin, no logins, no changes). Only on networks you own or may survey.
rem Report: logs\network-survey.txt
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0network-survey.ps1"
pause
