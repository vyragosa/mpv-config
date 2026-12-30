"""Exercise a standalone Windows mpv through its input and JSON IPC interfaces."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid
import wave

ROOT = Path(__file__).resolve().parents[1]
POWERSHELL = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"


def fixture(work, ffmpeg):
    """Uneven gaps make the audio alignment unambiguous. One track is 1.2 s late."""
    speech = """
    $ErrorActionPreference='Stop'
    Add-Type -AssemblyName System.Speech
    $voice = New-Object System.Speech.Synthesis.SpeechSynthesizer
    try {
        $english = $voice.GetInstalledVoices() | Where-Object {
            $_.VoiceInfo.Culture.Name -like 'en-*' } | Select-Object -First 1
        if ($english) { $voice.SelectVoice($english.VoiceInfo.Name) }
        $voice.SetOutputToWaveFile((Join-Path $pwd 'voice.wav'))
        $voice.Speak('The train arrives in the morning.')
    } finally { $voice.Dispose() }
    """
    subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-Command", speech],
                   cwd=work, check=True, timeout=30, creationflags=subprocess.CREATE_NO_WINDOW)
    cues_ms = (1000, 4400, 9300, 12100, 17600, 21200, 26800, 29800, 33300, 38800, 42800, 46300)
    with wave.open(str(work / "voice.wav"), "rb") as voice, wave.open(str(work / "speech.wav"), "wb") as out:
        out.setparams(voice.getparams())
        rate, width = voice.getframerate(), voice.getnchannels() * voice.getsampwidth()
        phrase = voice.readframes(min(voice.getnframes(), rate * 2))
        for ms in cues_ms:
            out.writeframes(b"\0" * (width * (rate * ms // 1000 - out.tell())))
            out.writeframes(phrase)
        out.writeframes(b"\0" * (width * (rate * 50 - out.tell())))

    def timestamp(ms):
        return f"00:00:{ms // 1000:02},{ms % 1000:03}"

    for name, delay in [("late.srt", 1200), ("aligned.srt", 0)]:
        cues = []
        for i, ms in enumerate(cues_ms):
            start = ms + delay
            cues.append(f"{i+1}\n{timestamp(start)} --> {timestamp(start+1900)}\n"
                        "The train arrives in the morning.\n\n")
        (work / name).write_text("".join(cues), encoding="utf-8")
    media = work / "Эпизод 01.mkv"
    subprocess.run([
        ffmpeg, "-hide_banner", "-nostdin", "-loglevel", "error",
        "-f", "lavfi", "-i", "color=c=0x253b4c:s=960x540:r=24:d=50",
        "-i", "speech.wav", "-i", "late.srt", "-i", "aligned.srt",
        "-map", "0:v", "-map", "1:a", "-map", "2:s", "-map", "3:s",
        "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=rus",
        "-c:v", "libx264", "-threads", "3", "-preset", "ultrafast", "-g", "24",
        "-c:a", "flac", "-c:s", "srt", media,
    ], cwd=work, check=True, timeout=45, creationflags=subprocess.CREATE_NO_WINDOW)
    return media


def until(read, expected, seconds=3):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = read()
        if expected(value):
            return value
        time.sleep(0.04)
    raise AssertionError(f"Timed out waiting for {read}, last value {value!r}")


class Player:
    def __init__(self, pipe):
        self.pipe = pipe

    def command(self, *args):
        self.pipe.write((json.dumps({"command": args}) + "\n").encode())
        while True:
            reply = json.loads(self.pipe.readline())
            if "error" in reply:
                if reply["error"] == "property unavailable" or (
                    reply["error"] == "property not found" and args[0] == "get_property"
                    and args[1].startswith("user-data/")
                ):
                    return None
                if reply["error"] != "success":
                    raise AssertionError((args, reply["error"]))
                return reply.get("data")

    def get(self, key):
        return self.command("get_property", key)

    def key(self, name):
        self.command("keypress", name)

    def expect(self, name, value):
        until(lambda: self.get(name), lambda x: x == value)

    def menu(self, name):
        self.expect("user-data/uosc/menu/type", name)
        # uosc publishes the menu name just before registering its keyboard input.
        until(lambda: self.get("input-bindings"),
              lambda keys: any("uosc/menu-esc" in key["cmd"] and key["priority"] >= 0
                               for key in keys) == (name is not None))

    def at(self, seconds):
        until(lambda: self.get("time-pos"), lambda t: t is not None and abs(t - seconds) < 0.1)

    def seek(self, seconds):
        self.command("seek", seconds, "absolute+exact")
        self.at(seconds)
        self.expect("seeking", False)

    def point_at(self, word):
        words = until(lambda: self.get("user-data/native-hover/geometry/words"),
                      lambda items: items and any(item["lookup"] == word for item in items))
        box = next(item["rect"] for item in words if item["lookup"] == word)
        self.command("mouse", round((box["x0"] + box["x1"]) / 2),
                     round((box["y0"] + box["y1"]) / 2))

    def expect_pause_on_hover(self, word):
        self.command("set_property", "pause", False)
        self.expect("pause", False)
        self.point_at(word)
        self.expect("pause", True)


@contextmanager
def player(work, media, *options, profile_defaults=False):
    # Keep ordinary tests offline and playback manual. Exercise the shipped profile separately.
    defaults = [] if profile_defaults else [
        "--script-opts-append=native-subtitle-hover-prefetch=no",
        "--script-opts-append=native-subtitle-hover-pause_on_hover=no",
    ]
    address = r"\\.\pipe\mpv-playback-" + uuid.uuid4().hex
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = subprocess.SW_HIDE
    proc = subprocess.Popen([
        args.mpv, f"--config-dir={work / 'mpv'}", f"--input-ipc-server={address}",
        f"--watch-later-dir={work}", "--no-save-position-on-quit", "--ao=null",
        "--pause", "--no-terminal", "--no-media-controls", "--focus-on=never",
        "--show-in-taskbar=no", "--geometry=960x540+8000+8000",
        *defaults, *options, "--", media,
    ], startupinfo=startup, creationflags=subprocess.CREATE_NO_WINDOW,
        env={**os.environ, "TEMP": str(work), "TMP": str(work)})
    try:
        def connect():
            if proc.poll() is not None:
                raise RuntimeError(f"mpv exited with status {proc.returncode}")
            try:
                return open(address, "r+b", buffering=0)
            except OSError:
                return None

        with until(connect, bool, 8) as pipe:
            p = Player(pipe)
            p.expect("vo-configured", True)
            p.expect("sid", 1)
            try:
                yield p
            finally:
                p.command("quit")
    finally:
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def install_fixture(work, tools, *, align=False):
    config = work / "mpv"
    manifest = json.loads((ROOT / "managed-files.json").read_text(encoding="utf-8"))
    for name in manifest["snapshot_files"]:
        dest = config / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / name, dest)
    (config / "tools").mkdir()
    shutil.copyfile(tools / "ffmpeg.exe", config / "tools/ffmpeg.exe")
    if align:
        shutil.copyfile(tools / "ffsubsync.exe", config / "tools/ffsubsync.exe")
        (config / "retimed-subtitles").mkdir()
    return config


class Playback(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mpv-playback-")
        cls.addClassCleanup(scratch.cleanup)
        cls.work = Path(scratch.name)
        cls.config = install_fixture(cls.work, args.tools, align=True)
        cls.media = fixture(cls.work, cls.config / "tools/ffmpeg.exe")

    def test_hold_temporarily_changes_speed_without_toggling_pause(self):
        # A Windows focus change injects a key-up even into an offscreen mpv.
        # Keep the real input bindings and isolate this timed hold from the desktop.
        with player(self.work, self.media, "--vo=null") as p:
            p.command("set_property", "speed", 1.25)
            p.command("mouse", 200, 150)
            for key in ("SPACE", "MBTN_LEFT"):
                p.command("keydown", key)
                p.expect("speed", 2)
                p.command("keyup", key)
                p.expect("speed", 1.25)
                self.assertTrue(p.get("pause"))
            p.key("SPACE")
            p.expect("pause", False)

    def test_right_click_and_track_menu(self):
        with player(self.work, self.media) as p:
            p.key("MBTN_RIGHT")
            p.menu("menu")
            p.key("ESC")
            p.menu(None)
            p.key("F4")
            p.menu("sub")
            p.key("DOWN")
            p.key("ENTER")
            p.expect("sid", 2)

    def test_russian_search_finds_the_translation_command_regardless_of_case(self):
        with player(self.work, self.media) as p:
            p.key("F8")
            p.menu("quick-help")
            for letter in "перевод":
                p.key(letter)
            p.key("ENTER")
            p.expect("user-data/native-hover/enabled", True)
            p.menu(None)

    def test_undo_and_redo_across_layouts(self):
        with player(self.work, self.media) as p:
            p.seek(8)
            time.sleep(0.7)  # End the initial scrubbing gesture.
            p.key("RIGHT")
            p.at(13)
            p.key("Ctrl+я")
            p.at(8)
            p.key("Ctrl+y")
            p.at(13)
            p.key("Ctrl+Alt+z")
            p.at(8)

    def test_find_a_bookmarked_line_after_reopening_with_a_different_delay(self):
        with player(self.work, self.media) as p:
            p.seek(0.5)
            p.key("F6")
            p.command("set_property", "sub-delay", 0.4)
            p.seek(3.75)
            p.expect("sub-text", "The train arrives in the morning.")
            p.key("F6")
            p.key("F7")
            p.menu("bookmarks")
        with player(self.work, self.media) as p:
            p.seek(22)
            p.key("F7")
            p.menu("bookmarks")
            for letter in "train":
                p.key(letter)
            p.key("ENTER")
            p.at(2.6)
            self.assertTrue(p.get("pause"))

    def test_bookmarks_are_unique_sorted_and_removable_without_subtitles(self):
        clip = self.work / "Второй эпизод.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip) as p:
            p.command("set_property", "sid", "no")
            p.expect("sid", False)
            p.seek(27.5)
            p.key("F6")
            p.seek(9)
            p.key("F6")
            p.key("F6")
            time.sleep(0.1)
            p.seek(40)
            p.key("F7")
            p.menu("bookmarks")
            p.key("ENTER")
            p.at(9)
            p.key("F7")
            p.menu("bookmarks")
            p.key("DEL")
            p.key("ENTER")
            p.at(27.5)

    def test_bookmark_captures_the_keypress_before_an_immediate_seek(self):
        # Queue real mpv input during one busy UI event. No change to the
        # regular test profile, menu handlers or bookmark implementation.
        uosc = self.work / "busy" / "uosc"
        shutil.copytree(self.config / "scripts/uosc", uosc)
        with (uosc / "main.lua").open("a", encoding="utf-8") as script:
            script.write("""
