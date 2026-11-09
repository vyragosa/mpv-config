"""Export only explicitly managed Shim files to this personal Git repository."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
FORBIDDEN = {"conf.json", "cred.json", ".git", ".local", ".sync-backups"}


def managed_files():
    manifest = json.loads((ROOT / "managed-files.json").read_text(encoding="utf-8"))
    if manifest.get("schema_version") != 1:
        raise ValueError("Unsupported manifest schema")
    paths = manifest.get("files")
    if not isinstance(paths, list) or not paths:
        raise ValueError("The managed file list is empty")
    result = []
    for name in paths:
        if not isinstance(name, str) or "\\" in name:
            raise ValueError("Manifest paths must use forward slashes")
        relative = PurePosixPath(name)
        if (relative.is_absolute() or not relative.parts or ":" in name or ".." in relative.parts
                or any(part.lower() in FORBIDDEN for part in relative.parts)):
            raise ValueError(f"Unsafe managed path: {name}")
        if name in result:
            raise ValueError(f"Duplicate managed path: {name}")
        result.append(name)
    return result


def contained(root, name):
    path = root.joinpath(*PurePosixPath(name).parts)
    if not path.resolve().is_relative_to(root.resolve()):
        raise ValueError(f"Managed path leaves its root: {name}")
    return path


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
    parser.add_argument("--source", type=Path, help="Source directory; default APPDATA/jellyfin-mpv-shim")
    parser.add_argument("--check", action="store_true", help="Compare only; exit 1 when files differ")
    args = parser.parse_args()
    if args.source is None:
        appdata = os.environ.get("APPDATA")
        if not appdata:
            parser.error("APPDATA is unavailable; pass --source")
        args.source = Path(appdata) / "jellyfin-mpv-shim"
    source = args.source.resolve()
    if not source.is_dir():
        parser.error("Source directory does not exist")
    if source == ROOT:
        parser.error("Source must be the active configuration or a separate fixture")
    try:
        names = managed_files()
        missing = [name for name in names if not contained(source, name).is_file()]
        if missing:
            print(json.dumps({"missing_source": missing}, ensure_ascii=False))
            return 1 if args.check else 2
        # Read every source before writing so missing/unreadable files cannot cause a partial export.
        snapshots = {name: contained(source, name).read_bytes() for name in names}
        different = [name for name in names if not contained(ROOT, name).is_file()
                     or contained(ROOT, name).read_bytes() != snapshots[name]]
        if args.check:
            print(json.dumps({"matched": len(names) - len(different), "different": different}, ensure_ascii=False))
            return 1 if different else 0
        if not different:
            print(json.dumps({"exported": 0, "unchanged": len(names), "backup": None}))
            return 0
        existing = [name for name in names if contained(ROOT, name).is_file()]
        backup = None
        if existing:
            backup = ROOT / ".sync-backups" / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
            for name in existing:
                destination = contained(backup, name)
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(contained(ROOT, name), destination)
        for name in different:
            atomic_write(contained(ROOT, name), snapshots[name])
        print(json.dumps({"exported": len(different), "unchanged": len(names) - len(different),
                          "backup": str(backup.relative_to(ROOT)) if backup else None}, ensure_ascii=False))
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"Configuration sync failed: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
