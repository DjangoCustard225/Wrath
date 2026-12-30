"""Saved website sign-ins, and errors that an account could solve.

The app sends a link's own sign-in with it: the website's domains, its cookies and the browser that signed in. Both
the link and every cookie must belong to those domains, so a sign-in never reaches another website. No browser-wide
cookie file or arbitrary Cookie HTTP header is accepted here.
"""
import io
import re
import urllib.parse

from .runtime import safe_message
from .urls import domain_matches, hostname, is_youtube_url

YOUTUBE_BOT_CHECK = ('YouTube is temporarily blocking this connection. '
                     'Try mobile data, wait and try again later, or sign in to YouTube.')
NO_SPACE = 'There is not enough free space for this download. Free some space, then retry.'
COOKIE_HEADER = '# Netscape HTTP Cookie File'
INVALID_COOKIES = 'Could not read this website’s saved cookies. Sign in again in Settings › Cookies.'
# Sites that expect the browser that signed in. Others get yt-dlp's own, because many send phones different pages.
_SAME_BROWSER = ('instagram.com', 'instagr.am', 'reddit.com', 'redd.it')
_ACCOUNT_NEEDED = re.compile(
    r'--cookies|(?:log(?:ged|ging)?|sign(?:ed|ing)?)[\s-]?in\b|authentication|account (?:is )?required|registered users'
    r'|subscribers? only|private (?:video|post|account)', re.I)


def _own_domains(url, access):
    """The sign-in's domains when the URL is an https link to one of them, else None."""
    if not isinstance(access, dict):
        raise ValueError(INVALID_COOKIES)
    domains = access.get('domains')
    if not isinstance(domains, list) or not all(isinstance(domain, str) and '.' in domain for domain in domains):
        return None
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme != 'https' or not domain_matches((parsed.hostname or '').lower(), domains):
        return None
    return domains


def _printable_ascii(text):
    return not any(ord(c) < 32 or ord(c) >= 127 for c in text)


def browser_agent(url, access, imitating=False):
    """The User-Agent of the browser that signed in, where the site expects it or Wrath connects as that browser."""
    if not _own_domains(url, access) or not (imitating or domain_matches(hostname(url), _SAME_BROWSER)):
        return None
    agent = access.get('userAgent')
    if agent is not None and (not isinstance(agent, str) or not agent or len(agent) > 1024
                              or not _printable_ascii(agent)):
        raise ValueError('The saved sign-in is invalid. Disconnect and sign in again in Settings › Cookies.')
    return agent


def _cookie_row(original, domains):
    """A validated Netscape cookie row, None for another site's cookie, or ValueError."""
    line = original.removeprefix('#HttpOnly_')
    if not line or line.startswith('#'):
        return None
    fields = line.split('\t')
    if len(fields) != 7:
        raise ValueError(INVALID_COOKIES)
    domain = fields[0].lower()
    if not domain_matches(domain.removeprefix('.'), domains):
        # Even a manually constructed request cannot transfer credentials.
        return None
    if (fields[1] not in ('TRUE', 'FALSE') or fields[3] not in ('TRUE', 'FALSE')
            or (fields[1] == 'TRUE') != domain.startswith('.')
            or not fields[2].startswith('/') or not fields[5]
            or not re.fullmatch(r'[0-9]{0,19}', fields[4])
            or int(fields[4] or '0') > 2**63 - 1
            or not all(_printable_ascii(field) for field in fields)
            or any(c in fields[5] for c in ' ;=') or ';' in fields[6]):
        raise ValueError(INVALID_COOKIES)
    fields[0] = domain
    fields[4] = fields[4] or '0'
    return ('#HttpOnly_' if original.startswith('#HttpOnly_') else '') + '\t'.join(fields)


