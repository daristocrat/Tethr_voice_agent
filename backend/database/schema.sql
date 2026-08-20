-- ===========================================================================
-- Tethr Agent — complete database build
--
-- Paste this whole file into the Supabase SQL editor and run it. It builds the
-- database from nothing, in dependency order, and is safe to re-run: every
-- table is `if not exists` and every seed upserts, so editing a label or
-- adding a parameter is just another run of this file.
--
-- This is the single source of truth. The earlier profile_parameters.sql and
-- onboarding.sql are folded in here and should not be run any more.
--
-- Upgrading an existing database is handled: `create table if not exists`
-- skips an existing table whole, constraints and all, so anything that isn't
-- brand new gets an explicit `add column if not exists` and a named,
-- re-created constraint alongside it. Run this file on an empty project or on
-- one built by the original V1 schema and either way you land in the same
-- place. The one thing it won't do is remove columns: if you ran the
-- standalone onboarding.sql, `profiles.primary_domain` and
-- `profiles.active_domains` are still there, now superseded by user_domains.
-- They're harmless, and dropping them is your call:
--   alter table profiles drop column if exists primary_domain, drop column if exists active_domains;
--
-- Build order
--   1  Shared helpers
--   2  Domains
--   3  Profiles + permanent identifier
--   4  Domain unlocks
--   5  Onboarding questions (reference) and answers
--   6  Profile buckets and parameters (reference)
--   7  Profile attributes + history
--   8  Cluster codes
--   9  Conversation + memory
--  10  Write helpers
--  11  Read views
--  12  Row level security
--  13  Voice talk-time budget
--
-- How the pieces fit together
--   profiles              one row per user. Q1-Q3 answers live here as real
--                         columns because the whole app reads them.
--   onboarding_answers    the raw response to each of the 10 questions, kept
--                         verbatim so codes can be re-derived later.
--   profile_attributes    the structured values those answers imply, plus
--                         everything Amber learns in conversation. One row per
--                         parameter, validated against a catalog.
--   cluster_codes         the derived shorthand (skin / hair / fashion /
--                         master) shown on the ID card.
--
-- So an answer flows: onboarding_answers -> profile_attributes -> cluster_codes.
-- record_onboarding_answer() walks that whole path in one call, for every hop
-- the spec defines precisely enough to automate. Where the spec leaves a
-- mapping open it stores the raw answer and stops, rather than guessing — the
-- comments at each of those points say which is which.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- Teardown. Uncomment and run ONLY when you want a genuinely clean slate —
-- it destroys all user data. Order matters: dependants first.
-- ---------------------------------------------------------------------------

-- drop view if exists onboarding_next_question, onboarding_progress, tethr_id_card,
--   user_overview, profile_missing_parameters, profile_completeness, profile_full,
--   profile_bucket_data cascade;
-- drop table if exists cluster_code_signals, cluster_codes, cluster_code_positions,
--   profile_attribute_history, profile_attributes, profile_parameters_catalog,
--   profile_buckets_catalog, onboarding_answers, onboarding_questions,
--   user_domains, memory_highlights, memories, conversations, profiles,
--   domains cascade;
-- drop function if exists record_onboarding_answer, set_profile_bucket,
--   set_profile_attribute, set_cluster_position, rebuild_cluster_code,
--   format_cluster_code, generate_tethr_identifier, assign_tethr_identifier,
--   validate_profile_attribute, record_profile_attribute_history,
--   tethr_age_band, set_updated_at cascade;

-- ===========================================================================
-- 1  Shared helpers
-- ===========================================================================

create or replace function set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Age band, used for skin cluster position 4 (photoaging) and as a signal for
-- the master code. Derived from Q2 rather than stored, so it never goes stale.
create or replace function tethr_age_band(p_birthday date)
returns text
language sql
stable
as $$
  select case
    when p_birthday is null then null
    when p_birthday > current_date - interval '20 years' then 'teens'
    when p_birthday > current_date - interval '30 years' then '20s'
    when p_birthday > current_date - interval '40 years' then '30s'
    when p_birthday > current_date - interval '50 years' then '40s'
    when p_birthday > current_date - interval '60 years' then '50s'
    else '60_plus'
  end;
$$;

-- ===========================================================================
-- 2  Domains
--
-- A table rather than a check constraint, so every domain reference in the
-- database is a real foreign key and a fourth domain is one insert.
-- ===========================================================================

create table if not exists domains (
  domain text primary key,
  label text not null,
  sort_order int not null
);

insert into domains (domain, label, sort_order) values
  ('skin', 'Skin & Beauty', 1),
  ('hair', 'Hair', 2),
  ('fashion', 'Fashion', 3)
on conflict (domain) do update
  set label = excluded.label, sort_order = excluded.sort_order;

-- ===========================================================================
-- 3  Profiles + permanent identifier
--
-- The root user record. Q1-Q4 land here as columns; Q5 lands in user_domains.
-- `data` stays for loose conversational facts (timezone, pronouns, one-off
-- notes) that don't belong to any bucket.
-- ===========================================================================

-- Columns are declared bare here and their constraints applied separately
-- below. That's deliberate: `create table if not exists` skips an existing
-- table whole, constraints included, so anything expressed inline would never
-- reach a database that already has a profiles table. One path, both cases.
create table if not exists profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  identifier text,                       -- 5 chars, permanent, never changes
  display_name text,                     -- Q1
  birthday date,                         -- Q2
  gender text,                           -- Q3
  gender_self_describe text,
  help_goals text[] not null default '{}',   -- Q4
  help_goals_other text,
  -- Location permission is requested right after Q5.
  location_permission text not null default 'not_asked',
  location_city text,
  location_country text,
  onboarding_completed_at timestamptz,
  -- Loose conversational facts that don't belong to any bucket.
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Bring an older profiles table up to date. The original V1 schema had only
-- id, data, created_at and updated_at, so on that database these add the rest;
-- on a fresh one they're all no-ops.
alter table profiles add column if not exists identifier text;
alter table profiles add column if not exists display_name text;
alter table profiles add column if not exists birthday date;
alter table profiles add column if not exists gender text;
alter table profiles add column if not exists gender_self_describe text;
alter table profiles add column if not exists help_goals text[] not null default '{}';
alter table profiles add column if not exists help_goals_other text;
alter table profiles add column if not exists location_permission text not null default 'not_asked';
alter table profiles add column if not exists location_city text;
alter table profiles add column if not exists location_country text;
alter table profiles add column if not exists onboarding_completed_at timestamptz;
alter table profiles add column if not exists data jsonb not null default '{}'::jsonb;
alter table profiles add column if not exists created_at timestamptz not null default now();
alter table profiles add column if not exists updated_at timestamptz not null default now();

-- Every constraint is named and re-created, so editing one is just a re-run.
alter table profiles drop constraint if exists profiles_gender_check;
alter table profiles add constraint profiles_gender_check
  check (gender is null or gender in
    ('woman', 'man', 'non_binary', 'self_describe', 'prefer_not_to_say'));

alter table profiles drop constraint if exists profiles_self_describe_check;
alter table profiles add constraint profiles_self_describe_check
  check (gender_self_describe is null or gender = 'self_describe');

alter table profiles drop constraint if exists profiles_help_goals_check;
alter table profiles add constraint profiles_help_goals_check
  check (help_goals <@ array[
    'better_purchases', 'brand_discovery', 'quick_answers',
    'what_suits_me', 'sounding_board', 'other'
  ]::text[]);

alter table profiles drop constraint if exists profiles_location_permission_check;
alter table profiles add constraint profiles_location_permission_check
  check (location_permission in ('not_asked', 'granted', 'denied'));

-- The 18+ gate is deliberately NOT a check constraint: current_date isn't
-- immutable, so Postgres rejects it. Enforce it at the API boundary.

-- 32-char set: A-Z without I and O, 2-9 without 0 and 1. 32^5 = 33.5m codes,
-- so the retry loop effectively never spins.
create or replace function generate_tethr_identifier()
returns text
language plpgsql
as $$
declare
  charset text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  candidate text;
  i int;
begin
  loop
    candidate := '';
    for i in 1..5 loop
      candidate := candidate || substr(charset, 1 + floor(random() * 32)::int, 1);
    end loop;
    exit when not exists (select 1 from profiles where identifier = candidate);
  end loop;
  return candidate;
end;
$$;

create or replace function assign_tethr_identifier()
returns trigger
language plpgsql
as $$
begin
  if new.identifier is null then
    new.identifier := generate_tethr_identifier();
  end if;
  return new;
end;
$$;

-- BEFORE INSERT, so the not-null constraint sees the generated value. This is
-- what lets the backend keep inserting bare {id, data} rows.
drop trigger if exists profiles_assign_identifier on profiles;
create trigger profiles_assign_identifier
  before insert on profiles
  for each row execute function assign_tethr_identifier();

-- Give an identifier to any row that predates the column. One UPDATE per row
-- rather than one across all of them: generate_tethr_identifier() checks for
-- collisions with a SELECT, and inside a single multi-row UPDATE every call
-- would read the same snapshot and not see its own siblings.
do $$
declare
  r record;
begin
  for r in select id from profiles where identifier is null loop
    update profiles set identifier = generate_tethr_identifier() where id = r.id;
  end loop;
end;
$$;

-- Only now that every row has a value can the column be constrained.
create unique index if not exists profiles_identifier_key on profiles (identifier);

alter table profiles drop constraint if exists profiles_identifier_format;
alter table profiles add constraint profiles_identifier_format
  check (identifier ~ '^[A-HJ-NP-Z2-9]{5}$');

alter table profiles alter column identifier set not null;

drop trigger if exists profiles_set_updated_at on profiles;
create trigger profiles_set_updated_at
  before update on profiles
  for each row execute function set_updated_at();

-- ===========================================================================
-- 4  Domain unlocks
--
-- Q5 picks the first domain; the other two unlock later from the profile. A
-- row per unlocked domain rather than an array on profiles, so unlock dates
-- are recorded and joins stay honest.
-- ===========================================================================

create table if not exists user_domains (
  user_id uuid not null references profiles (id) on delete cascade,
  domain text not null references domains (domain) on update cascade,
  is_primary boolean not null default false,
  unlocked_at timestamptz not null default now(),
  primary key (user_id, domain)
);

-- At most one primary domain per user.
create unique index if not exists user_domains_one_primary
  on user_domains (user_id) where is_primary;

-- ===========================================================================
-- 5  Onboarding questions and answers
--
-- The catalog is reference data: the 20 questions from the spec (5 general +
-- 5 per domain), with their options. Seeding them means the client renders
-- onboarding from the database instead of hardcoding copy.
--
-- locks_positions records which cluster-code positions an answer settles, so
-- changing an answer tells the backend exactly what to recompute.
-- ===========================================================================

create table if not exists onboarding_questions (
  question_code text primary key,        -- Q1-Q5, S1-S5, H1-H5, F1-F5
  domain text references domains (domain) on update cascade,  -- null = general
  sort_order int not null,
  prompt text not null,
  helper_text text,
  input_type text not null check (input_type in
    ('text', 'date', 'number', 'single_select', 'multi_select', 'compound', 'scan')),
  max_selections int,                    -- multi_select only; null = unlimited
  -- [{"value": ..., "label": ..., "code": ..., "free_text": true}]
  -- `code` is the cluster-code character the option locks. It is present only
  -- where the spec's letter set maps 1:1 onto the options — see the note above
  -- the skin seed for where it deliberately doesn't.
  options jsonb not null default '[]'::jsonb,
  bucket text,                           -- which profile bucket the answer feeds
  -- Which catalog parameter the answer writes to, when the answer can go in
  -- verbatim. Populated by the mapping at the end of section 6, once the
  -- parameter catalog exists to point at.
  parameter text,
  locks_positions int[] not null default '{}'
);

