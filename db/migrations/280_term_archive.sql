-- bb2dash :: db/migrations/280_term_archive.sql
-- Sprint 4, Phase 32 (the term archive; brief 132). Block 280-289. Needs 248 (term_enrollments).
--
-- WHY. A semester ends three times: the student moves on to the next term, the last grades are
-- posted, and Blackboard closes the shell to students (at Syracuse the last day of the month after the
-- term ends: 31 January for Fall). 230 tied all three to one click: activate_term marks the old term
-- archived, and an archived term left the crawl in the same statement. Spring shells open in the third
-- week of December and Fall grades are due on the 30th, so a student who moved on when Spring opened
-- stopped receiving Fall grades before they were final. And nothing kept "what I got last term" in one
-- place: the grade figure is worked out in the browser from live rows, every time.
--
-- WHAT
--   1. term_enrollments: sealed_at (null while the archived term is wrapping up), wrap_up_until (null
--      means the school's rule; set when the student asks for more days). No new status value: 230's
--      three stay, so nothing that reads status changes.
--   2. term_close_date(date): Syracuse's rule, the last day of the month after the month the term
--      ends in.
--   3. v_my_terms gains sealed_at, wrap_up_until (the effective date) and archive_state
--      ('wrapping_up' | 'ready_to_seal' | 'sealed', null for a term that is not archived).
--   4. term_course_records: one frozen row per account, term and display course: the graded-so-far
--      figure as the screen showed it (computed in the browser by the one grade engine; the database
--      checks its shape, never its arithmetic), Blackboard's own total, and the official letter grade
--      the student types in from MySlice. Owner-scoped, pair foreign keys (tenancy contract 1 to 3).
--   5. Owner functions, SECURITY INVOKER like 230's (row security decides; each also names the acting
--      account, so a job or a test session with no row security cannot touch another account):
--        archive_term(term)                     end the active term with no successor
--        seal_term(term, records)               store one record per course of the term, stamp sealed_at
--        reopen_term(term, days)                sync an archived term for some more days; unseals it
--        record_official_grade(term, course, grade, credits)
--   6. sync_crawl_scope(): 248's body plus the archived terms that are not sealed and still inside
--      their window. Replaced as tenant_job, its owner since 248.
--   7. A guard block.
--
-- Additive: two nullable columns, one table, one view replaced with its columns kept in place and three
-- appended, one function body replaced. Nothing is dropped and no grant is widened on an existing object.

do $$
begin
  if to_regclass('public.term_enrollments') is null or to_regclass('public.v_my_terms') is null then
    raise exception '280: term_enrollments (248) is missing; apply 240 to 249 first';
  end if;
  if to_regprocedure('private.acting_owner()') is null or to_regprocedure('private.act_for_operator()') is null then
    raise exception '280: private.acting_owner() or private.act_for_operator() is missing; apply 240 and 247 first';
  end if;
  -- 248's body, or this file's own (so the file can be applied again).
  if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.sync_crawl_scope()'))
     not in ('578e6fa41ac67789795b382d0b3018ed', 'dd117337f4a0fd1705f047cb52db2302') then
    raise exception '280: sync_crawl_scope is not 248''s body; nothing since 248 may replace it';
  end if;
end $$;

-- =============================================================================================
-- 1. term_enrollments: the seal and the window
-- =============================================================================================
alter table public.term_enrollments
  add column if not exists sealed_at     timestamptz,
  add column if not exists wrap_up_until date;

do $$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'term_enrollments_sealed_check' and conrelid = 'public.term_enrollments'::regclass) then
    alter table public.term_enrollments add constraint term_enrollments_sealed_check
      check (status = 'archived' or (sealed_at is null and wrap_up_until is null));
  end if;
end $$;

comment on column public.term_enrollments.sealed_at is
  'When the account sealed this archived term: its records are frozen and it is no longer crawled. Null while the term is wrapping up (280).';
