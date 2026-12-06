@echo off
rem Install small command-line tools for this user (Scoop, no admin). "get.bat" alone lists them.
rem   get.bat rg jq     get.bat -All     get.bat -Remove jq     get.bat -Router 192.168.1.1 tcpdump
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0get.ps1" %*
if "%~1"=="" pause
