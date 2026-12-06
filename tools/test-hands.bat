@echo off
rem Checks that this PC can be seen and used with Windows' own tools (UI Automation, mouse and keys, screenshots,
rem text recognition, recording). Opens a small test window of its own; takes about 30 seconds. No admin needed.
rem The results are also saved in logs\selftest.txt.
if not exist "%~dp0..\logs" mkdir "%~dp0..\logs"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Transcript -Path '%~dp0..\logs\selftest.txt' | Out-Null; & '%~dp0..\openadapt\hands.ps1' -SelfTest; Stop-Transcript | Out-Null"
pause
