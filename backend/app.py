from dotenv import load_dotenv

load_dotenv()

import os
from pathlib import Path

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse

from routes import chat, memory, voice

app = FastAPI(title="Tethr Agent")

_STATIC = Path(__file__).parent / "static"

# A same-origin deploy — FastAPI serving the web app itself — needs no CORS at
# all. This exists for local Flutter development, which runs on its own port,
# and for a split deploy: set TETHR_ALLOWED_ORIGINS to the real app origin(s),
# comma separated, and the permissive localhost fallback switches off.
_origins = [o.strip() for o in os.environ.get("TETHR_ALLOWED_ORIGINS", "").split(",") if o.strip()]
app.add_middleware(
    CORSMiddleware,
    allow_origins=_origins,
    allow_origin_regex=None if _origins else r"http://(localhost|127\.0\.0\.1)(:\d+)?",
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(chat.router)
app.include_router(voice.router)
app.include_router(memory.router)


@app.get("/health")
def health() -> dict:
    """Unauthenticated on purpose — hosting platforms poll this to decide
    whether the container is live."""
    return {"status": "ok"}


@app.get("/config")
def config() -> dict:
    """Bootstrap for the browser client: which Supabase project to sign in
    against. The anon key is public by design — on its own it grants only what
    RLS allows — so serving it here beats hardcoding it into the page. The
    service key is never exposed.
    """
    return {
        "supabase_url": os.environ.get("SUPABASE_URL", ""),
        "supabase_anon_key": os.environ.get("SUPABASE_ANON_KEY", ""),
    }


@app.get("/")
def index() -> FileResponse:
    return FileResponse(_STATIC / "index.html")


# Kept so existing bookmarks and the earlier docs still work.
@app.get("/test")
def test_page() -> FileResponse:
    return FileResponse(_STATIC / "index.html")
