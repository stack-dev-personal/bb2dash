-- bb2dash :: 248_tenant_terms_and_rpcs.sql
-- Phase 28, second half (tenancy). Per-account term state, Phase 27's term functions for any
-- account, and the functions a signed-in user calls that still refused everyone but Stack.
--
-- 1. TERMS (D-7, agreed with Phase 27 on 2026-12-10). `terms` stays the school calendar every
--    student shares (id = Blackboard term code, dates, Blackboard term name; the operator writes it).
--    Whether a term is planned, active or archived is each account's own: `term_enrollments`
--    (owner_id, term_id, status, activated_at, archived_at), one active term per account. 230's
--    terms.status, activated_at and archived_at move there (Stack's values copied) and are dropped.
--    The web reads a student's terms from `v_my_terms` (same columns as 230's terms).
-- 2. Phase 27's functions follow: onboard_term enrolls the caller (and, for the operator only,
--    writes the calendar row); activate_term and provision_course read the caller's enrollment;
--    sync_crawl_scope() is the operator's terms (the sync container is the operator's, 247).
--    onboard_from_memberships (Phase 27's 232) stands a new term up for the account whose crawl it
--    is: the calendar row only when the school calendar lacks it (season dates, estimated), then that
--    account's planned enrollment and courses.
-- 3. workspace_ask_with, workspace_document_delete, workspace_upload_register and
--    workspace_upload_retry served Stack alone. They now serve any signed-in account, for its own
--    rows: they run as tenant_job (247), under row security for the caller.
-- 4. Google Calendar push stays the operator's (intake Q7: other accounts get an .ics feed,
--    Phase 29): calendar_push_now and calendar_push_tick read and write the operator's settings row
--    only, and the tick acts for the operator. inbox_accept_question (the acceptance helper) stays
--    operator-only, unchanged.
-- 5-7. What the service-key code needs to read one account once 249 turns the bridge off, added
--    here so that it can be deployed and rebuilt against this file before 249 (brief 128, section
--    6): inbox_apply_act (F-1, the apply worker), search_files, materials_text, materials_courses,
--    workspace_search_for_request, workspace_attachment_read_for_request (F-2) and
--    calendar_push_desired (F-3). With the bridge on they read the one account, as today.

-- ---------------------------------------------------------------------------------------------
-- 1. term_enrollments
-- ---------------------------------------------------------------------------------------------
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
comment on table public.term_enrollments is
  'One row per account and term it has onboarded: planned (entered ahead of Blackboard, crawled for its shells), active (the term the planner shows, one at most), archived (read-only history, no longer crawled). The school calendar itself is terms (248).';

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

-- Stack's term state, as 230 left it on terms.
insert into public.term_enrollments (owner_id, term_id, status, activated_at, archived_at)
select p.id, t.id, t.status, t.activated_at, t.archived_at
  from public.terms t cross join public.profiles p
 where p.is_operator;

alter table public.terms drop column status, drop column activated_at, drop column archived_at;

create view public.v_my_terms with (security_invoker = on) as
select t.id, t.name, t.start_date, t.end_date, e.status, t.bb_term_name, t.bb_term_code,
       e.activated_at, e.archived_at, t.dates_estimated
  from public.terms t
  join public.term_enrollments e on e.term_id = t.id;
comment on view public.v_my_terms is
  'The signed-in account''s terms: the school calendar row with that account''s status (248). Replaces reading terms.status (230). dates_estimated is the calendar row''s (232).';
revoke all on public.v_my_terms from public, anon;
grant select on public.v_my_terms to authenticated, tenant_job, db_test_runner;

-- ---------------------------------------------------------------------------------------------
-- 2. Phase 27's term functions, per account
-- ---------------------------------------------------------------------------------------------
create or replace function private.caller_uid() returns uuid
  language sql stable security definer set search_path = '' as $$ select auth.uid() $$;
comment on function private.caller_uid() is
  'auth.uid() for functions owned by tenant_job, which may not read the auth schema (248).';
revoke all on function private.caller_uid() from public, anon, authenticated, service_role;
grant execute on function private.caller_uid() to tenant_job;

create or replace function public.onboard_term(p_code text, p_name text, p_start date, p_end date)
  returns text
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_code text := upper(btrim(coalesce(p_code, '')));
  v_name text := btrim(coalesce(p_name, ''));
  v_status text;
begin
  if v_code !~ '^[A-Z]{4,8}[0-9]{2}$' then
    raise exception 'onboard_term: term code % is not like SPRING27', p_code using errcode = '22023';
  end if;
  if v_name = '' or length(v_name) > 40 then
    raise exception 'onboard_term: the term name must be 1 to 40 characters' using errcode = '22023';
  end if;
  if p_start is null or p_end is null or p_end <= p_start then
    raise exception 'onboard_term: the term must end after it starts' using errcode = '22023';
  end if;

  select e.status into v_status from term_enrollments e where e.term_id = v_code;
  if v_status = 'archived' then
    raise exception 'onboard_term: % is archived', v_code using errcode = '55000';
  end if;

  -- The school calendar is the operator's to write (243's terms policies). Anyone else onboards a
  -- term the calendar already holds.
  if exists (select 1 from profiles p where p.id = auth.uid() and p.is_operator)
     or auth.uid() is null then   -- a job or test session (no user): row security decides
    insert into terms (id, name, start_date, end_date, bb_term_name, bb_term_code)
    values (v_code, v_name, p_start, p_end, v_name, v_code)
    on conflict (id) do update
       set name = excluded.name, start_date = excluded.start_date, end_date = excluded.end_date,
           bb_term_name = excluded.bb_term_name;
  elsif not exists (select 1 from terms t where t.id = v_code) then
    raise exception 'onboard_term: % is not in the school calendar yet', v_code using errcode = '22023';
  end if;

  insert into term_enrollments (term_id) values (v_code) on conflict do nothing;
  return v_code;
end $$;
comment on function public.onboard_term(text, text, date, date) is
  'Onboard a term for the caller: a planned enrollment; the operator also creates or corrects the school calendar row. SECURITY INVOKER; refuses a term the caller archived (230, 248).';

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
comment on function public.activate_term(text) is
  'Make one of the caller''s planned terms the active one; the term active before it is archived (no longer crawled, kept read-only). SECURITY INVOKER; row security makes it the caller''s (230, 248).';

