@echo off
rem 20-second mouse switch test: hold the left button and drag around, click, double-click. Changes nothing.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0click-steady.ps1" -Mode measure
pause
