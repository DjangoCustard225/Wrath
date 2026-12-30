"""Remembers what the latest link checks found.

A download needs the same answers from the website as the check just before it, which can take seconds to get. Media
links stop working after a while, so an answer is only kept for a few minutes.
"""
import hashlib
import json
import threading
import time
from typing import NamedTuple

KEEP_SECONDS = 300
KEPT = 4
_lock = threading.Lock()
_checks = {}


class Check(NamedTuple):
    time: float
    availability: dict
    # What yt-dlp read about the video and the cookies the website set meanwhile. A playlist has none.
    info: dict | None
    cookies: list
    # The Size of each track measured since, by its format ID and whether only its audio is saved.
    sizes: dict


def access_key(data):
    """Tells checks of one link apart when a sign-in changed what the website shows."""
    return hashlib.sha256(json.dumps(data.get('signIn') or {}, sort_keys=True).encode()).hexdigest()


def _key(data):
    return data['url'], data.get('item'), access_key(data)


def _drop_old():
    for key, check in list(_checks.items()):
        if time.monotonic() - check.time > KEEP_SECONDS:
            del _checks[key]


def remember(data, availability, info=None, cookies=()):
    # The pieces of a stream that was live just now are looked up while downloading, by the check's own session.
    if info and info.get('live_status') in ('is_live', 'is_upcoming', 'post_live'):
        info = None
    with _lock:
        _drop_old()
        _checks.pop(_key(data), None)
        while len(_checks) >= KEPT:
            del _checks[next(iter(_checks))]
        _checks[_key(data)] = Check(time.monotonic(), availability, info, list(cookies), {})


def availability(data):
    """What a recent check of the same link offers, or None. A link that offered nothing is worth asking about again."""
    with _lock:
        _drop_old()
        check = _checks.get(_key(data))
    if check and (check.availability['choices'] or check.availability.get('playlist')):
        return check.availability
    return None


def look(data):
    """The recent check of the same video, while no download has taken it."""
    with _lock:
        _drop_old()
        check = _checks.get(_key(data))
        return check if check and check.info else None


def take(data):
    """The recent check of the same video, for one download only: trying again needs fresh links."""
    with _lock:
        _drop_old()
        check = _checks.get(_key(data))
        if not check or not check.info:
            return None
        _checks[_key(data)] = check._replace(info=None, cookies=[])
        return check


def clear():
    with _lock:
        _checks.clear()
