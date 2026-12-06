@echo off
rem Open Cruise Control installer: double-click. Installs for this user only, no administrator.
rem "-ExecutionPolicy Bypass" applies to this one window, so Windows' script-signing rule doesn't stop the
rem installer; no setting on the PC is changed. Put this next to install-occ.ps1 (Downloads, or the unpacked kit).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-occ.ps1" %*
echo.
pause
