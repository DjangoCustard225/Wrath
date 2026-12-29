"""Photo posts and albums, with any videos among them, through gallery-dl. Never profiles or feeds."""
import copy
import hashlib
import itertools
import json
import logging
import shutil
import threading
import time
import urllib.parse
from concurrent.futures import FIRST_EXCEPTION, ThreadPoolExecutor, wait
from pathlib import Path

import requests

from . import posts, reddit
from .runtime import checkpoint, report, retry_wait, stop_with
from .signin import browser_agent, cookie_jar
from .urls import domain_matches, hostname
from .watch import contacting

GALLERY_EXTENSIONS = frozenset(('jpg', 'jpeg', 'png', 'gif', 'webp', 'avif', 'heic'))
VIDEO_EXTENSIONS = frozenset(('mp4', 'm4v', 'mov', 'webm'))
GALLERY_DOMAINS = ('reddit.com', 'redd.it', 'imgur.com', 'instagram.com', 'twitter.com', 'x.com', 'pixiv.net',
                   'flickr.com', 'flic.kr', 'deviantart.com', 'tumblr.com', 'bsky.app', 'pinterest.com', 'pin.it',
                   'tiktok.com')
ALLOWED_EXTRACTORS = ('PostExtractor', 'ImageExtractor', 'GalleryExtractor', 'AlbumExtractor',
                      'SubmissionExtractor', 'TweetExtractor', 'StatusExtractor', 'WorkExtractor',
                      'DeviationExtractor', 'PinExtractor', 'PhotoExtractor')
# The short links apps share (reddit.com/r/…/s/…, pin.it, vm.tiktok.com). Each resolves one redirect, and the
# post it leads to must pass the same checks as any other link.
SHARE_LINK_EXTRACTORS = ('RedditRedirectExtractor', 'PinterestPinitExtractor', 'TiktokVmpostExtractor')
GALLERY_LIMIT = 200
# How long, and how often, to wait for a site that asks for a pause.
LONGEST_WAIT = 5
MOST_WAITS = 2
# How often one file is tried again, which waits about 23 seconds in all.
FILE_RETRIES = 6
# How many of a post's files download at the same time. Most are small, so waiting for each answer took longest.
FILES_AT_ONCE = 4
GALLERY_IMAGE_LIMIT = 100 * 1024 * 1024
GALLERY_TOTAL_LIMIT = 2 * 1024 * 1024 * 1024
# What websites call photos and videos. Anything else is usually a page that says why there is none.
MEDIA_TYPES = ('image/', 'video/', 'application/octet-stream', 'binary/octet-stream', 'application/mp4')
CACHE_SECONDS = 180
CACHE_SIZE = 4
# (url, social-access digest) -> (monotonic time, catalog). Inspection results reused by the download.
GALLERY_CACHE = {}


class GalleryLimitError(ValueError):
    pass


def gallery_extractor(url):
    """Only bounded post/album extractors; never crawl profiles or feeds."""
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme not in ('http', 'https') or parsed.username or parsed.password:
        return None
    host = (parsed.hostname or '').lower()
    if Path(parsed.path).suffix[1:].lower() not in GALLERY_EXTENSIONS and not domain_matches(host, GALLERY_DOMAINS):
        return None
    from gallery_dl import config, extractor
    # Extractor token caches must not create plaintext credentials outside the
    # app's Keychain-backed cookie settings, including in gallery-dl's defaults.
    config.set(('cache',), 'file', ':memory:')
    instance = extractor.find(url)
    if not instance or instance.subcategory == 'reel':
        return None
    name = instance.__class__.__name__
    allowed = name.endswith(ALLOWED_EXTRACTORS) or name in SHARE_LINK_EXTRACTORS or name == 'DirectlinkExtractor'
    return instance if allowed else None


def close_gallery(catalog):
    for session in catalog['sessions']:
        session.close()


def clear_gallery_cache():
    for _, catalog in GALLERY_CACHE.values():
        close_gallery(catalog)
    GALLERY_CACHE.clear()


def _expire_cache():
    for old_key, (stamp, catalog) in list(GALLERY_CACHE.items()):
        if time.monotonic() - stamp > CACHE_SECONDS:
            GALLERY_CACHE.pop(old_key)
            close_gallery(catalog)


def _remember(key, catalog):
    while len(GALLERY_CACHE) >= CACHE_SIZE:
        close_gallery(GALLERY_CACHE.pop(next(iter(GALLERY_CACHE)))[1])
    GALLERY_CACHE[key] = (time.monotonic(), catalog)


