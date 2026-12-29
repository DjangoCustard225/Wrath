"""Ends a link check that gets stuck, and says which website it was waiting for.

The app has one engine thread and stops waiting for a check after 30 seconds. A check still running then would hold up
every later one. So each check runs on a thread of its own, which is left to end by itself once its time is up.
"""
import queue
import threading
import time

from .runtime import check_cancelled, on_thread, stop_with
from .urls import hostname

LIMIT = 26
# The latest request of the running check. Downloads make requests at the same time, on threads without this.
_check = threading.local()


class StuckError(Exception):
    """A link check that ran out of time."""


def contacting(url):
    """Notes a request, to explain a check that never gets its answer."""
    latest = getattr(_check, 'latest', None)
    if latest:
        latest.update(host=hostname(url) or 'the website', number=latest['number'] + 1)


def alongside(work):
    """Runs another part of the running check at the same time. Returns its Future."""
    latest = getattr(_check, 'latest', None)

    def run():
        _check.latest = latest
        return work()
    return on_thread(run)


def within_limit(check):
    """The result of `check`, which must finish in time."""
    latest = {'host': None, 'number': 0}
    replies, stop = queue.SimpleQueue(), threading.Event()

    def run():
        stop_with(stop)
        _check.latest = latest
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
                    raise StuckError(_explanation(latest)) from None
                continue
            if error:
                raise error
            return result
    finally:
        # Ends the thread at its next step if it is still running.
        stop.set()


def _explanation(latest):
    if not latest['host']:
        return 'Checking this link took too long. Try again.'
    return (f'Checking this link took too long. Wrath was waiting for {latest["host"]} '
            f'(request {latest["number"]}). Try again.')
