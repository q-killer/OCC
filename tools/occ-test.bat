@echo off
rem occ-test.bat - run everyday test requests through OCC's agent and record the results (tools\occ-test\results).
rem   occ-test.bat          all tests      occ-test.bat 3 5     only tests 3 and 5
set "PY=%~dp0..\openadapt\python\python.exe"
if not exist "%PY%" set "PY=python"
"%PY%" -X utf8 "%~dp0occ-test\occ_test.py" %*
pause
