"""Unit tests for the pure helpers in the bundled Python worker package.

Run after `python3 Scripts/Prepare.py`:  python3 -m unittest discover -s Tests
"""
import contextlib
import http.server
import io
import json
import os
import random
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import types
import unittest
from pathlib import Path
from unittest import mock

RESOURCES = Path(__file__).resolve().parent.parent / 'Wrath' / 'Resources'
sys.path[:0] = [str(RESOURCES), str(RESOURCES / 'packages')]
# The native bridge exists only inside the app. Long-running helpers poll it for cancellation.
native = types.ModuleType('wrath_native')
native.cancelled = lambda context=None: False
native.checkpoint = lambda context=None: False
sys.modules.setdefault('wrath_native', native)

import requests  # noqa: E402
import wrath_worker  # noqa: E402
import yt_dlp  # noqa: E402
from wrath_worker import (  # noqa: E402
    checked,
    formats,
    gallery,
    imitation,
    javascript,
    lookup,
    playlists,
    posts,
    reddit,
    runtime,
    signin,
    sizes,
    sponsorblock,
    subtitles,
    urls,
    watch,
)
from yt_dlp.networking.common import Request  # noqa: E402
from yt_dlp.networking.exceptions import CertificateVerifyError, TransportError  # noqa: E402


class PrewarmTests(unittest.TestCase):
    def test_prewarm_replies_with_an_empty_result_and_loads_the_engine(self):
        self.assertEqual(wrath_worker.prewarm('{}'), '{}')
        self.assertIn('gallery_dl.extractor', sys.modules)


class SubtitleTests(unittest.TestCase):
    def test_parses_webvtt_and_srt_timestamps(self):
        content = 'WEBVTT\n\n00:01.000 --> 00:02.500\nHello\n\n01:00:01,000 --> 01:00:02,000\nBye\n'
        cues = subtitles.parse_subtitle_cues(content, 'vtt')
        self.assertEqual(cues, [
            {'start': 1.0, 'end': 2.5, 'text': 'Hello'},
            {'start': 3601.0, 'end': 3602.0, 'text': 'Bye'},
        ])


class SponsorBlockTests(unittest.TestCase):
    def records(self, *segments, video_id='abc'):
        return [{'videoID': video_id, 'segments': list(segments)}]

    def test_keeps_selected_categories_and_removes_duplicates(self):
        records = self.records(
            {'segment': [1, 2], 'category': 'sponsor'},
            {'segment': [1, 2], 'category': 'sponsor'},
            {'segment': [3, 4], 'category': 'intro'},
        )
        segments = sponsorblock.parse_sponsor_segments(records, 'abc', ['sponsor'], 10)
        self.assertEqual(segments, [{'start': 1.0, 'end': 2.0}])

    def test_clamps_to_the_video_and_skips_mismatched_records(self):
        records = self.records({'segment': [3, 20], 'category': 'intro'})
        self.assertEqual(sponsorblock.parse_sponsor_segments(records, 'abc', ['intro'], 10)[0]['end'], 10)
        self.assertEqual(sponsorblock.parse_sponsor_segments(records, 'other', ['intro'], 10), [])
        stale = self.records({'segment': [1, 2], 'category': 'intro', 'videoDuration': 99})
        self.assertEqual(sponsorblock.parse_sponsor_segments(stale, 'abc', ['intro'], 10), [])


class SelectorTests(unittest.TestCase):
    def test_builds_the_standard_expressions(self):
        self.assertEqual(formats.selector('video', 1080), 'bv*[wrath_lines<=?1080]+ba/b[wrath_lines<=?1080]')
        self.assertEqual(formats.selector('video', 720, exact_height=True, by='height'),
                         'bv*[height=720]+ba/b[height=720]')
        self.assertEqual(formats.selector('audio', 0, audio_codec='opus'), 'ba[acodec~="^(opus)"]/b[acodec~="^(opus)"]')

    def test_pins_a_chosen_audio_track_with_the_standard_fallback(self):
        self.assertEqual(formats.selector('audio', 0, audio_track='140'), '140/ba/b')
        self.assertEqual(formats.selector('video', 720, exact_height=True, audio_track='251-drc'),
                         'bv[wrath_lines=720]+251-drc/bv*[wrath_lines=720]+ba/b[wrath_lines=720]')
        self.assertEqual(formats.selector('audio', 0, audio_track='1]/b[x'), 'ba/b')

    def test_lists_separate_audio_tracks_best_first(self):
        catalog = [
            dict(format_id='139', vcodec='none', acodec='mp4a.40.5', abr=48.7, asr=22050, audio_channels=2),
            dict(format_id='18', vcodec='avc1', acodec='mp4a.40.2', tbr=500),
            dict(format_id='233', vcodec='none', acodec=None),
            dict(format_id='251', vcodec='none', acodec='opus', abr=128.9, asr=48000, audio_channels=2,
                 language='en', filesize=1000),
        ]
        tracks = formats.audio_tracks(catalog, 60)
        self.assertEqual([t['id'] for t in tracks], ['251', '139'])
        self.assertEqual(tracks[0], dict(id='251', codec='opus', bitrate=129, sampleRate=48000, channels=2,
                                         language='en', stableVolume=False, estimatedBytes=1000,
                                         exactSize=True))
        self.assertEqual(tracks[1]['codec'], 'aac')

    def test_constrains_codecs(self):
        expression = formats.selector('video', 0, video_codec='h264', audio_codec='aac')
        self.assertIn('[vcodec~="^(avc1|h264)"]', expression)
        self.assertIn('[acodec~="^(mp4a|aac)"]', expression)


class UprightVideoTests(unittest.TestCase):
    """A 1080 × 1920 video is 1080p, like the same video on its side."""
    FORMATS = [dict(format_id=str(width), url=f'https://example.com/{width}.mp4', ext='mp4', protocol='https',
                    vcodec='avc1', acodec='mp4a', width=width, height=height, filesize=width)
               for width, height in ((480, 854), (1080, 1920), (2160, 3840))]

    def chosen(self, **request):
        params, _ = wrath_worker.request_options(dict(url='https://example.com', kind='video', cache='', **request),
                                                 wrath_worker.QuietLogger())
        with imitation.Session(params | dict(cachedir=False)) as ydl:
            catalog = [dict(fmt) for fmt in self.FORMATS]
            return [fmt['format_id'] for fmt in ydl._select_formats(catalog, ydl.format_selector)]

    def test_lists_qualities_by_the_shorter_side(self):
        with imitation.Session(dict(quiet=True)) as ydl:
            found = formats.codec_availability(dict(id='1', title='Upright', formats=self.FORMATS), ydl)
        self.assertEqual({choice['quality'] for choice in found['choices']}, {0, 480, 1080, 2160})

    def test_chooses_by_the_shorter_side(self):
        self.assertEqual(self.chosen(quality=1080), ['1080'])
        self.assertEqual(self.chosen(quality=1080, exactQuality=True), ['1080'])

    def test_downloads_added_earlier_know_the_quality_by_the_height(self):
        self.assertEqual(self.chosen(quality=1920, exactQuality=True), ['1080'])


class SizeEstimateTests(unittest.TestCase):
    def test_the_bitrate_of_a_stream_already_counts_its_separate_audio(self):
        video = dict(vcodec='avc1', acodec='none', tbr=800, protocol='m3u8_native', manifest_url='https://a/1.m3u8')
        audio = dict(vcodec='none', acodec='mp4a', tbr=128, protocol='m3u8_native', manifest_url='https://a/1.m3u8')
        self.assertEqual(formats._estimated_bytes([video, audio], 10, False), 1_000_000)
        # The audio's own bitrate may be missing.
        self.assertEqual(formats._estimated_bytes([video, audio | dict(tbr=None)], 10, False), 1_000_000)
        other = audio | dict(manifest_url='https://a/2.m3u8')
        self.assertEqual(formats._estimated_bytes([video, other], 10, False), 1_160_000)

    def test_samples_pieces_from_the_whole_stream(self):
        self.assertEqual(sizes._sample([1, 2, 3], 4), [1, 2, 3])
        self.assertEqual(sizes._sample(list(range(100)), 4), [12, 37, 62, 87])

    def test_uses_the_stated_bitrate_only_where_it_fits_the_pieces(self):
        combined = dict(vcodec='avc1', acodec='mp4a', tbr=800)
        self.assertEqual(sizes._average(combined, 10, 950_000), 1_000_000)
        self.assertEqual(sizes._average(combined, 10, 200_000), 200_000)
        self.assertEqual(sizes._average(combined | dict(acodec='none'), 10, 950_000), 950_000)
        self.assertEqual(sizes._average(combined | dict(tbr=None), 10, 950_000), 950_000)

    def test_reads_the_pieces_of_a_stream(self):
        text = '#EXTM3U\n#EXTINF:4.5,\n#EXT-X-BYTERANGE:700@0\na.ts?x=1\n#EXTINF:2,\nb.ts\n'
        pieces, padded = sizes.playlist_pieces(text, 'https://example.com/v/list.m3u8')
        self.assertEqual(pieces, [('https://example.com/v/a.ts?x=1', 4.5, 700),
                                  ('https://example.com/v/b.ts', 2, None)])
        self.assertTrue(padded)
        self.assertFalse(sizes.playlist_pieces('#EXT-X-MAP:URI="i.mp4"\n#EXTINF:1,\na.m4s', 'https://a/b')[1])

    def test_a_measured_size_gives_way_to_the_pieces_downloaded(self):
        progress = wrath_worker._TrackProgress(None)
        progress.measured = {'hls': 1000}
        progress.start(0, dict(format_id='hls'))
        totals = [progress._estimate(dict(total_bytes_estimate=2000, downloaded_bytes=done))
                  for done in (0, 1000, 2000)]
        self.assertEqual(totals, [1000, 1500, 2000])
        progress.start(1, dict(format_id='other'))
        self.assertEqual(progress._estimate(dict(total_bytes_estimate=2000, downloaded_bytes=0)), 2000)

    def test_prefers_declared_sizes_then_bitrate(self):
        self.assertEqual(formats.estimated_track_bytes({'filesize': 500}, 10), 500)
        self.assertEqual(formats.estimated_track_bytes({'tbr': 8}, 10), 10_000)
        self.assertIsNone(formats.estimated_track_bytes({}, 10))

    def test_audio_from_a_combined_stream_ignores_video_bytes(self):
        combined = {'vcodec': 'avc1', 'filesize': 9_999, 'abr': 16}
        self.assertEqual(formats.estimated_track_bytes(combined, 10, audio_only=True), 20_000)