comment on column public.term_enrollments.wrap_up_until is
  'The last day an archived, unsealed term is still crawled, when the account asked for one (reopen_term). Null: the school''s rule, term_close_date(terms.end_date) (280).';

-- =============================================================================================
-- 2. The day Blackboard closes a term's shells to students
-- =============================================================================================
create or replace function public.term_close_date(p_end date)
  returns date
  immutable
  language sql set search_path = '' as $$
  select (make_date(extract(year from p_end)::int, extract(month from p_end)::int, 1)
          + interval '2 months' - interval '1 day')::date;
$$;

comment on function public.term_close_date(date) is
  'Syracuse''s course duration rule: a shell closes to students on the last day of the month after the month the term ends in (Fall: 31 January). The default end of an archived term''s wrap-up window (280).';

revoke all on function public.term_close_date(date) from public, anon;
grant execute on function public.term_close_date(date) to authenticated, service_role, tenant_job, db_test_runner;

-- =============================================================================================
-- 3. v_my_terms: 248's nine columns in place, three appended
-- =============================================================================================
create or replace view public.v_my_terms with (security_invoker = on) as
select t.id, t.name, t.start_date, t.end_date, e.status, t.bb_term_name, t.bb_term_code,
       e.activated_at, e.archived_at,
       e.sealed_at,
       case when e.status = 'archived'
            then coalesce(e.wrap_up_until, public.term_close_date(t.end_date)) end as wrap_up_until,
       case when e.status <> 'archived' then null
            when e.sealed_at is not null then 'sealed'
            when (now() at time zone 'America/New_York')::date
                 <= coalesce(e.wrap_up_until, public.term_close_date(t.end_date)) then 'wrapping_up'
            else 'ready_to_seal' end as archive_state
  from public.terms t
  join public.term_enrollments e on e.term_id = t.id;

comment on view public.v_my_terms is
  'The signed-in account''s terms: the school calendar row with that account''s status (248). For an archived term also sealed_at, the last day it is crawled (wrap_up_until) and archive_state: wrapping_up (still crawled), ready_to_seal (the window is over), sealed (280).';

-- =============================================================================================
-- 4. term_course_records
-- =============================================================================================
-- The frozen figure is the browser's GradedSoFarResult (web/src/lib/graded-so-far.ts). The database
-- holds the engine nowhere, so it checks what it can: the shape, the keys and the size.
create or replace function public.term_figure_ok(p jsonb)
  returns boolean
  immutable
  language plpgsql set search_path = '' as $$
begin
  if p is null then return true; end if;
  if jsonb_typeof(p) <> 'object' or octet_length(p::text) > 16000 then return false; end if;
  if exists (select 1 from jsonb_object_keys(p) k
              where k not in ('state', 'percent', 'letter', 'pointsEarned', 'pointsPossible', 'countedParts',
                              'leftOutParts', 'unlinkedColumns', 'asOf', 'rankRules', 'reason')) then
    return false;
  end if;
  if p->>'state' = 'nothing_graded' then
    return true;
  elsif p->>'state' = 'not_computable' then
    return coalesce(p->>'reason' in ('no_scheme', 'qualitative_method', 'unknown_method', 'unknown_aggregation'), false);
  elsif p->>'state' = 'figure' then
    return jsonb_typeof(p->'percent') = 'number'
       and (p->>'percent')::numeric between 0 and 1000
       and coalesce(jsonb_typeof(p->'letter'), 'null') in ('string', 'null')
       and coalesce(length(p->>'letter'), 0) <= 8
       and coalesce(jsonb_typeof(p->'pointsEarned'), 'null') in ('number', 'null')
       and coalesce(jsonb_typeof(p->'pointsPossible'), 'null') in ('number', 'null')
       and coalesce(jsonb_typeof(p->'countedParts'), 'array') = 'array'
       and coalesce(jsonb_typeof(p->'leftOutParts'), 'array') = 'array'
       and coalesce(jsonb_typeof(p->'unlinkedColumns'), 'array') = 'array'
       and coalesce(jsonb_typeof(p->'rankRules'), 'array') = 'array'
       and coalesce(jsonb_typeof(p->'asOf'), 'null') in ('string', 'null');
  end if;
  return false;
