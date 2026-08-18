import os

import httpx

# The model that actually holds a spoken conversation. OPENAI_MODEL plays no
# part in a voice call, so this is the one to raise for better voice quality.
REALTIME_MODEL = os.environ.get("OPENAI_REALTIME_MODEL", "gpt-realtime-2.1")

# Realtime API voices, grouped by how they read. "female"/"male" pick the
# newest, most natural voice of each; a specific voice name is passed through.
VOICE_PRESETS = {"female": "marin", "male": "cedar"}
KNOWN_VOICES = {
    "alloy", "ash", "ballad", "cedar", "coral", "echo",
    "marin", "sage", "shimmer", "verse",
}
DEFAULT_VOICE = os.environ.get("OPENAI_REALTIME_VOICE", VOICE_PRESETS["female"])


def resolve_voice(requested: str | None) -> str:
    if not requested:
        return DEFAULT_VOICE
    requested = requested.lower().strip()
    if requested in VOICE_PRESETS:
        return VOICE_PRESETS[requested]
    if requested in KNOWN_VOICES:
        return requested
    return DEFAULT_VOICE

# Same three tools as openai_service.TOOLS, but in the Realtime API's flat
# tool format (no nested "function" object).
REALTIME_TOOLS = [
    {
        "type": "function",
        "name": "update_profile",
        "description": (
            "Update or add fields on the user's profile when they share durable "
            "facts about themselves (e.g. name, age, skin type, location)."
        ),
        "parameters": {
            "type": "object",
            "properties": {
                "fields": {
                    "type": "object",
                    "description": 'Key-value pairs to merge into the profile, e.g. {"age": 23}',
                }
            },
            "required": ["fields"],
        },
    },
    {
        "type": "function",
        "name": "save_memory",
        "description": (
            "Save a short standalone memory when the user expresses a lasting "
            "preference, opinion, or fact worth recalling in future conversations."
        ),
        "parameters": {
            "type": "object",
            "properties": {
                "content": {
                    "type": "string",
                    "description": (
                        "One sentence describing the memory, written in third "
                        "person, e.g. 'User prefers fragrance-free products.'"
                    ),
                }
            },
            "required": ["content"],
        },
    },
    {
        "type": "function",
        "name": "delete_memory",
        "description": (
            "Delete a saved memory by its id — when the user asks you to forget "
            "something, or when a memory has become outdated/superseded by newer "
            "information. Each memory's id is shown in brackets in the memory list."
        ),
        "parameters": {
            "type": "object",
            "properties": {
                "memory_id": {
                    "type": "string",
                    "description": "The id of the memory to delete, exactly as shown in the memory list.",
                }
            },
            "required": ["memory_id"],
        },
    },
]


def create_ephemeral_session(instructions: str, voice: str | None = None) -> dict:
    """Mints a short-lived Realtime session token the browser can use to
    connect to OpenAI directly over WebRTC. Returns {client_secret, model, voice}."""
    resolved_voice = resolve_voice(voice)
    response = httpx.post(
        "https://api.openai.com/v1/realtime/client_secrets",
        headers={
            "Authorization": f"Bearer {os.environ['OPENAI_API_KEY']}",
            "Content-Type": "application/json",
        },
        json={
            "expires_after": {"anchor": "created_at", "seconds": 600},
            "session": {
                "type": "realtime",
                "model": REALTIME_MODEL,
                "instructions": instructions,
                "audio": {
                    "input": {
                        "transcription": {"model": "gpt-4o-mini-transcribe"},
                    },
                    "output": {"voice": resolved_voice},
                },
                "tools": REALTIME_TOOLS,
            },
        },
        timeout=30,
    )
    response.raise_for_status()
    data = response.json()
    return {"client_secret": data["value"], "model": REALTIME_MODEL, "voice": resolved_voice}
