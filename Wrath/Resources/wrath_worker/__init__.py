"""Upstream yt-dlp and gallery-dl extraction; native FFmpeg handles media processing.

The native bridge (Sources/WrathBridge/Runtime.c) calls extract() and download() with a JSON
request and expects a JSON reply holding a plan, an availability, or an error message.
"""
import copy
import hashlib
import importlib
import json
import math
import os
import re
import time
from contextlib import ExitStack, contextmanager, suppress
from pathlib import Path

import certifi
import yt_dlp
from yt_dlp.networking.exceptions import HTTPError
from yt_dlp.utils import update_url_query

from . import imitation, javascript, lookup  # noqa: F401  Importing javascript gives yt-dlp an engine.
from .formats import codec_availability, make_plan, selected_formats, selector, supported_format
from .gallery import GalleryLimitError, clear_gallery_cache, download_gallery, gallery_availability, gallery_catalog
from .playlists import is_list, list_options, listing_url, open_only_video, playlist_availability, single_video
from .runtime import (
    DownloadCancelled,
    QuietLogger,
    check_cancelled,
    checkpoint,
    native_context,
    report,
    require_info,
    retry_wait,
    safe_message,
)
from .signin import browser_agent, cookie_jar, explain
from .sponsorblock import sponsor_segments
from .subtitles import download_subtitle
from .urls import is_youtube_media
from .watch import within_limit

__all__ = ['extract', 'download', 'prewarm']

lookup.use()
# The app stops waiting for a link check after 30 seconds. Shorter limits let the check itself say what went wrong.
INSPECTION_TIMEOUT = 10
# How often one track may start a new session with the site after its link is refused.
LINK_REFRESHES = 5
# YouTube at times refuses requests for its usual 10 MB, while still answering ones this small.
PIECE_SIZE = 1 << 20


class LinkRefused(ValueError):
    """The site answered 403 for a media link that it gave out itself."""


class InspectionYoutubeDL(imitation.Session):
    # Presentation only: the app renders the same structured -F catalog.
    def list_formats(self, info_dict):
        check_cancelled()

    def list_subtitles(self, video_id, subtitles, name='subtitles'):
        check_cancelled()


def request_options(data, logger):
    options = data.get('options') or {}
    inspecting = data.get('operation') == 'inspect'
    # Start with CLI defaults: bare YoutubeDL({}) has different retry defaults.
    result = copy.deepcopy(yt_dlp.parse_options(['--ignore-config']).ydl_opts)
    result.update(noplaylist=True, quiet=True, logger=logger, cachedir=data['cache'],
                  ca_certs=certifi.where(), listformats=inspecting,
                  format=selector(data.get('kind', 'video'), int(data.get('quality', 0)),
                                  options.get('videoCodec', 'automatic'), options.get('audioCodec', 'automatic'),
                                  exact_height=bool(data.get('exactQuality')), audio_track=options.get('audioTrack')))
    result.update(list_options(data.get('item'), inspecting))
    if inspecting:
        result['simulate'] = 'list_only'
        result['socket_timeout'] = INSPECTION_TIMEOUT
    else:
        # A stream with a missing piece must fail rather than be saved with a gap.
        result['skip_unavailable_fragments'] = False
        # Pieces of a split file or stream to fetch at once.
        result['concurrent_fragment_downloads'] = min(8, max(1, int(data.get('parallel') or 1)))
        # Ten retries each: about 45 seconds for a lost connection, and 17 for a piece the site refuses.
        result['retry_sleep_functions'] = {'http': retry_wait(logger.context, 8),
                                           'fragment': retry_wait(logger.context, 2)}
    access = data.get('signIn') or {}
    # Imported cookies don't say which browser they came from.
    own_browser = browser_agent(data['url'], access, imitating=True) is not None
    result['impersonate'] = imitation.target(data['url'], signed_in=own_browser)
    agent = browser_agent(data['url'], access, imitating=result['impersonate'] is not None)
    if agent:
        result['http_headers'] = {'User-Agent': agent}
    return result, cookie_jar(data['url'], access)


