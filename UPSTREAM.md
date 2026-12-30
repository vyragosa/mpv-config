# Sources and local changes

The original profile was tested on December 28, 2026 with standalone mpv
`v0.42.0-269-gafd386480` for Windows x64. Install [mpv](https://mpv.io/installation/)
separately. When updating components, preserve the changes listed below and
check the exported snapshot with `sync_config.py --check`.

## Player updates

The reference build is [shinchiro's December 10, 2026 release](https://github.com/shinchiro/mpv-winbuild-cmake/releases/tag/20261210).
The SHA-256 of `mpv-x86_64-20261210-git-afd386480c.7z` is
`f91b579ecbbf620c7dcd4de100e5a79589fb5ea224e9d2e95c78c792d5eea63a`.

[player-update.lua](scripts/player-update.lua) checks the update schedule on exit.
The installer switch `-PlayerDir` adds the [update script](windows/update-mpv.ps1),
[manual launcher](windows/updater.bat) and [initial settings](windows/settings.xml).
The installer keeps an existing settings file. The updater checks archives
against published release hashes and replaces only the player files, documentation
and optional FFmpeg binary.

## uosc

Based on [uosc 5.13.0](https://github.com/tomasklaen/uosc/releases/tag/5.13.0)
under the [LGPL 2.1](licenses/uosc-LGPL-2.1.txt).
The SHA-256 of `uosc.zip` is
`4be9da3289285300fa374496c3f1bfd7bb20ac08e890d25bd5a06b28eebe4882`.

The profile includes the Lua modules, Russian dictionary and two fonts from
the release. It extends the Russian labels and uses the mpv 0.42 clipboard.
The snapshot omits binaries, the uosc self-updater and commands that delete
media files.

- `main.lua` builds the menu from `input.conf` and adds shortcut help on F8.
  The controller redraw rate is capped at 60 Hz on high-refresh displays.
- The local [bookmarks module](scripts/uosc/lib/bookmarks.lua) saves times,
  subtitle text and translations. `main.lua` binds F6 and F7. `elements/Timeline.lua`
  adds clickable markers and previews. `elements/Menu.lua` previews saved
  translations. `lib/fzy.lua` adds case-insensitive Russian search for
  commands and bookmarks.
- The December 2026 interface changes keep play and pause available in narrow
  windows, shorten long labels, use complete menu rows and move actions inside
  the menu when space is tight. The controls fit around the subtitle area
  without changing mpv's subtitle position. Timeline previews and button labels
  avoid translations and subtitles. Markers near the time labels use a small tick.
- The [OpenSubtitles module](scripts/uosc/lib/opensubtitles.lua) adapts the
  [uosc downloader](https://github.com/tomasklaen/uosc/blob/5.13.0/src/uosc/lib/menus.lua)
  for Ctrl+F4 and the subtitle track menu. It searches by title, caches selected
  tracks by file ID and reuses a loaded track on repeated selection.
  `install.ps1 -WithOpenSubtitles` extracts `ziggy-windows.exe` and the
  original `main.lua` from the verified uosc release into `tools/uosc`. The
  module reads the provider settings from that file without executing it.
  Both files and downloaded subtitles stay outside the exported snapshot.

## thumbfast

The unmodified Lua file comes from [revision 330d25f](https://github.com/po5/thumbfast/tree/330d25ff55c749046051370a2afe5cd045e8f9fe)
under the [MPL 2.0](licenses/thumbfast-MPL-2.0.txt).
Its SHA-256 is `ff7ce48f324044af84d3e351bdba3b26507260d0057368e532175db142b99d99`.

The script uses the installed mpv binary. The [settings](script-opts/thumbfast.conf)
limit thumbnails to 240×135 before Windows display scaling.

## Subtitle synchronization

Based on [autosubsync-mpv](https://github.com/joaquintorres/autosubsync-mpv/tree/a6dc1bbf86d82d001b34c6b223d1f82ee3d7b2cc)
under the [MIT license](scripts/autosubsync/LICENSE). uosc displays a Russian
menu. Paths resolve relative to the configuration directory. Track extraction
and alignment run asynchronously. Switching files cancels the active job.
Manual adjustment uses FFmpeg to shift timestamps while copying the subtitle text.

Windows PowerShell creates a separate temporary folder in `tools` for ffsubsync
and removes it when the job finishes or is canceled. If PowerShell is
unavailable, ffsubsync uses the system temporary folder.

The `-WithSubtitleSync` option in [install.ps1](install.ps1) downloads
[FFmpeg N-129782-ga08586ab6](https://github.com/shinchiro/mpv-winbuild-cmake/releases/tag/20261210)
and [ffsubsync 0.5.1 for Windows x64](https://github.com/smacke/ffsubsync/releases/tag/0.5.1).
The installer pins their checksums. Git excludes the executables.

## Playback controls and translation

- [UndoRedo 2.2](https://github.com/Eisa01/mpv-scripts/tree/b9e63743a858766c9cc7a801d77313b0cecdb049)
  uses the [BSD 2-Clause license](licenses/UndoRedo-BSD-2-Clause.txt). The
  history holds up to 64 seeks and accounts for playback, pause and speed
  changes. Seeks within 0.6 seconds of one another form a single step.
- [sub-pause](https://github.com/Ben-Kerman/mpv-sub-scripts/tree/73ed44c879a75020da39d1d24368f448085186ae)
  retains the credit and permission to modify in its file header. Auto-pause
  and automatic hiding are disabled. Replay keeps the video paused if no
  subtitle track is selected.
- [hold-to-speedup](https://github.com/iiiGerardoiii/mpv-hold-to-speedup/tree/3e6d012183f10ae1e2ba6c30ee7ebdcc12c8e6c1)
  retains its source link. The author provided no separate license. The
  script accounts for uosc menus, double-clicks, file changes and focus loss.
- [Native Subtitle Hover](scripts/native-subtitle-hover.lua) was written for
  this profile. It measures word positions only while translation is enabled.
  Its optional pause on hover (Alt+I) works independently of sub-pause and
  resumes playback only if Native Subtitle Hover paused it.
  While Ctrl+I is on, the script uses the system curl to fetch individual words
  from Google Translate as each cue appears. Set `prefetch=no` to look up
  words on demand. Only the F5 command requests a complete line.
  The in-memory cache holds 512 results.
  The tooltip sits outside the subtitle block. F6 saves the visible translation,
  original line and time. Keyboard selection, menus and flashcards all use the
  same word position. For English, a preceding article or pronoun helps rank
  the results locally. Adjacent words stay out of word lookup requests.

## Anki flashcards

[scripts/mpvacious](scripts/mpvacious) contains modules from
[Ajatt-Tools/mpvacious v26.12.11.1](https://github.com/Ajatt-Tools/mpvacious/tree/4ee90b30bc7e30a179f3e27a4a7d188436d06c39/mpvacious).
The modules retain their copyright notices and [GPL-3.0-or-later license](scripts/mpvacious/LICENSE).

Local changes made on December 28, 2026 include the following.

- `main.lua` loads the client, settings and export modules on F9 or Ctrl+F9.
  `input.conf` defines the commands. This profile omits the original menus,
  clipboard monitoring, timers, external dictionaries and script update check.
- `capture.lua` captures the translation, selected word position, original
  subtitle, tracks and time. `config/card.lua` provides a template for light
  and dark modes. Creating the deck and note type preserves existing templates.
- `anki/ankiconnect.lua` and `anki/note_update_context.lua` retain the note
  creation path. The exporter checks for duplicates before extracting media.
  The existing encoders prepare audio and a still frame in parallel. The
  client passes local paths to `addNote` and AnkiConnect manages storage.
- `platform/win.lua` uses the system curl with a timeout and bypasses proxies
  for local requests. It removes temporary files on exit. `encoder/executables.lua`
  selects tools from the current player. `encoder/codec_support.lua` skips
  extra codec checks. Both `encoder/ffmpeg.lua` and `encoder/mpv.lua` respect
  the selected video stream. Additional video tracks use mpv.

Install [Anki Desktop](https://apps.ankiweb.net/) and
[AnkiConnect](https://ankiweb.net/shared/info/2055492159) separately.
The profile uses the local [version 6 API](https://github.com/FooSoft/anki-connect/blob/be3a4c806f70f74ce72ff653c1c1c95697c8280c/API_LEGACY.md).