mp.register_script_message('mark-then-seek', function()
    mp.commandv('keypress', 'F6')
    mp.commandv('seek', '9', 'absolute+exact')
    local deadline = mp.get_time() + 0.25
    while mp.get_time() < deadline and math.abs(mp.get_property_number('time-pos', 0) - 9) > 0.1 do end
end)
""")
        clip = self.work / "Быстрая перемотка.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip, "--load-scripts=no", f"--script={uosc}") as p:
            p.command("set_property", "sid", "no")
            p.expect("sid", False)
            p.seek(27.5)
            p.command("script-message-to", "uosc", "mark-then-seek")
            p.at(9)
            p.key("F7")
            p.menu("bookmarks")
            p.key("ENTER")
            p.at(27.5)

    def test_bookmark_during_seek_waits_for_the_current_subtitle(self):
        clip = self.work / "Момент перехода.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip) as p:
            # mpv can report the destination before decoding the new subtitle.
            p.command("seek", 3, "absolute+exact")
            p.key("F6")
            p.expect("sub-start", 2.2)
            p.expect("seeking", False)
            p.key("F7")
            p.menu("bookmarks")
            p.key("ENTER")
            p.at(2.2)

    def test_clicking_a_timeline_bookmark_seeks_to_its_exact_time(self):
        clip = self.work / "Метка.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip) as p:
            p.command("set_property", "sid", "no")
            p.expect("sid", False)
            p.seek(12.5)
            p.key("F6")
            time.sleep(0.15)
        with player(self.work, clip) as p:
            p.seek(35)
            size = p.get("osd-dimensions")
            # A normal seek five pixels to the right would overshoot the bookmark.
            p.command("mouse", size["w"] // 4 + 5, size["h"] - 10)
            time.sleep(0.3)
            p.command("keydown", "MBTN_LEFT")
            time.sleep(0.08)
            p.command("keyup", "MBTN_LEFT")
            p.at(12.5)
            self.assertTrue(p.get("pause"))

    def test_replay_respects_delay_and_disabled_subtitles(self):
        with player(self.work, self.media) as p:
            p.command("set_property", "sub-delay", 0.4)
            p.seek(3.75)
            p.expect("sub-text", "The train arrives in the morning.")
            p.key("Ctrl+к")
            p.expect("pause", False)
            p.command("set_property", "pause", True)
            self.assertAlmostEqual(p.get("time-pos"), 2.6, delta=0.25)
            p.command("set_property", "sid", "no")
            p.expect("sid", False)
            p.key("Ctrl+r")
            time.sleep(0.15)
            self.assertTrue(p.get("pause"))

    def read_ui(self, p):
        p.command("script-message-to", "uosc", "read-ui")
        time.sleep(0.04)
        ui = p.get("user-data/test-ui") or {}
        return ui, [(float(x), float(y), float(size), text) for x, y, size, text in re.findall(
            r"\\pos\(([-.\d]+),([-.\d]+)\)[^\n]*?\\fs([\d.]+)[^}]*\}([^{}\n]+)$", ui.get("ass", ""), re.M)]

    def observe_ui(self):
        # Only the test copy exposes the rendered labels and menu viewport.
        script = self.config / "scripts/uosc/main.lua"
        self.addCleanup(script.write_bytes, script.read_bytes())
        with script.open("a", encoding="utf-8") as f:
            f.write("""
