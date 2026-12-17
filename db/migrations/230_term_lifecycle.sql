-- bb2dash :: db/migrations/230_term_lifecycle.sql
-- Sprint 4, Phase 27 (new-semester onboarding; intake 122). Block 230-239.
--
-- WHY. bb2dash was built for one term. `terms` holds one row (FALL26) with no state, the container
-- sync crawls only memberships named 'Fall 2026' (sync/src/crawl.ts), and a course exists only once
-- Blackboard has its shell: a shell that matches no `courses` row raises "matches no course" in
-- stage_courses and is otherwise dropped. Stack has enrolled for Spring 2027 and the shells are not
-- provisioned yet. This file lets him enter next term's courses ahead of Blackboard, crawls the
-- planned term with the active one, and binds each shell to the course he entered the first time a
-- crawl returns it.
--
-- WHAT
--   1. terms: status ('planned' | 'active' | 'archived'), bb_term_name ("Spring 2027", what Blackboard's
--      memberships call the term), bb_term_code ("SPRING27", the fourth part of a shell's name),
--      activated_at, archived_at. At most one active term. FALL26 back-filled as active.
--   2. courses: provisioning ('expected' | 'bound', default 'bound' so every existing row and every
--      row the old paths insert stays as it is), bound_at, schedule_text (the meeting line as Stack
--      entered it). An expected course has no bb_id.
--   3. course_bb_code(subject, number, section, term_code): 'IST.445.M001.SPRING27', the code a shell's
--      name starts with and the value an expected course carries in bb_course_id.
--   4. Owner functions, SECURITY INVOKER (row security decides; only the owner passes):
--        onboard_term(...)        create or update a planned term
--        provision_course(...)    create or update an expected course in a planned or active term
--        withdraw_expected_course a course entered by mistake, before Blackboard binds it
--        activate_term(...)       make a term active, archiving the one before it
--   5. bind_expected_courses(p_run_id): for each kind = 'course' row of the run that resolves to no
--      course, read the shell's code from its name (the course payload, else the run's memberships
--      row) and bind it to the ONE expected course carrying that code: bb_id, bb_url, provisioning
--      'bound', bound_at. SECURITY DEFINER; called only by run_transform.
--   6. run_transform: 212's body (md5 aa83a43c66c4940809b934facb3365c2, checked below) plus one step,
--      bind_expected_courses, before stage_courses, recorded in sync_stage_runs as 'bind_courses' with
--      its own exception block, like 'bind' and 'history'.
--   7. sync_crawl_scope(): the crawl's term names and date window, for sync_runner. sync_runner's
--      SECURITY DEFINER set grows from eighteen to NINETEEN; the three db/tests lists move with it.
--   8. A guard block.
--
-- Binding reads only rows of a REGISTERED run (run_transform refuses any other), so the anon insert
-- on bb_raw cannot bind a course by itself. A shell whose code matches no expected course still raises
-- stage_courses' "matches no course" question, as today.
--
-- Additive: columns with defaults, functions added, one body replaced; no drop, no grant widened
-- beyond the owner's own row security and sync_runner's one new read.

