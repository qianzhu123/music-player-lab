# v2.9.46

Vinyl player & lyrics page refinement, offline-first improvements.

## Tonearm
- Longer QQ-style arm (rod 263, ~1.95x disc radius); when playing the needle tip now rests on the disc's lower black rim (verified by geometry script before coding)
- Texture changed from pure silver metallic to matte dark-grey carbon look

## Lyrics page
- Fixed missing last word on long lines: overlong lines now shrink to fit (FittedBox) instead of painting past bounds
- Paused/not-playing entry now jumps straight to the current playing line instead of showing from the top
- QQ-style dual anchors: auto-follow places the playing line two rows from the top; drag-browse bold line stays mid-screen
- Top title/artist kept; the duplicated title/artist block on the player page below the disc was removed (only the one-line current lyric remains)

## Offline (core focus)
- Cover art is now cached locally on the device: after connecting, the whole library's covers are prefetched in the background; all list covers load from local first, so they stay visible offline
- A played song is saved to the offline library while playing (previously only after finishing the track), so switching songs mid-way no longer loses the cache
- Clearer failure message when tapping an uncached song offline, with guidance to batch-cache via offline cache manager

## Notes
- Library deletion intentionally requires connection: delete is a real server-side move to trash (keeps all devices in sync); local fake delete is forbidden by design
- The old server address http://192.168.43.30:4533 is stale after the PC's IP changed; connect using the PC's current LAN IP
