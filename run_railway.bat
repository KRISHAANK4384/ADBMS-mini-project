@echo off
setlocal
cd /d "%~dp0"
title Railway Desk - Local Reservation Demo
where py >nul 2>nul
if %errorlevel%==0 (
    py -3 server.py
) else (
    python server.py
)
if errorlevel 1 (
    echo.
    echo The app could not start. Check that Python 3 is installed.
    pause
)
endlocal
