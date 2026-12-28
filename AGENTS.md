# Personal player repository

This repository is the user's standalone mpv configuration for Windows.
It includes mpv.conf, input.conf, scripts, script options, fonts and shaders.
The active configuration at `%APPDATA%\mpv` is the source of the exported snapshot.

After changing the active setup, run `sync_config.py`, then
`sync_config.py --check`, and review the changes before committing and synchronizing
the default `codex/mpv-config` branch. `sync_config.py --list` returns the effective
managed file list; `managed-files.json` defines supported paths and records the
last exported paths in `snapshot_files`.

Keep authorization (`cred.json`, `users.json` and its backups), actual
tokens/passwords/private keys, caches, logs, diagnostics, generated subtitles,
test media, binaries and virtual
environments local. Preserve full nonsecret application preferences and font
assets. Back up settings before applying repository files to the running player
and preserve playback state when restarting mpv.
