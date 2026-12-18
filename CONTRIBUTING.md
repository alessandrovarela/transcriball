# Contributing to Transcriball

Use English for documentation, code comments, issue descriptions, commit messages and pull requests. Keep interface translations in the language they represent. The app supports English, Brazilian Portuguese, French and Spanish.

## Before sending a change

1. Follow the [build instructions](README.md#build-from-source). Work on a topic branch with a descriptive name.
2. Describe the problem and give steps that someone else can repeat. Use synthetic audio, fictional names and example room codes. Never attach real sessions, recordings, meeting links, credentials or model weights.
3. Run the checks below for the components you changed. Report the macOS version, chip, test results and anything you could not verify.
4. Explain any change to permissions, automatic recording, data retention, dependencies or exported files. Include new third-party notices when relevant.

| Change | Check |
| --- | --- |
| Swift or Rust | Run `bash scripts/test-macos.sh` on Apple Silicon. The build runs the Rust tests. |
| Worker, audio or persistence | Prepare the model, then run `bash scripts/test-macos.sh --replay` with the Samantha and Luciana voices installed. |
| Interface | Check all four languages, both appearances, keyboard navigation and labels for assistive technology. |
| Installer | Use a fresh staging directory and follow the [installer instructions](README.md#local-installer). Inspect the packaged license files and third-party notices. |

You retain copyright in your contributions. Unless you explicitly state otherwise, contributions intentionally submitted for inclusion are licensed under [Apache 2.0](LICENSE) as described in section 5. Only submit material you have the right to contribute. Discuss any proposed brand artwork with the maintainer before submitting it.

## Independent builds

The current build scripts produce one branded development bundle. There is no separate community build flag. A local compilation does not become an official release by using the same source or version number. Local testing is covered by the [brand policy](TRADEMARKS.md).

If you distribute a fork, use this checklist to prevent collisions with the upstream app.

- Choose a distinct display name, icons, wordmark and menu bar symbol. Check the installer screens and the app window.
- Set independent bundle and installer identifiers. Use your own signing identity. Never present an ad hoc signature as a verified publisher identity.
- Use separate Application Support, export and diagnostic locations. Check the migration code against an empty test account. A fork should never import, modify or delete an existing Transcriball library by accident.
- Publish through your own distribution channels. Provide checksums and your own support contact. Include the [license](LICENSE), relevant [attributions](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md). Mark modified files as required by the license.

Report vulnerabilities following [SECURITY.md](SECURITY.md). Follow the [code of conduct](CODE_OF_CONDUCT.md) in every project space.
