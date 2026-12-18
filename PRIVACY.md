# Privacy and local data

Transcriball processes speech on your Mac. Recording does not require a transcription service or a Transcriball account. Source setup downloads dependencies and model files. Once the runtime and model are installed, speech recognition works offline.

## Updates

Private builds have no configured update service. In builds with an update feed, Sparkle contacts the HTTPS host for manual checks or when automatic checks are enabled. The server can receive connection details such as your IP address and app version. System profile reporting is disabled. The app does not include session audio, transcripts or meeting identifiers in update requests. The shared offline Parakeet files live in `/Library/Application Support/Transcriball/Models/` and contain no user sessions.

## Before recording

Obtain the permissions you need from participants. A system audio recording can include unrelated browser tabs, calls, notifications and media. Choose only the sources you need. With speakers enabled, the microphone may pick up sound that is already on the system track.

Microphone and system audio permissions control capture. For native Google Meet detection, macOS Accessibility grants broad access to the user interface. The detector examines Chrome tabs and Meet controls to infer meeting state. It can start or stop a recording when the relevant settings are active. Turning off automatic Meet recording stops the detector. Manual sessions stay under your control.

## Where data goes

| Location | Contents and controls |
| --- | --- |
| `~/Library/Application Support/Transcriball/` | The SQLite library, preferences, session files, recovery data and local diagnostics. The native detector uses keyed room fingerprints to remember a manual stop. |
| `~/Documents/Transcriball/Exports/` | Default automatic export folder for text and JSON. Change the folder or turn off automatic export in Settings. |

By default, successful transcription triggers cleanup of the session audio. Incomplete work or a failed cleanup can leave audio available for recovery. Choose **Keep forever** before recording if you need the audio. Review available disk space before a long session.

Transcripts, metadata, diagnostic files and exported copies have separate lifetimes. Deleting audio does not erase text. Turning off export does not remove existing exports. Backups and folders synced by iCloud Drive, Google Drive or other services can create copies outside this Mac. Choose an unsynced destination if that matters to you.

For support, use synthetic examples. Treat session folders, exports and logs as sensitive. Report unexpected recording or disclosure using the [security policy](SECURITY.md).
