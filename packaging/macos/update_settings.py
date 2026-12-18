"""Opt-in release metadata. Private/offline builds have no updater endpoint."""
import base64
from urllib.parse import urlsplit

def update_settings(env):
    feed = env.get("TRANSCRIBALL_FEED_URL")
    key = env.get("TRANSCRIBALL_PUBLIC_ED_KEY")
    if feed is None and key is None:
        return {}
    if not feed or not key:
        raise ValueError("Set both the HTTPS feed and the public Ed25519 key")
    url = urlsplit(feed)
    if (url.scheme != "https" or not url.hostname or url.username is not None or
            url.password is not None or url.fragment or url.query or not url.path.endswith(".xml") or
            not feed.isascii() or any(c.isspace() for c in feed)):
        raise ValueError("Expected an HTTPS appcast URL without credentials or query")
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("Invalid Ed25519 public key")
    return dict(SUFeedURL=feed, SUPublicEDKey=key)
