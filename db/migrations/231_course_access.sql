-- bb2dash :: db/migrations/231_course_access.sql
-- Sprint 4, Phase 27 (new-semester onboarding; intake 122). Block 230-239. Follows 230.
--
-- WHY. Stack's Spring 2027 shells reached his Blackboard memberships between 2026-12-14 11:06Z and
-- 2026-12-15 06:01Z (the first memberships row naming SPRING27), visible but LOCKED: a student sees
-- the card and cannot open the course. Stack (2026-12-17): "visible but locked" is the first step of a
-- new semester, and not every setup meets it, since a user may provision a semester after the courses
-- have opened. So a locked course is a state the pipeline must hold, never one it may require.
--
-- Until now the crawler crawled every in-scope membership the same way. A locked course answers its
-- content and gradebook reads with 403, so its 'course' row would carry empty lists: harmless for a
-- course with nothing stored yet, but for a course that locks later (a past term's shell, closed by
-- the school) it reads as a course whose items all went away. Since this phase the crawler
-- (ingest/bb_crawler.js, `courseLockState`) asks one cheap question first and, when Blackboard refuses
-- the course, posts a small row of kind 'course_locked' instead of crawling it. No stage reads that
-- kind except the one below, so nothing a locked course "lacks" is ever folded.
--
-- WHAT
--   1. courses.bb_access ('open' | 'locked', null until a crawl has said) and bb_access_at (when it
--      last changed).
--   2. bind_expected_courses(p_run_id), same signature and privileges as 230's, now also:
--        a. binds from 'course_locked' rows as from 'course' rows (a locked shell binds to its expected
--           course the first time a crawl lists it, before it opens), and
--        b. records each crawled course's access: 'locked' for a 'course_locked' row, 'open' for a
--           'course' row; bb_access_at moves only when the value changes.
--      Returns {bound, unmatched, locked, opened}: the two new counts are changes this run made.
--      run_transform is NOT replaced: it already runs this function as the stage 'bind_courses',
--      before stage_courses, in its own exception block (230).
--   3. transform_tick (136's body, two lines changed): a registered crawl folds once its calendar row
--      has landed and it holds a 'course', a 'course_locked' or the memberships row. Before, a run
--      with no 'course' row (every course locked, or no term in scope) never folded.
--   4. A guard block.
--
-- Additive: two nullable columns, two bodies replaced in place; no drop, no grant changed.

do $$
begin
  if to_regprocedure('public.bind_expected_courses(uuid)') is null
     or (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.bind_expected_courses(uuid)'))
        <> '8cb30acfe865185aa12caeb40096aa9a' then
    raise exception '231: bind_expected_courses is not 230''s body; apply 230 first, and nothing since may replace it';
  end if;
  if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.transform_tick()'))
     is distinct from '55572497390d8ef399a231fbdf267559' then
    raise exception '231: transform_tick is not 136''s body';
  end if;
end $$;

-- =============================================================================================
-- 1. courses.bb_access
-- =============================================================================================
alter table public.courses
  add column if not exists bb_access    text,
  add column if not exists bb_access_at timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'courses_bb_access_check') then
    alter table public.courses
      add constraint courses_bb_access_check check (bb_access is null or bb_access in ('open', 'locked'));
  end if;
end $$;

comment on column public.courses.bb_access is
  'What the last crawl that reached this course''s shell found: ''open'' (crawled in full) or ''locked'' '
  '(Blackboard lists the shell but refuses the student; nothing is read from it). Null until a crawl '
  'has said. Written only by bind_expected_courses (231).';
comment on column public.courses.bb_access_at is
  'When bb_access last changed (231).';

-- =============================================================================================
-- 2. bind_expected_courses
-- =============================================================================================
create or replace function public.bind_expected_courses(p_run_id uuid)
  returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  r record;
  v_code text;
  v_bound int := 0;
  v_unmatched int := 0;
  v_locked int := 0;
  v_opened int := 0;
  v_n int;
begin
  -- a. Bind: a crawled shell ('course') or a refused one ('course_locked') that resolves to no
  --    course binds to the ONE expected course carrying its code.
  for r in
    select b.bb_course_id, b.payload->'course'->>'name' as course_name,
           (select e->>'name'
              from bb_raw m, jsonb_array_elements(coalesce(m.payload->'results', '[]'::jsonb)) e
             where m.run_id = p_run_id and m.kind = 'memberships' and e->>'id' = b.bb_course_id
             limit 1) as membership_name
      from bb_raw b
     where b.run_id = p_run_id and b.kind in ('course', 'course_locked')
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

  -- b. Access: what this run found for each course it reached. A shell posted both ways in one run
  --    (it cannot be, but if it were) reads 'open': a full crawl is the stronger evidence.
  with seen as (
    select bb_resolve_course(b.bb_course_id) as course_id,
           case when bool_or(b.kind = 'course') then 'open' else 'locked' end as access
      from bb_raw b
     where b.run_id = p_run_id and b.kind in ('course', 'course_locked')
       and b.bb_course_id is not null
     group by 1
  ),
  changed as (
    update courses c
       set bb_access = s.access,
           bb_access_at = now()
      from seen s
     where s.course_id is not null and c.id = s.course_id
       and c.bb_access is distinct from s.access
    returning s.access
  )
  select count(*) filter (where access = 'locked'), count(*) filter (where access = 'open')
    into v_locked, v_opened
    from changed;

  return jsonb_build_object('bound', v_bound, 'unmatched', v_unmatched,
                            'locked', v_locked, 'opened', v_opened);
end $$;

comment on function public.bind_expected_courses(uuid) is
  'Bind each shell of a registered run (crawled, or refused as locked) that resolves to no course to the '
  'expected course carrying its code (from the shell''s name), then record each reached course''s access '
  '(open or locked). Called by run_transform before stage_courses, as the stage bind_courses (230, 231).';

revoke all on function public.bind_expected_courses(uuid) from public, anon, authenticated, service_role;
grant execute on function public.bind_expected_courses(uuid) to db_test_runner;

-- =============================================================================================
-- 3. transform_tick: a crawl with no course row folds too
-- =============================================================================================
-- 136 folds a registered crawl only once it holds a 'course' row and its calendar row. A run whose
-- every in-scope course is locked (a new term before the school opens it, a new user's first sync)
-- or whose scope names no term holds none, so it would never fold, and the sync container would wait
-- out its fold deadline on every pass. The calendar row still marks a complete crawl (runAll posts it
-- last); the first condition now also takes a 'course_locked' row or the memberships row, which runAll
-- posts first. Two lines change, in step 1 and step 4; the body is otherwise 136's, byte for byte
-- (md5 55572497390d8ef399a231fbdf267559 checked at the top). The quarantine of unregistered crawls
-- (step 2) is unchanged.
create or replace function public.transform_tick() returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  -- B-20. How long a claimed sync may go without completing before it is called interrupted.
  c_terminal_after constant interval := interval '30 minutes';
  v_minutes int := (extract(epoch from c_terminal_after) / 60)::int;   -- for the Inbox question
  v_folded int := 0; v_reaped int := 0; v_claimed int := 0; v_failed_req int := 0;
  v_quarantined int := 0;
  v_interrupted int := 0;
  v_runs jsonb := '[]'::jsonb;
  v_newest uuid; v_run bigint; v_q bigint;
  v_sync_in_flight boolean;
  v_res jsonb;
  v_was_folded boolean;
  v_ical jsonb := jsonb_build_object('collected', false, 'reason', 'not attempted');
  r record;
  q record;
begin
  -- 1. Fold every REGISTERED crawl that is complete and has never been folded, OLDEST FIRST. A
  --    crawl is complete when its calendar row has landed (the crawler posts it last), and by
  --    nothing else: an idle registered crawl is an unfinished one. Registration, not presence in
  --    bb_raw, is the authority.
  for r in
    select a.run_id,
           (select max(b.captured_at) from bb_raw b where b.run_id = a.run_id) as last_at
      from agent_requests a
     where a.kind = 'sync'
       and a.run_id is not null
       -- 'claimed' is the state during a crawl; 'done' covers a skill that closed its request
       -- before the next tick came round. Either way the owner asked for this run.
       and a.state in ('claimed','done')
       -- Never folded. The row opened at claim (135) is 'running' and is not a fold.
       and not exists (select 1 from sync_runs s
                        where s.run_id = a.run_id and s.scope is distinct from 'unregistered'
                          and s.status <> 'running')
       and exists (select 1 from bb_raw b where b.run_id = a.run_id and b.kind in ('course', 'course_locked', 'memberships'))
       and exists (select 1 from bb_raw b where b.run_id = a.run_id and b.kind = 'calendar')
     group by a.run_id
     order by 2
  loop
    v_run := run_transform(r.run_id, 'scheduled');
    v_folded := v_folded + 1;
    v_runs := v_runs || to_jsonb(v_run);
  end loop;

  -- 2. Quarantine. A complete crawl nobody registered is recorded once and then invisible to
  --    every later tick, so junk posted with the publishable key costs two rows and no data.
  --    Held off entirely while the owner has a sync in flight, because the crawler names the run
  --    and the skill can only register it once bb.runAll returns.
  select exists (select 1 from agent_requests a
                  where a.kind = 'sync' and a.state = 'claimed'
                    and a.claimed_at > now() - interval '30 minutes')
    into v_sync_in_flight;

  if not v_sync_in_flight then
    for r in
      select b.run_id
        from bb_raw b
       where b.kind = 'course'
         and not exists (select 1 from sync_runs s where s.run_id = b.run_id)
         and not exists (select 1 from agent_requests a
                          where a.kind = 'sync' and a.run_id = b.run_id)
       group by b.run_id
      having (exists (select 1 from bb_raw c where c.run_id = b.run_id and c.kind = 'calendar')
              or max(b.captured_at) < now() - interval '3 minutes')
    loop
      insert into sync_runs (run_id, status, started_at, finished_at, trigger, source, scope, notes)
      values (r.run_id, 'failed', now(), now(), 'scheduled', 'blackboard', 'unregistered',
              'unregistered run: no agent_requests row of kind sync claimed this run_id, and bb_raw accepts anon inserts. Recorded and ignored.')
      returning id into v_q;

      insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
      values (v_q, 'crawl', 'skipped',
              jsonb_build_object('run_id', r.run_id), now(), now(), 'unregistered run');

      v_quarantined := v_quarantined + 1;
    end loop;
  end if;

  -- 3. The terminal rule. A run still marked running after c_terminal_after is not running; it
  --    died with its session. Say so out loud instead of leaving "syncing..." on Home forever:
  --    the run reads interrupted, its claimed request is closed as failed, and Stack gets one
  --    Inbox item. Nothing is retried.
  for r in
    update sync_runs
       set status         = 'failed',
           interrupted_at = now(),
           finished_at    = coalesce(finished_at, now()),
           notes          = btrim(coalesce(notes || ' | ', '') || 'interrupted (reaped)')
     where status = 'running'
       and started_at < now() - c_terminal_after
    returning id, run_id
  loop
    v_reaped := v_reaped + 1;

    for q in
      update agent_requests a
         set state = 'failed', finished_at = now(), sync_run_id = r.id,
             result = jsonb_build_object('error', 'interrupted', 'sync_run_id', r.id)
       where a.kind = 'sync' and a.state = 'claimed' and a.run_id = r.run_id
      returning a.id
    loop
      perform raise_attention(
        r.id, 'stack_must_confirm', null, 'agent_request', 'agent_request:' || q.id, null, null, null,
        format('A Blackboard sync did not finish within %s minutes and was marked interrupted. Nothing from it was folded in. Press Sync to run it again.', v_minutes),
        null);
      v_interrupted := v_interrupted + 1;
    end loop;
  end loop;

  --    A claim that never registered a run has no sync_runs row to reap, so it is closed here.
  for q in
    update agent_requests a
       set state = 'failed', finished_at = now(),
           result = jsonb_build_object('error', 'interrupted before a run was registered')
     where a.kind = 'sync' and a.state = 'claimed' and a.run_id is null
       and coalesce(a.claimed_at, a.created_at) < now() - c_terminal_after
    returning a.id
  loop
    perform raise_attention(
      null, 'stack_must_confirm', null, 'agent_request', 'agent_request:' || q.id, null, null, null,
      format('A Blackboard sync was claimed but never started its crawl within %s minutes, and was marked interrupted. Press Sync to run it again.', v_minutes),
      null);
    v_interrupted := v_interrupted + 1;
  end loop;

  -- 4. Drain the transform requests the app queued. They fold the newest COMPLETE registered
  --    crawl; a newer one whose calendar row has not landed is still crawling and is left alone.
  --    'sync' requests are not drained: they need a logged-in Blackboard tab, so only the bb-sync
  --    skill can run one. The terminal rule above is the only thing here that closes one.
  select a.run_id into v_newest
    from agent_requests a
   where a.kind = 'sync' and a.run_id is not null
     and exists (select 1 from bb_raw b where b.run_id = a.run_id and b.kind in ('course', 'course_locked', 'memberships'))
     and exists (select 1 from bb_raw b where b.run_id = a.run_id and b.kind = 'calendar')
   order by (select max(b.captured_at) from bb_raw b where b.run_id = a.run_id) desc
   limit 1;

  for r in
    select id from agent_requests
     where state = 'queued' and kind = 'transform'
     order by created_at
     for update skip locked
  loop
    update agent_requests
       set state = 'claimed', claimed_at = now(), claimed_by = 'transform_tick'
     where id = r.id;

    begin
      if v_newest is null then
        update agent_requests
           set state = 'failed', finished_at = now(),
               result = jsonb_build_object('error', 'no registered crawl in bb_raw to transform')
         where id = r.id;
        v_failed_req := v_failed_req + 1;
      else
        -- run_transform is idempotent, so this folds the newest crawl only if nobody has folded
        -- it yet. Either way the answers Stack has given get applied: that is the whole point of
        -- a transform request, and before migration 042 it was the one thing it could not do.
        -- "Folded" is the fold pass's test: a row still running was opened at claim, not folded.
        v_was_folded := exists (select 1 from sync_runs s
                                 where s.run_id = v_newest
                                   and s.scope is distinct from 'unregistered'
                                   and s.status <> 'running');
        v_run := run_transform(v_newest, 'app_request');
        v_res := apply_resolutions();
        update agent_requests
           set state = 'done', finished_at = now(), sync_run_id = v_run, run_id = v_newest,
               result = (select jsonb_build_object('sync_run_id', s.id, 'run_id', s.run_id,
                                                   'status', s.status, 'summary', s.summary,
                                                   'folded_a_new_crawl', not v_was_folded,
                                                   'resolutions', v_res)
                           from sync_runs s where s.id = v_run)
         where id = r.id;
        v_claimed := v_claimed + 1;
      end if;
    exception when others then
      update agent_requests
         set state = 'failed', finished_at = now(),
             result = jsonb_build_object('error', left(sqlerrm, 500))
       where id = r.id;
      v_failed_req := v_failed_req + 1;
    end;
  end loop;

  -- 5. Collect the calendar feed's body if pg_net has it. Isolated: a pg_net problem must not
  --    cost us the fold, the terminal rule and the drain that already succeeded above.
  begin
    v_ical := ical_collect();
  exception when others then
    v_ical := jsonb_build_object('collected', false, 'error', left(sqlerrm, 300));
  end;

  return jsonb_build_object('folded', v_folded, 'sync_run_ids', v_runs,
                            'quarantined', v_quarantined,
                            'quarantine_held_for_sync', coalesce(v_sync_in_flight, false),
                            'reaped', v_reaped,
                            'interrupted_requests', v_interrupted,
                            'requests_done', v_claimed, 'requests_failed', v_failed_req,
                            'ical', v_ical,
                            'at', now());
end $$;

comment on function public.transform_tick() is
  'Scheduled every two minutes by pg_cron as the postgres role. Folds registered crawls whose '
  'calendar row has landed (and which hold a course, a locked course or the memberships row, 231), '
  'oldest first; quarantines complete crawls nobody registered (once '
  'each, and never while the owner has a sync in flight); applies the terminal rule (a run still '
  'running after 30 minutes reads failed and interrupted, its claimed sync request is closed as '
  'failed, a claimed request that never registered a run is closed the same way, and each closed '
  'request raises one Inbox item); drains queued agent_requests of kind transform - folding the '
  'newest complete registered crawl if it is unfolded and applying Stack''s answers either way - '
  'and finally collects the calendar feed''s pg_net response if it has arrived. It never runs a '
  'sync: that needs a logged-in Blackboard tab and belongs to the bb-sync skill.';

revoke all on function public.transform_tick() from public, anon, authenticated;
grant execute on function public.transform_tick() to service_role;
grant execute on function public.transform_tick() to db_test_runner;

-- =============================================================================================
-- 4. Guard
-- =============================================================================================
do $$
declare
  v_src text;
begin
  select p.prosrc into v_src from pg_proc p where p.oid = 'public.run_transform(uuid, text)'::regprocedure;
  if position('bind_expected_courses(p_run_id)' in v_src) = 0
     or position('bind_expected_courses(p_run_id)' in v_src) > position('stage_courses(p_run_id, v_id)' in v_src) then
    raise exception 'FAIL 231: run_transform does not run bind_expected_courses before stage_courses';
  end if;
  if not (select p.prosecdef from pg_proc p where p.oid = 'public.bind_expected_courses(uuid)'::regprocedure)
     or has_function_privilege('anon', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('service_role', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('sync_runner', 'public.bind_expected_courses(uuid)', 'execute') then
    raise exception 'FAIL 231: bind_expected_courses is not SECURITY DEFINER for run_transform alone';
  end if;
  select p.prosrc into v_src from pg_proc p where p.oid = 'public.transform_tick()'::regprocedure;
  if (length(v_src) - length(replace(v_src, 'course_locked', ''))) / length('course_locked') <> 2
     or position('b.kind = ''course''' in v_src) = 0 then
    raise exception 'FAIL 231: transform_tick does not carry the two widened conditions and 136''s quarantine';
  end if;
  if has_function_privilege('anon', 'public.transform_tick()', 'execute')
     or has_function_privilege('authenticated', 'public.transform_tick()', 'execute')
     or not has_function_privilege('service_role', 'public.transform_tick()', 'execute') then
    raise exception 'FAIL 231: transform_tick privileges moved';
  end if;
  if exists (select 1 from courses where bb_access is not null) then
    raise exception 'FAIL 231: a course carries bb_access before any crawl has said';
  end if;
end $$;
