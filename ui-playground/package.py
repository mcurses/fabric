#!/usr/bin/env python3
"""Package the Fabric mod without user saves or test-only files."""
import argparse
import json
from pathlib import Path
from tempfile import NamedTemporaryFile
from zipfile import ZIP_DEFLATED, ZipFile


def package(output):
    source = Path(__file__).resolve().parent / "mod"
    info = json.loads((source / "info.json").read_text())
    root = f"{info['name']}_{info['version']}"
    output.mkdir(parents=True, exist_ok=True)
    target = output / f"{root}.zip"
    with NamedTemporaryFile(dir=output, suffix=".zip", delete=False) as staged:
        archive_path = Path(staged.name)
    try:
        with ZipFile(archive_path, "w", compression=ZIP_DEFLATED) as archive:
            for path in sorted(source.rglob("*")):
                relative = path.relative_to(source)
                if path.is_file() and not any(part.startswith(".") for part in relative.parts):
                    archive.write(path, f"{root}/{relative.as_posix()}")
        with ZipFile(archive_path) as archive:
            assert archive.testzip() is None
            assert json.loads(archive.read(f"{root}/info.json")) == info
        archive_path.replace(target)
    finally:
        try:
            archive_path.unlink()
        except FileNotFoundError:
            pass
    return target


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="Directory for the Factorio mod zip")
    arguments = parser.parse_args()
    print(package(arguments.output.resolve()))
