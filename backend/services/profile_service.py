from database.supabase_client import get_client


def get_profile(user_id: str) -> dict:
    res = (
        get_client()
        .table("profiles")
        .select("data")
        .eq("id", user_id)
        .maybe_single()
        .execute()
    )
    if res and res.data:
        return res.data.get("data") or {}
    get_client().table("profiles").insert({"id": user_id, "data": {}}).execute()
    return {}


def update_profile(user_id: str, fields: dict) -> None:
    profile = get_profile(user_id)
    profile.update(fields)
    get_client().table("profiles").update({"data": profile}).eq("id", user_id).execute()
