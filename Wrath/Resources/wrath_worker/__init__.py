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
from concurrent.futures import wait
from contextlib import ExitStack, contextmanager, suppress
from pathlib import Path

import certifi
import yt_dlp
from yt_dlp.networking.exceptions import HTTPError
from yt_dlp.utils import update_url_query

from . import checked, imitation, javascript, lookup, sizes  # noqa: F401  Importing javascript gives yt-dlp an engine.
from .formats import codec_availability, make_plan, selected_formats, selector, supported_format
from .gallery import GalleryLimitError, clear_gallery_cache, download_gallery, gallery_availability, gallery_catalog
from .playlists import (
    NoVideosError,
    is_list,
    list_options,
    listing_url,
    open_only_video,
    playlist_availability,
    single_video,
)
from .runtime import (
    DownloadCancelled,
    QuietLogger,
    check_cancelled,
    checkpoint,
    native_context,
    on_thread,
    report,
    require_info,
    retry_wait,
    safe_message,
)
from .signin import NO_SPACE, browser_agent, cookie_jar, explain
from .sponsorblock import sponsor_segments
from .subtitles import download_subtitle
from .urls import domain_matches, hostname, is_youtube_media
from .watch import alongside, within_limit

__all__ = ['extract', 'download', 'prewarm']

lookup.use()
# The app stops waiting for a link check after 30 seconds. Shorter limits let the check itself say what went wrong.
INSPECTION_TIMEOUT = 10
# yt-dlp waits 20 seconds for a connection that went quiet, then opens a new one. The new one usually works at once.
DOWNLOAD_TIMEOUT = 12
# How often one track may start a new session with the site after its link is refused.
LINK_REFRESHES = 5
# How many pieces of a stream to fetch at once unless Settings says otherwise.
STREAM_PIECES = 4
# YouTube at times refuses requests for its usual 10 MB, while still answering ones this small.
PIECE_SIZE = 1 << 20
# Sites whose posts hold photos or a video, and that don't mind being asked for both at once.
MIXED_SITES = ('x.com', 'twitter.com', 'tiktok.com', 'bsky.app')


class LinkFailed(ValueError):
    """The site answered with an error for a media link that it gave out itself."""


class LinkRefused(LinkFailed):
    """That error was 403, which a new session with the site may not get."""


class InspectionYoutubeDL(imitation.Session):
    # Presentation only: the app renders the same structured -F catalog.
    def list_formats(self, info_dict):
        check_cancelled()

    def list_subtitles(self, video_id, subtitles, name='subtitles'):
        check_cancelled()


def _selection(data):
    """yt-dlp's format expression for what to download."""
    options = data.get('options') or {}

    def by(**how):
        return selector(data.get('kind', 'video'), int(data.get('quality', 0)), options.get('videoCodec', 'automatic'),
                        options.get('audioCodec', 'automatic'), exact_height=bool(data.get('exactQuality')),
                        audio_track=options.get('audioTrack'), **how)
    # Downloads added before Wrath named upright videos by their width know them by their height.
    return by() + '/' + by(by='height') if data.get('exactQuality') and data.get('quality') else by()


def request_options(data, logger):
    inspecting = data.get('operation') == 'inspect'
    # Start with CLI defaults: bare YoutubeDL({}) has different retry defaults.
    result = copy.deepcopy(yt_dlp.parse_options(['--ignore-config']).ydl_opts)
    result.update(noplaylist=True, quiet=True, logger=logger, cachedir=data['cache'],
                  ca_certs=certifi.where(), listformats=inspecting,
                  format=_selection(data))
    result.update(list_options(data.get('item'), inspecting))
    if inspecting:
        result['simulate'] = 'list_only'
        result['socket_timeout'] = INSPECTION_TIMEOUT
    else:
        result['socket_timeout'] = DOWNLOAD_TIMEOUT
        # A stream with a missing piece must fail rather than be saved with a gap.
        result['skip_unavailable_fragments'] = False
        # Pieces of a stream to fetch at once. Without a choice in Settings, sites send a few several times faster.
        result['concurrent_fragment_downloads'] = min(8, max(1, int(data.get('parallel') or STREAM_PIECES)))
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