class HostTests(unittest.TestCase):
    def test_matches_only_real_subdomains(self):
        self.assertTrue(urls.is_youtube_url('https://m.youtube.com/watch?v=x'))
        self.assertFalse(urls.is_youtube_url('https://youtube.com.evil.test/watch?v=x'))
        self.assertTrue(urls.domain_matches('old.reddit.com', ('reddit.com',)))
        self.assertFalse(urls.domain_matches('notreddit.com', ('reddit.com',)))


class ExplainTests(unittest.TestCase):
    def test_says_when_a_website_wants_an_account(self):
        vimeo = ('[vimeo] 1: The web client only works when logged-in. Use --cookies, --username and --password. '
                 'See  https://github.com/yt-dlp for how to')
        for url, error in (('https://www.instagram.com/p/x', 'Login required'), ('https://vimeo.com/1', vimeo),
                           ('https://www.reddit.com/r/x', 'HTTP Error 403: Forbidden'),
                           ('https://example.com/v', 'You must be signed in to watch this')):
            message, account = signin.explain(Exception(error), url)
            self.assertTrue(account, url)
            self.assertNotIn('--', message)
        self.assertEqual(signin.explain(Exception(vimeo), 'https://vimeo.com/1')[0],
                         'vimeo.com asks for an account for this link. Sign in, then try again. '
                         '(The web client only works when logged-in.)')

    def test_youtube_bot_check_says_what_to_do_in_the_app(self):
        youtube = 'https://youtube.com/watch?v=x'
        for apostrophe in "'\u2019":
            error = Exception(f'[youtube] x: Sign in to confirm you{apostrophe}re not a bot. Use --cookies')
            self.assertEqual(signin.explain(error, youtube), (signin.YOUTUBE_BOT_CHECK, True))

    def test_other_errors_keep_the_original_message(self):
        for error in ('HTTP Error 403: Forbidden', 'Unsupported URL', 'Unable to download cookies page'):
            self.assertEqual(signin.explain(Exception(error), 'https://example.com/v'), (error, False))
        for error, shown in (
                ('[x] 1: Bad data; please report this issue on  https://a.b/c , filling out a form', 'Bad data'),
                ('[x] 1: HTTP Error 502: Bad Gateway (caused by <HTTPError 502: Bad Gateway>)',
                 'HTTP Error 502: Bad Gateway'),
                ('[youtube] aaaaaaaaaaa: This video is unavailable', 'This video is unavailable'),
                ('[youtube:tab] Unable to download webpage: HTTP Error 404',
                 'example.com has nothing at this link. It may have been removed. (HTTP Error 404)'),
                ('curl: (28) Connection timed out after 20001 milliseconds. (caused by TransportError())',
                 'example.com took too long to answer. Check your connection, then try again.')):
            self.assertEqual(signin.explain(Exception(error), 'https://www.example.com/v'), (shown, False))
        page = 'https://www.example.com/v'
        self.assertEqual(
            signin.explain(Exception('[generic] v: Unable to download webpage: HTTP Error 404: Not Found '
                                     '(caused by <HTTPError 404: Not Found>)'), page),
            ('example.com has nothing at this link. It may have been removed. (HTTP Error 404: Not Found)', False))
        self.assertEqual(signin.explain(OSError(28, 'No space left on device'), page), (signin.NO_SPACE, False))
        for error in (
                "[youtube] x: Unable to download webpage: HTTPSConnection(host='www.example.com', port=443): Failed to "
                "resolve 'www.example.com' ([Errno 8] nodename nor servname provided, or not known)",
                "HTTPConnection(host='example.com', port=80): Failed to establish a new connection: [Errno 61] refused",
                '[TikTok] 1: Unable to download webpage: Failed to perform, curl: (6) Could not resolve host: a.b',
                '[TikTok] 1: Failed to perform, curl: (7) Failed to connect to a.b port 443 after 3 ms'):
            self.assertEqual(signin.explain(Exception(error), 'https://www.example.com/v'),
                             ('Wrath could not reach example.com. Check your connection, then try again.', False))
        for error in (
                "[generic] Unable to download webpage: ('Connection aborted.', RemoteDisconnected('Remote end closed "
                "connection without response'))",
                '[x] 1: Failed to perform, curl: (56) Recv failure: Connection reset by peer',
                'Response ended prematurely: IncompleteRead(10 bytes read, 20 more expected)'):
            self.assertEqual(signin.explain(Exception(error), page),
                             ('example.com ended the connection early. Try again.', False))
        blocked = signin.explain(Exception('[TikTok] 1: Video not available, status code 10231; please report'),
                                 'https://www.tiktok.com/@a/video/1')
        self.assertIn('blocked in your region', blocked[0])
        message, account = signin.explain(Exception('HTTP Error 429'), 'https://www.reddit.com/r/x')
        self.assertIn('rate-limiting', message)
        self.assertFalse(account)


class SignInTests(unittest.TestCase):
    HEADER = '# Netscape HTTP Cookie File\n'
    ROWS = '.reddit.com\tTRUE\t/\tTRUE\t0\tsid\tv\n.google.com\tTRUE\t/\tTRUE\t0\tg\tx\n'

    def access(self, rows='', domains=('reddit.com', 'redd.it')):
        return dict(domains=list(domains), cookies=self.HEADER + rows, userAgent='Safari')

    def jar(self, url, rows, **access):
        return [cookie.name for cookie in signin.cookie_jar(url, self.access(rows, **access))]

    def test_sends_saved_cookies_only_to_their_own_site(self):
        self.assertEqual(self.jar('https://www.reddit.com/r/x', self.ROWS), ['sid'])
        for url in ('https://example.com/x', 'http://www.reddit.com/r/x', 'https://reddit.com.evil.test/x'):
            self.assertEqual(self.jar(url, self.ROWS), [], url)
        for domains in ((), ('com',), (None,)):
            self.assertEqual(self.jar('https://www.reddit.com/r/x', self.ROWS, domains=domains), [])
        self.assertEqual(signin.cookie_jar('https://www.reddit.com/r/x', {}), [])

    def test_rejects_malformed_rows(self):
        with self.assertRaises(ValueError):
            self.jar('https://www.reddit.com/r/x', '.reddit.com\tTRUE\t/\tTRUE\t0\tbad name\tv\n')

    def test_uses_the_browser_that_signed_in_only_where_it_matters(self):
        reddit, vimeo = 'https://www.reddit.com/r/x', 'https://vimeo.com/1'
        self.assertEqual(signin.browser_agent(reddit, self.access()), 'Safari')
        access = self.access(domains=['vimeo.com'])
        self.assertIsNone(signin.browser_agent(vimeo, access))
        self.assertEqual(signin.browser_agent(vimeo, access, imitating=True), 'Safari')
        self.assertIsNone(signin.browser_agent('https://example.com/', access, imitating=True))