def prepare_plan(info, data, ydl):
    plan = make_plan(info)
    options = data.get('options') or {}
    if options.get('embedSubtitles') and data['kind'] == 'video':
        try:
            plan['subtitle'] = download_subtitle(info, options, ydl)
        except Exception:
            check_cancelled()
            plan['subtitleWarning'] = 'Saved without subtitles: the selected track could not be downloaded or read.'
    plan['sponsorSegments'] = sponsor_segments(info, options)
    return plan


@contextmanager
def _open(params, cookies, ydl_class=imitation.Session):
    with ydl_class(params) as ydl:
        for cookie in cookies:
            ydl.cookiejar.set_cookie(cookie)
        yield ydl


def _error_reply(error, data):
    if isinstance(error, DownloadCancelled):
        return json.dumps({'error': 'Cancelled'})
    if isinstance(data, dict):
        message, account = explain(error, data.get('url'))
        return json.dumps({'error': message, 'signIn': account})
    return json.dumps({'error': safe_message(error)})


def _inspect_gallery(data):
    """Gallery availability, or None to fall through to yt-dlp."""
    try:
        catalog = gallery_catalog(data)
        return gallery_availability(catalog) if catalog else None
    except (DownloadCancelled, GalleryLimitError):
        raise
    except Exception as error:
        if re.search('timed out', str(error), re.I):
            # yt-dlp would only wait for the same website again.
            raise
        # A video post may also match an image extractor. Preserve the
        # existing yt-dlp path when gallery-dl cannot find its images.
        check_cancelled()
        return None


def _inspect_media(data):
    logger = QuietLogger()
    params, cookies = request_options(data, logger)
    url = listing_url(data['url'])
    with _open(params, cookies, InspectionYoutubeDL) as ydl:
        info = ydl.extract_info(url, download=False)
        if not info and url != data['url']:
            # A channel without a Videos tab.
            info = ydl.extract_info(data['url'], download=False)
        info = open_only_video(ydl, require_info(info, logger))
        check_cancelled()
        if is_list(info):
            return playlist_availability(info, ydl)
        return codec_availability(info, ydl)


def prewarm(_request):
    """Loads what a first link check needs, so it finds the engine already warm. Importing this module has
    already loaded yt-dlp; gallery-dl is the other large package."""
    # Best effort: a real request reports real failures.
    with suppress(Exception):
        importlib.import_module('gallery_dl.extractor')
    return '{}'


def _inspect(data):
    availability = _inspect_gallery(data) if not data.get('item') else None
    return availability or imitation.attempt(data['url'], lambda: _inspect_media(data))


def extract(request):
    """Checks what a link offers (operation 'inspect'), or clears the inspection cache."""
    data = None
    try:
        data = json.loads(request)
        check_cancelled()
        if data['operation'] == 'clearInspectionCache':
            clear_gallery_cache()
            return json.dumps({'cleared': True})
        return json.dumps({'availability': within_limit(lambda: _inspect(data))})
    except (DownloadCancelled, Exception) as error:
        return _error_reply(error, data)


class _TrackProgress:
    """yt-dlp progress hook that forwards sanitized, throttled events for the active track."""

    def __init__(self, context):
        self.context = context
        self.index = 0
        self.total = None
        self.last_report = 0.0

    def start(self, index, total=None):
        """`total` is the track's size where yt-dlp could only estimate it."""
        self.index = index
        self.total = total
        self.last_report = 0.0

    def __call__(self, status):
        checkpoint(self.context)
        now = time.monotonic()
        finished = status.get('status') == 'finished'
        if not finished and now - self.last_report < 0.25:
            return
        self.last_report = now
        event = dict(type='progress', index=self.index, bytes=status.get('downloaded_bytes') or 0,
                     total=self.total or status.get('total_bytes') or status.get('total_bytes_estimate') or 0,
                     speed=status.get('speed'), eta=status.get('eta'))
        for key in ('bytes', 'total', 'speed', 'eta'):
            value = event[key]
            if value is not None and (not isinstance(value, (float, int)) or not math.isfinite(value) or value < 0):
                event[key] = None if key in ('speed', 'eta') else 0
        for key in ('bytes', 'total'):
            event[key] = min(int(event[key]), 2**63 - 1)
        if finished and not event['total']:
            event['total'] = event['bytes']
        report(self.context, event)


