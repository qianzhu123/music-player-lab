# Music Player Lab

Self-hosted, offline-first music library with multi-device sync. Windows / Android / tablet.

## Goal

- Search and download songs (with full artist/album metadata) into a local library.
- Sync across devices on the same LAN; play offline with original quality (no transcoding).
- No comments, no social features — just a clean player.

## Architecture

```
[ingest pipeline] search -> download -> tag -> library
                       |
                music sources (pluggable providers)
                       v
[Navidrome]  Subsonic-compatible media server (transcoding disabled)
                       |  LAN
      +----------------+----------------+
      v                v                v
  Windows         Android phone      Tablet
 (Feishin/web)  (Symfonium/Tempo)  (Symfonium/Tempo)
```

- **Playback & sync**: Navidrome + any Subsonic client. Zero custom code.
- **Ingest**: `tools/ingest.py` — pluggable providers, currently `migu` (free tier, no login).

## Probing results (2026-11-03)

| Source | Free tier (no login) | With VIP |
|---|---|---|
| Migu | PQ 128k mp3, full chain verified (search / metadata / direct URL / download) | HQ 320k, SQ lossless after login |
| Kugou | search + 128k mp3 via trackercdn for pay_type=0 tracks | more via client |
| Kuwo | search OK; playUrl blocked by anti-crawl (2026-11) | - |
| Netease | search OK; URL API requires login cookie | lossless with VIP |
| QQ Music | mflac/mgg decrypt chain viable (ekey from client), needs VIP account | lossless flac |

Lossless sources all require an account (VIP). VIP is only needed **at download time** — files stay local forever after that.

## Usage

```bash
# 2026-11-23: bare "python" hits the MS Store stub; use the tools uv venv absolute path
D:\tools\Dev\Runtime\uvenvs\tools\Scripts\python.exe tools/ingest.py search "周深 大鱼" --source migu
D:\tools\Dev\Runtime\uvenvs\tools\Scripts\python.exe tools/ingest.py download "周深 大鱼" --out D:/Music
```

## Docs

- `analysis.md` — full feasibility analysis (video RE notes, ecosystem survey, architecture).
- `temp/` — evidence artifacts (video frames, probe downloads).
