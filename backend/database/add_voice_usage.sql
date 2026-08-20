-- Adds the daily voice talk-time budget to a database that already has the
-- rest of the schema. This is section 13 of schema.sql, lifted out so an
-- existing project can be brought up to date without re-running the whole
-- build. schema.sql remains the source of truth; if you are building from
-- nothing, run that instead and skip this file.
--
-- Safe to re-run: the table is `if not exists`, the function is `create or
-- replace`, and the policy is dropped before it is created.

-- ===========================================================================
-- 13  Voice talk-time budget
--
-- A daily allowance of spoken minutes per user. This lives in Postgres rather
-- than alongside the request ceilings in rate_limit.py, and the reason is not
-- tidiness: those counters are a dict in process memory, and the container
-- this runs in sleeps when idle. An in-memory "per day" counter therefore
-- resets several times a day, which is indistinguishable from having no daily
-- limit at all. A day is longer than a process, so the total has to outlive it.
--
-- Carries its own RLS below rather than joining section 12, because it was
-- added after that section was written and a self-contained block is easier to
-- read than one spread across two places.
-- ===========================================================================

create table if not exists voice_usage (
  user_id uuid not null references profiles (id) on delete cascade,
  -- Which day this row counts. The server decides the date (see
  -- services/voice_budget.py) instead of using now()::date here, so the reset
  -- can happen at local midnight for the people using the app rather than at
  -- whatever hour UTC midnight lands on for them. "See you tomorrow" is a
  -- promise about a date, so it should turn over when their date does.
  usage_date date not null,
  seconds_used integer not null default 0 check (seconds_used >= 0),
  updated_at timestamptz not null default now(),
  primary key (user_id, usage_date)
);

-- Add seconds and return the new running total, in one statement. Atomic
-- matters here: two browser tabs heartbeating at once would lose one of the
-- increments under a read-modify-write from the application side.
create or replace function voice_usage_add(
  p_user_id uuid,
  p_date date,
  p_seconds integer
)
returns integer
language sql
as $$
  insert into voice_usage (user_id, usage_date, seconds_used)
  values (p_user_id, p_date, greatest(coalesce(p_seconds, 0), 0))
  on conflict (user_id, usage_date) do update
    set seconds_used = voice_usage.seconds_used + greatest(coalesce(excluded.seconds_used, 0), 0),
        updated_at = now()
  returning seconds_used;
$$;

-- Nothing deletes old rows: they are one small row per user per day they
-- spoke, and keeping them means "how much has this person been using voice"
-- stays answerable. The index is so that a sweep by date, whether a manual
-- cleanup or a question about one day across all users, does not scan.
create index if not exists voice_usage_date_idx on voice_usage (usage_date);

alter table voice_usage enable row level security;

-- Written only by the service role. A client that could write its own usage
-- row could grant itself unlimited minutes, so this is select-only even for
-- the owner.
drop policy if exists "Users read their own voice usage" on voice_usage;
create policy "Users read their own voice usage" on voice_usage
  for select using (auth.uid() = user_id);
