-- bb2dash :: db/tests/stubs/phase32_after_249.sql
-- NOT a migration and never applied to prod. A minimal stand-in for the schema as it is after
-- migrations 230 to 249, for proving 280 on a plain local Postgres when the full chain cannot be
-- replayed (scripts/archive-localdb/run.sh says why). It holds only what 280 and its unit touch:
-- the roles, auth.users and auth.uid(), private.acting_owner() and the act_for helpers, profiles,
-- terms, term_enrollments and v_my_terms (248's statements, verbatim), a cut-down courses, and
-- sync_crawl_scope() (248's body, verbatim, owned by tenant_job).
--
-- Run as the cluster superuser. It creates `postgres` as Supabase has it: NOT a superuser, the owner
-- of everything in public and private, holding tenant_job WITH SET only (247). 280 is then applied as
-- `postgres`, so its "replace a function tenant_job owns" step is exercised for real.

create role postgres login createrole createdb nosuperuser password 'postgres';
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create role sync_runner nologin;
create role db_test_runner nologin;
create role tenant_job nologin noinherit nobypassrls;
grant anon, authenticated, service_role, sync_runner, db_test_runner to postgres;
grant tenant_job to postgres with set true, inherit false;

create schema auth;
create table auth.users (id uuid primary key, email text, aud text, role text, raw_user_meta_data jsonb);
create function auth.uid() returns uuid language sql stable as $f$
  select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
                  (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid
$f$;
grant usage on schema auth to postgres, authenticated, service_role;
grant select, insert, delete, references on auth.users to postgres;
grant execute on function auth.uid() to postgres, authenticated, service_role;

create schema private authorization postgres;
alter schema public owner to postgres;
grant all on database :"DBNAME" to postgres;

set role postgres;

revoke all on schema private from public;
grant usage on schema private to authenticated, service_role, db_test_runner, tenant_job;
grant usage on schema public to anon, authenticated, service_role, sync_runner, db_test_runner, tenant_job;

-- 240 (the bridge is off, as after 249: no app_owner() fallback)
create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  is_operator boolean not null default false,
  created_at timestamptz not null default now());

-- 240's sign-up trigger, cut down: every account gets a profile; the invite code and the bridge are
-- accepted and not checked (the unit writes them the way the real chain needs).
create table public.invite_codes (code text primary key, max_uses int not null default 1);
create table public.tenancy_settings (id boolean primary key default true check (id), single_tenant_bridge boolean not null);
insert into public.tenancy_settings (single_tenant_bridge) values (false);
create function private.on_auth_user_created() returns trigger
  language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, is_operator)
  values (new.id, not exists (select 1 from public.profiles));
  return new;
end $$;
reset role;
grant trigger on auth.users to postgres;
set role postgres;
create trigger bb2dash_on_auth_user_created after insert on auth.users
  for each row execute function private.on_auth_user_created();

create function private.acting_owner() returns uuid
  language sql stable security definer set search_path = '' as $$
  select coalesce(auth.uid(), nullif(current_setting('bb2dash.acting_owner', true), '')::uuid)
$$;
revoke all on function private.acting_owner() from public, anon;
grant execute on function private.acting_owner() to authenticated, service_role, tenant_job, db_test_runner;

create function private.act_for(p_owner uuid) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from auth.users u where u.id = p_owner) then
    raise exception 'act_for: no account %', p_owner using errcode = '42704';
  end if;
  perform set_config('bb2dash.acting_owner', p_owner::text, true);
end $$;
revoke all on function private.act_for(uuid) from public, anon, authenticated;

-- 247
create function private.operator_id() returns uuid
  language sql stable security definer set search_path = '' as $$
  select p.id from public.profiles p where p.is_operator order by p.created_at, p.id limit 1
$$;
create function private.act_for_operator() returns void
  language plpgsql security definer set search_path = '' as $$
declare v uuid := private.operator_id();
begin
  if v is null then
    raise exception 'act_for_operator: no operator account' using errcode = '42704';
  end if;
  perform private.act_for(v);
end $$;
revoke all on function private.operator_id() from public, anon, authenticated;
revoke all on function private.act_for_operator() from public, anon, authenticated;
grant execute on function private.act_for_operator() to tenant_job;

-- 001, 230 (terms as 248 leaves it: the shared school calendar, no per-account state)
create table public.terms (
  id text primary key,
  name text not null,
  start_date date not null,
  end_date date not null,
  bb_term_name text,
  bb_term_code text,
  constraint terms_dates_check check (end_date > start_date));
alter table public.terms enable row level security;
create policy terms_read on public.terms for select to authenticated using (true);
create policy terms_tenant_job_read on public.terms for select to tenant_job using (true);
grant select on public.terms to authenticated, tenant_job, db_test_runner;

-- courses, cut down to the columns 280 reads; the key is 246's (owner_id, id)
create table public.courses (
  owner_id uuid not null default private.acting_owner() references auth.users (id) on delete cascade,
  id text not null,
  term_id text not null references public.terms (id),
  parent_course_id text,
  bb_course_id text not null,
  subject text not null,
  number text not null,
  section text not null,
  title_bb text not null,
  title_short text not null,
  credits numeric,
  provisioning text not null default 'bound' check (provisioning in ('expected', 'bound')),
  primary key (owner_id, id));
