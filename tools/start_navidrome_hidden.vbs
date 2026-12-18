' Silent launcher for Navidrome (port 4533).
' Navidrome.exe is a console app: launching it directly from a scheduled task
' pops a visible terminal window. Run via wscript + Run(...,0) to stay hidden.
' Idempotent: navidrome exits when port 4533 is already bound.
Set sh = CreateObject("WScript.Shell")
sh.CurrentDirectory = "D:\code\myweb\music-player-lab\vendor\navidrome"
sh.Run """D:\code\myweb\music-player-lab\vendor\navidrome\navidrome.exe""", 0, False