drop function public.sync_crawl_scope();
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

-- ---------------------------------------------------------------------------------------------
-- 2b. an upload's object key: u/<account>/<sha256> from now on (D-6), u/<sha256> for the uploads made
-- before (the operator's). The web builds the same key (workspace-upload-rules.ts, storageKeyFor).
-- ---------------------------------------------------------------------------------------------
alter table public.workspace_documents drop constraint workspace_documents_upload_hash_key,
  add constraint workspace_documents_upload_hash_key check (
    (kind = 'upload' and coalesce(sha256 ~ '^[0-9a-f]{64}$', false)
     and coalesce(storage_key = 'u/' || sha256 or storage_key = 'u/' || owner_id::text || '/' || sha256, false))
    or (kind = 'memory' and sha256 is null and storage_key is null));

-- ---------------------------------------------------------------------------------------------
-- 3 and 4. provision_course; the Workspace calls per account; Google push the operator's
-- (bodies from pg_get_functiondef after 247, changes marked 248)
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.provision_course(p_term_id text, p_subject text, p_number text, p_section text, p_title text, p_kind course_kind DEFAULT 'lecture'::course_kind, p_credits numeric DEFAULT NULL::numeric, p_location text DEFAULT NULL::text, p_schedule_text text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_term    record;
  v_subject text := upper(btrim(coalesce(p_subject, '')));
  v_number  text := upper(btrim(coalesce(p_number, '')));
  v_section text := upper(btrim(coalesce(p_section, '')));
  v_title   text := btrim(coalesce(p_title, ''));
  v_code    text;
  v_id      text;
  v_have    record;
begin
  -- 248: the caller's own enrollment carries the status; a term the caller has not onboarded is no term.
  select t.id, e.status, t.bb_term_code into v_term
    from terms t join term_enrollments e on e.term_id = t.id
   where t.id = p_term_id;
  if not found then
    raise exception 'provision_course: no term %', p_term_id using errcode = '22023';
  end if;
  if v_term.status = 'archived' then
    raise exception 'provision_course: % is archived', p_term_id using errcode = '55000';
  end if;
  if v_subject !~ '^[A-Z]{2,4}$' or v_number !~ '^[0-9]{3}[A-Z]?$' or v_section !~ '^[A-Z0-9]{1,6}$' then
    raise exception 'provision_course: % % % is not like IST 445 M001', p_subject, p_number, p_section
      using errcode = '22023';
  end if;
  if v_title = '' or length(v_title) > 120 then
    raise exception 'provision_course: the title must be 1 to 120 characters' using errcode = '22023';
  end if;

  v_code := course_bb_code(v_subject, v_number, v_section, v_term.bb_term_code);

  select id, provisioning into v_have from courses where bb_course_id = v_code;
  if found then
    if v_have.provisioning = 'expected' then
      update courses
         set title_bb = v_title, title_short = v_title, kind = coalesce(p_kind, 'lecture'),
             credits = p_credits, location = nullif(btrim(p_location), ''),
             schedule_text = nullif(btrim(p_schedule_text), '')
       where id = v_have.id;
    end if;
    return v_have.id;   -- a bound course is Blackboard's now; entering it again changes nothing
  end if;

  -- The id the app shows in links: IST.445 as before; a second shell of one number in the same term
  -- takes its kind (GEO.103.recitation, the Fall pattern); a number taken in another term takes the
  -- term code (IST.445.SPRING27).
  v_id := v_subject || '.' || v_number;
  if exists (select 1 from courses c where c.id = v_id) then
    if exists (select 1 from courses c where c.id = v_id and c.term_id = v_term.id)
       and coalesce(p_kind, 'lecture') <> 'lecture'
       and not exists (select 1 from courses c where c.id = v_id || '.' || p_kind::text) then
      v_id := v_id || '.' || p_kind::text;
    else
      v_id := v_id || '.' || v_term.bb_term_code;
    end if;
  end if;
  if exists (select 1 from courses c where c.id = v_id) then
    v_id := v_subject || '.' || v_number || '.' || v_section || '.' || v_term.bb_term_code;
  end if;

  insert into courses (id, term_id, bb_course_id, subject, number, section, title_bb, title_short,
                       kind, credits, location, schedule_text, provisioning, source)
  values (v_id, v_term.id, v_code, v_subject, v_number, v_section, v_title, v_title,
          coalesce(p_kind, 'lecture'), p_credits, nullif(btrim(p_location), ''),
          nullif(btrim(p_schedule_text), ''), 'expected', 'manual');
  return v_id;
end $function$;

-- 232's onboard_from_memberships, per account (248). A crawl's memberships name the account's own
-- shells; the term they belong to is the school's. So: the calendar row is written only when the
-- calendar lacks it, through private.calendar_term_estimate (code and season dates, never a name a
-- crawl could choose), and everything else is the crawling account's: its enrollment (planned) and
-- its courses. "Newer than every term" is newer than every term that account has.
create or replace function private.calendar_term_estimate(p_code text, p_term_name text)
  returns void
  language plpgsql security definer set search_path = '' as $$
declare
  v_code   text := upper(btrim(coalesce(p_code, '')));
  v_season text;
  v_year   int;
  v_name   text;
begin
  if public.bb_term_ordinal(v_code) is null then
    raise exception 'calendar_term_estimate: % is not a term code', p_code using errcode = '22023';
  end if;
  v_season := regexp_replace(v_code, '[0-9]+$', '');
  v_year := 2000 + right(v_code, 2)::int;
  -- Blackboard's term name when it is the plain "Spring 2027" this code means; else built from the code.
  v_name := case when btrim(coalesce(p_term_name, '')) = initcap(v_season) || ' ' || v_year
                 then btrim(p_term_name) else initcap(v_season) || ' ' || v_year end;
  insert into public.terms (id, name, start_date, end_date, bb_term_name, bb_term_code, dates_estimated, notes)
  values (v_code, v_name,
          case v_season when 'WINTER' then make_date(v_year - 1, 12, 20) when 'SPRING' then make_date(v_year, 1, 12)
                        when 'SUMMER' then make_date(v_year, 5, 18) else make_date(v_year, 8, 24) end,
          case v_season when 'WINTER' then make_date(v_year, 1, 16) when 'SPRING' then make_date(v_year, 5, 9)
                        when 'SUMMER' then make_date(v_year, 8, 14) else make_date(v_year, 12, 16) end,
          v_name, v_code, true,
          'Created from Blackboard''s course list (232); dates estimated from the season.')
  on conflict (id) do nothing;
end $$;
comment on function private.calendar_term_estimate(text, text) is
  'Add a term the school calendar lacks, from its code: the season''s usual dates, marked estimated; never changes a row (248, for onboard_from_memberships).';
revoke all on function private.calendar_term_estimate(text, text) from public, anon, authenticated, service_role;
grant execute on function private.calendar_term_estimate(text, text) to tenant_job;

create or replace function public.onboard_from_memberships(p_run_id uuid)
  returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_newest int;
  v_any_term boolean;
  t record;
  s record;
  v_id text;
  v_have record;
  v_terms int := 0;
  v_courses int := 0;
  v_bound int := 0;
begin
  -- 248: act for the account whose crawl this is; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);

  -- The run's student memberships whose names carry a shell code, with that code's parts.
  create temp table if not exists _onboard_shells (
    bb_id text, code text, term_code text, term_name text, subject text, number text, section text,
    title text) on commit drop;
  truncate _onboard_shells;
  insert into _onboard_shells
  select distinct on (e->>'id')
         e->>'id', x.code, split_part(x.code, '.', 4), nullif(btrim(e->>'termName'), ''),
         split_part(x.code, '.', 1), split_part(x.code, '.', 2), split_part(x.code, '.', 3),
         left(nullif(btrim(substr(e->>'name', length(x.code) + 2)), ''), 120)
    from bb_raw m,
         jsonb_array_elements(coalesce(m.payload->'results', '[]'::jsonb)) e,
         lateral (select bb_shell_code(e->>'name') as code) x
   where m.run_id = p_run_id and m.kind = 'memberships'
     and x.code is not null
     and e->>'id' ~ '^_[0-9]+_1$'
     and coalesce(e->>'role', 'S') = 'S';

  -- a. New terms: newer than every term this account has.
  select max(bb_term_ordinal(coalesce(tm.bb_term_code, tm.id))), count(*) > 0
    into v_newest, v_any_term
    from terms tm join term_enrollments e on e.term_id = tm.id;

  for t in
    select term_code, bb_term_ordinal(term_code) as ord,
           mode() within group (order by term_name) as term_name
      from _onboard_shells
     where bb_term_ordinal(term_code) is not null
     group by term_code
    having bb_term_ordinal(term_code) > coalesce(v_newest, 0)
     order by 2 desc
  loop
    exit when not v_any_term and v_terms > 0;   -- no term at all: only the newest is taken on
    if exists (select 1 from terms tm join term_enrollments e on e.term_id = tm.id
                where tm.id = t.term_code or tm.bb_term_code = t.term_code) then
      continue;
    end if;
    if not exists (select 1 from terms tm where tm.id = t.term_code or tm.bb_term_code = t.term_code) then
      perform private.calendar_term_estimate(t.term_code, t.term_name);
    end if;
    insert into term_enrollments (term_id)
    select tm.id from terms tm where tm.id = t.term_code or tm.bb_term_code = t.term_code
     order by (tm.id = t.term_code) desc limit 1
    on conflict do nothing;
    v_terms := v_terms + 1;
  end loop;

  -- b. Courses of this account's planned terms.
  for s in
    select o.*, tm.id as term_id
      from _onboard_shells o
      join terms tm on tm.bb_term_code = o.term_code
      join term_enrollments e on e.term_id = tm.id and e.status = 'planned'
     where bb_resolve_course(o.bb_id) is null
     order by o.subject, o.number, o.section
  loop
    -- A course already carrying this code: entered by hand and waiting, it is bound below; bound to
    -- another shell, it is left alone.
    v_id := null;
    select c.id, (c.provisioning = 'expected' and c.bb_id is null) as waiting
      into v_have
      from courses c
     where c.bb_course_id = s.code;
    if found then
      continue when not v_have.waiting;
      v_id := v_have.id;
    else
      if s.subject !~ '^[A-Z]{2,4}$' or s.number !~ '^[0-9]{3}[A-Z]?$' or s.section !~ '^[A-Z0-9]{1,6}$' then
        continue;
      end if;
      v_id := provision_course(s.term_id, s.subject, s.number, s.section,
                               coalesce(s.title, s.subject || ' ' || s.number), 'lecture');
      update courses set source = 'blackboard' where id = v_id;
      v_courses := v_courses + 1;
    end if;
    update courses c
       set bb_id = s.bb_id,
           bb_url = 'https://blackboard.syracuse.edu/ultra/courses/' || s.bb_id || '/outline',
           provisioning = 'bound',
           bound_at = now()
     where c.id = v_id and c.provisioning = 'expected' and c.bb_id is null;
    if found then v_bound := v_bound + 1; end if;
  end loop;

  return jsonb_build_object('terms_created', v_terms, 'courses_created', v_courses, 'bound', v_bound);
end $$;
comment on function public.onboard_from_memberships(uuid) is
  'From a registered run''s memberships row, for the account whose run it is: take on each term newer than '
  'every term that account has as planned (adding it to the school calendar, dates estimated, only when '
  'the calendar lacks it), and bind every student shell of the account''s planned terms to its course, '
  'creating the course from the shell''s name when nobody entered it. Called by bind_expected_courses (232, 248).';
revoke all on function public.onboard_from_memberships(uuid) from public, anon, authenticated, service_role;
grant execute on function public.onboard_from_memberships(uuid) to db_test_runner;
alter function public.onboard_from_memberships(uuid) owner to tenant_job;

CREATE OR REPLACE FUNCTION public.workspace_ask_with(p_conversation_id uuid, p_text text, p_options jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_keys    constant text[]  := array['course', 'depth', 'routine', 'format', 'files', 'uploads'];
  c_max_att constant integer := 5;
  v_opts    jsonb := coalesce(p_options, '{}'::jsonb);
  v_key     text;
  v_el      jsonb;
  v_course  text;
  v_depth   text;
  v_routine text;
  v_format  text;
  v_files   bigint[] := '{}';
  v_uploads bigint[] := '{}';
  v_shells  text[];
  v_needs   text;
  v_id      bigint;
  v_state   text;
  v_ord     integer := 0;
  v_out     jsonb;
  v_req     bigint;
begin
  -- The owner check, first. A null uid is refused too.
  -- 248: any signed-in account, for its own rows: the function runs as tenant_job, under row security
  -- for the caller (acting_owner() is private.caller_uid() whenever there is one).
  if private.caller_uid() is null then
    raise exception 'workspace_ask_with: only a signed-in account may ask' using errcode = '42501';
  end if;

  -- The options: an object whose keys are among the six; null means absent.
  if jsonb_typeof(v_opts) <> 'object' then
    raise exception 'workspace_ask_with: p_options must be a json object' using errcode = '23514';
  end if;
  for v_key in select jsonb_object_keys(v_opts) loop
    if not (v_key = any (c_keys)) then
      raise exception 'workspace_ask_with: % is not one of the six option keys', v_key using errcode = '23514';
    end if;
  end loop;
  foreach v_key in array array['course', 'depth', 'routine', 'format'] loop
    if jsonb_typeof(v_opts->v_key) not in ('string', 'null') then
      raise exception 'workspace_ask_with: % must be text', v_key using errcode = '23514';
    end if;
  end loop;
  foreach v_key in array array['files', 'uploads'] loop
    if jsonb_typeof(v_opts->v_key) not in ('array', 'null') then
      raise exception 'workspace_ask_with: % must be a list of ids', v_key using errcode = '23514';
    end if;
  end loop;

  v_course  := nullif(btrim(v_opts->>'course'), '');
  v_depth   := coalesce(v_opts->>'depth', 'auto');
  v_routine := nullif(btrim(v_opts->>'routine'), '');
  v_format  := coalesce(v_opts->>'format', 'plain');
  if v_depth not in ('auto', 'quick', 'standard', 'deep') then
    raise exception 'workspace_ask_with: depth must be auto, quick, standard or deep, not %', v_depth
      using errcode = '23514';
  end if;
  if v_format not in ('plain', 'rich') then
    raise exception 'workspace_ask_with: format must be plain or rich, not %', v_format
      using errcode = '23514';
  end if;

  -- The attachment lists: whole numbers only, at most five in all.
  for v_el in select * from jsonb_array_elements(
                case when jsonb_typeof(v_opts->'files') = 'array' then v_opts->'files' else '[]'::jsonb end) loop
    if jsonb_typeof(v_el) <> 'number' or (v_el #>> '{}') !~ '^[0-9]{1,18}$' then
      raise exception 'workspace_ask_with: files holds whole numbers only' using errcode = '23514';
    end if;
    v_files := v_files || (v_el #>> '{}')::bigint;
  end loop;
  for v_el in select * from jsonb_array_elements(
                case when jsonb_typeof(v_opts->'uploads') = 'array' then v_opts->'uploads' else '[]'::jsonb end) loop
    if jsonb_typeof(v_el) <> 'number' or (v_el #>> '{}') !~ '^[0-9]{1,18}$' then
      raise exception 'workspace_ask_with: uploads holds whole numbers only' using errcode = '23514';
    end if;
    v_uploads := v_uploads || (v_el #>> '{}')::bigint;
  end loop;
  if cardinality(v_files) + cardinality(v_uploads) > c_max_att then
    raise exception 'workspace_ask_with: at most % attachments, not %', c_max_att,
      cardinality(v_files) + cardinality(v_uploads) using errcode = '23514';
  end if;

  -- The course: a display id of v_course_display, expanded to its shells.
  if v_course is not null then
    select d.shell_ids into v_shells from v_course_display d where d.display_id = v_course;
    if not found then
      raise exception 'workspace_ask_with: % is not a course display id', v_course using errcode = '23514';
    end if;
  end if;

  -- The routine, and what it needs.
  if v_routine is not null then
    select r.needs into v_needs from workspace_routines r where r.id = v_routine and r.enabled;
    if not found then
      raise exception 'workspace_ask_with: % is not a routine', v_routine using errcode = '23503';
    end if;
  end if;

  -- The files and uploads must be there; an upload being deleted cannot be attached.
  foreach v_id in array v_files loop
    if not exists (select 1 from bb_files f where f.id = v_id) then
      raise exception 'workspace_ask_with: file % does not exist', v_id using errcode = '23503';
    end if;
  end loop;
  foreach v_id in array v_uploads loop
    select d.state into v_state from workspace_documents d where d.id = v_id and d.kind = 'upload';
    if not found then
      raise exception 'workspace_ask_with: upload % does not exist', v_id using errcode = '23503';
    end if;
    if v_state = 'deleting' then
      raise exception 'workspace_ask_with: upload % is being deleted', v_id using errcode = '23514';
    end if;
  end loop;

  if v_needs = 'file' and cardinality(v_files) + cardinality(v_uploads) < 1 then
    raise exception 'workspace_ask_with: the routine % needs an attached file', v_routine using errcode = '23514';
  end if;
  if v_needs = 'course_or_file' and v_course is null and cardinality(v_files) + cardinality(v_uploads) < 1 then
    raise exception 'workspace_ask_with: the routine % needs a course or an attached file', v_routine
      using errcode = '23514';
  end if;

  -- The frozen question function: the text's length (22023), the open request (23505), the three ids.
  v_out := public.workspace_ask(p_conversation_id, p_text);
  v_req := (v_out->>'request_id')::bigint;

  insert into workspace_request_options (request_id, course_display_id, course_ids, depth, routine_id, format)
  values (v_req, v_course, v_shells, v_depth, v_routine, v_format);

  foreach v_id in array v_files loop
    v_ord := v_ord + 1;
    insert into workspace_request_attachments (request_id, ord, kind, file_id)
    values (v_req, v_ord, 'file', v_id);
  end loop;
  foreach v_id in array v_uploads loop
    v_ord := v_ord + 1;
    insert into workspace_request_attachments (request_id, ord, kind, document_id)
    values (v_req, v_ord, 'upload', v_id);
  end loop;

  return v_out;
end $function$;
alter function public.workspace_ask_with(p_conversation_id uuid, p_text text, p_options jsonb) owner to tenant_job;

CREATE OR REPLACE FUNCTION public.workspace_document_delete(p_document_id bigint, p_object_removed boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_kind  text;
  v_state text;
  v_key   text;
  v_conv  uuid;
begin
  -- 248: any signed-in account, for its own rows: the function runs as tenant_job, under row security
  -- for the caller (acting_owner() is private.caller_uid() whenever there is one).
  if private.caller_uid() is null then
    raise exception 'workspace_document_delete: only a signed-in account may delete a document'
      using errcode = '42501';
  end if;
  if p_object_removed is null then
    raise exception 'workspace_document_delete: p_object_removed is required' using errcode = '22023';
  end if;

  select d.kind, d.state, d.storage_key, d.conversation_id into v_kind, v_state, v_key, v_conv
    from workspace_documents d
   where d.id = p_document_id
     for update;
  if not found then
    raise exception 'workspace_document_delete: document % does not exist', p_document_id
      using errcode = '22023';
  end if;

  if v_kind = 'memory' then
    -- A remembered item goes whole, at once, in this transaction: its vectors, its unit, its row.
    -- The conversation is then never summarised again.
    delete from workspace_text_embeddings e
     using workspace_document_text t
     where t.document_id = p_document_id and e.text_id = t.id;
    delete from workspace_document_text t where t.document_id = p_document_id;
    delete from workspace_documents d where d.id = p_document_id;
    insert into workspace_conversation_state (conversation_id, memory_opt_out)
    values (v_conv, true)
    on conflict (conversation_id) do update set memory_opt_out = true;
    return jsonb_build_object('id', p_document_id, 'kind', 'memory', 'state', 'deleted',
                              'storage_key', null);
  end if;

  if not p_object_removed then
    -- Step one: cut retrieval now. The units and their vectors go in this transaction, the link is
    -- cleared, the lease is freed, and the row stays in `deleting` with its key, which is the handle
    -- for removing the object. Repeatable: a second call returns the same key.
    delete from workspace_text_embeddings e
     using workspace_document_text t
     where t.document_id = p_document_id and e.text_id = t.id;
    delete from workspace_document_text t where t.document_id = p_document_id;
    update workspace_documents d
       set state = 'deleting', signed_url = null, signed_url_expires_at = null,
           claimed_at = null, claimed_by = null
     where d.id = p_document_id;
    return jsonb_build_object('id', p_document_id, 'kind', v_kind, 'state', 'deleting',
                              'storage_key', v_key);
  end if;

  -- Step two, on the browser's word that the object is gone: only a row in `deleting`.
  if v_state <> 'deleting' then
    raise exception 'workspace_document_delete: document % is in state %, not deleting; make the first call first',
      p_document_id, v_state using errcode = '22023';
  end if;
  delete from workspace_documents d where d.id = p_document_id;
  return jsonb_build_object('id', p_document_id, 'kind', v_kind, 'state', 'deleted',
                            'storage_key', v_key);
end $function$;
alter function public.workspace_document_delete(p_document_id bigint, p_object_removed boolean) owner to tenant_job;

CREATE OR REPLACE FUNCTION public.workspace_upload_register(p_sha256 text, p_title text, p_mime text, p_byte_size bigint, p_signed_url text, p_signed_url_expires_at timestamp with time zone, p_course_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_prefix    constant text   := 'https://goultdzqcavefcgnifdy.supabase.co/storage/v1/object/sign/workspace-uploads/';
  c_max_bytes constant bigint := 20971520;
  c_mimes     constant text[] := array['application/pdf',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'text/plain', 'text/markdown'];
  v_id    bigint;
  v_state text;
  v_key   text;
  v_title text := btrim(coalesce(p_title, ''));
begin
  -- 248: any signed-in account, for its own rows: the function runs as tenant_job, under row security
  -- for the caller (acting_owner() is private.caller_uid() whenever there is one).
  if private.caller_uid() is null then
    raise exception 'workspace_upload_register: only a signed-in account may register an upload'
      using errcode = '42501';
  end if;

  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'workspace_upload_register: a hash is 64 lower-case hex characters'
      using errcode = '23514';
  end if;

  -- The same bytes again, in any state: nothing is written, the row that holds the hash comes back.
  select d.id, d.state into v_id, v_state
    from workspace_documents d
   where d.kind = 'upload' and d.sha256 = p_sha256;
  if found then
    return jsonb_build_object('id', v_id, 'state', v_state, 'existing', true);
  end if;

  if p_mime is null or not (p_mime = any (c_mimes)) then
    raise exception 'workspace_upload_register: % is not one of the six accepted types', coalesce(p_mime, 'null')
      using errcode = '23514';
  end if;
  if p_byte_size is null or p_byte_size < 1 or p_byte_size > c_max_bytes then
    raise exception 'workspace_upload_register: a file is 1 to % bytes, not %', c_max_bytes,
      coalesce(p_byte_size::text, 'null') using errcode = '23514';
  end if;
  if char_length(v_title) < 1 or char_length(v_title) > 200 then
    raise exception 'workspace_upload_register: a title is 1 to 200 characters, not %', char_length(v_title)
      using errcode = '23514';
  end if;

  -- 248: each account uploads under its own prefix (D-6); uploads made before keep u/<sha256>.
  v_key := 'u/' || private.caller_uid()::text || '/' || p_sha256;
  if p_signed_url is null or p_signed_url_expires_at is null
     or p_signed_url ~ '[[:space:]]'
     or char_length(p_signed_url) <= char_length(c_prefix || v_key) + 1
     or left(p_signed_url, char_length(c_prefix || v_key) + 1) <> c_prefix || v_key || '?' then
    raise exception 'workspace_upload_register: the link must be this project''s signed link for this bucket and this file''s own key, with its expiry'
      using errcode = '23514';
  end if;

  if p_course_id is not null and not exists (select 1 from courses c where c.id = p_course_id) then
    raise exception 'workspace_upload_register: % is not a course', p_course_id using errcode = '23503';
  end if;

  insert into workspace_documents as d
         (kind, title, course_id, storage_key, mime, byte_size, sha256, state, signed_url, signed_url_expires_at)
  values ('upload', v_title, p_course_id, v_key, p_mime, p_byte_size, p_sha256, 'stored',
          p_signed_url, p_signed_url_expires_at)
  on conflict (owner_id, sha256) where kind = 'upload' do nothing
  returning d.id into v_id;

  if v_id is null then
    -- Another tab registered the same bytes between the lookup above and the insert.
    select d.id, d.state into v_id, v_state
      from workspace_documents d
     where d.kind = 'upload' and d.sha256 = p_sha256;
    return jsonb_build_object('id', v_id, 'state', v_state, 'existing', true);
  end if;
  return jsonb_build_object('id', v_id, 'state', 'stored', 'existing', false);
end $function$;
alter function public.workspace_upload_register(p_sha256 text, p_title text, p_mime text, p_byte_size bigint, p_signed_url text, p_signed_url_expires_at timestamp with time zone, p_course_id text) owner to tenant_job;

CREATE OR REPLACE FUNCTION public.workspace_upload_retry(p_document_id bigint, p_signed_url text, p_signed_url_expires_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_prefix constant text := 'https://goultdzqcavefcgnifdy.supabase.co/storage/v1/object/sign/workspace-uploads/';
  v_kind  text;
  v_state text;
  v_key   text;
begin
  -- 248: any signed-in account, for its own rows: the function runs as tenant_job, under row security
  -- for the caller (acting_owner() is private.caller_uid() whenever there is one).
  if private.caller_uid() is null then
    raise exception 'workspace_upload_retry: only a signed-in account may retry an upload' using errcode = '42501';
  end if;

  select d.kind, d.state, d.storage_key into v_kind, v_state, v_key
    from workspace_documents d
   where d.id = p_document_id
     for update;
  if not found then
    raise exception 'workspace_upload_retry: document % does not exist', p_document_id using errcode = '22023';
  end if;
  if v_kind <> 'upload' or v_state <> 'failed' then
    raise exception 'workspace_upload_retry: document % is not a failed upload (it is a % in state %)',
      p_document_id, v_kind, v_state using errcode = '22023';
  end if;

  if p_signed_url is null or p_signed_url_expires_at is null
     or p_signed_url ~ '[[:space:]]'
     or char_length(p_signed_url) <= char_length(c_prefix || v_key) + 1
     or left(p_signed_url, char_length(c_prefix || v_key) + 1) <> c_prefix || v_key || '?' then
    raise exception 'workspace_upload_retry: the link must be this project''s signed link for this bucket and this file''s own key, with its expiry'
      using errcode = '23514';
  end if;

  update workspace_documents d
     set state = 'stored', attempts = 0, error_code = null,
         signed_url = p_signed_url, signed_url_expires_at = p_signed_url_expires_at,
         claimed_at = null, claimed_by = null
   where d.id = p_document_id;
  return jsonb_build_object('id', p_document_id, 'state', 'stored');
end $function$;
alter function public.workspace_upload_retry(p_document_id bigint, p_signed_url text, p_signed_url_expires_at timestamp with time zone) owner to tenant_job;

CREATE OR REPLACE FUNCTION public.calendar_push_now()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- A JWT-borne call always carries a uid, and it must be the owner's. A null uid means the call
  -- came from a direct SQL session (postgres via the Supabase MCP, or service_role), which is
  -- already trusted and is how the PM runs the acceptance script; anon holds no EXECUTE at all.
  if (select auth.uid()) is not null and (select auth.uid()) <> public.app_owner() then
    raise exception 'calendar_push_now: only the owner may request a calendar push';
  end if;

  update app_settings set gcal_dirty = true where id and owner_id = private.operator_id();  -- 248: the operator's row
end $function$;

CREATE OR REPLACE FUNCTION public.calendar_push_tick()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- The project's own edge-function endpoint. Literal on purpose (R2b-7): the project ref is
  -- this database's identity and cannot change without the database changing with it, so a
  -- setting holding it would only be a second place to get it wrong. The WEB app's origin is a
  -- different matter and does live in app_settings.web_base_url.
  c_url      constant text := 'https://goultdzqcavefcgnifdy.supabase.co/functions/v1/calendar-push';
  c_reap_msg constant text := 'no response from calendar-push within 30 minutes';
  v_cfg      app_settings%rowtype;
  v_reaped   int := 0;
  v_fired    boolean := false;
  v_run      bigint;
  v_request  bigint;
  v_secret   text;
  v_reason   text;
begin
  -- 248: Google push is the operator's alone (other accounts get an .ics feed, Phase 29): its settings
  -- row, its runs, its items.
  perform private.act_for_operator();
  select * into v_cfg from app_settings where id and owner_id = private.operator_id();

  -- 1. Reap. A request outstanding for half an hour is not coming back; release the lock and say
  --    why. R2b-3: only the run that HELD the lock is failed. A manual run happening to be
  --    'running' at the same moment is none of this reaper's business.
  if v_cfg.gcal_push_request_id is not null
     and v_cfg.gcal_push_requested_at < now() - interval '30 minutes' then
    if v_cfg.gcal_push_run_id is not null then
      update calendar_push_runs
         set status = 'failed', finished_at = coalesce(finished_at, now()), error = c_reap_msg
       where id = v_cfg.gcal_push_run_id and status = 'running';
      get diagnostics v_reaped = row_count;
    end if;

    update app_settings
       set gcal_push_request_id = null,
           gcal_push_run_id     = null,
           -- The reaped run never reported, so whatever it was going to push is still pending.
           -- R2b-2's rule from the other side: only a clean finish leaves the flag down.
           gcal_dirty           = true,
           gcal_last_push_at    = now(),
           gcal_last_status     = 'failed',
           gcal_last_error      = c_reap_msg
     where id and owner_id = private.operator_id();

    select * into v_cfg from app_settings where id and owner_id = private.operator_id();
  end if;

  -- 2. Fire, if there is anything to push and nothing in flight.
  if not v_cfg.gcal_enabled then
    v_reason := 'gcal_enabled is false';
  elsif not v_cfg.gcal_dirty then
    v_reason := 'nothing has changed since the last successful push';
  elsif v_cfg.gcal_push_request_id is not null then
    v_reason := 'a push is still in flight';
  else
    select decrypted_secret into v_secret
      from vault.decrypted_secrets where name = 'calendar_push_secret';

    if coalesce(btrim(v_secret), '') = '' then
      -- Enabled but unconfigured. Record it once per tick rather than firing a request that can
      -- only come back 401 - a visible failed run is how the PM finds out the setup is half
      -- done. gcal_dirty is deliberately left set: nothing was pushed.
      v_reason := 'calendar_push_secret is not in Vault; run scripts/google-consent.mjs';
      insert into calendar_push_runs (trigger, status, finished_at, error)
      values ('scheduled', 'failed', now(), v_reason)
      returning id into v_run;

      update app_settings
         set gcal_last_push_at = now(), gcal_last_status = 'failed', gcal_last_error = v_reason
       where id and owner_id = private.operator_id();
    else
      insert into calendar_push_runs (trigger) values ('scheduled') returning id into v_run;

      v_request := net.http_post(
        url                  := c_url,
        body                 := jsonb_build_object('run_id', v_run),
        headers              := jsonb_build_object('x-push-secret', v_secret,
                                                   'content-type', 'application/json'),
        timeout_milliseconds := 55000);

      -- R2b-2: gcal_dirty goes down HERE, in the same statement that takes the lock, not when
      -- the run finishes. From this instant the flag means "something changed after the push
      -- started reading", so a transform landing mid-push survives instead of being erased.
      -- R2b-3: the lock records WHICH run holds it, so only that run can release it.
      update app_settings
         set gcal_push_request_id = v_request,
             gcal_push_run_id     = v_run,
             gcal_push_requested_at = now(),
             gcal_dirty           = false
       where id and owner_id = private.operator_id();

      v_fired := true;
    end if;
  end if;

  return jsonb_build_object('fired', v_fired, 'reaped', v_reaped, 'run_id', v_run,
                            'reason', v_reason, 'at', now());
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 5. the apply worker's reads act for the account whose request it holds (F-1)
-- ---------------------------------------------------------------------------------------------
create or replace function public.inbox_apply_act() returns uuid
  language plpgsql security definer set search_path = '' as $$
declare v uuid[];
begin
  select array_agg(distinct a.owner_id) into v
    from public.agent_requests a
   where a.kind in ('inbox_feedback', 'announcement_review') and a.state = 'claimed'
     and a.claimed_by = 'inbox-apply-runner';
  if coalesce(cardinality(v), 0) <> 1 then
    -- none held, or two accounts' at once: act for nobody, so the read finds nothing
    perform set_config('bb2dash.acting_owner', '', true);
    return null;
  end if;
  perform private.act_for(v[1]);
  return v[1];
end $$;
comment on function public.inbox_apply_act() is
  'The apply worker''s read-only query tool calls this first in its transaction: it acts for the account whose inbox_feedback or announcement_review request the worker holds (one at a time), or for nobody (248).';
revoke all on function public.inbox_apply_act() from public, anon, authenticated, service_role;
grant execute on function public.inbox_apply_act() to inbox_apply_runner, db_test_runner;

-- ---------------------------------------------------------------------------------------------
-- 6. search acts for an account (F-2). The search functions are SECURITY INVOKER: under a user's
-- token row security scopes them, but under the service key it does not, and the `search` edge
-- function and the materials package both used the service key. These entry points run as
-- tenant_job (247), so whoever calls them reads one account's rows:
--   search_files            the signed-in caller's account; for the service role (the operator's
--                           own tools: Claude Code's materials server, the apply container), the
--                           operator's. The `search` edge function calls it with the caller's
--                           own token and holds no service key.
--   materials_text, materials_courses
--                           the same, for the materials server's two point reads.
--   workspace_search_for_request, workspace_attachment_read_for_request
--                           the account of the Workspace request the runner is answering. The
--                           runner's batch child names the request; the owner is read from it.
-- 249 takes workspace_search and workspace_attachment_read away from service_role: called with no
-- account they would read every account's uploads and memory once the bridge is off.
-- ---------------------------------------------------------------------------------------------

create or replace function public.search_files(
  p_mode text,
  p_q text default null,
  p_query_embedding extensions.vector default null,
  p_model text default 'gte-small',
  p_course text default null,
  p_limit integer default 10,
  p_min_similarity double precision default null,
  p_include_superseded boolean default false
) returns setof jsonb
  language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.act_for_owner_or_clear(coalesce(private.caller_uid(), private.operator_id()));
  if p_mode = 'fts' then
    return query select to_jsonb(r) from public.search_file_text(p_q, p_course, p_limit, p_include_superseded) r;
  elsif p_mode = 'vector' then
    return query select to_jsonb(r)
      from public.match_file_text(p_query_embedding, p_model, p_course, p_limit, p_include_superseded) r;
  elsif p_mode = 'hybrid' then
    return query select to_jsonb(r)
      from public.hybrid_search_file_text(p_q, p_query_embedding, p_model, p_course, p_limit, 50,
                                          p_min_similarity, p_include_superseded) r;
  else
    raise exception 'search_files: mode must be fts, vector or hybrid' using errcode = '22023';
  end if;
end $$;
comment on function public.search_files(text, text, extensions.vector, text, text, integer, double precision, boolean) is
  'Course-file search for one account (248): the signed-in caller''s, or the operator''s for the service role. Rows are those of search_file_text, match_file_text or hybrid_search_file_text, as JSON objects.';
revoke all on function public.search_files(text, text, extensions.vector, text, text, integer, double precision, boolean) from public, anon;
grant execute on function public.search_files(text, text, extensions.vector, text, text, integer, double precision, boolean)
  to authenticated, service_role, db_test_runner;
alter function public.search_files(text, text, extensions.vector, text, text, integer, double precision, boolean) owner to tenant_job;

create or replace function public.workspace_search_for_request(
  p_request_id bigint,
  p_q text,
  p_query_embedding extensions.vector,
  p_kinds text[] default array['material', 'upload', 'memory'],
  p_courses text[] default null,
  p_limit integer default 10,
  p_min_similarity double precision default null,
  p_model text default 'gte-small'
) returns table (kind text, unit_id bigint, file_id bigint, document_id bigint, course_id text, title text,
                 unit_kind text, unit_no integer, part_no integer, similarity double precision,
                 score double precision, passage text, has_notes boolean, written_at timestamptz)
  language plpgsql stable security definer set search_path = '' as $$
begin
  if p_request_id is null then
    raise exception 'workspace_search_for_request: a request id is required' using errcode = '22023';
  end if;
  perform private.act_for_workspace_request(p_request_id);
  return query select * from public.workspace_search(p_q, p_query_embedding, p_kinds, p_courses, p_limit,
                                                      p_min_similarity, p_model);
end $$;
comment on function public.workspace_search_for_request(bigint, text, extensions.vector, text[], text[], integer, double precision, text) is
  'workspace_search for the account that owns the Workspace request (248). An unknown request reads nothing.';
revoke all on function public.workspace_search_for_request(bigint, text, extensions.vector, text[], text[], integer, double precision, text) from public, anon, authenticated;
grant execute on function public.workspace_search_for_request(bigint, text, extensions.vector, text[], text[], integer, double precision, text)
  to service_role, db_test_runner;
alter function public.workspace_search_for_request(bigint, text, extensions.vector, text[], text[], integer, double precision, text) owner to tenant_job;

create or replace function public.workspace_attachment_read_for_request(
  p_request_id bigint, p_kind text, p_id bigint, p_max_chars integer
) returns jsonb
  language plpgsql stable security definer set search_path = '' as $$
begin
  if p_request_id is null then
    raise exception 'workspace_attachment_read_for_request: a request id is required' using errcode = '22023';
  end if;
  perform private.act_for_workspace_request(p_request_id);
  return public.workspace_attachment_read(p_kind, p_id, p_max_chars);
end $$;
comment on function public.workspace_attachment_read_for_request(bigint, text, bigint, integer) is
  'workspace_attachment_read for the account that owns the Workspace request (248): another account''s file or upload reads as missing.';
revoke all on function public.workspace_attachment_read_for_request(bigint, text, bigint, integer) from public, anon, authenticated;
grant execute on function public.workspace_attachment_read_for_request(bigint, text, bigint, integer) to service_role, db_test_runner;
alter function public.workspace_attachment_read_for_request(bigint, text, bigint, integer) owner to tenant_job;

-- The materials server's two point reads (Claude Code's get_material_text and list_courses), which
-- read tables with the service key, read one account the same way as search_files.
create or replace function public.materials_text(p_text_id bigint) returns setof jsonb
  language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.act_for_owner_or_clear(coalesce(private.caller_uid(), private.operator_id()));
  return query
    select jsonb_build_object(
             'id', t.id, 'unit_kind', t.unit_kind, 'unit_no', t.unit_no, 'text', t.text,
             'char_count', t.char_count,
             'bb_files', jsonb_build_object('id', f.id, 'file_name', f.file_name, 'course_id', f.course_id,
                                            'bucket', f.bucket, 'path', f.path))
      from public.bb_file_text t
      join public.bb_files f on f.owner_id = t.owner_id and f.id = t.file_id
     where t.id = p_text_id;
end $$;
comment on function public.materials_text(bigint) is
  'One course-file text unit with its file, for one account (248): the signed-in caller''s, or the operator''s for the service role. Another account''s unit reads as missing.';
revoke all on function public.materials_text(bigint) from public, anon;
grant execute on function public.materials_text(bigint) to authenticated, service_role, db_test_runner;
alter function public.materials_text(bigint) owner to tenant_job;

create or replace function public.materials_courses() returns setof jsonb
  language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.act_for_owner_or_clear(coalesce(private.caller_uid(), private.operator_id()));
  return query
    select jsonb_build_object('id', c.id, 'title_short', c.title_short, 'kind', c.kind)
      from public.courses c order by c.id;
end $$;
comment on function public.materials_courses() is
  'The course list of one account (248): the signed-in caller''s, or the operator''s for the service role.';
revoke all on function public.materials_courses() from public, anon;
grant execute on function public.materials_courses() to authenticated, service_role, db_test_runner;
alter function public.materials_courses() owner to tenant_job;

-- 7. F-3. The Google push is the operator's (section 4). The calendar-push edge function holds the service
-- key, under which the security-invoker view v_calendar_push_items reads every account's
-- assignments and planner events (and joins courses by id alone). It reads the desired set through
-- this function instead: the view's rows, for the operator only.
create or replace function public.calendar_push_desired() returns setof public.v_calendar_push_items
  language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.act_for_operator();
  return query select * from public.v_calendar_push_items;
end $$;
comment on function public.calendar_push_desired() is
  'The Google push''s desired set (v_calendar_push_items) for the operator alone (248, F-3); the calendar-push edge function pages through it.';
revoke all on function public.calendar_push_desired() from public, anon, authenticated;
grant execute on function public.calendar_push_desired() to service_role, db_test_runner;
alter function public.calendar_push_desired() owner to tenant_job;

revoke create on schema public from tenant_job;

-- ---------------------------------------------------------------------------------------------
-- 8. guards
-- ---------------------------------------------------------------------------------------------
do $$
declare v text;
begin
  if has_schema_privilege('tenant_job', 'public', 'create') then
    raise exception '248: tenant_job kept CREATE on schema public';
  end if;
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'terms' and column_name in ('status', 'activated_at', 'archived_at')) then
    raise exception '248: terms still carries per-account state';
  end if;
  if (select pg_get_userbyid(p.proowner) from pg_proc p where p.oid = 'public.onboard_from_memberships(uuid)'::regprocedure) <> 'tenant_job'
     or position('term_enrollments' in (select prosrc from pg_proc where oid = 'public.onboard_from_memberships(uuid)'::regprocedure)) = 0
     or has_function_privilege('tenant_job', 'private.calendar_term_estimate(text, text)', 'execute') is not true
     or has_function_privilege('authenticated', 'private.calendar_term_estimate(text, text)', 'execute') then
    raise exception '248: onboard_from_memberships is not the per-account version';
  end if;
  -- the user-callable definer functions that served the operator alone: only the acceptance helper
  -- and the Google push button are left
  select string_agg(p.proname, ', ' order by p.proname) into v
    from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prosecdef
     and has_function_privilege('authenticated', p.oid, 'execute')
     and p.prosrc ~ 'app_owner\(\)'
     and p.proname not in ('app_owner', 'inbox_accept_question', 'calendar_push_now');
  if v is not null then raise exception '248: user-callable functions still gated on app_owner(): %', v; end if;
end $$;
