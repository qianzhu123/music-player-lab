@echo off
rem Start Navidrome without opening its console window.
cd /d "%~dp0"
wscript.exe "%~dp0..\..\tools\start_navidrome_hidden.vbs"
