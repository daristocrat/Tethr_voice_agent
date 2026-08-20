"""Checks the daily talk-time arithmetic without touching Supabase or OpenAI.

The interesting logic here is not "does 300 minus 10 equal 290" but the edge
cases around a clock the server only sees in glimpses: a first beat with no
previous beat to measure from, a tab that was backgrounded for ten minutes, a
process that restarted mid-call, and an allowance that must never go negative.
Those are what this covers.

The database layer is stubbed, so this runs offline and costs nothing.

Run from backend/:  python test_voice_budget.py
"""

import sys

from services import voice_budget as vb

results = []


def check(name: str, ok: bool, detail: str = "") -> None:
    results.append((name, ok, detail))
    print(f"  {'PASS' if ok else 'FAIL'}  {name}" + (f"  [{detail}]" if detail and not ok else ""))


class FakeClock:
    """Stands in for the time module so intervals are exact, not approximate."""

    def __init__(self) -> None:
        self.t = 10_000.0

    def monotonic(self) -> float:
        return self.t

    def advance(self, seconds: float) -> None:
        self.t += seconds


def install_stubs() -> tuple[FakeClock, dict]:
    clock = FakeClock()
    store: dict[str, int] = {}

    def fake_add(user_id: str, seconds: int) -> int:
        store[user_id] = store.get(user_id, 0) + max(int(seconds), 0)
        return store[user_id]

    def fake_used(user_id: str) -> int:
        return store.get(user_id, 0)

    vb.time = clock
    vb._add = fake_add
    vb.seconds_used = fake_used
    vb._last_beat.clear()
    return clock, store


def main() -> int:
    clock, store = install_stubs()
    vb.DAILY_SECONDS = 300
    vb.MAX_BEAT_SECONDS = 30
    U = "user-1"

    print("\naccrual")
    vb.start(U)
    left = vb.beat(U)
    check("first beat charges nothing", store.get(U, 0) == 0 and left == 300,
          f"used={store.get(U, 0)} left={left}")

    clock.advance(10)
    left = vb.beat(U)
    check("ten seconds of call costs ten seconds", store[U] == 10 and left == 290,
          f"used={store[U]} left={left}")

    clock.advance(25)
    left = vb.beat(U)
    check("intervals accumulate", store[U] == 35 and left == 265, f"used={store[U]}")

    print("\nthe clock the server cannot see")
    clock.advance(600)  # a backgrounded tab, timers throttled
    vb.beat(U)
    check("a huge gap is capped, not charged in full", store[U] == 35 + 30,
          f"used={store[U]}, expected 65")

    fresh = "user-2"
    vb.beat(fresh)
    check("a beat with no start charges nothing (restart mid-call)",
          store.get(fresh, 0) == 0, f"used={store.get(fresh, 0)}")

    print("\nfinishing")
    clock.advance(5)
    left = vb.finish(U)
    check("hang-up banks the final partial interval", store[U] == 70, f"used={store[U]}")
    check("finish forgets the call", U not in vb._last_beat)
    check("remaining is reported after the final bank", left == 230, f"left={left}")

    print("\nexhaustion")
    store[U] = 400  # overspent past the allowance
    check("remaining never goes negative", vb.remaining(U) == 0, f"left={vb.remaining(U)}")
    st = vb.state(U)
    check("state clamps too", st["remaining_seconds"] == 0)

    print("\nthe shape handed to the browser")
    store["u3"] = 60
    st = vb.state("u3")
    expected = {"limit_seconds", "remaining_seconds", "wrapup_seconds",
                "farewell_seconds", "heartbeat_seconds", "resets_in_seconds"}
    check("state carries every field the client reads", set(st) == expected,
          f"got {sorted(st)}")
    check("state reports the real remainder", st["remaining_seconds"] == 240,
          f"got {st['remaining_seconds']}")
    st_override = vb.state("u3", left=7)
    check("a caller can pass a remainder it already computed",
          st_override["remaining_seconds"] == 7)

    print("\nturned off")
    vb.DAILY_SECONDS = 0
    check("disabled reports disabled", vb.enabled() is False)
    check("disabled accrues nothing", vb.beat("u4") == 0 and "u4" not in store)
    check("disabled advertises no limit", vb.state("u4")["limit_seconds"] == 0)
    vb.DAILY_SECONDS = 300

    print("\nday boundary")
    vb.RESET_OFFSET_MINUTES = 0
    utc_day = vb.budget_day()
    vb.RESET_OFFSET_MINUTES = 330  # IST
    ist_day = vb.budget_day()
    check("an offset can move the reset to a local midnight",
          ist_day >= utc_day, f"utc={utc_day} ist={ist_day}")
    check("reset countdown is inside a day",
          0 < vb.seconds_until_reset() <= 86400, f"{vb.seconds_until_reset()}s")
    vb.RESET_OFFSET_MINUTES = 0

    print("\nwording")
    check("five minutes reads as minutes", vb.humanise(300) == "5 minutes",
          vb.humanise(300))
    check("sub-minute reads as seconds", vb.humanise(25) == "25 seconds",
          vb.humanise(25))

    print("\nknobs are coherent")
    check("wind-down starts inside the allowance",
          vb.WRAPUP_SECONDS < vb.DAILY_SECONDS,
          f"wrapup={vb.WRAPUP_SECONDS} daily={vb.DAILY_SECONDS}")
    check("minimum session is smaller than the allowance",
          vb.MIN_SESSION_SECONDS < vb.DAILY_SECONDS)

    failed = [r for r in results if not r[1]]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
