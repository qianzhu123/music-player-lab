v2.9.44

Lyrics page
- Song title and artist now shown at the top of the lyrics page.
- Dragging highlights the line at the reading position in real time;
  the timestamp chip appears only after the scroll settles.
- Normal playback no longer shows a stray bolded line with a time chip
  (auto-scroll no longer triggers the selection state).
- Karaoke fill keeps advancing in every state (no more freezing midway).

Player page
- Title/artist block is genuinely left-aligned under the vinyl (the
  centered look of v2.9.43 was a layout bug, not a style choice).
- The single-line current lyric under the disc is removed.

Performance
- Fixed multi-second karaoke lag: the full-screen blurred background and
  the continuously spinning vinyl were re-rasterized together with every
  lyric update. Both are now isolated with RepaintBoundary and the
  background image is downsampled.
