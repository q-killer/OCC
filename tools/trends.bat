@echo off
rem Google Trends: what is trending in a place, or where a term is searched most. Results: openadapt\logs\trends
echo Modes: now = trending in a place   where = where a term is hot   related = searches that go with a term
echo        over-time = interest over time   place = find a place code
set MODE=now
set /p MODE=Mode (blank = now): 
set TERM=
if /i not "%MODE%"=="now" set /p TERM=Term (several: comma-separated): 
set GEO=
set /p GEO=Place (US, US-IN, Indiana, Chicago; blank = whole world, now: US): 
set BY=
if /i "%MODE%"=="where" set /p BY=By state, metro, city or country (blank = state): 
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\openadapt\skills\trends.ps1" -Mode "%MODE%" -Term "%TERM%" -Geo "%GEO%" -By "%BY%"
pause
