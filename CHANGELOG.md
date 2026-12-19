# Changelog

## 1.0.1 (build 67)

- Restore microphone access in signed builds. macOS may ask for permission the first time you record.

- Keep tracking a previously recognized Google Meet tab when Chrome exposes an extra view in the same window.
- Get a reminder to start recording manually if Transcriball sees a call but cannot confirm automatic recording. Stop manual recordings when you leave.
- Local diagnostics now distinguish an unpaired tab, an incomplete reading and a manual stop without saving meeting links or page text.

## 1.0.0 (build 65)

Transcriball turns meetings into text files on Apple silicon Macs running macOS 14.2 or later. The first public release includes the Parakeet speech model in the offline installer.

- Transcribe microphone and system audio on your Mac. Follow the live text and review saved sessions.
- Start and stop recording automatically in Google Meet on Chrome with optional macOS Accessibility access.
- Export text and JSON. By default, Transcriball deletes audio after successful transcription. Choose to keep it in Settings.
- Choose English, Brazilian Portuguese, French or Spanish for the interface. Login and update checks are enabled by default and can be changed in Settings.
- Review the transcription before sharing it. Speaker labels distinguish audio sources. Overlapping speech and language switches may cause omissions.