class PostTests(unittest.TestCase):
    def test_a_post_without_a_title_is_called_by_the_first_line_of_its_text(self):
        text = '✨\r\n  Golden hour in Lisbon  \n.\n.\n\n\n\n#lisbon #travel\n'
        self.assertEqual(posts.title_and_text('', text),
                         ('Golden hour in Lisbon', '✨\nGolden hour in Lisbon\n.\n.\n\n#lisbon #travel'))
        # TikTok gives the text as the title.
        self.assertEqual(posts.title_and_text(text, ''), posts.title_and_text('', text))
        self.assertEqual(posts.title_and_text(None, '✨✨'), ('✨✨', ''))
        self.assertEqual(posts.title_and_text(None, None), ('', ''))

    def test_keeps_a_title_and_leaves_out_a_text_that_repeats_it(self):
        self.assertEqual(posts.title_and_text('Our cat', 'She is 12.'), ('Our cat', 'She is 12.'))
        self.assertEqual(posts.title_and_text('Our cat', ' Our cat\n'), ('Our cat', ''))
        self.assertEqual(posts.title_and_text('', 'Our cat'), ('Our cat', ''))

    def test_shortens_a_long_title_between_words_and_keeps_the_whole_text(self):
        text = 'A sentence that goes on, ' * 40
        title, kept = posts.title_and_text('', text)
        self.assertEqual(kept, text.strip())
        self.assertLessEqual(len(title), posts.SHORT_TITLE_LIMIT + 1)
        self.assertRegex(title, r'\w…$')
        self.assertEqual(len(posts.title_and_text('', '字' * 500)[0]), posts.SHORT_TITLE_LIMIT + 1)
        self.assertEqual(len(posts.title_and_text('Title', '字' * 20_000)[1]), posts.TEXT_LIMIT + 1)

    def test_reads_html_and_leaves_other_brackets_alone(self):
        self.assertEqual(posts.title_and_text('Art', '<p>One &amp; two</p><p>See <a href="x">this</a><br/>End</p>')[1],
                         'One & two\nSee this\nEnd')
        self.assertEqual(posts.title_and_text('Art', 'I <3 this & <that>')[1], 'I <3 this & <that>')

    def test_a_videos_text_is_kept_except_from_youtube(self):
        info = dict(title='Video by someone', url='https://example.com/a.mp4', description='Full caption #tag')
        self.assertEqual(formats.make_plan(info)['postText'], 'Full caption #tag')
        self.assertEqual(formats.make_plan(info | dict(title='Full caption #tag'))['postText'], '')
        self.assertEqual(formats.make_plan(info | dict(extractor_key='Youtube'))['postText'], '')
        self.assertEqual(formats.make_plan(dict(title='No text', url=info['url']))['postText'], '')

    def chapters(self, *chapters, duration=100):
        entries = [dict(zip(('start_time', 'end_time', 'title'), chapter, strict=True)) for chapter in chapters]
        return [(chapter['start'], chapter['end'], chapter['title'])
                for chapter in posts.chapters(dict(chapters=entries, duration=duration))]

    def test_reads_chapters_and_names_those_without_a_title(self):
        self.assertEqual(
            self.chapters((0, 10, '<Untitled Chapter 1>'), (10, 40, ' The \n start '), (40, 120, None)),
            [(0, 10, 'Start'), (10, 40, 'The start'), (40, 100, 'Chapter 3')])
        # Each ends where the next starts, and the last with the video.
        self.assertEqual(self.chapters((0, None, 'A'), (50, None, 'B')), [(0, 50, 'A'), (50, 100, 'B')])

    def test_leaves_out_chapters_that_make_no_sense(self):
        self.assertEqual(self.chapters((0, 100, 'All of it')), [])
        self.assertEqual(self.chapters((0, 50, 'A'), (50, None, 'B'), duration=None), [])
        self.assertEqual(self.chapters((0, 50, 'A'), (0, 50, 'Again'), (50, 90, 'B'), (200, 300, 'After the end')),
                         [(0, 50, 'A'), (50, 90, 'B')])
        self.assertEqual(posts.chapters(dict(duration=5)), [])
        many = [(second, second + 1, str(second)) for second in range(400)]
        self.assertEqual(len(self.chapters(*many, duration=400)), posts.CHAPTER_LIMIT)


class GalleryTests(unittest.TestCase):
    def test_describes_a_post_by_its_own_text_not_that_of_a_photo(self):
        def describe(metadata, post=True):
            catalog = {}
            gallery._describe(catalog, metadata, 'PostExtractor', post)
            return catalog['title'], catalog['author'], catalog['text']

        self.assertEqual(describe(dict(text='Launch day\nMore soon', author=dict(name='NASA'))),
                         ('Launch day', 'NASA', 'Launch day\nMore soon'))
        self.assertEqual(describe(dict(title='Our cat', selftext='She is 12.', author='someone')),
                         ('Our cat', 'someone', 'She is 12.'))
        # DeviantArt keeps the file's details under this name.
        self.assertEqual(describe(dict(title='Art', content={'src': 'x'}, description='About it')),
                         ('Art', '', 'About it'))
        self.assertEqual(describe(dict(description='A rocket on a pad, seen from below'), post=False),
                         ('A rocket on a pad, seen from below', '', ''))

    def test_accepts_the_short_links_apps_share(self):
        for url in ('https://www.reddit.com/r/pics/s/abc456GHIJ', 'https://pin.it/AbCdEf123',
                    'https://vm.tiktok.com/ZMabc123/', 'https://www.tiktok.com/t/ZTabc123/', 'https://flic.kr/p/2abcDE'):
            self.assertIsNotNone(gallery.gallery_extractor(url), url)
        # Profiles and feeds stay out, whatever the link looks like.
        for url in ('https://www.reddit.com/r/pics/', 'https://www.tiktok.com/@someone'):
            self.assertIsNone(gallery.gallery_extractor(url), url)

    def test_names_images_by_their_contents(self):
        self.assertEqual(gallery.image_extension(b'\xff\xd8\xff\xe0'), 'jpg')
        self.assertEqual(gallery.image_extension(b'RIFF1234WEBPVP8 '), 'webp')
        self.assertEqual(gallery.image_extension(b'0000ftypmif1avis'), 'avif')
        self.assertEqual(gallery.image_extension(b'0000ftypheic'), 'heic')
        self.assertIsNone(gallery.image_extension(b'0000ftypisom'))
        self.assertIsNone(gallery.image_extension(b'<!doctype html>'))

    def test_names_videos_by_their_contents(self):
        self.assertEqual(gallery.video_extension(b'0000ftypisom'), 'mp4')
        self.assertEqual(gallery.video_extension(b'0000ftypqt  '), 'mov')
        self.assertEqual(gallery.video_extension(b'\x1a\x45\xdf\xa3webm'), 'webm')
        for other in (b'0000ftypheic', b'0000ftypM4A ', b'<!doctype html>', b'\xff\xd8\xff\xe0'):
            self.assertIsNone(gallery.video_extension(other), other)

    def fetch(self, *answers, video=False):
        """Downloads one file whose requests are answered by each of `answers` in turn."""
        def reply(answer):
            if isinstance(answer, Exception):
                raise answer
            status, body, length, *place = answer
            response = requests.Response()
            response.status_code, response.raw = status, io.BytesIO(body)
            response.headers.update({'Content-Type': 'video/mp4' if video else 'image/jpeg',
                                     'Content-Length': str(length)})
            if place:
                response.headers['Content-Range'] = f'bytes {place[0]}-{place[0] + length - 1}/*'
            return response

        session = mock.Mock()
        session.get.side_effect = map(reply, answers)
        media = {'url': 'https://example.com/a.jpg?secret=1', 'headers': {}, 'session': session, 'video': video,
                 'index': 0}
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(runtime.time, 'sleep'), \
                mock.patch.object(gallery, 'report') as report, mock.patch.object(gallery, 'retry_wait') as wait:
            target = Path(folder) / 'file'
            try:
                gallery._download_file(media, target, None, gallery._GalleryProgress(None, [media]))
                return target.read_bytes()
            finally:
                self.waits, self.reports = wait.return_value.call_count, report.call_args_list
                self.ranges = [call.kwargs['headers'].get('Range') for call in session.get.call_args_list]

    def test_an_image_survives_dropped_connections_and_a_busy_server(self):
        lost = requests.ConnectionError('Max retries exceeded with url: /a.jpg?secret=1')
        self.assertEqual(self.fetch(lost, (503, b'', 0), (200, b'half', 8), (200, b'complete', 8)), b'complete')
        self.assertEqual(self.waits, 3)
        with self.assertRaisesRegex(ValueError, '^The connection was lost. Retry to continue') as raised:
            self.fetch(*[lost] * (gallery.FILE_RETRIES + 1))
        self.assertNotIn('secret', str(raised.exception))

    def test_a_refused_image_is_not_asked_for_again(self):
        with self.assertRaisesRegex(ValueError, r'HTTP Error 403'):
            self.fetch((403, b'', 0))
        self.assertEqual(self.waits, 0)

    def test_a_video_continues_where_the_connection_dropped(self):
        self.assertEqual(self.fetch((200, b'first ', 11), (206, b'second', 6, 6), video=True), b'first second')
        self.assertEqual(self.ranges, [None, 'bytes=6-'])
        # A website that sends everything again, or a different piece, must not leave a mixed-up file.
        self.assertEqual(self.fetch((200, b'half', 8), (200, b'complete', 8), video=True), b'complete')
        self.assertEqual(
            self.fetch((200, b'half', 8), (206, b'xx', 2, 6), (200, b'complete', 8), video=True), b'complete')
        self.assertEqual(self.fetch((200, b'half', 8), (416, b'', 0), (200, b'complete', 8), video=True), b'complete')
        self.assertEqual(self.ranges, [None, 'bytes=4-', None])

    def test_only_photos_have_a_size_limit_of_their_own(self):
        with mock.patch.object(gallery, 'GALLERY_IMAGE_LIMIT', 4):
            self.assertEqual(self.fetch((200, b'longer', 6), video=True), b'longer')
            with self.assertRaisesRegex(ValueError, '100 MB limit'):
                self.fetch((200, b'longer', 6))

    def catalog(self, *names):
        """What a post with these files offers."""
        from gallery_dl.extractor.message import Message
        messages = [(Message.Directory, '', {'title': 'Post'})]
        messages += [(Message.Url, name if ':' in name else 'https://cdn.test/' + name, {}) for name in names]
        extractor = mock.MagicMock(url='https://www.instagram.com/p/abc/', category='instagram', cookies_domain=None)
        extractor.__iter__.return_value = iter(messages)
        with mock.patch.object(gallery, 'gallery_extractor', return_value=extractor):
            return gallery.gallery_catalog({'url': extractor.url}, consume=True)

    def test_a_post_keeps_its_videos_beside_its_photos(self):
        availability = gallery.gallery_availability(self.catalog('a.mp4', 'b.jpg', 'c.webm', 'ytdl:https://v.test/d'))
        self.assertEqual(availability['gallery'], dict(count=3, videos=2, skippedVideos=1))
        self.assertEqual(availability['thumbnail'], 'https://cdn.test/b.jpg')
        # yt-dlp offers qualities and audio for posts that only have videos.
        self.assertIsNone(self.catalog('a.mp4', 'b.mov'))

    def test_the_speed_leaves_out_pauses_and_images_kept_from_before(self):
        photo, video = {'video': False, 'index': 0}, {'video': True, 'index': 1}
        now = 100.0
        with mock.patch.object(gallery, 'report') as report, \
                mock.patch.object(gallery.time, 'monotonic', lambda: now):
            progress = gallery._GalleryProgress(None, [photo, video])
            progress.update(photo, 9_000_000, 1)
            now += 1
            progress.count_received(500_000)
            # A pause of a minute.
            now += 60
            progress.count_received(1_000_000)
            progress.update(video, 1_500_000, 1)
        first, last = (call.args[1] for call in report.call_args_list)
        self.assertEqual((first['speed'], last['speed']), (0, 500_000))
        self.assertEqual((last['bytes'], last['fraction']), (10_500_000, 1))
        self.assertEqual((first['isVideo'], last['isVideo']), (True, True))
        self.assertEqual((first['fileIndex'], last['fileIndex'], last['fileCount']), (2, 2, 2))

    def test_a_post_downloads_several_files_at_once_and_keeps_their_order(self):
        together = threading.Barrier(gallery.FILES_AT_ONCE, timeout=5)

        def fetch(media, target, _context, _progress):
            together.wait()
            target.write_bytes(b'\xff\xd8\xff\xe0' + bytes([media['index']]))

        files = [dict(url=f'https://cdn.test/{index}', video=False, index=index)
                 for index in range(gallery.FILES_AT_ONCE * 2)]
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(gallery, '_download_file', fetch), \
                mock.patch.object(gallery, 'report'):
            stored = gallery._store_files(files, Path(folder), None, gallery._GalleryProgress(None, files))
            self.assertEqual([path.read_bytes()[-1] for path, _ in stored], list(range(len(files))))
        self.assertEqual([file['filename'] for _, file in stored][:2], ['001.jpg', '002.jpg'])

    def test_a_file_that_fails_stops_the_others(self):
        stopped, together = [], threading.Barrier(gallery.FILES_AT_ONCE, timeout=5)

        def fetch(media, _target, context, _progress):
            if media['index'] < gallery.FILES_AT_ONCE:
                together.wait()
            if media['index'] == 1:
                raise ValueError('Gone')
            with self.assertRaises(runtime.DownloadCancelled):
                for _ in range(500):
                    runtime.time.sleep(0.01)
                    runtime.checkpoint(context)
            stopped.append(media['index'])
            raise runtime.DownloadCancelled

        files = [dict(url=f'https://cdn.test/{index}', video=False, index=index) for index in range(9)]
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(gallery, '_download_file', fetch), \
                self.assertRaisesRegex(ValueError, 'Gone'):
            gallery._store_files(files, Path(folder), None, gallery._GalleryProgress(None, files))
        # The ones already on their way. At most one more starts before they are told to stop.
        self.assertLessEqual({0, 2, 3}, set(stopped))
        self.assertLessEqual(len(stopped), gallery.FILES_AT_ONCE)


