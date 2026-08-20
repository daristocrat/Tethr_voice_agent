from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException
from pydantic import BaseModel

import rate_limit
from auth import current_user_id
from services import (
    conversation_service,
    realtime_service,
    reflection_service,
    tethr_agent,
    voice_budget,
)

router = APIRouter()


# None of these carry a user_id — identity comes from the access token.
class VoiceSessionRequest(BaseModel):
    voice: str | None = None  # "female" | "male" | a specific Realtime voice name


class ToolCallRequest(BaseModel):
    name: str
    arguments: dict


class TranscriptRequest(BaseModel):
    role: str
    content: str


@router.post("/voice/session")
def create_voice_session(
    request: VoiceSessionRequest, user_id: str = Depends(current_user_id)
) -> dict:
    """Mints a short-lived OpenAI Realtime token. Authentication matters here
    beyond privacy: this spends money on our API key, so an open endpoint is an
    open tab."""
    rate_limit.voice_session(user_id)

    # The daily allowance is enforced here rather than in the browser, because
    # this is the only point a client cannot skip: no token, no call. The
    # in-call wind-down is a courtesy on top of this, not the mechanism.
    left = voice_budget.remaining(user_id)
    if voice_budget.enabled() and left < voice_budget.MIN_SESSION_SECONDS:
        raise HTTPException(
            429,
            "That's all the talking time for today. We'll pick this up tomorrow.",
            headers={"Retry-After": str(voice_budget.seconds_until_reset())},
        )

    try:
        instructions = tethr_agent.build_voice_instructions(user_id, seconds_left=left)
        session = realtime_service.create_ephemeral_session(instructions, voice=request.voice)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc

    # Only start the clock once there is a session to time. Doing it before the
    # call above would charge the user for our own failures.
    voice_budget.start(user_id)
    return {**session, "budget": voice_budget.state(user_id, left)}


@router.post("/voice/heartbeat")
def voice_heartbeat(user_id: str = Depends(current_user_id)) -> dict:
    """Called on a timer while a call is live. The server measures the interval
    on its own clock and hands back what's left, so the browser's countdown is
    a display of this number rather than an authority on it."""
    return {"budget": voice_budget.state(user_id, voice_budget.beat(user_id))}


@router.post("/voice/tool")
def execute_tool(request: ToolCallRequest, user_id: str = Depends(current_user_id)) -> dict:
    handlers = tethr_agent.get_tool_handlers(user_id)
    handler = handlers.get(request.name)
    if handler is None:
        raise HTTPException(status_code=400, detail=f"Unknown tool: {request.name}")
    try:
        handler(request.arguments)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    return {"ok": True}


@router.post("/voice/transcript")
def save_transcript(
    request: TranscriptRequest,
    background_tasks: BackgroundTasks,
    user_id: str = Depends(current_user_id),
) -> dict:
    """Called once per spoken turn, for both sides of the call. The Realtime
    model talks to OpenAI directly over WebRTC, so this is the only point at
    which a voice conversation reaches the database."""
    if request.role not in ("user", "assistant"):
        raise HTTPException(status_code=400, detail="role must be user or assistant")
    try:
        conversation_service.save_message(user_id, request.role, request.content, type="voice")
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    # Keeps memory current during long calls instead of only at hang-up, which
    # matters because a dropped connection never reaches the end endpoint.
    background_tasks.add_task(reflection_service.reflect_in_background, user_id)
    return {"ok": True}


@router.post("/voice/session/end")
def end_voice_session(
    background_tasks: BackgroundTasks, user_id: str = Depends(current_user_id)
) -> dict:
    """Call this when the user hangs up. Forces a reflection pass regardless of
    the message threshold, so a short call still leaves a usable highlight
    behind for the next conversation."""
    # Bank the final partial interval before the map entry goes away, or every
    # call would be free for its last few seconds.
    left = voice_budget.finish(user_id)
    background_tasks.add_task(reflection_service.reflect_in_background, user_id, True)
    return {"ok": True, "budget": voice_budget.state(user_id, left)}
