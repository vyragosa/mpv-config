# Choosing a lightweight mpv profile for Windows

For local video, this profile pairs [mpv 0.42.0](https://github.com/mpv-player/mpv/releases/tag/v0.42.0)
with [uosc 5.13.0](https://github.com/tomasklaen/uosc/releases/tag/5.13.0).
It uses [thumbfast revision 330d25f](https://github.com/po5/thumbfast/commit/330d25ff55c749046051370a2afe5cd045e8f9fe)
for previews. The project had [no numbered releases](https://github.com/po5/thumbfast/releases)
when these components were selected. The priorities were ease of use, startup
speed and a small number of dependencies.

## Interface options

- [Stock mpv](https://github.com/mpv-player/mpv/releases/tag/v0.42.0) includes
  an on-screen controller, a context menu and [searchable selection lists](https://mpv.io/manual/stable/#select).
- [ModernZ](https://github.com/Samillion/ModernZ#features) supports track menus
  and thumbnails. [uosc](https://github.com/tomasklaen/uosc/blob/5.13.0/README.md#open-file)
  also includes a file browser. Its `next` and `prev` commands open nearby files
  when there is no playlist, so the profile needs no separate navigation script.
- [mpv-lazy](https://github.com/hooke007/mpv_PlayKit) and
  [mpv-settings](https://github.com/Tsubajashi/mpv-settings) include additional
  video processing tools. mpv-settings also offers WebM export and a separate
  playlist manager. This profile leaves those features out for everyday viewing.

## Settings and limitations

- **Windows paths.** The default configuration directory is `%APPDATA%\mpv`.
  When [`portable_config`](https://mpv.io/manual/stable/#files-on-windows)
  exists next to `mpv.exe`, mpv reads its settings from that folder alone.
- **Russian menus.** Set [`languages=ru,en`](https://github.com/tomasklaen/uosc/blob/5.13.0/src/uosc.conf#L231-L236)
  in `script-opts/uosc.conf` to use the [Russian translation](https://github.com/tomasklaen/uosc/blob/5.13.0/src/uosc/intl/ru.json).
  In [`input.conf`](https://github.com/tomasklaen/uosc/blob/5.13.0/README.md#menu-1),
  `MBTN_RIGHT script-binding uosc/menu` opens the menu on right-click.
  Custom menu labels follow `#!`. The profile uses `uosc/menu-blurred`
  for mouse navigation so the menu opens without a preselected item.
- **On-demand previews.** Set `spawn_first=no`, `network=no` and `audio=no` in
  [`thumbfast.conf`](https://github.com/po5/thumbfast/blob/330d25ff55c749046051370a2afe5cd045e8f9fe/thumbfast.conf#L22-L41).
  The setting `quit_after_inactivity=15` lets the
  [second mpv process](https://github.com/po5/thumbfast/blob/330d25ff55c749046051370a2afe5cd045e8f9fe/thumbfast.lua#L445-L471)
  exit after 15 idle seconds. The default value of `0` disables this timer.
- **Decoding and seeking.** [`hwdec=auto`](https://github.com/mpv-player/mpv/blob/v0.42.0/DOCS/man/options.rst?plain=1#L1364-L1408)
  is equivalent to `auto-safe` in this version. Enable [resume on exit](https://mpv.io/manual/stable/#resuming-playback)
  with `save-position-on-quit=yes`. The [mpv commands](https://github.com/mpv-player/mpv/blob/v0.42.0/DOCS/man/input.rst?plain=1#L328-L367)
  `revert-seek` and `sub-seek 0` undo the last seek in the current file and
  return to the start of the current subtitle, respectively. For embedded
  tracks, mpv can seek among lines it has already displayed or read ahead.

## Measurements on one Windows PC

These measurements predate the player update. The test used mpv
`v0.42.0-38-gbcde6b93c` on Windows with a GeForce RTX 4070 Ti, gpu-next and
D3D11VA available. Both profiles played the same local MKV with 720p H.264
video, two audio tracks and two SRT tracks in a 960×540 window. Playback
started paused with audio output disabled.

The first run of each series was discarded. Time to first frame came from
the mpv log. The process working set was measured about 300 ms after video
output initialization.

| Median of six runs | Previous settings | New profile |
|---|---:|---:|
| Time to first frame | 189 ms | 265 ms |
| Process working set | 127.5 MiB | 118 MiB |

The previous settings used software decoding. On this clip the new profile
took slightly longer to start and used less RAM. These results apply to the
two configurations on this PC.

On December 28, 2026, the latest build available from the
[weekly channel](https://sourceforge.net/projects/mpv-player-windows/files/64bit/)
on this PC was older than the installed build. The updater checks
[the same maintainer's GitHub releases](https://github.com/shinchiro/mpv-winbuild-cmake/releases)
every seven days.

A second test on mpv `v0.42.0-269-gafd386480` confirmed gpu-next with D3D11VA.
The decoder and video output both reported zero dropped frames during 2.83 s
of 3840×2160 10-bit HEVC video. WASAPI opened in stereo at 48 kHz. Audio was
muted for this check.
