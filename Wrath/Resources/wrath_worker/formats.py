"""Format selection, size estimates and the download plan handed to the app."""
import math
import re
import urllib.parse
from types import MappingProxyType

from .posts import chapters, post_text
from .runtime import NO_INFO, check_cancelled
from .sizes import has_index
from .subtitles import subtitle_catalog
from .urls import thumbnail_url

# Codec choices offered in the app, by the prefixes yt-dlp reports for them.
VIDEO_CODECS = {'h264': ('avc1', 'h264'), 'hevc': ('hev1', 'hvc1', 'hevc', 'h265'),
                'av1': ('av01', 'av1'), 'vp9': ('vp09', 'vp9')}
AUDIO_CODECS = {'aac': ('mp4a', 'aac'), 'opus': ('opus',)}


def _codec_pattern(codecs, choice):
    return '(' + '|'.join(codecs[choice]) + ')' if choice in codecs else None


# Added to every format, for selector expressions.
LINES = 'wrath_lines'


def lines(fmt):
    """What a format is called by, such as 1080 for 1080p: an upright video's width, and any other's height."""
    sizes = [fmt[key] for key in ('width', 'height') if _positive(fmt.get(key))]
    return min(sizes) if sizes and _positive(fmt.get('height')) else None


# Format IDs that can be placed in a selector expression without escaping.
_TRACK_ID = re.compile(r'^[A-Za-z0-9_.-]{1,64}$')


def selector(kind, height, video_codec='automatic', audio_codec='automatic', *, exact_height=False,  # noqa: PLR0913
             audio_track=None, by=LINES):
    cap = (f'[{by}={height}]' if exact_height else f'[{by}<=?{height}]') if height else ''
    video = _codec_pattern(VIDEO_CODECS, video_codec)
    audio = _codec_pattern(AUDIO_CODECS, audio_codec)
    vf = f'[vcodec~="^{video}"]' if video else ''
    af = f'[acodec~="^{audio}"]' if audio else ''
    # A chosen audio track comes first; the standard expression remains the fallback if it disappears.
    track = audio_track if isinstance(audio_track, str) and _TRACK_ID.match(audio_track) else None
    if kind == 'audio':
        return (f'{track}/' if track else '') + f'ba{af}/b{af}'
    # The standard best-video expression, constrained only by user selections.
    video_audio_filter = f'[acodec~="^(none|{audio[1:-1]})"]' if audio else ''
    pinned = f'bv{cap}{vf}+{track}/' if track else ''
    return f'{pinned}bv*{cap}{vf}{video_audio_filter}+ba{af}/b{cap}{vf}{af}'


def _audio_codec_name(acodec):
    return next((name for name, prefixes in AUDIO_CODECS.items() if acodec.startswith(prefixes)),
                acodec.split('.')[0])


def _whole(value, scale=1):
    return int(round(value * scale)) if _positive(value) else None


def audio_tracks(formats, duration):
    """Separate audio tracks, best first, as yt-dlp ranks them. `formats` must already be sorted."""
    tracks, seen = [], set()
    for fmt in reversed(formats):
        acodec, format_id = str(fmt.get('acodec') or ''), str(fmt.get('format_id') or '')
        if (fmt.get('vcodec') != 'none' or acodec in ('', 'none') or not _TRACK_ID.match(format_id)
                or format_id in seen):
            continue
        seen.add(format_id)
        language = fmt.get('language')
        tracks.append(dict(
            id=format_id, codec=_audio_codec_name(acodec), bitrate=_whole(fmt.get('abr') or fmt.get('tbr')),
            sampleRate=_whole(fmt.get('asr')), channels=_whole(fmt.get('audio_channels')),
            language=language if isinstance(language, str) and language else None,
            stableVolume=format_id.endswith('-drc'), estimatedBytes=estimated_track_bytes(fmt, duration),
            exactSize=_positive(fmt.get('filesize'))))
    return tracks


def require_single_video(info):
    if not isinstance(info, dict):
        raise ValueError(NO_INFO)
    if info.get('is_live'):
        raise ValueError('Live streams are not supported. Try again after the stream has ended.')


def _plan_track(fmt, duration, sizes):
    url = fmt.get('url', '')
    if urllib.parse.urlparse(url).scheme not in ('https', 'http'):
        raise ValueError('This source did not provide a downloadable HTTP stream.')
    protocol = fmt.get('protocol') or 'https'
    if protocol not in ('https', 'http', 'm3u8', 'm3u8_native', 'http_dash_segments'):
        raise ValueError('This stream format is not supported yet.')
    return dict(url=url, bytes=fmt.get('filesize'),
                estimate=sizes.get(fmt.get('format_id')) or estimated_track_bytes(fmt, duration))


def make_plan(info, sizes=MappingProxyType({})):
    """`sizes` are what the link check measured, by format ID."""
    require_single_video(info)
    tracks = [_plan_track(fmt, info.get('duration'), sizes) for fmt in selected_formats(info)]
    if not tracks or len(tracks) > 2:
        raise ValueError('No compatible media tracks were found.')
    return dict(title=info.get('title') or info.get('id') or 'Download',
                author=info.get('uploader') or info.get('channel') or '',
                thumbnail=thumbnail_url(info), tracks=tracks, chapters=chapters(info),
                # What people write under a YouTube video is mostly links, and can be pages long.
                postText='' if info.get('extractor_key') == 'Youtube' else post_text(info))