mp.register_script_message('read-ui', function()
    local menu = Elements.menu
    mp.set_property_native('user-data/test-ui', {
        ass = osd.data, scale = state.scale,
        buttons_top = Elements.controls.ay, buttons_bottom = Elements.controls.by, seek_top = Elements.timeline.ay,
        rows = menu and (menu.current.height + menu.item_spacing) / menu.scroll_step,
        scroll = menu and menu.current.scroll_y / menu.scroll_step,
    })
end)
""")

    def test_compact_controls_keep_play_and_clear_captions(self):
        self.observe_ui()
        title = "История одного путешествия через горы и обратно " * 3
        with player(self.work, self.media, "--geometry=360x203+8000+8000",
                    "--title=" + title, "--script-opts-append=uosc-scale=1.25") as p:
            p.seek(3)
            w, h = (p.get("osd-dimensions")[key] for key in ("w", "h"))
            p.command("mouse", w // 2, h // 2)
            p.key("TAB")
            ui, labels = until(lambda: self.read_ui(p), lambda pair: any(t == "menu" for *_, t in pair[1]))
            self.assertEqual(sum(t == "play_arrow" for *_, t in labels), 1)
            self.assertTrue(any("Истори" in t and "…" in t for *_, t in labels))
            x, y = next((x, y) for x, y, _, t in labels if t == "play_arrow")
            p.command("mouse", round(x), round(y))
            _, labels = until(lambda: self.read_ui(p), lambda pair: any(
                "Воспроизведение" in t or t == "Продолжить" for *_, t in pair[1]))
            bottom = h - (p.get("sub-margin-y") + p.get("sub-margin-y-offset")) * h / 720
            for _, y, size, t in labels:
                if "Воспроизведение" in t or t == "Продолжить":
                    top = bottom - p.get("sub-font-size") * h / 720 * 1.3
                    self.assertTrue(y + size * 0.7 < top or y - size * 0.7 > bottom)
            p.key("Ctrl+i")
            p.expect("user-data/native-hover/enabled", True)
            self.assertEqual(self.read_ui(p)[0]["scale"], ui["scale"])
            p.command("keydown", "MBTN_LEFT")
            time.sleep(0.08)
            p.command("keyup", "MBTN_LEFT")
            p.expect("pause", False)

    def test_fullscreen_label_clears_the_volume_icon_in_a_compact_player(self):
        self.observe_ui()
        with player(self.work, self.media, "--geometry=360x203+8000+8000", "--mute=yes") as p:
            p.seek(3)
            p.key("TAB")
            labels = until(lambda: self.read_ui(p)[1], lambda items: any(t == "crop_free" for *_, t in items))
            x, y = next((x, y) for x, y, _, t in labels if t == "crop_free")
            p.command("mouse", round(x), round(y))
            labels = until(lambda: self.read_ui(p)[1], lambda items: any(t == "Полный экран" for *_, t in items))
            _, y, size, _ = next(item for item in labels if item[3] == "volume_off")
            _, label_y, label_size, _ = next(item for item in labels if item[3] == "Полный экран")
            self.assertLess(y + size / 2, label_y - label_size * 0.65)

    def test_compact_menus_fit_rows_actions_and_chapter_times(self):
        self.observe_ui()
        clip = self.work / "Меню.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip, "--geometry=480x270+8000+8000") as p:
            p.seek(3)
            p.command("set_property", "chapter-list", [
                {"title": "Начало", "time": 0}, {"title": "00:00:07.050", "time": 7.05}])
            p.key("F2")
            _, labels = until(lambda: self.read_ui(p), lambda pair: any(t == "Главы" for *_, t in pair[1]))
            self.assertEqual(sum(t in ("00:00:07.050", "07", "00:07", "0:07") for *_, t in labels), 1)
            p.key("ESC")
            p.key("F8")
            for _ in range(6):
                p.key("DOWN")
            time.sleep(0.2)
            ui, _ = self.read_ui(p)
            self.assertGreaterEqual(ui["rows"], 2)
            self.assertAlmostEqual(ui["rows"], round(ui["rows"]))
            self.assertAlmostEqual(ui["scroll"], round(ui["scroll"]))
            p.key("ESC")
            p.key("F6")
            p.key("F7")
            _, labels = until(lambda: self.read_ui(p), lambda pair: any(t == "delete" for *_, t in pair[1]))
            w = p.get("osd-dimensions")["w"]
            for x, _, size, t in labels:
                if t == "delete":
                    self.assertLess(x + size / 2, w)
            p.key("ESC")

    def test_bookmark_delete_hint_follows_search_mode(self):
        self.observe_ui()
        clip = self.work / "Поиск закладки.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip, "--geometry=360x203+8000+8000") as p:
            p.seek(3)
            p.key("F6")
            p.key("F7")
            p.menu("bookmarks")
            p.key("TAB")
            until(lambda: self.read_ui(p)[0]["ass"], lambda s: "(Del)" in s)
            p.key("Shift+TAB")
            for letter in "train":
                p.key(letter)
            until(lambda: self.read_ui(p)[0]["ass"], lambda s: "train" in s and "delete" in s)
            p.key("TAB")
            until(lambda: self.read_ui(p)[0]["ass"], lambda s: "(Shift+Del)" in s)
            p.key("Shift+DEL")
            until(lambda: self.read_ui(p)[0]["ass"], lambda s: "Ничего не найдено" in s)

    def test_menu_search_opens_sections_and_reports_empty_results(self):
        self.observe_ui()
        with player(self.work, self.media, "--geometry=360x203+8000+8000") as p:
            p.key("F1")
            p.menu("menu")
            for letter in "субтитры":
                p.key(letter)
            until(lambda: self.read_ui(p)[1], lambda labels: any("субтитры" in t for *_, t in labels)
                  and any(t == "chevron_right" for *_, t in labels))
            p.key("ENTER")
            until(lambda: self.read_ui(p)[1], lambda labels: any(t == "Выбрать дорожку" for *_, t in labels))
            for letter in "zzzqq":
                p.key(letter)
            until(lambda: self.read_ui(p)[1], lambda labels: any(t == "Ничего не найдено" for *_, t in labels))
            p.key("ENTER")
            p.menu("menu")
            p.key("ESC")
            p.key("ESC")
            p.menu(None)

    def test_dual_subtitles_clear_the_title_and_keep_manual_position(self):
        self.observe_ui()
        with player(self.work, self.media, "--geometry=480x270+8000+8000", "--title=Dual test") as p:
            p.seek(2.5)
            p.command("set_property", "secondary-sid", 2)
            p.expect("secondary-sub-text", "The train arrives in the morning.")
            p.key("TAB")
            _, labels = until(lambda: self.read_ui(p), lambda pair: any(t == "Dual test" for *_, t in pair[1]))
            y, size = next((y, size) for x, y, size, text in labels if text == "Dual test")
            self.assertGreater(y - size / 2, p.get("sub-font-size") * p.get("osd-dimensions")["h"] / 720)
            p.command("set_property", "secondary-sub-pos", 32)
            p.key("TAB")
            p.key("F4")
            p.menu("sub")
            p.key("ESC")
            p.menu(None)
            self.assertEqual(p.get("secondary-sub-pos"), 32)

    def test_bookmarks_at_the_ends_leave_the_time_labels_clear(self):
        self.observe_ui()
        clip = self.work / "Метки у края.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip, "--geometry=480x270+8000+8000") as p:
            p.command("set_property", "sid", "no")
            p.expect("sid", False)
            for position in (1, 49):
                p.seek(position)
                p.key("F6")
                time.sleep(0.12)
            p.seek(25)
            w, h = (p.get("osd-dimensions")[key] for key in ("w", "h"))
            p.command("mouse", w // 2, h - 4)
            _, labels = until(lambda: self.read_ui(p), lambda pair: any(t == "-25" for *_, t in pair[1]))
            self.assertFalse(any(t == "bookmark" and y > h * 0.85 for x, y, size, t in labels))
            for position in (1, 49):
                p.command("mouse", round(w * position / 50), h - 3)
                time.sleep(0.18)
                p.command("keydown", "MBTN_LEFT")
                time.sleep(0.06)
                p.command("keyup", "MBTN_LEFT")
                p.at(position)
                self.assertTrue(p.get("pause"))

    def test_timeline_preview_keeps_one_time_with_the_frame(self):
        # Read the actual ASS labels and decoded image position from the test
        # copies. Production scripts don't need a diagnostics interface.
        for name, key, value in (
            ("uosc/main.lua", "labels", "{ass=osd.data, top=Elements.timeline.ay, size=Elements.timeline.font_size}"),
            ("thumbfast.lua", "frame", "{x=last_x, y=last_y, w=real_w, h=real_h}"),
        ):
            script = self.config / "scripts" / name
            self.addCleanup(script.write_bytes, script.read_bytes())
            with script.open("a", encoding="utf-8") as f:
                f.write(f"""