# Where websites keep a post's text. A photo's own "description" can be its text for blind people instead, so this
# is only for what describes the whole post.
POST_TEXTS = ('content', 'text', 'selftext', 'caption', 'description', 'body')


def _describe(catalog, metadata, extractor_name, post):
    """Fills in the post's title, author and text from `metadata`, which describes all of it if `post` is set."""
    title = metadata.get('title')
    texts = [metadata.get(key) for key in POST_TEXTS] if post else []
    text = next((text for text in texts if isinstance(text, str) and text.strip()), '')
    if not text:
        title = title or metadata.get('description') or metadata.get('caption')
        if not title and extractor_name == 'DirectlinkExtractor':
            title = metadata.get('filename')
    catalog['title'], catalog['text'] = posts.title_and_text(title, text)
    user = (metadata.get('author') or metadata.get('user') or metadata.get('uploader')
            or metadata.get('username') or '')
    if isinstance(user, dict):
        user = next((user[key] for key in ('name', 'displayName', 'username', 'handle') if user.get(key)), '')
    catalog['author'] = user[:120] if isinstance(user, str) else ''


def _wait_briefly(url):
    """gallery-dl's `wait`, which could sleep for an hour, or forever repeat a request that the site keeps refusing."""
    waits = itertools.count(1)

    def wait(seconds=None, **_options):
        if seconds is None or float(seconds) > LONGEST_WAIT or next(waits) > MOST_WAITS:
            raise GalleryLimitError(f'{hostname(url)} is limiting requests from this account or connection. '
                                    'Try again in a few minutes.')
        time.sleep(float(seconds))
    return wait