def _positive(value):
    return isinstance(value, (int, float)) and math.isfinite(value) and 0 < value < 2**63


def estimated_track_bytes(fmt, duration, audio_only=False):
    # Audio extracted from a combined stream must not include the video bytes.
    extracting_audio = audio_only and fmt.get('vcodec') != 'none'
    if not extracting_audio:
        for field in ('filesize', 'filesize_approx'):
            if _positive(fmt.get(field)):
                return int(fmt[field])
    bitrate = fmt.get('abr') if extracting_audio else fmt.get('tbr')
    if not _positive(bitrate) and not extracting_audio:
        rates = [fmt.get(key) for key in ('vbr', 'abr') if _positive(fmt.get(key))]
        bitrate = sum(rates) if rates else None
    if _positive(duration) and _positive(bitrate):
        size = duration * bitrate * 1000 / 8
        if _positive(size):
            return int(size)
    return None


def _estimated_bytes(tracks, duration, audio_only):
    video, *rest = tracks
    if rest and video.get('manifest_url') and all(
            str(t.get('protocol')).startswith('m3u8') and t.get('manifest_url') == video['manifest_url']
            for t in tracks):
        # An HLS stream's bitrate counts the separate audio played with it.
        tracks = [video]
    sizes = [estimated_track_bytes(track, duration, audio_only=audio_only) for track in tracks]
    return sum(sizes) if all(size is not None for size in sizes) else None


def supported_format(fmt):
    """Formats yt-dlp's built-in downloaders can fetch on iOS, without DRM or external tools."""
    if not isinstance(fmt, dict):
        return False
    from yt_dlp.downloader import get_suitable_downloader
    from yt_dlp.downloader.dash import DashSegmentsFD
    from yt_dlp.downloader.hls import HlsFD
    from yt_dlp.downloader.http import HttpFD
    return (urllib.parse.urlparse(fmt.get('url', '')).scheme in ('https', 'http')
            and not fmt.get('has_drm')
            and get_suitable_downloader(dict(fmt), {}) in (HttpFD, HlsFD, DashSegmentsFD))


def selected_formats(info):
    if not isinstance(info, dict):
        raise ValueError(NO_INFO)
    formats = info.get('requested_formats')
    return [fmt for fmt in formats if isinstance(fmt, dict)] if formats else [info]


def _offered_codecs(codecs, field, formats):
    return ('automatic', *[c for c, prefixes in codecs.items()
                           if any(str(f.get(field) or '').startswith(prefixes) for f in formats)])


def _video_lines(formats):
    offered = {lines(f) for f in formats if f.get('vcodec') != 'none'}
    return sorted({int(count) for count in offered if count and count <= 65536 and int(count) == count})


def _choice(ydl, formats, combination, duration):
    """The choice for one (kind, height, video, audio) combination, or None when no format satisfies it."""
    kind, height, video, audio = combination
    check_cancelled()
    spec = selector(kind, height, video, audio, exact_height=True)
    selected = list(ydl.build_format_selector(spec)({
        'formats': formats,
        'has_merged_format': any(f.get('vcodec') != 'none' and f.get('acodec') != 'none' for f in formats),
        'incomplete_formats': all(f.get('vcodec') == 'none' for f in formats)
        or all(f.get('acodec') == 'none' for f in formats),
    }))
    if not selected:
        return None
    tracks = selected_formats(selected[0])
    if all(f.get('acodec' if kind == 'audio' else 'vcodec') == 'none' for f in tracks):
        return None
    size = _estimated_bytes(tracks, duration, kind == 'audio')
    whole = kind == 'video' or all(f.get('vcodec') == 'none' for f in tracks)
    return dict(kind=kind, quality=height, videoCodec=video, audioCodec=audio,
                estimatedBytes=size if size is not None and 0 < size < 2**63 else None,
                # Otherwise it can be measured, as can the audio inside an MP4.
                exactSize=all(_positive(f.get('filesize')) for f in tracks) if whole
                else not all(has_index(f) for f in tracks))


def codec_availability(info, ydl):
    require_single_video(info)
    formats = [dict(fmt) for fmt in (info.get('formats') or [info]) if supported_format(fmt)]
    video_codecs = _offered_codecs(VIDEO_CODECS, 'vcodec', formats)
    audio_codecs = _offered_codecs(AUDIO_CODECS, 'acodec', formats)
    heights = _video_lines(formats)
    combinations = [('video', height, video, audio)
                    for height in (0, *heights) for video in video_codecs for audio in audio_codecs]
    combinations += [('audio', 0, 'automatic', audio) for audio in audio_codecs]
    # Upstream has already sorted extracted formats. Select from the same in-memory
    # catalog for each choice; no additional page, probe, or HEAD requests.
    ydl.sort_formats(dict(formats=formats, _format_sort_fields=info.get('_format_sort_fields')))
    choices = [choice for combination in combinations
               if (choice := _choice(ydl, formats, combination, info.get('duration')))]
    thumbnail = thumbnail_url(info)
    return dict(choices=choices, exactQualities=True, thumbnailAvailable=thumbnail is not None,
                audioTracks=audio_tracks(formats, info.get('duration')),
                thumbnail=thumbnail, subtitles=[metadata for metadata, _ in subtitle_catalog(info)],
                title=str(info.get('title') or info.get('id') or '')[:300],
                author=str(info.get('uploader') or info.get('channel') or '')[:200],
                duration=info.get('duration'))