def _track_filename(directory, index, fmt):
    """Where a track downloads to. Retrying a download finds its partial file by this name, so the name
    changes whenever the site offers a different file for the track."""
    identity = [fmt.get(key) for key in ('format_id', 'vcodec', 'acodec', 'width', 'height', 'fps', 'filesize')]
    digest = hashlib.sha256(json.dumps(identity, default=str).encode()).hexdigest()[:12]
    extension = re.sub(r'[^a-zA-Z0-9]', '', fmt.get('ext') or 'media')
    return os.path.join(directory, f'track-{index}-{digest}.{extension}')


def _takes_ranges(fmt):
    """Whether the site serves this file a range at a time, as yt-dlp then downloads it."""
    return (fmt.get('protocol') in ('https', 'http') and bool(fmt.get('filesize'))
            and 'http_chunk_size' in (fmt.get('downloader_options') or {}))


def _smaller_requests(fmt):
    """The same file in requests small enough for a site that refused larger ones."""
    if not _takes_ranges(fmt):
        return fmt
    return {**fmt, 'downloader_options': {**fmt['downloader_options'], 'http_chunk_size': PIECE_SIZE}}


def _in_pieces(fmt, filename):
    """A YouTube file as pieces that yt-dlp can fetch several at a time, or None for any other.

    The pieces start where the partial file ends, however that part was downloaded. yt-dlp's own records count
    pieces from the start of the file, and would add them to the wrong place, so they are removed."""
    if not (_takes_ranges(fmt) and is_youtube_media(fmt['url'])):
        return None
    partial = Path(filename + '.part')
    for file in partial.parent.iterdir():
        if file.name == Path(filename).name + '.ytdl' or file.name.startswith(partial.name + '-Frag'):
            file.unlink()
    start, total = partial.stat().st_size if partial.exists() else 0, fmt['filesize']
    if start >= total:
        return None
    pieces = [{'url': update_url_query(fmt['url'], {'range': f'{first}-{min(first + PIECE_SIZE, total) - 1}'})}
              for first in range(start, total, PIECE_SIZE)]
    return {**fmt, 'protocol': 'http_dash_segments', 'fragments': pieces}


def _transfer_failure(errors):
    """Why yt-dlp gave up on a track, from the errors it logged."""
    text = ' '.join(errors)
    if re.search(r'fragment \d+ not found', text) and re.search(r'HTTP Error 4(?:04|10)\b', text):
        return 'Part of this stream is missing from the site. Retry later, or choose another quality.'
    if re.search(r'HTTP Error \d+', text):
        return f'The site stopped the download. Retry to continue. ({errors[0]})'
    if 'Giving up after' in text:
        return 'The connection was lost. Retry to continue where the download stopped.'
    if 'No space left' in text:
        return 'There is not enough free space for this download. Free some space, then retry.'
    return errors[0] if errors else 'The download stopped before it finished. Retry to continue.'


