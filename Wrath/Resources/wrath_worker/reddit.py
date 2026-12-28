"""Reads Reddit posts where Reddit refuses gallery-dl's ordinary connection.

Reddit accepts a browser's connection for the same request. Signed out, it still shows a public post's photos on the
page it offers for embedding the post in other websites.
"""
import html
import io
import re
import urllib.parse

import certifi
import requests
from yt_dlp.networking.common import Request
from yt_dlp.networking.exceptions import HTTPError

from . import imitation
from .runtime import QuietLogger
from .signin import browser_agent, cookie_jar

SITE = 'https://www.reddit.com/'
TIMEOUT = 8
# The original of a photo is named after the last part of its preview's name.
_PHOTO = re.compile(r'https://(?:[a-z]+\.)?(?:preview|i)\.redd\.it/(?:[^/?"\s]*-v0-)?([a-z0-9]+\.(?:jpe?g|png|gif|webp))\b')
_PLACE = re.compile(r'/(r|u|user)/([\w-]+)/comments/')
_IMAGE = re.compile(r'<img\b[^>]*>')
_TITLE = re.compile(r'<h1\b[^>]*>(.*?)</h1>', re.S)
_AUTHOR = re.compile(r'href="[^"]*/user/([\w-]+)/?["?]')


def _open(url, access, context):
    """The status, final address and text of a page opened as a browser."""
    own_browser = browser_agent(SITE, access, imitating=True)
    params = dict(quiet=True, logger=QuietLogger(context), ca_certs=certifi.where(), socket_timeout=TIMEOUT,
                  cachedir=False, impersonate=imitation.SIGNED_IN_BROWSER if own_browser else imitation.BROWSER)
    if own_browser:
        params['http_headers'] = {'User-Agent': own_browser}
    with imitation.Session(params) as session:
        for cookie in cookie_jar(SITE, access):
            session.cookiejar.set_cookie(cookie)
        try:
            response = session.urlopen(Request(url))
        except HTTPError as error:
            response = error.response
        with response:
            return response.status, response.url, response.read()


def answer_as_browser(url, params, access, context):
    """Asks for `url` again as a browser. The answer looks like one to gallery-dl's own request."""
    query = '?' + urllib.parse.urlencode(params) if params else ''
    answer = requests.Response()
    answer.status_code, answer.url, body = _open(url + query, access, context)
    answer.raw = io.BytesIO(body)
    answer.encoding = 'utf-8'
    # gallery-dl reads where a share link leads from here.
    answer.headers['location'] = answer.url
    return answer


def embedded_photos(link, post, context):
    """The title, author and photos of a public post, from the page for embedding it. A video has no photos."""
    place = _PLACE.search(link)
    # Reddit finds the post by its ID, but the address must name a real community. An account isn't needed.
    kind, name = ('r' if place[1] == 'r' else 'user', place[2]) if place else ('r', 'pics')
    status, _, body = _open(f'https://embed.reddit.com/{kind}/{name}/comments/{post}/?embed=true', {}, context)
    page = body.decode('utf-8', 'replace')
    if status != requests.codes.ok or '<shreddit-player' in page:
        return '', '', []
    title, author = _TITLE.search(page), _AUTHOR.search(page)
    names = dict.fromkeys(match[1] for image in _IMAGE.findall(page) if (match := _PHOTO.search(html.unescape(image))))
    return (html.unescape(re.sub(r'<[^>]+>', '', title[1])).strip() if title else '', author[1] if author else '',
            [f'https://i.redd.it/{name}' for name in names])
