@echo off
rem Start Navidrome music server (LAN music library center)
cd /d "%~dp0"
start "" navidrome.exe
echo Navidrome started at http://127.0.0.1:4533 (admin / admin123)
