-- bb2dash :: db/tests/local/phase30_standin.sql
-- TEST ONLY, never a migration. A minimal stand-in for what Phase 30's block (260-263) needs from earlier
-- blocks, so 260-263 can be proved on a bare supabase/postgres:17.6.1.054 container before Phase 28's
-- full-chain script (scripts/tenancy-localdb.sh) lands:
--   * public.app_owner()                      (020; here: the uid of a fixed operator test user)
--   * role workspace_runner                   (142)
--   * workspace_conversations / _requests / _conversation_state with the columns 263 reads, and the
--     owner_id Phase 28 adds (tenancy contract v1, section 4).
-- Once Phase 28's script exists, run 260-263 on top of the real chain instead and delete nothing here.

insert into auth.users (id, email, aud, role)
values ('00000000-0000-4000-8000-0000000000a1', 'operator@test.invalid', 'authenticated', 'authenticated'),
       ('00000000-0000-4000-8000-0000000000b1', 'student-b@test.invalid', 'authenticated', 'authenticated'),
       ('00000000-0000-4000-8000-0000000000c1', 'student-c@test.invalid', 'authenticated', 'authenticated')
on conflict (id) do nothing;

create or replace function public.app_owner() returns uuid language sql stable as
$$ select '00000000-0000-4000-8000-0000000000a1'::uuid $$;

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'workspace_runner') then
    create role workspace_runner login noinherit nobypassrls;
  end if;
  if not pg_has_role(current_user, 'workspace_runner', 'member') then
    grant workspace_runner to postgres;
  end if;
end $$;

create table if not exists public.workspace_conversations (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text not null default 'New conversation'
);
create table if not exists public.workspace_messages (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users (id) on delete cascade,
  conversation_id uuid not null references public.workspace_conversations (id) on delete cascade,
  role text not null,
  content text not null default ''
);
create table if not exists public.workspace_requests (
  id bigint generated always as identity primary key,
  owner_id uuid not null references auth.users (id) on delete cascade,
  conversation_id uuid not null references public.workspace_conversations (id) on delete cascade,
  user_message_id uuid not null references public.workspace_messages (id) on delete cascade,
  state text not null default 'queued',
  claimed_by text
);
create table if not exists public.workspace_conversation_state (
  conversation_id uuid primary key references public.workspace_conversations (id) on delete cascade,
  owner_id uuid references auth.users (id) on delete cascade,
  job_claimed_by text,
  job_claimed_at timestamptz
);
revoke all on public.workspace_conversations, public.workspace_messages, public.workspace_requests, public.workspace_conversation_state
  from public, anon, authenticated, service_role, workspace_runner;

-- The bare image ships the pre-2022 auth.uid() (request.jwt.claim.sub only). Supabase's auth service
-- replaces it on a real project with the form below, which also reads request.jwt.claims; install that
-- form so tests that set request.jwt.claims behave as on prod. The auth schema belongs to supabase_admin:
-- run this one statement as supabase_admin (the image's password is POSTGRES_PASSWORD).
create or replace function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;
