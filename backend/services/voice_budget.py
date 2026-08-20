"""Daily spoken-minutes allowance, and the wind-down that spends the last of it.

Two things make this different from the ceilings in rate_limit.py, and both
push the state into Postgres.

The first is that a day outlives a process. Those counters are a dict in
process memory, which is right for "60 messages an hour" — a burst ceiling only
has to hold for as long as the burst. A daily allowance held the same way
resets every time the container restarts, and the container this runs on sleeps
after a quarter hour of quiet. The limit would evaporate several times a day.

The second is that nothing on the server can see the clock that matters. A
voice call is browser-to-OpenAI over WebRTC; no audio and no timing passes
through here. So the browser heartbeats while a call is live and the server
accrues against its *own* clock on each beat. A client that stops beating
stops accruing, which is the honest limitation recorded at the bottom of this
file — but it cannot talk its way to a smaller number than the wall clock, and
whatever it does spend is still there tomorrow.
"""

import os
import threading
import time
from datetime import datetime, timedelta, timezone

from database.supabase_client import get_client

# The allowance itself. 0 disables the whole feature: no accrual, no wind-down,
# and the client is told not to run a timer at all.
DAILY_SECONDS = int(os.environ.get("TETHR_VOICE_SECONDS_PER_DAY", "300"))

# How much of the allowance is left when the agent starts steering the
# conversation towards an ending. Long enough to finish a thought and say a
# real goodbye; short enough that it isn't most of the call.
WRAPUP_SECONDS = int(os.environ.get("TETHR_VOICE_WRAPUP_SECONDS", "60"))

# Grace after the allowance hits zero, for the farewell to actually be spoken.
# The call is over when the agent stops talking or this elapses, whichever is
# first — it is a backstop against a farewell that never arrives, not a budget.
FAREWELL_SECONDS = int(os.environ.get("TETHR_VOICE_FAREWELL_SECONDS", "25"))

# A call with less than this left is not worth starting: the wind-down would
# begin before the conversation did. Those leftover seconds are rolled into
# "come back tomorrow" instead, which is a better experience than a greeting
# followed immediately by a goodbye.
MIN_SESSION_SECONDS = int(os.environ.get("TETHR_VOICE_MIN_SESSION_SECONDS", "30"))

# How often the browser reports in. Every beat is a database write, so this
# trades granularity against chatter; ten seconds is far finer than needed to
# land a five minute limit accurately.
HEARTBEAT_SECONDS = int(os.environ.get("TETHR_VOICE_HEARTBEAT_SECONDS", "10"))

# Ceiling on what a single beat can add. A backgrounded tab gets its timers
# throttled hard by the browser, so without this a user who switched apps for
# ten minutes would come back to a spent allowance for a call they weren't
# having. Erring towards under-charging is the right way to be wrong here.
MAX_BEAT_SECONDS = HEARTBEAT_SECONDS * 3

# Which midnight resets the allowance, as an offset from UTC in minutes. The
# default of 0 means UTC; set it to 330 for IST so "see you tomorrow" turns
# over at local midnight rather than at half past five in the morning.
RESET_OFFSET_MINUTES = int(os.environ.get("TETHR_BUDGET_UTC_OFFSET_MINUTES", "0"))

_lock = threading.Lock()
# user_id -> monotonic timestamp of that user's last accrued beat. Only ever
# holds users with a call open right now; finish() removes them.
_last_beat: dict[str, float] = {}


def enabled() -> bool:
    return DAILY_SECONDS > 0


def budget_day() -> str:
    """The date the allowance is counted against, as an ISO string for Postgres."""
    now = datetime.now(timezone.utc) + timedelta(minutes=RESET_OFFSET_MINUTES)
    return now.date().isoformat()


def seconds_until_reset() -> int:
    """For telling the user when they can talk again, rather than making them
    guess what 'tomorrow' means."""
    now = datetime.now(timezone.utc) + timedelta(minutes=RESET_OFFSET_MINUTES)
    tomorrow = (now + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
    return max(int((tomorrow - now).total_seconds()), 0)


def seconds_used(user_id: str) -> int:
    if not enabled():
        return 0
    res = (
        get_client()
        .table("voice_usage")
        .select("seconds_used")
        .eq("user_id", user_id)
        .eq("usage_date", budget_day())
        .limit(1)
        .execute()
    )
    rows = res.data or []
    return int(rows[0]["seconds_used"]) if rows else 0


def remaining(user_id: str) -> int:
    if not enabled():
        return 0
    return max(DAILY_SECONDS - seconds_used(user_id), 0)


def _add(user_id: str, seconds: int) -> int:
    """Returns the day's new running total."""
    res = get_client().rpc(
        "voice_usage_add",
        {"p_user_id": user_id, "p_date": budget_day(), "p_seconds": int(seconds)},
    ).execute()
    return int(res.data or 0)


def start(user_id: str) -> None:
    """Marks the start of a call so the first beat has something to measure
    from. Without this the opening interval would be free."""
    if not enabled():
        return
    with _lock:
        _last_beat[user_id] = time.monotonic()


def beat(user_id: str) -> int:
    """Accrue the time since this user's last beat and return what's left.

    Measured on the server's clock, so the number the browser believes has no
    bearing on the number that gets charged.
    """
    if not enabled():
        return 0
    now = time.monotonic()
    with _lock:
        previous = _last_beat.get(user_id)
        _last_beat[user_id] = now
    # No previous beat means either the first beat of a call or the first after
    # a restart wiped the map. Either way there is no interval to charge for.
    elapsed = 0 if previous is None else min(int(now - previous), MAX_BEAT_SECONDS)
    total = _add(user_id, elapsed) if elapsed > 0 else seconds_used(user_id)
    return max(DAILY_SECONDS - total, 0)


def finish(user_id: str) -> int:
    """Accrue the final partial interval and forget the call."""
    if not enabled():
        return 0
    left = beat(user_id)
    with _lock:
        _last_beat.pop(user_id, None)
    return left


def state(user_id: str, left: int | None = None) -> dict:
    """The shape every voice endpoint hands the browser, so the client has one
    thing to read rather than three."""
    if not enabled():
        return {"limit_seconds": 0, "remaining_seconds": 0, "wrapup_seconds": 0,
                "farewell_seconds": 0, "heartbeat_seconds": 0, "resets_in_seconds": 0}
    return {
        "limit_seconds": DAILY_SECONDS,
        "remaining_seconds": remaining(user_id) if left is None else left,
        "wrapup_seconds": WRAPUP_SECONDS,
        "farewell_seconds": FAREWELL_SECONDS,
        "heartbeat_seconds": HEARTBEAT_SECONDS,
        "resets_in_seconds": seconds_until_reset(),
    }


def humanise(seconds: int) -> str:
    """'5 minutes', '90 seconds' — for prompts and error messages, where a raw
    number of seconds reads like a machine wrote it."""
    if seconds >= 120:
        return f"{round(seconds / 60)} minutes"
    if seconds >= 60:
        return "a minute" if seconds < 90 else "about a minute and a half"
    return f"{seconds} seconds"


# Known gap: a modified client can hold one call open past its allowance by
# simply not beating. It cannot start another one — the check in
# routes/voice.py runs server-side against the stored total — so the exposure
# is bounded by the length of a single Realtime session rather than by the
# user's willingness to keep going. Closing it properly means moving the audio
# through this server, which costs every call the latency that WebRTC exists to
# avoid. Worth revisiting only if a bill says so.