-- Same reason as profiles: `parameter` is new, so an onboarding_questions
-- table left over from the standalone onboarding.sql needs it added.
alter table onboarding_questions add column if not exists parameter text;

create index if not exists onboarding_questions_domain_idx
  on onboarding_questions (domain nulls first, sort_order);

-- One row per question per user. `answer` is jsonb because the shape varies:
--   text / date / single_select   "oily_all_over"
--   number                        172
--   multi_select                  ["quality", "versatility"]
--   compound (F2)                 {"system": "womens_uk", "top": "12", "bottom": "14"}
--   scan (S5)                     {"scan_id": "...", "captured_at": "..."}
create table if not exists onboarding_answers (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles (id) on delete cascade,
  question_code text not null
    references onboarding_questions (question_code) on update cascade,
  answer jsonb not null,
  answer_other text,                     -- the free-text half of "Other"
  answered_at timestamptz not null default now(),
  unique (user_id, question_code)
);

create index if not exists onboarding_answers_user_idx on onboarding_answers (user_id);

-- --- General onboarding -----------------------------------------------------

insert into onboarding_questions
  (question_code, domain, sort_order, prompt, helper_text, input_type, max_selections, options, bucket, locks_positions)
values
  ('Q1', null, 1, 'What should we call you?', null, 'text', null, '[]'::jsonb, null, '{}'),

  ('Q2', null, 2, 'When''s your birthday?',
   'We ask this to make sure you''re 18 or over and to help build your cluster code.',
   'date', null, '[]'::jsonb, null, '{}'),

  ('Q3', null, 3, 'How do you identify?', null, 'single_select', null, '[
     {"value": "woman", "label": "Woman"},
     {"value": "man", "label": "Man"},
     {"value": "non_binary", "label": "Non-binary"},
     {"value": "self_describe", "label": "Self-describe", "free_text": true},
     {"value": "prefer_not_to_say", "label": "Prefer not to say"}
   ]'::jsonb, null, '{}'),

  ('Q4', null, 4, 'What are you hoping Amber can help with?', 'Pick as many as you like.',
   'multi_select', null, '[
     {"value": "better_purchases", "label": "Making better purchase decisions"},
     {"value": "brand_discovery", "label": "Discovering brands I''ll actually like"},
     {"value": "quick_answers", "label": "Give me quick answers on the go"},
     {"value": "what_suits_me", "label": "Help me figure out what suits me"},
     {"value": "sounding_board", "label": "Be a sounding board before I buy"},
     {"value": "other", "label": "Other", "free_text": true}
   ]'::jsonb, null, '{}'),

  ('Q5', null, 5, 'What would you like to start with?', 'You can add more categories later.',
   'single_select', null, '[
     {"value": "skin", "label": "Skin & Beauty"},
     {"value": "hair", "label": "Hair"},
     {"value": "fashion", "label": "Fashion"}
   ]'::jsonb, null, '{}'),

-- --- Skin & Beauty baseline -------------------------------------------------
--
-- No `code` on these options. The spec fixes the letter set per position
-- (O/D, S/R, P/N, 1/2/3) but not which option produces which letter — six
-- skin-type options can't biject with two oiliness letters — so that mapping
-- is backend logic rather than something invented in the seed.

  ('S1', 'skin', 1, 'Which best describes your skin day-to-day?', null,
   'single_select', null, '[
     {"value": "oily_all_over", "label": "Oily all over"},
     {"value": "oily_forehead", "label": "Oily forehead, balanced or dry cheeks"},
     {"value": "oily_cheeks", "label": "Oily cheeks, balanced or dry forehead"},
     {"value": "balanced", "label": "Balanced everywhere"},
     {"value": "dry", "label": "Dry everywhere"},
     {"value": "sensitive_reactive", "label": "Sensitive or reactive most of the time"}
   ]'::jsonb, 'skin_type', '{1}'),

  ('S2', 'skin', 2, 'How does your skin usually react to new products?', null,
   'single_select', null, '[
     {"value": "unbothered", "label": "Unbothered, I can try most things without issue"},
     {"value": "sometimes_reacts", "label": "Sometimes reacts, depending on the product"},
     {"value": "often_reacts", "label": "Often reacts, I have to be careful"},
     {"value": "always_reacts", "label": "Almost always reacts, my skin is very sensitive"}
   ]'::jsonb, 'sensitivities_triggers', '{2}'),

  ('S3', 'skin', 3, 'Do you have any primary skin concerns?', null,
   'single_select', null, '[
     {"value": "hyperpigmentation", "label": "Dark marks or hyperpigmentation"},
     {"value": "uneven_tone", "label": "Uneven tone or dullness"},
     {"value": "breakouts", "label": "Breakouts or spots"},
     {"value": "dryness", "label": "Dryness or dehydration"},
     {"value": "sensitivity", "label": "Sensitivity, redness, or irritation"},
     {"value": "texture", "label": "Texture, roughness, or bumps"},
     {"value": "ageing", "label": "Early signs of ageing"},
     {"value": "none", "label": "No, nothing specific right now"}
   ]'::jsonb, 'concerns_goals', '{3}'),

  ('S4', 'skin', 4, 'When you get a spot, what does it typically leave behind?', null,
   'single_select', null, '[
     {"value": "nothing", "label": "Nothing, my skin goes back to normal within a few days"},
     {"value": "pink_mark", "label": "A pink or red mark that fades over a few weeks"},
     {"value": "dark_mark", "label": "A brown or dark mark that takes months to fade"},
     {"value": "raised_scar", "label": "A raised or thickened scar"},
     {"value": "pitted_scar", "label": "An indented or pitted scar"},
     {"value": "combination", "label": "A combination, different spots leave different marks"},
     {"value": "rarely_spots", "label": "I rarely get spots"}
   ]'::jsonb, 'concerns_goals', '{7}'),

  -- Biometric capture: needs its own granular GDPR consent before it runs.
  ('S5', 'skin', 5, '3D face scan', 'Guided face-scan capture via device camera.',
   'scan', null, '[]'::jsonb, 'complexion_data', '{5,6}'),

-- --- Hair baseline ----------------------------------------------------------
--
-- Here the option sets and the letter sets line up exactly, so every option
-- carries the character it locks.

  ('H1', 'hair', 1, 'Which best matches your natural hair pattern?',
   'Visual selection with representative imagery.', 'single_select', null, '[
     {"value": "straight", "label": "Straight (Type 1)", "code": "1"},
     {"value": "wavy", "label": "Wavy (Type 2)", "code": "2"},
     {"value": "curly", "label": "Curly (Type 3)", "code": "3"},
     {"value": "coily", "label": "Coily or kinky (Type 4)", "code": "4"},
     {"value": "mixed", "label": "Mixed patterns across my head", "code": "X"}
   ]'::jsonb, 'hair_type', '{2}'),

  ('H2', 'hair', 2, 'How thick is your hair overall?', 'Options with visual guide.',
   'single_select', null, '[
     {"value": "fine", "label": "Fine, individual strands feel thin", "code": "F"},
     {"value": "medium", "label": "Medium, my hair feels average in thickness", "code": "M"},
     {"value": "thick", "label": "Thick, my strands feel substantial and my hair feels dense", "code": "T"},
     {"value": "mixed", "label": "Mixed, thick in some areas and fine in others", "code": "X"}
   ]'::jsonb, 'hair_type', '{1}'),

  -- Safety-critical: position 3 drives ingredient screening.
  ('H3', 'hair', 3, 'What''s your hair''s current chemistry state?', null,
   'single_select', null, '[
     {"value": "virgin", "label": "Virgin, never chemically treated", "code": "V"},
     {"value": "coloured", "label": "Coloured or highlighted", "code": "C"},
     {"value": "bleached", "label": "Bleached currently or previously", "code": "B"},
     {"value": "relaxed", "label": "Chemically relaxed, permed, or texturised", "code": "R"},
     {"value": "heat_styled", "label": "Regularly heat-styled but no chemicals", "code": "H"},
     {"value": "combination", "label": "Combination of the above", "code": "M"}
   ]'::jsonb, 'scalp_chemistry', '{3}'),

  -- "Feels fine" deliberately replaces "comfortable", which read as ambiguous.
  ('H4', 'hair', 4, 'How does your scalp behave between washes?', null,
   'single_select', null, '[
     {"value": "oily", "label": "Oily within a day", "code": "O"},
     {"value": "fine_2_3_days", "label": "Feels fine for 2-3 days", "code": "B"},
     {"value": "dry_flaky", "label": "Dry or flaky", "code": "D"},
     {"value": "sensitive_itchy", "label": "Sensitive or itchy", "code": "S"},
     {"value": "mixed", "label": "Mixed, some areas oilier or drier than others", "code": "M"}
   ]'::jsonb, 'scalp_chemistry', '{4}'),

  ('H5', 'hair', 5, 'Do you have any primary hair concerns?', null,
   'single_select', null, '[
     {"value": "dryness", "label": "Dryness or lack of moisture", "code": "D"},
     {"value": "breakage", "label": "Breakage or damage", "code": "B"},
     {"value": "frizz", "label": "Frizz or lack of control", "code": "F"},
     {"value": "loss", "label": "Loss, shedding, or thinning", "code": "L"},
     {"value": "scalp_health", "label": "Scalp health (dandruff, itch, sensitivity)", "code": "S"},
     {"value": "definition", "label": "Definition or curl shape", "code": "C"},
     {"value": "colour_maintenance", "label": "Colour maintenance or fading", "code": "M"},
     {"value": "growth", "label": "Growth or length", "code": "G"},
     {"value": "none", "label": "No, nothing specific right now", "code": "N"}
   ]'::jsonb, 'concerns_goals', '{5}'),

