@echo off
rem setup-office.bat - add PDF, Word, Excel and PowerPoint handling to the kit's own Python, then test it. Online once, no admin.
rem -ExecutionPolicy Bypass applies to this one PowerShell window only, so the kit's unsigned scripts can run.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-office.ps1"
pause
