@echo off
rem Keep qBittorrent from starving other traffic: measure the line, then cap qBittorrent below it. See qbt-qos.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0qbt-qos.ps1" %*
pause
