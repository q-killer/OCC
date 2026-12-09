@echo off
rem umbrella-test.bat - the release check: syntax, guard tests, manifest, this computer, read-only tools. See occ-test\umbrella-test.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0occ-test\umbrella-test.ps1" %*
pause
