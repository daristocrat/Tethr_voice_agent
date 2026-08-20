from datetime import datetime, timezone
from pathlib import Path

from services import (
    conversation_service,
    memory_service,
    openai_service,
    profile_service,
    voice_budget,
)

_BASE_PROMPT_PATH = Path(__file__).resolve().parent.parent / "prompts" / "system_prompt.txt"


def _time_since_last_message(history: list[dict]) -> str:
    if not history:
        return "This is your first ever conversation with this user."
    last = history[-1]["created_at"]
    last_dt = datetime.fromisoformat(last.replace("Z", "+00:00"))
    delta = datetime.now(timezone.utc) - last_dt
    minutes = delta.total_seconds() / 60
    if minutes < 30:
        return "The conversation below is still in progress — just continue it naturally."
    if minutes < 60 * 24:
        gap = f"about {int(minutes // 60)} hour(s)" if minutes >= 60 else f"{int(minutes)} minutes"
    else:
        gap = f"about {delta.days} day(s)"
    return (
        f"The user is returning after {gap} away. The conversation below is from "
        "previous session(s) — greet them like a friend you're catching up with, and "
        "if something was left hanging last time (a product they were going to try, "
        "a trip, an event), ask how it went."
    )


def _highlight_section(highlight: dict | None) -> str:
    """The rolling digest from the last reflection pass. This is what makes a
    new session feel like a continuation rather than a fresh start."""
    if not highlight:
        return ""
    lines = [f"## Where you left off\n{highlight['highlight']}"]
    threads = highlight.get("open_threads") or []
    if threads:
        thread_lines = "\n".join(f"- {t}" for t in threads)
        lines.append(
            "Left hanging last time — worth picking up if it fits naturally, but "
            f"don't interrogate them about all of it:\n{thread_lines}"
        )
    return "\n\n".join(lines) + "\n\n"


def _build_system_prompt(
    profile: dict,
    memories: list[dict],
    history: list[dict],
    highlight: dict | None = None,
) -> str:
    base_prompt = _BASE_PROMPT_PATH.read_text(encoding="utf-8")
    profile_lines = "\n".join(f"- {k}: {v}" for k, v in profile.items()) or "(none yet)"
    memory_lines = "\n".join(f"- [{m['id']}] {m['content']}" for m in memories) or "(none yet)"
    return (
        f"{base_prompt}\n\n"
        f"## User profile\n{profile_lines}\n\n"
        f"## Known memories about this user\n{memory_lines}\n\n"
        f"{_highlight_section(highlight)}"
        f"## Session context\n{_time_since_last_message(history)}\n"
    )


def get_tool_handlers(user_id: str) -> dict:
    return {
        "update_profile": lambda args: profile_service.update_profile(user_id, args["fields"]),
        "save_memory": lambda args: memory_service.add_memory(user_id, args["content"]),
        "delete_memory": lambda args: memory_service.delete_memory(user_id, args["memory_id"]),
    }


def handle_chat_message(user_id: str, message: str) -> str:
    profile = profile_service.get_profile(user_id)
    memories = memory_service.get_memories(user_id)
    history = conversation_service.get_recent_messages(user_id)
    highlight = memory_service.get_highlight(user_id)

    messages = [
        {"role": "system", "content": _build_system_prompt(profile, memories, history, highlight)}
    ]
    messages += [{"role": m["role"], "content": m["content"]} for m in history]
    messages.append({"role": "user", "content": message})

    conversation_service.save_message(user_id, "user", message)

    reply = openai_service.run_with_tools(
        messages=messages,
        tool_handlers=get_tool_handlers(user_id),
    )

    conversation_service.save_message(user_id, "assistant", reply)
    return reply


def build_voice_instructions(user_id: str, seconds_left: int | None = None) -> str:
    """Instructions for a realtime voice session. The realtime model has no
    separate message history, so recent conversation is inlined as text."""
    profile = profile_service.get_profile(user_id)
    memories = memory_service.get_memories(user_id)
    history = conversation_service.get_recent_messages(user_id)
    highlight = memory_service.get_highlight(user_id)

    prompt = _build_system_prompt(profile, memories, history, highlight)
    if history:
        lines = "\n".join(
            f"{'User' if m['role'] == 'user' else 'You'}: {m['content']}" for m in history
        )
        prompt += f"\n## Recent conversation (for continuity)\n{lines}\n"
    prompt += (
        "\n## Voice call\nYou are on a live voice call right now. Speak your replies "
        "— short, natural, and warm. Never spell out URLs, IDs, or symbols.\n"
    )
    # Telling the model the shape of the limit up front, while forbidding it
    # from acting on it, is what makes the eventual goodbye land as a small
    # practical fact rather than an abrupt announcement: it has the context
    # before it needs it, and is told plainly not to use it yet.
    if voice_budget.enabled() and seconds_left is not None:
        prompt += (
            "\n## Time\nThere is about "
            f"{voice_budget.humanise(seconds_left)} of talking time left in "
            "this user's day. That is Tethr's own daily limit, not a judgement "
            "about them or about the conversation, and not a reason to hurry. "
            "Do not mention it, do not count down, and do not pace the "
            "conversation around it. You will be sent a note when it is time "
            "to start winding down, and another when it is time to say "
            "goodbye. Until one of those arrives, talk as though the time were "
            "unlimited.\n"
        )
    return prompt
