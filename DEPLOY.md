# Deploying Tethr

One container serves both the API and the web client, so there's a single URL
and no CORS to configure.

## Before you deploy

**1. Get the Supabase anon key.** This is the one value nobody can generate for
you. Supabase dashboard → Settings → API Keys → `anon` / `public`. Add it as
`SUPABASE_ANON_KEY`. Without it the page loads and says the server is missing
it — the browser needs it to sign in.

The anon key is *meant* to be public; it only permits what RLS allows. The
service key is the opposite: it bypasses RLS entirely, so it stays server-side
and is never sent to a browser. `GET /config` deliberately serves only the
former, and there's a test asserting the latter never leaks.

**2. Decide how people get accounts.** Signup is email + password via Supabase
Auth. In the dashboard under Authentication → Providers → Email:

- **Confirm email ON** (Supabase default) — users must click a link before they
  can sign in. Safer, but you need SMTP configured or the mails don't arrive.
  Supabase's built-in sender is rate-limited and not for production.
- **Confirm email OFF** — signup signs you straight in. Fine for a small
  trusted group, and it means anyone with the URL can create an account.

If you'd rather not open signup at all, leave confirmation on and create users
yourself in the dashboard under Authentication → Users.

**3. Run the schema.** `backend/database/schema.sql` in the SQL editor, if you
haven't already on this project. If the project was built before the daily
voice allowance existed, `backend/database/add_voice_usage.sql` adds just that
part rather than making you re-run the whole build. Skipping it does not fail
quietly: voice breaks on the first heartbeat with a missing-table error,
because the allowance is stored rather than counted in memory.

## Deploy

Any container host works. With Render as the example:

1. Push this repo to GitHub.
2. New → Blueprint → connect the repo. `render.yaml` describes the service, so
   the plan, health check and non-secret model names are already filled in and
   Render only prompts for the four secrets. (New → Web Service also works; it
   ignores `render.yaml` and you type every field yourself.)
3. Set environment variables:

   | Variable | Value |
   |---|---|
   | `OPENAI_API_KEY` | your key |
   | `SUPABASE_URL` | `https://<project>.supabase.co` |
   | `SUPABASE_SERVICE_KEY` | service role key |
   | `SUPABASE_ANON_KEY` | anon / public key |
   | `OPENAI_MODEL` | `gpt-5.5` |
   | `OPENAI_REALTIME_MODEL` | `gpt-realtime-2.1` |

   `PORT` is injected by the platform. Leave `TETHR_ALLOWED_ORIGINS` unset —
   same-origin needs no CORS.

4. Health check path: `/health`.

Locally, the same image:

```
docker build -t tethr .
docker run -p 8000:8000 --env-file .env tethr
```

## The free tier is fine for testing

`render.yaml` pins `plan: free`. Free instances sleep after 15 minutes idle and
take roughly a minute to wake, so the first request after a quiet spell is slow
and every one after it is normal.

That is tolerable here specifically because the spoken conversation runs from
the browser to OpenAI over WebRTC. This container mints the session token and
stores transcripts; it is never in the audio path, so a cold start delays the
*start* of a call and nothing during it. Free instances also get 512 MB of RAM,
which is ample for one uvicorn worker.

What you give up: the instance sleeps, there is no persistent disk, and build
minutes are capped. Switch `plan` to `starter` when the wake-up delay stops
being acceptable — it is a one-line change and a redeploy.

## Verify the deploy

```
curl https://<your-url>/health              # {"status":"ok"}
curl https://<your-url>/config              # supabase_url + anon key, no service key
curl -i https://<your-url>/conversation     # must be 401
```

That last one is the important one. A `200` means identity is not being
enforced and you should take the URL down.

Then open the URL, create an account, and talk. `backend/test_auth.py` runs the
full check against real Supabase users — worth running once after any change to
`auth.py`:

```
cd backend && python test_auth.py
```

## HTTPS is required for voice

Browsers only grant microphone access on a secure origin. `localhost` counts as
one; a bare IP or plain-HTTP host does not. Render, Fly and Railway all
terminate TLS for you, so this is automatic — but if you self-host, voice will
silently fail without a certificate.

## What this deployment does *not* do

- **Rate limits are per instance.** `rate_limit.py` keeps its window in process
  memory, so two replicas allow two users' worth of spend. The `Dockerfile`
  pins `--workers 1` for the same reason. Move the counters to Redis before
  scaling out. The daily voice allowance is the one exception: it lives in
  Postgres, so it survives both a restart and a second replica. That is not
  tidiness — a free instance sleeps when idle, and an in-memory daily counter
  would reset several times a day, which is the same as having no daily limit.
- **No spend cap on the OpenAI account itself.** The per-user limits bound one
  account's usage, not your total bill. Set a hard monthly limit in the OpenAI
  dashboard under Billing → Limits. Do this before sharing the URL.
- **The Flutter app is not deployed.** `frontend/` is a separate client whose
  voice screen is still a UI mockup and which has no login yet. The deployed
  web client is `backend/static/index.html`, which does have both.
- **No email deliverability.** See the signup note above.
- **No log aggregation, error tracking, or backups.** Supabase takes its own
  database backups on paid plans; check what your tier includes.
