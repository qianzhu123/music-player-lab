import io
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import provider_jay


class JayProviderTests(unittest.TestCase):
    def test_share_uses_current_api_base(self):
        with patch.object(provider_jay, "_call", return_value={}) as call:
            with self.assertRaises(KeyError):
                provider_jay._altcha_token()
        self.assertEqual(
            call.call_args.args[0],
            "https://api.ctfile.com/url/captcha/altcha?captcha_action=share_passcode",
        )

    def test_album_title_uses_track_list_instead_of_first_filename(self):
        with zipfile.ZipFile(io.BytesIO(), "w") as archive:
            archive.writestr("cover.jpg", "")
            archive.writestr("Artist - [Album](2004)[WAV] [10].wav", "")
            archive.writestr("Artist - [Album](2004)[WAV] [2].wav", "")
            archive.writestr("list.txt", "02 Album\n10 Another song\n")
            member, span = provider_jay._find_album_track(archive, "Album")
            self.assertEqual(member, "Artist - [Album](2004)[WAV] [2].wav")
            self.assertIsNone(span)
            self.assertEqual(provider_jay._find_album_track(archive, "Al"), (None, None))

    def test_disc_image_uses_track_span(self):
        with zipfile.ZipFile(io.BytesIO(), "w") as archive:
            archive.writestr("Album.wav", "")
            archive.writestr("list.txt", "01 First\n02 Album\n")
            archive.writestr(
                "Album.cue",
                "TRACK 01 AUDIO\n INDEX 01 00:00:00\n"
                "TRACK 02 AUDIO\n INDEX 01 04:00:00\n",
            )
            self.assertEqual(
                provider_jay._find_album_track(archive, "Album"),
                ("Album.wav", (240.0, 0.0)),
            )


    def test_archive_download_resumes_and_advances_through_ranges(self):
        chunk_size = 8 * 1024 * 1024
        first_end = chunk_size + 1
        total = first_end + 3

        def response(data, content_range):
            result = io.BytesIO(data)
            result.status = 206
            result.headers = {"Content-Range": content_range}
            return result

        scratch = provider_jay.ROOT / "tmp"
        scratch.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            dest = Path(directory) / "archive.part"
            dest.write_bytes(b"AB")
            first = response(b"C" * chunk_size, f"bytes 2-{first_end}/{total}")
            second = response(b"DE", f"bytes {first_end + 1}-{total - 1}/{total}")
            with patch.object(provider_jay.urllib.request, "urlopen",
                              side_effect=[first, second]) as open_url:
                done = provider_jay.http_download("https://example.com/album.zip",
                                                  dest, size_hint=total)
            self.assertEqual(done, total)
            self.assertEqual(dest.read_bytes(), b"AB" + b"C" * chunk_size + b"DE")
            self.assertEqual(
                [call.args[0].get_header("Range") for call in open_url.call_args_list],
                [f"bytes=2-{first_end}", f"bytes={first_end + 1}-{total - 1}"],
            )