-- --- Fashion baseline -------------------------------------------------------

  ('F1', 'fashion', 1, 'What''s your height?',
   'Numeric input with unit toggle (cm / ft-in).',
   'number', null, '[]'::jsonb, 'body_frame', '{1}'),

  -- Compound: Part A sizing system, Part B top + bottom size. Q3 gender feeds
  -- the Part A default (woman -> womens_uk, man -> mens_uk); non-binary and
  -- self-describe users get it unfilled so the choice is active.
  ('F2', 'fashion', 2, 'What sizes do you typically wear?',
   'Best estimate is fine. If your size varies by brand, pick what you buy most often.',
   'compound', null, '[
     {"part": "system", "label": "Sizing system", "options": [
       {"value": "womens_uk", "label": "Women''s UK"},
       {"value": "mens_uk", "label": "Men''s UK"},
       {"value": "both", "label": "I use both"},
       {"value": "other", "label": "Let me pick another system"}
     ]},
     {"part": "top", "label": "Top size"},
     {"part": "bottom", "label": "Bottom size"}
   ]'::jsonb, 'body_frame', '{2}'),

  -- Position 3 is derived from the whole selection (top-half / bottom-half /
  -- mixed / none), not from any single option, so no per-option codes.
  ('F3', 'fashion', 3, 'Do you have any fit issues?', 'Pick up to 3.',
   'multi_select', 3, '[
     {"value": "shoulders", "label": "Shoulders (too broad or too narrow)"},
     {"value": "chest_bust", "label": "Chest or bust"},
     {"value": "waist", "label": "Waist"},
     {"value": "hips", "label": "Hips"},
     {"value": "torso_length", "label": "Torso length (too short or too long)"},
     {"value": "arm_length", "label": "Arm length (sleeves too short or too long)"},
     {"value": "leg_length", "label": "Leg length (too short or too long)"},
     {"value": "rise", "label": "Rise (too high or too low on bottoms)"},
     {"value": "none", "label": "No consistent fit issues"}
   ]'::jsonb, 'fit_preferences', '{3}'),

  ('F4', 'fashion', 4, 'What are you here for?', null, 'single_select', null, '[
     {"value": "building", "label": "Building a wardrobe from scratch", "code": "B"},
     {"value": "gaps", "label": "Filling specific gaps in what I already have", "code": "G"},
     {"value": "occasion", "label": "Shopping for a specific occasion or milestone", "code": "O"},
     {"value": "evolving", "label": "Evolving my style", "code": "E"},
     {"value": "sustainably", "label": "Shopping more sustainably or ethically", "code": "S"},
     {"value": "value", "label": "Getting better value for what I spend", "code": "V"},
     {"value": "other", "label": "Something else", "code": "U", "free_text": true}
   ]'::jsonb, 'occasion_mix', '{4}'),

  -- Position 5 takes the dominant value, so only the six coded options can
  -- win it. The uncoded ones still land in the Values & Ethos bucket.
  ('F5', 'fashion', 5, 'What guides your buying decisions?', 'Pick up to 4.',
   'multi_select', 4, '[
     {"value": "quality", "label": "Quality and longevity", "code": "Q"},
     {"value": "sustainability", "label": "Sustainability and environmental impact", "code": "S"},
     {"value": "uniqueness", "label": "Uniqueness or standing out", "code": "U"},
     {"value": "versatility", "label": "Versatility across occasions", "code": "V"},
     {"value": "ethical", "label": "Ethical production and worker treatment", "code": "E"},
     {"value": "timeless", "label": "Timeless style over trends", "code": "T"},
     {"value": "brand_values", "label": "Brand values I identify with"},
     {"value": "budget", "label": "Budget-friendliness"},
     {"value": "other", "label": "Something else", "free_text": true}
   ]'::jsonb, 'values_ethos', '{5}')
on conflict (question_code) do update
  set domain = excluded.domain,
      sort_order = excluded.sort_order,
      prompt = excluded.prompt,
      helper_text = excluded.helper_text,
      input_type = excluded.input_type,
      max_selections = excluded.max_selections,
      options = excluded.options,
      bucket = excluded.bucket,
      locks_positions = excluded.locks_positions;

-- ===========================================================================
-- 6  Profile buckets and parameters (reference)
--
-- 6 buckets per domain, 18 in total, each with its own parameters. This is the
-- shape the agent fills in over time; onboarding only seeds a fraction of it.
--
-- Conventions
--   value_type      'text' | 'number' | 'boolean' | 'object'
--                   When is_multi is true, value_type describes the ELEMENT
--                   type and the stored value must be a JSON array.
--   allowed_values  when non-null, values are constrained to this set (per
--                   element for multi-valued parameters). null = free text.
--
-- Two value sets recur across buckets:
--   importance scale  not_important | nice_to_have | important | non_negotiable
--   budget tier       entry | mid | premium | luxury
-- ===========================================================================

create table if not exists profile_buckets_catalog (
  -- `id` exists purely to give buckets a stable display order; the seed
  -- upserts by (domain, bucket) so ids never shuffle.
  id bigint generated always as identity,
  domain text not null references domains (domain) on update cascade,
  bucket text not null,
  label text not null,
  description text not null,
  primary key (domain, bucket)
);

create table if not exists profile_parameters_catalog (
  id bigint generated always as identity,
  domain text not null,
  bucket text not null,
  parameter text not null,
  label text not null,
  value_type text not null check (value_type in ('text', 'number', 'boolean', 'object')),
  is_multi boolean not null default false,
  allowed_values text[],
  unit text,
  primary key (domain, bucket, parameter),
  foreign key (domain, bucket)
    references profile_buckets_catalog (domain, bucket)
    on update cascade on delete cascade
);

insert into profile_buckets_catalog (domain, bucket, label, description) values
  ('skin', 'skin_type', 'Skin Type', 'Biological skin behaviour'),
  ('skin', 'sensitivities_triggers', 'Sensitivities & Triggers', 'Reactive patterns, atopic markers, ingredient exclusions'),
  ('skin', 'complexion_data', 'Complexion Data', 'Depth, undertone, texture and surface data from face scan'),
  ('skin', 'concerns_goals', 'Concerns & Goals', 'Primary and secondary skin concerns, timeline expectations'),
  ('skin', 'values_ethos', 'Values & Ethos', 'Clean / microbiome / minimalist / science-led / cultural / sustainability preferences'),
  ('skin', 'budget_comfort', 'Budget Comfort', 'Spend tiers per category'),
  ('hair', 'hair_type', 'Hair Type', 'Pattern, density, porosity, length'),
  ('hair', 'scalp_chemistry', 'Scalp & Chemistry', 'Scalp condition, chemistry state, treatment history'),
  ('hair', 'concerns_goals', 'Hair Concerns & Goals', 'Primary and secondary hair concerns'),
  ('hair', 'styling_practices', 'Styling Practices', 'Wash frequency, heat use, tools, protective styling'),
  ('hair', 'values_ethos', 'Values & Ethos', 'Clean / cultural / sustainability / cruelty-free / heritage brands'),
  ('hair', 'budget_comfort', 'Budget Comfort', 'Spend tiers per category'),
  ('fashion', 'body_frame', 'Body & Frame', 'Height, size range, proportional data, measurements'),
  ('fashion', 'fit_preferences', 'Fit Preferences', 'Fit failure map, silhouette and cut preferences'),
  ('fashion', 'style_signature', 'Style Signature', 'Archetype and colour signature, built via wardrobe + tethred brands + Amber'),
  ('fashion', 'occasion_mix', 'Occasion Mix', 'Wardrobe composition across work / casual / occasion / active'),
  ('fashion', 'values_ethos', 'Values & Ethos', 'Quality / sustainability / uniqueness / versatility / ethical / timeless'),
  ('fashion', 'budget_comfort', 'Budget Comfort', 'Spend tiers per category')
on conflict (domain, bucket) do update
  set label = excluded.label, description = excluded.description;

-- Now that the buckets exist, tie onboarding_questions.bucket to them so a
-- typo in the seed fails loudly. Added here rather than inline because
-- onboarding_questions is created before this table. The default MATCH SIMPLE
-- means it isn't checked when either column is null, which is exactly right:
-- general questions have neither a domain nor a bucket.
alter table onboarding_questions
  drop constraint if exists onboarding_questions_bucket_fkey;
alter table onboarding_questions
  add constraint onboarding_questions_bucket_fkey
  foreign key (domain, bucket) references profile_buckets_catalog (domain, bucket)
  on update cascade;

-- --- Parameters: Skin & Beauty ---------------------------------------------

