#!/usr/bin/env python3
"""Print a stable content manifest for a regular file tree."""

from __future__ import annotations

import hashlib
import json
import os
import pathlib
import stat
import sys


def manifest(root: pathlib.Path) -> list[str]:
    if not root.is_dir() or root.is_symlink():
        raise ValueError("tree root must be a regular directory")
    records: list[str] = []
    for current, dirs, files in os.walk(root, followlinks=False):
        current_path = pathlib.Path(current)
        dirs.sort()
        files.sort()
        for name in list(dirs):
            path = current_path / name
            if path.is_symlink() or not path.is_dir():
                raise ValueError(f"tree contains a link or special path: {path.relative_to(root)}")
            records.append(f"D\t{json.dumps(path.relative_to(root).as_posix(), ensure_ascii=True)}")
        for name in files:
            path = current_path / name
            metadata = path.lstat()
            if not stat.S_ISREG(metadata.st_mode):
                raise ValueError(f"tree contains a link or special path: {path.relative_to(root)}")
            digest = hashlib.sha256()
            with path.open("rb") as contents:
                for block in iter(lambda: contents.read(1024 * 1024), b""):
                    digest.update(block)
            records.append(
                f"F\t{json.dumps(path.relative_to(root).as_posix(), ensure_ascii=True)}"
                f"\t{metadata.st_size}\t{digest.hexdigest()}"
            )
    return sorted(records)


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: storage-tree-manifest.py TREE", file=sys.stderr)
        return 2
    try:
        print("\n".join(manifest(pathlib.Path(sys.argv[1]))))
    except (OSError, ValueError) as error:
        print(f"storage-tree-manifest: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