end $$;

comment on function public.term_figure_ok(jsonb) is
  'Whether a json value has the shape of the web app''s graded-so-far result: known keys only, a known state, a percent of 0 to 1000 when there is a figure, at most 16 KB. Shape only; the arithmetic is the browser''s (280).';

revoke all on function public.term_figure_ok(jsonb) from public, anon;
grant execute on function public.term_figure_ok(jsonb) to authenticated, service_role, tenant_job, db_test_runner;

create table if not exists public.term_course_records (
  owner_id          uuid not null default private.acting_owner() references auth.users (id) on delete cascade,
  term_id           text not null,
  course_id         text not null,
  code              text not null check (length(code) between 1 and 40),
  title             text not null check (length(title) between 1 and 200),
  credits           numeric(4,1) check (credits is null or credits between 0 and 12),
  figure            jsonb check (public.term_figure_ok(figure)),
  bb_total          jsonb check (bb_total is null
                                 or (jsonb_typeof(bb_total) = 'object' and octet_length(bb_total::text) <= 2000)),
  item_count        integer check (item_count is null or item_count >= 0),
  graded_item_count integer check (graded_item_count is null or graded_item_count >= 0),
  synced_at         timestamptz,
  engine            text check (engine is null or length(engine) <= 60),
  official_grade    text check (official_grade is null or official_grade in
                      ('A', 'A-', 'B+', 'B', 'B-', 'C+', 'C', 'C-', 'D', 'D-', 'F',
                       'P', 'I', 'WD', 'AU', 'NA', 'NG', 'NR', 'RM', 'V')),
  official_grade_at timestamptz,
  sealed_at         timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  primary key (owner_id, term_id, course_id),
  constraint term_course_records_term_fk foreign key (owner_id, term_id)
    references public.term_enrollments (owner_id, term_id) on delete cascade,
  constraint term_course_records_course_fk foreign key (owner_id, course_id)
    references public.courses (owner_id, id) on delete cascade,
  constraint term_course_records_sealed_figure check (sealed_at is null or figure is not null)
);

comment on table public.term_course_records is
  'The archive: one row per account, archived term and display course (the parent shell). figure is the graded-so-far result as the browser showed it when the term was sealed; bb_total is Blackboard''s own total row; official_grade is the transcript letter the student typed in from MySlice (Blackboard does not carry it). sealed_at null: the row holds an official grade or credits only, or the term was reopened and its figure is the last one frozen (280).';
comment on column public.term_course_records.course_id is
  'The display course: a courses row of this term with no parent (a recitation shell is part of its lecture''s record).';
comment on column public.term_course_records.credits is
  'Credit hours for the GPA: courses.credits when the record was first written, or what the student entered.';

create index if not exists term_course_records_course_idx on public.term_course_records (owner_id, course_id);

-- A record names a display course of its own term. The foreign keys already make the course and the
-- enrollment the same account's; this adds "of that term" and "not a child shell".
create or replace function public.term_course_records_check()
  returns trigger
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_term   text;
  v_parent text;
begin
  select c.term_id, c.parent_course_id into v_term, v_parent
    from courses c where c.owner_id = new.owner_id and c.id = new.course_id;
  if not found or v_term is distinct from new.term_id then
    raise exception 'term_course_records: course % is not a course of term %', new.course_id, new.term_id
      using errcode = '23514';
  end if;
  if v_parent is not null then
    raise exception 'term_course_records: % is a section of %; the record belongs to the parent', new.course_id, v_parent
      using errcode = '23514';
  end if;
  new.updated_at := now();
  return new;
