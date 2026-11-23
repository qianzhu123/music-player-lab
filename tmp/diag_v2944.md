# v2.9.44 diagnosis (lyrics page + player page issues)

## Confirmed bugs and root causes

1. Player page info centered (user wants left-aligned)
   - Code says crossAxisAlignment.start (left). Screenshot shows centered.
   -> _MiniLyrics Text has textAlign:left but the visible centering comes from
      _KaraokeText/Text? No - on PLAYER page the block is left-aligned in code.
      But screenshot shows title/artist/currentline centered.
   -> ACTUAL CAUSE: user screenshot is v2.9.43 APK? Verify installed build. Wait -
      the screenshot clearly shows centered text under disc. Code v2.9.43 shows
      CrossAxisAlignment.start. MISMATCH -> the Padding block is inside Column with
      default crossAxisAlignment.center! The outer Column children: the Padding has
      no width constraint beyond Column -> Column's crossAxisAlignment defaults to
      center -> the Padding child Column is centered as a block; text inside starts left
      of the block, but the block itself is only as wide as its widest child (title),
      and _MiniLyrics Text wraps its own width -> the whole block looks centered.
   -> FIX: give the info block full width (width: double.infinity / SizedBox) or wrap
      Padding child Column with crossAxisAlignment.stretch-ish width.

2. Remove current-line from player page (one-line lyrics not shown)
   -> delete _MiniLyrics from player page per user request.

3. Lyrics page: song title + artist shown at TOP of lyrics page (QQ style)
   -> add header (title/artist) above the list inside lyrics page.

4. Lyrics page bold+chip appears on entry without scrolling
   -> _idleLine set by _markIdleLine? Only after scroll. BUT _bringToCenter sets it on tap.
      On first entry nothing sets it... except _onScroll fires during automatic
      animateTo! The auto-scroll on line change triggers _onScroll listener ->
      after 300ms settle -> _markIdleLine sets idle line -> bold+chip appear in
      NORMAL playback (no user scrolling). BUG confirmed: auto-follow scroll
      triggers the settle timer and paints the selection UI.
   -> FIX: only run settle-marking when user actually dragged (track via
      ScrollDirection / userScrollUntil flag or onUserScroll).

5. While dragging, highlight should follow position in real time (not only after stop)
   -> on scroll, compute line at 40% viewport live and bold it (without chip),
      and when stopped show the time chip on that line.

6. Karaoke delay / bold stops halfway / per-char not smooth
   - positionStream ticks fine (<=200ms). Real cause candidates:
     a) auto-scroll animateTo of the playing line happens on the SAME 300ms timer
        as settle-marking -> fights user scroll;
     b) _karaokeFrac only repaints when _idleLine == null (else-branch condition
        `found >= 0 && _idleLine == null`) -> when idle line set (which happens
        spuriously, see #4), karaoke freezes -> "bold stops halfway";
     c) bold "halfway" also caused by line switch mid-event (frac restart 0 on
        new line while events lag 200ms).
     d) jank: whole-page repaint with full-screen ImageFiltered blur (sigma 18)
        + no RepaintBoundary around the spinning vinyl -> raster saturation ->
        seconds-long visible lag. FIX: RepaintBoundary around background blur and
        around vinyl; downsample bg image (cacheWidth); precompute text width
        cache in _KaraokeText (TextPainter per rebuild is minor but can cache).
   -> FIX bundle: always repaint karaoke frac; isolate repaint boundaries;
      downsample background; keep tick but compute frac from position directly.

## Verified environment facts
- Navidrome lyrics for 夜曲: line-level only (lrc), synced=true, 77 lines. Word-level
  yrc exists on netease API (probe succeeded) -> future: ingest yrc for true per-word
  timing. For now keep linear per-char interpolation within line.
