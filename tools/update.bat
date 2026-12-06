@echo off
rem update.bat - check for a newer Open Cruise Control and install it (your settings, tasks and models are kept).
rem   update.bat          update if there is a newer version
rem   update.bat check    only say whether there is one
rem   update.bat rollback put back the files from before the last update
set "OCC_ARG=-Apply"
if /i "%~1"=="check" set "OCC_ARG=-Check -Force"
if /i "%~1"=="rollback" set "OCC_ARG=-Rollback"
rem One block, read whole before it runs: the update replaces this file while it is running.
(powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\update.ps1" %OCC_ARG% & echo. & pause & exit /b)