def _subtitles(info, data, ydl):
    """The part of the plan about subtitles."""
    options = data.get('options') or {}
    if not options.get('embedSubtitles') or data['kind'] != 'video':
        return {}
    try:
        return {'subtitle': download_subtitle(info, options, ydl)}
    except Exception:
        check_cancelled()
        return {'subtitleWarning': 'Saved without subtitles: the selected track could not be downloaded or read.'}


@contextmanager
def _open(params, cookies, ydl_class=imitation.Session, *, reads_links=True):
    """`reads_links` is off for a session that only makes requests, which spares it loading every site's extractor."""
    with ydl_class(params, auto_init=reads_links) as ydl:
        for cookie in cookies:
            ydl.cookiejar.set_cookie(cookie)
        yield ydl


def _report_sizes(ydl, plan, formats, context):
    """Tells how large tracks are whose turn comes later, so that progress is known from the start."""
    for index, (track, fmt) in enumerate(zip(plan['tracks'], formats, strict=True)):
        if index and not track['bytes'] and not track['estimate'] and (size := sizes.of_track(ydl, fmt)):
            report(context, dict(type='progress', index=index, bytes=0, total=size.download, estimated=True))


@contextmanager
def _alongside(work, context):
    """The Future of `work`, which runs at the same time. It is always over when this ends."""
    future = on_thread(work, context)
    try:
        yield future
    finally:
        wait([future])


def _error_reply(error, data):
    if isinstance(error, DownloadCancelled):
        return json.dumps({'error': 'Cancelled'})
    if isinstance(data, dict):
        message, account = explain(error, data.get('url'))
        return json.dumps({'error': message, 'signIn': account})
    return json.dumps({'error': safe_message(error)})


def _inspect_gallery(data):
    """Gallery availability, or None to fall through to yt-dlp, and why gallery-dl found nothing."""
    try:
        catalog = gallery_catalog(data)
        return gallery_availability(catalog) if catalog else None, None
    except (DownloadCancelled, GalleryLimitError):
        raise
    except Exception as error:
        if re.search('timed out', str(error), re.I):
            # yt-dlp would only wait for the same website again.
            raise
        # A video post may also match an image extractor. Preserve the
        # existing yt-dlp path when gallery-dl cannot find its images.
        check_cancelled()
        return None, error


def _inspect_media(data):
    """What yt-dlp offers for a link, and what a download can reuse: the video's details and the website's cookies."""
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
            return playlist_availability(info, ydl), None, []
        return codec_availability(info, ydl), info, list(ydl.cookiejar)


def prewarm(_request):
    """Loads what a first link check needs, so it finds the engine already warm. Importing this module has
    already loaded yt-dlp; gallery-dl is the other large package."""
    # Best effort: a real request reports real failures.
    with suppress(Exception):
        importlib.import_module('gallery_dl.extractor')
    return '{}'


def _inspect(data):
    if known := checked.availability(data):
        return known
    photos, media = _inspect_both(data)
    if photos:
        return photos
    checked.remember(data, *media)
    return media[0]


def _inspect_both(data):
    """What gallery-dl offers, or else what `_inspect_media` returns."""
    def inspect_media():
        return imitation.attempt(data['url'], lambda: _inspect_media(data))
    if data.get('item'):
        return None, inspect_media()
    # A post with photos doesn't wait for yt-dlp, whose thread then ends with this check.
    media = alongside(inspect_media) if domain_matches(hostname(data['url']) or '', MIXED_SITES) else None
    availability, reason = _inspect_gallery(data)
    if availability:
        return availability, None
    try:
        return None, media.result() if media else inspect_media()
    except Exception as error:
        # For photos that need an account, yt-dlp only says that there is no video.
        account = reason and explain(reason, data['url'])[1]
        if account and (isinstance(error, NoVideosError) or not explain(error, data['url'])[1]):
            raise reason from error
        raise


