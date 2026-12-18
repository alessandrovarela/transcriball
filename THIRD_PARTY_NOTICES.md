# Third-party notices

The Apache 2.0 license for Transcriball applies to the project's own software. Models, third-party software and bundled native libraries retain their respective licenses. This guide identifies the principal components and where to find the notices for a particular build.

## Speech recognition

Transcriball uses [NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3), converted to MLX by [mlx-community](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3/tree/ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15). The model is available under the [Creative Commons Attribution 4.0 International license](https://creativecommons.org/licenses/by/4.0/). Transcriball makes no further changes to those converted weights. Credit the creators, link to the license and indicate any further changes when redistributing the model.

The repository contains download and verification code. The installer bundles the model. Its exact revision and SHA-256 digests are in `Runtime/models/manifest.json`. The full package installs the model card at `/Library/Application Support/Transcriball/Models/parakeet/<revision>/README.md`.

## App updates

[Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) is included under its MIT license. The build copies the distribution's complete license and credits to `Transcriball.app/Contents/Resources/Sparkle-LICENSE.txt`.

## Runtime and audio

All bundle paths below are relative to `Transcriball.app/Contents/Resources/`.

| Component | License information |
| --- | --- |
| CPython 3.13 | [Python license and history](https://docs.python.org/3.13/license.html). See `Runtime/python/lib/python3.13/LICENSE.txt`. The installer uses a portable distribution from [python-build-standalone](https://github.com/astral-sh/python-build-standalone). |
| MLX, MLX Metal, MLX Audio | MIT. See [MLX](https://github.com/ml-explore/mlx) and [MLX Audio](https://github.com/Blaizzy/mlx-audio). |
| Silero VAD | MIT. See [Silero VAD](https://github.com/snakers4/silero-vad). |
| PyTorch, NumPy and SciPy | These distributions include additional components and notices. Preserve their full license files, including those for native libraries. |
| SoundFile and libsndfile | The [Python wrapper](https://github.com/bastibe/python-soundfile) uses BSD-3-Clause. The packaged [libsndfile](https://github.com/libsndfile/libsndfile) binary has separate LGPL terms. See `Runtime/python/lib/python3.13/site-packages/_soundfile_data/COPYING` for LGPL 2.1. |
| Other Python distributions | See the pinned requirements in the source tree at `engine/requirements.txt` and the corresponding `Runtime/dependencies.txt` in an installer. Package metadata, license texts and notices are under `Runtime/python/lib/python3.13/site-packages/`, including the individual `*.dist-info` directories. |

## Redistribution

Keep the original copyright, attribution and license files with the components to which they apply. Review the exact binary contents for each platform. For libraries with source or replacement obligations, arrange the required source access and ability to replace the library before distributing. A list of Python packages alone does not meet all binary distribution requirements.

The macOS bundle contains `Notices.txt` with model and runtime credits. The project-level `LICENSE` and `NOTICE` are separate from those third-party notices.
