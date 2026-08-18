from pydantic import BaseModel


class ChatRequest(BaseModel):
    # No user_id: identity comes from the verified access token, never from the
    # request body. See auth.current_user_id.
    message: str


class ChatResponse(BaseModel):
    reply: str