class _Collector:
    """Walks an extractor and its nested queue entries, gathering photos and videos into a catalog."""

    def __init__(self, data, context):
        self.data = data
        self.context = context
        self.catalog = dict(files=[], sessions=[], title='', author='', text='', skippedVideos=0)
        self.visited = set()
        self.media_seen = set()
        self.access = data.get('signIn', {})
        self.cookies = cookie_jar(data['url'], self.access)

    def _configure(self, instance):
        # gallery-dl's messages can contain signed links and aren't shown anywhere, so they are dropped.
        instance.log = logging.Logger('wrath.gallery')
        instance.log.addHandler(logging.NullHandler())
        original_config = instance.config
        # A check has less time than a download: seconds to connect, then to answer.
        timeout = (5, 10) if self.data.get('operation') == 'inspect' else 15
        overrides = {'retries': 1, 'timeout': timeout, 'sleep-request': 0, 'sleep-429': 1,
                     'recursion': 0, 'comments': 0, 'selftext': False, 'cookies-update': False,
                     # The music under a TikTok slideshow isn't part of the post.
                     'audio': False}
        if instance.category == 'instagram':
            # Finished video files, rather than separate picture and sound.
            overrides['videos'] = 'merged'
        agent = browser_agent(instance.url, self.access)
        if agent:
            overrides['user-agent'] = agent
        instance.config = lambda name, default=None: overrides.get(name, original_config(name, default))

    def _open_session(self, instance):
        # Initialize the upstream session before site-specific API calls so
        # saved Reddit cookies are available without a plaintext cookie file.
        instance._init_options()
        instance._init_session()
        self.catalog['sessions'].append(instance.session)
        instance.cookies = instance.session.cookies
        if instance.cookies_domain is not None:
            instance._init_cookies()
        # Anyone can see where a Reddit share link leads, and Reddit refuses the question more often with an account.
        for cookie in self.cookies if instance.__class__.__name__ != 'RedditRedirectExtractor' else ():
            instance.session.cookies.set_cookie(copy.copy(cookie))

    def visit(self, instance, depth=0):
        checkpoint(self.context)
        if instance.url in self.visited:
            return
        if depth > 2 or len(self.visited) >= 8:
            raise GalleryLimitError('This gallery links to too many collections. Use a direct post or album link.')
        self.visited.add(instance.url)
        self._configure(instance)
        original_request = instance.request

        def request(*args, **kwargs):
            checkpoint(self.context)
            contacting(args[0] if args else instance.url)
            if instance.category == 'reddit':
                response = self._ask_reddit(original_request, *args, **kwargs)
            else:
                response = original_request(*args, **kwargs)
            checkpoint(self.context)
            if response.status_code == 200:
                # gallery-dl would drop this good answer and wait because no further requests are allowed for now.
                response.headers.pop('x-ratelimit-remaining', None)
            return response

        instance.request = request
        instance.wait = _wait_briefly(instance.url)
        try:
            self._open_session(instance)
            self._collect(instance, depth)
        except Exception:
            if instance.__class__.__name__ != 'RedditSubmissionExtractor' or not self._add_embedded_photos(instance):
                raise
        finally:
            # Native contexts belong to one bridge call and must never survive
            # in the short-lived inspection cache for a later download thread.
            instance.request = original_request

    def _collect(self, instance, depth):
        for index, message in enumerate(instance):
            checkpoint(self.context)
            if index > 1000:
                raise GalleryLimitError('This link contains too much media. Use an individual post or album.')
            self._handle(message, instance, depth)

    def _ask_reddit(self, request, url, **kwargs):
        """The answer to gallery-dl's request, asked again as a browser if Reddit refuses."""
        from gallery_dl.exception import HttpError
        try:
            response = request(url, **kwargs)
            if response.status_code < 400:
                return response
        except HttpError:
            pass
        checkpoint(self.context)
        return reddit.answer_as_browser(url, kwargs.get('params'), self.access, self.context)

    def _add_embedded_photos(self, instance):
        """Adds a Reddit post's photos from its public page. Returns whether there were any."""
        catalog = self.catalog
        if catalog['files']:
            return False
        title, author, photos = reddit.embedded_photos(instance.url, instance.groups[0], self.context)
        for url in photos:
            catalog['files'].append(dict(url=url, session=instance.session, headers={}, video=False))
        if photos:
            catalog['title'], catalog['author'] = title[:300], author[:120]
        return bool(photos)

    def _handle(self, message, instance, depth):
        from gallery_dl.extractor.message import Message
        catalog = self.catalog
        if message[0] == Message.Queue:
            nested = gallery_extractor(message[1])
            if nested:
                self.visit(nested, depth + 1)
            else:
                catalog['skippedVideos'] += 1
            return
        if message[0] not in (Message.Directory, Message.Url):
            return
        metadata = message[2]
        if not catalog['title']:
            _describe(catalog, metadata, instance.__class__.__name__, message[0] == Message.Directory)
        if message[0] != Message.Url:
            return
        url = message[1]
        if url in self.media_seen:
            return
        self.media_seen.add(url)
        extension = str(metadata.get('extension') or Path(urllib.parse.urlsplit(url).path).suffix[1:]).lower()
        video = extension in VIDEO_EXTENSIONS
        if not (video or extension in GALLERY_EXTENSIONS) or urllib.parse.urlsplit(url).scheme not in ('http', 'https'):
            catalog['skippedVideos'] += 1
            return
        if len(catalog['files']) >= GALLERY_LIMIT:
            raise GalleryLimitError('This gallery has more than 200 photos and videos. Use a smaller post or album.')
        headers = metadata.get('_http_headers') or {}
        headers = {k: v for k, v in headers.items() if k.lower() in ('referer', 'user-agent', 'accept')}
        catalog['files'].append(dict(url=url, session=instance.session, headers=headers, video=video))


def gallery_catalog(data, context=None, consume=False):
    """The files behind a gallery link, or None when there isn't a photo among them. yt-dlp offers more for videos.

    Inspection caches the catalog for a few minutes; the download consumes that entry.
    """
    access = json.dumps(data.get('signIn', {}), sort_keys=True).encode()
    key = (data['url'], hashlib.sha256(access).hexdigest())
    _expire_cache()
    if key in GALLERY_CACHE:
        return GALLERY_CACHE.pop(key)[1] if consume else GALLERY_CACHE[key][1]
    root = gallery_extractor(data['url'])
    if root is None:
        return None
    collector = _Collector(data, context)
    catalog = collector.catalog
    try:
        collector.visit(root)
        if all(file['video'] for file in catalog['files']):
            close_gallery(catalog)
            return None
        if not catalog['title']:
            catalog['title'] = (catalog['author'] + ' photos').strip() if catalog['author'] else 'Photo gallery'
        if not consume:
            _remember(key, catalog)
        return catalog
    except BaseException:
        close_gallery(catalog)
        raise


def _thumbnail(catalog):
    return next(file['url'] for file in catalog['files'] if not file['video'])