class RateLimitTests(unittest.TestCase):
    LINK = 'https://www.reddit.com/r/pics/comments/abc123/title/'

    def reply(self, status, body, **headers):
        response = requests.Response()
        response.status_code, response.url, response._content = status, self.LINK, json.dumps(body).encode()
        response.headers.update({name.replace('_', '-'): value for name, value in headers.items()})
        return response

    def catalog(self, reply):
        with mock.patch.object(requests.Session, 'request', return_value=reply), \
                mock.patch.object(gallery.time, 'sleep') as sleep:
            try:
                return gallery.gallery_catalog({'url': self.LINK, 'operation': 'inspect'}, consume=True)
            finally:
                self.assertLessEqual(sum(call.args[0] for call in sleep.call_args_list), 10)

    def test_uses_the_last_answer_reddit_allows_instead_of_waiting_for_more(self):
        post = {'id': 'abc123', 'title': 'Moon', 'author': 'nasa', 'subreddit': 'pics', 'created_utc': 1, 'media': None,
                'url': 'https://i.redd.it/abc123.jpg', 'permalink': '/r/pics/comments/abc123/title/', 'is_video': False,
                'num_comments': 0}
        listing = [{'data': {'children': [{'data': post}]}}, {'data': {'children': []}}]
        catalog = self.catalog(self.reply(200, listing, x_ratelimit_remaining='0.0', x_ratelimit_reset='412'))
        self.assertEqual([file['url'] for file in catalog['files']], ['https://i.redd.it/abc123.jpg'])

    def test_a_site_that_keeps_asking_to_wait_is_not_asked_forever(self):
        with mock.patch.object(gallery.time, 'sleep') as sleep:
            wait = gallery._wait_briefly(self.LINK)
            with self.assertRaisesRegex(gallery.GalleryLimitError, 'www.reddit.com is limiting requests'):
                for _ in range(10):
                    wait(seconds='1')
            self.assertEqual(sleep.call_count, gallery.MOST_WAITS)
            with self.assertRaises(gallery.GalleryLimitError):
                gallery._wait_briefly(self.LINK)(seconds=412)


class RedditTests(unittest.TestCase):
    LINK = 'https://www.reddit.com/user/nasa/comments/abc123/moon/'
    POST = [{'data': {'children': [{'data': {
        'id': 'abc123', 'title': 'Moon', 'author': 'nasa', 'subreddit': 'u_nasa', 'created_utc': 1, 'media': None,
        'url': 'https://i.redd.it/original.jpg', 'permalink': '/user/nasa/comments/abc123/moon/', 'is_video': False,
        'num_comments': 0}}]}}, {'data': {'children': []}}]
    PAGE = '''<a href="https://www.reddit.com/user/nasa/?utm_source=embedv2">u/nasa</a>
        <h1 class="x">NASA&#39;s Moon</h1>
        <img src="https://styles.redditmedia.com/t5/icon.png"><faceplate-img src="https://preview.redd.it/other.png">
        <img alt="a" src="https://preview.redd.it/nasas-moon-v0-one1.jpeg?width=640&amp;s=1">
        <img alt="b" src="https://cf.preview.redd.it/nasas-moon-v0-two2.png?width=640&amp;s=2">
        <img alt="a" src="https://preview.redd.it/nasas-moon-v0-one1.jpeg?width=960&amp;s=3">
        <img alt="ad" src="https://external-preview.redd.it/nasas-moon-v0-Gv25x7.jpg?width=640">'''

    def catalog(self, pages, link=LINK, access=None):
        """Every ordinary request is refused with a short wait. `pages` answers a browser's, by part of the address."""
        refused = requests.Response()
        refused.status_code, refused._content = 429, b'{"error": 429}'
        refused.headers.update({'x-ratelimit-remaining': '0.0', 'x-ratelimit-reset': '1'})
        self.opened = []

        def browse(url, access, context):
            self.opened.append((url, bool(access)))
            return next((status, url, body.encode()) for part, (status, body) in pages.items() if part in url)

        with mock.patch.object(requests.Session, 'request', return_value=refused) as ordinary, \
                mock.patch.object(reddit, '_open', browse), mock.patch.object(gallery.time, 'sleep'):
            try:
                return gallery.gallery_catalog({'url': link, 'signIn': access or {}}, consume=True)
            finally:
                self.assertLessEqual(ordinary.call_count, 2)

    def test_a_refused_post_is_read_as_a_browser_with_the_account(self):
        catalog = self.catalog({'.json': (200, json.dumps(self.POST))}, access={'domains': ['reddit.com']})
        self.assertEqual([file['url'] for file in catalog['files']], ['https://i.redd.it/original.jpg'])
        self.assertEqual(self.opened, [('https://www.reddit.com/comments/abc123/.json?limit=0&raw_json=1', True)])

    def test_a_public_post_reddit_still_refuses_is_read_from_its_embedded_page(self):
        catalog = self.catalog({'.json': (403, '<body>Blocked</body>'), 'embed.': (200, self.PAGE)})
        self.assertEqual([file['url'] for file in catalog['files']],
                         ['https://i.redd.it/one1.jpeg', 'https://i.redd.it/two2.png'])
        self.assertEqual((catalog['title'], catalog['author']), ("NASA's Moon", 'nasa'))
        self.assertEqual(self.opened[-1], ('https://embed.reddit.com/user/nasa/comments/abc123/?embed=true', False))

    def test_a_video_is_left_to_yt_dlp(self):
        pages = {'.json': (403, 'Blocked'), 'embed.': (200, self.PAGE + '<shreddit-player src="x">')}
        with self.assertRaises(Exception) as raised:
            self.catalog(pages, 'https://redd.it/abc123')
        self.assertNotIsInstance(raised.exception, gallery.GalleryLimitError)
        self.assertEqual(self.opened[-1][0], 'https://embed.reddit.com/r/pics/comments/abc123/?embed=true')