do $$
begin
  if to_regprocedure('public.run_transform(uuid, text)') is null
     or (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.run_transform(uuid, text)'))
        <> 'aa83a43c66c4940809b934facb3365c2' then
    raise exception '230: run_transform is not 212''s body; apply 212 first, and nothing since may replace it';
  end if;
  if to_regprocedure('public.sync_file_pull_outcomes(jsonb)') is null then
    raise exception '230: sync_file_pull_outcomes (213) is missing; apply 213 first';
  end if;
end $$;

-- =============================================================================================
-- 1. terms
-- =============================================================================================
alter table public.terms
  add column if not exists status       text not null default 'planned',
  add column if not exists bb_term_name text,
  add column if not exists bb_term_code text,
  add column if not exists activated_at timestamptz,
  add column if not exists archived_at  timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'terms_status_check' and conrelid = 'public.terms'::regclass) then
    alter table public.terms add constraint terms_status_check check (status in ('planned', 'active', 'archived'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'terms_bb_term_code_check' and conrelid = 'public.terms'::regclass) then
    alter table public.terms add constraint terms_bb_term_code_check
      check (bb_term_code is null or bb_term_code ~ '^[A-Z]{4,8}[0-9]{2}$');
  end if;
  if not exists (select 1 from pg_constraint where conname = 'terms_dates_check' and conrelid = 'public.terms'::regclass) then
    alter table public.terms add constraint terms_dates_check check (end_date > start_date);
  end if;
end $$;

create unique index if not exists terms_bb_term_name_key on public.terms (bb_term_name) where bb_term_name is not null;
create unique index if not exists terms_bb_term_code_key on public.terms (bb_term_code) where bb_term_code is not null;
create unique index if not exists terms_one_active on public.terms ((true)) where status = 'active';

update public.terms
   set status       = 'active',
       bb_term_name = coalesce(bb_term_name, 'Fall 2026'),
       bb_term_code = coalesce(bb_term_code, 'FALL26'),
       activated_at = coalesce(activated_at, start_date::timestamptz)
 where id = 'FALL26' and status = 'planned';

comment on column public.terms.status is
  'planned: entered ahead of Blackboard, crawled for its shells; active: the term the planner shows (one at most); archived: read-only history, no longer crawled (230).';
comment on column public.terms.bb_term_name is 'The term''s name in Blackboard memberships ("Spring 2027"); the crawl selects shells by it (230).';
comment on column public.terms.bb_term_code is 'The fourth part of a shell''s name ("SPRING27" in IST.445.M001.SPRING27.Title) (230).';

-- =============================================================================================
-- 2. courses
-- =============================================================================================
alter table public.courses
  add column if not exists provisioning  text not null default 'bound',
  add column if not exists bound_at      timestamptz,
  add column if not exists schedule_text text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'courses_provisioning_check' and conrelid = 'public.courses'::regclass) then
    alter table public.courses add constraint courses_provisioning_check
      check (provisioning in ('expected', 'bound') and (provisioning = 'bound' or bb_id is null));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'courses_schedule_text_check' and conrelid = 'public.courses'::regclass) then
    alter table public.courses add constraint courses_schedule_text_check
      check (schedule_text is null or length(schedule_text) <= 200);
  end if;
end $$;

comment on column public.courses.provisioning is
  'expected: entered by Stack before Blackboard has the shell (bb_course_id holds the code the shell will carry, bb_id is null); bound: a crawl has returned the shell (230).';
comment on column public.courses.schedule_text is 'The meeting line as entered at onboarding ("MW 9:30-10:50 AM, Hinds 117"), at most 200 characters (230).';

-- =============================================================================================
-- 3. The shell code
-- =============================================================================================
create or replace function public.course_bb_code(p_subject text, p_number text, p_section text, p_term_code text)
  returns text
  immutable
  language sql set search_path = public, pg_temp as $$
  select upper(btrim(p_subject)) || '.' || upper(btrim(p_number)) || '.' || upper(btrim(p_section)) || '.' || upper(btrim(p_term_code));
$$;

comment on function public.course_bb_code(text, text, text, text) is
  'The code a Blackboard shell''s name starts with: SUBJECT.NUMBER.SECTION.TERMCODE (230).';

-- The code at the front of a shell name, or null when the name does not start with one.
create or replace function public.bb_shell_code(p_name text)
  returns text
  immutable
  language sql set search_path = public, pg_temp as $$
  select substring(coalesce(p_name, '') from '^([A-Z]{2,4}\.[0-9]{3}[A-Z]?\.[A-Z0-9]{1,6}\.[A-Z]{4,8}[0-9]{2})(\.|$)');
$$;

