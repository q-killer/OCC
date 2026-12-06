@echo off
rem test-goose.bat - check that Goose starts and answers with the local model (test-goose.ps1). Read-only.
rem -ExecutionPolicy Bypass applies to this one PowerShell window only, so the kit's unsigned scripts can run.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0test-goose.ps1" %*
if "%~1"=="" pause
