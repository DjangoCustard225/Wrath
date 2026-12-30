"""Cancellation, event reporting and log capture shared by every worker operation."""
import json
import re
import threading
import time
from concurrent.futures import Future

try:
    import wrath_native
except ImportError:  # Allows host-side integration tests.
    wrath_native = None


NO_INFO = 'yt-dlp did not return media information for this link.'
CHALLENGE_UNSOLVED = 'Some YouTube qualities may be missing, because a check on its site could not be completed.'


class DownloadCancelled(BaseException):
    """Leave upstream retry loops immediately without changing downloader code."""


_thread = threading.local()


def stop_with(event):
    """Lets `event` cancel the work on this thread, which the app's own cancellation doesn't reach."""
    _thread.stop = event


def on_thread(work, context=None):
    """Runs `work` alongside, on a thread that stops when this one's work does. Returns its Future.

    Whoever passes `context` must wait for the Future before the app's call ends, because it belongs to that call."""
    future, stop = Future(), getattr(_thread, 'stop', None)

    def run():
        _thread.stop, _thread.context = stop, context
        try:
            future.set_result(work())
        except BaseException as error:  # noqa: BLE001  Raised again wherever the result is needed.
            future.set_exception(error)

    threading.Thread(target=run, daemon=True).start()
    return future


def _is_stopped():
    stop = getattr(_thread, 'stop', None)
    return stop is not None and stop.is_set()


def check_cancelled(context=None):
    context = context or getattr(_thread, 'context', None)
    if _is_stopped() or (wrath_native and wrath_native.cancelled(context)):
        raise DownloadCancelled()


def checkpoint(context):
    """Like check_cancelled, but also waits here while the download is paused."""
    if _is_stopped() or (wrath_native and wrath_native.checkpoint(context)):
        raise DownloadCancelled()


def retry_wait(context, longest):
    """A yt-dlp retry_sleep_functions entry. Waits 0.5, 1, 2… seconds, up to `longest`, so a short network
    drop doesn't use up every retry at once. It waits here, rather than in yt-dlp, so Cancel still works."""
    def wait(n):
        deadline = time.monotonic() + min(longest, 0.5 * 2 ** min(n, 10))
        checkpoint(context)
        while (remaining := deadline - time.monotonic()) > 0:
            time.sleep(min(0.1, remaining))
            checkpoint(context)
        return 0
    return wait


def shared_context():
    """The context for `on_thread`, for work that is itself on such a thread or on the app's own."""
    return getattr(_thread, 'context', None) or native_context()


def native_context():
    return wrath_native.context() if wrath_native else None


def safe_message(message):
    # Upstream warnings may contain signed URLs; never forward those to the UI.
    return re.sub(r'https?://[^\s<>]+', '[link]', str(message)).removeprefix('ERROR: ').replace('\r', '').strip()[:1200]


def report(context, event):
    if wrath_native:
        wrath_native.report(context, json.dumps(event, allow_nan=False))


class QuietLogger:
    """yt-dlp logger that keeps a few sanitized messages and polls for cancellation."""

    def __init__(self, context=None):
        self.context = context
        self.warnings = []
        self.errors = []

    def debug(self, message):
        check_cancelled(self.context)

    def warning(self, message):
        check_cancelled(self.context)
        # yt-dlp explains these with technical detail and command-line options.
        if re.search(r'JavaScript runtime|challenge solving failed|signature solving failed|JS Challenge'
                     r'|solving .*challenge request', str(message), re.I):
            message = CHALLENGE_UNSOLVED
        message = safe_message(message)
        if message not in self.warnings and len(self.warnings) < 4:
            self.warnings.append(message)

    def error(self, message):
        check_cancelled(self.context)
        message = safe_message(message)
        if message and message not in self.errors and len(self.errors) < 4:
            self.errors.append(message)


def require_info(info, logger):
    if isinstance(info, dict):
        return info
    if logger.errors:
        raise ValueError(logger.errors[-1])
    raise ValueError(NO_INFO)
