import io
import unittest
import zipfile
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
