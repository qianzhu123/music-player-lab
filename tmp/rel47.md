v2.9.47

- Player page: restored song title & artist under the disc; removed the one-line current lyric row and the lyrics-page header (lyrics page is now list-only, QQ style)
- Lyrics: smooth 350ms animated line following instead of abrupt jumps; bottom padding enlarged so the last lines can scroll to the middle anchor
- Tonearm rebuilt as an exact QQ Music-style bent arm: counterweight + long straight rod + S-bend headshell; the needle now rests on the black rim while playing (geometry script-verified)
- Playback failure fix: stream URLs that still point at an old server IP are rebuilt from the current login before playing ("plays fine but errors out" after the PC's IP changed); real error text is now surfaced instead of a generic message
- Offline-first: tapping a song offline now uses local/LockCaching files without waiting on network timeouts
- Offline lyrics load instantly (cache read when disconnected, no 6s timeout wait)
- Delete sync: deleting offline no longer fails - removals are queued and auto-synced to the server on next connect; the local offline audio file is deleted along with the library entry
- One-tap offline download: enters the page and starts downloading automatically (no confirm dialog); shows storage usage; library is ~120 songs ≈ 0.8 GB
- Media notification: new white monochrome music-note small icon and themed notification color