def _measure(data):
    """The size of the file that a download with these choices saves, if the link was checked just now."""
    check = checked.look(data)
    if not check:
        return None
    params, _ = request_options(data, QuietLogger())
    with _open(params, check.cookies, reads_links=False) as ydl:
        # The same choice as the download's, among the same formats.
        formats = [dict(fmt) for fmt in check.info.get('formats') or [check.info]]
        chosen = ydl._select_formats(formats, ydl.build_format_selector(params['format']))
        tracks = selected_formats(chosen[-1]) if chosen else []
        if not tracks:
            return None
        audio_only = data['kind'] == 'audio'

        def key(fmt):
            return fmt.get('format_id'), audio_only
        # Every quality of a video comes with the same audio, which only has to be asked for once.
        waiting = [fmt for fmt in tracks if key(fmt) not in check.sizes]
        for fmt, size in zip(waiting, sizes.of_tracks(ydl, waiting, audio_only=audio_only), strict=True):
            if size:
                check.sizes[key(fmt)] = size
        found = [check.sizes.get(key(fmt)) for fmt in tracks]
        return sum(size.file for size in found) if all(found) else None


def extract(request):
    """Checks what a link offers (operation 'inspect'), measures one of its choices, or clears the inspection
    cache."""
    data = None
    try:
        data = json.loads(request)
        check_cancelled()
        if data['operation'] == 'clearInspectionCache':
            clear_gallery_cache()
            checked.clear()
            return json.dumps({'cleared': True})
        if data['operation'] == 'measure':
            return json.dumps({'bytes': _measure(data)})
        return json.dumps({'availability': within_limit(lambda: _inspect(data))})
    except (DownloadCancelled, Exception) as error:
        return _error_reply(error, data)


