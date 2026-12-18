"""Exercise real Sparkle signatures entirely offline, using an ephemeral test key."""
import base64
from pathlib import Path
import plistlib
import secrets
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/'packaging/macos'))
from update_settings import update_settings


def validate_settings():
    assert not update_settings({})
    good = dict(TRANSCRIBALL_PUBLIC_ED_KEY=base64.b64encode(secrets.token_bytes(32)).decode(),
                TRANSCRIBALL_FEED_URL="https://updates.invalid/appcast.xml")
    assert update_settings(good)["SUFeedURL"] == good["TRANSCRIBALL_FEED_URL"]
    for bad in (dict(TRANSCRIBALL_FEED_URL="http://updates.invalid/appcast.xml"),
                dict(TRANSCRIBALL_PUBLIC_ED_KEY=""), dict(TRANSCRIBALL_PUBLIC_ED_KEY="YWJj"),
                dict(TRANSCRIBALL_FEED_URL="https://user@host.invalid/feed.xml")):
        try:
            update_settings(good | bad)
        except ValueError:
            continue
        raise RuntimeError("Unsafe update settings accepted")


def verify(tool, archive):
    # Keep test material out of command lines, the login keychain and disk.
    key = base64.b64encode(secrets.token_bytes(32))

    def sign(*args, reject=False):
        result = subprocess.run([tool, "--ed-key-file", "-", *args], input=key, capture_output=True)
        if reject:
            if result.returncode <= 0:
                raise RuntimeError("Tamper test failed")
        else:
            result.check_returncode()
        return result.stdout.decode().strip()

    with zipfile.ZipFile(archive) as z:
        info = plistlib.loads(z.read("Transcriball.app/Contents/Info.plist"))
    signature = sign("-p", archive)
    sign("--verify", archive, signature)
    with tempfile.TemporaryDirectory() as d:
        feed = Path(d)/"appcast.xml"
        feed.write_text(f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Transcriball offline test</title>
    <sparkle:bundleIdentifier>{info["CFBundleIdentifier"]}</sparkle:bundleIdentifier>
    <item>
      <title>Transcriball {info["CFBundleShortVersionString"]}</title>
      <sparkle:version>{info["CFBundleVersion"]}</sparkle:version>
      <sparkle:shortVersionString>{info["CFBundleShortVersionString"]}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{info["LSMinimumSystemVersion"]}</sparkle:minimumSystemVersion>
      <sparkle:channel>parakeet-{info["TranscriballModelRevision"]}</sparkle:channel>
      <enclosure url="https://updates.invalid/{archive.name}" length="{archive.stat().st_size}"
                 type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>
''')
        sign(feed)
        ET.parse(feed)
        sign("--verify", feed)
        feed.write_bytes(feed.read_bytes().replace(b"updates.invalid", b"changed.invalid"))
        sign("--verify", feed, reject=True)
        tampered = Path(d)/"modified.zip"
        tampered.write_bytes(b"wrong archive")
        sign("--verify", tampered, signature, reject=True)
    print("Sparkle signed and verified the ZIP and offline appcast. Both tamper checks passed.")


if __name__ == "__main__":
    validate_settings()
    verify(Path(sys.argv[1]), Path(sys.argv[2]))
