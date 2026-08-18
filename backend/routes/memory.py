from fastapi import APIRouter, Depends, HTTPException

import rate_limit
from auth import current_user_id
from services import memory_service, reflection_service

router = APIRouter()


@router.get("/memory")
def get_memory(user_id: str = Depends(current_user_id)) -> dict:
    """Own memory only. This is the most sensitive read in the API — the
    highlight is a distilled portrait of the user — so it was also the worst
    thing to have had as a guessable path parameter."""
    try:
        return {
            "memories": memory_service.get_memories(user_id),
            "highlight": memory_service.get_highlight(user_id),
        }
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc


@router.post("/memory/reflect")
def reflect_now(user_id: str = Depends(current_user_id)) -> dict:
    """Run a reflection pass immediately instead of waiting for the message
    threshold. Synchronous, unlike the automatic passes, so the caller sees what
    was written — which is what makes this useful for checking the feature."""
    rate_limit.reflect(user_id)
    try:
        result = reflection_service.reflect(user_id, force=True)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    if result is None:
        return {"reflected": False, "reason": "no conversation on record yet"}
    return {"reflected": True, **result}
