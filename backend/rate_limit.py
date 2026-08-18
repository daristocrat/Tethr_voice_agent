"""Per-user spend limits.

Authentication stops strangers using the API; it doesn't stop one signed-in
account from running the OpenAI bill up on its own. Every endpoint that costs
money gets a ceiling here.

Deliberately in-process and dependency-free: a sliding window per user held in
a dict. The honest limitation is that the window is per instance, so N replicas
allow N times the limit. That's fine at one small container and wrong at scale —
move to Redis before scaling out horizontally.
"""

import os
import threading
import time
from collections import defaultdict, deque

from fastapi import HTTPException

# 0 disables a limit entirely.
CHAT_PER_HOUR = int(os.environ.get("TETHR_CHAT_PER_HOUR", "60"))
VOICE_SESSIONS_PER_DAY = int(os.environ.get("TETHR_VOICE_SESSIONS_PER_DAY", "20"))
REFLECTS_PER_HOUR = int(os.environ.get("TETHR_REFLECTS_PER_HOUR", "10"))

HOUR = 3600
DAY = 86400

# Endpoints run in FastAPI's threadpool (they're `def`, not `async def`), so
# concurrent requests really do touch this at the same time.
_lock = threading.Lock()
_hits: dict[tuple[str, str], deque[float]] = defaultdict(deque)
_last_sweep = 0.0


def _sweep(now: float) -> None:
    """Drop buckets nobody has touched in a day. Without this the dict grows
    once per user forever. Caller must hold the lock."""
    global _last_sweep
    if now - _last_sweep < HOUR:
        return
    _last_sweep = now
    for key in [k for k, q in _hits.items() if not q or now - q[-1] > DAY]:
        del _hits[key]


def enforce(user_id: str, bucket: str, limit: int, window: int) -> None:
    """Record one use, or raise 429 if the user is over their allowance."""
    if limit <= 0:
        return
    now = time.monotonic()
    with _lock:
        _sweep(now)
        hits = _hits[(bucket, user_id)]
        cutoff = now - window
        while hits and hits[0] < cutoff:
            hits.popleft()
        if len(hits) >= limit:
            retry_after = int(hits[0] + window - now) + 1
            raise HTTPException(
                429,
                f"Rate limit reached for {bucket}: {limit} per "
                f"{'hour' if window == HOUR else 'day'}. Try again in {retry_after}s.",
                headers={"Retry-After": str(retry_after)},
            )
        hits.append(now)


def chat_message(user_id: str) -> None:
    enforce(user_id, "chat", CHAT_PER_HOUR, HOUR)


def voice_session(user_id: str) -> None:
    """The expensive one — a Realtime session bills for as long as it's open."""
    enforce(user_id, "voice_session", VOICE_SESSIONS_PER_DAY, DAY)


def reflect(user_id: str) -> None:
    enforce(user_id, "reflect", REFLECTS_PER_HOUR, HOUR)
