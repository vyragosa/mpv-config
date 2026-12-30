# mpv for Windows

A lightweight profile for [mpv](https://mpv.io/installation/) with **Russian menus**,
subtitle translation on hover, searchable bookmarks and Anki flashcards.

[Install the profile](#installation-and-restore) · [Controls](#controls) · [Subtitle translation](#subtitle-translation) · [Anki](#anki-flashcards) · [Updates](#automatic-updates)

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/player.jpg">
    <img src="docs/seek.gif" width="800" alt="mpv shows the playback controls, previews a lakeside scene on the timeline and returns to the train with Ctrl+Z.">
  </picture>
</p>

Hover to preview a scene. Click to seek, then press **Ctrl+Z** to go back. [Player screenshot](docs/player.jpg)

## Standalone plugins

If you already have an mpv configuration, you can install these plugins individually.
The full profile includes translation and bookmarks. Pass `-PlayerDir` during
installation to enable player updates.

| Plugin | What it does | Download |
|---|---|---|
| [Native Subtitle Hover](https://github.com/vyragosa/mpv-native-subtitle-hover) | Translate a word on hover or a line with F5. Requires text subtitles and curl. | [ZIP](https://github.com/vyragosa/mpv-native-subtitle-hover/releases/latest/download/mpv-native-subtitle-hover.zip) |
| [uosc Bookmarks](https://github.com/vyragosa/mpv-uosc-bookmarks) | Save moments, lines and translations with F6. Search with F7. The standalone plugin requires uosc 5.13.0. | [ZIP](https://github.com/vyragosa/mpv-uosc-bookmarks/releases/latest/download/mpv-uosc-bookmarks.zip) |
| [Update on Exit](https://github.com/vyragosa/mpv-update-on-exit) | Check for mpv and FFmpeg updates once a week when you exit the player on Windows x64. | [ZIP](https://github.com/vyragosa/mpv-update-on-exit/releases/latest/download/mpv-update-on-exit.zip) |

The original code in these three plugins uses the MIT license. Changes to uosc
retain the [LGPL 2.1](licenses/uosc-LGPL-2.1.txt). See [upstream software and licenses](UPSTREAM.md).

## Controls

Open a video in File Explorer. Move the pointer to the bottom edge for the
timeline and playback controls. **Right-click** or press **F1**, then type
to find a section or command.

| Key or gesture | Action |
|---|---|
| Space or a click on the video | Pause or resume. |
| Hold Space or the left mouse button for 0.5 s | Play at 2× until you release it, then return to your previous speed. |
| Double-click, F11 or F | Toggle full screen. |
| Tab | Pin or hide the controls. |
| Ctrl+O / Ctrl+V | Browse files or open a file or direct URL from the clipboard. |
| Ctrl+P | Show the playlist or current folder. In the file browser, Shift+Enter adds a file to the queue. |
| Mouse side buttons or `<` / `>` | Open the previous or next file. |
| F2 / F3 / F4 | Choose a chapter, audio track or subtitle track. |
| Ctrl+I | Toggle word translation. |
| Alt+I | Toggle pause on hover while translating. Off by default. |
| F5 | Translate the current line when translation is enabled. Press again to dismiss. |
| Ctrl+F5 / Ctrl+Shift+F5 | Select the next or previous word when translation is enabled. |
| Esc | Dismiss the translation. |
| F6 | Save a timestamp, subtitle or visible translation. |
| F7 | Open bookmarks for the current file. Enter jumps to a bookmark and Delete removes it. |
| F9 / Ctrl+F9 | Send the visible translation to Anki or open the mpv deck. |
| ← / → | Seek by 5 seconds. Hold Shift for a jump of about 30 seconds. |
| Ctrl+Z / Ctrl+Y | Undo or redo a seek. Ctrl+Alt+Z toggles between the two. |
| Wheel over the video | Adjust volume. Middle-click or press M to mute. |
| Hover or scroll over the timeline | Preview a position or seek. |
| `[` / `]` | Change playback speed. Backspace resets it to 1×. |
| L | Mark the start and end of a loop, then press again to clear it. |
| S / Shift+S | Save a screenshot with or without subtitles. |
| Ctrl+E / Ctrl+C | Show the file in File Explorer or copy its path. |
| F8 | Show shortcut help. The last item opens all mpv commands. |

[input.conf](input.conf) also maps common shortcuts to the Russian keyboard layout.
Previous and next follow the playlist when one is open. Otherwise they move
between files of the same type in the current folder. Nearby files only play
when you choose them.

In a narrow window, the play button stays available as secondary controls
move out of view. Use **F1** to reach those commands. Drag or scroll over
the speed value to adjust it. Right-click the value to reset it.

The seek time sits directly under the thumbnail. Both move up to avoid covering
subtitles or a translation. If there is too little room for the thumbnail, you
can still see the time. The preview omits timestamps used as chapter names.
Press **F2** for the full chapter list.

## Subtitle translation

Press **Ctrl+I** and hover over a word for 180 ms. A **⋯** appears if the
request takes a moment. The translation and alternate meanings appear above
the subtitles. Press **F8** for shortcuts. If the subtitle changes under a
stationary pointer, the script waits for you to move it again.

- **Alt+I** toggles pause on hover for this session. With translation enabled,
  point at a subtitle to pause and move off it to resume. A manual pause stays
  in effect. If you resume with Space, the script waits until you leave and
  return. To enable this by default, set `pause_on_hover=yes` in the
  [settings file](script-opts/native-subtitle-hover.conf).
- **Ctrl+F5** and **Ctrl+Shift+F5** let you move between words without a mouse.
  **Esc** dismisses the translation. Opening a menu hides the tooltip and keeps
  the selection until the subtitle line or track changes.
- **F5** translates the visible line. Moving the pointer leaves the full-line
  translation in place. Press F5 again to hide it, or wait for the next line.
  If a request fails, F5 retries it.
- **F6** saves the visible translation. A bookmark can hold several words and
  a full-line translation. Select a line in **F7** to see its translations
  below the list. Search works offline across restarts and ignores case in
  both Russian and English.
- **Ctrl+I** turns translation off and cancels the current request. Translation
  starts off each time you launch mpv. The [settings file](script-opts/native-subtitle-hover.conf)
  controls the target language, delay and highlight color. Set `show_shortcuts=yes`
  to show shortcuts beside translations.

The script uses the system `curl.exe` to contact Google Translate. Selecting a
word sends just that word. The script uses the preceding English word locally
to rank dictionary results. For example, after *the* it favors a noun over a
verb. Only F5 or the equivalent command in the subtitles menu sends the entire
line. Up to 512 results stay in memory for the current session.

Translation requires text subtitles. Highlights can be offset with heavily
styled ASS subtitles. PGS and VobSub are image formats and do not provide text.

## Anki flashcards

**Ctrl+F9** opens the `mpv` deck. If Anki is closed, mpv tries to launch it
from the default Windows user installation. Select the Anki profile you want.

1. Enable translation with **Ctrl+I**. Pause with Space or use **Alt+I** to pause on hover.
2. Hover over a word, select it with **Ctrl+F5** or press **F5** for the full line.
3. Once the translation appears, press **F9** once. You can keep watching.

<p align="center">
  <img src="docs/anki.jpg" width="600" alt="Back of an Anki card for dawn, with the word highlighted in the sentence, an audio button, the Russian translation, the frame and the timestamp 00:00:46.">
</p>

A word card shows the word and highlights its occurrence in the sentence.
A sentence card shows the original line once. Audio plays on the front.
The back includes the translation, a still frame, the file name without its
path and the timestamp. Export respects the selected tracks, subtitle delay
and audio delay. Missing tracks are skipped. Streams produce text and time
only. Lines longer than one minute export without audio.

If Anki is closed, F9 leaves the translation visible. Open the deck with Ctrl+F9
and press F9 again while the line is still visible. There is no background
queue. **F6** saves a local bookmark even when Anki is unavailable. The first
field, `Expression`, identifies duplicates within the deck.

### Set up Anki on another computer

1. Install [Anki Desktop](https://apps.ankiweb.net/) and
   [AnkiConnect](https://ankiweb.net/shared/info/2055492159) using add-on code
   `2055492159`. Restart Anki. The profile archive excludes the app, add-on and
   your personal collection.
2. Press **Ctrl+F9** in mpv. The first connection creates the `mpv` deck and
   its [subtitle note type](scripts/mpvacious/config/card.lua) in the active Anki
   profile. The exporter keeps custom templates and warns you if the fields
   are incompatible.
3. Change the deck, port or audio padding in [mpvacious.conf](script-opts/mpvacious.conf).
   The default endpoint is `127.0.0.1:8765`. If AnkiConnect requires an API
   key, set `ANKICONNECT_API_KEY` in your environment. Keep the key out of Git.

The profile loads [mpvacious](https://github.com/Ajatt-Tools/mpvacious) export
modules on demand. Ordinary playback never starts or polls Anki. Local video
export uses FFmpeg in `tools` or mpv itself.

## Bookmarks

Press **F6** during dialogue to save the subtitle and its start time, including
any subtitle delay. In a gap, with hidden subtitles or without text subtitles,
F6 saves the playback position. Repeating the action at the same position
keeps a single bookmark.

Hover over a teal marker on the timeline to preview the scene. Click it to
seek to the exact position. At the ends of the timeline, markers shrink to
short ticks to keep the times readable.

Press **F7** and type to search saved lines and translations, even offline.
Use **Enter** to jump without changing the pause state. To remove a bookmark,
click the trash icon or press **Delete** (**Shift+Delete** while searching).

Bookmarks are tied to local file paths. `%APPDATA%\mpv\bookmarks.json` stores
paths, times, saved text and translations. Export and Git exclude this private
file. Back it up separately when moving to another computer.

## Subtitle tracks and timing

- **Ctrl+R** replays the current line with subtitle delay applied. Between lines,
  mpv tries to find the previous one. With subtitles disabled, the pause state
  stays unchanged.
- **Z / X** shift subtitles by 0.1 seconds. **Ctrl+F6** can sync against the
  selected audio track, align with another subtitle track or save a manual
  delay. The script supports SRT and ASS. It writes a separate file in
  `retimed-subtitles` and selects it. Repeated saves add a number to the file
  name. The original track stays available.
- The profile prefers English, then Russian. Edit `alang` and `slang` in
  [mpv.conf](mpv.conf) to change the order. mpv looks for matching files
  such as `Film.ru.srt` alongside `Film.mkv` and in `Subs` and `Subtitles`.

## What runs during playback

[uosc](https://github.com/tomasklaen/uosc) provides the interface and navigation.
[thumbfast](https://github.com/po5/thumbfast) starts a second mpv process the
first time you hover over the timeline of a local video. It exits after 15
seconds of inactivity. Thumbnails are disabled for audio and network streams.
The scripts, fonts and configuration take about 1 MiB. Playback needs no server,
startup service or Python installation.

mpv selects a [hardware decoder](https://mpv.io/manual/stable/#options-hwdec)
automatically. On exit it remembers the playback position, tracks and delays.
Speed and volume reset for the next session. PNG screenshots go into
`screenshots` in the configuration directory.

## Installation and restore

Tested on Windows with mpv 0.42 and PowerShell 7. Install mpv separately,
extract this repository and open PowerShell in the extracted folder.
To install just the profile, run the following command.

```powershell
.\install.ps1
```

To include subtitle sync and player updates, supply the path to your existing
x86_64 mpv installation.

```powershell
.\install.ps1 -WithSubtitleSync -PlayerDir D:\utils\mpv
```

Either switch works on its own. `-WithSubtitleSync` downloads FFmpeg and
ffsubsync, verifies SHA-256 checksums for the archives and executables, and
installs them in `tools` (about 129 MiB). FFmpeg also helps create Anki cards.
`-PlayerDir` enables player updates and backs up the existing `updater.bat`.
File associations stay unchanged.

The installer copies the snapshot to `%APPDATA%\mpv`. It backs up replaced
files in `.sync-backups` next to the installer and leaves unrelated files alone.
Restart mpv to load the settings. If a `portable_config` folder exists next to
`mpv.exe`, pass it with `-ConfigDir`. Check for duplicate script copies in
the player folder. See [mpv's Windows search paths](https://mpv.io/manual/stable/#files-on-windows).

## Automatic updates

After a normal launch, mpv checks for updates on the first exit once seven
days have passed. The updater makes no network requests during playback.
If another mpv window is open, replacement is deferred. The updater requires
no service or scheduled task. It updates mpv and its FFmpeg binary in `tools`
and preserves scripts, bookmarks and ffsubsync.

- In the **More** menu, select the command to check for updates on exit.
  Select it again to cancel the extra check.
- To run a check manually, close mpv and launch `updater.bat` next to `mpv.exe`.
- In `settings.xml` beside the player, configure the interval (`weekly` or `daily`),
  architecture (`x86_64`), archive cleanup (`autodelete`) and FFmpeg updates
  (`getffmpeg`). `.mpv-update-status` records the next check as a Unix timestamp
  and the last result. Failed downloads can be retried after one day.
- To disable automatic checks, rename `update-mpv.ps1` beside `mpv.exe` or
  remove `scripts/player-update.lua` from the profile. Use manual checks when
  running mpv with an explicit `--config-dir`.

Updates come from [shinchiro's releases](https://github.com/shinchiro/mpv-winbuild-cmake/releases).
The updater checks the SHA-256 of each archive and skips older builds.

## Export and testing

Edit the active configuration in `%APPDATA%\mpv`. Export requires Python 3.9+
and excludes tools, caches, playback history, screenshots and generated subtitles.
Use `--source` to specify another folder. The exporter saves previous versions
in `.sync-backups`.

```powershell
python .\sync_config.py --list
python .\sync_config.py
python .\sync_config.py --check
python .\tests\smoke.py D:\utils\mpv\mpv.exe
python .\tests\playback.py D:\utils\mpv\mpv.exe --online
python .\tests\anki_integration.py D:\utils\mpv\mpv.exe --online
git diff --stat
```

- `smoke.py` loads the profile offline without opening a window.
- `playback.py` creates a temporary MKV with speech and subtitles. It exercises
  controls, small windows, menu search, thumbnails, replay, seek undo, bookmarks
  and all three sync methods. It requires a local Windows speech voice, FFmpeg
  and ffsubsync in `tools`. Use `--tools` for another location. The offline
  checks cover word positions, pause on hover, manual playback controls and
  an unavailable translation service.
  `--online` adds Google translation requests for test words and a sentence,
  cache checks and searches by saved translation.
- `anki_integration.py` launches Anki Desktop with a copy of AnkiConnect in
  a separate temporary directory. It checks the collection path and isolated
  port before sending commands. With `--online` it tests word and sentence
  cards, repeated-word highlighting, translations, stills, audio, track changes,
  duplicate protection and unavailable Anki. Use `--anki`, `--addon` or `--tools`
  for custom paths.

These tests disable audio output and leave your playback history, personal Anki
cards and Anki settings alone.

[Sources and local changes](UPSTREAM.md) · [Component choices and measurements](RESEARCH.md)
