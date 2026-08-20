# Tethr Agent

A standalone AI agent service — text chat today, voice and other clients later.
Any app (Tethr or otherwise) talks to it over HTTP; it owns its own Supabase
tables for profile, memory, and conversation state.

```
Flutter / any client
        │
        ▼
   Tethr Agent (FastAPI)
        │
        ▼
     Supabase
```

## V1 scope

- Text chat (`POST /chat`)
- Automatic conversation storage
- Automatic profile updates (structured facts: name, age, location, ...)
- Automatic memory create/delete (preferences, opinions, "forget that")
- Memory + profile + recent history loaded before every response

Voice, recommendations, and product features are explicitly out of scope
for V1.

## Setup

1. Create a Supabase project, then paste [`backend/database/schema.sql`](backend/database/schema.sql)
   into its SQL editor and run it. That one file builds the whole database:
   profiles and identifiers, the onboarding questionnaire, the skin / hair /
   fashion profile buckets, cluster codes, and conversation + memory. It's
   safe to re-run — read the header note first if you built the database from
   an earlier version of this file.
2. Copy `.env.example` to `.env` and fill in `OPENAI_API_KEY`,
   `SUPABASE_URL`, and `SUPABASE_SERVICE_KEY` (the service role key — the
   backend bypasses RLS by design).

   Two separate models matter here: `OPENAI_MODEL` runs the text chat loop, and
   `OPENAI_REALTIME_MODEL` holds the spoken conversation. Raising the first has
   no effect on voice. Before changing `OPENAI_MODEL`, check the constraint
   noted in [`openai_service.py`](backend/services/openai_service.py) — the
   chat loop needs function tools and `json_schema` on the same endpoint, which
   not every newer model supports.
3. Install dependencies:

   ```
   pip install -r requirements.txt
   ```

4. Run the API from `backend/`:

   ```
   cd backend
   uvicorn app:app --reload
   ```

5. Check it's alive:

   ```
   curl http://localhost:8000/health
   ```

## API

