"""Turns raw conversation into memory.

Both entry points — chat and voice — append every turn to `conversations`, but
a transcript isn't memory. This module reads recent turns and produces the two
things the next conversation actually needs:

  * a highlight: the rolling digest of who this person is and where the last
    conversation stopped, rewritten in place each time
  * new memories: durable standalone facts the transcript revealed

It runs on a threshold rather than every turn (a model call per turn would be
wasteful and would mostly re-summarise the same thing), and it runs off the
request path so it never shows up as latency in the conversation.
"""

import logging
import os

from services import conversation_service, memory_service, openai_service

logger = logging.getLogger(__name__)

# New messages that must accumulate before the digest is regenerated. Low
# enough that an abandoned session loses little, high enough not to reflect on
# every turn. A voice session ending forces a pass regardless.
REFLECTION_EVERY = int(os.environ.get("TETHR_REFLECTION_EVERY", "6"))
REFLECTION_MODEL = os.environ.get("OPENAI_REFLECTION_MODEL", openai_service.MODEL)

# How much transcript the pass reads. Wider than the 20 messages the agent sees
# per turn, since this is where longer arcs get noticed.
TRANSCRIPT_LIMIT = 40

_INSTRUCTIONS = """You maintain the long-term memory of a warm, conversational AI \
companion called Amber.

You'll be given Amber's current memory of one user and a transcript of their most \
recent conversation. Rewrite that memory so the next conversation can pick up \
naturally, as a friend would.

highlight — 3 to 6 sentences, third person, written for Amber to read. Who this \
person is, what they're dealing with right now, how they like to be talked to, and \
where the last conversation stopped. Carry forward whatever from the previous \
highlight still holds, and drop what the transcript has overtaken. This is the \
connective tissue between the stored facts, not a restatement of them.

open_threads — anything genuinely left hanging that would be natural to follow up \
on: a product they said they'd try, an event coming up, a decision they were \
weighing. Phrase each so Amber can ask about it directly. Empty array if nothing \
is actually open — don't invent threads.

last_topic — a few words naming what they were talking about most recently. Empty \
string if the conversation is too thin to say.

new_memories — durable, standalone facts this transcript revealed that aren't \
already stored: lasting preferences, constraints, allergies, plans, relationships, \
things they've tried. One sentence each, third person, like "User prefers \
fragrance-free products." Skip anything transient ("user is tired today"). Skip \
anything already stored, even if the wording differs. Empty array if nothing is new."""

_SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": ["highlight", "open_threads", "last_topic", "new_memories"],
    "properties": {
        "highlight": {"type": "string"},
        "open_threads": {"type": "array", "items": {"type": "string"}},
        "last_topic": {"type": "string"},
        "new_memories": {"type": "array", "items": {"type": "string"}},
    },
}


def _medium(history: list[dict]) -> str:
    kinds = {m.get("type") or "chat" for m in history}
    return kinds.pop() if len(kinds) == 1 else "mixed"


def _build_input(existing: dict | None, memories: list[dict], history: list[dict]) -> str:
    current = (existing or {}).get("highlight") or "(nothing yet — this is the first pass)"
    threads = (existing or {}).get("open_threads") or []
    thread_lines = "\n".join(f"- {t}" for t in threads) or "(none)"
    memory_lines = "\n".join(f"- {m['content']}" for m in memories) or "(none yet)"
    # Marking the medium matters: a voice transcript is speech-to-text, so odd
    # wording is likely mishearing rather than something the user really said.
    transcript = "\n".join(
        f"{'User' if m['role'] == 'user' else 'Amber'}: {m['content']}" for m in history
    )
    return (
        f"## Current highlight\n{current}\n\n"
        f"## Current open threads\n{thread_lines}\n\n"
        f"## Facts already stored\n{memory_lines}\n\n"
        f"## Recent conversation ({_medium(history)})\n{transcript}\n"
    )


def is_due(user_id: str) -> bool:
    total = conversation_service.count_messages(user_id)
    covered = (memory_service.get_highlight(user_id) or {}).get("messages_covered", 0)
    return total - covered >= REFLECTION_EVERY


def reflect(user_id: str, force: bool = False) -> dict | None:
    """Regenerate the highlight and store any new facts. Returns None when
    there's nothing to do — no conversation yet, too few new messages, or the
    model declined to produce a digest. Raises on API or database failure.
    """
    history = conversation_service.get_recent_messages(user_id, limit=TRANSCRIPT_LIMIT)
    if not history:
        return None

    total = conversation_service.count_messages(user_id)
    existing = memory_service.get_highlight(user_id)
    covered = (existing or {}).get("messages_covered") or 0
    if not force and total - covered < REFLECTION_EVERY:
        return None

    memories = memory_service.get_memories(user_id)
    result = openai_service.complete_json(
        messages=[
            {"role": "system", "content": _INSTRUCTIONS},
            {"role": "user", "content": _build_input(existing, memories, history)},
        ],
        schema=_SCHEMA,
        name="memory_reflection",
        model=REFLECTION_MODEL,
    )

    highlight = (result.get("highlight") or "").strip()
    if not highlight:
        # Nothing worth writing. Leave messages_covered alone so the next turn
        # tries again rather than silently skipping this stretch of talk.
        return None

    # The model is told to skip facts already stored, but it can't be relied on
    # for exact-duplicate suppression across paraphrases of its own earlier output.
    known = {m["content"].strip().lower() for m in memories}
    added: list[str] = []
    for content in result.get("new_memories") or []:
        content = content.strip()
        if not content or content.lower() in known:
            continue
        memory_service.add_memory(user_id, content, source="reflection")
        known.add(content.lower())
        added.append(content)

    open_threads = [t.strip() for t in (result.get("open_threads") or []) if t.strip()]
    last_topic = (result.get("last_topic") or "").strip() or None

    memory_service.save_highlight(
        user_id,
        highlight=highlight,
        open_threads=open_threads,
        last_topic=last_topic,
        messages_covered=total,
        source=_medium(history),
    )

    logger.info(
        "Reflected for %s: %d messages covered, %d new memories", user_id, total, len(added)
    )
    return {
        "highlight": highlight,
        "open_threads": open_threads,
        "last_topic": last_topic,
        "new_memories": added,
    }


def reflect_in_background(user_id: str, force: bool = False) -> None:
    """Fire-and-forget wrapper for FastAPI background tasks. Memory upkeep must
    never surface as a failed request, so failures are logged, not raised — the
    threshold check means the next turn will simply try again."""
    try:
        reflect(user_id, force=force)
    except Exception:
        logger.exception("Reflection failed for %s", user_id)
