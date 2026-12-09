@echo off
rem Search Facebook Marketplace in your own browser, with filters. See openadapt\skills\marketplace.ps1.
setlocal
set Q=
set /p Q=Search for: 
if "%Q%"=="" exit /b
set MAX=
set /p MAX=Highest price (blank = no limit): 
set DAYS=
set /p DAYS=Listed in the last 1, 7 or 30 days (blank = any): 
set EXTRA=
if not "%MAX%"=="" set EXTRA=%EXTRA% -MaxPrice "%MAX%"
if not "%DAYS%"=="" set EXTRA=%EXTRA% -Days "%DAYS%"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\skills\marketplace.ps1" -Query "%Q%" -Sort newest%EXTRA%
timeout /t 5 >nul
