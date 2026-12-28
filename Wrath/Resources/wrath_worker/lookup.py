"""Finds websites' addresses quickly and once.

A link check opens several connections, and Python looks the address up again for each. It also waits for the IPv6
half of a lookup even when that never comes, then tries every address in turn for the full timeout. On a bad network
that alone can outlast a check. `use` makes yt-dlp, gallery-dl and requests share quicker lookups.
"""
import queue
import socket
import threading
import time

# Seconds a complete answer is reused, and how long to wait for the other half once one half has arrived.
KEEP = 60
GRACE = 0.5
# Each unreachable address costs a whole timeout, so only this many of each kind are tried.
ADDRESSES = 2
_system_lookup = socket.getaddrinfo
_answers = {}


def _look_up(host, port, kind, proto):
    """Addresses with IPv4 first, and whether both halves were answered."""
    answers, found = queue.SimpleQueue(), {}
    families = (socket.AF_INET, socket.AF_INET6)

    def ask(family):
        try:
            answers.put((family, _system_lookup(host, port, family, kind, proto)))
        except Exception as error:
            answers.put((family, error))

    for family in families:
        # A lookup can't be cancelled. A late one ends by itself.
        threading.Thread(target=ask, args=(family,), daemon=True).start()
    while len(found) < len(families):
        usable = any(isinstance(answer, list) for answer in found.values())
        try:
            family, answer = answers.get(timeout=GRACE if usable else None)
        except queue.Empty:
            break
        found[family] = answer
    addresses = [address for family in families if isinstance(found.get(family), list)
                 for address in found[family][:ADDRESSES]]
    if not addresses:
        raise found[socket.AF_INET]
    return addresses, len(found) == len(families)


def getaddrinfo(host, port, family=0, type=0, proto=0, flags=0):  # noqa: PLR0913, PLR0917  As in socket.
    if family or flags or not isinstance(host, str) or ':' in host or host.replace('.', '').isdigit():
        return _system_lookup(host, port, family, type, proto, flags)
    key = (host, port, type, proto)
    kept = _answers.get(key)
    if kept and time.monotonic() - kept[0] < KEEP:
        return list(kept[1])
    addresses, complete = _look_up(*key)
    if complete:
        _answers[key] = (time.monotonic(), addresses)
    return list(addresses)


def use():
    socket.getaddrinfo = getaddrinfo