def gallery_availability(catalog):
    files = catalog['files']
    return dict(choices=[], thumbnailAvailable=False, title=catalog['title'], author=catalog['author'],
                thumbnail=_thumbnail(catalog), gallery=dict(
                    count=len(files), videos=sum(file['video'] for file in files),
                    skippedVideos=catalog['skippedVideos']))


IMAGE_SIGNATURES = ((b'\xff\xd8\xff', 'jpg'), (b'\x89PNG\r\n\x1a\n', 'png'), (b'GIF87a', 'gif'), (b'GIF89a', 'gif'))
HEIF_BRANDS = (b'heic', b'heix', b'hevc', b'hevx', b'mif1', b'msf1')


def image_extension(signature):
    """The extension matching an image file's leading bytes, or None if it is not a supported image."""
    extension = next((ext for prefix, ext in IMAGE_SIGNATURES if signature.startswith(prefix)), None)
    if extension:
        return extension
    if signature.startswith(b'RIFF') and signature[8:12] == b'WEBP':
        return 'webp'
    if signature[4:8] != b'ftyp':
        return None
    brands = signature[8:]
    if b'avif' in brands or b'avis' in brands:
        return 'avif'
    return 'heic' if any(brand in brands for brand in HEIF_BRANDS) else None


def video_extension(signature):
    """The extension matching a video file's leading bytes, or None if it is not a supported video."""
    if signature.startswith(b'\x1a\x45\xdf\xa3'):
        return 'webm'
    if signature[4:8] != b'ftyp' or signature[8:11] == b'M4A' or image_extension(signature):
        return None
    return 'mov' if signature[8:12] == b'qt  ' else 'mp4'


def _fetch_file(media, target, context, progress):  # noqa: PLR0914
    """Streams one photo or video to target, continuing what an earlier attempt left there."""
    received = target.stat().st_size if target.is_file() else 0
    headers = media['headers'] | {'Accept-Encoding': 'identity'} | (
        {'Range': f'bytes={received}-'} if received else {})
    with media['session'].get(media['url'], headers=headers, stream=True, timeout=(15, 20)) as response:
        continues = (response.status_code == requests.codes.partial_content
                     and response.headers.get('Content-Range', '').startswith(f'bytes {received}-'))
        if received and not continues:
            # A website that can't continue sends the whole file, or refuses and is asked for all of it next.
            target.unlink()
            received = 0
            if response.status_code in (requests.codes.partial_content,
                                        requests.codes.requested_range_not_satisfiable):
                raise requests.ConnectionError('The rest of the file could not be continued.')
        response.raise_for_status()
        content_type = response.headers.get('Content-Type', '').split(';')[0].strip().lower()
        if content_type and not content_type.startswith(MEDIA_TYPES):
            raise ValueError('The website returned a page instead of a photo or video. Check access to this post.')
        length = int(response.headers.get('Content-Length') or 0)
        total = received + length if length > 0 else 0
        with target.open('ab') as output:
            for chunk in response.iter_content(64 * 1024):
                progress.count_received(len(chunk))
                checkpoint(context)
                output.write(chunk)
                received += len(chunk)
                if received > GALLERY_IMAGE_LIMIT and not media['video']:
                    raise ValueError('An image was larger than the 100 MB limit, so the download was stopped.')
                progress.update(media, received, min(0.99, received / total if total > 0 else 0))
    checkpoint(context)
    if received == 0 or (total > 0 and received != total and not response.headers.get('Content-Encoding')):
        raise requests.ConnectionError('The file was incomplete.')


def _download_file(media, target, context, progress):
    """Fetches one photo or video, and again after a dropped connection or a busy server, as yt-dlp does for videos."""
    pause = retry_wait(context, 8)
    for attempt in range(FILE_RETRIES + 1):
        try:
            _fetch_file(media, target, context, progress)
            return
        except requests.HTTPError as error:
            status = error.response.status_code
            busy = status == requests.codes.too_many_requests or status >= requests.codes.server_error
            if not busy or attempt == FILE_RETRIES:
                raise ValueError(f'The site stopped the download. Retry to continue. (HTTP Error {status})') from error
        except (requests.ConnectionError, requests.Timeout, requests.exceptions.ChunkedEncodingError) as error:
            if attempt == FILE_RETRIES:
                raise ValueError('The connection was lost. Retry to continue where the download stopped.') from error
        pause(n=attempt)


