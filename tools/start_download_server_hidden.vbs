Set sh = CreateObject("WScript.Shell")
sh.CurrentDirectory = "D:\code\myweb\music-player-lab"
sh.Run "python tools\download_server.py", 0, False