end $$;

revoke all on function public.term_course_records_check() from public, anon;

drop trigger if exists term_course_records_check on public.term_course_records;
create trigger term_course_records_check before insert or update on public.term_course_records
  for each row execute function public.term_course_records_check();

alter table public.term_course_records enable row level security;

drop policy if exists term_course_records_owner_select on public.term_course_records;
drop policy if exists term_course_records_owner_insert on public.term_course_records;
drop policy if exists term_course_records_owner_update on public.term_course_records;
drop policy if exists term_course_records_tenant_job   on public.term_course_records;
create policy term_course_records_owner_select on public.term_course_records for select to authenticated
  using (owner_id = (select auth.uid()));
create policy term_course_records_owner_insert on public.term_course_records for insert to authenticated
  with check (owner_id = (select auth.uid()));
create policy term_course_records_owner_update on public.term_course_records for update to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy term_course_records_tenant_job on public.term_course_records for all to tenant_job
  using (owner_id = (select private.acting_owner())) with check (owner_id = (select private.acting_owner()));

revoke all on public.term_course_records from public, anon;
grant select, insert, update on public.term_course_records to authenticated;
grant select, insert, update, delete on public.term_course_records to tenant_job;
grant select on public.term_course_records to db_test_runner;

-- =============================================================================================
-- 5. Owner functions (SECURITY INVOKER: the owner's row security decides; the acting account is
--    named in every statement as well)
-- =============================================================================================
create or replace function public.archive_term(p_term_id text)
  returns text
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_owner  uuid := private.acting_owner();
  v_status text;
begin
  if v_owner is null then
    raise exception 'archive_term: no account is acting' using errcode = '42501';
  end if;
  select e.status into v_status
    from term_enrollments e where e.owner_id = v_owner and e.term_id = p_term_id for update;
  if not found then
    raise exception 'archive_term: no term %', p_term_id using errcode = '22023';
  end if;
  if v_status = 'archived' then
    return p_term_id;
  end if;
  if v_status <> 'active' then
    raise exception 'archive_term: % is not the active term', p_term_id using errcode = '55000';
  end if;
  update term_enrollments set status = 'archived', archived_at = now()
   where owner_id = v_owner and term_id = p_term_id;
  return p_term_id;
end $$;

comment on function public.archive_term(text) is
  'End the caller''s active term with no successor: it is archived and wraps up (still crawled until its window ends or it is sealed). activate_term does the same to the term before the one it activates. SECURITY INVOKER (280).';

create or replace function public.seal_term(p_term_id text, p_records jsonb)
  returns integer
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_owner   uuid := private.acting_owner();
  v_term    record;
  v_now     timestamptz := now();
  v_missing text;
  v_extra   text;
  v_n       integer;