class WatchTests(unittest.TestCase):
    def test_returns_results_and_errors(self):
        self.assertEqual(watch.within_limit(lambda: 'done'), 'done')
        with self.assertRaisesRegex(ValueError, 'broken'):
            watch.within_limit(mock.Mock(side_effect=ValueError('broken')))

    def test_a_stuck_check_names_the_site_and_is_stopped(self):
        stopped, release = threading.Event(), threading.Event()

        def check():
            watch.contacting('https://www.reddit.com/a')
            watch.contacting('https://old.reddit.com/b')
            release.wait(5)
            try:
                runtime.check_cancelled()
            except runtime.DownloadCancelled:
                stopped.set()

        with mock.patch.object(watch, 'LIMIT', 0.1), \
                self.assertRaisesRegex(watch.StuckError, r'waiting for old\.reddit\.com \(request 2\)'):
            watch.within_limit(check)
        release.set()
        self.assertTrue(stopped.wait(5))
        runtime.check_cancelled()

    def test_cancelling_does_not_wait_for_a_stuck_check(self):
        release = threading.Event()
        self.addCleanup(release.set)
        with mock.patch.object(native, 'cancelled', lambda context=None: True), \
                self.assertRaises(runtime.DownloadCancelled):
            watch.within_limit(lambda: release.wait(5))


class Site(http.server.BaseHTTPRequestHandler):
    """A local site whose routes fail on request, to exercise real yt-dlp and gallery downloads."""
    SEGMENTS = [bytes([number]) * 50_000 for number in range(1, 5)]
    VIDEO = random.Random(1).randbytes(1_024_000)
    failing = {}
    refusals = {}
    # The largest range answered, as when YouTube refuses its usual request size.
    largest = None
    requests = []

    def log_message(self, *_):
        pass

    def do_GET(self):
        path, _, query = self.path.partition('?')
        piece = query.partition('range=')[2]
        Site.requests.append((path, self.headers.get('Range') or piece or None))
        if piece:
            self.send_piece(*map(int, piece.split('-')))
        else:
            self.send_path(path)

    def send_path(self, path):
        if path in Site.failing:
            return self.reply(Site.failing[path], b'')
        # A signed link that stops working after a while, as YouTube's do.
        if self.command == 'GET' and Site.refusals.get(path):
            Site.refusals[path] -= 1
            return self.reply(403, b'')
        if path == '/video.m3u8':
            parts = ''.join(f'#EXTINF:4,\n/{number}.ts\n' for number in range(4))
            playlist = f'#EXTM3U\n#EXT-X-TARGETDURATION:4\n{parts}#EXT-X-ENDLIST\n'
            return self.reply(200, playlist.encode(), 'application/vnd.apple.mpegurl')
        if path.endswith('.ts'):
            return self.reply(200, Site.SEGMENTS[int(path[1:-3])], 'video/mp2t')
        if path.endswith('.jpg'):
            return self.reply(200, b'\xff\xd8\xff' + path.encode() * 100, 'image/jpeg')
        return self.send_video()

    do_HEAD = do_GET

    def send_piece(self, start, end):
        if Site.failing.get(start):
            return self.reply(Site.failing[start], b'')
        return self.reply(200, Site.VIDEO[start:end + 1], 'video/mp4')

    def send_video(self):
        requested = self.headers.get('Range')
        start, _, end = requested[6:].partition('-') if requested else ('0', '', '')
        start, total = int(start), len(Site.VIDEO)
        end = min(int(end or total), total - 1)
        if Site.largest and end - start >= Site.largest:
            return self.reply(403, b'')
        self.send_response(206 if requested else 200)
        self.send_header('Content-Type', 'video/mp4')
        if requested:
            self.send_header('Content-Range', f'bytes {start}-{end}/{total}')
        self.send_header('Content-Length', str(end + 1 - start))
        self.end_headers()
        if self.command == 'GET':
            self.wfile.write(Site.VIDEO[start:end + 1])

    def reply(self, status, body, kind='text/plain'):
        self.send_response(status)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command == 'GET':
            self.wfile.write(body)


class TransferTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Site)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f'http://127.0.0.1:{cls.server.server_port}'

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        Site.failing, Site.refusals, Site.largest, Site.requests = {}, {}, None, []
        checked.clear()
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.events = []
        # The waits themselves are tested separately.
        patch = mock.patch.object(wrath_worker, 'retry_wait', lambda context, longest: lambda n: 0)
        patch.start()
        self.addCleanup(patch.stop)

    def download(self, path, kind='video', parallel=1, options=None):
        request = dict(parallel=parallel, url=self.base + path, kind=kind, quality=0, options=options or {}, signIn={},
                       cache=str(self.folder / 'cache'), directory=str(self.folder / 'job'))
        with mock.patch.object(native, 'context', lambda: None, create=True), \
                mock.patch.object(native, 'report', lambda _, event: self.events.append(event), create=True):
            return json.loads(wrath_worker.download(json.dumps(request)))

    def measure(self, path, kind='video'):
        request = dict(operation='measure', url=self.base + path, kind=kind, quality=0, options={}, signIn={},
                       cache=str(self.folder / 'cache'))
        with mock.patch.object(native, 'context', lambda: None, create=True):
            reply = json.loads(wrath_worker.extract(json.dumps(request)))
        self.assertNotIn('error', reply)
        return reply['bytes']

    def saved(self, reply):
        return Path(reply['plan']['tracks'][0]['url'].removeprefix('file://')).read_bytes()

    def test_a_missing_piece_fails_and_retrying_continues_after_the_pieces_already_saved(self):
        Site.failing = {'/2.ts': 404}
        self.assertIn('missing from the site', self.download('/video.m3u8')['error'])
        Site.failing, Site.requests = {}, []
        self.assertEqual(self.saved(self.download('/video.m3u8')), b''.join(Site.SEGMENTS))
        self.assertEqual({path for path, _ in Site.requests if path.endswith('.ts')}, {'/2.ts', '/3.ts'})

    def test_measures_what_a_checked_link_would_save(self):
        self.check('/video.mp4')
        self.assertEqual(self.measure('/video.mp4'), len(Site.VIDEO))
        self.check('/video.m3u8')
        size = self.measure('/video.m3u8')
        # The file loses the stream's padding.
        self.assertTrue(160_000 <= size < 200_000, size)
        self.assertEqual(self.measure('/other.mp4'), None)
        # The download then knows how much to expect.
        plan = self.download('/video.m3u8')['plan']
        self.assertEqual(plan['tracks'][0]['bytes'], 200_000)
        resolved = next(event for event in map(json.loads, self.events) if event['type'] == 'resolved')
        self.assertEqual(resolved['plan']['tracks'][0]['estimate'], 200_000)

    def test_measures_the_audio_inside_a_video_from_its_index(self):
        def box(kind, *parts):
            body = b''.join(parts)
            return struct.pack('>I4s', len(body) + 8, kind) + body

        def track(kind, table):
            return box(b'trak', box(b'mdia', box(b'hdlr', bytes(8), kind, bytes(12)),
                                    box(b'minf', box(b'stbl', box(b'stsz', bytes(4), table)))))
        video = track(b'vide', struct.pack('>5I', 0, 3, 9000, 9000, 9000))
        audio = track(b'soun', struct.pack('>4I', 0, 2, 30_000, 20_000))
        # The index comes last, behind a part with a 64-bit length.
        media = struct.pack('>I4sQ', 1, b'mdat', 500_016) + bytes(500_000)
        file = box(b'ftyp', b'isom') + media + box(b'moov', box(b'mvhd', bytes(100)), video, audio)
        with mock.patch.object(Site, 'VIDEO', file):
            self.check('/video.mp4')
            Site.requests = []
            self.assertEqual(self.measure('/video.mp4', kind='audio'), 50_000 + 2 * 4 + 1000)
            self.assertEqual(self.measure('/video.mp4'), len(file))
            # Only the headers of its three parts, and the index.
            asked = [piece for _, piece in Site.requests if piece]
            self.assertEqual(len(asked), 4)
            self.measure('/video.mp4', kind='audio')
            self.assertEqual(len([piece for _, piece in Site.requests if piece]), 4)
        same = track(b'soun', struct.pack('>2I', 100, 5))
        self.assertEqual(sizes.audio_bytes(same), 500 + 5 * 4 + 1000)
        self.assertIsNone(sizes.audio_bytes(video))

    def test_an_unreadable_index_leaves_the_size_unknown(self):
        self.check('/video.mp4')
        self.assertIsNone(self.measure('/video.mp4', kind='audio'))

    def test_streams_come_in_several_pieces_unless_the_site_refuses(self):
        used = []
        track = wrath_worker._download_track

        def record(ydl, *args):
            used.append(ydl.params['concurrent_fragment_downloads'])
            if len(used) == 1:
                raise wrath_worker.LinkRefused('refused')
            return track(ydl, *args)
        with mock.patch.object(wrath_worker, '_download_track', record):
            self.assertEqual(self.saved(self.download('/video.m3u8', parallel=0)), b''.join(Site.SEGMENTS))
        self.assertEqual(used, [4, 1])

    def test_asks_again_where_only_the_first_byte_is_offered(self):
        answers = {'HEAD': (200, {'Content-Length': '0'}), 'GET': (206, {'Content-Range': 'bytes 0-0/5000'})}

        @contextlib.contextmanager
        def answer(request):
            status, headers = answers[request.method]
            yield types.SimpleNamespace(status=status, headers=headers)
        ydl = types.SimpleNamespace(urlopen=answer)
        file = dict(protocol='https', url='https://example.com/a.mp4')
        self.assertEqual(sizes.of_track(ydl, file), (5000, 5000))
        answers['GET'] = (206, {'Content-Range': 'bytes 0-0/*', 'Content-Length': '1'})
        self.assertIsNone(sizes.of_track(ydl, file))

    def test_a_site_that_does_not_say_leaves_the_size_unknown(self):
        self.check('/video.m3u8')
        Site.failing = {f'/{number}.ts': 404 for number in range(4)}
        self.assertEqual(self.measure('/video.m3u8'), None)

    def test_explains_why_a_transfer_failed(self):
        explain = wrath_worker._transfer_failure
        self.assertIn('connection was lost', explain(['[download] Got error: timed out. Giving up after 10 retries']))
        self.assertIn('free space', explain(['unable to write data: [Errno 28] No space left on device']))
        self.assertIn('HTTP Error 403', explain(['[download] Got error: HTTP Error 403: Forbidden']))
        self.assertEqual(explain(['Something else']), 'Something else')

    def test_retrying_continues_a_partial_file(self):
        reply = self.download('/video.mp4')
        self.assertEqual(self.saved(reply), Site.VIDEO)
        track = Path(reply['plan']['tracks'][0]['url'].removeprefix('file://'))
        track.with_name(track.name + '.part').write_bytes(Site.VIDEO[:300_000])
        track.unlink()
        Site.requests = []
        self.assertEqual(self.saved(self.download('/video.mp4')), Site.VIDEO)
        self.assertIn(('/video.mp4', 'bytes=300000-'), Site.requests)

    def download_with_expiring_links(self, refusals, sizes=(None,)):
        """Downloads /video.mp4 through a site that signs a new link at each check, some of them refused."""
        checks = []

        def extract_info(ydl, url, download=True):
            number = len(checks)
            checks.append(ydl)
            path = f'/signed-{number}.mp4'
            Site.refusals[path] = refusals[number] if number < len(refusals) else 0
            info = dict(id='video', title='Video', ext='mp4', format_id='18', url=self.base + path, vcodec='avc1',
                        acodec='mp4a', height=360, filesize=sizes[number % len(sizes)], extractor='test',
                        extractor_key='Test', webpage_url=url)
            return ydl.process_ie_result(info, download=False)

        with mock.patch.object(wrath_worker.yt_dlp.YoutubeDL, 'extract_info', extract_info):
            reply = self.download('/video.mp4')
        # New links from a session that was refused would be refused too.
        self.assertEqual(len({id(ydl) for ydl in checks}), len(checks))
        return reply, len(checks)

    def check(self, path, **extra):
        request = dict(operation='inspect', url=self.base + path, signIn={}, cache=str(self.folder / 'cache')) | extra
        return json.loads(wrath_worker.extract(json.dumps(request)))['availability']

    def after_a_check(self, status=None, options=None, **extra):
        """Checks a link and downloads it, while the checked link itself answers with `status`. Returns the reply
        and how often the site was asked about the video."""
        lookups = []

        def extract_info(ydl, url, download=True):
            lookups.append(url)
            path = f'/link-{len(lookups)}.mp4'
            if status and len(lookups) == 1:
                Site.failing[path] = status
            info = dict(id='video', title='Video', ext='mp4', format_id='18', url=self.base + path, vcodec='avc1',
                        acodec='mp4a', height=360, filesize=len(Site.VIDEO), extractor='youtube',
                        extractor_key='Youtube', webpage_url=url)
            return ydl.process_ie_result(info, download=False)

        checked.clear()
        self.addCleanup(checked.clear)
        with mock.patch.object(wrath_worker.yt_dlp.YoutubeDL, 'extract_info', extract_info), \
                mock.patch.object(wrath_worker, 'gallery_catalog', return_value=None):
            self.assertTrue(self.check('/video.mp4', **extra)['choices'])
            self.check('/video.mp4', **extra)
            reply = self.download('/video.mp4', options=options or {})
        return reply, len(lookups)

    def test_a_download_uses_what_the_check_just_found(self):
        reply, lookups = self.after_a_check()
        self.assertEqual(self.saved(reply), Site.VIDEO)
        self.assertEqual(lookups, 1)
        # Only once, because trying again needs fresh links.
        self.assertIsNone(checked.take(dict(url=self.base + '/video.mp4', signIn={})))

    def test_links_from_a_check_that_no_longer_work_are_replaced(self):
        for status in (403, 404, 410):
            with self.subTest(status=status):
                shutil.rmtree(self.folder / 'job', ignore_errors=True)
                reply, lookups = self.after_a_check(status)
                self.assertEqual(self.saved(reply), Site.VIDEO)
                self.assertEqual(lookups, 2)

    def test_a_check_with_another_sign_in_is_not_used(self):
        _, lookups = self.after_a_check(signIn=dict(domains=['127.0.0.1'], userAgent='Browser'))
        self.assertEqual(lookups, 2)

    def test_sponsored_parts_and_subtitles_are_read_during_the_download(self):
        options = dict(sponsorMode='remove', sponsorCategories=['sponsor'], embedSubtitles=True)
        with mock.patch.object(wrath_worker, 'sponsor_segments', return_value=[dict(start=1, end=2)]), \
                mock.patch.object(wrath_worker, 'download_subtitle', side_effect=ValueError('Broken')):
            plan = self.after_a_check(options=options)[0]['plan']
        self.assertEqual(plan['sponsorSegments'], [dict(start=1, end=2)])
        self.assertIn('without subtitles', plan['subtitleWarning'])
        with mock.patch.object(wrath_worker, 'sponsor_segments', side_effect=ValueError(sponsorblock.UNAVAILABLE)):
            self.assertEqual(self.after_a_check(options=options)[0]['error'], sponsorblock.UNAVAILABLE)

    def test_a_refused_link_is_replaced_and_the_download_continues(self):
        first, _ = self.download_with_expiring_links([])
        track = Path(first['plan']['tracks'][0]['url'].removeprefix('file://'))
        track.with_name(track.name + '.part').write_bytes(Site.VIDEO[:300_000])
        track.unlink()
        Site.requests = []
        reply, checks = self.download_with_expiring_links([99, 99])
        self.assertEqual(self.saved(reply), Site.VIDEO)
        self.assertEqual(checks, 3)
        self.assertEqual(Site.requests[-1], ('/signed-2.mp4', 'bytes=300000-'))

    def test_gives_up_when_every_link_is_refused(self):
        reply, checks = self.download_with_expiring_links([99] * 20)
        self.assertIn('HTTP Error 403', reply['error'])
        self.assertIn('Retry to continue', reply['error'])
        self.assertEqual(checks, 1 + wrath_worker.LINK_REFRESHES)

    def test_a_new_link_to_a_different_file_is_not_used(self):
        reply, checks = self.download_with_expiring_links([99], sizes=(100, 200))
        self.assertIn('HTTP Error 403', reply['error'])
        self.assertEqual(checks, 2)

    def download_from_youtube(self, parallel):
        def extract_info(ydl, url, download=True):
            info = dict(id='video', title='Video', ext='mp4', format_id='18', url=self.base + '/video.mp4', height=360,
                        vcodec='avc1', acodec='mp4a', filesize=len(Site.VIDEO), extractor='test', extractor_key='Test',
                        webpage_url=url, downloader_options={'http_chunk_size': 400_000})
            return ydl.process_ie_result(info, download=False)

        Site.requests, self.events = [], []
        with mock.patch.object(wrath_worker.yt_dlp.YoutubeDL, 'extract_info', extract_info), \
                mock.patch.object(wrath_worker, 'is_youtube_media', lambda _: True), \
                mock.patch.object(wrath_worker, 'PIECE_SIZE', 100_000):
            return self.download('/watch', parallel=parallel)

    def test_downloads_pieces_in_parallel(self):
        self.assertEqual(self.saved(self.download_from_youtube(4)), Site.VIDEO)
        self.assertEqual(len(Site.requests), 11)
        progress = [event for event in map(json.loads, self.events) if event['type'] == 'progress']
        self.assertEqual({event['total'] for event in progress}, {len(Site.VIDEO)})
        self.assertEqual(progress[-1]['bytes'], len(Site.VIDEO))

    def test_a_download_can_stop_and_continue_with_or_without_parallel_pieces(self):
        for first, second in ((4, 4), (4, 1), (1, 4)):
            with self.subTest(first=first, second=second):
                # Parallel stops at the piece from 500,000 bytes; one at a time stops at the third request.
                Site.failing = {500_000: 404} if first > 1 else {}
                if first > 1:
                    self.assertIn('error', self.download_from_youtube(first))
                else:
                    track = Path(self.download_from_youtube(first)['plan']['tracks'][0]['url'].removeprefix('file://'))
                    track.rename(track.with_name(track.name + '.part'))
                    with open(track.with_name(track.name + '.part'), 'r+b') as partial:
                        partial.truncate(345_678)
                    # Records left by an earlier parallel attempt no longer match the partial file.
                    track.with_name(track.name + '.ytdl').write_text(
                        '{"downloader": {"current_fragment": {"index": 2}, "extra_state": {}}}')
                    track.with_name(track.name + '.part-Frag3.part').write_bytes(b'stale')
                Site.failing = {}
                self.assertEqual(self.saved(self.download_from_youtube(second)), Site.VIDEO)
                self.assertNotIn(Site.requests[0][1], ('0-99999', 'bytes=0-'))
                for file in (self.folder / 'job').iterdir():
                    file.unlink()

    def test_a_site_that_refuses_large_requests_gets_smaller_ones(self):
        Site.largest = 100_000
        self.assertEqual(self.saved(self.download_from_youtube(1)), Site.VIDEO)

    def test_a_different_file_never_continues_an_older_partial_one(self):
        first = dict(format_id='137', height=1080, ext='mp4', filesize=100)
        self.assertEqual(wrath_worker._track_filename('/d', 0, first), wrath_worker._track_filename('/d', 0, first))
        self.assertNotEqual(wrath_worker._track_filename('/d', 0, first),
                            wrath_worker._track_filename('/d', 0, first | dict(filesize=200)))

    def test_retrying_a_gallery_keeps_the_images_already_saved(self):
        import requests

        def catalog(*_, **__):
            session = requests.Session()
            files = [dict(url=f'{self.base}/{name}.jpg?signature={len(Site.requests)}', session=session,
                          headers={}, video=False) for name in 'abc']
            return dict(files=files, sessions=[session], title='Post', author='', text='', skippedVideos=0)

        with mock.patch.object(gallery, 'gallery_catalog', catalog), mock.patch.object(gallery, 'FILE_RETRIES', 1):
            Site.failing = {'/b.jpg': 503}
            self.assertIn('HTTP Error 503', self.download('/post', 'images')['error'])
            self.assertEqual([path for path, _ in Site.requests].count('/b.jpg'), 2)
            saved = [file for file in (self.folder / 'job/images').iterdir() if not file.suffix]
            Site.failing, Site.requests = {}, []
            plan = self.download('/post', 'images')['plan']
        self.assertIn('/b.jpg', [path for path, _ in Site.requests])
        self.assertEqual(len(Site.requests), 3 - len(saved))
        names = [file['filename'] for file in plan['galleryFiles']]
        self.assertEqual(names, ['001.jpg', '002.jpg', '003.jpg'])
        self.assertEqual(sorted(file.name for file in (self.folder / 'job/gallery').iterdir()), names)


