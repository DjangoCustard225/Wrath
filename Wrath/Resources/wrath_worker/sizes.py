"""How large a download will be. Many sites don't say, or only give a stream's peak bitrate, so Wrath asks for the
length of the file, or of some of the stream's pieces."""
import re
import time
import urllib.parse
from concurrent.futures import wait
from functools import partial
from typing import NamedTuple

from .runtime import DownloadCancelled, check_cancelled, on_thread, shared_context

# Pieces spread over a stream, whose average is within a few percent of the whole.
PIECES = 12
AT_ONCE = 4
# Seconds after which no more pieces are asked for, and to wait for each.
LIMIT = 6
ANSWER = 4


class Size(NamedTuple):
    download: int
    # The finished file is smaller than a stream in MPEG-TS pieces, whose padding isn't kept.
    file: int


class _Piece(NamedTuple):
    url: str
    seconds: float
    # From the playlist, for pieces that are parts of one file.
    bytes: int | None = None


def _length(ydl, fmt, url):
    """How many bytes the site says are at `url`, or None."""
    from yt_dlp.networking import Request
    headers = fmt.get('http_headers') or {}
    for method, extra in (('HEAD', {}), ('GET', {'Range': 'bytes=0-0'})):
        check_cancelled()
        try:
            request = Request(url, headers={**headers, 'Accept-Encoding': 'identity', **extra}, method=method,
                              extensions={'timeout': ANSWER})
            with ydl.urlopen(request) as response:
                if 'text/html' in (response.headers.get('Content-Type') or ''):
                    continue
                if response.status == 206:
                    length = (response.headers.get('Content-Range') or '').rpartition('/')[2]
                else:
                    length = response.headers.get('Content-Length') or ''
                if length.isdecimal() and int(length) > 0:
                    return int(length)
        except Exception:
            # The other way of asking may work. If not, an estimate is left.
            continue
    return None


def _lengths(ydl, fmt, pieces):
    """The pieces with the lengths the site gave in time."""
    waiting, found, deadline = list(pieces), [], time.monotonic() + LIMIT

    def ask():
        while waiting and time.monotonic() < deadline:
            try:
                piece = waiting.pop()
            except IndexError:
                return
            if length := _length(ydl, fmt, piece.url):
                found.append(piece._replace(bytes=length))

    context = shared_context()
    threads = [on_thread(ask, context) for _ in range(min(AT_ONCE, len(waiting)))]
    wait(threads)
    for thread in threads:
        thread.result()
    return found


def _sample(pieces, count=PIECES):
    if len(pieces) <= count:
        return pieces
    return [pieces[int((index + 0.5) * len(pieces) / count)] for index in range(count)]


def playlist_pieces(text, url):
    """A stream's pieces from its HLS playlist, and whether they are MPEG-TS."""
    pieces, seconds, length = [], 0.0, None
    for line in map(str.strip, text.splitlines()):
        if match := re.match(r'#EXTINF:\s*([\d.]+)', line):
            seconds = float(match[1])
        elif match := re.match(r'#EXT-X-BYTERANGE:\s*(\d+)', line):
            length = int(match[1])
        elif line and not line.startswith('#'):
            pieces.append(_Piece(urllib.parse.urljoin(url, line), seconds, length))
            seconds, length = 0.0, None
    is_audio = pieces and re.search(r'\.(?:aac|mp3|ac3|m4a|mp4|m4s)$', urllib.parse.urlparse(pieces[0].url).path)
    return pieces, bool(pieces) and '#EXT-X-MAP' not in text and not is_audio


def _stream_pieces(ydl, fmt):
    if isinstance(fragments := fmt.get('fragments'), list):
        base = fmt.get('fragment_base_url') or ''
        return [_Piece(item.get('url') or urllib.parse.urljoin(base, item['path']), item.get('duration') or 0,
                       item.get('filesize')) for item in fragments], False
    if not str(fmt.get('protocol')).startswith('m3u8'):
        return [], False
    from yt_dlp.networking import Request
    request = Request(fmt['url'], headers=fmt.get('http_headers') or {}, extensions={'timeout': ANSWER})
    with ydl.urlopen(request) as response:
        return playlist_pieces(response.read().decode('utf-8', 'replace'), fmt['url'])


def _average(fmt, seconds, sampled):
    """The site's own average is nearer than a sample, but it may really be a peak, or count separate audio too."""
    if fmt.get('vcodec') != 'none' and fmt.get('acodec') == 'none':
        return sampled
    stated = (fmt.get('tbr') or 0) * 125 * seconds
    return stated if abs(stated - sampled) < sampled * 0.1 else sampled


def _of_stream(ydl, fmt):
    pieces, padded = _stream_pieces(ydl, fmt)
    if not pieces:
        return None
    seconds = sum(piece.seconds for piece in pieces)
    if all(piece.bytes for piece in pieces):
        total = sum(piece.bytes for piece in pieces)
    else:
        chosen = _sample(pieces)
        known = _lengths(ydl, fmt, chosen)
        if len(known) * 2 < len(chosen):
            return None
        length, covered = sum(piece.bytes for piece in known), sum(piece.seconds for piece in known)
        total = length * seconds / covered if covered else length * len(pieces) / len(known)
        total = _average(fmt, seconds, total)
    if not padded:
        return Size(int(total), int(total))
    # Each packet of 188 bytes starts with 4 of its own, and the last one of every frame is filled up.
    frames = seconds * (fmt.get('fps') or 30) if fmt.get('vcodec') != 'none' else 0
    return Size(int(total), int(max(total * 0.8, total * 184 / 188 - frames * 100)))


def of_tracks(ydl, tracks):
    """The Size of each track, asked for at the same time."""
    context = shared_context()
    asked = [on_thread(partial(of_track, ydl, fmt), context) for fmt in tracks]
    wait(asked)
    return [one.result() for one in asked]


def of_track(ydl, fmt):
    """The Size of one of the site's formats, or None when it can't be told."""
    size = fmt.get('filesize')
    if isinstance(size, int) and size > 0:
        return Size(size, size)
    try:
        if fmt.get('protocol') in ('https', 'http'):
            length = _length(ydl, fmt, fmt['url'])
            return Size(length, length) if length else None
        return _of_stream(ydl, fmt)
    except DownloadCancelled:
        raise
    except Exception:
        check_cancelled()
        return None
