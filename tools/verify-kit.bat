@echo off
rem verify-kit.bat - check every file of the kit against MANIFEST.txt (SHA-256). Read-only, no admin, no network.
rem -ExecutionPolicy Bypass applies to this one PowerShell window only, so the kit's unsigned scripts can run.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0manifest.ps1" -Verify
pause
