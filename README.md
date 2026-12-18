<p align="center">
  <a href="https://transcriball.app/"><img src="https://transcriball.app/assets/icon-512.png" width="116" height="116" alt="Transcriball app icon"></a>
</p>

<h1 align="center">Transcriball</h1>

<p align="center">
  <strong>Meeting transcripts. Right on your Mac.</strong><br>
  On-device AI transcribes your meetings, <strong>even when you switch languages.</strong>
</p>

<p align="center">
  <strong><a href="https://transcriball.app/#requirements">Download for Mac</a></strong>
  &nbsp; · &nbsp; <a href="https://transcriball.app/">transcriball.app</a>
  &nbsp; · &nbsp; <a href="https://transcriball.app/#demo">Try the demo</a>
  &nbsp; · &nbsp; <a href="https://github.com/alessandrovarela/transcriball/releases">Release notes</a>
</p>

<p align="center">Free and open source · Apple silicon (M1 or newer) · macOS 14.2+</p>

## Get started

1. **Install Transcriball.** [Download the signed installer](https://transcriball.app/#requirements), open the package and follow the prompts. The installer includes the Parakeet speech model, so you can transcribe offline from the first recording.
2. **Choose what to record.** Open Transcriball from Applications. Select your microphone, system audio or both. Grant the requested permissions and make a short test recording. Check the level meters for each source.
3. **Follow the transcript.** Text appears as you speak. Stop recording to save the session and export text and JSON. Change the destination or turn off automatic export in Settings.

Transcriball works without an account or a meeting bot.

### Multiple languages in one conversation

Switch languages without changing settings. In an English lesson, you might ask a question in Portuguese and get an answer in English. Both languages appear in one live transcript.

> **Student** — Como posso sugerir sexta-feira em inglês?<br>
> **Teacher** — You could ask, “Does Friday work for you?”

[Try the bilingual lesson demo](https://transcriball.app/#demo). Quick switches within a sentence can cause missed words, so review those passages before sharing.

You can set the interface to English, Brazilian Portuguese, French or Spanish independently of the languages you speak.

### Record Google Meet automatically

In Settings, turn on **Automatically record Google Meet sessions** and grant macOS Accessibility access. Keep Transcriball open and select the meeting tab when you join in Chrome. The app listens for changes to the meeting controls and confirms when you join or leave. No Chrome extension is required.

Check the recording indicator before speaking. A missed Chrome notification can delay detection. You can always start and stop a manual session without Accessibility access.

### Privacy and accuracy

- Get consent before recording. System audio can include other apps and browser tabs. Headphones help prevent the microphone from recording the same voices twice.
- Transcription runs locally. Transcriball deletes audio after successful transcription by default. To save recordings, choose **Keep forever** before starting. Incomplete sessions may retain audio for recovery.
- The library lives in `~/Library/Application Support/Transcriball`. The default export folder is `~/Documents/Transcriball/Exports`. A sync service may copy exports to other devices. See [Privacy and local data](PRIVACY.md).
- Labels identify the microphone and system audio. Several people can share one label. Review names, overlapping speech, language switches and the ends of sentences before sharing.

### Updates

Transcriball checks for updates automatically and asks before installing. Change this preference or use **Check for Updates…** while idle. Compatible updates reuse the installed model. Use the [full installer](https://transcriball.app/#requirements) to install a new model revision or repair a damaged one.

## For developers

Transcriball uses SwiftUI, a Rust audio queue and Parakeet TDT 0.6B v3 running on MLX.

### Build from source

Use an arm64 Mac with Swift and the macOS SDK, Rust via rustup (see rust-toolchain.toml), Python 3.13 and uv. Run from the repository root. The first build downloads the pinned Sparkle 2.11.0 distribution, checks its SHA-256 digest and caches the archive under `.tools/` for subsequent builds.

```sh
uv venv --python 3.13 .venv
uv pip install --only-binary :all: --no-deps -r engine/requirements.txt
python3 -B scripts/prepare-model.py
bash scripts/build-manual-app.sh
```

The app in `.build/Transcriball.app` uses this checkout's environment and model. Keep it in place. Setup downloads about 2.5 GB of model files and checks all five SHA-256 hashes. To use a previously downloaded snapshot, pass `--source /path/to/snapshot` to the preparation script. Downloading dependencies requires internet access unless cached. Inference works offline.

### Verification

```sh
bash scripts/test-macos.sh --replay
```

The replay uses the macOS Samantha and Luciana voices to generate synthetic speech locally. The test runner uses isolated directories under `.build/validation`. Omit `--replay` to skip the model and retention integration tests. The distribution binary excludes the test runner.

### Local installer

With the model prepared, run `bash scripts/build-private-installer.sh` using Python 3.13 on PATH. The script prepares an embedded runtime, builds an ad hoc signed app, creates a local test package under `.build/installer`, checks its payload and runs a synthetic transcription with the extracted worker. Use a clean staging directory for each build. This package is intended for local evaluation. It has no Developer ID signature or notarization.

### Distribution and updates

Quit the app before running the full offline installer. The installer replaces the application in `/Applications` and installs Parakeet under `/Library/Application Support/Transcriball/Models/parakeet/<revision>`. Personal sessions remain in the user's home directory. The app pins the revision and hashes in its signed resources. Each packaged worker verifies the external files before loading them. No weights are fetched at runtime.

The build also creates a ZIP with the app, runtime, Silero voice activity detector and Sparkle. This archive is for app updates on Macs that already have the matching Parakeet revision. A model change needs the full installer. The package verifier extracts both artifacts, reuses one snapshot for two bilingual transcriptions and checks rejection of missing and modified files. `tests/sparkle_signatures.py` uses an ephemeral key to test the archive and an offline sample feed. It produces no release credentials or published feed.

Private builds do not start Sparkle or contact an update server. To prepare a release build, supply both `TRANSCRIBALL_FEED_URL` (HTTPS appcast XML) and `TRANSCRIBALL_PUBLIC_ED_KEY` (base64 Ed25519 public key) when packaging. Keep the private key outside the project. Use a distinct key, bundle identifier and feed for independent builds. The ad hoc packaging script does not perform Apple distribution signing.

For distribution, sign and notarize the app before archiving. [Publish with Sparkle](https://sparkle-project.org/documentation/publishing/) using a signed feed bound to the bundle identifier and a signed HTTPS ZIP on channel `parakeet-<full revision>`. Sign the final feed after all edits. Unchanneled releases and package updates are rejected. Validate an upgrade between two signed builds before enabling the feed for users.

### Versions and release history

[VERSION.json](VERSION.json) is the single source for the product version and build number. The macOS app, installer and Sparkle update archive use these values. The Parakeet revision is independent.

We use the numeric core of [Semantic Versioning](https://semver.org/). Public releases start at `1.0.0`. Use a patch for fixes, a minor release for compatible features and a major release for incompatible changes. The integer build number increases across all releases, including major versions.

Record changes in English under **Unreleased** in [CHANGELOG.md](CHANGELOG.md). Keep earlier sections intact. Run `python3 -B scripts/version.py` to check the current version and build against the last release.

1. Review `python3 -B scripts/version.py notes`. Run `python3 -B scripts/version.py finalize` to replace the pending heading with the version and build. Commit the result and verify the artifacts from that commit.
2. Run `python3 -B scripts/version.py tag` to print the suggested tag name (`vMAJOR.MINOR.PATCH`). When publishing, create an annotated tag on the verified commit. Use that tag and the output of `notes` for the GitHub Release. Mark test releases as pre-releases. Sparkle distribution is a separate step.
3. After release, run `python3 -B scripts/version.py bump patch` (or `minor` or `major`) to increment the version and build and open a new **Unreleased** section.

These commands only read or edit local files. They never create commits, tags or remote releases.

## License and brand

Copyright 2026 Alessandro Varela.

The original source code and documentation are licensed under the [Apache License 2.0](LICENSE). You may use, modify and distribute them, including commercially, under its terms. Retain the applicable [attribution notices](NOTICE).

Alessandro Varela owns the unregistered Transcriball name and Pulso brand artwork. The app icon and installer image are separately licensed under the [trademark and artwork policy](TRADEMARKS.md). You may retain the branding while developing and testing locally. Use a distinct identity when distributing an independent build. Read the [independent build checklist](CONTRIBUTING.md#independent-builds) before distributing.

The model and dependencies have their own [third-party notices](THIRD_PARTY_NOTICES.md). The Parakeet model is licensed under CC BY 4.0.

## Project guides

- [Privacy and local data](PRIVACY.md) covers recording, automatic exports and data retention.
- [Security](SECURITY.md) explains how to report a vulnerability privately.
- [Contributing](CONTRIBUTING.md) lists checks for each component. Please follow the [code of conduct](CODE_OF_CONDUCT.md).
- [Changelog](CHANGELOG.md) lists the changes in each public release.
