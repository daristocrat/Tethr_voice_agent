from database.supabase_client import get_client


def get_memories(user_id: str) -> list[dict]:
    res = (
        get_client()
        .table("memories")
        .select("id, content")
        .eq("user_id", user_id)
        .order("created_at")
        .execute()
    )
    return res.data or []


def add_memory(user_id: str, content: str, source: str = "agent") -> None:
    (
        get_client()
        .table("memories")
        .insert({"user_id": user_id, "content": content, "source": source})
        .execute()
    )


def delete_memory(user_id: str, memory_id: str) -> None:
    (
        get_client()
        .table("memories")
        .delete()
        .eq("user_id", user_id)
        .eq("id", memory_id)
        .execute()
    )


def get_highlight(user_id: str) -> dict | None:
    """The rolling digest of who this user is and where the last conversation
    stopped. None until the first reflection pass has run."""
    res = (
        get_client()
        .table("memory_highlights")
        .select("highlight, open_threads, last_topic, messages_covered, source, updated_at")
        .eq("user_id", user_id)
        .maybe_single()
        .execute()
    )
    if res and res.data:
        return res.data
    return None


def save_highlight(
    user_id: str,
    highlight: str,
    open_threads: list[str],
    last_topic: str | None,
    messages_covered: int,
    source: str = "chat",
) -> None:
    """Replaces the digest wholesale — there's only ever one per user."""
    (
        get_client()
        .table("memory_highlights")
        .upsert(
            {
                "user_id": user_id,
                "highlight": highlight,
                "open_threads": open_threads,
                "last_topic": last_topic,
                "messages_covered": messages_covered,
                "source": source,
            },
            on_conflict="user_id",
        )
        .execute()
    )