begin
  if v_owner is null then
    raise exception 'seal_term: no account is acting' using errcode = '42501';
  end if;
  select e.status, e.sealed_at into v_term
    from term_enrollments e where e.owner_id = v_owner and e.term_id = p_term_id for update;
  if not found then
    raise exception 'seal_term: no term %', p_term_id using errcode = '22023';
  end if;
  if v_term.status <> 'archived' then
    raise exception 'seal_term: % is not archived; end the term first', p_term_id using errcode = '55000';
  end if;
  if v_term.sealed_at is not null then
    raise exception 'seal_term: % is already sealed', p_term_id using errcode = '55000';
  end if;
  if p_records is null or jsonb_typeof(p_records) <> 'array' or jsonb_array_length(p_records) > 60 then
    raise exception 'seal_term: the records must be a json array of at most 60' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_records) r
              where jsonb_typeof(r) <> 'object' or coalesce(r->>'course_id', '') = ''
                 or coalesce(jsonb_typeof(r->'figure'), 'null') <> 'object') then
    raise exception 'seal_term: every record needs a course_id and a figure' using errcode = '23514';
  end if;
  if (select count(*) <> count(distinct r->>'course_id') from jsonb_array_elements(p_records) r) then
    raise exception 'seal_term: a course is recorded twice' using errcode = '23514';
  end if;

  -- Exactly the term's display courses that Blackboard has a shell for: none missing, none added.
  select string_agg(c.id, ', ' order by c.id) into v_missing
    from courses c
   where c.owner_id = v_owner and c.term_id = p_term_id and c.parent_course_id is null
     and c.provisioning = 'bound'
     and not exists (select 1 from jsonb_array_elements(p_records) r where r->>'course_id' = c.id);
  if v_missing is not null then
    raise exception 'seal_term: no record for %', v_missing using errcode = '23514';
  end if;
  select string_agg(r->>'course_id', ', ' order by r->>'course_id') into v_extra
    from jsonb_array_elements(p_records) r
   where not exists (select 1 from courses c
                      where c.owner_id = v_owner and c.id = r->>'course_id' and c.term_id = p_term_id
                        and c.parent_course_id is null and c.provisioning = 'bound');
  if v_extra is not null then
    raise exception 'seal_term: % is not a course of %', v_extra, p_term_id using errcode = '23514';
  end if;

  -- code, title and credits are read from the course row here, never taken from the caller.
  insert into term_course_records
         (owner_id, term_id, course_id, code, title, credits, figure, bb_total,
          item_count, graded_item_count, synced_at, engine, sealed_at)
  select v_owner, p_term_id, c.id, c.subject || ' ' || c.number, left(c.title_short, 200), c.credits,
         r.figure, r.bb_total, r.item_count, r.graded_item_count, r.synced_at, r.engine, v_now
    from jsonb_to_recordset(p_records)
           as r(course_id text, figure jsonb, bb_total jsonb, item_count integer,
                graded_item_count integer, synced_at timestamptz, engine text)
    join courses c on c.owner_id = v_owner and c.id = r.course_id
  on conflict (owner_id, term_id, course_id) do update
     set code = excluded.code, title = excluded.title,
         credits = coalesce(term_course_records.credits, excluded.credits),
         figure = excluded.figure, bb_total = excluded.bb_total,
         item_count = excluded.item_count, graded_item_count = excluded.graded_item_count,
         synced_at = excluded.synced_at, engine = excluded.engine, sealed_at = excluded.sealed_at;
  get diagnostics v_n = row_count;

  update term_enrollments set sealed_at = v_now, wrap_up_until = null
   where owner_id = v_owner and term_id = p_term_id;
  return v_n;
end $$;

comment on function public.seal_term(text, jsonb) is
  'Seal the caller''s archived term: store one record per display course of the term (course_id, figure, bb_total, item_count, graded_item_count, synced_at, engine; exactly the term''s bound parent courses), keep any official grade and credits already entered, and stamp sealed_at so the term is no longer crawled. The figure''s shape is checked; its arithmetic is the browser''s. SECURITY INVOKER (280).';

create or replace function public.reopen_term(p_term_id text, p_days integer default 14)
  returns date
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_owner uuid := private.acting_owner();
  v_term  record;
  v_today date := (now() at time zone 'America/New_York')::date;
  v_until date;
