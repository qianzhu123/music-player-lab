# Client setup (phone / tablet)

No ADB needed. The phone is just a Subsonic client; all development happens on the PC side.

## Server address

```
http://192.168.43.30:4533
```

(192.168.43.30 = PC WLAN IP; if it changes, run `ipconfig` and update)

Login: `admin` / `admin123`

> Note: IP is DHCP-assigned and may change. For a stable setup, reserve the IP in the
> router's DHCP settings, or set a static IP on the PC later.

## Recommended clients

| Platform | App | Notes |
|---|---|---|
| Android / tablet | **Symfonium** (paid, best UX) | offline cache, gapless, tags perfect |
| Android / tablet | **Tempo** (free, open source) | good offline cache |
| Windows | Feishin / web UI | Feishin desktop, or just the Navidrome web UI |
| iOS | play:Sub / Substreamer | if ever needed |

## First-time setup (once)

1. Connect phone to the **same WiFi** as the PC.
2. Install the client app from store / APK.
3. Add server: URL above + login. (Subsonic-compatible: use username/password.)
4. In client settings: enable **offline caching / download**, prefer **Wi-Fi only sync**.

## Daily flow (zero cable)

```
PC  : python tools/ingest.py download "song name" --out D:/Music
      (Navidrome auto-scans the folder)
Phone: open client -> refresh -> new song appears -> tap to cache offline
Offline: playback works with no internet at original file quality
```

## Quality note

Files are served as-is (no transcoding configured). Downloaded 128k mp3 stays 128k;
when a lossless provider is added later, flac files stream/cache losslessly the same way.
