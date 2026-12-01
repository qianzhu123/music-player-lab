' Silent launcher for the Navidrome console service.
' Use wscript.exe so Windows does not create a visible console window.
Option Explicit

Dim sh, root, executable
Set sh = CreateObject("WScript.Shell")
root = "D:\code\myweb\music-player-lab\vendor\navidrome"
executable = root & "\navidrome.exe"
sh.CurrentDirectory = root
sh.Run Chr(34) & executable & Chr(34), 0, False
