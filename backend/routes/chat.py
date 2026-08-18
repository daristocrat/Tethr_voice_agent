from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException

import rate_limit
from auth import current_user_id
from models.chat import ChatRequest, ChatResponse
from services import conversation_service, reflection_service, tethr_agent

router = APIRouter()


@router.post("/chat", response_model=ChatResponse)
def chat(
    request: ChatRequest,
    background_tasks: BackgroundTasks,
    user_id: str = Depends(current_user_id),
) -> ChatResponse:
    rate_limit.chat_message(user_id)
    try:
        reply = tethr_agent.handle_chat_message(user_id, request.message)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    # Memory upkeep costs a model call, so it runs after the reply is on its way
    # rather than inside the turn the user is waiting on. It no-ops until enough
    # new messages have accumulated.
    background_tasks.add_task(reflection_service.reflect_in_background, user_id)
    return ChatResponse(reply=reply)


@router.get("/conversation")
def conversation(limit: int = 50, user_id: str = Depends(current_user_id)) -> dict:
    """Own history only. The user id used to be a path parameter, which meant
    anyone could read anyone's conversation by editing the URL."""
    limit = max(1, min(limit, 200))
    try:
        messages = conversation_service.get_recent_messages(user_id, limit=limit)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    return {"messages": messages}
