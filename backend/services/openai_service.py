import json
import os
from typing import Callable

from openai import OpenAI

# Must support function tools AND json_schema on /v1/chat/completions, which is
# what rules out the gpt-5.6 family here: those reject tools on this endpoint
# unless reasoning_effort is 'none', and turning reasoning off to get tools
# working defeats the point of picking them. Using one with reasoning intact
# means moving run_with_tools to /v1/responses.
MODEL = os.environ.get("OPENAI_MODEL", "gpt-5.5")
MAX_TOOL_ITERATIONS = 5

TOOLS = [
    {
        "type": "function",
        "function": {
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
    },
    {
        "type": "function",
        "function": {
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
    },
    {
        "type": "function",
        "function": {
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
    },
]

_client: OpenAI | None = None


def get_client() -> OpenAI:
    global _client
    if _client is None:
        _client = OpenAI(api_key=os.environ["OPENAI_API_KEY"])
    return _client


def complete_json(
    messages: list[dict],
    schema: dict,
    name: str,
    model: str | None = None,
) -> dict:
    """One completion whose reply is data rather than something a user reads.
    The schema is enforced by the API, so the result needs no defensive parsing
    beyond the json.loads."""
    response = get_client().chat.completions.create(
        model=model or MODEL,
        messages=messages,
        response_format={
            "type": "json_schema",
            "json_schema": {"name": name, "schema": schema, "strict": True},
        },
    )
    return json.loads(response.choices[0].message.content or "{}")


def run_with_tools(messages: list[dict], tool_handlers: dict[str, Callable[[dict], None]]) -> str:
    client = get_client()

    for _ in range(MAX_TOOL_ITERATIONS):
        response = client.chat.completions.create(
            model=MODEL,
            messages=messages,
            tools=TOOLS,
        )
        message = response.choices[0].message

        if not message.tool_calls:
            return message.content or ""

        messages.append(message.model_dump(exclude_none=True))

        for tool_call in message.tool_calls:
            handler = tool_handlers.get(tool_call.function.name)
            args = json.loads(tool_call.function.arguments or "{}")
            if handler:
                handler(args)
            messages.append(
                {
                    "role": "tool",
                    "tool_call_id": tool_call.id,
                    "content": "ok",
                }
            )

    return "Sorry, I had trouble finishing that thought."