class _TrackProgress:
    """yt-dlp progress hook that forwards sanitized, throttled events for the active track."""

    def __init__(self, context):
        self.context = context
        self.index = 0
        self.total = None
        self.measured = {}
        self.guess = None
        self.last_report = 0.0
        # Work alongside the download whose failure ends it.
        self.needed = None

    def start(self, index, fmt, total=None):
        """`total` is the track's size where yt-dlp could only estimate it."""
        self.index = index
        self.total = total
        self.guess = self.measured.get(fmt.get('format_id'))
        self.last_report = 0.0

    def _estimate(self, status):
        """yt-dlp goes by the pieces so far, so the size measured beforehand is the better guess at first."""
        estimate, done = status.get('total_bytes_estimate') or 0, status.get('downloaded_bytes') or 0
        if not self.guess or done >= estimate:
            return estimate
        return max(done, self.guess + (estimate - self.guess) * done / estimate)

    def __call__(self, status):
        checkpoint(self.context)
        if self.needed and self.needed.done():
            self.needed.result()
        now = time.monotonic()
        finished = status.get('status') == 'finished'
        if not finished and now - self.last_report < 0.25:
            return
        self.last_report = now
        event = dict(type='progress', index=self.index, bytes=status.get('downloaded_bytes') or 0,
                     total=self.total or status.get('total_bytes') or self._estimate(status),
                     estimated=not (self.total or status.get('total_bytes') or finished),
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
        return NO_SPACE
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
        text = ' '.join(errors)
        refused, failed = re.search(r'HTTP Error 403\b', text), 'HTTP Error' in text
        raise (LinkRefused if refused else LinkFailed if failed else ValueError)(_transfer_failure(errors))
    check_cancelled(context)
    if not os.path.isfile(filename) or os.path.getsize(filename) == 0:
        raise ValueError('The downloaded media track is empty.')
    return dict(url=Path(filename).as_uri(), bytes=os.path.getsize(filename))


def _download_tracks(url, connect, directory, progress, session, *, reused, splits_files):  # noqa: PLR0913
    """Downloads every selected track. A site can refuse a media link partway: YouTube limits some sessions, and
    links expire. A new session (`connect`) then checks the page again, because new links from the same session are
    refused too. The track continues from its partial file, in smaller requests.

    `splits_files` also fetches YouTube's files in pieces, which it sometimes refuses.
    `reused` links come from the link check, so any error may only mean that they are too old by now."""
    context = progress.context
    ydl, info = session
    pause = retry_wait(context, 8)
    formats = selected_formats(info)
    filenames = [_track_filename(directory, index, fmt) for index, fmt in enumerate(formats)]
    refused = False
    tracks = []
    for index, filename in enumerate(filenames):
        for attempt in range(LINK_REFRESHES + 1):
            checkpoint(context)
            fmt = formats[index]
            pieces = _in_pieces(fmt, filename) if splits_files else None
            size = fmt['filesize'] if pieces else None
            if refused:
                fmt = _smaller_requests(fmt)
                if not splits_files:
                    ydl.params['concurrent_fragment_downloads'] = 1
            progress.start(index, fmt, size)
            try:
                track = _download_track(ydl, info, pieces or fmt, filename, context)
                if size and track['bytes'] != size:
                    os.remove(filename)
                    raise ValueError('The downloaded pieces did not add up to the whole file. Retry the download.')
                tracks.append(track)
                break
            except LinkFailed as error:
                if attempt == LINK_REFRESHES or not (reused or isinstance(error, LinkRefused)):
                    raise
                if not reused:
                    refused = True
                    imitation.turn_on(url, error)
                    pause(n=attempt)
                reused = False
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
            def connect(check=None):
                """A session with the site and the chosen formats, from the link `check` if there was one just now."""
                ydl = sessions.enter_context(_open(*request_options(data, logger)))
                ydl.add_progress_hook(progress)
                check_cancelled(context)
                if check:
                    for cookie in check.cookies:
                        ydl.cookiejar.set_cookie(cookie)
                    info = ydl.process_ie_result(check.info, download=False)
                else:
                    info = ydl.extract_info(data['url'], download=False)
                return ydl, single_video(ydl, require_info(info, logger))

            check = checked.take(data)
            if check:
                try:
                    ydl, info = connect(check)
                except Exception:
                    check_cancelled(context)
                    logger.errors.clear()
                    check = None
            if not check:
                ydl, info = imitation.attempt(data['url'], connect)
            measured = check.sizes if check else {}
            progress.measured = {format_id: size.download for (format_id, _), size in measured.items()}
            plan = make_plan(info, progress.measured)
            formats = selected_formats(info)
            if any(not supported_format(fmt) for fmt in formats):
                raise ValueError('This format requires an external downloader that is unavailable on iOS.')
            # The app reads only the title, artwork and tracks from this event; subtitles can be megabytes.
            details = ('subtitle', 'sponsorSegments', 'chapters', 'postText')
            summary = {key: value for key, value in plan.items() if key not in details}
            report(context, {'type': 'resolved', 'plan': summary})
            # Neither has to hold up the download. Leaving this block waits for both.
            subtitles = sessions.enter_context(_alongside(lambda: _subtitles(info, data, ydl), context))
            sponsors = sessions.enter_context(
                _alongside(lambda: sponsor_segments(info, data.get('options') or {}), context))
            progress.needed = sponsors
            sessions.enter_context(_alongside(lambda: _report_sizes(ydl, plan, formats, context), context))
            plan['tracks'] = _download_tracks(data['url'], connect, directory, progress, (ydl, info),
                                              reused=check is not None, splits_files=(data.get('parallel') or 1) > 1)
            plan['sponsorSegments'] = sponsors.result()
            plan.update(subtitles.result())
            plan['warnings'] = logger.warnings
            return json.dumps({'plan': plan})
    except (DownloadCancelled, Exception) as error:
        return _error_reply(error, data)