mp.register_script_message('read-preview', function()
    mp.set_property_native('user-data/test-{key}', {value})
end)
""")

        with player(self.work, self.media, "--geometry=1600x900+8000+8000") as p:
            def read():
                p.command("script-message", "read-preview")
                time.sleep(0.04)
                return p.get("user-data/test-labels") or {}, p.get("user-data/test-frame") or {}

            def chapter(title):
                p.command("set_property", "chapter-list", [{"title": title, "time": 25.5}])

            p.seek(3)
            chapter("00:00:25.500")
            w, h = (p.get("osd-dimensions")[key] for key in ("w", "h"))
            p.command("mouse", round(w * 0.514), h - 8)
            labels, frame = until(read, lambda data: data[1].get("h") and data[1].get("y"), 7)
            times = [(float(y), text) for x, y, text in re.findall(
                r"\\pos\(([\d.]+),([\d.]+)\)[^}]*\}(\d[\d:.,]*)$", labels["ass"], re.M)
                if w * 0.4 < float(x) < w * 0.6]
            self.assertEqual([text for _, text in times], ["25"])
            self.assertLess(times[0][0], h - p.get("sub-font-size") * h / 720
                            - (p.get("sub-margin-y") + p.get("sub-margin-y-offset")) * h / 720)
            self.assertGreater(times[0][0], frame["y"] + frame["h"])
            self.assertLess(times[0][0] - frame["y"] - frame["h"], labels["size"] * 1.5)

            # A gap in the dialogue, hidden subtitles and empty space to the
            # side of a line must each bring the image back to the timeline.
            def near_bar(data):
                ui, img = data
                return img.get("h") and img.get("y") and ui["top"] - img["y"] - img["h"] < 2 * ui["size"]

            p.command("set_property", "sub-visibility", False)
            until(read, near_bar)
            p.command("set_property", "sub-visibility", True)
            until(read, lambda data: not near_bar(data))
            p.command("mouse", round(w * 0.88), h - 8)
            until(read, near_bar)
            p.command("mouse", round(w * 0.514), h - 8)
            until(read, lambda data: not near_bar(data))
            p.seek(8)
            until(read, near_bar)
            chapter("12:30 — Встреча")
            until(read, lambda data: "12:30 — Встреча" in data[0]["ass"])

    def test_thumbnail_appears_on_hover_and_is_released(self):
        with player(self.work, self.media) as p:
            pid = p.get("pid")
            thumb = self.work / f"thumbfast.out{pid}.bgra"

            def decoders():
                return subprocess.check_output([
                    POWERSHELL, "-NoProfile", "-NonInteractive", "-Command",
                    f"""Get-CimInstance Win32_Process -Filter "Name='mpv.exe' AND ParentProcessId={pid}" |
                        Select-Object -ExpandProperty ProcessId""",
                ], timeout=6, creationflags=subprocess.CREATE_NO_WINDOW).split()

            self.assertFalse(thumb.exists())
            self.assertFalse(decoders())
            size = p.get("osd-dimensions")
            p.command("mouse", size["w"] // 2, size["h"] - 4)
            until(lambda: thumb.stat().st_size if thumb.is_file() else 0, lambda n: n > 4096, 7)
            self.assertEqual(len(decoders()), 1)
            p.command("mouse", 120, 120)
            time.sleep(14.5)
            until(decoders, lambda running: not running, 6)
        self.assertFalse(thumb.exists())

    def test_hover_separates_dialogue_punctuation_and_preserves_contractions(self):
        text = "I’m ready—don’t wait.\n«Last stop!»"
        sub = self.work / "Диалог.srt"
        sub.write_text(f"1\n00:00:01,000 --> 00:00:10,000\n{text}\n", encoding="utf-8")
        with player(self.work, self.media) as p:
            p.command("sub-add", str(sub), "select")
            p.seek(3)
            p.expect("sub-text", text)
            p.key("Ctrl+i")
            state = "user-data/native-hover/"
            words = until(lambda: p.get(state + "geometry/words"), bool)
            self.assertEqual([word["lookup"] for word in words],
                             ["I’m", "ready", "don’t", "wait", "Last", "stop"])
            self.assertEqual(p.get(state + "request_count"), 0)

    def test_hover_clear_of_player_controls_in_a_small_window(self):
        self.observe_ui()
        with player(self.work, self.media, "--geometry=480x270+8000+8000") as p:
            p.seek(3)
            p.key("Ctrl+i")
            p.key("TAB")
            height = p.get("osd-dimensions")["h"]
            until(lambda: p.get("user-data/osc/margins/b"), lambda b: b and b > 0)
            path = "user-data/native-hover/geometry/"
            until(lambda: p.get(path + "words"), bool)
            for scale in (1, 0.8, 1.35):
                p.command("set_property", "sub-scale", scale)
                until(lambda: p.get(path + "font_size"),
                      lambda size: size and abs(size - p.get("sub-font-size")*height/720*scale) < 0.1)
                rect = p.get(path + "caption_rect")
                ui, _ = self.read_ui(p)
                self.assertEqual(p.get("sub-margin-y-offset"), 0)
                self.assertLess(rect["y1"], ui["seek_top"])
                self.assertTrue(rect["y1"] < ui["buttons_top"] or rect["y0"] > ui["buttons_bottom"])

    def test_three_line_caption_keeps_its_position_in_a_compact_player(self):
        self.observe_ui()
        sub = self.work / "Three lines.srt"
        text = "The last train\nleaves the station\nat midnight."
        sub.write_text(f"1\n00:00:01,000 --> 00:00:11,000\n{text}\n", encoding="utf-8")
        with player(self.work, self.media, "--geometry=480x270+8000+8000") as p:
            p.command("sub-add", str(sub), "select")
            p.seek(3)
            p.expect("sub-text", text)
            p.key("TAB")
            until(lambda: p.get("user-data/osc/margins/b"), lambda b: b and b > 0)
            before, _ = self.read_ui(p)
            p.key("Ctrl+i")
            rect = until(lambda: p.get("user-data/native-hover/geometry/caption_rect"), bool)
            after, _ = self.read_ui(p)
            for ui in (before, after):
                self.assertLess(ui["buttons_bottom"], rect["y0"])
                self.assertLess(rect["y1"], ui["seek_top"])
            self.assertEqual(p.get("sub-margin-y-offset"), 0)

    def test_translation_tooltip_clears_pinned_controls_above_the_captions(self):
        self.observe_ui()
        with player(self.work, self.media, "--geometry=480x270+8000+8000",
                    f"--script-opts-append=native-subtitle-hover-curl_bin={self.work / 'missing-curl.exe'}") as p:
            p.seek(3)
            p.key("Ctrl+i")
            p.key("TAB")
            until(lambda: p.get("user-data/osc/margins/b"), lambda b: b and b > 0)
            p.point_at("train")
            state = "user-data/native-hover/"
            p.expect(state + "status", "unavailable")
            ui, _ = self.read_ui(p)
            tip = until(lambda: p.get(state + "geometry/tooltip_rect"), bool)
            self.assertLess(tip["y1"], ui["buttons_top"])
            self.assertLess(tip["y1"], p.get(state + "geometry/caption_rect/y0"))

    def test_hover_second_line_keeps_both_lines_readable(self):
        text = "We can take the night train.\nDo you have your ticket?"
        sub = self.work / "Две строки.srt"
        sub.write_text(f"1\n00:00:01,000 --> 00:00:10,000\n{text}\n", encoding="utf-8")
        with player(self.work, self.media) as p:
            p.command("sub-add", str(sub), "select")
            p.seek(3)
            p.expect("sub-text", text)
            p.key("Ctrl+i")
            state = "user-data/native-hover/"
            rows = until(lambda: p.get(state + "geometry/line_rects"), lambda r: r and len(r) == 2)
            self.assertLessEqual(rows[0]["y1"], rows[1]["y0"])
            if args.online:
                p.point_at("ticket")
                p.expect(state + "word", "ticket")
                until(lambda: p.get(state + "translation"), bool, 12)
                tip = p.get(state + "geometry/tooltip_rect")
                self.assertLess(tip["y1"], rows[0]["y0"])
                self.assertTrue(p.get("pause"))

    def test_hover_pause_is_opt_in_and_resumes_on_exit(self):
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10") as p:
            state = "user-data/native-hover/"
            p.seek(2.5)
            p.key("Ctrl+i")
            p.command("set_property", "pause", False)
            p.point_at("train")
            p.expect(state + "word", "train")
            until(lambda: p.get("time-pos"), lambda t: t > 2.65)

            # Enabling the switch during a lookup should work without a second mouse movement.
            p.key("Alt+i")
            p.expect("pause", True)
            frozen = p.get("time-pos")
            p.point_at("arrives")
            p.expect(state + "word", "arrives")
            time.sleep(0.2)
            self.assertEqual(p.get("time-pos"), frozen)
            p.command("mouse", 100, 100)
            p.expect("pause", False)
            until(lambda: p.get("time-pos"), lambda t: t > frozen + 0.1)

    def test_hover_pause_respects_manual_playback_within_the_same_line(self):
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-pause_on_hover=yes",
                    "--script-opts-append=native-subtitle-hover-debounce=10") as p:
            state = "user-data/native-hover/"
            p.seek(2.5)
            p.key("Ctrl+i")
            p.point_at("train")
            p.expect(state + "word", "train")
            p.command("mouse", 100, 100)
            p.expect(state + "word", "")
            self.assertTrue(p.get("pause"))

            p.expect_pause_on_hover("train")
            p.command("set_property", "pause", False)
            p.point_at("arrives")
            p.expect(state + "word", "arrives")
            until(lambda: p.get("time-pos"), lambda t: t > 2.75)
            p.command("set_property", "pause", True)
            p.command("mouse", 100, 100)
            p.expect(state + "word", "")
            self.assertTrue(p.get("pause"))

    def test_hover_pause_includes_punctuation_but_excludes_empty_space_beside_a_short_line(self):
        sub = self.work / "punctuation.srt"
        sub.write_text("1\n00:00:01,000 --> 00:00:10,000\nA much longer first line\nHi!!!\n", encoding="utf-8")
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10") as p:
            p.command("sub-add", str(sub), "select")
            p.seek(3)
            p.key("Ctrl+i")
            p.key("Alt+i")
            rows = until(lambda: p.get("user-data/native-hover/geometry/line_rects"), lambda r: r and len(r) == 2)
            y = round((rows[1]["y0"] + rows[1]["y1"]) / 2)
            p.expect_pause_on_hover("Hi")
            frozen = p.get("time-pos")
            p.command("mouse", int(rows[1]["x1"] - 4), y)
            p.expect("user-data/native-hover/word", "")
            time.sleep(0.2)
            self.assertEqual(p.get("time-pos"), frozen)
            p.command("mouse", int(rows[0]["x0"] + 4), y)
            p.expect("pause", False)

    def test_hover_pause_ends_even_when_a_line_translation_is_pinned(self):
        with player(self.work, self.media,
                    f"--script-opts-append=native-subtitle-hover-curl_bin={self.work / 'missing-curl.exe'}") as p:
            p.seek(2.5)
            p.key("Alt+i")
            p.key("Ctrl+i")
            p.expect_pause_on_hover("train")
            p.key("F5")
            p.expect("user-data/native-hover/mode", "line")
            self.assertTrue(p.get("pause"))
            p.command("mouse", 100, 100)
            p.expect("pause", False)
            self.assertEqual(p.get("user-data/native-hover/mode"), "line")

    def test_hover_pause_releases_when_the_hover_is_interrupted(self):
        for action in (("keypress", "Ctrl+i"), ("keypress", "Alt+i"), ("keypress", "F1"),
                       ("set_property", "sub-visibility", False), ("set_property", "sid", 2),
                       ("set_property", "sub-pos", 40), ("seek", 3.5, "absolute+exact"),
                       ("keypress", "MOUSE_LEAVE")):
            with self.subTest(action=action), player(
                self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10"
            ) as p:
                p.seek(2.5)
                p.key("Ctrl+i")
                p.key("Alt+i")
                p.expect_pause_on_hover("train")
                p.command(*action)
                p.expect("pause", False)

    def test_hover_pause_switch_works_in_both_layouts_and_menus_without_enabling_translation(self):
        with player(self.work, self.media) as p:
            state = "user-data/native-hover/"
            p.expect(state + "pause_on_hover", False)
            for key, value in (("Alt+ш", True), ("Alt+Ш", False), ("Alt+I", True), ("Alt+i", False)):
                p.key(key)
                p.expect(state + "pause_on_hover", value)
            for key, menu, value in (("F8", "quick-help", True), ("F1", "menu", False)):
                p.key(key)
                p.menu(menu)
                for letter in "автопауз":
                    p.key(letter)
                p.key("ENTER")
                p.menu(None)
                p.expect(state + "pause_on_hover", value)
            self.assertFalse(p.get(state + "enabled"))
            self.assertTrue(p.get("pause"))

    def test_translation_keeps_subtitles_in_place_when_toggled_and_hovered(self):
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10") as p:
            p.seek(3)
            p.command("mouse", 480, 270)
            p.expect("sub-margin-y-offset", 0)
            p.key("Ctrl+i")
            state = "user-data/native-hover/"
            until(lambda: p.get(state + "geometry/words"), bool)
            time.sleep(0.2)
            self.assertEqual(p.get("sub-margin-y-offset"), 0)
            p.point_at("train")
            p.expect(state + "word", "train")
            time.sleep(0.25)
            self.assertEqual(p.get("sub-margin-y-offset"), 0)
            self.assertEqual(p.get(state + "word"), "train")
            p.key("Ctrl+i")
            p.expect(state + "enabled", False)
            self.assertEqual(p.get("sub-margin-y-offset"), 0)

    def test_prefetch_warms_unique_words_and_leaves_the_sentence_for_f5(self):
        if not args.online:
            self.skipTest("Use --online to prefetch synthetic words")
        example = self.work / "lookup.srt"
        example.write_text("1\n00:00:01,000 --> 00:00:10,000\ntrain train morning\n", encoding="utf-8")
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10",
                    "--script-opts-append=native-subtitle-hover-prefetch=yes") as p:
            state = "user-data/native-hover/"
            p.command("sub-add", str(example), "select")
            p.seek(3)
            p.expect("sub-text", "train train morning")
            self.assertEqual(p.get(state + "request_count"), 0)
            p.key("Ctrl+i")
            p.expect(state + "request_count", 2)
            until(lambda: p.get(state + "prefetch_pending"), lambda n: n == 0, 12)
            self.assertEqual(p.get(state + "word"), "")
            self.assertFalse(p.get(state + "translation"))
            for word, meaning in [("train", "поезд"), ("morning", "утро")]:
                p.point_at(word)
                p.expect(state + "word", word)
                self.assertIn(meaning, p.get(state + "translation").lower())
                self.assertEqual(p.get(state + "request_count"), 2)
            p.key("F5")
            p.expect(state + "mode", "line")
            until(lambda: p.get(state + "translation"), bool, 12)
            self.assertEqual(p.get(state + "request_count"), 3)

    def test_profile_prefetches_new_cues_without_selecting_words_under_a_parked_pointer(self):
        if not args.online:
            self.skipTest("Use --online to exercise the profile during playback")
        sub = self.work / "Changing lines.srt"
        sub.write_text("1\n00:00:01,000 --> 00:00:02,000\ntrain\n\n"
                       "2\n00:00:02,200 --> 00:00:18,000\ntrain station\n", encoding="utf-8")
        with player(self.work, self.media, profile_defaults=True) as p:
            state = "user-data/native-hover/"
            p.command("sub-add", str(sub), "select")
            p.seek(1.5)
            p.expect("sub-text", "train")
            self.assertFalse(p.get(state + "enabled"))
            self.assertEqual(p.get(state + "request_count"), 0)
            p.key("Ctrl+i")
            p.expect(state + "request_count", 1)
            until(lambda: p.get(state + "prefetch_pending"), lambda n: n == 0, 10)
            p.point_at("train")
            p.expect(state + "word", "train")
            p.command("set_property", "pause", False)
            p.expect("sub-text", "train station")
            p.expect(state + "request_count", 2)
            until(lambda: p.get(state + "prefetch_pending"), lambda n: n == 0, 10)
            self.assertFalse(p.get("pause"))
            self.assertEqual(p.get(state + "word"), "")
            self.assertFalse(p.get(state + "translation"))
            p.point_at("station")
            p.expect(state + "word", "station")
            self.assertTrue(p.get(state + "translation"))
            self.assertEqual(p.get(state + "request_count"), 2)

    def test_hover_joins_a_pending_word_instead_of_waiting_or_requesting_it_twice(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        example = self.work / "joining.srt"
        example.write_text("1\n00:00:01,000 --> 00:00:10,000\ntrain train\n", encoding="utf-8")
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10",
                    "--script-opts-append=native-subtitle-hover-prefetch=yes") as p:
            state = "user-data/native-hover/"
            p.command("sub-add", str(example), "select")
            p.seek(3)
            p.key("Ctrl+i")
            p.expect(state + "request_count", 1)
            p.point_at("train")
            p.expect(state + "word", "train")
            self.assertNotEqual(p.get(state + "status"), "waiting")
            text = until(lambda: p.get(state + "translation"), bool, 10)
            self.assertIn("поезд", text.lower())
            self.assertEqual(p.get(state + "request_count"), 1)

    def test_prefetch_stops_when_subtitles_disappear_or_lookup_is_disabled(self):
        if not args.online:
            self.skipTest("Use --online to start and cancel synthetic word requests")
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-prefetch=yes") as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("Ctrl+i")
            until(lambda: p.get(state + "prefetch_pending"), lambda n: n and n > 2)
            p.command("set_property", "sub-visibility", False)
            until(lambda: p.get(state + "geometry/words"), lambda w: not w)
            self.assertEqual(p.get(state + "prefetch_pending"), 0)
            before = p.get(state + "request_count")
            p.command("set_property", "sub-visibility", True)
            until(lambda: p.get(state + "request_count"), lambda n: n > before)
            p.key("Ctrl+i")
            p.expect(state + "enabled", False)
            self.assertEqual(p.get(state + "prefetch_pending"), 0)
            count = p.get(state + "request_count")
            time.sleep(0.8)
            self.assertEqual(p.get(state + "request_count"), count)
            self.assertFalse(p.get(state + "translation"))

    def test_failed_prefetch_backs_off_quietly_and_still_allows_a_manual_retry(self):
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-prefetch=yes",
                    "--script-opts-append=native-subtitle-hover-prefetch_concurrency=1",
                    f"--script-opts-append=native-subtitle-hover-curl_bin={self.work / 'missing-curl.exe'}") as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("Ctrl+i")
            until(lambda: p.get(state + "request_count"), bool)
            p.expect(state + "prefetch_pending", 0)
            count = p.get(state + "request_count")
            self.assertEqual(count, 1)
            self.assertEqual(p.get(state + "status"), "ready")
            self.assertFalse(p.get(state + "geometry/tooltip_rect"))
            p.seek(6.3)
            p.expect("sub-text", "The train arrives in the morning.")
            p.point_at("train")
            p.expect(state + "status", "unavailable")
            self.assertEqual(p.get(state + "request_count"), count + 1)

    def test_bottom_panel_and_seek_preview_leave_the_subtitle_margin_unchanged(self):
        self.observe_ui()
        with player(self.work, self.media) as p:
            p.seek(3)
            p.command("mouse", 480, 270)
            p.expect("sub-margin-y-offset", 0)
            p.command("mouse", 480, 538)
            until(lambda: self.read_ui(p)[1], lambda labels: any(t in ("24", "25") for *_, t in labels))
            self.assertEqual(p.get("sub-margin-y-offset"), 0)
            p.command("mouse", 480, 270)
            p.key("TAB")
            labels = until(lambda: self.read_ui(p)[1], lambda items: any(t == "play_arrow" for *_, t in items))
            self.assertEqual(p.get("sub-margin-y-offset"), 0)
            x, y = next((x, y) for x, y, _, t in labels if t == "play_arrow")
            p.command("mouse", round(x), round(y))
            labels = until(lambda: self.read_ui(p)[1], lambda items: any(t == "Продолжить" for *_, t in items))
            _, y, size, _ = next(item for item in labels if item[3] == "Продолжить")
            caption_top = 540 - (p.get("sub-margin-y") + p.get("sub-font-size")) * 540 / 720
            self.assertLess(y + size * 0.7, caption_top)

    def test_opensubtitles_is_available_in_the_track_menu_and_by_shortcut(self):
        self.observe_ui()
        with player(self.work, self.media) as p:
            p.seek(3)
            p.key("F4")
            p.menu("sub")
            until(lambda: self.read_ui(p)[1], lambda labels: any("OpenSubtitles" in t for *_, t in labels))
            p.key("ESC")
            p.menu(None)
            p.key("Ctrl+F4")
            p.menu("download-subtitles")
            until(lambda: self.read_ui(p)[1], lambda labels: any("WithOpenSubtitles" in t for *_, t in labels))
            p.key("ESC")
            p.menu(None)
            self.assertTrue(p.get("pause"))
            self.assertEqual(p.get("sid"), 1)

    def test_opensubtitles_search_finds_tracks_without_downloading_on_open(self):
        provider = args.tools / "uosc"
        if not args.online or not (provider / "ziggy-windows.exe").is_file():
            self.skipTest("Use --online with the OpenSubtitles helper installed")
        self.observe_ui()
        dest = self.config / "tools/uosc"
        dest.mkdir()
        self.addCleanup(dest.rmdir)
        for name in ("main.lua", "ziggy-windows.exe"):
            shutil.copyfile(provider / name, dest / name)
            self.addCleanup((dest / name).unlink)
        clip = self.work / "Sintel.1080p.WEB-DL.x264.mkv"
        shutil.copyfile(self.media, clip)
        with player(self.work, clip) as p:
            p.seek(3)
            p.key("F4")
            p.menu("sub")
            p.key("UP")
            p.key("ENTER")
            p.menu("download-subtitles")
            until(lambda: self.read_ui(p)[1],
                  lambda labels: any(t in ("EN", "RU") for *_, t in labels), 15)
            self.assertEqual(p.get("sid"), 1)
            self.assertTrue(p.get("pause"))
            self.assertEqual(len([t for t in p.get("track-list") if t["type"] == "sub"]), 2)
            p.key("ESC")
            p.menu(None)

    def test_prefetch_skips_numeric_captions(self):
        example = self.work / "numbers.srt"
        example.write_text("1\n00:00:01,000 --> 00:00:10,000\n123 456 789\n", encoding="utf-8")
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-prefetch=yes",
                    f"--script-opts-append=native-subtitle-hover-curl_bin={self.work / 'missing-curl.exe'}") as p:
            state = "user-data/native-hover/"
            p.command("sub-add", str(example), "select")
            p.seek(3)
            p.key("Ctrl+i")
            until(lambda: p.get(state + "geometry/words"), bool)
            time.sleep(0.2)
            self.assertEqual(p.get(state + "request_count"), 0)
            self.assertFalse(p.get(state + "word"))

    def test_hover_does_not_follow_new_cues_under_a_parked_pointer(self):
        with player(self.work, self.media) as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("Ctrl+i")
            p.point_at("train")
            p.expect(state + "word", "train")
            p.seek(4.7)
            p.expect(state + "word", "")
            p.seek(6.3)
            until(lambda: p.get(state + "geometry/words"), bool)
            time.sleep(0.3)
            self.assertEqual(p.get(state + "word"), "")
            self.assertEqual(p.get(state + "request_count"), 0)

    def test_line_translation_respects_visibility_and_reports_an_offline_error(self):
        missing = self.work / "missing-curl.exe"
        with player(self.work, self.media,
                    f"--script-opts-append=native-subtitle-hover-curl_bin={missing}") as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("F5")
            p.command("set_property", "sub-visibility", False)
            p.key("Ctrl+i")
            p.expect(state + "enabled", True)
            p.key("F5")
            time.sleep(0.2)
            self.assertEqual(p.get(state + "request_count"), 0)
            p.command("set_property", "sub-visibility", True)
            until(lambda: p.get(state + "geometry/words"), bool)
            p.key("F5")
            p.expect(state + "status", "unavailable")
            self.assertTrue(p.get(state + "geometry/tooltip_rect"))
            self.assertEqual(p.get(state + "translation"), "")
            p.key("Ctrl+i")
            p.expect(state + "status", "disabled")
            self.assertFalse(p.get(state + "geometry/tooltip_rect"))

    def test_translate_one_visible_cue_on_request_and_reuse_its_translation(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic subtitle")
        with player(self.work, self.media) as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("Ctrl+i")
            until(lambda: p.get(state + "geometry/words"), bool)
            for _ in range(2):
                p.key("F5")
                p.expect(state + "mode", "line")
                text = until(lambda: p.get(state + "translation"), bool, 12)
                self.assertIn("поезд", text.lower())
                self.assertEqual(p.get(state + "source"), "The train arrives in the morning.")
                self.assertEqual(p.get(state + "request_count"), 1)
                p.key("F5")
                p.expect(state + "translation", "")
            p.key("F5")
            p.expect(state + "translation", text)
            p.seek(6.3)  # Same sentence at a different time is a new cue.
            p.expect(state + "translation", "")
            self.assertTrue(p.get("pause"))

    def test_find_a_saved_translation_after_reopening_without_network_lookups(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        clip = self.work / "Словарь.mkv"
        shutil.copyfile(self.media, clip)
        state = "user-data/native-hover/"
        with player(self.work, clip) as p:
            p.seek(0.5)
            p.key("F6")
            p.seek(3)
            p.key("F6")  # Enrich an existing bookmark at this time.
            p.key("Ctrl+i")
            p.point_at("train")
            text = until(lambda: p.get(state + "translation"), bool, 12)
            self.assertRegex(text, "[а-яА-Я]")
            p.key("F6")
            p.key("F6")
            p.key("F7")
            p.menu("bookmarks")
        self.observe_ui()
        with player(self.work, clip, "--geometry=360x203+8000+8000") as p:
            p.seek(22)
            p.key("F7")
            p.menu("bookmarks")
            for letter in text.split()[0][:5].upper():
                p.key(letter)
            # The translation must fit below the list even in a small window.
            until(lambda: self.read_ui(p)[0]["ass"], lambda ass: text.split()[0] in ass)
            p.key("ENTER")
            p.at(2.2)
            self.assertEqual(p.get(state + "request_count"), 0)
            p.key("F7")
            p.menu("bookmarks")
            p.key("DOWN")
            p.key("DEL")
            p.key("ENTER")
            p.at(0.5)

    def test_bookmark_from_both_menus_keeps_the_selected_translation(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        for key, menu, search in [("F1", "menu", "закладку"), ("F8", "quick-help", "переводом")]:
            clip = self.work / f"Закладка {key}.mkv"
            shutil.copyfile(self.media, clip)
            with self.subTest(menu=menu), player(self.work, clip) as p:
                p.seek(3)
                p.key("Ctrl+i")
                p.point_at("train")
                text = until(lambda: p.get("user-data/native-hover/translation"), bool, 12)
                p.key(key)
                p.menu(menu)
                for letter in search:
                    p.key(letter)
                p.key("ENTER")
                p.menu(None)
                p.seek(14)
                p.key("F7")
                p.menu("bookmarks")
                for letter in text.split()[0][:5]:
                    p.key(letter)
                p.key("ENTER")
                p.at(2.2)
                self.assertTrue(p.get("pause"))

    def test_word_hover_and_translation_cache(self):
        with player(self.work, self.media) as p:
            p.seek(3)
            p.expect("sub-text", "The train arrives in the morning.")
            p.key("Ctrl+ш")
            state = "user-data/native-hover/"
            until(lambda: p.get(state + "geometry/words"), bool)
            self.assertEqual(p.get(state + "request_count"), 0)
            if args.online:
                for _ in range(2):
                    p.point_at("train")
                    text = until(lambda: p.get(state + "translation"), bool, 12)
                    self.assertRegex(text, "[а-яА-Я]")
                    self.assertEqual(p.get(state + "request_count"), 1)
                    p.command("mouse", 100, 100)
                    p.expect(state + "word", "")
                self.assertTrue(p.get("pause"))
                p.command("set_property", "pause", False)
                p.point_at("train")
                p.expect(state + "translation", text)
                until(lambda: p.get("time-pos"), lambda pos: pos > 3.25)
                self.assertFalse(p.get("pause"))
            p.key("Ctrl+i")
            p.expect(state + "enabled", False)

    def test_menu_keeps_the_chosen_word_only_for_this_cue(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        with player(self.work, self.media) as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("Ctrl+i")
            p.point_at("train")
            text = until(lambda: p.get(state + "translation"), bool, 12)
            p.key("MBTN_RIGHT")
            p.menu("menu")
            until(lambda: p.get(state + "geometry/tooltip_rect"), lambda rect: not rect)
            p.command("mouse", 40, 50)
            self.assertEqual(p.get(state + "translation"), text)
            p.key("ESC")
            p.menu(None)
            until(lambda: p.get(state + "geometry/tooltip_rect"), bool)
            self.assertEqual(p.get(state + "word"), "train")
            self.assertEqual(p.get(state + "request_count"), 1)
            p.key("F1")
            p.menu("menu")
            p.seek(6.3)
            p.expect(state + "translation", "")
            p.key("ESC")
            p.menu(None)
            self.assertFalse(p.get(state + "geometry/tooltip_rect"))
            self.assertTrue(p.get("pause"))

    def test_keyboard_word_navigation_cancel_and_hidden_subtitles(self):
        # Debounce long enough to test the selection without sending anything.
        with player(self.work, self.media, "--script-opts-append=native-subtitle-hover-debounce=10") as p:
            state = "user-data/native-hover/"
            p.seek(3)
            p.key("Ctrl+i")
            p.expect(state + "enabled", True)
            for key, word in [("Ctrl+F5", "The"), ("Ctrl+F5", "train"),
                              ("Ctrl+Shift+F5", "The"), ("Ctrl+Shift+F5", "morning")]:
                p.key(key)
                p.expect(state + "word", word)
                self.assertTrue(p.get(state + "highlight_rect"))
            p.command("set_property", "sub-scale", 1.4)
            until(lambda: p.get(state + "geometry/font_size"), lambda size: size > 31)
            self.assertEqual(p.get(state + "word"), "morning")
            p.key("F1")
            p.menu("menu")
            for letter in "предыдущее":
                p.key(letter)
            p.key("ENTER")
            p.menu(None)
            p.expect(state + "word", "the")
            p.key("ESC")
            p.expect(state + "status", "ready")
            self.assertFalse(p.get(state + "highlight_rect"))
            p.key("v")
            p.expect("sub-visibility", False)
            p.key("Ctrl+F5")
            time.sleep(0.2)
            self.assertEqual(p.get(state + "word"), "")
            self.assertEqual(p.get(state + "request_count"), 0)
            self.assertTrue(p.get("pause"))

    def test_long_translation_stays_between_title_and_subtitles_when_controls_appear(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic cue")
        sub = self.work / "Длинная реплика.srt"
        sub.write_text("1\n00:00:01,000 --> 00:00:10,000\n"
                       "The last train leaves the station at midnight.\n"
                       "Do you remember where we bought the tickets?\n", encoding="utf-8")
        for size in ("480x270", "360x203"):
            with self.subTest(size=size), player(self.work, self.media, f"--geometry={size}+8000+8000",
                                                "--sub-scale=1.4") as p:
                state = "user-data/native-hover/"
                p.command("sub-add", str(sub), "select")
                p.seek(3)
                p.key("Ctrl+i")
                until(lambda: p.get(state + "geometry/words"), bool)
                p.key("F5")
                until(lambda: p.get(state + "translation"), bool, 12)
                p.key("TAB")
                top = until(lambda: p.get("user-data/osc/margins/t"), lambda m: m and m > 0)
                height = p.get("osd-dimensions")["h"]
                rect = until(lambda: p.get(state + "geometry/tooltip_rect"),
                             lambda r: r and r["y0"] >= height * top and
                             r["y1"] < p.get(state + "geometry/caption_rect/y0"))
                self.assertGreater(rect["y1"] - rect["y0"], 38)
                self.assertGreater(rect["x0"], 0)
                self.assertLess(rect["x1"], p.get("osd-dimensions")["w"])
                self.assertEqual(p.get(state + "request_count"), 1)

    def test_same_cached_word_uses_local_english_context(self):
        if not args.online:
            self.skipTest("Use --online to translate a synthetic word")
        sub = self.work / "Глагол и существительное.srt"
        sub.write_text("1\n00:00:01,000 --> 00:00:10,000\nWe train. The train arrives.\n", encoding="utf-8")
        with player(self.work, self.media) as p:
            state = "user-data/native-hover/"
            p.command("sub-add", str(sub), "select")
            p.seek(3)
            p.key("Ctrl+i")
            words = until(lambda: p.get(state + "geometry/words"), bool)
            choices = [w for w in words if w["lookup"] == "train"]
            self.assertEqual(len(choices), 2)
            for choice, meaning in zip(choices, ("тренир", "поезд")):
                box = choice["rect"]
                p.command("mouse", round((box["x0"] + box["x1"]) / 2), round((box["y0"] + box["y1"]) / 2))
                p.expect(state + "first", choice["first"])
                text = until(lambda: p.get(state + "translation"), bool, 12)
                self.assertIn(meaning, text.lower().split(" · ")[0])
            self.assertEqual(p.get(state + "request_count"), 1)

    def test_alignment_creates_a_new_selected_track_and_keeps_originals(self):
        output = self.config / "retimed-subtitles"
        with player(self.work, self.media) as p:
            saved = {}
            for mode, steps in (("manual", 2), ("reference", 1), ("audio", 0)):
                with self.subTest(mode=mode):
                    p.command("set_property", "sid", 1)
                    p.expect("sid", 1)
                    if mode == "manual":
                        p.command("set_property", "sub-delay", 0.75)
                    p.key("Ctrl+F6")
                    p.menu("autosubsync")
                    for _ in range(steps):
                        p.key("DOWN")
                    p.key("ENTER")
                    if mode == "reference":
                        # The reference list replaces the main menu with the same type.
                        time.sleep(0.3)
                        p.menu("autosubsync")
                        p.key("ENTER")
                    track = until(lambda: p.get("current-tracks/sub"),
                                  lambda t: t and t.get("external"), 45)
                    result = Path(track["external-filename"])
                    self.assertEqual(result.parent, output)
                    self.assertNotIn(result, saved)
                    saved[result] = result.read_bytes()
                    lines = result.read_text(encoding="utf-8-sig").splitlines()
                    self.assertEqual(lines.count("The train arrives in the morning."), 12)
                    start = float(lines[1].split()[0].split(":")[-1].replace(",", "."))
                    if mode == "manual":
                        self.assertAlmostEqual(start, 2.95, places=2)
                    else:
                        self.assertAlmostEqual(start, 1.0, delta=0.45)
                    p.expect("sub-delay", 0)
                    for path, original in saved.items():
                        self.assertEqual(path.read_bytes(), original)
                    ids = [t["id"] for t in p.get("track-list") if t["type"] == "sub"]
                    self.assertEqual(ids[:2], [1, 2])
                    self.assertEqual(len(ids), 2 + len(saved))
        until(lambda: list((self.config / "tools").glob("mpv-sync-*")), lambda dirs: not dirs, 10)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("mpv", type=Path)
    cli.add_argument("--tools", type=Path, default=Path(os.environ["APPDATA"]) / "mpv/tools")
    cli.add_argument("--online", action="store_true",
                     help="Translate synthetic subtitles via Google and search OpenSubtitles if installed")
    args, remaining = cli.parse_known_args()
    unittest.main(argv=[__file__, *remaining], verbosity=2)
