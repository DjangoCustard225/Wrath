"""Solves YouTube's JavaScript challenges with iOS's own engine.

YouTube hides some formats behind a puzzle in its player script. yt-dlp solves it with its own solver script
(yt-dlp-ejs) in whatever engine it is given; importing this module gives it JavaScriptCore.
"""
import contextlib
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import yt_dlp_ejs
from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
from yt_dlp.extractor.youtube.jsc.provider import (
    JsChallengeProviderError,
    register_preference,
    register_provider,
)
from yt_dlp.extractor.youtube.pot._provider import BuiltinIEContentProvider

from .runtime import check_cancelled, wrath_native

# Far longer than any phone needs, so a script that never ends can't hold up a download forever.
TIME_LIMIT = 60
# YouTube serves one player at a time, and overlaps two for a while when it changes.
PLAYERS_KEPT = 2
# One script at a time: preparing a new player briefly needs about 200 MB.
_engine = ThreadPoolExecutor(max_workers=1, thread_name_prefix='Wrath.JavaScript')
# Set once a script never ended. The engine is then lost, and yt-dlp goes on without one.
_stuck = threading.Event()


def evaluate(script):
    """The text of `script`'s last statement. It runs on its own thread, because the engine can't be interrupted:
    cancelling returns at once and lets it finish."""
    future = _engine.submit(wrath_native.evaluate_javascript, script)
    try:
        deadline = time.monotonic() + TIME_LIMIT
        while time.monotonic() < deadline:
            with contextlib.suppress(TimeoutError):
                return future.result(timeout=0.1)
            check_cancelled()
        _stuck.set()
        raise TimeoutError('The script took too long.')
    finally:
        # Only stops one that is still waiting for its turn.
        future.cancel()


@register_provider
class JavaScriptCoreJCP(EJSBaseJCP, BuiltinIEContentProvider):
    PROVIDER_NAME = 'javascriptcore'
    JS_RUNTIME_NAME = 'javascriptcore'
    # Preparing a player takes seconds, and using a prepared one a fraction of a second. yt-dlp leaves this off
    # because it never deletes old players; `_real_bulk_solve` does. A new solver starts over.
    _ENABLE_PREPROCESSED_PLAYER_CACHE = True
    _CACHE_SECTION = f'challenge-solver-{yt_dlp_ejs.version}'

    def is_available(self):
        return self._available and not _stuck.is_set() and hasattr(wrath_native, 'evaluate_javascript')

    def _real_bulk_solve(self, requests):
        yield from super()._real_bulk_solve(requests)
        remove_old_players(Path(self.ie.get_param('cachedir')), self._CACHE_SECTION)

    def _run_js_runtime(self, stdin):
        # The solver prints its answer, which here becomes the script's result.
        script = f'var output = ""; var console = {{log(text) {{ output += text; }}}};\n{stdin}\n;output;'
        try:
            return evaluate(script)
        except (RuntimeError, TimeoutError) as error:
            raise JsChallengeProviderError(f'JavaScriptCore: {error}') from error


@register_preference(JavaScriptCoreJCP)
def _preference(_provider, _requests):
    return 1000


def remove_old_players(cache, section):
    """Keeps the latest prepared players, about 4 MB each, and nothing from earlier solvers."""
    def age(file):
        try:
            return -file.stat().st_mtime
        except OSError:
            return 0

    players = sorted((cache / section).glob('player*.json'), key=age)
    earlier = [file for folder in cache.glob('challenge-solver*') if folder.name != section
               for file in folder.glob('*.json')]
    for file in players[PLAYERS_KEPT:] + earlier:
        with contextlib.suppress(OSError):
            file.unlink()
