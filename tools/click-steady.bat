@echo off
rem Click Steady: stops a worn mouse switch from breaking drags and double-clicking (no admin, no driver).
rem   click-steady.bat            set up: run now and at sign-in, ClickLock off
rem   click-steady.bat run        run now only      click-steady.bat uninstall   remove, ClickLock back
set M=%~1
if "%M%"=="" set M=install
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0click-steady.ps1" -Mode %M% %2 %3 %4 %5
if /i not "%M%"=="run" pause