def cookie_jar(url, access):
    domains = _own_domains(url, access)
    if not domains:
        return []
    text = access.get('cookies')
    if text is None:
        return []
    if not isinstance(text, str) or len(text.encode('utf-8')) > 512 * 1024:
        raise ValueError(INVALID_COOKIES)
    header, *lines = text.split('\n')
    if header != COOKIE_HEADER:
        raise ValueError(INVALID_COOKIES)
    rows = [row for row in (_cookie_row(line, domains) for line in lines) if row]
    from yt_dlp.cookies import YoutubeDLCookieJar
    jar = YoutubeDLCookieJar()
    try:
        jar.load(io.StringIO('\n'.join([COOKIE_HEADER, *rows, ''])), ignore_expires=True)
    except Exception:
        raise ValueError(INVALID_COOKIES) from None
    return [cookie for cookie in jar if not cookie.is_expired()]


# How urllib3, curl and iOS say that there is no way to reach a website, most often because the iPhone is offline.
_UNREACHABLE = re.compile(r'Failed to (?:resolve|connect|establish a new connection)|Could not (?:resolve|connect)|'
                          r'nodename nor servname|Network is (?:down|unreachable)|No route to host', re.I)
# How they say that the website answered too late, or hung up in the middle.
_CUT_SHORT = (
    (re.compile(r'timed out', re.I), 'took too long to answer. Check your connection, then try again.'),
    (re.compile(r'Connection (?:aborted|broken|reset)|RemoteDisconnected|IncompleteRead|Empty reply from server|'
                r'transfer closed|EOF occurred', re.I), 'ended the connection early. Try again.'))


def _readable(message, host):
    """yt-dlp's message without the parts meant for its developers."""
    if 'No space left' in message:
        return NO_SPACE
    plain = re.split(r'\s*\(caused by |;\s*please report this issue on', message)[0].strip()
    if missing := re.search(r'^Unable to download .*(HTTP Error 4(?:04|10)\b.*)', plain):
        return f'{host or "The website"} has nothing at this link. It may have been removed. ({missing[1]})'
    for pattern, what in _CUT_SHORT:
        if pattern.search(message):
            return f'{host or "The website"} {what}'
    if _UNREACHABLE.search(message):
        return f'Wrath could not reach {host or "the website"}. Check your connection, then try again.'
    if domain_matches(host, ('tiktok.com',)) and re.search(r'Video not available, status code', message):
        return 'TikTok says this video is not available. It may be blocked in your region, under review or removed.'
    return plain


def explain(error, url):
    """The message shown to the user, and whether signing in may help."""
    message = safe_message(error) or 'Unable to access this media.'
    # yt-dlp's own text suggests command-line cookie options, which the app doesn't have.
    if is_youtube_url(url) and re.search(r'confirm you.{1,2}re not a bot', message, re.I):
        return YOUTUBE_BOT_CHECK, True
    # Leave out which of yt-dlp's extractors failed, and the site's own name for the video.
    message = re.sub(r'^\[[\w:+.-]+\] (?:[^\s:]+: )?', '', message)
    host = (hostname(url) or '').removeprefix('www.')
    site = {'instagram.com': 'Instagram', 'reddit.com': 'Reddit'}.get('.'.join(host.split('.')[-2:]))
    if _ACCOUNT_NEEDED.search(message) or (site and re.search(r'cookies|private', message, re.I)):
        # The rest of yt-dlp's message is about its command line.
        reason = re.split(r'\s*(?:Use --|See  ?\[link|\(caused by)', message)[0]
        reply, account = (f'{site or host} asks for an account for this link. '
                          'Sign in, then try again.', True)
    elif site and re.search(r'(?:\b429\b|rate.?limit|too many requests)', message, re.I):
        reason = message
        reply, account = f'{site} is rate-limiting requests. Try again later.', False
    elif site and re.search(r'(?:\b403\b|forbidden|access denied|challenge|captcha)', message, re.I):
        reason = message
        reply, account = (f'{site} denied access. Check that the link opens in your browser '
                          'and reconnect your account if needed.', True)
    else:
        return _readable(message, host), False
    return f'{reply} ({reason})'[:1200], account
