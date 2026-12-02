@echo off
cd /d "%~dp0"
start "" powershell.exe -NoProfile -WindowStyle Hidden -File "%~dp0railway_web_server.ps1"
powershell.exe -NoProfile -Command "Start-Sleep -Seconds 2"
start "" "http://127.0.0.1:8765/"