insert into profile_parameters_catalog (domain, bucket, parameter, label, value_type, is_multi, allowed_values, unit) values
  -- Skin Type
  ('skin', 'skin_type', 'skin_type', 'Skin type', 'text', false, array['oily','dry','combination','normal','balanced'], null),
  ('skin', 'skin_type', 'sebum_pattern', 'Where oil shows up', 'text', false, array['t_zone','all_over','cheeks_only','none'], null),
  ('skin', 'skin_type', 'oiliness_timeline', 'Hours until shine returns', 'number', false, null, 'hours'),
  ('skin', 'skin_type', 'hydration_level', 'Hydration level', 'text', false, array['dehydrated','slightly_dehydrated','normal','well_hydrated'], null),
  ('skin', 'skin_type', 'barrier_state', 'Barrier state', 'text', false, array['compromised','recovering','resilient'], null),
  ('skin', 'skin_type', 'pore_visibility', 'Pore visibility', 'text', false, array['minimal','visible_t_zone','visible_all_over','enlarged'], null),
  ('skin', 'skin_type', 'breakout_frequency', 'Breakout frequency', 'text', false, array['never','rare','monthly_hormonal','weekly','persistent'], null),
  ('skin', 'skin_type', 'seasonal_shift', 'How skin shifts with season', 'text', true, array['drier_in_winter','oilier_in_summer','humidity_reactive','stable'], null),
  ('skin', 'skin_type', 'age_band', 'Age band', 'text', false, array['teens','20s','30s','40s','50s','60_plus'], null),

  -- Sensitivities & Triggers
  ('skin', 'sensitivities_triggers', 'sensitivity_level', 'Sensitivity level', 'text', false, array['none','mild','moderate','high','very_reactive'], null),
  ('skin', 'sensitivities_triggers', 'reactive_patterns', 'Reactive patterns', 'text', true, array['stinging','burning','itching','redness','flushing','tightness','hives','purging','peeling'], null),
  ('skin', 'sensitivities_triggers', 'atopic_markers', 'Atopic / dermatological markers', 'text', true, array['eczema','atopic_dermatitis','rosacea','psoriasis','seborrheic_dermatitis','contact_dermatitis','perioral_dermatitis','keratosis_pilaris','none'], null),
  ('skin', 'sensitivities_triggers', 'ingredient_exclusions', 'Ingredients to exclude', 'text', true, array['fragrance','essential_oils','alcohol_denat','retinoids','aha','bha','benzoyl_peroxide','sulfates','silicones','mineral_oil','niacinamide','vitamin_c','chemical_uv_filters','lanolin','coconut_oil','shea_butter','propylene_glycol'], null),
  ('skin', 'sensitivities_triggers', 'confirmed_allergies', 'Confirmed allergies', 'text', true, null, null),
  ('skin', 'sensitivities_triggers', 'environmental_triggers', 'Environmental triggers', 'text', true, array['sun','heat','cold','dry_air','humidity','pollution','hard_water','sweat','stress','hormonal_cycle','diet','mask_wearing'], null),
  ('skin', 'sensitivities_triggers', 'photosensitivity', 'Photosensitive', 'boolean', false, null, null),
  ('skin', 'sensitivities_triggers', 'patch_test_behaviour', 'Patch tests new products', 'text', false, array['always','sometimes','never'], null),
  ('skin', 'sensitivities_triggers', 'pregnancy_or_nursing', 'Pregnant or nursing', 'boolean', false, null, null),

  -- Complexion Data
  ('skin', 'complexion_data', 'depth', 'Complexion depth', 'text', false, array['fair','light','light_medium','medium','medium_tan','tan','deep','rich','very_deep'], null),
  ('skin', 'complexion_data', 'monk_scale', 'Monk scale tone', 'text', false, array['A','B','C','D','E','F','G','H','I','J'], null),
  ('skin', 'complexion_data', 'undertone', 'Undertone', 'text', false, array['cool','warm','neutral','olive'], null),
  ('skin', 'complexion_data', 'fitzpatrick_type', 'Fitzpatrick type', 'text', false, array['I','II','III','IV','V','VI'], null),
  ('skin', 'complexion_data', 'ita_value', 'ITA value', 'number', false, null, 'degrees'),
  ('skin', 'complexion_data', 'melanin_index', 'Melanin index', 'number', false, null, 'index'),
  ('skin', 'complexion_data', 'texture', 'Surface texture', 'text', false, array['smooth','slightly_uneven','uneven','rough','bumpy'], null),
  ('skin', 'complexion_data', 'pore_score', 'Pore score', 'number', false, null, 'score_0_100'),
  ('skin', 'complexion_data', 'redness_index', 'Redness index', 'number', false, null, 'score_0_100'),
  ('skin', 'complexion_data', 'pigmentation_index', 'Pigmentation index', 'number', false, null, 'score_0_100'),
  ('skin', 'complexion_data', 'blemish_count', 'Blemish count', 'number', false, null, 'count'),
  ('skin', 'complexion_data', 'fine_line_score', 'Fine line score', 'number', false, null, 'score_0_100'),
  ('skin', 'complexion_data', 'evenness_score', 'Tone evenness score', 'number', false, null, 'score_0_100'),
  ('skin', 'complexion_data', 'hydration_score', 'Measured hydration score', 'number', false, null, 'score_0_100'),
  ('skin', 'complexion_data', 'scan_source', 'Where this data came from', 'text', false, array['face_scan','shade_match','self_reported'], null),
  ('skin', 'complexion_data', 'scan_captured_at', 'Scan captured at', 'text', false, null, 'iso8601'),
  ('skin', 'complexion_data', 'scan_confidence', 'Scan confidence', 'number', false, null, 'ratio_0_1'),

  -- Concerns & Goals
  ('skin', 'concerns_goals', 'primary_concern', 'Primary concern', 'text', false, array['acne','blackheads','hyperpigmentation','melasma','dark_spots','dullness','uneven_tone','texture','large_pores','fine_lines','wrinkles','loss_of_firmness','dryness','dehydration','redness','sensitivity','oiliness','scarring','under_eye_circles','puffiness','none'], null),
  ('skin', 'concerns_goals', 'secondary_concerns', 'Secondary concerns', 'text', true, array['acne','blackheads','hyperpigmentation','melasma','dark_spots','dullness','uneven_tone','texture','large_pores','fine_lines','wrinkles','loss_of_firmness','dryness','dehydration','redness','sensitivity','oiliness','scarring','under_eye_circles','puffiness'], null),
  ('skin', 'concerns_goals', 'concern_severity', 'Severity', 'text', false, array['mild','moderate','severe'], null),
  ('skin', 'concerns_goals', 'concern_duration', 'How long it has been going on', 'text', false, null, null),
  ('skin', 'concerns_goals', 'post_spot_recovery', 'What a spot leaves behind', 'text', false, array['nothing','pink_mark','dark_mark','raised_scar','pitted_scar','combination','rarely_spots'], null),
  ('skin', 'concerns_goals', 'goal_statement', 'Goal in their own words', 'text', false, null, null),
  ('skin', 'concerns_goals', 'timeline_expectation', 'Timeline expectation', 'text', false, array['2_weeks','1_month','3_months','6_months','12_months_plus','no_rush'], null),
  ('skin', 'concerns_goals', 'routine_complexity_tolerance', 'Routine complexity tolerance', 'text', false, array['minimal_3_step','moderate_5_step','full_ritual'], null),
  ('skin', 'concerns_goals', 'routine_time_available', 'Time available per routine', 'text', false, array['under_2_min','2_5_min','5_10_min','10_plus_min'], null),
  ('skin', 'concerns_goals', 'treatments_tried', 'Products or treatments already tried', 'text', true, null, null),
  ('skin', 'concerns_goals', 'what_worked', 'What worked', 'text', true, null, null),
  ('skin', 'concerns_goals', 'what_failed', 'What did not work', 'text', true, null, null),
  ('skin', 'concerns_goals', 'prescription_actives', 'Prescription actives in use', 'text', true, null, null),
  ('skin', 'concerns_goals', 'professional_treatments', 'Professional treatments', 'text', true, array['facials','chemical_peels','laser','microneedling','botox','fillers','led_therapy','none'], null),

  -- Values & Ethos
  ('skin', 'values_ethos', 'clean_beauty', 'Clean beauty', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'microbiome_friendly', 'Microbiome friendly', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'minimalist_routine', 'Minimalist routine', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'science_led', 'Science-led formulation', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'cultural_preference', 'Cultural preference', 'text', true, array['k_beauty','j_beauty','ayurvedic','tcm','halal','indigenous','western_clinical','no_preference'], null),
  ('skin', 'values_ethos', 'sustainability_priorities', 'Sustainability priorities', 'text', true, array['refillable','plastic_free','recyclable','carbon_neutral','waterless','minimal_packaging','local_sourcing'], null),
  ('skin', 'values_ethos', 'cruelty_free', 'Cruelty free', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'vegan', 'Vegan formulation', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'fragrance_free_preference', 'Fragrance free', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'ingredient_transparency', 'Ingredient transparency', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('skin', 'values_ethos', 'brand_scale_preference', 'Brand scale preference', 'text', false, array['indie','mid_size','established','no_preference'], null),

  -- Budget Comfort
  ('skin', 'budget_comfort', 'cleanser_tier', 'Cleanser', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'moisturiser_tier', 'Moisturiser', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'serum_treatment_tier', 'Serum / treatment', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'sunscreen_tier', 'Sunscreen', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'exfoliant_mask_tier', 'Exfoliants & masks', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'eye_care_tier', 'Eye care', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'tools_devices_tier', 'Tools & devices', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'makeup_tier', 'Makeup', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'professional_treatment_tier', 'Professional treatments', 'text', false, array['entry','mid','premium','luxury'], null),
  ('skin', 'budget_comfort', 'monthly_spend_ceiling', 'Monthly spend ceiling', 'number', false, null, 'currency_units'),
  ('skin', 'budget_comfort', 'currency', 'Currency', 'text', false, null, 'iso4217'),
  ('skin', 'budget_comfort', 'splurge_category', 'Happy to splurge on', 'text', true, null, null),
  ('skin', 'budget_comfort', 'save_category', 'Prefers to save on', 'text', true, null, null),

-- --- Parameters: Hair ------------------------------------------------------

  -- Hair Type
  ('hair', 'hair_type', 'curl_pattern', 'Curl pattern', 'text', false, array['1a','1b','1c','2a','2b','2c','3a','3b','3c','4a','4b','4c'], null),
  ('hair', 'hair_type', 'texture_family', 'Texture family', 'text', false, array['straight','wavy','curly','coily','mixed'], null),
  ('hair', 'hair_type', 'density', 'Density', 'text', false, array['low','medium','high','mixed'], null),
  ('hair', 'hair_type', 'porosity', 'Porosity', 'text', false, array['low','normal','high'], null),
  ('hair', 'hair_type', 'strand_thickness', 'Strand thickness', 'text', false, array['fine','medium','thick','coarse','mixed'], null),
  ('hair', 'hair_type', 'length', 'Length', 'text', false, array['pixie','ear','chin','shoulder','mid_back','waist','hip_plus'], null),
  ('hair', 'hair_type', 'elasticity', 'Elasticity', 'text', false, array['low','normal','high'], null),
  ('hair', 'hair_type', 'volume', 'Volume', 'text', false, array['flat','moderate','voluminous'], null),
  ('hair', 'hair_type', 'grey_coverage', 'Grey coverage', 'text', false, array['none','few','salt_and_pepper','mostly_grey','fully_grey'], null),

  -- Scalp & Chemistry
  ('hair', 'scalp_chemistry', 'scalp_condition', 'Scalp condition', 'text', false, array['balanced','dry','oily','combination','flaky','itchy','sensitive','dandruff','seborrheic_dermatitis','psoriasis'], null),
  ('hair', 'scalp_chemistry', 'scalp_oiliness_timeline', 'Days until scalp feels greasy', 'text', false, array['same_day','1_2_days','3_4_days','5_plus_days'], null),
  ('hair', 'scalp_chemistry', 'chemistry_state', 'Chemistry state', 'text', true, array['virgin','colour_treated','bleached','highlighted','relaxed','permed','keratin_treated','henna','texturised','heat_styled'], null),
  ('hair', 'scalp_chemistry', 'last_chemical_service', 'Last chemical service', 'text', false, null, 'iso8601'),
  ('hair', 'scalp_chemistry', 'chemical_service_frequency', 'How often they get chemical services', 'text', false, array['never','every_4_6_weeks','every_2_3_months','twice_a_year','rarely'], null),
  ('hair', 'scalp_chemistry', 'damage_level', 'Damage level', 'text', false, array['none','mild','moderate','severe'], null),
  ('hair', 'scalp_chemistry', 'breakage_zones', 'Where breakage happens', 'text', true, array['crown','hairline','ends','nape','mid_lengths'], null),
  ('hair', 'scalp_chemistry', 'shedding_level', 'Shedding level', 'text', false, array['normal','elevated','heavy'], null),
  ('hair', 'scalp_chemistry', 'thinning_pattern', 'Thinning pattern', 'text', false, array['none','diffuse','crown','temples','part_widening','patchy'], null),
  ('hair', 'scalp_chemistry', 'water_hardness', 'Water hardness', 'text', false, array['soft','moderate','hard','unknown'], null),
  ('hair', 'scalp_chemistry', 'product_buildup', 'Product buildup', 'text', false, array['none','occasional','frequent'], null),
  ('hair', 'scalp_chemistry', 'scalp_treatments_used', 'Scalp treatments used', 'text', true, null, null),

  -- Hair Concerns & Goals
  ('hair', 'concerns_goals', 'primary_concern', 'Primary concern', 'text', false, array['frizz','dryness','breakage','hair_fall','thinning','dandruff','oily_scalp','itchy_scalp','lack_of_volume','lack_of_definition','split_ends','dullness','colour_fade','heat_damage','tangling','greying','slow_growth','scalp_health','loss','definition','colour_maintenance','growth','none'], null),
  ('hair', 'concerns_goals', 'secondary_concerns', 'Secondary concerns', 'text', true, array['frizz','dryness','breakage','hair_fall','thinning','dandruff','oily_scalp','itchy_scalp','lack_of_volume','lack_of_definition','split_ends','dullness','colour_fade','heat_damage','tangling','greying','slow_growth'], null),
  ('hair', 'concerns_goals', 'concern_severity', 'Severity', 'text', false, array['mild','moderate','severe'], null),
  ('hair', 'concerns_goals', 'goals', 'Goals', 'text', true, array['length_retention','growth','definition','volume','shine','frizz_control','scalp_health','colour_longevity','repair','softness','manageability'], null),
  ('hair', 'concerns_goals', 'goal_statement', 'Goal in their own words', 'text', false, null, null),
  ('hair', 'concerns_goals', 'timeline_expectation', 'Timeline expectation', 'text', false, array['1_month','3_months','6_months','12_months_plus','no_rush'], null),
  ('hair', 'concerns_goals', 'products_tried', 'Products already tried', 'text', true, null, null),
  ('hair', 'concerns_goals', 'what_worked', 'What worked', 'text', true, null, null),
  ('hair', 'concerns_goals', 'what_failed', 'What did not work', 'text', true, null, null),

  -- Styling Practices
  ('hair', 'styling_practices', 'wash_frequency', 'Wash frequency', 'text', false, array['daily','every_other_day','twice_weekly','weekly','biweekly','as_needed'], null),
  ('hair', 'styling_practices', 'co_wash', 'Co-washes', 'boolean', false, null, null),
  ('hair', 'styling_practices', 'clarifying_frequency', 'Clarifying frequency', 'text', false, array['weekly','biweekly','monthly','rarely','never'], null),
  ('hair', 'styling_practices', 'heat_use_frequency', 'Heat use', 'text', false, array['never','rarely','weekly','few_times_week','daily'], null),
  ('hair', 'styling_practices', 'heat_protectant_use', 'Heat protectant use', 'text', false, array['always','sometimes','never'], null),
  ('hair', 'styling_practices', 'tools_used', 'Tools used', 'text', true, array['blow_dryer','diffuser','flat_iron','curling_wand','hot_rollers','denman_brush','wide_tooth_comb','detangling_brush','scalp_massager','hooded_dryer','none'], null),
  ('hair', 'styling_practices', 'drying_method', 'Drying method', 'text', false, array['air_dry','blow_dry','diffuse','hooded_dryer','plopping'], null),
  ('hair', 'styling_practices', 'protective_styling', 'Protective styling', 'text', true, array['braids','twists','locs','wigs','weaves','buns','cornrows','none'], null),
  ('hair', 'styling_practices', 'protective_style_duration', 'How long styles are kept in', 'text', false, array['under_1_week','1_2_weeks','2_4_weeks','4_8_weeks','longer'], null),
  ('hair', 'styling_practices', 'night_routine', 'Night routine', 'text', true, array['silk_bonnet','satin_pillowcase','pineapple','braided','nothing'], null),
  ('hair', 'styling_practices', 'styling_products_used', 'Styling products used', 'text', true, array['leave_in','cream','gel','mousse','oil','serum','spray','pomade','dry_shampoo','texturiser'], null),
  ('hair', 'styling_practices', 'styling_time_tolerance', 'Time willing to spend styling', 'text', false, array['under_5_min','5_15_min','15_30_min','30_plus_min'], null),
  ('hair', 'styling_practices', 'trim_frequency', 'Trim frequency', 'text', false, array['every_6_8_weeks','quarterly','twice_a_year','yearly','rarely'], null),

  -- Values & Ethos
  ('hair', 'values_ethos', 'clean_formulation', 'Clean formulation', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('hair', 'values_ethos', 'cultural_preference', 'Cultural preference', 'text', true, array['ayurvedic','afro_textured_heritage','k_beauty','caribbean','west_african','south_asian','western_clinical','no_preference'], null),
  ('hair', 'values_ethos', 'sustainability_priorities', 'Sustainability priorities', 'text', true, array['refillable','plastic_free','recyclable','carbon_neutral','waterless','minimal_packaging','local_sourcing'], null),
  ('hair', 'values_ethos', 'cruelty_free', 'Cruelty free', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('hair', 'values_ethos', 'vegan', 'Vegan formulation', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('hair', 'values_ethos', 'heritage_brand_support', 'Heritage / founder-led brand support', 'text', true, array['black_owned','indie','family_run','local','none'], null),
  ('hair', 'values_ethos', 'sulfate_free_preference', 'Sulfate free', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('hair', 'values_ethos', 'silicone_free_preference', 'Silicone free', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('hair', 'values_ethos', 'protein_tolerance', 'Protein tolerance', 'text', false, array['protein_loving','balanced','protein_sensitive','unknown'], null),
  ('hair', 'values_ethos', 'salon_vs_home_preference', 'Salon vs at-home', 'text', false, array['salon_led','mixed','home_only'], null),

  -- Budget Comfort
  ('hair', 'budget_comfort', 'shampoo_tier', 'Shampoo', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'conditioner_tier', 'Conditioner', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'deep_treatment_tier', 'Deep treatment / mask', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'leave_in_styling_tier', 'Leave-in & styling', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'oil_serum_tier', 'Oils & serums', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'scalp_treatment_tier', 'Scalp treatments', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'tools_devices_tier', 'Tools & devices', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'salon_service_tier', 'Salon services', 'text', false, array['entry','mid','premium','luxury'], null),
  ('hair', 'budget_comfort', 'monthly_spend_ceiling', 'Monthly spend ceiling', 'number', false, null, 'currency_units'),
  ('hair', 'budget_comfort', 'currency', 'Currency', 'text', false, null, 'iso4217'),
  ('hair', 'budget_comfort', 'splurge_category', 'Happy to splurge on', 'text', true, null, null),
  ('hair', 'budget_comfort', 'save_category', 'Prefers to save on', 'text', true, null, null),

-- --- Parameters: Fashion ---------------------------------------------------

  -- Body & Frame
  ('fashion', 'body_frame', 'height_cm', 'Height', 'number', false, null, 'cm'),
  ('fashion', 'body_frame', 'weight_kg', 'Weight', 'number', false, null, 'kg'),
  ('fashion', 'body_frame', 'size_system', 'Size system', 'text', false, array['womens_uk','mens_uk','both','US','UK','EU','IN','JP','AU','INTL','other'], null),
  ('fashion', 'body_frame', 'top_size', 'Top size', 'text', false, null, null),
  ('fashion', 'body_frame', 'bottom_size', 'Bottom size', 'text', false, null, null),
  ('fashion', 'body_frame', 'dress_size', 'Dress size', 'text', false, null, null),
  ('fashion', 'body_frame', 'outerwear_size', 'Outerwear size', 'text', false, null, null),
  ('fashion', 'body_frame', 'shoe_size', 'Shoe size', 'text', false, null, null),
  ('fashion', 'body_frame', 'bra_size', 'Bra size', 'text', false, null, null),
  ('fashion', 'body_frame', 'body_shape', 'Body shape', 'text', false, array['hourglass','pear','apple','rectangle','inverted_triangle','oval','athletic'], null),
  ('fashion', 'body_frame', 'proportion_notes', 'Proportional data', 'text', true, array['long_torso','short_torso','long_legs','short_legs','balanced','broad_shoulders','narrow_shoulders','long_arms','short_arms'], null),
  -- Measurements travel together, so they are one object rather than a dozen
  -- parameters: {"bust":92,"waist":74,"hips":98,"inseam":78,...} in cm.
  ('fashion', 'body_frame', 'measurements', 'Measurements', 'object', false, null, 'cm'),
  ('fashion', 'body_frame', 'fit_scan_source', 'Where frame data came from', 'text', false, array['body_scan','self_measured','size_inferred'], null),
  ('fashion', 'body_frame', 'scan_captured_at', 'Scan captured at', 'text', false, null, 'iso8601'),

  -- Fit Preferences
  ('fashion', 'fit_preferences', 'fit_issues', 'Fit issues (from onboarding)', 'text', true, array['shoulders','chest_bust','waist','hips','torso_length','arm_length','leg_length','rise','none'], null),
  ('fashion', 'fit_preferences', 'fit_failure_map', 'Where garments usually fail', 'text', true, array['shoulders_too_wide','shoulders_too_narrow','waist_gaping','waist_tight','hips_tight','thighs_tight','sleeves_short','sleeves_long','length_long','length_short','bust_pulling','rise_too_low','calf_tight','shoe_width_narrow','shoe_width_wide'], null),
  ('fashion', 'fit_preferences', 'silhouette_preference', 'Silhouette preference', 'text', true, array['fitted','tailored','relaxed','oversized','flowy','structured','cropped','longline'], null),
  ('fashion', 'fit_preferences', 'preferred_necklines', 'Preferred necklines', 'text', true, array['crew','v_neck','scoop','boat','square','halter','turtleneck','off_shoulder','sweetheart','collared'], null),
  ('fashion', 'fit_preferences', 'avoided_necklines', 'Avoided necklines', 'text', true, array['crew','v_neck','scoop','boat','square','halter','turtleneck','off_shoulder','sweetheart','collared'], null),
  ('fashion', 'fit_preferences', 'preferred_rise', 'Preferred rise', 'text', false, array['low','mid','high','ultra_high'], null),
  ('fashion', 'fit_preferences', 'preferred_leg_shape', 'Preferred leg shape', 'text', true, array['skinny','straight','bootcut','wide','flare','tapered','barrel','cargo'], null),
  ('fashion', 'fit_preferences', 'preferred_hemline', 'Preferred hemline', 'text', true, array['mini','above_knee','knee','midi','maxi','ankle','floor'], null),
  ('fashion', 'fit_preferences', 'sleeve_preference', 'Sleeve preference', 'text', true, array['sleeveless','cap','short','elbow','three_quarter','long','puff','bishop'], null),
  ('fashion', 'fit_preferences', 'coverage_preference', 'Coverage preference', 'text', false, array['minimal','moderate','full','modest'], null),
  ('fashion', 'fit_preferences', 'fabric_preferences', 'Preferred fabrics', 'text', true, array['cotton','linen','silk','wool','cashmere','denim','leather','polyester','viscose','modal','nylon','rayon','blends'], null),
  ('fashion', 'fit_preferences', 'fabric_avoidances', 'Fabrics to avoid', 'text', true, array['cotton','linen','silk','wool','cashmere','denim','leather','polyester','viscose','modal','nylon','rayon','blends'], null),
  ('fashion', 'fit_preferences', 'stretch_requirement', 'Stretch requirement', 'text', false, array['none','some','essential'], null),
  ('fashion', 'fit_preferences', 'sizing_habit', 'Sizing habit', 'text', false, array['true_to_size','sizes_up','sizes_down','varies_by_brand'], null),
  ('fashion', 'fit_preferences', 'tailoring_willingness', 'Willing to tailor', 'text', false, array['always','sometimes','never'], null),
  ('fashion', 'fit_preferences', 'comfort_priority', 'Comfort vs style', 'text', false, array['comfort_first','balanced','style_first'], null),

  -- Style Signature
  ('fashion', 'style_signature', 'archetype_primary', 'Primary archetype', 'text', false, array['classic','minimal','streetwear','romantic','edgy','bohemian','preppy','avant_garde','sporty','eclectic','glam','utilitarian','coastal','old_money'], null),
  ('fashion', 'style_signature', 'archetype_secondary', 'Secondary archetypes', 'text', true, array['classic','minimal','streetwear','romantic','edgy','bohemian','preppy','avant_garde','sporty','eclectic','glam','utilitarian','coastal','old_money'], null),
  ('fashion', 'style_signature', 'seasonal_colour_analysis', 'Seasonal colour analysis', 'text', false, array['bright_spring','true_spring','light_spring','light_summer','true_summer','soft_summer','soft_autumn','true_autumn','deep_autumn','deep_winter','true_winter','bright_winter'], null),
  ('fashion', 'style_signature', 'neutral_base', 'Neutral base', 'text', true, array['black','white','navy','grey','beige','camel','brown','cream','olive','charcoal'], null),
  ('fashion', 'style_signature', 'accent_colours', 'Accent colours', 'text', true, null, null),
  ('fashion', 'style_signature', 'colours_avoided', 'Colours avoided', 'text', true, null, null),
  ('fashion', 'style_signature', 'print_preferences', 'Print preferences', 'text', true, array['solid','stripe','floral','check','animal','geometric','tie_dye','logo','abstract','polka_dot'], null),
  ('fashion', 'style_signature', 'metal_preference', 'Metal preference', 'text', false, array['gold','silver','rose_gold','mixed'], null),
  -- The signature is a blend; these record what fed it so the agent can
  -- explain itself ("your wardrobe leans minimal, but Amber picked up...").
  ('fashion', 'style_signature', 'signal_sources', 'Signals the signature was built from', 'text', true, array['wardrobe_scan','tethred_brands','amber','self_reported','purchase_history'], null),
  ('fashion', 'style_signature', 'tethred_brands', 'Tethred brands', 'text', true, null, null),
  ('fashion', 'style_signature', 'wardrobe_scan_summary', 'Wardrobe scan summary', 'object', false, null, null),
  ('fashion', 'style_signature', 'amber_signature', 'Amber signature output', 'object', false, null, null),
  ('fashion', 'style_signature', 'signature_confidence', 'Signature confidence', 'number', false, null, 'ratio_0_1'),
  ('fashion', 'style_signature', 'style_references', 'Style references / icons', 'text', true, null, null),

  -- Occasion Mix
  ('fashion', 'occasion_mix', 'shopping_intent', 'What they are here for', 'text', false, array['building','gaps','occasion','evolving','sustainably','value','other'], null),
  ('fashion', 'occasion_mix', 'work_share', 'Work share of wardrobe', 'number', false, null, 'percent'),
  ('fashion', 'occasion_mix', 'casual_share', 'Casual share of wardrobe', 'number', false, null, 'percent'),
  ('fashion', 'occasion_mix', 'occasion_share', 'Occasion share of wardrobe', 'number', false, null, 'percent'),
  ('fashion', 'occasion_mix', 'active_share', 'Active share of wardrobe', 'number', false, null, 'percent'),
  ('fashion', 'occasion_mix', 'work_dress_code', 'Work dress code', 'text', false, array['corporate','business_casual','smart_casual','creative','uniform','remote_wfh','none'], null),
  ('fashion', 'occasion_mix', 'days_in_office', 'Days in office per week', 'number', false, null, 'days'),
  ('fashion', 'occasion_mix', 'casual_contexts', 'Casual contexts', 'text', true, array['errands','weekends','school_run','socialising','travel','date_night','home'], null),
  ('fashion', 'occasion_mix', 'occasion_types', 'Occasion types', 'text', true, array['weddings','parties','dinners','galas','festivals','religious','cultural','graduations','work_events'], null),
  ('fashion', 'occasion_mix', 'active_types', 'Active types', 'text', true, array['gym','running','yoga','pilates','hiking','swimming','cycling','team_sport','athleisure_only'], null),
  ('fashion', 'occasion_mix', 'climate', 'Climate', 'text', false, array['tropical','temperate','cold','arid','four_seasons'], null),
  ('fashion', 'occasion_mix', 'travel_frequency', 'Travel frequency', 'text', false, array['rarely','few_times_a_year','monthly','weekly'], null),
  ('fashion', 'occasion_mix', 'upcoming_events', 'Upcoming events', 'object', true, null, null),

  -- Values & Ethos
  ('fashion', 'values_ethos', 'buying_drivers', 'What guides buying decisions', 'text', true, array['quality','sustainability','uniqueness','versatility','ethical','timeless','brand_values','budget','other'], null),
  ('fashion', 'values_ethos', 'quality_over_quantity', 'Quality over quantity', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'sustainability', 'Sustainability', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'uniqueness', 'Uniqueness', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'versatility', 'Versatility', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'ethical_production', 'Ethical production', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'timelessness', 'Timelessness', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'trend_appetite', 'Trend appetite', 'text', false, array['trend_led','balanced','timeless_only'], null),
  ('fashion', 'values_ethos', 'secondhand_openness', 'Openness to secondhand', 'text', false, array['prefer','open','occasionally','no'], null),
  ('fashion', 'values_ethos', 'local_indie_designers', 'Local & indie designers', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),
  ('fashion', 'values_ethos', 'material_exclusions', 'Materials they will not wear', 'text', true, array['leather','fur','exotic_skins','wool','silk','down','none'], null),
  ('fashion', 'values_ethos', 'size_inclusivity', 'Size inclusivity', 'text', false, array['not_important','nice_to_have','important','non_negotiable'], null),

  -- Budget Comfort
  ('fashion', 'budget_comfort', 'tops_tier', 'Tops', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'bottoms_tier', 'Bottoms', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'dresses_tier', 'Dresses', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'outerwear_tier', 'Outerwear', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'footwear_tier', 'Footwear', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'bags_tier', 'Bags', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'accessories_tier', 'Accessories', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'jewellery_tier', 'Jewellery', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'activewear_tier', 'Activewear', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'occasionwear_tier', 'Occasionwear', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'lingerie_tier', 'Lingerie', 'text', false, array['entry','mid','premium','luxury'], null),
  ('fashion', 'budget_comfort', 'monthly_spend_ceiling', 'Monthly spend ceiling', 'number', false, null, 'currency_units'),
  ('fashion', 'budget_comfort', 'per_item_ceiling', 'Per-item ceiling', 'number', false, null, 'currency_units'),
  ('fashion', 'budget_comfort', 'currency', 'Currency', 'text', false, null, 'iso4217'),
  ('fashion', 'budget_comfort', 'sale_behaviour', 'Sale behaviour', 'text', false, array['full_price_ok','wait_for_sale','sale_only','secondhand_first'], null),
  ('fashion', 'budget_comfort', 'splurge_category', 'Happy to splurge on', 'text', true, null, null),
  ('fashion', 'budget_comfort', 'save_category', 'Prefers to save on', 'text', true, null, null)
on conflict (domain, bucket, parameter) do update
  set label = excluded.label,
      value_type = excluded.value_type,
      is_multi = excluded.is_multi,
      allowed_values = excluded.allowed_values,
      unit = excluded.unit;

-- --- Which answers can be stored verbatim -----------------------------------
--
-- For these eight questions the option values ARE the catalog's allowed
-- values, so record_onboarding_answer() writes the attribute directly and the
-- validation trigger checks it. Everything else is deliberately left null,
-- because the two vocabularies genuinely differ and picking a translation is
-- a product decision, not a schema one:
--   S1  six skin-type options vs. five catalog skin types
--   S2  reaction frequency vs. a none..very_reactive severity scale
--   S3  onboarding says "breakouts"/"ageing", the catalog says "acne"/"fine_lines"
--   S5  a scan payload, not a single value — it fans out across the bucket
--   H3  single-select here, multi-valued chemistry_state in the catalog
--   H4  scalp behaviour between washes vs. a scalp condition
--   F2  compound — the backend splits it into size_system + top + bottom
-- Rewritten in full on every run so this list is the whole truth.
update onboarding_questions set parameter = null where parameter is not null;

update onboarding_questions q
   set parameter = m.parameter
  from (values
    ('S4', 'post_spot_recovery'),
    ('H1', 'texture_family'),
    ('H2', 'strand_thickness'),
    ('H5', 'primary_concern'),
    ('F1', 'height_cm'),
    ('F3', 'fit_issues'),
    ('F4', 'shopping_intent'),
    ('F5', 'buying_drivers')
  ) as m (question_code, parameter)
 where q.question_code = m.question_code;

alter table onboarding_questions
  drop constraint if exists onboarding_questions_parameter_fkey;
alter table onboarding_questions
  add constraint onboarding_questions_parameter_fkey
  foreign key (domain, bucket, parameter)
  references profile_parameters_catalog (domain, bucket, parameter)
  on update cascade;

-- ===========================================================================
-- 7  Profile attributes + history
--
-- The user's actual values: one row per parameter, validated against the
-- catalog, with every change recorded.
-- ===========================================================================

create table if not exists profile_attributes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles (id) on delete cascade,
  domain text not null,
  bucket text not null,
  parameter text not null,
  value jsonb not null,
  -- How sure we are, 0..1. The agent infers a lot of this from conversation,
  -- so a face-scan reading and an offhand remark shouldn't look identical.
  confidence numeric(3, 2) check (confidence >= 0 and confidence <= 1),
  source text not null default 'conversation' check (source in (
    'conversation', 'onboarding', 'manual', 'inferred',
    'face_scan', 'body_scan', 'wardrobe_scan', 'tethred_brands', 'amber'
  )),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, domain, bucket, parameter),
  foreign key (domain, bucket, parameter)
    references profile_parameters_catalog (domain, bucket, parameter)
    on update cascade on delete restrict
);

create table if not exists profile_attribute_history (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles (id) on delete cascade,
  domain text not null,
  bucket text not null,
  parameter text not null,
  old_value jsonb,
  new_value jsonb,
  source text,
  confidence numeric(3, 2),
  changed_at timestamptz not null default now()
);

create index if not exists profile_attributes_user_idx
  on profile_attributes (user_id, domain, bucket);
create index if not exists profile_attributes_value_idx
  on profile_attributes using gin (value);
create index if not exists profile_attribute_history_user_idx
  on profile_attribute_history (user_id, changed_at desc);

-- The agent writes these values from free-form conversation, so the catalog is
-- enforced rather than advisory: a value outside allowed_values is a bug worth
-- surfacing, not something to store quietly. If it ever proves too strict,
-- drop just the trigger — tables and views keep working:
--   drop trigger profile_attributes_validate on profile_attributes;
create or replace function validate_profile_attribute()
returns trigger
language plpgsql
as $$
declare
  cat record;
  bad text;
  expected text;
begin
  select value_type, is_multi, allowed_values
    into cat
    from profile_parameters_catalog
   where domain = new.domain
     and bucket = new.bucket
     and parameter = new.parameter;

  if not found then
    raise exception 'Unknown profile parameter %.%.%', new.domain, new.bucket, new.parameter;
  end if;

  if cat.is_multi then
    expected := 'array';
  else
    expected := case cat.value_type
                  when 'number' then 'number'
                  when 'boolean' then 'boolean'
                  when 'object' then 'object'
                  else 'string'
                end;
  end if;

  if jsonb_typeof(new.value) not in (expected, 'null') then
    raise exception '%.%.% expects a JSON %, got %',
      new.domain, new.bucket, new.parameter, expected, jsonb_typeof(new.value);
  end if;

  if cat.allowed_values is not null then
    if cat.is_multi then
      select string_agg(e, ', ')
        into bad
        from jsonb_array_elements_text(new.value) as e
       where e <> all (cat.allowed_values);
    elsif jsonb_typeof(new.value) = 'string' then
      select new.value #>> '{}'
        into bad
       where (new.value #>> '{}') <> all (cat.allowed_values);
    end if;

    if bad is not null then
      raise exception 'Value(s) [%] not allowed for %.%.%. Allowed: %',
        bad, new.domain, new.bucket, new.parameter,
        array_to_string(cat.allowed_values, ', ');
    end if;
  end if;

  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists profile_attributes_validate on profile_attributes;
create trigger profile_attributes_validate
  before insert or update on profile_attributes
  for each row execute function validate_profile_attribute();

create or replace function record_profile_attribute_history()
returns trigger
language plpgsql
as $$
declare
  v_user_id uuid;
  v_domain text;
  v_bucket text;
  v_parameter text;
  v_old jsonb;
  v_new jsonb;
  v_source text;
  v_confidence numeric(3, 2);
begin
  -- OLD is unassigned on INSERT and NEW is unassigned on DELETE, so each is
  -- only ever touched inside the branch where it actually exists.
  if tg_op = 'DELETE' then
    v_user_id := old.user_id;
    v_domain := old.domain;
    v_bucket := old.bucket;
    v_parameter := old.parameter;
    v_old := old.value;
    v_source := old.source;
    v_confidence := old.confidence;
  else
    v_user_id := new.user_id;
    v_domain := new.domain;
    v_bucket := new.bucket;
    v_parameter := new.parameter;
    v_new := new.value;
    v_source := new.source;
    v_confidence := new.confidence;
    if tg_op = 'UPDATE' then
      v_old := old.value;
    end if;
  end if;

  insert into profile_attribute_history (
    user_id, domain, bucket, parameter, old_value, new_value, source, confidence
  )
  values (
    v_user_id, v_domain, v_bucket, v_parameter, v_old, v_new, v_source, v_confidence
  );
  return null;
end;
$$;

drop trigger if exists profile_attributes_history on profile_attributes;
create trigger profile_attributes_history
  after insert or update or delete on profile_attributes
  for each row execute function record_profile_attribute_history();

-- ===========================================================================
-- 8  Cluster codes
--
-- Four codes per user: one per domain plus the master universal code. The
-- position catalog is the source of truth for length and allowed characters,
-- so `code` is always re-rendered rather than hand-assembled.
-- ===========================================================================

create table if not exists cluster_code_positions (
  -- 'master' isn't a real domain, so this is a check rather than an FK.
  domain text not null check (domain in ('skin', 'hair', 'fashion', 'master')),
  position int not null,
  name text not null,
  allowed_values text[],                 -- null = open set
  description text,
  primary key (domain, position)
);

create table if not exists cluster_codes (
  user_id uuid not null references profiles (id) on delete cascade,
  domain text not null check (domain in ('skin', 'hair', 'fashion', 'master')),
  -- Rendered code, one char per position, '.' where nothing is settled yet.
  -- The master code therefore starts '.....' and fills in over ~3 months.
  code text not null,
  -- {"1": "O", "2": "S", ...} — the source of truth; `code` derives from it.
  positions jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, domain)
);

-- Evidence behind each position, so a value can be explained and re-derived
-- as behaviour changes. Append-only; the spec's signal sources are the enum.
create table if not exists cluster_code_signals (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles (id) on delete cascade,
  domain text not null check (domain in ('skin', 'hair', 'fashion', 'master')),
  position int not null,
  signal_source text not null check (signal_source in (
    'onboarding', 'amber_conversation', 'tethred_brands', 'product_rating',
    'cross_domain', 'purchase_log', 'currently_using_scan', 'community',
    'age_band', 'user_update'
  )),
  value text not null,                   -- the character this signal argues for
  weight numeric(3, 2) not null default 1.00 check (weight > 0 and weight <= 1),
  note text,
  observed_at timestamptz not null default now()
);

create index if not exists cluster_code_signals_user_idx
  on cluster_code_signals (user_id, domain, position, observed_at desc);

insert into cluster_code_positions (domain, position, name, allowed_values, description) values
  -- Skin — 7 chars, displayed BIOLOGY-COMPLEXION (4+3)
  ('skin', 1, 'Oiliness', array['O','D'], 'From S1'),
  ('skin', 2, 'Sensitivity', array['S','R'], 'From S2'),
  ('skin', 3, 'Pigmentation', array['P','N'], 'From S3'),
  ('skin', 4, 'Photoaging', array['T','W'], 'Inferred from age band (Q2)'),
  ('skin', 5, 'Depth', array['A','B','C','D','E','F','G','H','I','J'], 'Monk scale, refined by face scan (S5)'),
  ('skin', 6, 'Undertone', array['C','W','N','O'], 'Derived from face scan (S5)'),
  ('skin', 7, 'Recovery', array['1','2','3'], 'From S4'),

  -- Hair — 5 chars, DPCST
  ('hair', 1, 'Density', array['F','M','T','X'], 'From H2'),
  ('hair', 2, 'Pattern', array['1','2','3','4','X'], 'From H1'),
  ('hair', 3, 'Chemistry', array['V','C','B','R','H','M'], 'From H3. Safety-critical for ingredient screening'),
  ('hair', 4, 'Scalp state', array['O','B','D','S','M'], 'From H4'),
  ('hair', 5, 'Trouble', array['D','B','F','L','S','C','M','G','N'], 'From H5'),

  -- Fashion — 5 chars, HSFIV. Positions 1 and 2 are open sets: height bands
  -- are calibrated by sizing system and size range is a compound of
  -- top+bottom, so neither has a fixed character list in the spec yet.
  ('fashion', 1, 'Height band', null, 'From F1, calibrated by sizing system'),
  ('fashion', 2, 'Size range', null, 'From F2, compound representation of top+bottom'),
  ('fashion', 3, 'Fit pattern', array['T','B','M','N'], 'Derived from the F3 selections: top-half / bottom-half / mixed / none'),
  ('fashion', 4, 'Intent', array['B','G','O','E','S','V','U'], 'From F4'),
  ('fashion', 5, 'Values dominant', array['Q','S','U','V','E','T'], 'Dominant value from F5'),

  -- Master universal — 5 chars. Populates over the first three months of
  -- active use, then keeps refining indefinitely.
  ('master', 1, 'Values orientation', array['Q','S','U','V','T','E'],
   'Quality / Sustainability / Uniqueness / Versatility / Timelessness / Experimentation'),
  ('master', 2, 'Discovery style', array['E','L','C'], 'Experimental / Loyal / Curated'),
  ('master', 3, 'Shopping cadence', array['F','C','R'], 'Frequent / Considered / Rare'),
  ('master', 4, 'Trust posture', array['I','G','C'], 'Independent / Guided / Community-led'),
  ('master', 5, 'Life stage context', array['B','E','R','T'], 'Building / Established / Refining / Transitioning')
on conflict (domain, position) do update
  set name = excluded.name,
      allowed_values = excluded.allowed_values,
      description = excluded.description;

-- Render a '.'-padded code of the right length, taking the length from the
-- position catalog so adding a position needs no change here.
create or replace function rebuild_cluster_code(p_domain text, p_positions jsonb)
returns text
language sql
stable
as $$
  -- `position` is qualified throughout: it's a keyword Postgres also uses for
  -- the position(x in y) function, so a bare reference is asking for trouble.
  select coalesce(string_agg(coalesce(p_positions ->> pos::text, '.'), '' order by pos), '')
  from generate_series(
    1,
    (select max(cp.position) from cluster_code_positions cp where cp.domain = p_domain)
  ) as pos;
$$;

-- Set one position and re-render the code. Creates the row on first write.
create or replace function set_cluster_position(
  p_user_id uuid,
  p_domain text,
  p_position int,
  p_value text
)
returns text
language plpgsql
as $$
declare
  allowed text[];
  new_code text;
  patch jsonb := jsonb_build_object(p_position::text, p_value);
begin
  select cp.allowed_values into allowed
    from cluster_code_positions cp
   where cp.domain = p_domain and cp.position = p_position;

  if not found then
    raise exception 'No cluster code position %.%', p_domain, p_position;
  end if;

  if allowed is not null and p_value <> all (allowed) then
    raise exception '% is not allowed at %.%. Allowed: %',
      p_value, p_domain, p_position, array_to_string(allowed, ', ');
  end if;

  insert into cluster_codes (user_id, domain, positions, code)
  values (p_user_id, p_domain, patch, rebuild_cluster_code(p_domain, patch))
  on conflict (user_id, domain) do update
    set positions = cluster_codes.positions || patch,
        code = rebuild_cluster_code(p_domain, cluster_codes.positions || patch),
        updated_at = now()
  returning code into new_code;

  return new_code;
end;
$$;

-- The skin code displays as BIOLOGY-COMPLEXION: OSPTEWN -> OSPT-EWN.
create or replace function format_cluster_code(p_domain text, p_code text)
returns text
language sql
immutable
as $$
  select case
    when p_domain = 'skin' and length(p_code) = 7
      then substr(p_code, 1, 4) || '-' || substr(p_code, 5, 3)
    else p_code
  end;
$$;

drop trigger if exists cluster_codes_set_updated_at on cluster_codes;
create trigger cluster_codes_set_updated_at
  before update on cluster_codes
  for each row execute function set_updated_at();

-- ===========================================================================
-- 9  Conversation + memory
-- ===========================================================================

create table if not exists conversations (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles (id) on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null,
  type text not null default 'chat' check (type in ('chat', 'voice')),
  created_at timestamptz not null default now()
);

-- Discrete durable facts, one per row: "prefers fragrance-free", "allergic to
-- lanolin". Written both by the agent's save_memory tool mid-conversation and
-- by the reflection pass afterwards, so this fills up on its own rather than
-- only when the model happens to reach for the tool.
create table if not exists memories (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles (id) on delete cascade,
  content text not null,
  -- Where it came from, so a fact the user stated in a voice call can be told
  -- apart from one inferred later by the reflection pass.
  source text not null default 'agent' check (source in ('agent', 'reflection', 'manual')),
  created_at timestamptz not null default now()
);

alter table memories add column if not exists source text not null default 'agent';
alter table memories drop constraint if exists memories_source_check;
alter table memories add constraint memories_source_check
  check (source in ('agent', 'reflection', 'manual'));

-- The rolling digest that lets the next conversation continue the last one.
-- One row per user, rewritten by each reflection pass rather than appended to:
-- what matters is the current state of the relationship, not its history.
--
-- Kept out of `memories` deliberately. That table is a list of discrete facts
-- rendered into the prompt as "[id] fact" lines for the delete_memory tool;
-- dropping a multi-sentence digest into that list would both muddy the facts
-- and let the model delete the digest by id.
create table if not exists memory_highlights (
  user_id uuid primary key references profiles (id) on delete cascade,
  -- A few sentences: who this person is, what they're working on, how the last
  -- conversation felt and where it stopped.
  highlight text not null,
  -- Anything left hanging — a product they were going to try, a trip, an
  -- event. This is what makes "how did that go?" possible on the next turn.
  open_threads text[] not null default '{}',
  last_topic text,
  -- How many conversation rows the digest has already seen. The reflection
  -- pass runs again once the table has moved past this by its threshold.
  messages_covered int not null default 0,
  source text not null default 'chat' check (source in ('chat', 'voice', 'mixed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

drop trigger if exists memory_highlights_set_updated_at on memory_highlights;
create trigger memory_highlights_set_updated_at
  before update on memory_highlights
  for each row execute function set_updated_at();

create index if not exists conversations_user_id_idx on conversations (user_id, created_at);
create index if not exists memories_user_id_idx on memories (user_id);

-- ===========================================================================
-- 10  Write helpers
-- ===========================================================================

create or replace function set_profile_attribute(
  p_user_id uuid,
  p_domain text,
  p_bucket text,
  p_parameter text,
  p_value jsonb,
  p_source text default 'conversation',
  p_confidence numeric default null
)
returns void
language sql
as $$
  insert into profile_attributes (
    user_id, domain, bucket, parameter, value, source, confidence
  )
  values (
    p_user_id, p_domain, p_bucket, p_parameter, p_value,
    coalesce(p_source, 'conversation'), p_confidence
  )
  on conflict (user_id, domain, bucket, parameter) do update
    set value = excluded.value,
        source = excluded.source,
        confidence = excluded.confidence,
        updated_at = now();
$$;

-- Upsert a whole bucket at once: p_values is {"parameter": <json value>, ...}.
-- Returns the number of parameters written.
create or replace function set_profile_bucket(
  p_user_id uuid,
  p_domain text,
  p_bucket text,
  p_values jsonb,
  p_source text default 'conversation',
  p_confidence numeric default null
)
returns integer
language plpgsql
as $$
declare
  k text;
  v jsonb;
  n integer := 0;
begin
  for k, v in select key, value from jsonb_each(p_values) loop
    perform set_profile_attribute(p_user_id, p_domain, p_bucket, k, v, p_source, p_confidence);
    n := n + 1;
  end loop;
  return n;
end;
$$;

-- The onboarding flow in one call. Always stores the raw answer, then fans it
-- out as far as the spec allows:
--   Q1-Q4  -> profiles columns
--   Q5     -> user_domains (primary domain)
--   S/H/F  -> profile_attributes, where onboarding_questions.parameter is set
--          -> cluster_codes + cluster_code_signals, for options carrying a code
-- Returns the cluster code it touched, or null if it touched none.
--
-- Deliberately NOT handled here, because the spec fixes the letter set but not
-- the mapping: skin positions 1, 2, 3 and 7; fashion positions 1, 2 and 3; and
-- the age-band-to-photoaging rule for skin position 4. Decide those in the
-- backend and call set_cluster_position() directly.
create or replace function record_onboarding_answer(
  p_user_id uuid,
  p_question_code text,
  p_answer jsonb,
  p_answer_other text default null
)
returns text
language plpgsql
as $$
declare
  q record;
  answer_text text;
  option_code text;
  result text;
begin
  select * into q from onboarding_questions where question_code = p_question_code;
  if not found then
    raise exception 'Unknown onboarding question %', p_question_code;
  end if;

  insert into onboarding_answers (user_id, question_code, answer, answer_other)
  values (p_user_id, p_question_code, p_answer, p_answer_other)
  on conflict (user_id, question_code) do update
    set answer = excluded.answer,
        answer_other = excluded.answer_other,
        answered_at = now();

  -- Only single-select answers are a bare string worth matching against options.
  answer_text := case when jsonb_typeof(p_answer) = 'string' then p_answer #>> '{}' end;

  case p_question_code
    when 'Q1' then
      update profiles set display_name = answer_text where id = p_user_id;
    when 'Q2' then
      update profiles set birthday = (p_answer #>> '{}')::date where id = p_user_id;
    when 'Q3' then
      update profiles
         set gender = answer_text,
             gender_self_describe = case when answer_text = 'self_describe' then p_answer_other end
       where id = p_user_id;
    when 'Q4' then
      update profiles
         set help_goals = coalesce(
               (select array_agg(e) from jsonb_array_elements_text(p_answer) as e),
               '{}'::text[]
             ),
             help_goals_other = p_answer_other
       where id = p_user_id;
    when 'Q5' then
      -- Demote any existing primary first: user_domains_one_primary allows
      -- only one, so re-answering Q5 would otherwise hit the unique index.
      update user_domains set is_primary = false
       where user_id = p_user_id and is_primary;

      insert into user_domains (user_id, domain, is_primary)
      values (p_user_id, answer_text, true)
      on conflict (user_id, domain) do update set is_primary = true;
    else
      -- Domain baseline. Two independent things happen here.

      -- 1. Store the value, when the answer can go in as-is. The validation
      --    trigger on profile_attributes checks it against the catalog, so a
      --    bad mapping raises rather than storing junk.
      if q.parameter is not null then
        perform set_profile_attribute(
          p_user_id, q.domain, q.bucket, q.parameter, p_answer, 'onboarding'
        );
      end if;

      -- 2. Lock the cluster position, if this option carries a character.
      if answer_text is not null and array_length(q.locks_positions, 1) = 1 then
        select opt ->> 'code'
          into option_code
          from jsonb_array_elements(q.options) as opt
         where opt ->> 'value' = answer_text;

        if option_code is not null then
          result := set_cluster_position(
            p_user_id, q.domain, q.locks_positions[1], option_code
          );
          insert into cluster_code_signals
            (user_id, domain, position, signal_source, value, note)
          values
            (p_user_id, q.domain, q.locks_positions[1], 'onboarding', option_code, p_question_code);
        end if;
      end if;
  end case;

  return result;
end;
$$;

-- ===========================================================================
-- 11  Read views
-- ===========================================================================

-- The profile as the app wants it: identifier, general onboarding, derived
-- age band, primary domain.
create or replace view user_overview as
select
  p.id as user_id,
  p.identifier,
  p.display_name,
  p.birthday,
  tethr_age_band(p.birthday) as age_band,
  p.gender,
  p.gender_self_describe,
  p.help_goals,
  p.help_goals_other,
  (select ud.domain from user_domains ud where ud.user_id = p.id and ud.is_primary) as primary_domain,
  coalesce(
    (select array_agg(ud.domain order by d.sort_order)
       from user_domains ud join domains d on d.domain = ud.domain
      where ud.user_id = p.id),
    '{}'::text[]
  ) as active_domains,
  p.location_permission,
  p.location_city,
  p.location_country,
  p.onboarding_completed_at,
  p.data,
  p.created_at
from profiles p;

-- Everything shown on the home screen, ID card and wallet pass.
create or replace view tethr_id_card as
select
  p.id as user_id,
  p.identifier,
  p.display_name,
  format_cluster_code('skin', skin.code) as skin_cluster_code,
  hair.code as hair_cluster_code,
  fashion.code as fashion_cluster_code,
  coalesce(master.code, rebuild_cluster_code('master', '{}'::jsonb)) as master_cluster_code
from profiles p
left join cluster_codes skin    on skin.user_id = p.id    and skin.domain = 'skin'
left join cluster_codes hair    on hair.user_id = p.id    and hair.domain = 'hair'
left join cluster_codes fashion on fashion.user_id = p.id and fashion.domain = 'fashion'
left join cluster_codes master  on master.user_id = p.id  and master.domain = 'master';

-- How far through onboarding a user is: the 5 general questions plus the
-- baseline for every domain they've unlocked.
create or replace view onboarding_progress as
select
  p.id as user_id,
  count(q.question_code)::int as total_questions,
  count(a.id)::int as answered_questions,
  array_remove(array_agg(case when a.id is null then q.question_code end), null) as unanswered,
  p.onboarding_completed_at
from profiles p
join onboarding_questions q
  on q.domain is null
  or exists (select 1 from user_domains ud where ud.user_id = p.id and ud.domain = q.domain)
left join onboarding_answers a
  on a.user_id = p.id and a.question_code = q.question_code
group by p.id, p.onboarding_completed_at;

-- The single question to ask next: general questions first, then the domain
-- baseline in order.
create or replace view onboarding_next_question as
select distinct on (p.id)
  p.id as user_id,
  q.question_code,
  q.domain,
  q.prompt,
  q.helper_text,
  q.input_type,
  q.max_selections,
  q.options
from profiles p
join onboarding_questions q
  on q.domain is null
  or exists (select 1 from user_domains ud where ud.user_id = p.id and ud.domain = q.domain)
left join onboarding_answers a
  on a.user_id = p.id and a.question_code = q.question_code
where a.id is null
order by p.id, (q.domain is not null), q.sort_order;

-- One row per user/domain/bucket, parameters collapsed into a single object.
create or replace view profile_bucket_data as
select
  a.user_id,
  a.domain,
  a.bucket,
  jsonb_object_agg(a.parameter, a.value) as data,
  count(*)::int as filled_parameters,
  max(a.updated_at) as updated_at
from profile_attributes a
group by a.user_id, a.domain, a.bucket;

-- The whole profile as one nested object: {"skin": {"skin_type": {...}, ...}}.
create or replace view profile_full as
select
  d.user_id,
  jsonb_object_agg(d.domain, d.buckets) as data
from (
  select user_id, domain, jsonb_object_agg(bucket, data) as buckets
  from profile_bucket_data
  group by user_id, domain
) d
group by d.user_id;

-- How full each bucket is — drives "what should I ask about next".
create or replace view profile_completeness as
select
  p.id as user_id,
  b.domain,
  b.bucket,
  b.label,
  coalesce(f.filled, 0)::int as filled_parameters,
  t.total::int as total_parameters,
  round(100.0 * coalesce(f.filled, 0) / nullif(t.total, 0))::int as percent_complete
from profiles p
cross join profile_buckets_catalog b
left join lateral (
  select count(*) as filled
  from profile_attributes a
  where a.user_id = p.id and a.domain = b.domain and a.bucket = b.bucket
) f on true
join lateral (
  select count(*) as total
  from profile_parameters_catalog pc
  where pc.domain = b.domain and pc.bucket = b.bucket
) t on true;

-- Everything still unknown about a user, in catalog order, with the allowed
-- values so the agent knows what a valid answer looks like.
create or replace view profile_missing_parameters as
select
  p.id as user_id,
  pc.domain,
  pc.bucket,
  pc.parameter,
  pc.label,
  pc.value_type,
  pc.is_multi,
  pc.allowed_values,
  pc.id as catalog_order
from profiles p
cross join profile_parameters_catalog pc
where not exists (
  select 1
  from profile_attributes a
  where a.user_id = p.id
    and a.domain = pc.domain
    and a.bucket = pc.bucket
    and a.parameter = pc.parameter
);

-- ===========================================================================
-- 12  Row level security
--
-- The backend talks to Supabase with the service role key, which bypasses RLS
-- entirely, so these policies are defense in depth — they only matter if a
-- client ever queries these tables directly. Reference data is world-readable;
-- user data is owner-only; derived data is read-only to clients.
-- ===========================================================================

alter table domains enable row level security;
alter table profiles enable row level security;
alter table user_domains enable row level security;
alter table onboarding_questions enable row level security;
alter table onboarding_answers enable row level security;
alter table profile_buckets_catalog enable row level security;
alter table profile_parameters_catalog enable row level security;
alter table profile_attributes enable row level security;
alter table profile_attribute_history enable row level security;
alter table cluster_code_positions enable row level security;
alter table cluster_codes enable row level security;
alter table cluster_code_signals enable row level security;
alter table conversations enable row level security;
alter table memories enable row level security;
alter table memory_highlights enable row level security;

-- Reference data: readable by anyone, writable by nobody but the service role.
drop policy if exists "Domains are readable" on domains;
create policy "Domains are readable" on domains for select using (true);

drop policy if exists "Questions are readable" on onboarding_questions;
create policy "Questions are readable" on onboarding_questions for select using (true);

drop policy if exists "Bucket catalog is readable" on profile_buckets_catalog;
create policy "Bucket catalog is readable" on profile_buckets_catalog for select using (true);

drop policy if exists "Parameter catalog is readable" on profile_parameters_catalog;
create policy "Parameter catalog is readable" on profile_parameters_catalog for select using (true);

drop policy if exists "Cluster positions are readable" on cluster_code_positions;
create policy "Cluster positions are readable" on cluster_code_positions for select using (true);

-- User data: owner only.
drop policy if exists "Users manage their own profile" on profiles;
create policy "Users manage their own profile" on profiles
  for all using (auth.uid() = id) with check (auth.uid() = id);

drop policy if exists "Users manage their own domains" on user_domains;
create policy "Users manage their own domains" on user_domains
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Users manage their own answers" on onboarding_answers;
create policy "Users manage their own answers" on onboarding_answers
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Users manage their own attributes" on profile_attributes;
create policy "Users manage their own attributes" on profile_attributes
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Users manage their own conversations" on conversations;
create policy "Users manage their own conversations" on conversations
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Users manage their own memories" on memories;
create policy "Users manage their own memories" on memories
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Derived and audit data: readable by the owner, written only by triggers and
-- the service role.
drop policy if exists "Users read their own attribute history" on profile_attribute_history;
create policy "Users read their own attribute history" on profile_attribute_history
  for select using (auth.uid() = user_id);

drop policy if exists "Users read their own cluster codes" on cluster_codes;
create policy "Users read their own cluster codes" on cluster_codes
  for select using (auth.uid() = user_id);

drop policy if exists "Users read their own cluster signals" on cluster_code_signals;
create policy "Users read their own cluster signals" on cluster_code_signals
  for select using (auth.uid() = user_id);

-- The highlight is generated, never user-authored, so clients only read it.
drop policy if exists "Users read their own memory highlight" on memory_highlights;
create policy "Users read their own memory highlight" on memory_highlights
  for select using (auth.uid() = user_id);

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

-- ===========================================================================
-- Post-run sanity checks. Uncomment to verify a fresh build.
-- ===========================================================================

-- select count(*) as domains from domains;                          -- 3
-- select count(*) as questions from onboarding_questions;           -- 20
-- select count(*) as buckets from profile_buckets_catalog;          -- 18
-- select count(*) as parameters from profile_parameters_catalog;
-- select domain, count(*) from cluster_code_positions group by domain order by domain;
-- select rebuild_cluster_code('skin', '{}'::jsonb) as empty_skin_code;   -- .......
-- select rebuild_cluster_code('master', '{}'::jsonb) as empty_master;    -- .....
