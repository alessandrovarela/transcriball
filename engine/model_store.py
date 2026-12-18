"""Check external speech weights against the manifest shipped inside the app."""
import hashlib
import json
from pathlib import Path
import re


def locate(manifest_path: Path, models: Path | None):
    spec = json.loads(manifest_path.read_text())["parakeet"]
    revision = spec["revision"]
    if spec["path"] != "parakeet" or not re.fullmatch("[a-f0-9]{40}", revision):
        raise ValueError("Invalid Parakeet manifest")
    if models is None:
        # Development uses the already verified checkout snapshot.
        if spec.get("external"):
            raise ValueError("External model directory required")
        directory = manifest_path.parent / "parakeet"
    else:
        if not spec.get("external"):
            raise ValueError("Unexpected model override")
        directory = models / "parakeet" / revision
    if not directory.is_absolute() or directory.resolve(strict=True) != directory:
        raise ValueError("Invalid model directory")
    if models is not None:
        expected = spec["sha256"]
        if set(expected) != {"model.safetensors", "config.json", "tokenizer.model", "vocab.txt", "README.md"}:
            raise ValueError("Incomplete model manifest")
        if {p.name for p in directory.iterdir()} != set(expected):
            raise ValueError("Unexpected model contents")
        for name, digest in expected.items():
            file = directory / name
            if file.is_symlink() or not file.is_file():
                raise ValueError("Invalid model file")
            with file.open("rb") as stream:
                if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                    raise ValueError("Model integrity check failed")
    return spec, directory
