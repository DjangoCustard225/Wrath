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
from contextlib import contextmanager, suppress
from pathlib import Path

import certifi
import yt_dlp
from yt_dlp.networking.exceptions import HTTPError

from .formats import codec_availability, make_plan, selected_formats, selector, supported_format, track_role
from .gallery import GalleryLimitError, clear_gallery_cache, download_gallery, gallery_availability, gallery_catalog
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
from .social import social_cookie_jar, social_user_agent, user_error
from .sponsorblock import sponsor_segments
from .subtitles import download_subtitle
from .urls import is_youtube_url

__all__ = ['extract', 'download', 'prewarm']

# How often one track may ask the site for new links after its link is refused.
LINK_REFRESHES = 3


class LinkRefused(ValueError):
    """The site answered 403 for a media link that it gave out itself."""


class InspectionYoutubeDL(yt_dlp.YoutubeDL):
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
    if inspecting:
        result['simulate'] = 'list_only'
    else:
        # A stream with a missing piece must fail rather than be saved with a gap.
        result['skip_unavailable_fragments'] = False
        # Ten retries each: about 45 seconds for a lost connection, and 17 for a piece the site refuses.
        result['retry_sleep_functions'] = {'http': retry_wait(logger.context, 8),
                                           'fragment': retry_wait(logger.context, 2)}
    cookies = []
    if not is_youtube_url(data.get('url')):
        social = data.get('socialAccess') or {}
        cookies.extend(social_cookie_jar(data.get('url'), social))
        agent = social_user_agent(data.get('url'), social)
        if agent:
            result['http_headers'] = {'User-Agent': agent}
    return result, cookies


def prepare_plan(info, data, ydl):
    plan = make_plan(info, data['kind'])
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
def _open(params, cookies, ydl_class=yt_dlp.YoutubeDL):
    with ydl_class(params) as ydl:
        for cookie in cookies:
            ydl.cookiejar.set_cookie(cookie)
        yield ydl


def _error_reply(error, data):
    if isinstance(error, DownloadCancelled):
        return json.dumps({'error': 'Cancelled'})
    if isinstance(data, dict):
        return json.dumps({'error': user_error(error, data.get('url'))})
    return json.dumps({'error': safe_message(error)})


def _inspect_gallery(data):
    """Gallery availability, or None to fall through to yt-dlp."""
    try:
        catalog = gallery_catalog(data)
        return gallery_availability(catalog) if catalog else None
    except (DownloadCancelled, GalleryLimitError):
        raise
    except Exception:
        # A video post may also match an image extractor. Preserve the
        # existing yt-dlp path when gallery-dl cannot find its images.
        check_cancelled()
        return None


def prewarm(_request):
    """Loads what a first link check needs, so it finds the engine already warm. Importing this module has
    already loaded yt-dlp; gallery-dl is the other large package."""
    # Best effort: a real request reports real failures.
    with suppress(Exception):
        importlib.import_module('gallery_dl.extractor')
    return '{}'


def extract(request):
    """Inspects a link (operation 'inspect'), resolves a plan, or clears the inspection cache."""
    data = None
    try:
        data = json.loads(request)
        check_cancelled()
        operation = data.get('operation')
        if operation == 'clearInspectionCache':
            clear_gallery_cache()
            return json.dumps({'cleared': True})
        if operation == 'inspect':
            availability = _inspect_gallery(data)
            if availability:
                return json.dumps({'availability': availability})
        logger = QuietLogger()
        params, cookies = request_options(data, logger)
        with _open(params, cookies, InspectionYoutubeDL if operation == 'inspect' else yt_dlp.YoutubeDL) as ydl:
            info = require_info(ydl.extract_info(data['url'], download=False), logger)
            check_cancelled()
            if operation == 'inspect':
                return json.dumps({'availability': codec_availability(info, ydl)})
            return json.dumps({'plan': prepare_plan(info, data, ydl)})
    except (DownloadCancelled, Exception) as error:
        return _error_reply(error, data)


class _TrackProgress:
    """yt-dlp progress hook that forwards sanitized, throttled events for the active track."""

    def __init__(self, context):
        self.context = context
        self.index = 0
        self.last_report = 0.0

    def start(self, index):
        self.index = index
        self.last_report = 0.0

    def __call__(self, status):
        checkpoint(self.context)
        now = time.monotonic()
        finished = status.get('status') == 'finished'
        if not finished and now - self.last_report < 0.25:
            return
        self.last_report = now
        event = dict(type='progress', index=self.index, bytes=status.get('downloaded_bytes') or 0,
                     total=status.get('total_bytes') or status.get('total_bytes_estimate') or 0,
                     speed=status.get('speed'), eta=status.get('eta'), finished=finished)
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
    return dict(url=Path(filename).as_uri(), headers={}, role=track_role(fmt), streaming=False,
                bytes=os.path.getsize(filename))


def _download_tracks(ydl, info, data, directory, progress):
    """Downloads every selected track. Media links are signed and can stop working partway, so a refused one is
    replaced by checking the page again, and the track continues from its partial file."""
    context, logger = progress.context, ydl.params['logger']
    wait = retry_wait(context, 8)
    formats = selected_formats(info)
    filenames = [_track_filename(directory, index, fmt) for index, fmt in enumerate(formats)]
    tracks = []
    for index, filename in enumerate(filenames):
        for attempt in range(LINK_REFRESHES + 1):
            checkpoint(context)
            progress.start(index)
            try:
                tracks.append(_download_track(ydl, info, formats[index], filename, context))
                break
            except LinkRefused:
                if attempt == LINK_REFRESHES:
                    raise
                wait(n=attempt)
                info = require_info(ydl.extract_info(data['url'], download=False), logger)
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
        params, cookies = request_options(data, logger)
        directory = os.path.abspath(data['directory'])
        os.makedirs(directory, exist_ok=True)
        with _open(params, cookies) as ydl:
            check_cancelled(context)
            info = require_info(ydl.extract_info(data['url'], download=False), logger)
            plan = prepare_plan(info, data, ydl)
            formats = selected_formats(info)
            if any(not supported_format(fmt) for fmt in formats):
                raise ValueError('This format requires an external downloader that is unavailable on iOS.')
            # The app reads only the title, artwork and tracks from this event; captions can be megabytes.
            summary = {key: value for key, value in plan.items() if key not in ('subtitle', 'sponsorSegments')}
            report(context, {'type': 'resolved', 'plan': summary})
            progress = _TrackProgress(context)
            ydl.add_progress_hook(progress)
            plan['tracks'] = _download_tracks(ydl, info, data, directory, progress)
            plan['warnings'] = logger.warnings
            return json.dumps({'plan': plan})
    except (DownloadCancelled, Exception) as error:
        return _error_reply(error, data)
