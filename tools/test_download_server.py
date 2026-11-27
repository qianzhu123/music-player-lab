import json
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

import download_server as server


class DownloadRoutingTests(unittest.TestCase):
    def test_qq_and_jay_rows_use_catalog_through_download_endpoint(self):
        title = "\u5c0f\u65f6\u5019"
        artist = "\u5468\u6770\u4f26"
        track = {"id": "a:Fixture|Track", "title": title, "artist": artist,
                 "provider": "jay", "album": "Fixture"}
        done = threading.Event()

        def download(pick, library, on_progress):
            self.assertEqual(pick, track)
            on_progress(1024, 1024)
            return Path("fixture.mp3")

        def run_job(*args):
            try:
                original_run_job(*args)
            finally:
                done.set()

        original_run_job = server._run_download
        with (patch.object(server.provider_jay, "_load_index",
                           return_value={server.provider_jay._norm(title): [track]}),
              patch.object(server.provider_jay, "jay_search",
                           side_effect=AssertionError("Download must use the catalog index")),
              patch.object(server.provider_jay, "jay_download_album_track",
                           side_effect=download) as fetch,
              patch.object(server.ingest, "download_one") as other_download,
              patch.object(server, "_trigger_scan"),
              patch.object(server, "_run_download", side_effect=run_job),
              patch.object(server, "_jobs", {}),
              patch.object(server, "_job_done_at", {}),
              patch.object(server, "_job_touch", {}),
              ThreadingHTTPServer(("127.0.0.1", 0), server.Handler) as http):
            worker = threading.Thread(target=http.serve_forever)
            worker.start()
            try:
                base = f"http://127.0.0.1:{http.server_port}"
                for provider, song_id, endpoint in (
                    ("qq", "qq-fixture", "/download/selected"),
                    ("jay", track["id"], "/download"),
                ):
                    done.clear()
                    body = {"provider": provider, "id": song_id, "title": title,
                            "artist": artist, "kw": artist}
                    request = urllib.request.Request(
                        base + endpoint, json.dumps(body).encode(),
                        {"Content-Type": "application/json"},
                    )
                    with urllib.request.urlopen(request, timeout=5) as response:
                        self.assertTrue(json.load(response)["ok"])
                    self.assertTrue(done.wait(5))
                    with urllib.request.urlopen(base + "/status", timeout=5) as response:
                        jobs = {job["key"]: job for job in json.load(response)["jobs"]}
                    self.assertEqual(jobs[f"{provider}:{song_id}"]["state"], "done")
            finally:
                http.shutdown()
                worker.join()
            self.assertEqual(fetch.call_count, 2)
            other_download.assert_not_called()

    def test_catalog_fallback_does_not_replace_live_recording_with_studio_version(self):
        title = "Track"
        artist = "\u5468\u6770\u4f26"
        track = {"id": "a:Fixture|Track", "title": title, "artist": artist}
        providers = {name: {"search": lambda *_: []} for name in server.ingest.PROVIDERS}
        with (patch.object(server.provider_jay, "catalog_tracks", return_value=[track]),
              patch.object(server.provider_jay, "jay_download_album_track") as download,
              patch.object(server, "_job_touch", {}),
              patch.object(server.ingest, "PROVIDERS", providers)):
            self.assertIsNone(server._download_via(
                "qq", {"title": "Track (Live)", "artist": artist}, "qq:test",
            ))
            download.assert_not_called()