begin
  if v_owner is null then
    raise exception 'reopen_term: no account is acting' using errcode = '42501';
  end if;
  if p_days is null or p_days < 1 or p_days > 60 then
    raise exception 'reopen_term: the days must be 1 to 60' using errcode = '22023';
  end if;
  select e.status, t.end_date into v_term
    from term_enrollments e join terms t on t.id = e.term_id
   where e.owner_id = v_owner and e.term_id = p_term_id
     for update of e;
  if not found then
    raise exception 'reopen_term: no term %', p_term_id using errcode = '22023';
  end if;
  if v_term.status <> 'archived' then
    raise exception 'reopen_term: % is not archived', p_term_id using errcode = '55000';
  end if;
  -- The later of the school's close date and today plus the days asked for; null keeps the rule.
  v_until := v_today + p_days;
  if v_until <= term_close_date(v_term.end_date) then
    v_until := null;
  end if;
  update term_enrollments set sealed_at = null, wrap_up_until = v_until
   where owner_id = v_owner and term_id = p_term_id;
  -- The records stay as last frozen and read as not sealed until the term is sealed again.
  update term_course_records set sealed_at = null
   where owner_id = v_owner and term_id = p_term_id and sealed_at is not null;
  return coalesce(v_until, term_close_date(v_term.end_date));
end $$;

comment on function public.reopen_term(text, integer) is
  'Crawl the caller''s archived term for p_days more days (1 to 60; an Incomplete, a late grade): clears the seal, keeps the records as last frozen, and returns the last day it will be crawled. The term stays archived; it never becomes active again. SECURITY INVOKER (280).';

create or replace function public.record_official_grade(
  p_term_id text, p_course_id text, p_grade text, p_credits numeric default null)
  returns text
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_owner  uuid := private.acting_owner();
  v_status text;
  v_course record;
  v_grade  text := nullif(upper(btrim(coalesce(p_grade, ''))), '');
begin
  if v_owner is null then
    raise exception 'record_official_grade: no account is acting' using errcode = '42501';
  end if;
  select e.status into v_status
    from term_enrollments e where e.owner_id = v_owner and e.term_id = p_term_id;
  if not found then
    raise exception 'record_official_grade: no term %', p_term_id using errcode = '22023';
  end if;
  if v_status <> 'archived' then
    raise exception 'record_official_grade: % is not archived; a term has official grades once it is over', p_term_id
      using errcode = '55000';
  end if;
  if v_grade is not null and v_grade not in ('A', 'A-', 'B+', 'B', 'B-', 'C+', 'C', 'C-', 'D', 'D-', 'F',
                                             'P', 'I', 'WD', 'AU', 'NA', 'NG', 'NR', 'RM', 'V') then
    raise exception 'record_official_grade: % is not a Syracuse grade symbol', p_grade using errcode = '22023';
  end if;
  if p_credits is not null and (p_credits < 0 or p_credits > 12) then
    raise exception 'record_official_grade: credits must be 0 to 12' using errcode = '22023';
  end if;
  select c.subject, c.number, c.title_short, c.credits into v_course
    from courses c
   where c.owner_id = v_owner and c.id = p_course_id and c.term_id = p_term_id and c.parent_course_id is null;
  if not found then
    raise exception 'record_official_grade: % is not a course of %', p_course_id, p_term_id using errcode = '22023';
  end if;

  insert into term_course_records
         (owner_id, term_id, course_id, code, title, credits, official_grade, official_grade_at)
  values (v_owner, p_term_id, p_course_id, v_course.subject || ' ' || v_course.number,
          left(v_course.title_short, 200), coalesce(p_credits, v_course.credits), v_grade,
          case when v_grade is not null then now() end)
  on conflict (owner_id, term_id, course_id) do update
     set official_grade = excluded.official_grade,
         official_grade_at = case when excluded.official_grade is not null then now() end,
         credits = coalesce(p_credits, term_course_records.credits);
  return v_grade;
end $$;

comment on function public.record_official_grade(text, text, text, numeric) is
  'Enter, change or clear (null) the transcript letter for one display course of an archived term, sealed or not, and optionally its credit hours. The symbols are Syracuse''s (Academic Rules, tables F and G). SECURITY INVOKER (280).';