def _download_track(ydl, info, fmt, filename, context):
    # Match upstream's per-track metadata merge before calling its
    # downloader. Keep original fragments, headers and options.
    track_info = dict(info)
    track_info.pop('requested_formats', None)
    track_info.pop('requested_downloads', None)
    track_info.update(fmt)
    errors = ydl.params['logger'].errors
    errors.clear()
    try:
        success, _ = ydl.dl(filename, track_info)
    except HTTPError as error:
        # yt-dlp retries server errors, but not a refused request.
        success = False
        errors.insert(0, safe_message(error))
    if not success:
        refused = any(re.search(r'HTTP Error 403\b', error) for error in errors)
        raise (LinkRefused if refused else ValueError)(_transfer_failure(errors))
    check_cancelled(context)
    if not os.path.isfile(filename) or os.path.getsize(filename) == 0:
        raise ValueError('The downloaded media track is empty.')
    return dict(url=Path(filename).as_uri(), bytes=os.path.getsize(filename))


def _download_tracks(url, connect, directory, progress, session):
    """Downloads every selected track. A site can refuse a media link partway: YouTube limits some sessions, and
    links expire. A new session (`connect`) then checks the page again, because new links from the same session are
    refused too. The track continues from its partial file, in smaller requests."""
    context = progress.context
    ydl, info = session
    wait = retry_wait(context, 8)
    formats = selected_formats(info)
    filenames = [_track_filename(directory, index, fmt) for index, fmt in enumerate(formats)]
    parallel = ydl.params['concurrent_fragment_downloads'] > 1
    refused = False
    tracks = []
    for index, filename in enumerate(filenames):
        for attempt in range(LINK_REFRESHES + 1):
            checkpoint(context)
            fmt = formats[index]
            pieces = _in_pieces(fmt, filename) if parallel else None
            size = fmt['filesize'] if pieces else None
            if refused:
                fmt = _smaller_requests(fmt)
            progress.start(index, size)
            try:
                track = _download_track(ydl, info, pieces or fmt, filename, context)
                if size and track['bytes'] != size:
                    os.remove(filename)
                    raise ValueError('The downloaded pieces did not add up to the whole file. Retry the download.')
                tracks.append(track)
                break
            except LinkRefused as error:
                refused = True
                if attempt == LINK_REFRESHES:
                    raise
                imitation.turn_on(url, error)
                wait(n=attempt)
                ydl, info = connect()
                formats = selected_formats(info)
                # The new links must be for the same files, or the tracks wouldn't belong together.
                if [_track_filename(directory, number, fmt) for number, fmt in enumerate(formats)] != filenames:
                    raise
    return tracks


def download(request):
    """One upstream session owns extraction, cookies, format headers, and downloads."""
    context = native_context()
    data = None
    try:
        data = json.loads(request)
        if data.get('kind') == 'images':
            return json.dumps({'plan': download_gallery(data, context)})
        logger = QuietLogger(context)
        progress = _TrackProgress(context)
        directory = os.path.abspath(data['directory'])
        os.makedirs(directory, exist_ok=True)
        with ExitStack() as sessions:
            def connect():
                ydl = sessions.enter_context(_open(*request_options(data, logger)))
                ydl.add_progress_hook(progress)
                check_cancelled(context)
                info = require_info(ydl.extract_info(data['url'], download=False), logger)
                return ydl, single_video(ydl, info)

            ydl, info = imitation.attempt(data['url'], connect)
            plan = prepare_plan(info, data, ydl)
            formats = selected_formats(info)
            if any(not supported_format(fmt) for fmt in formats):
                raise ValueError('This format requires an external downloader that is unavailable on iOS.')
            # The app reads only the title, artwork and tracks from this event; subtitles can be megabytes.
            details = ('subtitle', 'sponsorSegments', 'chapters', 'postText')
            summary = {key: value for key, value in plan.items() if key not in details}
            report(context, {'type': 'resolved', 'plan': summary})
            plan['tracks'] = _download_tracks(data['url'], connect, directory, progress, (ydl, info))
            plan['warnings'] = logger.warnings
            return json.dumps({'plan': plan})
    except (DownloadCancelled, Exception) as error:
        return _error_reply(error, data)
