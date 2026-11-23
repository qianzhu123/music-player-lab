Set sh = CreateObject("WScript.Shell")
sh.CurrentDirectory = "D:\code\myweb\music-player-lab"
sh.Run """D:\tools\Dev\Runtime\uvenvs\tools\Scripts\pythonw.exe"" -X utf8 tools\updater_server.py", 0, False
