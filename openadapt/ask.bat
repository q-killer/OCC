@echo off
rem Double-click, or:  ask.bat                    (then type what you want done)
rem                    ask.bat find what is using the most space on C:
rem Runs the agent in this window: every step shown, can't-undo steps ask first, Esc stops it.
rem (openadapt\ask.ps1 is the older task planner; away mode and schedules still use it.)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0skills\figure-it-out.ps1" %*
if "%~1"=="" pause
