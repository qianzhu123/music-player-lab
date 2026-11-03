@echo off
rem Start Navidrome music server (LAN music library center)
cd /d "%~dp0"
start "" navidrome.exe
echo Navidrome started.
echo   Web UI : http://192.168.43.30:4533  (or http://localhost:4533)
echo   Login  : admin / admin123
echo Phone clients (Symfonium/Tempo) point to: http://192.168.43.30:4533