comment on function public.bb_shell_code(text) is
  'The SUBJECT.NUMBER.SECTION.TERMCODE prefix of a Blackboard shell name, or null (230).';

-- =============================================================================================
-- 4. Owner functions (SECURITY INVOKER: the owner's row security decides)
-- =============================================================================================
create or replace function public.onboard_term(
  p_code text, p_name text, p_start date, p_end date)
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

  select status into v_status from terms where id = v_code;
  if v_status = 'archived' then
    raise exception 'onboard_term: % is archived', v_code using errcode = '55000';
  end if;

  insert into terms (id, name, start_date, end_date, status, bb_term_name, bb_term_code)
  values (v_code, v_name, p_start, p_end, 'planned', v_name, v_code)
  on conflict (id) do update
     set name = excluded.name, start_date = excluded.start_date, end_date = excluded.end_date,
         bb_term_name = excluded.bb_term_name;
  return v_code;
end $$;

comment on function public.onboard_term(text, text, date, date) is
  'Create or update a planned term (id = Blackboard term code, name = Blackboard term name). SECURITY INVOKER; refuses an archived term (230).';

create or replace function public.provision_course(
  p_term_id text, p_subject text, p_number text, p_section text, p_title text,
  p_kind course_kind default 'lecture', p_credits numeric default null,
  p_location text default null, p_schedule_text text default null)
  returns text
  language plpgsql security invoker set search_path = public, pg_temp as $$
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
  select id, status, bb_term_code into v_term from terms where id = p_term_id;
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
end $$;

comment on function public.provision_course(text, text, text, text, text, course_kind, numeric, text, text) is
  'Enter (or correct) a course ahead of Blackboard: an expected row whose bb_course_id is the shell code the crawl will bind. SECURITY INVOKER; a bound course is left alone (230).';

create or replace function public.withdraw_expected_course(p_course_id text)
  returns boolean
  language plpgsql security invoker set search_path = public, pg_temp as $$
begin
  delete from courses where id = p_course_id and provisioning = 'expected';
  return found;
end $$;

comment on function public.withdraw_expected_course(text) is
  'Delete a course entered at onboarding that Blackboard has not bound; a bound course is never deleted here. SECURITY INVOKER (230).';

create or replace function public.activate_term(p_term_id text)
  returns text
  language plpgsql security invoker set search_path = public, pg_temp as $$
declare
  v_status text;
begin
  select status into v_status from terms where id = p_term_id for update;
  if not found then
    raise exception 'activate_term: no term %', p_term_id using errcode = '22023';
  end if;
  if v_status = 'active' then
    return p_term_id;
  end if;
  if v_status = 'archived' then
    raise exception 'activate_term: % is archived', p_term_id using errcode = '55000';
  end if;
  update terms set status = 'archived', archived_at = now() where status = 'active';
  update terms set status = 'active', activated_at = now() where id = p_term_id;
  return p_term_id;
end $$;

comment on function public.activate_term(text) is
  'Make a planned term the active one; the term active before it is archived (no longer crawled, kept read-only). SECURITY INVOKER (230).';

revoke all on function public.onboard_term(text, text, date, date) from public, anon;
revoke all on function public.provision_course(text, text, text, text, text, course_kind, numeric, text, text) from public, anon;
revoke all on function public.withdraw_expected_course(text) from public, anon;
revoke all on function public.activate_term(text) from public, anon;
grant execute on function public.onboard_term(text, text, date, date) to authenticated, db_test_runner;
grant execute on function public.provision_course(text, text, text, text, text, course_kind, numeric, text, text) to authenticated, db_test_runner;
grant execute on function public.withdraw_expected_course(text) to authenticated, db_test_runner;
grant execute on function public.activate_term(text) to authenticated, db_test_runner;

-- =============================================================================================
-- 5. bind_expected_courses
-- =============================================================================================
create or replace function public.bind_expected_courses(p_run_id uuid)
  returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  r record;
  v_code text;
  v_bound int := 0;
  v_unmatched int := 0;
  v_n int;
begin
  for r in
    select b.bb_course_id, b.payload->'course'->>'name' as course_name,
           (select e->>'name'
              from bb_raw m, jsonb_array_elements(coalesce(m.payload->'results', '[]'::jsonb)) e
             where m.run_id = p_run_id and m.kind = 'memberships' and e->>'id' = b.bb_course_id
             limit 1) as membership_name
      from bb_raw b
     where b.run_id = p_run_id and b.kind = 'course'
       and b.bb_course_id is not null
       and bb_resolve_course(b.bb_course_id) is null
  loop
    v_code := coalesce(bb_shell_code(r.course_name), bb_shell_code(r.membership_name));
    if v_code is null then
      v_unmatched := v_unmatched + 1;
      continue;
    end if;
    update courses c
       set bb_id = r.bb_course_id,
           bb_url = 'https://blackboard.syracuse.edu/ultra/courses/' || r.bb_course_id || '/outline',
           provisioning = 'bound',
           bound_at = now()
     where c.bb_course_id = v_code and c.provisioning = 'expected' and c.bb_id is null;
    get diagnostics v_n = row_count;
    if v_n = 1 then v_bound := v_bound + 1; else v_unmatched := v_unmatched + 1; end if;
  end loop;
  return jsonb_build_object('bound', v_bound, 'unmatched', v_unmatched);
end $$;

comment on function public.bind_expected_courses(uuid) is
  'Bind each shell of a registered run that resolves to no course to the expected course carrying its code (from the shell''s name). Called by run_transform before stage_courses (230).';

revoke all on function public.bind_expected_courses(uuid) from public, anon, authenticated, service_role;
grant execute on function public.bind_expected_courses(uuid) to db_test_runner;

-- =============================================================================================
-- 6. run_transform: 212's body plus one step
-- =============================================================================================
create or replace function run_transform(p_run_id uuid, p_trigger text default 'manual')
  returns bigint
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_id bigint;
  v_prev record;
  v_stages  jsonb := '{}'::jsonb;   -- {stage: counts}
  v_errors  jsonb := '[]'::jsonb;
  v_r       jsonb;
  v_cc      jsonb;
  v_hist    jsonb;
  v_started timestamptz;
  v_before  bigint;
  v_after   bigint;
  v_failed  int := 0;
  v_status  text;
  v_trigger text := case when p_trigger in ('manual','scheduled','app_request')
                         then p_trigger else 'manual' end;
begin
  -- Idempotent. A run that already has a FINISHED real sync_runs row is never folded twice: that
  -- row is returned as-is. A row still marked running is the one the claim opened (migration 135's
  -- trigger), and it is adopted below. The row is locked, so a second caller waits here and then
  -- reads the row the first one finished. A quarantine row is not a fold, so it is skipped here.
  select id, status into v_prev
    from sync_runs
   where run_id = p_run_id and scope is distinct from 'unregistered'
   order by id desc limit 1
     for update;
  if found and v_prev.status <> 'running' then
    return v_prev.id;
  end if;

  -- The guard. bb_raw accepts anon inserts, so "this run exists in bb_raw" proves nothing.
  if not exists (select 1 from agent_requests a
                  where a.kind = 'sync' and a.run_id = p_run_id) then
    raise exception
      'run % is not registered by an owner-authenticated sync request; refusing to fold it', p_run_id
      using hint = 'Insert or update an agent_requests row (kind = sync) with this run_id from an authenticated session first.';
  end if;

  if v_prev.id is not null then
    -- Adopt the row opened at claim. started_at stays the claim's; the trigger is this fold's.
    v_id := v_prev.id;
    update sync_runs set trigger = v_trigger where id = v_id;
  else
    insert into sync_runs (run_id, status, started_at, trigger, source, scope)
    values (p_run_id, 'running', now(), v_trigger, 'blackboard', 'all')
    returning id into v_id;
  end if;

  begin
    select count(*) into v_before from attention_items;

    -- Sprint 4, Phase 27 (230). A shell Stack entered ahead of Blackboard is bound to its expected
    -- course BEFORE stage_courses, which then resolves it like any other. The step records itself
    -- as the stage 'bind_courses' and fails alone, like 'bind' and 'history'.
    v_started := clock_timestamp();
    begin
      v_cc := coalesce(bind_expected_courses(p_run_id), '{}'::jsonb);
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'bind_courses', 'ok', v_cc, v_started, clock_timestamp(), null);
      v_stages := v_stages || jsonb_build_object('bind_courses', v_cc);
    exception when others then
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'bind_courses', 'failed', '{}'::jsonb, v_started, clock_timestamp(),
              left(sqlstate || ' ' || sqlerrm, 1000));
      v_stages := v_stages || jsonb_build_object('bind_courses', '{}'::jsonb);
      v_errors := v_errors || to_jsonb(left('bind_expected_courses: ' || sqlerrm, 1000));
    end;

    v_r := stage_courses(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('courses', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    -- stage_content belongs to Phase 8. Call it if it is installed; record an honest skipped
    -- row if it is not, rather than failing a whole sync over a function someone else owns.
    v_started := clock_timestamp();
    if to_regprocedure('public.stage_content(uuid)') is null then
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'content', 'skipped', '{}'::jsonb, v_started, clock_timestamp(),
              'stage_content not installed');
      v_stages := v_stages || jsonb_build_object('content', '{}'::jsonb);
      v_errors := v_errors || to_jsonb('stage_content not installed'::text);
    else
      begin
        execute 'select public.stage_content($1)' into v_cc using p_run_id;
        v_cc := coalesce(v_cc, '{}'::jsonb);
        insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
        values (v_id, 'content', 'ok', v_cc, v_started, clock_timestamp(), null);
        v_stages := v_stages || jsonb_build_object('content', v_cc);
      exception when others then
        insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
        values (v_id, 'content', 'failed', '{}'::jsonb, v_started, clock_timestamp(),
                left(sqlstate || ' ' || sqlerrm, 1000));
        v_stages := v_stages || jsonb_build_object('content', '{}'::jsonb);
        v_errors := v_errors || to_jsonb(left('stage_content: ' || sqlerrm, 1000));
      end;
    end if;

    -- Phase 26 (212). A gradebook column that is really an announcement-sourced row is bound to it
    -- BEFORE stage_assignments, which then matches the column by id and adds no second row. The
    -- step records itself as the stage 'bind' and fails alone, like 'content' and 'history'.
    v_started := clock_timestamp();
    begin
      v_cc := coalesce(bind_announcement_rows(p_run_id), '{}'::jsonb);
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'bind', 'ok', v_cc, v_started, clock_timestamp(), null);
      v_stages := v_stages || jsonb_build_object('bind', v_cc);
    exception when others then
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'bind', 'failed', '{}'::jsonb, v_started, clock_timestamp(),
              left(sqlstate || ' ' || sqlerrm, 1000));
      v_stages := v_stages || jsonb_build_object('bind', '{}'::jsonb);
      v_errors := v_errors || to_jsonb(left('bind_announcement_rows: ' || sqlerrm, 1000));
    end;

    v_r := stage_assignments(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('assignments', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    -- Phase 10a. Gradebook AFTER assignments, because stage_assignments is what creates and
    -- re-points assignments.bb_column_id, and attempts AFTER gradebook, because the file
    -- catalogue reads that link to decide which assignment a submission file belongs to.
    v_r := stage_gradebook(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('gradebook', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    v_r := stage_attempts(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('attempts', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    v_r := stage_announcements(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('announcements', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    v_r := stage_files(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('files', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    -- Phase 19. The per-crawl material history, AFTER stage_files: a file's history row carries
    -- the bb_files id that stage has just catalogued. material_history_record (132) writes no
    -- stage row of its own, so the row is written here, and the call sits in its own block so a
    -- failure in it is this stage's failure and nobody else's: the run reads partial.
    v_started := clock_timestamp();
    begin
      v_hist := coalesce(material_history_record(p_run_id), '{}'::jsonb);
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'history', 'ok', v_hist, v_started, clock_timestamp(), null);
      v_stages := v_stages || jsonb_build_object('history', v_hist);
    exception when others then
      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_id, 'history', 'failed', '{}'::jsonb, v_started, clock_timestamp(),
              left(sqlstate || ' ' || sqlerrm, 1000));
      v_stages := v_stages || jsonb_build_object('history', '{}'::jsonb);
      v_errors := v_errors || to_jsonb(left('material_history_record: ' || sqlerrm, 1000));
    end;

    v_r := stage_gaps(p_run_id, v_id);
    v_stages := v_stages || jsonb_build_object('gaps', v_r->'counts');
    if v_r->>'error' is not null then v_errors := v_errors || to_jsonb(v_r->>'error'); end if;

    select count(*) into v_after from attention_items;

    select count(*) into v_failed from sync_stage_runs
     where sync_run_id = v_id and status = 'failed';
    v_status := case when v_failed > 0 then 'partial' else 'ok' end;

    update sync_runs
       set status      = v_status,
           finished_at = clock_timestamp(),
           summary     = jsonb_build_object(
                           'stages',           v_stages,
                           'changes',          sync_change_lines(v_stages),
                           'attention_raised', greatest(v_after - v_before, 0),
                           'errors',           v_errors)
     where id = v_id;

  exception when others then
    -- Belt and braces: the stages catch their own errors, so reaching here means something
    -- outside them broke. Record it on the run rather than leaving a row stuck at running.
    update sync_runs
       set status = 'failed', finished_at = clock_timestamp(),
           notes  = btrim(coalesce(notes || ' | ', '') || left('driver: ' || sqlerrm, 500))
     where id = v_id;
  end;

  return v_id;
end $$;

comment on function run_transform(uuid, text) is
  'Fold one crawl into the typed tables. Refuses any run_id that no agent_requests row of kind '
  'sync has registered, because bb_raw takes anon inserts. Adopts the running sync_runs row the '
  'claim opened (migration 135), or inserts one when there is none; calls the stages in order '
  '(bind_courses, courses, content, bind, assignments, gradebook, attempts, announcements, files, '
  'history, gaps), and writes summary = {stages, changes, attention_raised, errors}. The '
  'bind_courses stage (230) binds a shell to the course Stack entered ahead of Blackboard; the bind '
  'stage (212) binds a gradebook column to the announcement-sourced row it is, before assignments. '
  'Idempotent: a run whose real sync_runs row has finished returns that id and does nothing.';

-- Privileges, as 135 left them.
revoke all on function public.run_transform(uuid, text) from public, anon, authenticated;
grant execute on function public.run_transform(uuid, text) to service_role;
grant execute on function public.run_transform(uuid, text) to db_test_runner;

-- =============================================================================================
-- 7. sync_crawl_scope: what the container's crawl reads instead of 'Fall 2026'
-- =============================================================================================
create or replace function public.sync_crawl_scope()
  returns jsonb
  stable
  language sql security definer set search_path = public, pg_temp as $$
  -- since = the earliest start minus 23 days, until = the latest end plus 31 days, at 04:00Z (New
  -- York midnight in EDT): for FALL26 alone exactly the window the crawler had hard-coded
  -- (2026-08-01 to 2027-01-15).
  select jsonb_build_object(
    'terms', coalesce(jsonb_agg(t.bb_term_name order by t.start_date), '[]'::jsonb),
    'since', to_char(min(t.start_date) - 23, 'YYYY-MM-DD') || 'T04:00:00.000Z',
    'until', to_char(max(t.end_date) + 31, 'YYYY-MM-DD') || 'T04:00:00.000Z')
    from terms t
   where t.status in ('planned', 'active') and t.bb_term_name is not null;
$$;

comment on function public.sync_crawl_scope() is
  'The crawl''s scope for the sync container: the Blackboard names of every planned and active term, '
  'and one date window around them for the calendar read. Returns {terms, since, until}; terms is '
  'empty and the dates null when no term qualifies. SECURITY DEFINER; sync_runner (230).';

revoke all on function public.sync_crawl_scope() from public, anon, authenticated, service_role;
grant execute on function public.sync_crawl_scope() to sync_runner, service_role, db_test_runner;

-- =============================================================================================
-- 8. Guard
-- =============================================================================================
do $$
declare
  v_src text;
  v_got text;
  v_scope jsonb;
begin
  select p.prosrc into v_src from pg_proc p where p.oid = 'public.run_transform(uuid, text)'::regprocedure;
  if position('bind_expected_courses(p_run_id)' in v_src) = 0
     or position('bind_expected_courses(p_run_id)' in v_src) > position('stage_courses(p_run_id, v_id)' in v_src) then
    raise exception 'FAIL 230: run_transform does not run bind_expected_courses before stage_courses';
  end if;
  if position('bind_announcement_rows(p_run_id)' in v_src) = 0
     or position('material_history_record' in v_src) = 0
     or position('stage_gaps(p_run_id, v_id)' in v_src) = 0 then
    raise exception 'FAIL 230: run_transform lost a stage of 212''s body';
  end if;

  select string_agg(p.proname, ',' order by p.proname) into v_got
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.prosecdef
     and has_function_privilege('sync_runner', p.oid, 'execute');
  if v_got is distinct from
     'sync_claim,sync_close,sync_crawl_scope,sync_enqueue,sync_file_outside_link,sync_file_pull_outcomes,sync_file_stored,sync_file_text_put,sync_file_worklist,sync_login_ok,'
     'sync_login_required,sync_next,sync_own_claims,sync_register_run,sync_request_announcement_review,sync_request_inbox_apply,'
     'sync_requeue_orphans,sync_run_outcome,sync_sweep_stale' then
    raise exception 'FAIL 230: sync_runner does not execute exactly the nineteen SECURITY DEFINER functions (got %)', v_got;
  end if;

  if has_function_privilege('anon', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('service_role', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('anon', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('authenticated', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('anon', 'public.provision_course(text, text, text, text, text, course_kind, numeric, text, text)', 'execute')
     or has_function_privilege('anon', 'public.onboard_term(text, text, date, date)', 'execute')
     or has_function_privilege('anon', 'public.activate_term(text)', 'execute')
     or has_function_privilege('anon', 'public.withdraw_expected_course(text)', 'execute')
     or has_function_privilege('anon', 'public.run_transform(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'public.run_transform(uuid, text)', 'execute') then
    raise exception 'FAIL 230: a function is executable beyond its intended roles';
  end if;

  if (select count(*) from terms where status = 'active') > 1 then
    raise exception 'FAIL 230: more than one active term';
  end if;
  if exists (select 1 from courses where provisioning <> 'bound') then
    raise exception 'FAIL 230: an existing course is not bound after the back-fill';
  end if;
  if course_bb_code('ist', '445', 'm001', 'SPRING27') <> 'IST.445.M001.SPRING27'
     or bb_shell_code('IST.471.M800.FALL26.Internship in Info Mgmt and Tech') <> 'IST.471.M800.FALL26'
     or bb_shell_code('Internship in Info Mgmt') is not null then
    raise exception 'FAIL 230: the shell code helpers';
  end if;
  if exists (select 1 from terms where id = 'FALL26') then
    v_scope := sync_crawl_scope();
    if not (v_scope->'terms') ? 'Fall 2026' then
      raise exception 'FAIL 230: sync_crawl_scope does not name Fall 2026 (%)', v_scope;
    end if;
  end if;
end $$;
