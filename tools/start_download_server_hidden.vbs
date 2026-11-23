' Silent launcher for download_server (port 45332).
' 2026-11-23: bare "python" hits the Microsoft Store stub / retired Anaconda;
' pin to the tools uv venv (has qqmusic_api, qrcode, etc).
' Idempotent: download_server.py itself exits when port 45332 is already bound.
Set sh = CreateObject("WScript.Shell")
sh.CurrentDirectory = "D:\code\myweb\music-player-lab"
sh.Run """D:\tools\Dev\Runtime\uvenvs\tools\Scripts\pythonw.exe"" -X utf8 tools\download_server.py", 0, False
