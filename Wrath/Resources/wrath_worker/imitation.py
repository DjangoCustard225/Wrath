"""Connects like a real browser to sites that refuse ordinary downloaders.

Some sites look at how an app opens its secure connection and refuse anything but a browser. yt-dlp can connect
like one through curl_cffi. It is slower and most sites don't need it, so Wrath turns it on only after a site refuses,
and remembers that site until the app closes.
"""
import re

from yt_dlp.dependencies import curl_cffi
from yt_dlp.networking.impersonate import ImpersonateTarget

from .urls import hostname, is_youtube_url

# The pages yt-dlp understands best are the ones desktop browsers get.
BROWSER = ImpersonateTarget.from_str('chrome')
# A saved sign-in comes from Safari's engine on this device, and a site may tie it to that browser.
SIGNED_IN_BROWSER = ImpersonateTarget.from_str('safari:ios')
_REFUSED = re.compile(r'\b403\b|forbidden|cloudflare|impersonat|connection reset|handshake failure', re.I)
_hosts = set()


def target(url, signed_in):
    """The browser to connect to `url` as, or None to connect normally."""
    if hostname(url) not in _hosts:
        return None
    return SIGNED_IN_BROWSER if signed_in else BROWSER


def turn_on(url, error):
    """Turns this on for the link's site if `error` says it refused Wrath. Returns whether to try again."""
    host = hostname(url)
    # YouTube refuses for other reasons, which yt-dlp handles itself.
    if not curl_cffi or not host or host in _hosts or is_youtube_url(url) or not _REFUSED.search(str(error)):
        return False
    _hosts.add(host)
    return True


def attempt(url, action):
    """Runs `action`, and once more as a browser if the site refuses. `action` must open its own session."""
    try:
        return action()
    except Exception as error:
        if not turn_on(url, error):
            raise
    try:
        return action()
    except Exception:
        _hosts.discard(hostname(url))
        raise
