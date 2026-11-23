# v2.9.51

## Crash fix (root cause identified from in-app crash log)
- Fixed the first-tap crash: a stale stream listener on the lyrics page called setState after the page was disposed, throwing an uncaught exception that killed the app. The subscription is now properly cancelled on page dispose and guarded with a mounted check.

## Lyrics page
- The duplicated title/artist/one-line-lyric block that appeared BELOW the lyrics list is now hidden when on the lyrics page (it was shared page furniture outside the pager; it now only shows on the cover/player page).
- Reverted the v2.9.50 header change: the lyrics page returns to its original layout with nothing above the list.

## Other fixes
- Intro placeholder: no more "…" shown before the first lyric line — the line stays reserved but blank.
- Playback failure "local file read failed": a corrupt/locked local file no longer aborts playback; it is deleted and playback falls through to streaming.
- Tonearm geometry unchanged (v2.9.50 continuous rod kept).