class CheckTests(unittest.TestCase):
    VIDEO = dict(choices=[dict(height=360)])

    def setUp(self):
        checked.clear()
        self.addCleanup(checked.clear)

    def test_remembers_a_few_recent_checks_that_offered_something(self):
        now = 100.0
        with mock.patch.object(checked.time, 'monotonic', lambda: now):
            checked.remember(dict(url='empty'), dict(choices=[]), dict(id='a'))
            self.assertIsNone(checked.availability(dict(url='empty')))
            checked.remember(dict(url='list'), dict(choices=[], playlist=dict(videos=[])))
            self.assertIsNotNone(checked.availability(dict(url='list')))
            self.assertIsNone(checked.take(dict(url='list')))
            for number in range(checked.KEPT + 1):
                checked.remember(dict(url=str(number)), self.VIDEO, dict(id='a'))
            self.assertIsNone(checked.availability(dict(url='0')))
            self.assertIsNone(checked.availability(dict(url='1', item=2)))
            self.assertIsNotNone(checked.availability(dict(url='1')))
            now += checked.KEEP_SECONDS + 1
            self.assertIsNone(checked.availability(dict(url='1')))
            self.assertIsNone(checked.take(dict(url='2')))

    def test_the_links_of_a_live_video_are_not_kept(self):
        checked.remember(dict(url='live'), self.VIDEO, dict(id='a', live_status='post_live'))
        self.assertIsNone(checked.take(dict(url='live')))

    def inspect(self, photos, media, url='https://x.com/a/status/1'):
        """Checks a post for which gallery-dl and yt-dlp answer with these, or raise them."""
        def answer(value):
            return mock.Mock(side_effect=value) if isinstance(value, Exception) else mock.Mock(return_value=value)

        with mock.patch.object(wrath_worker, 'gallery_catalog', answer(photos)), \
                mock.patch.object(wrath_worker, 'gallery_availability', lambda catalog: catalog), \
                mock.patch.object(wrath_worker, '_inspect_media', answer(media)):
            request = dict(operation='inspect', url=url, signIn={}, cache='')
            return json.loads(wrath_worker.extract(json.dumps(request)))

    def test_a_post_is_checked_for_photos_and_video(self):
        photos, video = dict(choices=[], gallery=dict(count=2)), (self.VIDEO, dict(id='a'), [])
        self.assertEqual(self.inspect(photos, video)['availability'], photos)
        # The video found alongside isn't what the user was shown.
        self.assertIsNone(checked.availability(dict(url='https://x.com/a/status/1')))
        self.assertEqual(self.inspect(None, video)['availability'], self.VIDEO)
        self.assertIsNotNone(checked.take(dict(url='https://x.com/a/status/1')))

    def test_photos_that_need_an_account_say_so(self):
        url = 'https://www.instagram.com/p/abc/'
        account = ValueError('HTTP redirect to login page: authentication required')
        for nothing in (playlists.NoVideosError('There are no videos here.'), ValueError('Unsupported URL')):
            reply = self.inspect(account, nothing, url)
            self.assertTrue(reply['signIn'], reply)
            self.assertIn('Instagram asks for an account', reply['error'])
        self.assertFalse(self.inspect(ValueError('Odd'), ValueError('Unsupported URL'), url).get('signIn'))


class PlaylistTests(unittest.TestCase):
    PAGE = 'https://site.test/list'

    class Downloader:
        """Opens links the way yt-dlp does, and knows one extractor that takes only its own links."""
        opened = ()

        def process_ie_result(self, entry, download):
            self.opened += (entry['url'],)
            return dict(id='opened', formats=[])

        def get_info_extractor(self, key):
            return types.SimpleNamespace(suitable=lambda url: key.lower() in url)

    def entry(self, url, **fields):
        return {'_type': 'url', 'url': url, **fields}

    def listing(self, *entries, **fields):
        return dict(_type='playlist', title='List', webpage_url=self.PAGE, entries=list(entries), **fields)

    def test_lists_videos_with_the_link_or_place_that_leads_to_each(self):
        info = self.listing(
            self.entry('https://tube.test/1', ie_key='Tube', title='A', duration=5),
            self.entry('https://other.test/2', ie_key='Tube', title='B', duration=6),
            self.entry('https://tube.test/3', ie_key='Tube', title='[Private video]'),
            self.entry('https://tube.test/4', ie_key='Tube', title='Now', live_status='is_live'),
            dict(_type='video', webpage_url=self.PAGE, title='C', duration=7), requested_entries=[2, 3, 4, 5, 9])
        reply = playlists.playlist_availability(info, self.Downloader())
        videos = reply['playlist']['videos']
        self.assertEqual([(video['item'], video['url']) for video in videos],
                         [(2, 'https://tube.test/1'), (3, None), (9, None)])
        self.assertEqual((reply['playlist']['unavailable'], reply['playlist']['more']), (2, False))
        self.assertEqual(reply['duration'], 18)

    def test_says_when_a_list_goes_on(self):
        entries = [self.entry(f'https://tube.test/{number}') for number in range(3)]
        with mock.patch.object(playlists, 'LIST_LIMIT', 3):
            for count, more in ((3, False), (10, True), (None, True)):
                reply = playlists.playlist_availability(self.listing(*entries, playlist_count=count), self.Downloader())
                self.assertEqual(reply['playlist']['more'], more)

    def test_a_list_of_unavailable_videos_is_an_error(self):
        with self.assertRaisesRegex(ValueError, 'no videos'):
            playlists.playlist_availability(self.listing(), self.Downloader())

    def test_opens_a_list_of_one_and_the_first_list_inside_a_list(self):
        ydl = self.Downloader()
        nested = self.listing(self.listing(), self.listing(self.entry('https://tube.test/1')))
        self.assertEqual(playlists.single_video(ydl, nested)['id'], 'opened')
        self.assertEqual(ydl.opened, ('https://tube.test/1',))
        two = self.listing(self.entry('https://tube.test/1'), self.entry('https://tube.test/2'))
        with self.assertRaisesRegex(ValueError, 'several videos'):
            playlists.single_video(ydl, two)

    def test_goes_straight_to_a_channels_videos(self):
        for link in ('https://www.youtube.com/@someone', 'https://youtube.com/channel/UC1/?si=x'):
            self.assertTrue(playlists.listing_url(link).endswith('/videos'), link)
        for link in ('https://www.youtube.com/@someone/shorts', 'https://www.youtube.com/watch?v=x',
                     'https://site.test/@someone'):
            self.assertEqual(playlists.listing_url(link), link)


