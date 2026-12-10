-- bb2dash :: db/tests/local/phase29_standin.sql
-- TEST ONLY, never a migration. The smallest Supabase-shaped base that Phase 29's 250-252 (and Phase 30's
-- 260, which they call) need, for a plain local Postgres (16 or 17) with no Supabase image:
--   roles anon / authenticated / service_role, schema auth with auth.users and the current auth.uid()
--   (reads request.jwt.claims, as on a real project), schema extensions with pgcrypto, and public.terms in
--   001's shape. Run by scripts/phase29-localdb.sh, which applies 260 and 250-252 on top, then the test.
-- Once Phase 28's full-chain script lands, run 250-252 on that chain instead.

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create schema if not exists auth;
grant usage on schema auth to anon, authenticated, service_role;
create table if not exists auth.users (
  id uuid primary key default gen_random_uuid(),
  email text,
  aud text,
  role text
);
create or replace function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant usage on schema public, extensions to anon, authenticated, service_role;

create table if not exists public.terms (
  id text primary key, name text not null, start_date date not null, end_date date not null, notes text
);

insert into auth.users (id, email, aud, role) values
  ('00000000-0000-4000-8000-0000000000a1', 'emstacho@syr.edu', 'authenticated', 'authenticated'),
  ('00000000-0000-4000-8000-0000000000f1', 'fake-student-1@test.invalid', 'authenticated', 'authenticated'),
  ('00000000-0000-4000-8000-0000000000b1', 'student-b@test.invalid', 'authenticated', 'authenticated')
on conflict (id) do nothing;

-- Phase 28's shape (tenancy contract v1 §6) for the two tables 253 reads: uuid course ids with a text code,
-- owner_id on both, children referencing (owner_id, id). Only the columns 253 uses.
create table if not exists public.courses (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users (id) on delete cascade,
  code text not null,
  unique (owner_id, id)
);
create table if not exists public.assignments (
  id text primary key,
  owner_id uuid not null references auth.users (id) on delete cascade,
  course_id uuid not null,
  title text not null,
  due_at timestamptz, due_date date, event_start timestamptz, event_end timestamptz,
  foreign key (owner_id, course_id) references public.courses (owner_id, id)
);
