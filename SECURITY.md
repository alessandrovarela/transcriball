# Security policy

Security fixes target the current development branch. Older experimental builds have no separate maintenance schedule.

## Reporting a vulnerability

Use **Security → Report a vulnerability** on the [project repository](https://github.com/alessandrovarela/transcriball/security) if available. Otherwise, request a private reporting channel from [Alessandro Varela](https://github.com/alessandrovarela) before sending details. Keep vulnerability details out of public issues and pull requests.

Include the affected revision or build, macOS version, processor, expected behavior, observed impact and a minimal synthetic example. Redact names, paths, meeting codes, credentials and identifiers. Never send a real recording, transcript, library database or signing key.

Especially useful reports include unexpected recording, access after a permission was revoked, unintended deletion or export, incorrect meeting detection and failures to verify downloaded model files. Test only with data and systems you control.

## Installing safely

Verify the source of the package before opening it. Compare a published SHA-256 checksum with the downloaded file when available. A matching checksum alone cannot establish the identity of the publisher. The local test installer uses ad hoc signing and has no Apple notarization. Do not disable macOS security protections to install it.
