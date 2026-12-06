@echo off
rem Saved sign-ins OCC may fill in (Windows Credential Manager, your account only): add, list, remove.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\logins.ps1"
pause
