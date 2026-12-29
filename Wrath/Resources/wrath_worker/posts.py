"""What a website says about a post or video: its title, its full text, and its chapters."""
import html
import math
import re

TITLE_LIMIT = 300
# A post without a title is called by the start of its text, which should fit a file's name.
SHORT_TITLE_LIMIT = 120
TEXT_LIMIT = 10_000
CHAPTER_TITLE_LIMIT = 200
# MP3 counts them in one byte.
CHAPTER_LIMIT = 255
_BREAK = re.compile(r'<(?:br\s*/?|/p|/div|/li|/h\d|/blockquote)>\s*', re.I)
_TAG = re.compile(r'</?(?:a|abbr|b|blockquote|br|code|div|em|figure|h\d|hr|i|img|li|ol|p|s|small|span|strong|sub|sup|'
                  r'u|ul)(?:\s[^<>]*)?/?>', re.I)


def _plain(text):
    """`text` without the HTML some websites write posts in, and with at most one empty line in a row."""
    if not isinstance(text, str):
        return ''
    if _TAG.search(text):
        text = html.unescape(_TAG.sub('', _BREAK.sub('\n', text)))
    return re.sub(r'\n{3,}', '\n\n', '\n'.join(line.strip() for line in text.splitlines())).strip()


def _shortened(text, limit):
    if len(text) <= limit:
        return text
    start = text[:limit]
    # Between words, unless the text has none.
    return (start.rsplit(None, 1)[0] if re.search(r'\s', start[limit // 2:]) else start).rstrip(' ,.;:-') + '…'


def title_and_text(title, text):
    """A post's title, and its full text or '' when that adds nothing to the title.

    Many posts have only text. Its first line with words in it then becomes the title."""
    title, text = _plain(title), _plain(text)
    if not title or '\n' in title or len(title) > TITLE_LIMIT:
        # TikTok, for one, gives the whole text as the title.
        text = text or title
        first = next((line.strip() for line in text.split('\n') if re.search(r'\w', line)), text.split('\n')[0])
        title = _shortened(first, SHORT_TITLE_LIMIT)
    return title, '' if text == title else _shortened(text, TEXT_LIMIT)


def post_text(info):
    """The text that came with a video, or '' when it only repeats the title."""
    text = _plain(info.get('description'))
    return '' if text == _plain(info.get('title')) else _shortened(text, TEXT_LIMIT)


def chapters(info):
    """The chapters that divide a video, or none."""
    duration = info.get('duration') or math.inf
    found = []
    for chapter in info.get('chapters') or []:
        start, end, title = (chapter.get(key) for key in ('start_time', 'end_time', 'title'))
        if not isinstance(start, (int, float)) or not 0 <= start < duration:
            continue
        if found and start <= found[-1]['start']:
            continue
        title = ' '.join(str(title or '').split())
        if not title or re.fullmatch(r'<Untitled Chapter \d+>', title):
            # yt-dlp's name for what comes before the first chapter, or for one without a name.
            title = f'Chapter {len(found) + 1}' if found else 'Start'
        end = min(end, duration) if isinstance(end, (int, float)) and end > start else None
        found.append(dict(start=float(start), end=end, title=_shortened(title, CHAPTER_TITLE_LIMIT)))
    found = found[:CHAPTER_LIMIT]
    for chapter, following in zip(found, found[1:], strict=False):
        chapter['end'] = following['start']
    if len(found) < 2 or found[-1]['end'] is None and math.isinf(duration):
        return []
    found[-1]['end'] = float(found[-1]['end'] or duration)
    return found
