# v2.9.49

## Bug fixes
- Tonearm on the vinyl disc now swings to the correct side while playing (was fully reversed; rotation direction re-derived and script-verified).
- Lyrics page is now a pure lyrics list — removed the duplicated title/artist/one-line lyric block below the list (these stay on the player page only).
- Fixed text ghosting on the current karaoke lyric line (both text layers now share the same anchor).
- First tap on a never-played song no longer risks a crash: a failed first stream load now retries with a fresh source before falling back to the cached file; uncaught async errors are now captured to an on-device crash log (files/crash_log.txt) instead of killing the app.
- Offline playback: stream URLs pointing at an old server address (PC IP changed) are rebuilt against the current server before any playback attempt.
