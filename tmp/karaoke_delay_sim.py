# Simulate the karaoke tick latency chain to quantify UI update lag.
# positionStream step for a ~3.5min song: duration/800 = 210000/800 = 262ms
# BUT clamped: minPeriod=16, maxPeriod=200 -> step = 200ms max.
# So positions arrive every 200ms.
# UI chain: position event -> _onPosition -> setState -> next frame render.
# Worst-case perceived delay for line switch = event period (200ms)
# + animation frame latency (~16-32ms) + LyricsView rebuild (same frame) ~ negligible.
# But user reports "下一句已播放，上一句才刚加粗完/卡拉OK延迟明显".
# Key suspicion: stream .distinct() + BehaviorSubject addStream ordering, or
# the timer only fires while playing; on stall/seek events it emits immediately.
# Conclusion: 200ms tick alone shouldn't cause a FULL line of perceived delay (~2-3s).
# So the real cause must be elsewhere: e.g. ShaderMask rebuild cost on low-end phone,
# or TextPainter layout each frame (computed EVERY build for every line) causing jank.
print("stream tick: max 200ms per event for 3-4min songs (800 steps clipped to 200ms)")
print("not enough to explain multi-second delay -> suspect per-frame TextPainter + ShaderMask jank")