revoke all on function public.archive_term(text) from public, anon;
revoke all on function public.seal_term(text, jsonb) from public, anon;
revoke all on function public.reopen_term(text, integer) from public, anon;
revoke all on function public.record_official_grade(text, text, text, numeric) from public, anon;
grant execute on function public.archive_term(text) to authenticated, db_test_runner;
grant execute on function public.seal_term(text, jsonb) to authenticated, db_test_runner;
grant execute on function public.reopen_term(text, integer) to authenticated, db_test_runner;
grant execute on function public.record_official_grade(text, text, text, numeric) to authenticated, db_test_runner;

-- =============================================================================================
-- 6. sync_crawl_scope: an archived term is crawled until it is sealed or its window ends
--    248's body with one more arm in the where clause. The function is tenant_job's since 248, and
--    postgres holds that role with SET only, so the replacement and its comment are made as
--    tenant_job; CREATE OR REPLACE keeps the owner and the grants (sync_runner, service_role,
--    db_test_runner).
-- =============================================================================================
grant create on schema public to tenant_job;
set local role tenant_job;

create or replace function public.sync_crawl_scope() returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
begin
  -- 248: the operator's planned and active terms (the sync container is the operator's, 247).
  -- 280: and the operator's archived terms that are wrapping up: not sealed, and today (New York) not
  -- past the window's last day (the account's own date, else the school's close date).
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
     where (e.status in ('planned', 'active')
            or (e.status = 'archived' and e.sealed_at is null
                and (now() at time zone 'America/New_York')::date
                    <= coalesce(e.wrap_up_until, term_close_date(t.end_date))))
       and t.bb_term_name is not null);
end $$;

comment on function public.sync_crawl_scope() is
  'What the sync crawls: the operator''s planned and active terms by Blackboard term name, the archived ones still wrapping up (not sealed, inside their window), and the date window around them (230, 248, 280).';

reset role;
revoke create on schema public from tenant_job;

-- =============================================================================================
-- 7. Guards
-- =============================================================================================
do $$
declare v text;
begin
  if has_schema_privilege('tenant_job', 'public', 'create') then
    raise exception '280: tenant_job kept CREATE on schema public';
  end if;
  if (select r.rolname from pg_proc p join pg_roles r on r.oid = p.proowner
       where p.oid = 'public.sync_crawl_scope()'::regprocedure) <> 'tenant_job' then
    raise exception '280: sync_crawl_scope is no longer tenant_job''s';
  end if;
  if not has_function_privilege('sync_runner', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('authenticated', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('anon', 'public.sync_crawl_scope()', 'execute') then
    raise exception '280: sync_crawl_scope lost or gained a grant';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.term_course_records'::regclass) then
    raise exception '280: term_course_records has no row security';
  end if;
  if has_table_privilege('anon', 'public.term_course_records', 'select')
     or has_table_privilege('authenticated', 'public.term_course_records', 'delete') then
    raise exception '280: term_course_records is open to anon, or deletable by a signed-in account';
  end if;
  select string_agg(p.proname, ', ') into v
    from pg_proc p
   where p.oid in ('public.archive_term(text)'::regprocedure, 'public.seal_term(text, jsonb)'::regprocedure,
                   'public.reopen_term(text, integer)'::regprocedure,
                   'public.record_official_grade(text, text, text, numeric)'::regprocedure)
     and (p.prosecdef or has_function_privilege('anon', p.oid, 'execute'));
  if v is not null then
    raise exception '280: these must be SECURITY INVOKER and closed to anon: %', v;
  end if;
  if public.term_close_date(date '2026-12-15') <> date '2027-01-31'
     or public.term_close_date(date '2027-05-04') <> date '2027-06-30' then
    raise exception '280: term_close_date does not follow the rule';
  end if;
  -- The view kept 248's nine columns in their places.
  if (select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
       where a.attrelid = 'public.v_my_terms'::regclass and a.attnum between 1 and 9)
     <> 'id,name,start_date,end_date,status,bb_term_name,bb_term_code,activated_at,archived_at' then
    raise exception '280: v_my_terms no longer starts with 248''s columns';
  end if;
end $$;
