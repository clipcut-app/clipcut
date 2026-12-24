#!/usr/bin/env python3
"""Unpack ClipCut.app from the build job's archive, and nothing else.

The job that calls this has the signing key, and the archive comes from one that ran a whole
build. So nothing in it may land outside the app: no other folder, no `..` and no links. The
bundle has no links today; a framework in it would need them, checked to stay inside.

Usage: unpack-app.py archive.zip folder
"""

import pathlib
import stat
import sys
import zipfile

APP = "ClipCut.app"
LIMIT = 500_000_000


def unpack(archive: pathlib.Path, folder: pathlib.Path) -> None:
    with zipfile.ZipFile(archive) as file:
        entries = file.infolist()
        seen = set()
        for entry in entries:
            name = entry.filename.removesuffix("/")
            parts = name.split("/")
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if parts[0] != APP or any(part in ("", ".", "..") for part in parts) or not name.isprintable() or "\\" in name:
                raise ValueError(f"{entry.filename!r} is not inside {APP}")
            if kind not in (0, stat.S_IFREG, stat.S_IFDIR) or (kind == stat.S_IFDIR) != entry.is_dir() and kind:
                raise ValueError(f"{entry.filename!r} is neither a file nor a folder")
            # The Mac's disk takes names that differ only in case for the same file.
            if name.casefold() in seen:
                raise ValueError(f"{entry.filename!r} is there twice")
            seen.add(name.casefold())
        if sum(entry.file_size for entry in entries) > LIMIT:
            raise ValueError("the app is far larger than it should be")
        folder.mkdir(parents=True)
        for entry in entries:
            target = folder / entry.filename
            if entry.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open("xb") as output:
                output.write(file.read(entry))
            target.chmod(0o755 if entry.external_attr >> 16 & 0o111 else 0o644)


def main() -> int:
    try:
        unpack(pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]))
    except (ValueError, OSError, zipfile.BadZipFile) as error:
        print(f"::error::Not unpacking the build: {error}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