Every endpoint below requires `Authorization: Bearer <supabase access token>`
and acts on **that** user. There is no `user_id` parameter anywhere — see
[Auth](#auth).

- `POST /chat` — `{ "message": "..." }` → `{ "reply": "..." }`.
  Internally: loads profile + memories + memory highlight + recent history,
  lets the model call `update_profile` / `save_memory` / `delete_memory` as
  needed, saves both sides of the exchange, returns the reply.
- `GET /conversation?limit=50` — recent messages, chat and voice interleaved.
- `POST /voice/session` — mints an ephemeral Realtime token for WebRTC, and
  refuses if the caller has already spent today's talking time. Returns a
  `budget` block the client runs its countdown from.
- `POST /voice/heartbeat` — called on a timer while a call is live. Accrues
  the elapsed interval against the caller's daily allowance on the server's
  clock and returns what is left. See [Voice talk-time](#voice-talk-time).
- `POST /voice/transcript` — one spoken turn. The Realtime model streams
  straight to OpenAI, so this is the only point at which a voice conversation
  reaches the database. A voice client that doesn't call this records nothing.
- `POST /voice/session/end` — call on hang-up; forces a memory refresh.
- `GET /memory` — stored facts plus the current highlight.
- `POST /memory/reflect` — force a reflection pass and return what it wrote.
  Synchronous, for checking the memory pipeline by hand.

Unauthenticated: `GET /health` (platform probes) and `GET /config` (which
Supabase project the browser should sign in against — anon key only, never the
service key).

## Auth

Identity comes from a verified Supabase access token, never from the request.
[`auth.py`](backend/auth.py) checks the JWT signature locally against the
project's JWKS. Two things worth knowing about why it's done that way:

- `supabase.auth.get_user()` falls back to whatever session the client object
  holds, so an **empty token returns the last-signed-in user**. Verifying the
  signature ourselves has no such fallback.
- The algorithm allowlist is asymmetric-only (`ES256`, `RS256`). Including
  `HS256` alongside them is how algorithm-confusion forgeries get in.

[`backend/test_auth.py`](backend/test_auth.py) creates two throwaway Supabase
users and asserts the whole property: every endpoint 401s unauthenticated,
forged and malformed tokens are refused, one user cannot see another's memory,
and a stray `user_id` in the body is ignored. Run it after touching `auth.py`.

Money is bounded separately — see [`rate_limit.py`](backend/rate_limit.py).
Auth stops strangers; rate limits stop one signed-in account running up the
OpenAI bill. Per instance only; the caveat is documented there and in
[DEPLOY.md](DEPLOY.md). The daily voice allowance is the deliberate
exception — it lives in Postgres, for the reason in
[Voice talk-time](#voice-talk-time).

`GET /profile` and manual memory add/delete endpoints are natural next
additions (the services already exist) but weren't added until there's a real
client asking for them.

## Voice talk-time

Each user gets a daily allowance of spoken minutes, five by default, and a call
ends by being *ended* rather than cut off. With a minute left the agent is sent
a note telling it to stop opening new topics; at zero it is told to say goodbye
in its own words, and the connection closes once it has. The words are the
model's, so the ending sounds like the rest of the conversation instead of like
a system message.

Three things about where the pieces live, each of which is the answer to a way
of getting this wrong:

- **The total is in Postgres, not in `rate_limit.py`.** Those counters are a
  dict in process memory, which is right for "60 messages an hour" and wrong
  for anything measured in days: the process restarts, and on a host that
  sleeps when idle an in-memory daily counter resets several times a day. A day
  outlives a process, so the total has to outlive it too.
- **The server owns the clock.** Audio goes browser-to-OpenAI over WebRTC, so
  nothing here can watch a call happen. The browser heartbeats, and the server
  accrues each interval against its *own* clock — so the number the client
  believes never becomes the number that gets charged. A single beat is capped,
  which means a backgrounded tab whose timers the browser throttled is
  under-charged rather than billed for the whole gap.
- **The gate is the token, not the timer.** `POST /voice/session` checks the
  stored total before minting anything, so the wind-down is a courtesy layered
  on enforcement rather than being the enforcement. The honest limitation: a
  modified client can overstay one call by not sending heartbeats. It cannot
  start another one. That trade-off, and why closing it properly costs every
  call the latency WebRTC exists to avoid, is recorded at the bottom of
  [`voice_budget.py`](backend/services/voice_budget.py).

Tunable through `TETHR_VOICE_SECONDS_PER_DAY` and its neighbours in
`.env.example`; `0` turns the feature off entirely, client timer included.
`TETHR_BUDGET_UTC_OFFSET_MINUTES` decides which midnight counts as tomorrow —
worth setting, since "see you tomorrow" is a promise about a date.

[`backend/test_voice_budget.py`](backend/test_voice_budget.py) covers the
arithmetic offline and for free: the first beat with nothing to measure from, a
tab that was backgrounded for ten minutes, a process that restarted mid-call,
and the clamp that keeps the remainder off the wrong side of zero.

## Memory

Every turn of every conversation — chat and voice alike — is appended to
`conversations`. A transcript isn't memory, though, so a reflection pass
([`reflection_service.py`](backend/services/reflection_service.py)) turns it
into two things:

- **`memory_highlights`** — one row per user: a few sentences on who they are
  and where the last conversation stopped, plus the threads left hanging. This
  is injected into the system prompt as "Where you left off", and is what makes
  a new session continue the old one instead of starting cold.
- **`memories`** — discrete durable facts, one per row. Written both by the
  agent's `save_memory` tool mid-conversation and by the reflection pass, so
  the table fills up on its own rather than only when the model reaches for the
  tool.

The pass runs after every `TETHR_REFLECTION_EVERY` new messages (default 6),
and unconditionally when a voice call ends. It runs in a FastAPI background
task, so its model call never lands in the latency of a turn the user is
waiting on, and a failure is logged rather than surfaced — the threshold means
the next turn simply tries again.

## Layout

```
backend/
  app.py                 FastAPI app + router registration
  auth.py                Verifies the Supabase token, yields the user id
  rate_limit.py          Per-user ceilings on the endpoints that cost money
  test_auth.py           Asserts identity is enforced (run after auth changes)
  test_voice_budget.py   Daily talk-time arithmetic (offline, no cost)
  routes/                HTTP layer (chat.py, voice.py, memory.py)
  services/               Business logic
    tethr_agent.py         Orchestrates a single chat turn
    openai_service.py      OpenAI client + tool-calling loop
    profile_service.py
    memory_service.py      Facts + the rolling highlight
    reflection_service.py  Conversation -> memory, on a threshold
    conversation_service.py
    realtime_service.py    Ephemeral Realtime sessions for voice
    voice_budget.py        Daily spoken-minutes allowance + wind-down
  database/
    supabase_client.py
    schema.sql             Complete database build — run this one file
    add_voice_usage.sql    Section 13 alone, for an existing database
  models/                 Pydantic request/response + row models
  prompts/
    system_prompt.txt      Base agent instructions
frontend/                 (placeholder — Flutter app lives here later)
```
