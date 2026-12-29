"""Playlists, channels and pages with several videos.

A link check lists what they hold without opening each video, so it stays quick and asks little of the site. The app
then downloads the chosen videos one by one, each by its own link or, where it has none, by its place in the list.
"""
import re
import urllib.parse

from .formats import require_single_video
from .runtime import check_cancelled
from .urls import is_web_url, is_youtube_url, thumbnail_url

# YouTube lists 30 to 100 videos at a time, so more would keep the link check waiting too long.
LIST_LIMIT = 500
_CHANNEL = re.compile(r'/(?:@[^/]+|(?:channel|c|user)/[^/]+)/?')
_UNAVAILABLE = re.compile(r'\[(?:private|deleted|unavailable) video\]', re.I)
SEVERAL_VIDEOS = 'This link has several videos. Add it again to choose which to download.'


class NoVideosError(ValueError):
    """A list without a video that could be downloaded, such as a post with only photos."""


def is_list(info):
    return isinstance(info, dict) and (info.get('_type') in ('playlist', 'multi_video')
                                       or info.get('entries') is not None)


def list_options(item, inspecting):
    """yt-dlp options that list a playlist's videos, or find the one at `item`."""
    return {'extract_flat': 'in_playlist',
            'playlist_items': str(item) if item else f'1:{LIST_LIMIT if inspecting else 2}'}


def listing_url(url):
    """A YouTube channel's videos rather than its front page, which lists every one of its tabs."""
    parsed = urllib.parse.urlparse(url)
    if not is_youtube_url(url) or not _CHANNEL.fullmatch(parsed.path):
        return url
    return parsed._replace(path=parsed.path.rstrip('/') + '/videos', query='', fragment='').geturl()


def _entries(info):
    """The listed videos with their places. yt-dlp leaves out the places when it lists everything."""
    entries = list(info.get('entries') or [])
    places = info.get('requested_entries') or range(1, len(entries) + 1)
    return [(place, entry) for place, entry in zip(places, entries, strict=False) if isinstance(entry, dict)]


def open_only_video(ydl, info):
    """What `info` leads to: the video itself when a list holds just one, or the first list inside a list."""
    for _ in range(4):
        if not is_list(info):
            break
        entries = [entry for _, entry in _entries(info)]
        nested = next((entry for entry in entries if is_list(entry) and _entries(entry)), None)
        if nested:
            info = nested
        elif len(entries) == 1:
            check_cancelled()
            entry = entries[0]
            opened = entry.get('_type', 'video') == 'video'
            info = entry if opened else ydl.process_ie_result(entry, download=False)
        else:
            break
    return info


def single_video(ydl, info):
    """The one video a download needs from `info`."""
    info = open_only_video(ydl, info)
    if is_list(info):
        raise ValueError(SEVERAL_VIDEOS)
    require_single_video(info)
    return info


def _own_link(ydl, entry, page):
    """The entry's own link, if opening it leads back to the same video."""
    url = entry.get('url') if entry.get('_type') in ('url', 'url_transparent') else entry.get('webpage_url')
    if not is_web_url(url) or url == page:
        return None
    key = entry.get('ie_key')
    # Some links only make sense to the extractor that listed them.
    return url if not key or key == 'Generic' or ydl.get_info_extractor(key).suitable(url) else None


def playlist_availability(info, ydl):
    """What a list offers: its videos, without ones that can't be downloaded."""
    page = info.get('webpage_url')
    videos, unavailable = [], 0
    for place, entry in _entries(info):
        title = entry.get('title')
        if (is_list(entry) or entry.get('live_status') in ('is_live', 'is_upcoming')
                or _UNAVAILABLE.fullmatch(title or '')):
            unavailable += 1
            continue
        duration = entry.get('duration')
        videos.append(dict(
            item=place, url=_own_link(ydl, entry, page), title=str(title)[:300] if title else None,
            author=str(entry.get('uploader') or entry.get('channel') or '')[:200],
            duration=duration if isinstance(duration, (int, float)) and 0 < duration < 2**31 else None,
            thumbnail=thumbnail_url(entry)))
    if not videos:
        raise NoVideosError('There are no videos here that can be downloaded.')
    count = info.get('playlist_count')
    listed = len(videos) + unavailable
    durations = [video['duration'] for video in videos]
    return dict(choices=[], title=str(info.get('title') or info.get('id') or 'Playlist')[:300],
                author=str(info.get('uploader') or info.get('channel') or '')[:200],
                duration=sum(durations) if all(durations) else None, thumbnailAvailable=True,
                # A channel's own picture is its square avatar.
                thumbnail=videos[0]['thumbnail'] or thumbnail_url(info),
                playlist=dict(videos=videos, unavailable=unavailable,
                              # A list that fills the limit may go on; not every site says how long it is.
                              more=listed >= LIST_LIMIT and (not count or count > listed)))