alter table public.courses enable row level security;
create policy courses_owner_all on public.courses for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy courses_tenant_job on public.courses for all to tenant_job
  using (owner_id = (select private.acting_owner())) with check (owner_id = (select private.acting_owner()));
grant select, insert, update, delete on public.courses to authenticated, tenant_job;
grant select on public.courses to db_test_runner;

-- 248, section 1, verbatim
create table public.term_enrollments (
  owner_id     uuid not null default private.acting_owner() references auth.users (id) on delete cascade,
  term_id      text not null references public.terms (id),
  status       text not null default 'planned' check (status in ('planned', 'active', 'archived')),
  activated_at timestamptz,
  archived_at  timestamptz,
  created_at   timestamptz not null default now(),
  primary key (owner_id, term_id)
);
create unique index term_enrollments_one_active on public.term_enrollments (owner_id) where status = 'active';
create index term_enrollments_term_idx on public.term_enrollments (term_id);

alter table public.term_enrollments enable row level security;
create policy term_enrollments_owner_select on public.term_enrollments for select to authenticated
  using (owner_id = (select auth.uid()));
create policy term_enrollments_owner_insert on public.term_enrollments for insert to authenticated
  with check (owner_id = (select auth.uid()));
create policy term_enrollments_owner_update on public.term_enrollments for update to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy term_enrollments_tenant_job on public.term_enrollments for all to tenant_job
  using (owner_id = (select private.acting_owner())) with check (owner_id = (select private.acting_owner()));
revoke all on public.term_enrollments from public, anon;
grant select, insert, update on public.term_enrollments to authenticated;
grant select, insert, update, delete on public.term_enrollments to tenant_job;
grant select on public.term_enrollments to db_test_runner;

create view public.v_my_terms with (security_invoker = on) as
select t.id, t.name, t.start_date, t.end_date, e.status, t.bb_term_name, t.bb_term_code,
       e.activated_at, e.archived_at
  from public.terms t
  join public.term_enrollments e on e.term_id = t.id;
revoke all on public.v_my_terms from public, anon;
grant select on public.v_my_terms to authenticated, tenant_job, db_test_runner;

-- 248, activate_term, verbatim
create or replace function public.activate_term(p_term_id text)
  returns text
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_status text;
begin
  select e.status into v_status from term_enrollments e where e.term_id = p_term_id for update;
  if not found then
    raise exception 'activate_term: no term %', p_term_id using errcode = '22023';
  end if;
  if v_status = 'active' then
    return p_term_id;
  end if;
  if v_status = 'archived' then
    raise exception 'activate_term: % is archived', p_term_id using errcode = '55000';
  end if;
  update term_enrollments set status = 'archived', archived_at = now() where status = 'active';
  update term_enrollments set status = 'active', activated_at = now() where term_id = p_term_id;
  return p_term_id;
end $$;
revoke all on function public.activate_term(text) from public, anon;
grant execute on function public.activate_term(text) to authenticated, db_test_runner;

-- 248, sync_crawl_scope, verbatim
create function public.sync_crawl_scope() returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
begin
  -- 248: the operator's planned and active terms (the sync container is the operator's, 247).
  perform private.act_for_operator();
  -- since = the earliest start minus 23 days, until = the latest end plus 31 days, at 04:00Z (New
  -- York midnight in EDT): for FALL26 alone exactly the window the crawler had hard-coded
  -- (2026-08-01 to 2027-01-15).
  return (
    select jsonb_build_object(
      'terms', coalesce(jsonb_agg(t.bb_term_name order by t.start_date), '[]'::jsonb),
      'since', to_char(min(t.start_date) - 23, 'YYYY-MM-DD') || 'T04:00:00.000Z',
      'until', to_char(max(t.end_date) + 31, 'YYYY-MM-DD') || 'T04:00:00.000Z')
      from terms t
      join term_enrollments e on e.term_id = t.id
     where e.status in ('planned', 'active') and t.bb_term_name is not null);
end $$;
comment on function public.sync_crawl_scope() is
  'What the sync crawls: the operator''s planned and active terms by Blackboard term name, and the date window around them (230, 248).';
revoke all on function public.sync_crawl_scope() from public, anon, authenticated;
grant execute on function public.sync_crawl_scope() to sync_runner, service_role, db_test_runner;
-- ALTER ... OWNER needs CREATE on the schema for the new owner (as in 247); taken back below.
grant create on schema public to tenant_job;
alter function public.sync_crawl_scope() owner to tenant_job;

revoke create on schema public from tenant_job;

reset role;

-- The operator (Stack), with the fixed uid scripts/tenancy-localdb/up.sh gives him.
insert into auth.users (id, email, aud, role)
values ('00000000-0000-0000-0000-0000000000a1', 'emstacho@syr.edu', 'authenticated', 'authenticated');
