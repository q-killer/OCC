@echo off
rem goose.bat - start Goose (Block's open-source agent) with the kit's local model settings (goose.ps1 sets them).
rem -ExecutionPolicy Bypass applies to this one PowerShell window only, so the kit's unsigned scripts can run.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0goose.ps1" %*
