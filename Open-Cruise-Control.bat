@echo off
rem Open Cruise Control: double-click to open. Runs as you (no admin); only this computer can reach the page.
start "Open Cruise Control" /min powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0openadapt\frontdoor.ps1" %*
