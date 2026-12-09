@echo off
rem Admin mode: OCC does ONE task as administrator, after Windows' own prompt (for admin windows it otherwise
rem can't touch: installers, updaters, TurboTax started by its installer). See openadapt\admin-task.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\admin-task.ps1" %*
pause
