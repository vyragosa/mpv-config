"""Synchronize this personal player's settings, scripts, fonts and shaders."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import sys
import tempfile
from urllib.parse import parse_qsl, urlsplit

ROOT = Path(__file__).resolve().parent
MANIFEST = ROOT / "managed-files.json"
FORBIDDEN = {"cred.json", "credentials.json", "users.json", "users.json.bak",
             ".git", ".local", ".sync-backups",
             "retimed-subtitles", "cache", "logs", "__pycache__"}
DIRECTORIES = {"scripts", "script-opts", "fonts", "shaders"}
SECRET_KEYS = {"accesstoken", "refreshtoken", "token", "apikey", "clientsecret",
               "password", "passwd", "authorization", "cookie", "cookies"}
PLACEHOLDERS = {"", "none", "null", "changeme", "your-token", "your_api_key"}


def relative_path(name):
    if not isinstance(name, str) or "\\" in name:
        raise ValueError("Manifest paths must use forward slashes")
    path = PurePosixPath(name)
    if (path.is_absolute() or not path.parts or ":" in name or ".." in path.parts
            or path.as_posix() != name
            or any(part.lower() in FORBIDDEN for part in path.parts)):
        raise ValueError(f"Unsafe managed path: {name}")
    return path


def contained(root, name):
    path = root.joinpath(*relative_path(name).parts)
    if not path.resolve().is_relative_to(root.resolve()):
        raise ValueError(f"Managed path leaves its root: {name}")
    return path


def supported(name, manifest):
    path = relative_path(name)
    if name in manifest["files"]:
        return True
    if len(path.parts) == 1:
        return path.suffix.lower() == ".conf"
    for rule in manifest["directories"]:
        if path.parts[0] == rule["path"]:
            return (path.suffix.lower() in rule["extensions"]
                    or path.name.upper() in rule.get("filenames", []))
    return False


def load_manifest():
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if manifest.get("schema_version") != 2:
        raise ValueError("Unsupported manifest schema")
    required = manifest.get("files")
    if not isinstance(required, list) or not required:
        raise ValueError("The required file list is empty")
    for name in required:
        relative_path(name)
    if len({name.casefold() for name in required}) != len(required):
        raise ValueError("Duplicate required path")
    for rule in manifest.get("directories", []):
        if rule.get("path") not in DIRECTORIES:
            raise ValueError("Unsupported asset directory")
        if not all(isinstance(ext, str) and ext.startswith(".") for ext in rule.get("extensions", [])):
            raise ValueError("Invalid asset extension")
    if manifest.get("root_globs", []) != ["*.conf"]:
        raise ValueError("Only root *.conf discovery is supported")
    for name in manifest.get("snapshot_files", []):
        relative_path(name)
        if not supported(name, manifest):
            raise ValueError(f"Unsupported previous snapshot path: {name}")
    return manifest


def effective_files(source, manifest):
    names = set(manifest["files"])
    for path in source.glob("*.conf"):
        if path.is_file():
            names.add(path.relative_to(source).as_posix())
    for rule in manifest["directories"]:
        directory = source / rule["path"]
        if not directory.exists():
            continue
        for path in directory.rglob("*"):
            if path.is_file():
                name = path.relative_to(source).as_posix()
                if any(part.lower() in FORBIDDEN for part in PurePosixPath(name).parts):
                    continue
                if supported(name, manifest):
                    contained(source, name)
                    names.add(name)
    if len({name.casefold() for name in names}) != len(names):
        raise ValueError("Case-conflicting managed paths")
    return sorted(names, key=str.casefold)


def nonempty_secret(value):
    if isinstance(value, bool):
        return False
    return value not in (None, "", [], {}) and str(value).lower() not in PLACEHOLDERS


def inspect_json(value, name):
    if isinstance(value, dict):
        for key, child in value.items():
            normalized = re.sub(r"[^a-z0-9]", "", key.lower())
            if normalized in SECRET_KEYS and nonempty_secret(child):
                raise ValueError(f"Authorization data found in {name}: {key}")
            inspect_json(child, name)
    elif isinstance(value, list):
        for child in value:
            inspect_json(child, name)
    elif isinstance(value, str) and value.lower().startswith(("http://", "https://")):
        url = urlsplit(value)
        if url.username or url.password:
            raise ValueError(f"Authenticated URL found in {name}")
        for key, child in parse_qsl(url.query):
            if re.sub(r"[^a-z0-9]", "", key.lower()) in SECRET_KEYS and nonempty_secret(child):
                raise ValueError(f"Authorization URL parameter found in {name}: {key}")


def inspect_snapshot(name, data):
    if PurePosixPath(name).suffix.lower() in {".ttf", ".otf", ".ttc", ".otc", ".woff", ".woff2"}:
        return
    text = data.decode("utf-8-sig")
    if re.search(r"gh[pousr]_[A-Za-z0-9_]{25,}|github_pat_[A-Za-z0-9_]{25,}|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----", text):
        raise ValueError(f"Secret material found in {name}")
    if PurePosixPath(name).suffix.lower() == ".json":
        inspect_json(json.loads(text), name)
    if PurePosixPath(name).suffix.lower() in {".conf", ".ini"}:
        if re.search(r"(?im)^\s*(?:http-header-fields(?:-append)?\s*=\s*)?Authorization\s*:\s*(?:Bearer|Basic)\s+\S+", text):
            raise ValueError(f"Authorization header found in {name}")


def atomic_write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".sync-", delete=False) as output:
            temporary = Path(output.name)
            output.write(data)
        os.replace(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="Source; default APPDATA/jellyfin-mpv-shim")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="Compare only; exit 1 when snapshots differ")
    mode.add_argument("--list", action="store_true", help="Print the effective source file list as JSON")
    args = parser.parse_args()
    if args.source is None:
        if not os.environ.get("APPDATA"):
            parser.error("APPDATA is unavailable; pass --source")
        args.source = Path(os.environ["APPDATA"]) / "jellyfin-mpv-shim"
    source = args.source.resolve()
    if not source.is_dir() or source == ROOT:
        parser.error("Source must be the active configuration or a separate fixture directory")
    try:
        manifest = load_manifest()
        names = effective_files(source, manifest)
        missing = [name for name in manifest["files"] if not contained(source, name).is_file()]
        if args.list:
            print(json.dumps({"files": names, "missing_source": missing}, ensure_ascii=False))
            return 1 if missing else 0
        if missing:
            print(json.dumps({"missing_source": missing}, ensure_ascii=False))
            return 1 if args.check else 2
        # Read and validate the complete source before changing the snapshot.
        snapshots = {name: contained(source, name).read_bytes() for name in names}
        for name, data in snapshots.items():
            inspect_snapshot(name, data)
        different = [name for name in names if not contained(ROOT, name).is_file()
                     or contained(ROOT, name).read_bytes() != snapshots[name]]
        previous = manifest.get("snapshot_files", manifest["files"])
        removed = sorted(set(previous) - set(names), key=str.casefold)
        existing_removed = [name for name in removed if contained(ROOT, name).is_file()]
        index_changed = previous != names
        if args.check:
            print(json.dumps({"matched": len(names) - len(different), "different": different,
                              "removed": existing_removed, "snapshot_list_changed": index_changed}, ensure_ascii=False))
            return 1 if different or existing_removed or index_changed else 0
        if not different and not existing_removed and not index_changed:
            print(json.dumps({"exported": 0, "unchanged": len(names), "removed": [], "backup": None}))
            return 0
        existing = [name for name in different + existing_removed if contained(ROOT, name).is_file()]
        backup = ROOT / ".sync-backups" / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        if existing or index_changed:
            backup.mkdir(parents=True, exist_ok=True)
            shutil.copy2(MANIFEST, backup / "managed-files.json")
            for name in existing:
                destination = contained(backup, name)
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(contained(ROOT, name), destination)
        for name in different:
            atomic_write(contained(ROOT, name), snapshots[name])
        # Delete only individual prior exported files, after backing each up.
        for name in existing_removed:
            contained(ROOT, name).unlink()
        manifest["snapshot_files"] = names
        if index_changed:
            atomic_write(MANIFEST, (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))
        print(json.dumps({"exported": len(different), "unchanged": len(names) - len(different),
                          "removed": existing_removed,
                          "backup": str(backup.relative_to(ROOT)) if existing or index_changed else None}, ensure_ascii=False))
        return 0
    except (OSError, ValueError, UnicodeError, json.JSONDecodeError) as error:
        print(f"Player sync failed: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
