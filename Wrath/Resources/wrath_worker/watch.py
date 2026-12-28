"""Ends a link check that gets stuck, and says which website it was waiting for.

The app has one engine thread and stops waiting for a check after 30 seconds. A check still running then would hold up
every later one. So each check runs on a thread of its own, which is left to end by itself once its time is up.
"""
import queue
import threading
import time

from .runtime import check_cancelled, stop_with
from .urls import hostname

LIMIT = 26
# The latest request of the running check.
_latest = {'host': None, 'number': 0}


class StuckError(Exception):
    """A link check that ran out of time."""


def contacting(url):
    """Notes a request, to explain a check that never gets its answer."""
    _latest.update(host=hostname(url) or 'the website', number=_latest['number'] + 1)


def within_limit(check):
    """The result of `check`, which must finish in time."""
    _latest.update(host=None, number=0)
    replies, stop = queue.SimpleQueue(), threading.Event()

    def run():
        stop_with(stop)
        try:
            replies.put((check(), None))
        except BaseException as error:  # noqa: BLE001  Raised again below, on the engine's thread.
            replies.put((None, error))

    threading.Thread(target=run, daemon=True).start()
    deadline = time.monotonic() + LIMIT
    try:
        while True:
            try:
                result, error = replies.get(timeout=0.1)
            except queue.Empty:
                check_cancelled()
                if time.monotonic() > deadline:
                    raise StuckError(_explanation()) from None
                continue
            if error:
                raise error
            return result
    finally:
        # Ends the thread at its next step if it is still running.
        stop.set()


def _explanation():
    if not _latest['host']:
        return 'Checking this link took too long. Try again.'
    return (f'Checking this link took too long. Wrath was waiting for {_latest["host"]} '
            f'(request {_latest["number"]}). Try again.')
