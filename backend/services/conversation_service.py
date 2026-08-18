from database.supabase_client import get_client

HISTORY_LIMIT = 20


def get_recent_messages(user_id: str, limit: int = HISTORY_LIMIT) -> list[dict]:
    res = (
        get_client()
        .table("conversations")
        .select("role, content, type, created_at")
        .eq("user_id", user_id)
        .order("created_at", desc=True)
        .limit(limit)
        .execute()
    )
    return list(reversed(res.data or []))


def count_messages(user_id: str) -> int:
    """Total messages on record. Compared against the highlight's
    messages_covered to decide when a reflection pass is due."""
    res = (
        get_client()
        .table("conversations")
        .select("id", count="exact")
        .eq("user_id", user_id)
        .limit(1)
        .execute()
    )
    return res.count or 0


def save_message(user_id: str, role: str, content: str, type: str = "chat") -> None:
    (
        get_client()
        .table("conversations")
        .insert({"user_id": user_id, "role": role, "content": content, "type": type})
        .execute()
    )
