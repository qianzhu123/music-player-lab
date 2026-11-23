v2.9.48

- Tonearm fix: the S-bend headshell was rendered as a horizontal strip with the swing direction inverted, so the playing pose swung the needle AWAY from the disc; now a vertical strip bending toward the disc with a clockwise +10 deg swing - the needle lands on the black rim while playing (geometry re-verified by script)
- Ghosting fix in the karaoke lyric line: the two stacked text layers (sung/unsung) used different alignment anchors inside the Stack and misaligned once a long line was scaled down; both layers now share the same top-left anchor and left alignment
- Player page: the one-line current lyric is back under the artist (tap it to open the lyrics page)
- Lyrics page: song title & artist restored at the top (QQ style)
- Fully offline playback: while offline the player never touches the network - it plays the local library file or the completed streaming cache directly (fixes "Source error" when offline); failure message now says the song needs a one-time library download
- Auto library download: connecting to the server now starts a background download of the entire library automatically (serial, skips existing, progress on the global banner) - content is fully local by design, not fetched per-play
- Stream URLs that still point at an old PC IP are rebuilt from the current login before playing
