"""Prepare a verified local Parakeet snapshot for development or packaging."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'packaging/macos'))
from stage import EXPECTED, MODEL, REVISION

REPOSITORY = "mlx-community/parakeet-tdt-0.6b-v3"


def verified(path, digest):
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest() == digest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="Existing model directory for offline setup")
    args = parser.parse_args()
    if MODEL.parent.is_symlink() or MODEL.is_symlink():
        raise SystemExit("Refusing a linked model directory")
    MODEL.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=MODEL.parent) as temp:
        for name, digest in EXPECTED.items():
            target = MODEL / name
            if verified(target, digest):
                continue
            staged = Path(temp) / name
            if args.source:
                shutil.copyfile(args.source / name, staged)
            else:
                url = f"https://huggingface.co/{REPOSITORY}/resolve/{REVISION}/{name}"
                print("Fetching", name, flush=True)
                with urllib.request.urlopen(url, timeout=120) as src, staged.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
            if not verified(staged, digest):
                raise SystemExit(f"Invalid SHA-256 for {name}")
            staged.replace(target)
        manifest = dict(repository=REPOSITORY, revision=REVISION, path="parakeet", sha256=EXPECTED)
        path = Path(temp) / "manifest.json"
        path.write_text(json.dumps({"parakeet": manifest}, indent=2))
        path.replace(MODEL.parent / path.name)
    print("Verified Parakeet", REVISION)


if __name__ == "__main__":
    main()
