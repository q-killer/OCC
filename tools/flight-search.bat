@echo off
rem Find flights on Skiplagged in your browser and list the cheapest (you book). Results: openadapt\logs\flights
set /p FROM=From (airport or city code, e.g. ORD or CHI): 
set /p TO=To (e.g. LGA or NYC): 
set /p DEP=Depart date (yyyy-mm-dd): 
set RET=
set /p RET=Return date (yyyy-mm-dd, blank = one way): 
set ADULTS=1
set /p ADULTS=Travelers (blank = 1): 
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\skills\flight-search.ps1" -From "%FROM%" -To "%TO%" -Depart "%DEP%" -Return "%RET%" -Adults "%ADULTS%"
pause