class ImitationTests(unittest.TestCase):
    PAGE = 'https://example.com/video'

    def setUp(self):
        # Only the app has the native library.
        patch = mock.patch.object(imitation, 'curl_cffi', object())
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(imitation._hosts.clear)
        self.addCleanup(imitation._unreachable.clear)

    def attempts(self, url, *results):
        """Each attempt's browser, for attempts that end with `results` in turn."""
        browsers, results = [], iter(results)

        def action():
            browsers.append(imitation.target(url, signed_in=False))
            result = next(results)
            if isinstance(result, Exception):
                raise result
            return result

        return imitation.attempt(url, action), browsers

    def test_connects_as_a_browser_only_after_a_site_refuses_and_remembers_it(self):
        refused = ValueError('Unable to download webpage: HTTP Error 403: Forbidden')
        self.assertEqual(self.attempts(self.PAGE, 'info'), ('info', [None]))
        self.assertEqual(self.attempts(self.PAGE, refused, 'info'), ('info', [None, imitation.BROWSER]))
        self.assertEqual(self.attempts(self.PAGE, 'info'), ('info', [imitation.BROWSER]))
        self.assertIsNone(imitation.target('https://other.example/video', signed_in=False))
        self.assertEqual(imitation.target(self.PAGE, signed_in=True), imitation.SIGNED_IN_BROWSER)

    def test_a_refused_browser_is_forgotten_and_its_error_shown(self):
        with self.assertRaisesRegex(ValueError, 'second'):
            self.attempts(self.PAGE, ValueError('HTTP Error 403'), ValueError('second'))
        self.assertIsNone(imitation.target(self.PAGE, signed_in=False))

    def open_page(self, *results, **params):
        """Opens a page yt-dlp wants a browser for. Returns the browser and timeout of each connection made."""
        made, results = [], iter(results)

        def urlopen(_session, request):
            made.append((request.extensions.get('impersonate'), request.extensions.get('timeout')))
            result = next(results)
            if isinstance(result, Exception):
                raise result
            return result

        with mock.patch.object(yt_dlp.YoutubeDL, 'urlopen', urlopen), \
                imitation.Session({'quiet': True, 'logger': mock.Mock(), **params}) as session:
            session.urlopen(Request(self.PAGE, extensions={'impersonate': imitation.BROWSER}))
        return made

    def test_uses_the_ordinary_connection_where_a_browsers_cannot_get_through(self):
        browser, ordinary = (imitation.BROWSER, imitation.BROWSER_TIMEOUT), (None, None)
        self.assertEqual(self.open_page('page'), [browser])
        self.assertEqual(self.open_page(TransportError('timed out'), 'page'), [browser, ordinary])
        self.assertEqual(self.open_page('page'), [ordinary], 'It should remember the site')

    def test_the_browser_is_tried_again_after_the_whole_connection_was_lost(self):
        with self.assertRaisesRegex(TransportError, 'offline'):
            self.open_page(TransportError('timed out'), TransportError('offline'))
        self.assertEqual(len(self.open_page('page')), 1)
        self.assertFalse(imitation._unreachable)

    def test_curl_connects_to_the_addresses_ios_finds(self):
        class Curl:
            def __init__(self):
                self.options = []

            def impersonate(self, target):
                return target

            def setopt(self, name, value):
                self.options.append((name, value))

        option = types.SimpleNamespace(ECH='ech', URL='url', RESOLVE='resolve')
        imitation._use_system_lookups(Curl, option)
        found = [(socket.AF_INET, 1, 6, '', ('192.0.2.1', 443)), (socket.AF_INET6, 1, 6, '', ('2001:db8::1', 443))]
        curl = Curl()
        with mock.patch.object(lookup, 'getaddrinfo', return_value=found):
            self.assertEqual(curl.impersonate('chrome'), 'chrome')
            curl.setopt('url', self.PAGE.encode())
        self.assertEqual(curl.options, [('ech', 'grease'), ('resolve', ['+example.com:443:192.0.2.1,2001:db8::1']),
                                        ('url', self.PAGE.encode())])
        with mock.patch.object(lookup, 'getaddrinfo', side_effect=socket.gaierror(8, 'unknown')):
            curl.setopt('url', self.PAGE)
        self.assertEqual(curl.options[3:], [('url', self.PAGE)])

    def test_certificates_and_sites_that_refuse_wrath_do_not_fall_back(self):
        with self.assertRaises(CertificateVerifyError):
            self.open_page(CertificateVerifyError('bad certificate'))
        with self.assertRaises(TransportError), \
                mock.patch.object(yt_dlp.YoutubeDL, '_impersonate_target_available', return_value=True):
            self.open_page(TransportError('timed out'), impersonate=imitation.BROWSER)

    def test_other_errors_and_youtube_are_left_to_yt_dlp(self):
        for url, error in ((self.PAGE, 'HTTP Error 404: Not Found'), ('https://youtu.be/x', 'HTTP Error 403')):
            with self.assertRaisesRegex(ValueError, 'HTTP Error'):
                self.attempts(url, ValueError(error))


class LookupTests(unittest.TestCase):
    def setUp(self):
        self.asked = []
        self.addCleanup(lookup._answers.clear)

    def look_up(self, **replies):
        """Looks up a website whose IPv4 (`v4`) and IPv6 (`v6`) halves reply with addresses, an error or a delay."""
        def system(_host, _port, family, *_rest):
            self.asked.append(family)
            reply = replies['v4' if family == socket.AF_INET else 'v6']
            if isinstance(reply, threading.Event):
                reply.wait(5)
                return ['late']
            if isinstance(reply, Exception):
                raise reply
            return reply

        with mock.patch.object(lookup, '_system_lookup', system), mock.patch.object(lookup, 'GRACE', 0.05):
            return lookup.getaddrinfo('example.com', 443, 0, socket.SOCK_STREAM)

    def test_keeps_complete_answers_and_tries_few_addresses_ipv4_first(self):
        for _ in range(2):
            self.assertEqual(self.look_up(v4=['a', 'b', 'c'], v6=['x']), ['a', 'b', 'x'])
        self.assertEqual(len(self.asked), 2)

    def test_does_not_wait_for_a_half_that_never_comes_or_remember_its_absence(self):
        never = threading.Event()
        self.addCleanup(never.set)
        for _ in range(2):
            self.assertEqual(self.look_up(v4=['a'], v6=never), ['a'])
        self.assertEqual(len(self.asked), 4)

    def test_works_with_either_kind_and_reports_when_there_is_none(self):
        missing = socket.gaierror(8, 'nodename nor servname provided')
        self.assertEqual(self.look_up(v4=missing, v6=['x']), ['x'])
        lookup._answers.clear()
        with self.assertRaises(socket.gaierror):
            self.look_up(v4=missing, v6=missing)

    def test_leaves_numeric_addresses_and_special_requests_alone(self):
        for args in (('127.0.0.1', 80), ('::1', 80), ('example.com', 80, socket.AF_INET), (None, 80)):
            with mock.patch.object(lookup, '_system_lookup', return_value='system'):
                self.assertEqual(lookup.getaddrinfo(*args), 'system')

    def test_a_check_ends_when_the_gallery_lookup_times_out(self):
        request = {'url': 'https://www.reddit.com/r/a/comments/b/', 'operation': 'inspect', 'cache': ''}
        with mock.patch.object(wrath_worker, 'gallery_catalog', side_effect=ValueError('Connection timed out')), \
                mock.patch.object(wrath_worker, '_inspect_media') as media:
            reply = json.loads(wrath_worker.extract(json.dumps(request)))
        media.assert_not_called()
        self.assertEqual(reply['error'], 'reddit.com took too long to answer. Check your connection, then try again.')


@unittest.skipUnless(shutil.which('node'), 'needs node to stand in for JavaScriptCore')
class JavaScriptTests(unittest.TestCase):
    @staticmethod
    def run_node(script):
        runner = 'process.stdout.write(String(require("vm").runInNewContext(require("fs").readFileSync(0, "utf8"))))'
        reply = subprocess.run(['node', '-e', runner], input=script, capture_output=True, text=True, check=False)
        if reply.returncode:
            raise RuntimeError(reply.stderr)
        return reply.stdout

    def setUp(self):
        patch = mock.patch.object(native, 'evaluate_javascript', self.run_node, create=True)
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(javascript._stuck.clear)

    def provider(self):
        return javascript.JavaScriptCoreJCP(mock.MagicMock(), mock.MagicMock(), {})

    def test_yt_dlp_uses_it_and_reads_what_the_script_prints(self):
        self.assertTrue(self.provider().is_available())
        self.assertEqual(self.provider()._run_js_runtime('console.log("a"); console.log(1 + 1)'), 'a2')

    def test_a_broken_script_is_reported_to_yt_dlp(self):
        with self.assertRaisesRegex(javascript.JsChallengeProviderError, 'nothing'):
            self.provider()._run_js_runtime('nothing.at.all')

    def test_cancelling_does_not_wait_for_the_script(self):
        ending = threading.Event()
        self.addCleanup(ending.set)
        with mock.patch.object(native, 'evaluate_javascript', lambda _: ending.wait(10)), \
                mock.patch.object(native, 'cancelled', lambda context=None: True), \
                self.assertRaises(runtime.DownloadCancelled):
            javascript.evaluate('')

    def test_a_script_that_never_ends_turns_the_engine_off(self):
        ending = threading.Event()
        self.addCleanup(ending.set)
        with mock.patch.object(native, 'evaluate_javascript', lambda _: ending.wait(10)), \
                mock.patch.object(javascript, 'TIME_LIMIT', 0.2), self.assertRaises(TimeoutError):
            javascript.evaluate('')
        self.assertFalse(self.provider().is_available())

    def test_keeps_only_the_latest_prepared_players(self):
        with tempfile.TemporaryDirectory() as folder:
            cache = Path(folder)
            names = ['old/player1.json', 'new/player1.json', 'new/player2.json', 'new/player3.json', 'new/lib.json']
            for time, name in enumerate(names):
                file = cache / f'challenge-solver-{name}'
                file.parent.mkdir(exist_ok=True)
                file.write_text('{}')
                os.utime(file, (time, time))
            javascript.remove_old_players(cache, 'challenge-solver-new')
            kept = {file.name for file in cache.rglob('*.json')}
            self.assertEqual(kept, {'player2.json', 'player3.json', 'lib.json'})


class RetryWaitTests(unittest.TestCase):
    def test_waits_longer_each_time_up_to_a_limit(self):
        clock = [0.0]

        def sleep(seconds):
            clock[0] += seconds

        with mock.patch.object(runtime.time, 'monotonic', lambda: clock[0]), \
                mock.patch.object(runtime.time, 'sleep', sleep):
            waits = []
            for attempt in range(6):
                before = clock[0]
                self.assertEqual(runtime.retry_wait(None, 8)(n=attempt), 0)
                waits.append(round(clock[0] - before, 3))
        self.assertEqual(waits, [0.5, 1, 2, 4, 8, 8])

    def test_cancelling_ends_a_wait(self):
        with mock.patch.object(native, 'checkpoint', lambda context=None: True), \
                self.assertRaises(runtime.DownloadCancelled):
            runtime.retry_wait(None, 8)(n=9)


if __name__ == '__main__':
    unittest.main()