class _GalleryProgress:
    """Adds up what the files have received. They report from several threads."""

    def __init__(self, context, files):
        self.context = context
        self.files = files
        self.lock = threading.Lock()
        self.bytes = [0] * len(files)
        self.fractions = [0.0] * len(files)
        # Only what came over the network, and while it did. Neither files kept from a failed attempt nor a pause
        # say anything about the speed.
        self.received_bytes = 0
        self.receiving_seconds = 0.0
        self.last_received = time.monotonic()
        self.last_report = 0.0

    def count_received(self, size):
        with self.lock:
            now = time.monotonic()
            self.received_bytes += size
            self.receiving_seconds += min(now - self.last_received, 2)
            self.last_received = now

    def update(self, media, received, fraction):
        """Notes how far a file is, which is all of it when `fraction` is 1."""
        index = media['index']
        with self.lock:
            self.bytes[index], self.fractions[index] = received, fraction
            if sum(self.bytes) > GALLERY_TOTAL_LIMIT:
                raise ValueError('This gallery was larger than the 2 GB limit, so the download was stopped.')
            now = time.monotonic()
            if fraction < 1 and now - self.last_report < 0.25:
                return
            self.last_report = now
            # The first file still on its way stands for all of them.
            unfinished = [number for number, done in enumerate(self.fractions) if done < 1]
            current = unfinished[0] if unfinished else len(self.files) - 1
            report(self.context, dict(type='galleryProgress', bytes=sum(self.bytes),
                                      fraction=sum(self.fractions) / len(self.files),
                                      fileIndex=min(len(self.files), len(self.files) - len(unfinished) + 1),
                                      fileCount=len(self.files), isVideo=self.files[current]['video'],
                                      speed=self.received_bytes / max(0.1, self.receiving_seconds)))


def _stored_file(media, folder, context, progress):
    """The downloaded photo or video and its plan entry, reusing one that a failed attempt already finished."""
    # Signed links change between attempts, so only the file's place and path identify it.
    path = urllib.parse.urlsplit(media['url']).path
    stored = folder / hashlib.sha256(f'{media["index"]}|{path}'.encode()).hexdigest()
    if not stored.is_file():
        partial = stored.with_suffix('.part')
        _download_file(media, partial, context, progress)
        partial.rename(stored)
    with stored.open('rb') as content:
        signature = content.read(64)
    # Sites often serve a different format than the URL suggests; name the file after its contents.
    extension = image_extension(signature) or video_extension(signature)
    if extension is None:
        stored.unlink()
        raise ValueError('The website did not return a photo or video. Retry, or check the post link.')
    size = stored.stat().st_size
    progress.update(media, size, 1)
    return stored, dict(filename=f'{media["index"] + 1:03d}.{extension}', bytes=size)


def _store_files(files, folder, context, progress):
    """Downloads every file, several at once, and returns them in the post's order."""
    stop = threading.Event()

    def store(media):
        stop_with(stop)
        checkpoint(context)
        return _stored_file(media, folder, context, progress)
    with ThreadPoolExecutor(FILES_AT_ONCE, thread_name_prefix='Wrath.Photos') as pool:
        waiting = [pool.submit(store, media) for media in files]
        finished, _ = wait(waiting, return_when=FIRST_EXCEPTION)
        failed = next((file for file in finished if file.exception()), None)
        if failed:
            # The others only stop because of this one.
            stop.set()
            raise failed.exception()
        return [file.result() for file in waiting]


def download_gallery(data, context):
    catalog = gallery_catalog(data, context, consume=True)
    if catalog is None:
        raise ValueError('No supported photos were found. Check the post link again.')
    plan = dict(title=catalog['title'], author=catalog['author'], thumbnail=_thumbnail(catalog),
                postText=catalog['text'], tracks=[], galleryFiles=[], warnings=[])
    if catalog['skippedVideos']:
        plan['warnings'].append('Some attachments were not included')
    # Files collect in one folder, which survives a failed attempt, then move to the finished gallery.
    directory, downloads = Path(data['directory']) / 'gallery', Path(data['directory']) / 'images'
    files = [{**file, 'index': index} for index, file in enumerate(catalog['files'])]
    try:
        shutil.rmtree(directory, ignore_errors=True)
        directory.mkdir(parents=True)
        downloads.mkdir(exist_ok=True)
        report(context, {'type': 'resolved', 'plan': plan})
        for path, file in _store_files(files, downloads, context, _GalleryProgress(context, files)):
            path.rename(directory / file['filename'])
            plan['galleryFiles'].append(file)
        return plan
    finally:
        close_gallery(catalog)
