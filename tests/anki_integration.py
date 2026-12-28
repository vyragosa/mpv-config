"""Run real mpv + AnkiConnect in a new, disposable Anki base on a private port."""
import argparse
from contextlib import closing, contextmanager
import http.client
import json
import os
from pathlib import Path
import pickle
import re
import shutil
import socket
import sqlite3
import subprocess
import tempfile
import time
import unittest
import uuid

import playback

APPDATA = Path(os.environ["APPDATA"])
MODEL = "mpv · Субтитры"
FIELDS = ["Expression", "Translation", "Sentence", "Audio", "Image", "Source"]
STATUS = "user-data/mpvacious/status"


def unused_port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
        if port == 8765:
            raise RuntimeError("Never use AnkiConnect's normal port")
        return port


class Collection:
    def __init__(self, root):
        self.port = unused_port()
        self.base = root / "Anki Test"
        self.base.mkdir()
        # Only the first-run language prompt is preconfigured. Anki creates its
        # own profile, collection and media. Never read a user's preferences.
        settings = dict(defaultLang="ru", updates=False, created=int(time.time()), id=1,
                        firstRun=False, ver=0, lastMsg=0, suppressUpdate=False)
        with closing(sqlite3.connect(self.base / "prefs21.db")) as prefs:
            prefs.execute("CREATE TABLE profiles(name TEXT PRIMARY KEY COLLATE NOCASE, data BLOB NOT NULL)")
            prefs.execute("INSERT INTO profiles VALUES ('_global', ?)", (pickle.dumps(settings),))
            prefs.commit()
        addon = self.base / "addons21/2055492159"
        addon.mkdir(parents=True)
        for file in args.addon.iterdir():
            if file.suffix == ".py" or file.name in ("config.json", "manifest.json"):
                shutil.copyfile(file, addon / file.name)
        meta = {"name": "Anki-Connect", "config": {"webBindAddress": "127.0.0.1", "webBindPort": self.port}}
        (addon / "meta.json").write_text(json.dumps(meta), encoding="utf-8")

    def api(self, action, **params):
        request = json.dumps(dict(action=action, version=6, params=params)).encode()
        with closing(http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)) as httpc:
            httpc.request("POST", "/", request, {"Content-Type": "application/json"})
            reply = json.load(httpc.getresponse())
        if reply["error"]:
            raise AssertionError((action, reply["error"]))
        return reply["result"]

    def ready(self):
        if self.proc.poll() is not None:
            raise RuntimeError(f"Test Anki exited with status {self.proc.returncode}")
        try:
            media = Path(self.api("getMediaDirPath")).resolve()
        except (OSError, AssertionError, http.client.HTTPException):
            return None
        if not media.is_relative_to(self.base.resolve()):
            raise RuntimeError("Anki returned a media directory outside the test base")
        return media

    def start(self):
        self.proc = subprocess.Popen(
            [args.anki, "-b", self.base, "-l", "ru"], creationflags=subprocess.CREATE_NO_WINDOW,
            env={**os.environ, "ANKI_SINGLE_INSTANCE_KEY": uuid.uuid4().hex, "QT_QPA_PLATFORM": "offscreen",
                 "QTWEBENGINE_CHROMIUM_FLAGS": "--disable-gpu", "ANKI_BASE": str(self.base)},
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.media = playback.until(self.ready, bool, 30)

    def close(self):
        if hasattr(self, "proc") and self.proc.poll() is None:
            if hasattr(self, "media"):
                try:
                    self.api("guiExitAnki")
                    self.proc.wait(timeout=10)
                except (OSError, http.client.HTTPException, subprocess.TimeoutExpired):
                    pass
            if self.proc.poll() is None:
                self.proc.terminate()
                self.proc.wait(timeout=10)


class Cards(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mpv-anki-")
        cls.addClassCleanup(scratch.cleanup)
        cls.work = Path(scratch.name)
        cls.config = playback.install_fixture(cls.work, args.tools)
        cls.db = Collection(cls.work)
        cls.addClassCleanup(cls.db.close)
        cls.db.start()
        cls.media = playback.fixture(cls.work, cls.config / "tools/ffmpeg.exe")

    @contextmanager
    def player(self, *options, port=None, clip=None):
        port = port or self.db.port
        with playback.player(self.work, clip or self.media, f"--script-opts-append=mpvacious-port={port}", *options) as p:
            # Verify the isolated endpoint before sending *any* Anki command.
            p.expect("user-data/mpvacious/port", port)
            yield p

    def test_open_deck_twice_preserves_one_model_and_adds_no_cards(self):
        with self.player() as p:
            before = self.db.api("findNotes", query="deck:mpv")
            for _ in range(2):
                p.key("Ctrl+F9")
                p.expect(STATUS, "opening")
                p.expect(STATUS, "opened")
                self.assertIn("mpv", self.db.api("deckNames"))
                self.assertEqual(self.db.api("modelFieldNames", modelName=MODEL), FIELDS)
                self.assertEqual(self.db.api("findNotes", query="deck:mpv"), before)
                self.assertTrue(p.get("pause"))

    def test_word_with_context_translation_and_no_duplicate(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        with self.player() as p:
            p.seek(3)
            p.key("Ctrl+ш")
            p.point_at("train")
            text = playback.until(lambda: p.get("user-data/native-hover/translation"), bool, 12)
            self.assertIn("поезд", text.lower())
            p.key("F9")
            p.key("F9")
            playback.until(lambda: p.get(STATUS), lambda status: status == "added", 8)
            notes = self.db.api("findNotes", query="deck:mpv Expression:train")
            self.assertEqual(len(notes), 1)
            note, = self.db.api("notesInfo", notes=notes)
            self.assertEqual(note["modelName"], MODEL)
            fields = {name: item["value"] for name, item in note["fields"].items()}
            self.assertEqual(fields["Expression"], "train")
            self.assertEqual(fields["Translation"], text)
            self.assertEqual(fields["Sentence"], "The <b>train</b> arrives in the morning.")
            self.assertIn("Эпизод 01", fields["Source"])
            self.assertIn("00:00:02", fields["Source"])
            self.assertNotIn(str(self.work), json.dumps(note, ensure_ascii=False))
            media = set(self.db.media.iterdir())
            p.key("F9")
            p.expect(STATUS, "duplicate")
            self.assertEqual(self.db.api("findNotes", query="deck:mpv Expression:train"), notes)
            self.assertEqual(set(self.db.media.iterdir()), media)
            self.assertEqual(p.get("user-data/native-hover/request_count"), 1)
            self.assertTrue(p.get("pause"))

    def decode(self, ref, pattern, *formats):
        match = re.search(pattern, ref)
        self.assertIsNotNone(match, ref)
        file = self.db.media / match[1]
        self.assertTrue(file.is_file())
        result = subprocess.run([args.tools / "ffmpeg.exe", "-nostdin", "-v", "error",
                                 "-i", file, *formats, "-"], check=True, stdout=subprocess.PIPE,
                                timeout=20, creationflags=subprocess.CREATE_NO_WINDOW)
        return result.stdout

    def test_phrase_has_speech_at_correct_delay_and_decodable_frame(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic cue")
        with self.player() as p:
            p.command("set_property", "sub-delay", -1.2)
            p.seek(1.5)
            p.key("Ctrl+i")
            playback.until(lambda: p.get("user-data/native-hover/geometry/words"), bool)
            p.key("F5")
            text = playback.until(lambda: p.get("user-data/native-hover/translation"), bool, 12)
            p.key("F9")
            p.expect(STATUS, "saving")
            p.seek(7.8)
            playback.until(lambda: p.get(STATUS), lambda status: status == "added", 12)
            p.at(7.8)
            self.assertTrue(p.get("pause"))
        cards = self.db.api("findCards", query='deck:mpv "Expression:The train arrives in the morning."')
        self.assertEqual(len(cards), 1)
        card, = self.db.api("cardsInfo", cards=cards)
        fields = {name: item["value"] for name, item in card["fields"].items()}
        self.assertEqual(fields["Translation"], text)
        self.assertEqual(fields["Sentence"], "")
        self.assertIn("00:00:01", fields["Source"])
        self.assertIn("The train arrives in the morning.", card["question"])
        self.assertNotIn(text, card["question"])
        self.assertIn(text, card["answer"])
        self.assert_media(fields["Image"], fields["Audio"], "253b4c")

    def assert_media(self, picture, sound, color):
        image = self.decode(picture, r'src="([a-z0-9-]+\.jpg)"', "-frames:v", "1",
                            "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo")
        self.assertEqual(len(image), 3)
        for value, expected in zip(image, bytes.fromhex(color)):
            self.assertAlmostEqual(value, expected, delta=9)
        pcm = self.decode(sound, r"\[sound:([a-z0-9-]+\.mp3)\]",
                          "-ar", "8000", "-ac", "1", "-f", "s16le")
        self.assertAlmostEqual(len(pcm) / 16000, 2.14, delta=0.12)
        # The uncorrected cue would miss the beginning of this speech.
        samples = memoryview(pcm).cast("h")
        self.assertGreater(max(map(abs, samples[1600:5000])), 500)
        self.assertFalse(list(self.work.glob("mpvacious-*.json")))
        self.assertFalse(list(self.work.glob("mpv-*.mp3")))
        self.assertFalse(list(self.work.glob("mpv-*.jpg")))

    def test_closed_anki_keeps_translation_and_does_not_change_pause(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic cue")
        before = self.db.api("findNotes", query="deck:mpv")
        with self.player(port=unused_port()) as p:
            p.seek(3)
            p.key("F9")
            p.expect(STATUS, "disabled")
            p.key("Ctrl+i")
            p.expect("user-data/native-hover/enabled", True)
            p.key("F9")
            p.expect(STATUS, "no-selection")
            p.key("F5")
            text = playback.until(lambda: p.get("user-data/native-hover/translation"), bool, 12)
            p.key("F9")
            p.expect(STATUS, "offline")
            self.assertEqual(p.get("user-data/native-hover/translation"), text)
            self.assertTrue(p.get("pause"))
            p.key("v")
            p.expect("sub-visibility", False)
            p.key("F9")
            p.expect(STATUS, "no-selection")
        self.assertEqual(self.db.api("findNotes", query="deck:mpv"), before)

    def test_add_from_help_marks_exact_occurrence_in_a_two_line_cue(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        text = "Keep the ticket.\nThe ticket is on the train."
        sub = self.work / "Снова билет.srt"
        sub.write_text(f"1\n00:00:01,000 --> 00:00:04,000\n{text}\n", encoding="utf-8")
        with self.player() as p:
            state = "user-data/native-hover/"
            p.command("sub-add", str(sub), "select")
            p.seek(2.5)
            p.expect("sub-text", text)
            p.key("Ctrl+i")
            words = playback.until(lambda: p.get(state + "geometry/words"), bool)
            rect = [w["rect"] for w in words if w["lookup"] == "ticket"][1]
            p.command("mouse", round((rect["x0"]+rect["x1"])/2), round((rect["y0"]+rect["y1"])/2))
            playback.until(lambda: p.get(state + "translation"), bool, 12)
            p.key("F8")
            p.menu("quick-help")
            for letter in "anki":
                p.key(letter)
            p.key("ENTER")
            p.menu(None)
            playback.until(lambda: p.get(STATUS), lambda s: s == "added", 12)
            note, = self.db.api("notesInfo", notes=self.db.api("findNotes", query="deck:mpv Expression:ticket"))
            self.assertEqual(note["fields"]["Sentence"]["value"],
                             "Keep the ticket. The <b>ticket</b> is on the train.")
            self.assertTrue(p.get("pause"))

    @classmethod
    def two_tracks(cls):
        clip = cls.work / "Две дорожки.mkv"
        if not clip.exists():
            subprocess.run([
                args.tools / "ffmpeg.exe", "-nostdin", "-hide_banner", "-loglevel", "error",
                "-i", cls.media, "-f", "lavfi", "-i", "color=c=0xda703e:s=640x360:r=24:d=6",
                "-f", "lavfi", "-i", "anullsrc=r=22050:cl=mono:d=6",
                "-map", "0:v", "-map", "1:v", "-map", "2:a", "-map", "0:a", "-map", "0:s",
                "-c", "copy", "-c:v:1", "libx264", "-preset", "ultrafast", "-threads", "2",
                "-c:a:0", "flac", "-t", "6", clip], check=True, timeout=30, creationflags=subprocess.CREATE_NO_WINDOW)
        return clip

    def selected_tracks(self, word, video=2):
        with self.player(clip=self.two_tracks()) as p:
            p.command("set_property", "vid", video)
            p.command("set_property", "aid", 2)
            p.expect("vid", video)
            p.expect("aid", 2)
            p.seek(3)
            p.key("Ctrl+i")
            p.point_at(word)
            playback.until(lambda: p.get("user-data/native-hover/translation"), bool, 12)
            p.key("F9")
            p.expect(STATUS, "saving")
            p.command("set_property", "aid", 1)
            p.command("set_property", "vid", 3 - video)
            playback.until(lambda: p.get(STATUS), lambda s: s == "added", 12)
        note, = self.db.api("notesInfo", notes=self.db.api("findNotes", query=f"deck:mpv Expression:{word}"))
        self.assert_media(note["fields"]["Image"]["value"], note["fields"]["Audio"]["value"],
                          "da703e" if video == 2 else "253b4c")

    def test_selected_tracks_are_captured_before_switching(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        self.selected_tracks("arrives")
        self.selected_tracks("The", video=1)

    def test_without_ffmpeg_uses_player_for_selected_audio_and_frame(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        ffmpeg = self.config / "tools/ffmpeg.exe"
        parked = ffmpeg.with_suffix(".unused")
        ffmpeg.rename(parked)
        self.addCleanup(parked.rename, ffmpeg)
        self.selected_tracks("morning", video=1)

    def test_early_save_prompts_to_wait_without_an_anki_request(self):
        with self.player("--script-opts-append=native-subtitle-hover-debounce=10") as p:
            p.seek(3)
            p.key("Ctrl+i")
            p.point_at("train")
            p.expect("user-data/native-hover/status", "waiting")
            p.key("F9")
            p.expect(STATUS, "waiting")
            p.key("ESC")
            p.expect("user-data/native-hover/status", "ready")
            self.assertEqual(p.get("user-data/native-hover/request_count"), 0)
            self.assertTrue(p.get("pause"))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("mpv", type=Path)
    cli.add_argument("--tools", type=Path, default=APPDATA / "mpv/tools")
    cli.add_argument("--anki", type=Path, default=Path(os.environ["LOCALAPPDATA"]) / "Programs/Anki/Anki.exe")
    cli.add_argument("--addon", type=Path, default=APPDATA / "Anki2/addons21/2055492159")
    cli.add_argument("--online", action="store_true", help="Translate synthetic subtitles via Google")
    args, remaining = cli.parse_known_args()
    if not args.anki.is_file() or not (args.addon / "__init__.py").is_file():
        cli.error("Install Anki Desktop and AnkiConnect first or set --anki and --addon")
    os.environ.pop("ANKICONNECT_API_KEY", None)
    playback.args = args
    unittest.main(argv=[__file__, *remaining], verbosity=2)
