-- bb2dash :: 247_tenant_jobs.sql
-- Phase 28, second half (tenancy). Background jobs run under row security, for one account at a time.
--
-- WHY: about sixty SECURITY DEFINER functions (the transforms under pg_cron, and what the sync,
-- apply, Workspace and ingest runners call) run as `postgres`, which bypasses row security. They
-- were written for one account: `select ... from courses where bb_course_id = ...`, `from
-- app_settings where id`, `from workspace_profile where id = 1`, the planner feed handed to the
-- assistant. With a second account each of those reads both accounts' rows, and a missed filter is
-- a leak into another student's dashboard or into the assistant's prompt. Adding `and owner_id =
-- ...` to every statement by hand would make isolation depend on never forgetting one.
--
-- DESIGN (D-10 in brief 128): those functions now belong to a role, `tenant_job`, that has no
-- BYPASSRLS and one policy per owned table: owner_id = private.acting_owner(). Each function's first
-- statement acts for the account that owns the job row it was handed (a run, a sync run, a request,
-- a Workspace request, a conversation, a document), through a private.act_for_* helper that reads
-- that row's owner and sets `bb2dash.acting_owner` for the transaction. From there the database
-- scopes every read and write, and a row default stamps every insert. A function handed an id that
-- does not exist acts for nobody: it sees nothing (once the bridge is off) and takes its own
-- not-found path. Bodies are otherwise unchanged (pg_get_functiondef after 246, one statement added).
--
-- The Blackboard sync container is the operator's (it holds Stack's Blackboard login): its
-- functions act for the operator, so it can never claim, crawl into, or pull files for another
-- account. A sync for another account needs that account's Blackboard session (Phase 29) and its own
-- entry points.
--
-- Queue claims (workspace_claim*, workspace_ingest_claim, inbox_apply_claim,
-- announcement_review_claim) stay `postgres`: they pick the next job across accounts by id and read
-- no account data. Two dispatchers that did read account data become per-account loops over an
-- unchanged body: transform_tick() (body now transform_tick_account()) and workspace_job_claim()
-- (body now workspace_job_claim_account()).
--
-- TRUST: `bb2dash.acting_owner` is a custom setting, settable by any session that can run SQL. Only
-- the runner logins (sync_runner, workspace_runner, inbox_apply_runner, workspace_ingest_runner) and
-- postgres run raw SQL; PostgREST clients cannot issue SET, and acting_owner() prefers auth.uid(),
-- so a signed-in user is always scoped to themselves whatever the setting says.
--
-- NEEDS 231 and 232 (Phase 27: course access, terms from memberships) applied first:
-- bind_expected_courses below is 232's body with the act-for line added, and transform_tick_account()
-- takes 231's transform_tick by rename. 248 makes 232's onboard_from_memberships per account.

do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'courses' and column_name = 'bb_access')
     or position('course_locked' in (select prosrc from pg_proc
                                       where oid = to_regprocedure('public.transform_tick()'))) = 0 then
    raise exception '247: apply Phase 27''s 231 (courses.bb_access, course_locked) first';
  end if;
  if to_regprocedure('public.onboard_from_memberships(uuid)') is null then
    raise exception '247: apply Phase 27''s 232 (onboard_from_memberships) first';
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 1. the role
-- ---------------------------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'tenant_job') then
    create role tenant_job nologin noinherit nobypassrls;
  end if;
end $$;
comment on role tenant_job is
  'Owns the background-job functions so they run under row security, scoped to the account in bb2dash.acting_owner (247). No login; no BYPASSRLS.';
-- postgres hands functions to the role (ALTER ... OWNER needs SET on it); it inherits nothing.
grant tenant_job to postgres with set true, inherit false;

grant usage on schema public, private, extensions to tenant_job;
grant select, insert, update, delete on all tables in schema public to tenant_job;
revoke all on public.profiles, public.invite_codes, public.invite_redemptions, public.tenancy_settings
  from tenant_job;
grant usage, select, update on all sequences in schema public to tenant_job;
grant execute on all functions in schema public to tenant_job;
grant execute on function private.acting_owner() to tenant_job;

-- ---------------------------------------------------------------------------------------------
-- 2. one policy per owned table; terms (the shared catalog) readable
-- ---------------------------------------------------------------------------------------------
do $$
declare r record;
begin
  for r in select c.relname from pg_class c
            where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
              and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'owner_id'
                           and not a.attisdropped)
            order by c.relname loop
    execute format('create policy %I on public.%I for all to tenant_job
                      using (owner_id = (select private.acting_owner()))
                      with check (owner_id = (select private.acting_owner()))',
                   r.relname || '_tenant_job', r.relname);
  end loop;
end $$;
create policy terms_tenant_job_read on public.terms for select to tenant_job using (true);

-- ---------------------------------------------------------------------------------------------
-- 3. acting for the owner of a job row
-- ---------------------------------------------------------------------------------------------
create or replace function private.operator_id() returns uuid
  language sql stable security definer set search_path = '' as $$
  select p.id from public.profiles p where p.is_operator order by p.created_at, p.id limit 1
$$;
comment on function private.operator_id() is 'The account that runs the service (Stack): the first operator profile (247).';

-- Each helper: the job row's owner becomes the acting account; an id that names no row clears it, so
-- the caller sees nothing rather than whatever an earlier statement acted for. A null id (a call made
-- outside any job, e.g. close_cleared_gaps(null, 'manual') from a session already acting) changes
-- nothing.
create or replace function private.act_for_owner_or_clear(p_owner uuid) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_owner is null then
    perform set_config('bb2dash.acting_owner', '', true);
  else
    perform private.act_for(p_owner);
  end if;
end $$;

create or replace function private.act_for_operator() returns void
  language plpgsql security definer set search_path = '' as $$
declare v uuid := private.operator_id();
begin
  if v is null then
    raise exception 'act_for_operator: no operator account' using errcode = '42704';
  end if;
  perform private.act_for(v);
end $$;

create or replace function private.act_for_run(p_run_id uuid) returns void
  language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if p_run_id is null then return; end if;
  select s.owner_id into v from public.sync_runs s
   where s.run_id = p_run_id and s.scope is distinct from 'unregistered' order by s.id limit 1;
  if v is null then
    select a.owner_id into v from public.agent_requests a where a.run_id = p_run_id order by a.id limit 1;
  end if;
  if v is null then
    select b.owner_id into v from public.bb_raw b where b.run_id = p_run_id order by b.id limit 1;
  end if;
  perform private.act_for_owner_or_clear(v);
end $$;

create or replace function private.act_for_sync_run(p_sync_run_id bigint) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_sync_run_id is null then return; end if;
  perform private.act_for_owner_or_clear((select s.owner_id from public.sync_runs s where s.id = p_sync_run_id));
end $$;

create or replace function private.act_for_request(p_request bigint) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_request is null then return; end if;
  perform private.act_for_owner_or_clear((select a.owner_id from public.agent_requests a where a.id = p_request));
end $$;

create or replace function private.act_for_workspace_request(p_request_id bigint) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_request_id is null then return; end if;
  perform private.act_for_owner_or_clear((select r.owner_id from public.workspace_requests r where r.id = p_request_id));
end $$;

create or replace function private.act_for_conversation(p_conversation_id uuid) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_conversation_id is null then return; end if;
  perform private.act_for_owner_or_clear((select c.owner_id from public.workspace_conversations c where c.id = p_conversation_id));
end $$;

create or replace function private.act_for_document(p_document_id bigint) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_document_id is null then return; end if;
  perform private.act_for_owner_or_clear((select d.owner_id from public.workspace_documents d where d.id = p_document_id));
end $$;

do $$
declare f text;
begin
  foreach f in array array['private.operator_id()', 'private.act_for_owner_or_clear(uuid)',
    'private.act_for_operator()', 'private.act_for_run(uuid)', 'private.act_for_sync_run(bigint)',
    'private.act_for_request(bigint)', 'private.act_for_workspace_request(bigint)',
    'private.act_for_conversation(uuid)', 'private.act_for_document(bigint)'] loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f);
    execute format('grant execute on function %s to tenant_job', f);
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. the job functions: act first, then run as tenant_job
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.run_transform(p_run_id uuid, p_trigger text DEFAULT 'manual'::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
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
end $function$;

CREATE OR REPLACE FUNCTION public.stage_announcements(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status text := 'ok';
  v_error  text;
  v_counts jsonb := '{}'::jsonb;
  v_seen int := 0; v_ins int := 0; v_upd int := 0; v_authors int := 0;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    with src as (
      select cr.id as course_id,
             a->>'id'                            as bb_item_id,
             nullif(a->>'title','')               as title,
             nullif(a->>'body','')                as body,
             nullif(a->>'created','')::timestamptz  as posted_at,
             nullif(a->>'modified','')::timestamptz as modified_at,
             case when jsonb_typeof(a->'isRead') = 'boolean' then (a->>'isRead')::boolean end as is_read,
             -- The crawler does not capture a creator yet (migration 033 header); read whichever
             -- key it lands on when W-16 adds it, rather than needing another migration.
             -- W-16's crawler sends `author` (display name or null) plus `authorSource`
             -- naming the key it came from; the older keys stay as a fallback for replaying
             -- payloads captured before that change.
             nullif(coalesce(a->>'author', a->>'creator', a->>'createdBy'), '') as author
        from bb_raw b
        join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
             lateral jsonb_array_elements(bb_jarray(b.payload->'announcements')) a
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(a->>'id','') <> ''
    ), ranked as (
      select distinct on (course_id, bb_item_id) * from src order by course_id, bb_item_id, posted_at desc nulls last
    ), upserted as (
      insert into announcements (course_id, bb_item_id, title, body, posted_at, modified_at, is_read, author)
      select course_id, bb_item_id, title, body, posted_at, modified_at, is_read, author from ranked
      on conflict (owner_id, course_id, bb_item_id) do update
        set title       = excluded.title,
            body        = excluded.body,
            posted_at   = excluded.posted_at,
            modified_at = excluded.modified_at,
            is_read     = excluded.is_read,
            author      = coalesce(excluded.author, announcements.author)
        where (announcements.title, announcements.body, announcements.posted_at,
               announcements.modified_at, announcements.is_read)
              is distinct from
              (excluded.title, excluded.body, excluded.posted_at,
               excluded.modified_at, excluded.is_read)
           or (excluded.author is not null and announcements.author is distinct from excluded.author)
      returning (xmax = 0) as inserted
    )
    select count(*) filter (where inserted),
           count(*) filter (where not inserted),
           (select count(*) from ranked),
           (select count(*) from ranked where author is not null)
      into v_ins, v_upd, v_seen, v_authors
      from upserted;

    v_counts := jsonb_build_object(
      'announcements_seen', v_seen,
      'inserted',           v_ins,
      'updated',            v_upd,
      'deleted',            0,
      'authors_captured',   v_authors);
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'announcements', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','announcements','status',v_status,'counts',v_counts,'error',v_error);
end $function$;

CREATE OR REPLACE FUNCTION public.stage_assignments(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status text := 'ok';
  v_error  text;
  v_counts jsonb := '{}'::jsonb;
  v_cols int := 0; v_skipped int := 0; v_ambiguous int := 0; v_linked int := 0;
  v_inserted int := 0; v_repointed int := 0; v_filled int := 0; v_overwritten int := 0;
  v_conflicts int := 0; v_out_of_term int := 0; v_mirror int := 0; v_url_set int := 0;
  v_settled int := 0; v_raised int := 0; v_shared int := 0; v_url_composed int := 0;
  v_expected int := 0;                     -- 220: new columns the class-day rule confirmed
  v_res jsonb := '{}'::jsonb;              -- apply_resolutions()'s counts, merged into ours
  v_n int; v_aid text; v_old_col text; v_new_id text;
  v_rule jsonb;                            -- 220: class_day_knowledge_check()'s answer, or null
  v_ann_day date;                          -- 223: the day an announcement row holds, or null
  v_bb_day date;                           -- 223: Blackboard's due day, in New York
  v_post_day boolean;                      -- 223: the held day is the post's, never Blackboard's
  v_post_pts boolean;                      -- 223: the held points are the post's, never Blackboard's
  v_reader_at boolean;                     -- 223: the reader's due_at question is open
  v_reader_day boolean;                    -- 223: the reader's due_date question is open
  v_reader_pts boolean;                    -- 223: the reader's points question is open
  v_held int := 0;                         -- 223: fields held for the reader's open question
  c record; a assignments%rowtype;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    -- ---------------------------------------------------------------------------------------
    -- 0. Apply the answers Stack has already given. The body of this lives in
    --    apply_resolutions() so that a queued agent_requests row of kind 'transform' can apply
    --    answers without a crawl to fold (finding F8); the counts are merged into ours
    --    unchanged, so sync_change_lines() still reads them from the assignments stage.
    -- ---------------------------------------------------------------------------------------
    v_res := apply_resolutions();

    drop table if exists pg_temp._bb_cols;
    create temp table _bb_cols on commit drop as
      select cr.id                                  as course_id,
             g->>'columnId'                         as column_id,
             btrim(g->>'name')                      as name,
             nullif(g->>'possible','')::numeric     as possible,
             nullif(g->>'due','')::timestamptz      as due_at,
             nullif(g->>'contentId','')             as content_id,
             nullif(g->>'submissionStatus','')      as sub_status,
             coalesce((g->>'isCalc')::boolean, false) as is_calc,
             b.captured_at
        from bb_raw b
        join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
             lateral jsonb_array_elements(bb_jarray(b.payload->'gradebook')) g
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(g->>'columnId','') <> '';

    for c in select * from _bb_cols order by course_id, column_id loop
      v_cols := v_cols + 1;

      -- Blackboard's own computed columns are not deliverables. Inserting "Total Score" as an
      -- assignment would put a number nobody has to hand in on the tracker.
      if c.is_calc or c.name ~* '^(total|total score|overall|weighted total|running total|final letter grade|final grade|letter grade)$' then
        v_skipped := v_skipped + 1;
        continue;
      end if;

      select count(*) into v_n from assignments
       where course_id = c.course_id and bb_column_id = c.column_id;

      if v_n > 1 then
        v_ambiguous := v_ambiguous + 1;
        v_shared := v_shared + 1;
        -- Phase 12b F-5 (084): this branch was reached BECAUSE every one of these rows already
        -- carries this column's id. That is a deliberate binding - Blackboard collects a whole
        -- packet of deliverables under one column - and since 075 the transform knows exactly
        -- what to do with it: restamp the liveness of every bound row and apply none of the
        -- column's values. Nothing is left for Stack to decide, so nothing is asked; the
        -- question below re-raised itself on every fold and was never answerable. The "which one
        -- does Blackboard mean?" question stays for the case it was written for - a column
        -- matched to several assignments by TITLE, none of which carries its id - and now lives
        -- in the fallback branch further down.
        -- Phase 12b X-3: shared column liveness restamp. Blackboard reported this column in this
        -- crawl, so every assignment bound to it was seen - whatever the values turn out to mean.
        -- Without this both rows keep a stale bb_last_seen, 065 calls them absent from Blackboard
        -- and the calendar push filters them out. The values stay untouched: which of the rows
        -- Blackboard's due date and points describe is still unknown, and 084 stopped asking
        -- because a deliberate shared column gives Stack nothing to answer.
        update assignments
           set bb_item_id   = coalesce(bb_item_id, c.content_id),
               bb_last_seen = greatest(coalesce(bb_last_seen, c.captured_at), c.captured_at)
         where course_id = c.course_id and bb_column_id = c.column_id
           and (bb_item_id   is distinct from coalesce(bb_item_id, c.content_id)
             or bb_last_seen is distinct from greatest(coalesce(bb_last_seen, c.captured_at), c.captured_at));
        get diagnostics v_n = row_count;
        v_mirror := v_mirror + v_n;

        continue;
      end if;

      v_aid := null; v_old_col := null;
      if v_n = 1 then
        select id into v_aid from assignments
         where course_id = c.course_id and bb_column_id = c.column_id;
      else
        -- No column match. Fall back to (course_id, title): an unbound row first, then a row
        -- whose stored column id is no longer in this run - that is a re-created Blackboard item.
        -- Phase 12b F-5 (084): if the title fits MORE THAN ONE such row, and none of them
        -- carries this column's id, the transform genuinely cannot tell which assignment
        -- Blackboard means. Binding one of them by `limit 1` would be a guess with a 1-in-N
        -- chance of being right, so ask instead - and, as in the shared-column branch, apply
        -- none of the column's values and bind nothing.
        select count(*) into v_n
          from assignments a2
         where a2.course_id = c.course_id
           and lower(a2.title) = lower(c.name)
           and (a2.bb_column_id is null
                or not exists (select 1 from _bb_cols k
                                where k.course_id = a2.course_id and k.column_id = a2.bb_column_id));

        if v_n > 1 then
          v_ambiguous := v_ambiguous + 1;
          if attention_keep_stands(c.course_id, 'column:' || c.column_id, 'bb_column_id',
               to_jsonb(c.name)) then
            v_settled := v_settled + 1;
          elsif raise_attention(p_sync_run_id, 'conflict', c.course_id, 'assignment',
               'column:' || c.column_id, 'bb_column_id',
               to_jsonb((select string_agg(a2.id, ', ' order by a2.id) from assignments a2
                          where a2.course_id = c.course_id
                            and lower(a2.title) = lower(c.name)
                            and (a2.bb_column_id is null
                                 or not exists (select 1 from _bb_cols k
                                                 where k.course_id = a2.course_id
                                                   and k.column_id = a2.bb_column_id)))),
               to_jsonb(c.name),
               format('%s: gradebook column "%s" is attached to more than one assignment, so the transform cannot tell which one Blackboard means. Which is it?',
                      c.course_id, c.name),
               jsonb_build_object('column_id', c.column_id, 'possible', c.possible, 'due', c.due_at))
          then v_raised := v_raised + 1; end if;
          continue;
        end if;

        select id, bb_column_id into v_aid, v_old_col
          from assignments a2
         where a2.course_id = c.course_id
           and lower(a2.title) = lower(c.name)
           and (a2.bb_column_id is null
                or not exists (select 1 from _bb_cols k
                                where k.course_id = a2.course_id and k.column_id = a2.bb_column_id))
         order by (a2.bb_column_id is not null), a2.id
         limit 1;

        if v_aid is not null then
          update assignments
             set bb_column_id = c.column_id,
                 source_ref   = case when v_old_col is null then source_ref
                                     else btrim(coalesce(source_ref || ' | ', '') ||
                                          'bb column re-created ' || v_old_col || ' -> ' || c.column_id) end
           where id = v_aid;
          if v_old_col is null then v_linked := v_linked + 1; else v_repointed := v_repointed + 1; end if;
        end if;
      end if;

      -- ------------------------------------------------------------------------------------
      -- New column, nothing to match: record it as a tentative Blackboard fact and ask.
      -- Phase 18 (126): the insert carries the column's contentId as bb_item_id, so step 2b
      -- can link it to its own Ultra page on this fold instead of the next.
      -- Phase 27 (220, Inbox 6336): an IST.352 Knowledge Check dated on a class day is what
      -- Stack has confirmed every time, so it is recorded as confirmed, under its component,
      -- with the rule cited, and nothing is asked. Any other new column is unchanged.
      -- ------------------------------------------------------------------------------------
      if v_aid is null then
        v_new_id := c.course_id || '/' || nullif(bb_slug(c.name), '');
        if v_new_id is null or exists (select 1 from assignments where id = v_new_id) then
          v_new_id := c.course_id || '/' || coalesce(nullif(bb_slug(c.name), ''), 'column')
                      || '-' || regexp_replace(c.column_id, '\D', '', 'g');
        end if;

        v_rule := class_day_knowledge_check(c.course_id, c.name, c.due_at, c.possible);

        insert into assignments (id, course_id, component_id, title, type, due_at, points_possible,
                                 bb_column_id, bb_item_id, bb_submission_status, bb_last_seen,
                                 submission, source, source_ref, confidence)
        values (v_new_id, c.course_id, (v_rule->>'component_id')::bigint,
                c.name, bb_assignment_type(c.name),
                case when bb_date_in_term(c.due_at) then c.due_at end,
                c.possible, c.column_id, c.content_id, c.sub_status, c.captured_at,
                -- 'unknown' is the column's default, written out so both cases read alike.
                case when v_rule is null then 'unknown' else 'blackboard' end::submission_channel,
                'blackboard',
                'Phase 9 transform, gradebook column ' || c.column_id || ' (type inferred from the column name)'
                  || coalesce(' | ' || (v_rule->>'cite'), ''),
                case when v_rule is null then 'tentative' else 'confirmed' end::confidence_level)
        on conflict (owner_id, id) do nothing;
        get diagnostics v_n = row_count;
        if v_n = 0 then
          v_skipped := v_skipped + 1;
          continue;
        end if;

        -- The rule requires an in-term date, so the out-of-term question below cannot apply.
        if v_rule is not null then
          v_expected := v_expected + 1;
          continue;
        end if;
        v_inserted := v_inserted + 1;

        if raise_attention(p_sync_run_id, 'stack_must_confirm', c.course_id, 'assignment',
             v_new_id, null, null, to_jsonb(c.name),
             format('%s: Blackboard has a gradebook column "%s" that bb2dash had no assignment for. It was added as a %s worth %s points; is that right, and does it belong on the tracker?',
                    c.course_id, c.name, bb_assignment_type(c.name),
                    coalesce(c.possible::text, 'an unrecorded number of')),
             jsonb_build_object('column_id', c.column_id, 'due', c.due_at,
                                'possible', c.possible, 'type_guess', bb_assignment_type(c.name),
                                'source', 'stage_assignments'))
        then v_raised := v_raised + 1; end if;

        if c.due_at is not null and not bb_date_in_term(c.due_at) then
          if attention_keep_stands(c.course_id, v_new_id, 'due_at', to_jsonb(c.due_at)) then
            v_settled := v_settled + 1;
          else
            v_out_of_term := v_out_of_term + 1;
            if raise_attention(p_sync_run_id, 'conflict', c.course_id, 'assignment',
                 v_new_id, 'due_at', null, to_jsonb(c.due_at),
                 format('%s: Blackboard gives "%s" a due date of %s, which is outside the term. It was left with no date rather than put on the tracker in the wrong year.',
                        c.course_id, c.name, to_char(c.due_at at time zone 'America/New_York', 'YYYY-MM-DD')),
                 jsonb_build_object('column_id', c.column_id, 'source', 'stage_assignments'))
            then v_raised := v_raised + 1; end if;
          end if;
        end if;
        continue;
      end if;

      select * into a from assignments where id = v_aid;

      -- 223: a row made from an announcement (by the reader, 211, or by hand from a post) holds the
      -- day and points the post gave. A new column's due date can be Blackboard's placeholder
      -- ("created + 1 day"; ECN.304 Quiz 5, 2026-10-26). A held value Blackboard never gave for this
      -- column (bb_gradebook keeps every crawl's columns) is the post's: a different Blackboard value
      -- is asked, never written over. A held value Blackboard gave before moves with Blackboard, as
      -- under 220. The held day is due_at's, else due_date, else event_start's (an in-class row).
      v_bb_day   := (c.due_at at time zone 'America/New_York')::date;
      v_ann_day  := null; v_post_day := false; v_post_pts := false;
      if a.source_ref like 'announcement %' then
        v_ann_day := coalesce((a.due_at at time zone 'America/New_York')::date, a.due_date,
                              (a.event_start at time zone 'America/New_York')::date);
        select coalesce(v_ann_day is not null
                        and not bool_or((g.due_at at time zone 'America/New_York')::date = v_ann_day), v_ann_day is not null),
               coalesce(a.points_possible is not null and not bool_or(g.possible = a.points_possible),
                        a.points_possible is not null)
          into v_post_day, v_post_pts
          from bb_gradebook g
         where g.course_id = c.course_id and g.column_id = c.column_id and g.run_id <> p_run_id;
      end if;
      -- 223: the reader's own open question on this row (any row: the reader also asks on rows it did
      -- not make). On due_at or points it holds that field: nothing written, nothing raised, because
      -- raise_attention keeps one open item per (kind, course, ref, field) and would overwrite the
      -- post's question. On due_date it stops a write to another day; the transform's own due_at
      -- question is a separate item and is still raised. Reads 183's open-item index.
      select coalesce(bool_or(ai.field = 'due_at'), false),
             coalesce(bool_or(ai.field = 'due_date'), false),
             coalesce(bool_or(ai.field = 'points_possible'), false)
        into v_reader_at, v_reader_day, v_reader_pts
        from attention_items ai
       where ai.kind = 'conflict' and ai.state = 'open'
         and coalesce(ai.course_id, '') = c.course_id and coalesce(ai.ref, '') = a.id
         and coalesce(ai.field, '') in ('due_at', 'due_date', 'points_possible')
         and ai.suggested->>'source' = 'announcement';

      -- ------------------------------------------------------------------------------------
      -- due_at
      -- ------------------------------------------------------------------------------------
      if c.due_at is not null and v_reader_at then
        v_held := v_held + 1;                   -- 223: held for the reader's open question
      elsif c.due_at is not null then
        if not bb_date_in_term(c.due_at) then
          if a.due_at is distinct from c.due_at then
            if attention_keep_stands(c.course_id, a.id, 'due_at', to_jsonb(c.due_at)) then
              v_settled := v_settled + 1;
            else
              v_out_of_term := v_out_of_term + 1; v_conflicts := v_conflicts + 1;
              if raise_attention(p_sync_run_id, 'conflict', c.course_id, 'assignment', a.id, 'due_at',
                   to_jsonb(coalesce(a.due_at::text, a.due_date::text, v_ann_day::text)), to_jsonb(c.due_at),
                   format('%s: Blackboard says "%s" is due %s, which is outside the term - the shell still carries a column from a previous year. bb2dash kept %s. Which is right?',
                          c.course_id, a.title,
                          to_char(c.due_at at time zone 'America/New_York', 'YYYY-MM-DD'),
                          coalesce(to_char(a.due_at at time zone 'America/New_York', 'YYYY-MM-DD'), to_char(a.due_date, 'YYYY-MM-DD'),
                                   to_char(v_ann_day, 'YYYY-MM-DD'), 'no date')),
                   jsonb_build_object('column_id', c.column_id, 'out_of_term', true, 'source', 'stage_assignments'))
              then v_raised := v_raised + 1; end if;
            end if;
          end if;

        elsif a.due_at is null and a.due_date is null
              and (coalesce(v_bb_day = v_ann_day, false) or not (v_post_day or v_reader_day)) then
          update assignments set due_at = c.due_at where id = a.id;
          v_filled := v_filled + 1;

        elsif a.due_at is null then
          -- Only the day was known. Same day means Blackboard is adding the clock time, which
          -- contradicts nothing; a different day is a real disagreement.
          if v_bb_day = a.due_date then
            update assignments set due_at = c.due_at where id = a.id;
            v_filled := v_filled + 1;
          elsif a.confidence in ('tentative','inferred') and not (v_post_day or v_reader_day) then
            update assignments
               set due_at = c.due_at,
                   due_date = v_bb_day
             where id = a.id;
            v_overwritten := v_overwritten + 1;
          elsif attention_keep_stands(c.course_id, a.id, 'due_at', to_jsonb(c.due_at)) then
            v_settled := v_settled + 1;
          else
            v_conflicts := v_conflicts + 1;
            if raise_attention(p_sync_run_id, 'conflict', c.course_id, 'assignment', a.id, 'due_at',
                 to_jsonb(coalesce(a.due_date, v_ann_day)::text), to_jsonb(c.due_at),
                 format('%s: bb2dash has "%s" due %s; Blackboard says %s.',
                        c.course_id, a.title, coalesce(a.due_date, v_ann_day),
                        to_char(c.due_at at time zone 'America/New_York', 'YYYY-MM-DD HH24:MI')),
                 jsonb_build_object('column_id', c.column_id, 'source', 'stage_assignments'))
            then v_raised := v_raised + 1; end if;
          end if;

        elsif a.due_at is distinct from c.due_at then
          if a.confidence in ('tentative','inferred')
             and not (v_post_day and v_bb_day is distinct from v_ann_day)
             and not (v_reader_day
                      and v_bb_day is distinct from (a.due_at at time zone 'America/New_York')::date) then
            update assignments set due_at = c.due_at where id = a.id;
            v_overwritten := v_overwritten + 1;
          elsif attention_keep_stands(c.course_id, a.id, 'due_at', to_jsonb(c.due_at)) then
            v_settled := v_settled + 1;
          else
            v_conflicts := v_conflicts + 1;
            if raise_attention(p_sync_run_id, 'conflict', c.course_id, 'assignment', a.id, 'due_at',
                 to_jsonb(a.due_at), to_jsonb(c.due_at),
                 format('%s: bb2dash has "%s" due %s; Blackboard says %s.',
                        c.course_id, a.title,
                        to_char(a.due_at at time zone 'America/New_York', 'YYYY-MM-DD HH24:MI'),
                        to_char(c.due_at at time zone 'America/New_York', 'YYYY-MM-DD HH24:MI')),
                 jsonb_build_object('column_id', c.column_id, 'source', 'stage_assignments'))
            then v_raised := v_raised + 1; end if;
          end if;
        end if;
      end if;

      -- ------------------------------------------------------------------------------------
      -- points_possible
      -- ------------------------------------------------------------------------------------
      if c.possible is not null and v_reader_pts then
        v_held := v_held + 1;                   -- 223: held for the reader's open question
      elsif c.possible is not null then
        if a.points_possible is null then
          update assignments set points_possible = c.possible where id = a.id;
          v_filled := v_filled + 1;
        elsif a.points_possible <> c.possible then
          if a.confidence in ('tentative','inferred') and not v_post_pts then
            update assignments set points_possible = c.possible where id = a.id;
            v_overwritten := v_overwritten + 1;
          elsif attention_keep_stands(c.course_id, a.id, 'points_possible',
                                      to_jsonb(c.possible)) then
            v_settled := v_settled + 1;
          else
            v_conflicts := v_conflicts + 1;
            if raise_attention(p_sync_run_id, 'conflict', c.course_id, 'assignment', a.id,
                 'points_possible', to_jsonb(a.points_possible), to_jsonb(c.possible),
                 format('%s: bb2dash has "%s" worth %s points; Blackboard says %s.',
                        c.course_id, a.title, a.points_possible, c.possible),
                 jsonb_build_object('column_id', c.column_id, 'source', 'stage_assignments'))
            then v_raised := v_raised + 1; end if;
          end if;
        end if;
      end if;

      -- ------------------------------------------------------------------------------------
      -- Blackboard's own bookkeeping. No syllabus ever claimed these, so they simply mirror.
      -- ------------------------------------------------------------------------------------
      update assignments
         set bb_submission_status = coalesce(c.sub_status, bb_submission_status),
             bb_item_id           = coalesce(bb_item_id, c.content_id),
             bb_last_seen         = greatest(coalesce(bb_last_seen, c.captured_at), c.captured_at)
       where id = a.id
         and (bb_submission_status is distinct from coalesce(c.sub_status, bb_submission_status)
           or bb_item_id           is distinct from coalesce(bb_item_id, c.content_id)
           or bb_last_seen         is distinct from greatest(coalesce(bb_last_seen, c.captured_at), c.captured_at));
      get diagnostics v_n = row_count;
      v_mirror := v_mirror + v_n;
    end loop;

    -- ---------------------------------------------------------------------------------------
    -- 2. Content items only ever add a link we do not already have.
    -- ---------------------------------------------------------------------------------------
    update assignments asg
       set bb_url = ci.url
      from (select * from (
              select cr.id as course_id, ci->>'id' as item_id,
                     bb_abs_url(coalesce(ci->>'url',
                                         ci->'detail'->>'url',
                                         ci->'detail'->'file'->>'url')) as url
                from bb_raw b
                join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
                     lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci
               where b.run_id = p_run_id and b.kind = 'course') q
             where q.url is not null) ci
     where asg.course_id = ci.course_id and asg.bb_item_id = ci.item_id and asg.bb_url is null;
    get diagnostics v_n = row_count;
    v_url_set := v_n;

    -- ---------------------------------------------------------------------------------------
    -- 2b. Phase 18 (126): a test item's own Ultra page, composed where bb_url is still null.
    --     Never over a value already there (a content item's url, or one Stack confirmed).
    -- ---------------------------------------------------------------------------------------
    update assignments asg
       set bb_url = assignment_bb_url(asg.course_id, asg.bb_item_id)
     where asg.bb_url is null
       and asg.bb_item_id is not null
       and assignment_bb_url(asg.course_id, asg.bb_item_id) is not null;
    get diagnostics v_n = row_count;
    v_url_composed := v_n;

    v_counts := jsonb_build_object(
      'columns_seen',        v_cols,
      'columns_skipped',     v_skipped,
      'ambiguous_columns',   v_ambiguous,
      'shared_columns',      v_shared,
      'linked_by_title',     v_linked,
      'repointed',           v_repointed,
      'inserted',            v_inserted,
      'expected_confirmed',  v_expected,
      'fields_filled',       v_filled,
      'fields_overwritten',  v_overwritten,
      'conflicts',           v_conflicts,
      'conflicts_settled',   v_settled,
      'out_of_term_dates',   v_out_of_term,
      'mirror_updates',      v_mirror,
      'urls_set',            v_url_set,
      'urls_composed',       v_url_composed,
      'resolutions_applied_blackboard', coalesce((v_res->>'applied_blackboard')::int, 0),
      'resolutions_applied_keep',       coalesce((v_res->>'applied_keep')::int, 0),
      'resolutions_applied_value',      coalesce((v_res->>'applied_value')::int, 0),
      'resolutions_unapplicable',       coalesce((v_res->>'unapplicable')::int, 0),
      'resolutions_unapplied',          coalesce((v_res->>'unapplied')::int, 0),
      'attention_raised',    v_raised,
      'held_for_reader',     v_held);
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'assignments', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','assignments','status',v_status,'counts',v_counts,'error',v_error);
end
$function$;

CREATE OR REPLACE FUNCTION public.stage_attempts(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status  text := 'ok';
  v_error   text;
  v_counts  jsonb := '{}'::jsonb;
  v_probed int := 0; v_seen int := 0; v_ins int := 0; v_files int := 0; v_errs int := 0;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    -- Every column the crawler probed, and every non-2xx among them. A column whose attempts
    -- call failed comes back with an empty `results`, so it must be counted here or it vanishes.
    select count(*),
           count(*) filter (where coalesce(e->>'status','') ~ '^[0-9]+$'
                              and ((e->>'status')::int < 200 or (e->>'status')::int > 299))
      into v_probed, v_errs
      from bb_raw b,
           lateral jsonb_array_elements(bb_jarray(b.payload->'attempts')) e
     where b.run_id = p_run_id and b.kind = 'course';

    -- One row per (course, attempt). `distinct on` collapses a column probed twice in one
    -- payload rather than leaning on ON CONFLICT to hide it.
    --
    -- Phase 10a round 2 (R2-6): the three dates and the score are parsed tolerantly, with 026's
    -- pattern. Every one of these keys is unverified until a live crawl, and a bare cast on an
    -- epoch-millisecond number would raise inside the single exception block below - losing the
    -- whole run's attempts over one field nobody can read.
    drop table if exists pg_temp._bb_att;
    create temp table _bb_att on commit drop as
      select distinct on (cr.id, r->>'id')
             cr.id                                          as course_id,
             b.bb_course_id                                 as bb_course_id,
             e->>'columnId'                                 as column_id,
             r->>'id'                                       as attempt_id,
             nullif(r->>'status','')                        as status,
             case when jsonb_typeof(r->'created') = 'number'
                    then to_timestamp((r->>'created')::numeric / 1000.0)
                  when jsonb_typeof(r->'created') = 'string'
                   and (r->>'created') ~ '^\d{4}-\d{2}-\d{2}[T ]'
                    then (r->>'created')::timestamptz
             end                                            as created_bb,
             case when jsonb_typeof(r->'submitted') = 'number'
                    then to_timestamp((r->>'submitted')::numeric / 1000.0)
                  when jsonb_typeof(r->'submitted') = 'string'
                   and (r->>'submitted') ~ '^\d{4}-\d{2}-\d{2}[T ]'
                    then (r->>'submitted')::timestamptz
             end                                            as submitted_bb,
             case when jsonb_typeof(r->'modified') = 'number'
                    then to_timestamp((r->>'modified')::numeric / 1000.0)
                  when jsonb_typeof(r->'modified') = 'string'
                   and (r->>'modified') ~ '^\d{4}-\d{2}-\d{2}[T ]'
                    then (r->>'modified')::timestamptz
             end                                            as modified_bb,
             case when jsonb_typeof(r->'score') = 'number'
                    then (r->>'score')::numeric
                  when jsonb_typeof(r->'score') = 'string'
                   and (r->>'score') ~ '^-?\d+(\.\d+)?$'
                    then (r->>'score')::numeric
             end                                            as score,
             nullif(r->>'feedback','')                      as feedback,
             nullif(r->>'studentComments','')               as student_comments,
             nullif(r->>'studentSubmission','')             as student_submission,
             case when jsonb_typeof(r->'exempt') = 'boolean' then (r->>'exempt')::boolean end as exempt,
             nullif(r->>'receipt','')                       as receipt,
             bb_jarray(r->'files')                          as files,
             b.captured_at                                  as seen_at,
             r                                              as raw
        from bb_raw b
        join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
             lateral jsonb_array_elements(bb_jarray(b.payload->'attempts')) e,
             lateral jsonb_array_elements(bb_jarray(e->'results')) r
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(e->>'columnId','') <> ''
         and coalesce(r->>'id','') <> ''
       order by cr.id, r->>'id', b.captured_at desc;

    select count(*) into v_seen from _bb_att;

    insert into bb_attempts (run_id, sync_run_id, course_id, column_id, attempt_id, status,
                             created_bb, submitted_bb, modified_bb, score, feedback,
                             student_comments, student_submission, exempt, receipt, files,
                             seen_at, raw)
    select p_run_id, p_sync_run_id, a.course_id, a.column_id, a.attempt_id, a.status,
           a.created_bb, a.submitted_bb, a.modified_bb, a.score, a.feedback,
           a.student_comments, a.student_submission, a.exempt, a.receipt, a.files,
           a.seen_at, a.raw
      from _bb_att a
    on conflict (run_id, course_id, attempt_id) do nothing;
    get diagnostics v_ins = row_count;

    -- Catalogue the files. No bytes: storage_path stays null until bb-sync step 4b fills it.
    -- assignment_id is set only when the column resolves to ONE assignment, the same rule
    -- v_gradebook_latest uses; an ambiguous column gets a file with no assignment rather than a
    -- file filed under the wrong one. Migration 052 keys each of these under its own
    -- attempt-<digits>/ folder, so it cannot collide with a file Stack staged.
    with refs as (
      select distinct on (a.bb_course_id, bb_abs_url(f->>'downloadUrl'))
             a.bb_course_id, a.course_id, a.column_id, a.attempt_id, a.seen_at,
             coalesce(nullif(btrim(f->>'name'), ''), 'untitled') as file_name,
             -- v4 (085): Blackboard's own `file.mimeType`, which v3 never had. Null on a v3
             -- payload, and the row is catalogued exactly as it was before.
             nullif(btrim(f->>'mime'), '')                       as mime_type,
             bb_abs_url(f->>'downloadUrl')                       as url
        from _bb_att a, lateral jsonb_array_elements(bb_jarray(a.files)) f
       where coalesce(f->>'downloadUrl','') <> ''
       order by a.bb_course_id, bb_abs_url(f->>'downloadUrl'), a.seen_at desc
    )
    insert into bb_files (run_id, bb_course_id, course_id, file_name, mime_type, source_url,
                          bucket, classified_by, classification_confidence, assignment_id,
                          attempt_id, text_status, captured_at, notes)
    select p_run_id, d.bb_course_id, d.course_id, d.file_name, d.mime_type, d.url,
           'my_submissions', 'blackboard', 1,
           (select case when count(*) = 1 then min(asg.id) end
              from assignments asg
             where asg.course_id = d.course_id and asg.bb_column_id = d.column_id),
           d.attempt_id, 'na', d.seen_at,
           'attempt file; bytes pulled by bb-sync step 4b'
      from refs d
    on conflict (owner_id, bb_course_id, source_url) do nothing;
    get diagnostics v_files = row_count;

    v_counts := jsonb_build_object(
      'columns_probed',   v_probed,
      'attempts_seen',    v_seen,
      'inserted',         v_ins,
      'files_catalogued', v_files,
      'errors',           v_errs);
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'attempts', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','attempts','status',v_status,'counts',v_counts,'error',v_error);
end $function$;

CREATE OR REPLACE FUNCTION public.stage_content(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_uid             uuid := null;  -- 247: was auth.uid(), the owner check below; tenant_job may not read auth, and row security now scopes a signed-in caller to itself
  v_inserted        integer := 0;
  v_updated         integer := 0;
  v_unchanged       integer := 0;
  v_existing        integer := 0;
  v_missing         integer := 0;
  v_missing_cleared integer := 0;
  v_rekeyed         integer := 0;
  v_fallbacks       integer := 0;
  v_duplicates      integer := 0;
  v_items           integer := 0;
  v_courses         integer := 0;
  v_bad_shells      integer := 0;
  v_bad_items       integer := 0;
  v_is_newest       boolean := true;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  if p_run_id is null then
    raise exception 'stage_content: p_run_id is required' using errcode = '22004';
  end if;

  if v_uid is not null and v_uid <> public.app_owner() then
    raise exception 'stage_content: caller % is not the bb2dash owner', v_uid
      using errcode = '42501';
  end if;

  -- Shells in this run that no courses row claims. Counted, skipped, never guessed.
  select count(*),
         coalesce(sum(jsonb_array_length(coalesce(r.payload -> 'content', '[]'::jsonb))), 0)
    into v_bad_shells, v_bad_items
    from bb_raw r
   where r.run_id = p_run_id
     and r.kind = 'course'
     and not exists (select 1
                       from courses c
                      where c.bb_id = r.bb_course_id
                         or c.bb_course_id = r.bb_course_id);

  -- ------------------------------------------------------------------------------------------
  -- 2a. Shape every item of the run once. Kept in a temp table because the insert, the update,
  --     the parent pass and the missing pass all read the same shaped set.
  --     rn      = 1 for the first occurrence of an item id in its course (the row that folds)
  --     path_rn > 1 for an item that shares its path with an earlier item of the course
  --     is_new  = no bb_content row holds this (course_id, bb_item_id) yet
  -- ------------------------------------------------------------------------------------------
  drop table if exists pg_temp._stage_items;

  create temporary table _stage_items on commit drop as
  with raw as (
    select r.bb_course_id,
           r.payload -> 'content' as content
      from bb_raw r
     where r.run_id = p_run_id
       and r.kind = 'course'
  ),
  resolved as (
    select raw.content, cr.id as course_id
      from raw
      left join lateral (
        select c.id
          from courses c
         where c.bb_id = raw.bb_course_id
            or c.bb_course_id = raw.bb_course_id
         order by (c.bb_id = raw.bb_course_id) desc, c.id
         limit 1
      ) cr on true
  ),
  expanded as (
    select rs.course_id, e.item, e.ord
      from resolved rs
      cross join lateral jsonb_array_elements(coalesce(rs.content, '[]'::jsonb))
                 with ordinality as e(item, ord)
     where rs.course_id is not null
  ),
  shaped as (
    select x.course_id,
           x.ord,
           x.item,
           x.item ->> 'id'                           as bb_item_id,
           x.item ->> 'path'                         as path,
           string_to_array(x.item ->> 'path', ' / ') as segs
      from expanded x
     where nullif(btrim(coalesce(x.item ->> 'path', '')), '') is not null
       and nullif(btrim(coalesce(x.item ->> 'id', '')), '') is not null
  )
  select
    s.course_id,
    s.ord,
    row_number() over (partition by s.course_id, s.bb_item_id order by s.ord) as rn,
    row_number() over (partition by s.course_id, s.path order by s.ord)       as path_rn,
    s.path,
    s.bb_item_id,
    nullif(btrim(coalesce(s.item ->> 'parentId', '')), '')                  as parent_item_id,
    not exists (select 1
                  from bb_content b
                 where b.course_id = s.course_id
                   and b.bb_item_id = s.bb_item_id)                          as is_new,
    -- Title fallback: an Ultra document whose title is the literal 'ultraDocumentBody'
    -- (or blank) is named after the folder that holds it.
    case when coalesce(btrim(s.item ->> 'title'), '') in ('', 'ultraDocumentBody')
         then case when array_length(s.segs, 1) > 1
                   then s.segs[array_length(s.segs, 1) - 1] || ' (document)'
                   else 'Untitled document' end
         else btrim(s.item ->> 'title') end                                as title,
    (coalesce(btrim(s.item ->> 'title'), '') in ('', 'ultraDocumentBody'))  as title_fallback,
    case s.item ->> 'type'
      when 'resource/x-bb-folder'            then 'folder'
      when 'resource/x-bb-lesson'            then 'learning_module'
      when 'resource/x-bb-file'              then 'file'
      when 'resource/x-bb-externallink'      then 'link'
      when 'resource/x-bb-courselink'        then 'course_link'
      when 'resource/x-bb-asmt-test-link'    then 'test'
      when 'resource/x-bb-asmt-survey-link'  then 'survey'
      else case
             when s.item ->> 'type' is null                       then 'document'
             when s.item ->> 'type' like 'resource/x-bb-blti%'    then 'lti'
             else 'other'
           end
    end                                                                    as item_kind,
    s.item ->> 'type'                                                      as bb_type,
    coalesce(s.item -> 'detail' -> 'file' ->> 'url',
             s.item -> 'detail' ->> 'url')                                 as url,
    nullif(btrim(coalesce(s.item ->> 'state', '')), '')                    as state,
    case
      when jsonb_typeof(s.item -> 'modified') = 'number'
        then to_timestamp((s.item ->> 'modified')::numeric / 1000.0)
      when jsonb_typeof(s.item -> 'modified') = 'string'
       and (s.item ->> 'modified') ~ '^\d{4}-\d{2}-\d{2}[T ]'
        then (s.item ->> 'modified')::timestamptz
    end                                                                    as modified_at,
    nullif(btrim(coalesce(s.item ->> 'body', '')), '')                     as body,
    (
      coalesce(nullif(s.item -> 'detail', 'null'::jsonb), '{}'::jsonb)
      || case when nullif(btrim(coalesce(s.item ->> 'description', '')), '') is null
              then '{}'::jsonb
              else jsonb_build_object('description', btrim(s.item ->> 'description')) end
    )                                                                      as detail_base
  from shaped s;

  select count(*),
         count(distinct course_id),
         count(*) filter (where rn = 1 and path_rn > 1),
         count(*) filter (where rn = 1 and title_fallback)
    into v_items, v_courses, v_duplicates, v_fallbacks
    from _stage_items;

  -- ------------------------------------------------------------------------------------------
  -- Only the NEWEST registered crawl writes. Folds do not arrive in crawl order (039 folds
  -- oldest first, and a crawl can be registered late), so an older run folded now would rename
  -- items back, clear missing marks a newer crawl set and stamp items a newer crawl carries.
  -- Same predicate, same reason, as stage_files (043) and stage_gradebook (056). "Registered",
  -- not "folded": a crawl waiting to be folded has no sync_runs row yet.
  -- ------------------------------------------------------------------------------------------
  select not exists (
           select 1
             from agent_requests r
            where r.kind = 'sync'
              and r.run_id is not null
              and r.run_id <> p_run_id
              and (select max(b.captured_at) from bb_raw b where b.run_id = r.run_id)
                  > (select max(b.captured_at) from bb_raw b where b.run_id = p_run_id))
    into v_is_newest;

  if v_is_newest then
    -- ----------------------------------------------------------------------------------------
    -- 2b. (139, R2-1) Re-key a re-created item. Per course and path: exactly one new item,
    --     exactly one stored row this run does not carry, and the same item_kind. The stored
    --     row takes the new id and keeps everything it holds; the old id joins previous_ids.
    --     The new item is then no longer new, so 2c skips it and 2e updates the row in place.
    --     171 (R3-5): only a row not already stamped missing_since is a target; a ghost from an
    --     earlier fold is not, whatever was later posted at its path.
    -- ----------------------------------------------------------------------------------------
    with new_items as (
      select s.course_id, s.bb_item_id, s.path, s.item_kind
        from _stage_items s
       where s.rn = 1
         and s.is_new
    ),
    gone_rows as (
      select b.id, b.course_id, b.bb_item_id, b.path, b.item_kind
        from bb_content b
       where b.course_id in (select distinct s.course_id from _stage_items s)
         and not exists (select 1
                           from _stage_items s
                          where s.course_id = b.course_id
                            and s.bb_item_id = b.bb_item_id)
         and coalesce(nullif(b.detail, 'null'::jsonb), '{}'::jsonb) ->> 'missing_since' is null
    ),
    pairs as (
      select n.bb_item_id as new_id, g.id as row_id, g.bb_item_id as old_id
        from new_items n
        join gone_rows g
          on g.course_id = n.course_id
         and g.path = n.path
         and g.item_kind is not distinct from n.item_kind
       where (select count(*) from new_items n2
               where n2.course_id = n.course_id and n2.path = n.path) = 1
         and (select count(*) from gone_rows g2
               where g2.course_id = n.course_id and g2.path = n.path) = 1
    ),
    rekeyed as (
      update bb_content b
         set bb_item_id  = p.new_id,
             detail      = coalesce(nullif(b.detail, 'null'::jsonb), '{}'::jsonb)
                           || jsonb_build_object(
                                'previous_ids',
                                case
                                  when jsonb_typeof(b.detail -> 'previous_ids') is distinct from 'array'
                                    then jsonb_build_array(p.old_id)
                                  when (b.detail -> 'previous_ids') @> to_jsonb(p.old_id)
                                    then b.detail -> 'previous_ids'
                                  else (b.detail -> 'previous_ids') || to_jsonb(p.old_id)
                                end),
             run_id      = p_run_id,
             captured_at = now()
        from pairs p
       where b.id = p.row_id
      returning 1
    )
    select count(*) into v_rekeyed from rekeyed;

    if v_rekeyed > 0 then
      update _stage_items s
         set is_new = false
       where s.is_new
         and exists (select 1
                       from bb_content b
                      where b.course_id = s.course_id
                        and b.bb_item_id = s.bb_item_id);
    end if;

    select count(*) filter (where rn = 1 and not is_new)
      into v_existing
      from _stage_items;

    -- ----------------------------------------------------------------------------------------
    -- 2c. Insert the items no row holds yet, on the (course_id, bb_item_id) key. parent_id is
    --     left alone here and resolved in 2d, because a parent can be inserted by this same
    --     statement.
    -- ----------------------------------------------------------------------------------------
    insert into bb_content as b
      (course_id, bb_item_id, title, item_kind, path, url,
       bb_type, state, modified_at, body, detail, run_id, captured_at)
    select s.course_id, s.bb_item_id, s.title, s.item_kind, s.path, s.url,
           s.bb_type, s.state, s.modified_at, s.body,
           nullif(s.detail_base, '{}'::jsonb), p_run_id, now()
      from _stage_items s
     where s.rn = 1
       and s.is_new
    on conflict (owner_id, course_id, bb_item_id) do nothing;
    get diagnostics v_inserted = row_count;

    -- ----------------------------------------------------------------------------------------
    -- 2d. parent_id of the new rows, by the payload's parentId. A parentId with no row in the
    --     course (the course root) gives null, which is why this is an outer join.
    -- ----------------------------------------------------------------------------------------
    update bb_content b
       set parent_id = p.id
      from _stage_items s
      left join bb_content p
             on p.course_id = s.course_id
            and p.bb_item_id = s.parent_item_id
     where s.rn = 1
       and s.is_new
       and b.course_id = s.course_id
       and b.bb_item_id = s.bb_item_id
       and b.parent_id is distinct from p.id;

    -- ----------------------------------------------------------------------------------------
    -- 2e. Rows that already exist: written only when a stored field differs, so `updated` is a
    --     count of real changes and an unchanged row keeps the run_id that last changed it.
    --     A returning item loses detail.missing_since here (the merge drops it).
    -- ----------------------------------------------------------------------------------------
    with target as (
      select b.id,
             s.title, s.item_kind, s.path, s.url, s.bb_type, s.state, s.modified_at, s.body,
             public.bb_content_path_history(b.detail, nullif(s.detail_base, '{}'::jsonb),
                                            b.path, s.path)                as detail,
             p.id                                                          as parent_id,
             (b.detail ->> 'missing_since' is not null)                    as was_missing
        from _stage_items s
        join bb_content b
          on b.course_id = s.course_id
         and b.bb_item_id = s.bb_item_id
        left join bb_content p
               on p.course_id = s.course_id
              and p.bb_item_id = s.parent_item_id
       where s.rn = 1
         and not s.is_new
    ),
    changed as (
      update bb_content b
         set title       = t.title,
             item_kind   = t.item_kind,
             path        = t.path,
             url         = t.url,
             bb_type     = t.bb_type,
             state       = t.state,
             modified_at = t.modified_at,
             body        = t.body,
             detail      = t.detail,
             parent_id   = t.parent_id,
             run_id      = p_run_id,
             captured_at = now()
        from target t
       where b.id = t.id
         and (   b.title       is distinct from t.title
              or b.item_kind   is distinct from t.item_kind
              or b.path        is distinct from t.path
              or b.url         is distinct from t.url
              or b.bb_type     is distinct from t.bb_type
              or b.state       is distinct from t.state
              or b.modified_at is distinct from t.modified_at
              or b.body        is distinct from t.body
              or b.detail      is distinct from t.detail
              or b.parent_id   is distinct from t.parent_id)
      returning t.was_missing
    )
    select count(*), count(*) filter (where was_missing)
      into v_updated, v_missing_cleared
      from changed;

    v_unchanged := v_existing - v_updated;

    -- ----------------------------------------------------------------------------------------
    -- 2f. Items the run did not carry are kept, not deleted, and stamped once with the run that
    --     first missed them (P-98). Keyed on bb_item_id. Scoped to the courses this run carried
    --     at least one item for, so a partial run never marks another course's tree missing.
    --     A re-keyed row now carries the new id, so it is not stamped.
    -- ----------------------------------------------------------------------------------------
    with marked as (
      update bb_content b
         set detail = coalesce(nullif(b.detail, 'null'::jsonb), '{}'::jsonb)
                      || jsonb_build_object('missing_since', p_run_id::text)
       where b.course_id in (select distinct s.course_id from _stage_items s)
         and not exists (select 1
                           from _stage_items s
                          where s.course_id = b.course_id
                            and s.bb_item_id = b.bb_item_id)
         and coalesce(nullif(b.detail, 'null'::jsonb), '{}'::jsonb) ->> 'missing_since' is null
      returning 1
    )
    select count(*) into v_missing from marked;
  end if;

  drop table if exists pg_temp._stage_items;

  return jsonb_build_object(
    'inserted',           v_inserted,
    'updated',            v_updated,
    'unchanged',          v_unchanged,
    'missing',            v_missing,
    'missing_cleared',    v_missing_cleared,
    'rekeyed',            v_rekeyed,
    'title_fallbacks',    v_fallbacks,
    'duplicate_paths',    v_duplicates,
    'unresolved_courses', v_bad_shells,
    'unresolved_items',   v_bad_items,
    'items',              v_items,
    'courses',            v_courses,
    'older_run',          not v_is_newest,
    'run_id',             p_run_id
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.stage_courses(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status  text := 'ok';
  v_error   text;
  v_counts  jsonb := '{}'::jsonb;
  v_seen int := 0; v_courses_updated int := 0;
  v_staff_ins int := 0; v_staff_linked int := 0; v_staff_updated int := 0;
  v_staff_conflict int := 0; v_role_unknown int := 0;
  v_staff_conflict_new int := 0;   -- 213: only a conflict raise_attention reports as new
  v_sched int := 0; v_raised int := 0; v_n int; v_unresolved int := 0;
  r record; t record; v_role staff_role; v_title text; v_url text; v_existing text;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    -- A shell in the crawl that matches no courses row would otherwise vanish from every stage.
    for r in
      select b.bb_course_id
        from bb_raw b
       where b.run_id = p_run_id and b.kind = 'course'
         and bb_resolve_course(b.bb_course_id) is null
    loop
      v_unresolved := v_unresolved + 1;
      if raise_attention(p_sync_run_id, 'stack_must_confirm', null, 'course',
           'shell:' || r.bb_course_id, null, null, to_jsonb(r.bb_course_id),
           format('The crawl returned Blackboard shell %s, which matches no course in bb2dash (neither bb_id nor bb_course_id). Which course is it, or should it be ignored?',
                  r.bb_course_id),
           jsonb_build_object('source', 'stage_courses', 'run_id', p_run_id))
      then v_raised := v_raised + 1; end if;
    end loop;

    for r in
      select b.bb_course_id, b.payload, b.captured_at,
             c.id as course_id, c.bb_course_id as bb_code
      from bb_raw b
      join courses c on c.id = bb_resolve_course(b.bb_course_id)
      where b.run_id = p_run_id and b.kind = 'course'
      order by c.id
    loop
      v_seen := v_seen + 1;

      -- Blackboard names a shell "<bb_course_id>.<title>"; the bare title is what title_bb holds.
      v_title := r.payload->'course'->>'name';
      if v_title is not null and v_title like r.bb_code || '.%' then
        v_title := substr(v_title, length(r.bb_code) + 2);
      end if;
      v_title := nullif(btrim(coalesce(v_title, '')), '');
      v_url   := 'https://blackboard.syracuse.edu/ultra/courses/' || r.bb_course_id || '/outline';

      update courses c
         set title_bb = coalesce(v_title, c.title_bb),
             bb_id    = r.bb_course_id,
             bb_url   = v_url
       where c.id = r.course_id
         and (c.title_bb is distinct from coalesce(v_title, c.title_bb)
           or c.bb_id   is distinct from r.bb_course_id
           or c.bb_url  is distinct from v_url);
      get diagnostics v_n = row_count;
      v_courses_updated := v_courses_updated + v_n;

      -- Teaching staff. Upsert on bb_user_id, link by name where the seed row has no id yet,
      -- and never invent a second instructor for one course.
      for t in
        select e->>'name' as name, e->>'email' as email, e->>'role' as role, e->>'userId' as user_id
        from jsonb_array_elements(bb_jarray(r.payload->'teachers')) e
      loop
        continue when t.user_id is null or coalesce(btrim(t.name), '') = '';

        v_role := bb_staff_role(t.role);
        if v_role is null then
          v_role_unknown := v_role_unknown + 1;
          if raise_attention(p_sync_run_id, 'stack_must_confirm', r.course_id, 'course_staff',
               'staff:' || t.user_id, 'role', null, to_jsonb(t.role),
               format('%s: Blackboard lists %s with role identifier "%s", which bb2dash does not recognise. What role is that?',
                      r.course_id, t.name, t.role),
               jsonb_build_object('name', t.name, 'email', t.email, 'bb_user_id', t.user_id))
          then v_raised := v_raised + 1; end if;
          continue;
        end if;

        if exists (select 1 from course_staff s
                    where s.course_id = r.course_id and s.bb_user_id = t.user_id) then
          update course_staff s set email = t.email
           where s.course_id = r.course_id and s.bb_user_id = t.user_id
             and s.email is null and t.email is not null;
          get diagnostics v_n = row_count;
          v_staff_updated := v_staff_updated + v_n;
          continue;
        end if;

        update course_staff s
           set bb_user_id = t.user_id,
               email      = coalesce(s.email, t.email)
         where s.course_id = r.course_id and s.bb_user_id is null
           and lower(s.name) = lower(t.name);
        get diagnostics v_n = row_count;
        if v_n > 0 then
          v_staff_linked := v_staff_linked + v_n;
          continue;
        end if;

        select string_agg(s.name, ', ' order by s.name) into v_existing
          from course_staff s
         where s.course_id = r.course_id and s.role = v_role and s.bb_user_id is null;

        if v_existing is not null then
          v_staff_conflict := v_staff_conflict + 1;
          if raise_attention(p_sync_run_id, 'conflict', r.course_id, 'course_staff',
               'staff:' || t.user_id, 'name', to_jsonb(v_existing), to_jsonb(t.name),
               format('%s already records %s as %s; Blackboard''s shell lists %s. Same person under another name, or an extra one?',
                      r.course_id, v_existing, v_role, t.name),
               jsonb_build_object('bb_user_id', t.user_id, 'email', t.email, 'role', v_role))
          then v_raised := v_raised + 1; v_staff_conflict_new := v_staff_conflict_new + 1; end if;
          continue;
        end if;

        insert into course_staff (course_id, name, role, email, bb_user_id, source)
        values (r.course_id, btrim(t.name), v_role, t.email, t.user_id, 'blackboard');
        v_staff_ins := v_staff_ins + 1;
      end loop;

      -- Meetings: deliberately not written. See the header.
      v_n := jsonb_array_length(bb_jarray(r.payload->'schedule'));
      v_sched := v_sched + v_n;
      if v_n > 0 then
        if raise_attention(p_sync_run_id, 'data_gap', r.course_id, 'course',
             'schedule', 'meetings', null, to_jsonb(v_n),
             format('%s: Blackboard''s schedule endpoint returned %s entries. bb2dash has never seen a non-empty schedule payload, so the transform does not write meetings from it yet - the shape has to be read from a real payload first.',
                    r.course_id, v_n),
             jsonb_build_object('source', 'stage_courses', 'run_id', p_run_id))
        then v_raised := v_raised + 1; end if;
      end if;
    end loop;

    v_counts := jsonb_build_object(
      'courses_seen',     v_seen,
      'courses_unresolved', v_unresolved,
      'courses_updated',  v_courses_updated,
      'staff_inserted',   v_staff_ins,
      'staff_linked',     v_staff_linked,
      'staff_updated',    v_staff_updated,
      'staff_conflicts',  v_staff_conflict,
      'staff_conflicts_new', v_staff_conflict_new,
      'staff_role_unknown', v_role_unknown,
      'schedule_entries', v_sched,
      'meetings_written', 0,
      'attention_raised', v_raised);
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'courses', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','courses','status',v_status,'counts',v_counts,'error',v_error);
end $function$;

CREATE OR REPLACE FUNCTION public.stage_files(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status text := 'ok';
  v_error  text;
  v_counts jsonb := '{}'::jsonb;
  v_refs int := 0; v_session int := 0; v_matched_url int := 0; v_url_updated int := 0;
  v_inserted int := 0; v_name_drift int := 0; v_protected int := 0; v_missing int := 0;
  v_cleared int := 0; v_raised int := 0; v_n int;
  v_links jsonb := '{}'::jsonb;
  v_superseded jsonb := '{}'::jsonb;
  v_sessions jsonb := '{}'::jsonb;
  v_is_newest boolean := true;
  s record;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    drop table if exists pg_temp._bb_refs;
    create temp table _bb_refs on commit drop as
      select cr.id as course_id, b.bb_course_id, b.captured_at,
             ci->>'id'                       as content_id,
             nullif(ci->>'path','')          as path,
             nullif(e->>'name','')           as file_name,
             bb_abs_url(e->>'url')           as url,
             nullif(e->>'mime','')           as mime
        from bb_raw b
        join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
             lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci,
             lateral jsonb_array_elements(bb_jarray(ci->'embeddedFiles')) e
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(e->>'url','') <> ''
      union
      select cr.id, b.bb_course_id, b.captured_at,
             ci->>'id',
             nullif(ci->>'path',''),
             nullif(coalesce(ci->'detail'->'file'->>'name', ci->>'title'), ''),
             bb_abs_url(ci->'detail'->'file'->>'url'),
             null
        from bb_raw b
        join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
             lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(ci->'detail'->'file'->>'url','') <> '';

    select count(*) into v_refs from _bb_refs;

    -- Session-scoped URLs 403 once the Blackboard session ends, so cataloguing one produces an
    -- entry nothing can ever download. Skip it and say so out loud.
    for s in select * from _bb_refs where url ~ '/sessions/' loop
      v_session := v_session + 1;
      if raise_attention(p_sync_run_id, 'data_gap', s.course_id, 'bb_file',
           coalesce(s.content_id,'?') || '/' || coalesce(s.file_name,'?'), 'source_url',
           null, to_jsonb(s.url),
           format('%s: "%s" is only reachable through a session-scoped Blackboard URL, which stops working when the session ends, so it was not added to the file catalog. It needs a durable bbcswebdav link.',
                  s.course_id, coalesce(s.file_name, s.path, s.content_id)),
           jsonb_build_object('content_id', s.content_id, 'path', s.path, 'source', 'stage_files'))
      then v_raised := v_raised + 1; end if;
    end loop;

    -- 1. Known by URL. Only the label can have drifted; the file_name feeds bb_file_relpath and
    --    the Storage key, so it is noted, never rewritten under a stored object.
    update bb_files f
       set path  = coalesce(f.path, d.path),
           notes = case when f.file_name is distinct from d.file_name
                        then btrim(coalesce(f.notes || ' | ', '') ||
                             'blackboard name now "' || coalesce(d.file_name,'?') || '"')
                        else f.notes end
      from (select distinct on (bb_course_id, url) * from _bb_refs
             where url !~ '/sessions/' order by bb_course_id, url, file_name) d
     where f.bb_course_id = d.bb_course_id and f.source_url = d.url
       and f.superseded_by is null and f.classified_by is distinct from 'stack'
       and (f.path is null and d.path is not null
            or (f.file_name is distinct from d.file_name
                and position('blackboard name now "' || coalesce(d.file_name,'?') || '"' in coalesce(f.notes,'')) = 0));
    get diagnostics v_n = row_count;
    v_name_drift := v_n;

    select count(distinct f.id) into v_matched_url
      from bb_files f join _bb_refs d
        on f.bb_course_id = d.bb_course_id and f.source_url = d.url
     where d.url !~ '/sessions/';

    -- 2. Known by identity, URL moved (the instructor re-uploaded: same item, new rid).
    update bb_files f
       set source_url = d.url,
           run_id     = p_run_id,
           notes      = btrim(coalesce(f.notes || ' | ', '') ||
                        'source_url changed ' || to_char(d.captured_at, 'YYYY-MM-DD') ||
                        '; stored bytes may be stale')
      from (select distinct on (bb_course_id, content_id, file_name) * from _bb_refs
             where url !~ '/sessions/' order by bb_course_id, content_id, file_name, captured_at desc) d
     where f.bb_course_id = d.bb_course_id and f.content_id = d.content_id
       and f.file_name = d.file_name and f.source_url is distinct from d.url
       and f.superseded_by is null and f.classified_by is distinct from 'stack'
       and not exists (select 1 from bb_files g
                        where g.bb_course_id = d.bb_course_id and g.source_url = d.url and g.id <> f.id);
    get diagnostics v_n = row_count;
    v_url_updated := v_n;

    -- 3. Genuinely new. Bucket comes from the existing rule classifier; no bytes are fetched.
    with fresh as (
      select distinct on (d.bb_course_id, d.url) d.*
        from _bb_refs d
       where d.url !~ '/sessions/'
         and not exists (select 1 from bb_files f
                          where f.bb_course_id = d.bb_course_id and f.source_url = d.url)
         and not exists (select 1 from bb_files f
                          where f.bb_course_id = d.bb_course_id and f.content_id = d.content_id
                            and f.file_name = d.file_name)
       order by d.bb_course_id, d.url, d.captured_at desc
    )
    insert into bb_files (run_id, bb_course_id, course_id, content_id, path, file_name,
                          mime_type, source_url, bucket, classified_by, classification_confidence,
                          captured_at, notes)
    select p_run_id, f.bb_course_id, f.course_id, f.content_id, f.path,
           coalesce(f.file_name, 'untitled'), f.mime,
           f.url, classify_bb_file(f.path, coalesce(f.file_name,''), f.mime),
           'rule', 0.6, f.captured_at,
           'catalogued by the Phase 9 transform; bytes not downloaded'
      from fresh f
    on conflict (owner_id, bb_course_id, source_url) do nothing;
    get diagnostics v_n = row_count;
    v_inserted := v_n;

    -- 4. Seen again. A marker is a claim about Blackboard, and Blackboard has just contradicted
    --    it: this crawl found the file. Whether the marker came from a truncated crawl, a
    --    crawler build that could not see embedded files, or the instructor genuinely removing
    --    and re-posting the file, the honest thing is to take it off. Without this the marker is
    --    one-way and a single bad crawl condemns a live file forever.
    --    Phase 10a: my_submissions is excluded here for the same reason it is excluded from the
    --    marking step below - this stage reads the content tree, never the attempts payload, so
    --    it has nothing to say about a submission file in either direction.
    update bb_files f
       set notes = nullif(btrim(regexp_replace(regexp_replace(
                     f.notes,
                     '\s*\|?\s*missing_since_run=[0-9a-fA-F-]{36}', '', 'g'),
                     '^\s*\|\s*', '')), '')
     where f.notes like '%missing_since_run=%'
       and f.superseded_by is null
       and f.classified_by is distinct from 'stack'
       and f.bucket <> 'my_submissions'
       and (exists (select 1 from _bb_refs d
                     where d.bb_course_id = f.bb_course_id and d.url = f.source_url)
         or exists (select 1 from _bb_refs d
                     where d.bb_course_id = f.bb_course_id and d.content_id = f.content_id
                       and d.file_name = f.file_name));
    get diagnostics v_n = row_count;
    v_cleared := v_n;

    -- 4b. Replaced in its own item (Phase 18, 122). Before the missing pass, so a re-uploaded
    --     file is superseded by its replacement instead of being called gone. The function
    --     applies 037's newest-crawl guard itself.
    v_superseded := supersede_replaced_files(p_run_id, p_sync_run_id);
    v_raised := v_raised + coalesce((v_superseded->>'asked')::int, 0);

    -- 5. Gone from Blackboard - but only the NEWEST crawl gets to say so. Replaying an older
    --    run would otherwise declare every file that crawler build could not see as missing.
    --    "Newest" is measured across every crawl the owner REGISTERED (agent_requests.run_id),
    --    not across the ones that already have a sync_runs row. A crawl that has not been folded
    --    yet has no sync_runs row, so the old test called the older of two pending crawls the
    --    newest and let it declare live files missing - which is how 037's 22 wrong notes
    --    happened, and 039's oldest-first fold order makes that the normal case, not the edge.
    select not exists (
             select 1
               from agent_requests r
              where r.kind = 'sync'
                and r.run_id is not null
                and r.run_id <> p_run_id
                and (select max(b.captured_at) from bb_raw b where b.run_id = r.run_id)
                    > (select max(b.captured_at) from bb_raw b where b.run_id = p_run_id))
      into v_is_newest;

    if v_is_newest then
      -- One marker while the file is gone - never a DELETE. Step 4 takes it off again if a
      -- later crawl finds the file, so this is a claim that can be withdrawn, not a life sentence.
      --
      -- Phase 10a (R2-3): my_submissions is NOT a claim this stage is entitled to make. A
      -- submission file's download URL lives in payload->'attempts', which this stage never
      -- reads, so it can never appear in _bb_refs and would be marked missing on the very fold
      -- that catalogued it - telling Stack the file he just submitted is "no longer in
      -- Blackboard". stage_attempts owns those rows; this stage owns the content tree.
      update bb_files f
         set notes = btrim(coalesce(f.notes || ' | ', '') || 'missing_since_run=' || p_run_id::text)
       where f.superseded_by is null
         and f.classified_by is distinct from 'stack'
         and f.bucket <> 'my_submissions'
         and coalesce(f.notes, '') not like '%missing_since_run=%'
         and exists (select 1 from _bb_refs d where d.bb_course_id = f.bb_course_id)
         and not exists (select 1 from _bb_refs d
                          where d.bb_course_id = f.bb_course_id and d.url = f.source_url)
         and not exists (select 1 from _bb_refs d
                          where d.bb_course_id = f.bb_course_id and d.content_id = f.content_id
                            and d.file_name = f.file_name);
      get diagnostics v_n = row_count;
      v_missing := v_n;
    end if;

    -- 6. Reading <-> file links (Phase 12b M-2). Whatever this fold catalogued in the `readings`
    --    bucket is offered to link_reading_files: exactly one matching reading links, several
    --    raise one Inbox row, none is left alone. It runs over every unlinked readings-bucket row,
    --    not only this run's, so a rule improvement picks up the backlog on the next fold; a row
    --    that is already linked is never revisited, which is what makes a replay write nothing.
    v_links := link_reading_files(p_sync_run_id);
    v_raised := v_raised + coalesce((v_links->>'attention_raised')::int, 0);

    -- 7. Week and session links (Phase 18, 123). After the reading links, because a reading's
    --    date is the strongest way to a session. Fills only null week_no / session_id.
    v_sessions := link_file_sessions(p_sync_run_id);
    v_raised := v_raised + coalesce((v_sessions->>'attention_raised')::int, 0);

    select count(distinct f.id) into v_protected
      from bb_files f join _bb_refs d
        on f.bb_course_id = d.bb_course_id and f.source_url = d.url
     where f.classified_by = 'stack' or f.superseded_by is not null;

    v_counts := jsonb_build_object(
      'file_refs',            v_refs,
      'session_scoped_skipped', v_session,
      'matched_by_url',       v_matched_url,
      'name_notes_added',     v_name_drift,
      'source_url_updated',   v_url_updated,
      'inserted',             v_inserted,
      'marked_missing',       v_missing,
      'missing_cleared',      v_cleared,
      'missing_skipped_older_run', not v_is_newest,
      'protected_rows_untouched', v_protected,
      'deleted',              0,
      'reading_links',        v_links,
      'superseded_auto',      v_superseded,
      'session_links',        v_sessions,
      'attention_raised',     v_raised);
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'files', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','files','status',v_status,'counts',v_counts,'error',v_error);
end
$function$;

CREATE OR REPLACE FUNCTION public.stage_gaps(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status text := 'ok';
  v_error  text;
  v_counts jsonb := '{}'::jsonb;
  v_scheme int; v_dates int; v_read int; v_files int;
  v_closed jsonb;  -- 114
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    -- 114: close what has cleared before raising what is still missing (R-56, B-29).
    v_closed := close_cleared_gaps(p_sync_run_id, 'fold');

    insert into attention_items (raised_by, kind, course_id, entity, ref, field, question, suggested)
    select p_sync_run_id, 'missing', c.id, 'course', c.id, 'grading_scheme',
           format('%s has no grading scheme recorded, so nothing can forecast a grade for it. What is the grading method?', c.id),
           jsonb_build_object('source', 'stage_gaps')
      from courses c
     where not exists (select 1 from grading_schemes g where g.course_id = c.id)
       and not attention_answered('missing', c.id, c.id, 'grading_scheme')
    on conflict (owner_id, kind, (coalesce(course_id,'')), (coalesce(ref,'')), (coalesce(field,'')))
      where state = 'open'
    do nothing;
    get diagnostics v_scheme = row_count;

    insert into attention_items (raised_by, kind, course_id, entity, ref, field, question, suggested)
    select p_sync_run_id, 'missing', a.course_id, 'assignment', a.id, 'due_at',
           format('%s: "%s" has no date at all - not in the syllabus, not in Blackboard. When is it due?',
                  a.course_id, a.title),
           jsonb_build_object('source', 'stage_gaps', 'type', a.type)
      from assignments a
     where a.due_at is null and a.due_date is null and a.event_start is null
       and not attention_answered('missing', a.course_id, a.id, 'due_at')
    on conflict (owner_id, kind, (coalesce(course_id,'')), (coalesce(ref,'')), (coalesce(field,'')))
      where state = 'open'
    do nothing;
    get diagnostics v_dates = row_count;

    insert into attention_items (raised_by, kind, course_id, entity, ref, field, question, suggested)
    select p_sync_run_id, 'data_gap', r.course_id, 'reading', r.id::text, 'for_date',
           format('%s: the reading "%s" is not tied to a class date, so it cannot appear in the tracker.',
                  r.course_id, left(r.citation, 120)),
           jsonb_build_object('source', 'stage_gaps')
      from readings r
     where r.for_date is null
       and not attention_answered('data_gap', r.course_id, r.id::text, 'for_date')
    on conflict (owner_id, kind, (coalesce(course_id,'')), (coalesce(ref,'')), (coalesce(field,'')))
      where state = 'open'
    do nothing;
    get diagnostics v_read = row_count;

    insert into attention_items (raised_by, kind, course_id, entity, ref, field, question, suggested)
    select p_sync_run_id, 'data_gap', f.course_id, 'bb_file', f.id::text, 'storage_path',
           format('%s: "%s" is in the catalog but its bytes were never stored, so it cannot be opened or searched.',
                  coalesce(f.course_id, f.bb_course_id), f.file_name),
           jsonb_build_object('source', 'stage_gaps', 'source_url', f.source_url)
      from bb_files f
     where f.storage_path is null and f.superseded_by is null
       -- Phase 10a (R2-4): a pulled-back submission file is catalogued with no bytes ON PURPOSE,
       -- by stage_attempts, moments before this stage runs in the same transaction. bb-sync step
       -- 4b downloads it seconds later and nothing here would ever clear the item, so raising one
       -- puts a permanent question in the Inbox about a state that resolves itself. Step 4b
       -- reports the files it genuinely could not pull instead. A file Stack STAGED has a null
       -- attempt_id and is not excluded: if its bytes go missing, the gap is the right signal.
       and not (f.bucket = 'my_submissions' and f.attempt_id is not null)
       -- 161: an outside link (cbo.gov, sec.gov, ...) has no Blackboard bytes to store.
       and not bb_file_is_outside_link(f.source_url)
       -- 164: nor does a Blackboard file whose link redirects to another site (outside_url).
       and f.outside_url is null
       and not attention_answered('data_gap', f.course_id, f.id::text, 'storage_path')
    on conflict (owner_id, kind, (coalesce(course_id,'')), (coalesce(ref,'')), (coalesce(field,'')))
      where state = 'open'
    do nothing;
    get diagnostics v_files = row_count;

    v_counts := jsonb_build_object(
      'courses_without_scheme', v_scheme,
      'assignments_without_date', v_dates,
      'readings_without_date',  v_read,
      'files_without_bytes',    v_files,
      'attention_raised',       v_scheme + v_dates + v_read + v_files,
      'gaps_closed',            coalesce((v_closed->>'closed')::int, 0));  -- 114
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'gaps', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','gaps','status',v_status,'counts',v_counts,'error',v_error);
end $function$;

CREATE OR REPLACE FUNCTION public.stage_gradebook(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_status  text := 'ok';
  v_error   text;
  v_counts  jsonb := '{}'::jsonb;
  v_seen int := 0; v_attempted int := 0; v_ins int := 0; v_dupes int := 0;
  v_unresolved int := 0; v_totals int := 0; v_attendance int := 0; v_items int := 0;
  v_graded int := 0;
  v_new int := 0; v_changed int := 0;
  v_is_newest boolean := true;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  begin
    -- Every gradebook entry in the crawl, resolvable or not. Counted before anything is filtered
    -- so a shell that matches no course is visible as a difference, not as a silent drop.
    select count(*) into v_seen
      from bb_raw b,
           lateral jsonb_array_elements(bb_jarray(b.payload->'gradebook')) g
     where b.run_id = p_run_id and b.kind = 'course'
       and coalesce(g->>'columnId', '') <> '';

    select count(distinct b.bb_course_id) into v_unresolved
      from bb_raw b
     where b.run_id = p_run_id and b.kind = 'course'
       and bb_resolve_course(b.bb_course_id) is null;

    -- One row per (course, column). `distinct on` collapses a shell that repeats a column id
    -- inside a single payload; without it the insert would rely on ON CONFLICT to do the same
    -- job and the duplicate would be counted twice.
    drop table if exists pg_temp._bb_gb;
    create temp table _bb_gb on commit drop as
      select distinct on (cr.id, g->>'columnId')
             cr.id                                        as course_id,
             g->>'columnId'                               as column_id,
             btrim(g->>'name')                            as name,
             nullif(g->>'position','')::int               as position,
             nullif(g->>'contentId','')                   as content_id,
             nullif(g->>'categoryId','')                  as category_id,
             nullif(g->>'possible','')::numeric           as possible,
             nullif(g->>'due','')::timestamptz            as due_at,
             nullif(g->>'calc','')                        as calc_type,
             coalesce((g->>'isCalc')::boolean, false)     as is_calc,
             nullif(g->>'aggregation','')                 as aggregation,
             case when jsonb_typeof(g->'visible') = 'boolean' then (g->>'visible')::boolean end         as visible,
             case when jsonb_typeof(g->'gradesReleased') = 'boolean' then (g->>'gradesReleased')::boolean end as grades_released,
             nullif(g->>'multipleAttempts','')::int       as multiple_attempts,
             nullif(g->>'attemptsLeft','')::int           as attempts_left,
             nullif(g->>'effectiveScore','')::numeric     as effective_score,
             nullif(g->>'manualScore','')::numeric        as manual_score,
             nullif(g->'displayGrade'->>'score','')::numeric as display_score,
             nullif(g->'displayGrade'->>'grade','')       as display_grade,
             case when jsonb_typeof(g->'displayGrade'->'isOverride') = 'boolean'
                  then (g->'displayGrade'->>'isOverride')::boolean end                                  as is_override,
             case when jsonb_typeof(g->'isExempt') = 'boolean' then (g->>'isExempt')::boolean end       as is_exempt,
             nullif(g->>'feedback','')                    as feedback,
             nullif(g->>'submissionStatus','')            as submission_status,
             nullif(g->'lastAttempt'->>'status','')       as last_attempt_status,
             nullif(g->'lastAttempt'->>'created','')::timestamptz   as last_attempt_created,
             nullif(g->'lastAttempt'->>'submitted','')::timestamptz as last_attempt_submitted,
             nullif(g->'lastAttempt'->>'score','')::numeric         as last_attempt_score,
             b.captured_at                                as seen_at,
             g                                            as raw,
             -- column_kind, in the Contract's order. 034's total-name regex is repeated verbatim.
             case
               when coalesce((g->>'isCalc')::boolean, false)
                    and (g->'formula'->>'isTotalCalculation' = 'true'
                         or btrim(g->>'name') ~* '^(total|total score|overall|weighted total|running total|final letter grade|final grade|letter grade)$')
                 then 'total'
               when coalesce((g->>'isCalc')::boolean, false) then 'calc_other'
               when btrim(g->>'name') ~* 'letter grade'      then 'letter'
               when bb_assignment_type(btrim(g->>'name')) = 'attendance' then 'attendance'
               else 'item'
             end                                          as column_kind
        from bb_raw b
        join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
             lateral jsonb_array_elements(bb_jarray(b.payload->'gradebook')) g
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(g->>'columnId', '') <> ''
         and coalesce(btrim(g->>'name'), '') <> ''
       order by cr.id, g->>'columnId', b.captured_at desc;

    select count(*),
           count(*) filter (where column_kind = 'total'),
           count(*) filter (where column_kind = 'attendance'),
           count(*) filter (where column_kind = 'item')
      into v_attempted, v_totals, v_attendance, v_items
      from _bb_gb;

    -- Phase 10a round 2 (R2-7): only the NEWEST registered crawl may report score movement.
    -- Folds do not arrive in crawl order - 039 folds oldest-first and a crawl can be registered
    -- late - so an older run compared against the mirror's newer rows would report every value it
    -- carries as "changed", and the Activity feed would tell Stack his grades moved when all that
    -- happened was a replay. Same predicate, same reason, as stage_files (043). "Registered", not
    -- "folded": a crawl waiting to be folded has no sync_runs row yet.
    select not exists (
             select 1
               from agent_requests r
              where r.kind = 'sync'
                and r.run_id is not null
                and r.run_id <> p_run_id
                and (select max(b.captured_at) from bb_raw b where b.run_id = r.run_id)
                    > (select max(b.captured_at) from bb_raw b where b.run_id = p_run_id))
      into v_is_newest;

    -- Score movement, measured BEFORE the insert: comparing against the newest row from any
    -- earlier run. A column with no earlier row at all reads as "previously null", so the first
    -- gradebook run reports the grades it found rather than reporting silence.
    if v_is_newest then
      select count(*) filter (where n.effective_score is not null and p.effective_score is null),
             count(*) filter (where p.effective_score is not null
                                and p.effective_score is distinct from n.effective_score)
        into v_new, v_changed
        from _bb_gb n
        left join lateral (
          select gb.effective_score
            from bb_gradebook gb
           where gb.course_id = n.course_id and gb.column_id = n.column_id
             and gb.run_id <> p_run_id
           order by gb.seen_at desc, gb.id desc
           limit 1) p on true
       where n.column_kind = 'item';
    end if;

    insert into bb_gradebook (
      run_id, sync_run_id, course_id, column_id, name, position, content_id, category_id,
      possible, due_at, calc_type, is_calc, is_total, column_kind, aggregation, visible,
      grades_released, multiple_attempts, attempts_left, effective_score, manual_score,
      display_score, display_grade, is_override, is_exempt, feedback, submission_status,
      last_attempt_status, last_attempt_created, last_attempt_submitted, last_attempt_score,
      seen_at, raw)
    select p_run_id, p_sync_run_id, n.course_id, n.column_id, n.name, n.position, n.content_id,
           n.category_id, n.possible, n.due_at, n.calc_type, n.is_calc,
           (n.column_kind = 'total'), n.column_kind, n.aggregation, n.visible,
           n.grades_released, n.multiple_attempts, n.attempts_left, n.effective_score,
           n.manual_score, n.display_score, n.display_grade, n.is_override, n.is_exempt,
           n.feedback, n.submission_status, n.last_attempt_status, n.last_attempt_created,
           n.last_attempt_submitted, n.last_attempt_score, n.seen_at, n.raw
      from _bb_gb n
    on conflict (run_id, course_id, column_id) do nothing;
    get diagnostics v_ins = row_count;

    v_dupes := greatest(v_attempted - v_ins, 0);

    -- Phase 12b S-1 (P-grades-7, Stack's answer 5; DECISIONS 2026-09-17), narrowed by 087 (CR-3).
    -- The one sanctioned sync write to planner state: an assignment whose gradebook column has
    -- just been given a score, or a different score, reads "Graded" without Stack clicking
    -- anything. Every condition is in the statement - the score is NEW OR CHANGED in this run,
    -- this fold actually mirrored the run (so a replay does nothing), newest crawl only, the
    -- column bound to exactly one assignment, not exempt, forward-only from the four values
    -- AUTO_GRADED_FROM lists - and nothing but `status` is written. A status Stack moved back
    -- himself therefore stands until Blackboard's score really moves.
    if v_is_newest and v_ins > 0 then
      insert into assignment_progress (assignment_id, status)
      select distinct a.id, 'graded'::progress_status
        from _bb_gb n
        join assignments a on a.course_id = n.course_id and a.bb_column_id = n.column_id
        left join lateral (
          select gb.effective_score
            from bb_gradebook gb
           where gb.course_id = n.course_id and gb.column_id = n.column_id
             and gb.run_id <> p_run_id
           order by gb.seen_at desc, gb.id desc
           limit 1) prev on true
       where n.column_kind = 'item'
         and n.effective_score is not null
         and prev.effective_score is distinct from round(n.effective_score, 3)
         and coalesce(n.is_exempt, false) = false
         and (select count(*) from assignments a2
               where a2.course_id = n.course_id and a2.bb_column_id = n.column_id) = 1
      on conflict (owner_id, assignment_id) do update
         set status = 'graded'
       where assignment_progress.status in ('not_started', 'planned', 'in_progress', 'submitted');
      get diagnostics v_graded = row_count;
    end if;

    v_counts := jsonb_build_object(
      'columns_seen',       v_seen,
      'inserted',           v_ins,
      'duplicates_skipped', v_dupes,
      'courses_unresolved', v_unresolved,
      'totals',             v_totals,
      'attendance',         v_attendance,
      'items',              v_items,
      'scores_new',         v_new,
      'scores_changed',     v_changed,
      'auto_graded',        v_graded,
      'older_run',          not v_is_newest);
  exception when others then
    v_status := 'failed';
    v_error  := left(sqlstate || ' ' || sqlerrm, 1000);
    v_counts := '{}'::jsonb;
  end;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (p_sync_run_id, 'gradebook', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('stage','gradebook','status',v_status,'counts',v_counts,'error',v_error);
end $function$;

CREATE OR REPLACE FUNCTION public.supersede_replaced_files(p_run_id uuid, p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_examined   int := 0;
  v_superseded int := 0;
  v_asked      int := 0;
  v_is_newest  boolean;
  v_settled    boolean;
  v_cands      bigint[];
  f            record;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  if p_run_id is null then
    raise exception 'supersede_replaced_files: p_run_id is required';
  end if;

  -- 037's guard: newest across every crawl the owner registered, not only the folded ones.
  select not exists (
           select 1
             from agent_requests r
            where r.kind = 'sync'
              and r.run_id is not null
              and r.run_id <> p_run_id
              and (select max(b.captured_at) from bb_raw b where b.run_id = r.run_id)
                  > (select max(b.captured_at) from bb_raw b where b.run_id = p_run_id))
    into v_is_newest;

  if not v_is_newest then
    return jsonb_build_object('examined', 0, 'superseded', 0, 'asked', 0, 'older_run', true);
  end if;

  for f in
    with refs as (
      -- The crawl's file references, read exactly as stage_files reads them.
      select b.bb_course_id,
             ci->>'id'              as content_id,
             nullif(e->>'name', '') as file_name,
             bb_abs_url(e->>'url')  as url
        from bb_raw b,
             lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci,
             lateral jsonb_array_elements(bb_jarray(ci->'embeddedFiles')) e
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(e->>'url', '') <> ''
      union
      select b.bb_course_id,
             ci->>'id',
             nullif(coalesce(ci->'detail'->'file'->>'name', ci->>'title'), ''),
             bb_abs_url(ci->'detail'->'file'->>'url')
        from bb_raw b,
             lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci
       where b.run_id = p_run_id and b.kind = 'course'
         and coalesce(ci->'detail'->'file'->>'url', '') <> ''
    ),
    crawl as (
      select * from refs where url !~ '/sessions/'
    ),
    -- 160: every file reference of every registered crawl, to tell which URLs have ever sat
    -- together in one content item.
    seen as materialized (
      select b.run_id, b.bb_course_id, ci->>'id' as content_id, bb_abs_url(e->>'url') as url
        from bb_raw b,
             lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci,
             lateral jsonb_array_elements(bb_jarray(ci->'embeddedFiles')) e
       where b.kind = 'course'
         and b.run_id in (select r.run_id from agent_requests r
                           where r.kind = 'sync' and r.run_id is not null)
         and coalesce(e->>'url', '') <> ''
      union
      select b.run_id, b.bb_course_id, ci->>'id', bb_abs_url(ci->'detail'->'file'->>'url')
        from bb_raw b,
             lateral jsonb_array_elements(bb_jarray(b.payload->'content')) ci
       where b.kind = 'course'
         and b.run_id in (select r.run_id from agent_requests r
                           where r.kind = 'sync' and r.run_id is not null)
         and coalesce(ci->'detail'->'file'->>'url', '') <> ''
    ),
    eligible as (
      select bf.*
        from bb_files bf
       where bf.superseded_by is null
         and bf.classified_by is distinct from 'stack'
         and bf.bucket <> 'my_submissions'
         and exists (select 1 from crawl c where c.bb_course_id = bf.bb_course_id)
         and not exists (select 1 from crawl c
                          where c.bb_course_id = bf.bb_course_id and c.url = bf.source_url)
    )
    -- Same item, new file(s).
    select 'item' as match_kind, el.id, el.course_id, el.file_name, el.content_id,
           (select count(distinct c.url) from crawl c
             where c.bb_course_id = el.bb_course_id and c.content_id = el.content_id) as n_urls,
           (select array_agg(distinct g.id order by g.id)
              from crawl c
              join bb_files g on g.bb_course_id = c.bb_course_id and g.source_url = c.url
             where c.bb_course_id = el.bb_course_id and c.content_id = el.content_id
               and g.superseded_by is null and g.id <> el.id) as candidates,
           -- 160: the candidates that no registered crawl ever showed beside F in this item
           (select array_agg(distinct g.id order by g.id)
              from crawl c
              join bb_files g on g.bb_course_id = c.bb_course_id and g.source_url = c.url
             where c.bb_course_id = el.bb_course_id and c.content_id = el.content_id
               and g.superseded_by is null and g.id <> el.id
               and not exists (select 1
                                 from seen s1
                                 join seen s2 on s2.run_id = s1.run_id
                                             and s2.bb_course_id = s1.bb_course_id
                                             and s2.content_id = s1.content_id
                                where s1.bb_course_id = el.bb_course_id
                                  and s1.content_id = el.content_id
                                  and s1.url = el.source_url
                                  and s2.url = g.source_url)) as new_candidates
      from eligible el
     where el.content_id is not null
       and exists (select 1 from crawl c
                    where c.bb_course_id = el.bb_course_id and c.content_id = el.content_id)
    union all
    -- Item gone, same file name under another item.
    select 'name', el.id, el.course_id, el.file_name, el.content_id,
           null::bigint,
           (select array_agg(distinct g.id order by g.id)
              from crawl c
              join bb_files g on g.bb_course_id = c.bb_course_id and g.source_url = c.url
             where c.bb_course_id = el.bb_course_id
               and c.file_name = el.file_name
               and c.content_id is distinct from el.content_id
               and g.superseded_by is null and g.id <> el.id),
           null::bigint[]
      from eligible el
     where not exists (select 1 from crawl c
                        where c.bb_course_id = el.bb_course_id
                          and c.content_id is not distinct from el.content_id)
    order by 2
  loop
    continue when f.candidates is null;
    v_examined := v_examined + 1;

    -- 160: inside an item only a candidate that is new beside F can replace it. With none, F is
    -- not superseded and nothing is asked: stage_files' missing pass marks it instead.
    v_cands := case when f.match_kind = 'item' then f.new_candidates else f.candidates end;
    continue when v_cands is null;

    if f.match_kind = 'item' and f.n_urls = 1 and cardinality(v_cands) = 1 then
      update bb_files
         set superseded_by = v_cands[1],
             notes = btrim(coalesce(notes || ' | ', '') ||
                     format('superseded by bb_file %s: content item %s carries only that file in crawl %s, and no earlier crawl showed it beside this one (supersede_replaced_files, 160)',
                            v_cands[1], f.content_id, p_run_id))
       where id = f.id
         and superseded_by is null;
      if found then v_superseded := v_superseded + 1; end if;
      continue;
    end if;

    -- Several files in the item with at least one new, or a name-only match: ask once, write
    -- nothing.
    select exists (
             select 1
               from attention_items ai
              where ai.kind = 'stack_must_confirm'
                and ai.entity = 'bb_file'
                and ai.ref = 'supersede/' || f.id::text
                and ai.field = 'superseded_by'
                -- 188: an answer /inbox-apply has archived is still Stack's answer (163 made
                -- link_file_sessions read one); an archived row that closed itself is not.
                and (ai.state in ('resolved', 'dismissed')
                     or (ai.state = 'archived' and ai.decision->>'closed_itself' is distinct from 'true'))
                and ai.to_value is not distinct from to_jsonb(v_cands))
      into v_settled;
    continue when v_settled;

    if raise_attention(p_sync_run_id, 'stack_must_confirm', f.course_id, 'bb_file',
         'supersede/' || f.id::text, 'superseded_by', null, to_jsonb(v_cands),
         case when f.match_kind = 'item'
              then format('%s: Blackboard item %s no longer carries "%s"; it now carries %s files. Which one replaces it, if any?',
                          f.course_id, f.content_id, f.file_name, f.n_urls)
              else format('%s: "%s" is gone from its Blackboard item, and a file of the same name now sits in another item. Is that the same document?',
                          f.course_id, f.file_name)
         end,
         jsonb_build_object('source', 'supersede_replaced_files', 'file_id', f.id,
                            'match', f.match_kind, 'run_id', p_run_id,
                            'candidates', to_jsonb(v_cands),
                            'answer_with', '{"superseded_by": <one of candidates>} or {"accept": "none"}'))
    then
      v_asked := v_asked + 1;
    end if;
  end loop;

  return jsonb_build_object('examined', v_examined, 'superseded', v_superseded,
                            'asked', v_asked, 'older_run', false);
end
$function$;

CREATE OR REPLACE FUNCTION public.bind_announcement_rows(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_seen int := 0; v_skipped int := 0; v_carried int := 0; v_candidates int := 0; v_bound int := 0;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  drop table if exists pg_temp._bb_bind_cols;
  drop table if exists pg_temp._bb_bind_pairs;

  -- The columns of this run, read as stage_assignments reads them (126).
  create temp table _bb_bind_cols on commit drop as
    select distinct on (cr.id, g->>'columnId')
           cr.id                                   as course_id,
           g->>'columnId'                          as column_id,
           btrim(g->>'name')                       as name,
           coalesce((g->>'isCalc')::boolean, false) as is_calc
      from bb_raw b
      join courses cr on cr.id = bb_resolve_course(b.bb_course_id),
           lateral jsonb_array_elements(bb_jarray(b.payload->'gradebook')) g
     where b.run_id = p_run_id and b.kind = 'course'
       and coalesce(g->>'columnId', '') <> ''
     order by cr.id, g->>'columnId', b.captured_at desc;

  select count(*) into v_seen from _bb_bind_cols;

  -- Blackboard's own computed columns are not deliverables (126's rule).
  delete from _bb_bind_cols c
   where coalesce(c.name, '') = ''
      or c.is_calc
      or c.name ~* '^(total|total score|overall|weighted total|running total|final letter grade|final grade|letter grade)$';
  v_skipped := v_seen - (select count(*) from _bb_bind_cols);

  -- A column some assignment already carries is matched by id; nothing to bind.
  delete from _bb_bind_cols c
   where exists (select 1 from assignments a
                  where a.course_id = c.course_id and a.bb_column_id = c.column_id);
  v_carried := v_seen - v_skipped - (select count(*) from _bb_bind_cols);

  -- Every (column, row) pair that matches.
  create temp table _bb_bind_pairs on commit drop as
    select distinct c.course_id, c.column_id, a.id as assignment_id
      from _bb_bind_cols c
      join assignments a on a.course_id = c.course_id
      cross join lateral (
        select regexp_match(c.name, '^\s*(.+?)\s*#?\s*([0-9]{1,4})\s*$') as m) p
     where a.bb_column_id is null
       and a.source_ref like 'announcement %'
       and a.confidence <> 'confirmed'
       and (
         btrim(regexp_replace(lower(regexp_replace(a.title, '\s*\([^()]*\)\s*$', '')), '\s+', ' ', 'g'))
           = btrim(regexp_replace(lower(regexp_replace(c.name, '\s*\([^()]*\)\s*$', '')), '\s+', ' ', 'g'))
         or (p.m is not null
             and a.sequence_no = p.m[2]::int
             and a.series_key is not null
             and announcement_singular(announcement_slug(split_part(a.series_key, '/', -1)))
                 = announcement_singular(announcement_slug(p.m[1])))
       );

  select count(distinct (course_id, column_id)) into v_candidates from _bb_bind_pairs;

  -- Bind only a one-to-one match.
  update assignments a
     set bb_column_id = p.column_id
    from _bb_bind_pairs p
   where a.id = p.assignment_id and a.bb_column_id is null
     and (select count(*) from _bb_bind_pairs q
           where q.course_id = p.course_id and q.column_id = p.column_id) = 1
     and (select count(*) from _bb_bind_pairs q
           where q.assignment_id = p.assignment_id) = 1;
  get diagnostics v_bound = row_count;

  drop table if exists pg_temp._bb_bind_cols;
  drop table if exists pg_temp._bb_bind_pairs;

  return jsonb_build_object(
    'columns_seen',   v_seen,
    'columns_skipped', v_skipped,
    'already_carried', v_carried,
    'with_candidates', v_candidates,
    'bound',           v_bound,
    'left_ambiguous',  v_candidates - v_bound);
end $function$;

CREATE OR REPLACE FUNCTION public.bind_expected_courses(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
-- 247 over 232's body (Phase 27: 231 binds 'course_locked' rows and records courses.bb_access; 232 calls
-- onboard_from_memberships first, which 248 makes per account).
declare
  r record;
  v_code text;
  v_bound int := 0;
  v_unmatched int := 0;
  v_locked int := 0;
  v_opened int := 0;
  v_n int;
  v_auto jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  -- 0. (232) A new term and its courses, from the run's memberships row, before anything else.
  v_auto := onboard_from_memberships(p_run_id);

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

  return jsonb_build_object('bound', v_bound + coalesce((v_auto->>'bound')::int, 0),
                            'unmatched', v_unmatched,
                            'locked', v_locked, 'opened', v_opened,
                            'terms_created', coalesce((v_auto->>'terms_created')::int, 0),
                            'courses_created', coalesce((v_auto->>'courses_created')::int, 0));
end $function$;

CREATE OR REPLACE FUNCTION public.material_history_record(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_uid       uuid := null;  -- 247: was auth.uid(), the owner check below; tenant_job may not read auth, and row security now scopes a signed-in caller to itself
  v_last      timestamptz;
  v_older     boolean := false;
  v_baseline  integer := 0;
  v_written   integer := 0;
  v_appeared  integer := 0;
  v_changed   integer := 0;
  v_vanished  integer := 0;
  v_sample    jsonb := '[]'::jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_run(p_run_id);
  if p_run_id is null then
    raise exception 'material_history_record: p_run_id is required' using errcode = '22004';
  end if;

  if v_uid is not null and v_uid <> public.app_owner() then
    raise exception 'material_history_record: caller % is not the bb2dash owner', v_uid
      using errcode = '42501';
  end if;

  select max(b.captured_at) into v_last from bb_raw b where b.run_id = p_run_id;

  -- 170 (R3-1): exactly stage_content's predicate. A newer registered crawl, folded or not,
  -- makes this run older, and an older run writes nothing.
  select exists (
           select 1
             from agent_requests a
            where a.kind = 'sync'
              and a.run_id is not null
              and a.run_id <> p_run_id
              and (select max(b.captured_at) from bb_raw b where b.run_id = a.run_id) > v_last)
    into v_older;

  if v_older then
    return jsonb_build_object(
      'appeared', 0, 'changed', 0, 'vanished', 0,
      'baseline_courses', 0, 'older_run', true, 'sample', '[]'::jsonb);
  end if;

  -- ------------------------------------------------------------------------------------------
  -- a. One row per course this run carried, with its predecessor (null for a baseline).
  -- ------------------------------------------------------------------------------------------
  drop table if exists pg_temp._mh_pairs;

  create temporary table _mh_pairs on commit drop as
  select c.course_id,
         c.bb_course_id,
         c.captured_at   as seen_at,
         c.payload       as cur_payload,
         p.run_id        as pred_run_id,
         p.bb_course_id  as pred_bb_course_id,
         p.payload       as pred_payload
    from (select distinct on (bb_resolve_course(r.bb_course_id))
                 bb_resolve_course(r.bb_course_id) as course_id,
                 r.bb_course_id, r.captured_at, r.payload
            from bb_raw r
           where r.run_id = p_run_id
             and r.kind = 'course'
             and bb_resolve_course(r.bb_course_id) is not null
             and jsonb_array_length(bb_jarray(r.payload -> 'content')) > 0
           order by bb_resolve_course(r.bb_course_id), r.captured_at desc, r.id desc) c
    left join lateral (
           select r.run_id, r.bb_course_id, r.payload
             from bb_raw r
            where r.kind = 'course'
              and r.run_id <> p_run_id
              and bb_resolve_course(r.bb_course_id) = c.course_id
              and r.captured_at < c.captured_at
              and jsonb_array_length(bb_jarray(r.payload -> 'content')) > 0
              and exists (select 1 from agent_requests a
                           where a.kind = 'sync' and a.run_id = r.run_id)
              and exists (select 1 from sync_runs s
                           where s.run_id = r.run_id
                             and s.scope is distinct from 'unregistered'
                             and s.status in ('ok', 'partial'))
            order by r.captured_at desc, r.id desc
            limit 1) p on true;

  select count(*) filter (where pred_run_id is null) into v_baseline from _mh_pairs;

  -- ------------------------------------------------------------------------------------------
  -- b. Both sides of every course that has a predecessor, shaped the same way: content items,
  --    then file refs from embeddedFiles and from detail.file (stage_files' two sources).
  --    Content items carry their parentId (R2-3) and node kind (R2-2); a session-scoped
  --    content url is null (R2-4).
  -- ------------------------------------------------------------------------------------------
  drop table if exists pg_temp._mh_items;

  create temporary table _mh_items on commit drop as
  with sides as (
    select 'cur'::text as side, m.course_id, m.bb_course_id, m.cur_payload as payload
      from _mh_pairs m where m.pred_run_id is not null
    union all
    select 'pred'::text, m.course_id, m.pred_bb_course_id, m.pred_payload
      from _mh_pairs m where m.pred_run_id is not null
  ),
  items as (
    select s.side, s.course_id, s.bb_course_id, e.item, e.ord,
           string_to_array(e.item ->> 'path', ' / ') as segs
      from sides s
      cross join lateral jsonb_array_elements(bb_jarray(s.payload -> 'content'))
                 with ordinality as e(item, ord)
     where nullif(btrim(coalesce(e.item ->> 'id', '')), '') is not null
  ),
  content as (
    select distinct on (i.side, i.course_id, i.item ->> 'id')
           i.side,
           'content'::text                                     as entity,
           i.course_id,
           i.bb_course_id,
           i.item ->> 'id'                                     as bb_item_id,
           ''::text                                            as file_name,
           -- The stored title, with stage_content's fallback for an Ultra document.
           case when coalesce(btrim(i.item ->> 'title'), '') in ('', 'ultraDocumentBody')
                then case when array_length(i.segs, 1) > 1
                          then i.segs[array_length(i.segs, 1) - 1] || ' (document)'
                          else 'Untitled document' end
                else btrim(i.item ->> 'title') end             as title,
           btrim(coalesce(i.item ->> 'title', ''))             as cmp_title,
           i.item ->> 'path'                                   as path,
           case when u.url ~ '/sessions/' then null else u.url end as url,
           case
             when jsonb_typeof(i.item -> 'modified') = 'number'
               then to_timestamp((i.item ->> 'modified')::numeric / 1000.0)
             when jsonb_typeof(i.item -> 'modified') = 'string'
              and (i.item ->> 'modified') ~ '^\d{4}-\d{2}-\d{2}[T ]'
               then (i.item ->> 'modified')::timestamptz
           end                                                 as modified_at,
           nullif(btrim(coalesce(i.item ->> 'parentId', '')), '') as parent_item_id,
           case i.item ->> 'type'
             when 'resource/x-bb-folder'            then 'folder'
             when 'resource/x-bb-lesson'            then 'learning_module'
             when 'resource/x-bb-file'              then 'file'
             when 'resource/x-bb-externallink'      then 'link'
             when 'resource/x-bb-courselink'        then 'course_link'
             when 'resource/x-bb-asmt-test-link'    then 'test'
             when 'resource/x-bb-asmt-survey-link'  then 'survey'
             else case
                    when i.item ->> 'type' is null                    then 'document'
                    when i.item ->> 'type' like 'resource/x-bb-blti%' then 'lti'
                    else 'other'
                  end
           end                                                 as item_kind
      from items i
      cross join lateral (
        select bb_abs_url(coalesce(i.item -> 'detail' -> 'file' ->> 'url',
                                   i.item -> 'detail' ->> 'url')) as url) u
     where nullif(btrim(coalesce(i.item ->> 'path', '')), '') is not null
     order by i.side, i.course_id, i.item ->> 'id', i.ord
  ),
  refs as (
    select i.side, i.course_id, i.bb_course_id,
           i.item ->> 'id'                                     as bb_item_id,
           i.item ->> 'path'                                   as path,
           coalesce(nullif(e ->> 'name', ''), 'untitled')      as file_name,
           bb_abs_url(e ->> 'url')                             as url
      from items i
      cross join lateral jsonb_array_elements(bb_jarray(i.item -> 'embeddedFiles')) e
    union all
    select i.side, i.course_id, i.bb_course_id,
           i.item ->> 'id',
           i.item ->> 'path',
           coalesce(nullif(coalesce(i.item -> 'detail' -> 'file' ->> 'name', i.item ->> 'title'), ''),
                    'untitled'),
           bb_abs_url(i.item -> 'detail' -> 'file' ->> 'url')
      from items i
  ),
  files as (
    select distinct on (r.side, r.course_id, r.bb_item_id, r.file_name)
           r.side,
           'file'::text          as entity,
           r.course_id,
           r.bb_course_id,
           r.bb_item_id,
           r.file_name,
           r.file_name           as title,
           r.file_name           as cmp_title,
           r.path,
           r.url,
           null::timestamptz     as modified_at,
           null::text            as parent_item_id,
           null::text            as item_kind
      from refs r
     where r.url is not null
       and r.url !~ '/sessions/'
     order by r.side, r.course_id, r.bb_item_id, r.file_name, r.url
  )
  select * from content
  union all
  select * from files;

  -- ------------------------------------------------------------------------------------------
  -- c. The diff, written once. A `changed` row with nothing in changed_fields is not a change.
  --    Every row is written; what this call wrote is kept for the counts in d.
  -- ------------------------------------------------------------------------------------------
  drop table if exists pg_temp._mh_written;

  create temporary table _mh_written (
    change     text,
    entity     text,
    title      text,
    course_id  text,
    bb_item_id text,
    file_name  text,
    bb_file_id bigint,
    item_kind  text
  ) on commit drop;

  with d as (
    select coalesce(c.entity, p.entity)             as entity,
           coalesce(c.course_id, p.course_id)       as course_id,
           coalesce(c.bb_item_id, p.bb_item_id)     as bb_item_id,
           coalesce(c.file_name, p.file_name)       as file_name,
           case when p.side is null then 'appeared'
                when c.side is null then 'vanished'
                else 'changed' end                  as change,
           case when c.side is not null and p.side is not null then
             array_remove(array[
               case when c.entity = 'content' and c.cmp_title is distinct from p.cmp_title then 'title' end,
               -- The breadcrumb counts only when the item itself moved or was renamed (R2-3).
               case when c.entity = 'content' and c.path is distinct from p.path
                     and (c.parent_item_id is distinct from p.parent_item_id
                          or c.cmp_title is distinct from p.cmp_title) then 'path' end,
               case when c.url is distinct from p.url then 'url' end,
               case when c.entity = 'content' and c.modified_at is distinct from p.modified_at then 'modified' end
             ], null)
           end                                      as changed_fields,
           coalesce(c.title, p.title)               as title,
           coalesce(c.path, p.path)                 as path,
           coalesce(c.url, p.url)                   as url,
           coalesce(c.bb_course_id, p.bb_course_id) as bb_course_id,
           coalesce(c.item_kind, p.item_kind)       as item_kind
      from (select * from _mh_items where side = 'cur') c
      full join (select * from _mh_items where side = 'pred') p
        on p.entity = c.entity
       and p.course_id = c.course_id
       and p.bb_item_id = c.bb_item_id
       and p.file_name = c.file_name
  ),
  ins as (
    insert into bb_material_history
      (run_id, course_id, entity, bb_item_id, file_name, bb_file_id, change, changed_fields,
       title, path, seen_at)
    select p_run_id, d.course_id, d.entity, d.bb_item_id, d.file_name,
           case when d.entity = 'file'
                then (select f.id
                        from bb_files f
                       where f.bb_course_id = d.bb_course_id
                         and f.source_url = d.url
                       limit 1) end,
           d.change,
           case when d.change = 'changed' then d.changed_fields end,
           d.title, d.path, m.seen_at
      from d
      join _mh_pairs m on m.course_id = d.course_id
     where d.change <> 'changed'
        or cardinality(d.changed_fields) > 0
    on conflict (run_id, entity, course_id, bb_item_id, file_name) do nothing
    returning change, entity, title, course_id, bb_item_id, file_name, bb_file_id
  )
  insert into _mh_written (change, entity, title, course_id, bb_item_id, file_name, bb_file_id, item_kind)
  select i.change, i.entity, i.title, i.course_id, i.bb_item_id, i.file_name, i.bb_file_id, d.item_kind
    from ins i
    join d on d.entity = i.entity and d.course_id = i.course_id
          and d.bb_item_id = i.bb_item_id and d.file_name = i.file_name;
  get diagnostics v_written = row_count;

  -- ------------------------------------------------------------------------------------------
  -- d. 170 (R3-4): the counts are what the Stream posts for this run. `appeared` and `changed`
  --    are read from v_course_stream; `vanished`, which the Stream never posts, counts
  --    catalogued files and document, link or file nodes no bb_files row claims. Only when
  --    this call wrote rows, so a re-run returns zeros.
  -- ------------------------------------------------------------------------------------------
  if v_written > 0 then
    with posts as (
      select s.meta ->> 'change'                                          as change,
             case when s.ref_kind = 'bb_file' then 'file' else 'content' end as entity,
             s.title,
             s.ref_id                                                     as ref
        from v_course_stream s
       where s.post_kind = 'material'
         and s.course_id in (select m.course_id from _mh_pairs m)
         and s.meta ->> 'run_id' = p_run_id::text
    ),
    gone as (
      select w.change, w.entity, w.title, w.bb_item_id || '/' || w.file_name as ref
        from _mh_written w
       where w.change = 'vanished'
         and (   (w.entity = 'file'
                  and (w.bb_file_id is not null
                       or exists (select 1 from bb_files f
                                   where f.course_id = w.course_id
                                     and f.content_id = w.bb_item_id
                                     and f.file_name = w.file_name)))
              or (w.entity = 'content'
                  and w.item_kind in ('document', 'link', 'file', 'lti')
                  and not exists (select 1 from bb_files f
                                   where f.course_id = w.course_id
                                     and f.content_id = w.bb_item_id)))
    ),
    ranked as (
      select m.change, m.entity, m.title,
             row_number() over (partition by m.change
                                order by (m.entity = 'file') desc, m.title, m.ref) as rn
        from (select * from posts union all select * from gone) m
    )
    select count(*) filter (where change = 'appeared'),
           count(*) filter (where change = 'changed'),
           count(*) filter (where change = 'vanished'),
           coalesce(jsonb_agg(jsonb_build_object('change', change, 'entity', entity, 'title', title)
                              order by change, rn) filter (where rn <= 3), '[]'::jsonb)
      into v_appeared, v_changed, v_vanished, v_sample
      from ranked;
  end if;

  drop table if exists pg_temp._mh_written;
  drop table if exists pg_temp._mh_items;
  drop table if exists pg_temp._mh_pairs;

  return jsonb_build_object(
    'appeared',         v_appeared,
    'changed',          v_changed,
    'vanished',         v_vanished,
    'baseline_courses', v_baseline,
    'older_run',        false,
    'sample',           v_sample
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.close_cleared_gaps(p_sync_run_id bigint, p_trigger text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_closed  integer := 0;
  v_flagged integer := 0;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_sync_run(p_sync_run_id);
  if coalesce(btrim(p_trigger), '') = '' then
    raise exception 'close_cleared_gaps: p_trigger must name what ran it'
      using errcode = 'check_violation';
  end if;

  -- One statement: find the open stage_gaps rows whose condition has cleared (with the rule that
  -- cleared each, and whether the same key already closed itself in the last 24 hours), archive
  -- the others and flag the recent ones. The two updates touch disjoint rows.
  with cleared as (
    select ai.id, c.rule,
           exists (select 1 from attention_items prev
                    where prev.state = 'archived'
                      and prev.decision->>'closed_itself' = 'true'
                      and prev.archived_at > now() - interval '24 hours'
                      and prev.kind = ai.kind
                      and coalesce(prev.course_id, '') = coalesce(ai.course_id, '')
                      and coalesce(prev.ref, '')       = coalesce(ai.ref, '')
                      and coalesce(prev.field, '')     = coalesce(ai.field, '')) as recent
      from attention_items ai
      cross join lateral (
        select case
          when ai.kind = 'missing' and ai.entity = 'course' and ai.field = 'grading_scheme'
           and exists (select 1 from grading_schemes g where g.course_id = ai.ref)
            then 'grading_scheme_recorded'
          when ai.kind = 'missing' and ai.entity = 'assignment' and ai.field = 'due_at'
           and exists (select 1 from assignments a
                        where a.id = ai.ref
                          and (a.due_at is not null or a.due_date is not null or a.event_start is not null))
            then 'assignment_dated'
          when ai.kind = 'data_gap' and ai.entity = 'reading' and ai.field = 'for_date'
           and exists (select 1 from readings r where r.id::text = ai.ref and r.for_date is not null)
            then 'reading_dated'
          when ai.kind = 'data_gap' and ai.entity = 'bb_file' and ai.field = 'storage_path'
           and exists (select 1 from bb_files f
                        where f.id::text = ai.ref
                          and (f.storage_path is not null or f.superseded_by is not null))
            then 'file_stored_or_superseded'
          -- 161: an outside link never gets Storage bytes; its text is all there is to hold.
          when ai.kind = 'data_gap' and ai.entity = 'bb_file' and ai.field = 'storage_path'
           and exists (select 1 from bb_files f
                        where f.id::text = ai.ref
                          -- 164: an outside_url (a Blackboard link that redirects to another site) is one too.
                          and (bb_file_is_outside_link(f.source_url) or f.outside_url is not null))
            then 'outside_link'
        end as rule
      ) c
     where ai.state = 'open'
       and ai.suggested->>'source' = 'stage_gaps'
       and ai.suggested->>'reopened_within_24h' is distinct from 'true'
       and c.rule is not null
  ),
  closed as (
    update attention_items ai
       set state       = 'archived',
           archived_at = now(),
           archived_by = 'stage_gaps',
           decision    = jsonb_build_object('closed_itself', true,
                                            'rule',          g.rule,
                                            'sync_run_id',   p_sync_run_id,
                                            'trigger',       p_trigger)
      from cleared g
     where ai.id = g.id and not g.recent
    returning ai.id
  ),
  flagged as (
    update attention_items ai
       set suggested = coalesce(ai.suggested, '{}'::jsonb) || '{"reopened_within_24h": true}'::jsonb
      from cleared g
     where ai.id = g.id and g.recent
    returning ai.id
  )
  select (select count(*) from closed), (select count(*) from flagged)
    into v_closed, v_flagged;

  return jsonb_build_object('closed', v_closed, 'flagged', v_flagged);
end $function$;

CREATE OR REPLACE FUNCTION public.link_file_sessions(p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  SESSION_VIA_READING    constant numeric := 1.0;   -- PM's constant (brief 98 open item 5)
  SESSION_VIA_WEEK       constant numeric := 0.8;   -- PM's constant (brief 98 open item 5)
  SESSION_VIA_LECTURE_NO constant numeric := 0.8;   -- 162: as sure as the week's only session
  v_examined  int := 0;
  v_weeks     int := 0;
  v_linked    int := 0;
  v_ambiguous int := 0;
  v_raised    int := 0;
  v_by_lecture int := 0;
  v_closed    int := 0;
  f           record;
  v_ids       bigint[];
  v_answer    record;
  v_pick      bigint;
  v_lecture   smallint;
  v_lec_ids   bigint[];     -- the week's sessions a lecture may take, in date order
  v_lec_nos   smallint[];   -- the week's distinct lecture numbers, ascending
  v_rule      text;
  v_n         int;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_sync_run(p_sync_run_id);
  -- 1. Weeks.
  update bb_files bf
     set week_no = w.wk,
         notes   = btrim(coalesce(bf.notes || ' | ', '') ||
                   format('week_no %s set by link_file_sessions (file_week_no)', w.wk))
    from (select x.id, file_week_no(x.course_id, x.path, x.file_name) as wk
            from bb_files x
           where x.superseded_by is null
             and x.classified_by is distinct from 'stack'
             and x.bucket <> 'my_submissions'
             and x.week_no is null) w
   where bf.id = w.id
     and w.wk is not null;
  get diagnostics v_weeks = row_count;

  -- 2. Sessions.
  for f in
    select bf.id, bf.course_id, bf.path, bf.file_name, bf.week_no, bf.reading_id
      from bb_files bf
     where bf.superseded_by is null
       and bf.classified_by is distinct from 'stack'
       and bf.bucket <> 'my_submissions'
       and bf.session_id is null
       and bf.course_id is not null
       and (bf.reading_id is not null or bf.week_no is not null)
     order by bf.id
  loop
    v_examined := v_examined + 1;

    -- a. The reading's date.
    select array_agg(s.id order by s.id) into v_ids
      from readings r
      join sessions s on s.course_id = f.course_id and s.session_date = r.for_date
     where r.id = f.reading_id
       and s.kind <> 'no_class';
    if cardinality(v_ids) = 1 then
      update bb_files
         set session_id      = v_ids[1],
             link_confidence = coalesce(link_confidence, SESSION_VIA_READING),
             notes           = btrim(coalesce(notes || ' | ', '') ||
                               format('session_id %s linked by link_file_sessions (reading %s''s date, confidence %s)',
                                      v_ids[1], f.reading_id, SESSION_VIA_READING))
       where id = f.id and session_id is null;
      v_linked := v_linked + 1;
      continue;
    end if;

    continue when f.week_no is null;

    -- b. The week's sessions.
    select array_agg(s.id order by s.id) into v_ids
      from sessions s
     where s.course_id = f.course_id
       and s.week_no = f.week_no
       and s.kind <> 'no_class';
    continue when v_ids is null;

    if cardinality(v_ids) = 1 then
      update bb_files
         set session_id      = v_ids[1],
             link_confidence = coalesce(link_confidence, SESSION_VIA_WEEK),
             notes           = btrim(coalesce(notes || ' | ', '') ||
                               format('session_id %s linked by link_file_sessions (only session of week %s, confidence %s)',
                                      v_ids[1], f.week_no, SESSION_VIA_WEEK))
       where id = f.id and session_id is null;
      v_linked := v_linked + 1;
      continue;
    end if;

    -- c. Several sessions. Settled already? (086's pattern.) An answer /inbox-apply has archived
    --    is still Stack's answer (163); a question that closed itself is not one.
    select ai.state, ai.resolution, ai.to_value
      into v_answer
      from attention_items ai
     where ai.kind = 'stack_must_confirm'
       and ai.entity = 'bb_file'
       and ai.ref = 'session_link/' || f.id::text
       and ai.field = 'session_id'
       and (ai.state in ('resolved', 'dismissed')
            or (ai.state = 'archived' and ai.decision->>'closed_itself' is distinct from 'true'))
     order by coalesce(ai.resolved_at, ai.raised_at) desc, ai.id desc
     limit 1;

    if found and v_answer.to_value is not distinct from to_jsonb(v_ids) then
      v_pick := null;
      begin
        v_pick := nullif(v_answer.resolution->>'session_id', '')::bigint;
      exception when others then
        v_pick := null;
      end;
      if v_pick is not null and v_pick = any (v_ids) then
        update bb_files
           set session_id = v_pick,
               notes      = btrim(coalesce(notes || ' | ', '') ||
                            format('session_id %s set from Stack''s Inbox answer (123)', v_pick))
         where id = f.id and session_id is null;
        v_linked := v_linked + 1;
      end if;
      continue;
    end if;

    -- d. A numbered lecture (162).
    v_lecture := file_lecture_no(f.path, f.file_name);
    v_pick := null;
    v_rule := null;
    if v_lecture is not null then
      select array_agg(s.id order by s.session_date, s.id) into v_lec_ids
        from sessions s
       where s.course_id = f.course_id
         and s.week_no = f.week_no
         and s.kind not in ('no_class', 'exam');

      if cardinality(v_lec_ids) = 1 then
        -- d1. Skip exams.
        v_pick := v_lec_ids[1];
        v_rule := format('the only session of week %s that is not an exam', f.week_no);
      elsif cardinality(v_lec_ids) > 1 then
        -- d2. Number order.
        select array_agg(n order by n) into v_lec_nos
          from (select distinct file_lecture_no(x.path, x.file_name) as n
                  from bb_files x
                 where x.course_id = f.course_id
                   and x.week_no = f.week_no
                   and x.superseded_by is null
                   and x.bucket <> 'my_submissions') d
         where n is not null;

        if cardinality(v_lec_nos) = cardinality(v_lec_ids)
           and not exists (
             select 1
               from bb_files x
              where x.course_id = f.course_id
                and x.week_no = f.week_no
                and x.superseded_by is null
                and x.bucket <> 'my_submissions'
                and x.session_id is not null
                and file_lecture_no(x.path, x.file_name) is not null
                and x.session_id <> v_lec_ids[array_position(v_lec_nos, file_lecture_no(x.path, x.file_name))])
           -- 163: nor a sibling whose answer from Stack, not applied yet, names another session.
           and not exists (
             select 1
               from bb_files x
               join attention_items ai
                 on ai.kind = 'stack_must_confirm'
                and ai.entity = 'bb_file'
                and ai.ref = 'session_link/' || x.id::text
                and ai.field = 'session_id'
                and (ai.state in ('resolved', 'dismissed')
                     or (ai.state = 'archived' and ai.decision->>'closed_itself' is distinct from 'true'))
              where x.course_id = f.course_id
                and x.week_no = f.week_no
                and x.superseded_by is null
                and x.bucket <> 'my_submissions'
                and x.session_id is null
                and x.id <> f.id
                and file_lecture_no(x.path, x.file_name) is not null
                and nullif(ai.resolution->>'session_id', '') is not null
                and ai.resolution->>'session_id'
                    <> v_lec_ids[array_position(v_lec_nos, file_lecture_no(x.path, x.file_name))]::text)
        then
          v_pick := v_lec_ids[array_position(v_lec_nos, v_lecture)];
          v_rule := format('lecture %s of %s in week %s, in number order',
                           array_position(v_lec_nos, v_lecture), cardinality(v_lec_nos), f.week_no);
        end if;
      end if;
    end if;

    if v_pick is not null then
      update bb_files
         set session_id      = v_pick,
             link_confidence = coalesce(link_confidence, SESSION_VIA_LECTURE_NO),
             notes           = btrim(coalesce(notes || ' | ', '') ||
                               format('session_id %s linked by link_file_sessions (%s, confidence %s)',
                                      v_pick, v_rule, SESSION_VIA_LECTURE_NO))
       where id = f.id and session_id is null;
      v_linked := v_linked + 1;
      v_by_lecture := v_by_lecture + 1;

      -- The question raised while this lecture could not be placed has cleared.
      update attention_items ai
         set state       = 'archived',
             archived_at = now(),
             archived_by = 'link_file_sessions',
             decision    = jsonb_build_object('closed_itself', true,
                                              'rule',          'lecture_number',
                                              'session_id',    v_pick,
                                              'sync_run_id',   p_sync_run_id)
       where ai.kind = 'stack_must_confirm'
         and ai.entity = 'bb_file'
         and ai.ref = 'session_link/' || f.id::text
         and ai.field = 'session_id'
         and ai.state = 'open';
      get diagnostics v_n = row_count;
      v_closed := v_closed + v_n;
      continue;
    end if;

    v_ambiguous := v_ambiguous + 1;
    if raise_attention(p_sync_run_id, 'stack_must_confirm', f.course_id, 'bb_file',
         'session_link/' || f.id::text, 'session_id', null, to_jsonb(v_ids),
         format('%s: the file "%s" belongs to week %s, which has %s class sessions. Which session is it for?',
                f.course_id, f.file_name, f.week_no, cardinality(v_ids)),
         jsonb_build_object('source', 'link_file_sessions', 'file_id', f.id, 'week_no', f.week_no,
                            'candidates', to_jsonb(v_ids),
                            'answer_with', '{"session_id": <one of candidates>} or {"accept": "none"}'))
    then
      v_raised := v_raised + 1;
    end if;
  end loop;

  -- 188: the stamp. Every session answer (resolved, dismissed, or archived and not self-closed) with
  -- no applied_at whose pick is the session its current file carries NOW is stamped, however the
  -- file came by it: step c above, the reading's date, the week dropping to one session, the lecture
  -- number, 123's inheritance, or a file this loop never visits again. It is the one-time backfill's
  -- own predicate (below), so the apply worker records the answer as applied by link_file_sessions,
  -- the Inbox refuses Undo for it, and a held session answer of this kind is freed. An answer of
  -- "none", and a pick the file does not carry, are never stamped.
  -- (The alias is cf: f is this function's record variable.)
  update attention_items ai
     set applied_at = now()
    from bb_files cf
   where ai.kind = 'stack_must_confirm' and ai.entity = 'bb_file' and ai.field = 'session_id'
     and ai.state in ('resolved', 'dismissed', 'archived')
     and (ai.state <> 'archived' or ai.decision->>'closed_itself' is distinct from 'true')
     and ai.applied_at is null
     and cf.id = substring(ai.ref from '^session_link/([0-9]{1,18})$')::bigint
     and cf.superseded_by is null
     and cf.session_id is not null
     and cf.session_id = case when ai.resolution->>'session_id' ~ '^[0-9]{1,18}$'
                             then (ai.resolution->>'session_id')::bigint end;

  return jsonb_build_object('files_examined', v_examined, 'weeks_set', v_weeks,
                            'sessions_linked', v_linked, 'ambiguous', v_ambiguous,
                            'attention_raised', v_raised,
                            'linked_by_lecture_no', v_by_lecture,
                            'questions_closed', v_closed);
end
$function$;

CREATE OR REPLACE FUNCTION public.link_reading_files(p_sync_run_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_examined int := 0; v_linked int := 0; v_ambiguous int := 0; v_raised int := 0;
  v_applied int := 0; v_settled int := 0;
  f        record;
  v_ids    bigint[];
  v_cites  text;
  v_cover  numeric;
  v_answer record;
  v_pick   bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_sync_run(p_sync_run_id);
  for f in
    select bf.id,
           bf.course_id,
           bf.file_name,
           coalesce((select c.parent_course_id from courses c where c.id = bf.course_id),
                    bf.course_id) as scheme_course_id,
           -- The file's title: name without its extension and without a " (2)" download marker.
           reading_match_tokens(
             regexp_replace(regexp_replace(bf.file_name, '\.[A-Za-z0-9]{1,5}$', ''),
                            '\s*\(\d+\)\s*$', '')) as toks
      from bb_files bf
     where bf.bucket = 'readings'
       and bf.reading_id is null
       and bf.superseded_by is null
     order by bf.id
  loop
    continue when cardinality(f.toks) = 0;
    v_examined := v_examined + 1;

    select array_agg(m.reading_id order by m.reading_id),
           string_agg(m.citation, ' / ' order by m.reading_id),
           max(round(m.hits::numeric / m.rtoks, 2))
      into v_ids, v_cites, v_cover
      from (select rd.id as reading_id,
                   rd.citation,
                   cardinality(array(select unnest(f.toks)
                                     intersect
                                     select unnest(reading_match_tokens(rd.citation)))) as hits,
                   cardinality(reading_match_tokens(rd.citation))                       as rtoks
              from readings rd
             where coalesce((select c.parent_course_id from courses c where c.id = rd.course_id),
                            rd.course_id) = f.scheme_course_id) m
     where m.rtoks > 0
       and m.hits >= 2
       and m.hits::numeric / m.rtoks >= 0.5;

    if v_ids is null then
      -- No candidate. The reading has no harvested file; stage_gaps already says so.
      null;
    elsif cardinality(v_ids) = 1 then
      update bb_files
         set reading_id      = v_ids[1],
             link_confidence = v_cover,
             notes           = btrim(coalesce(notes || ' | ', '') ||
                               'reading_id linked by link_reading_files, token coverage ' || v_cover::text)
       where id = f.id;
      v_linked := v_linked + 1;
    else
      -- CR-2: has Stack already settled this question? The newest closed row for this exact file
      -- is the answer, and `to_value` is the candidate set it was asked about.
      select ai.state, ai.resolution, ai.to_value
        into v_answer
        from attention_items ai
       where ai.kind = 'stack_must_confirm'
         and ai.entity = 'bb_file'
         and ai.ref = 'reading_link/' || f.id::text
         and ai.field = 'reading_id'
         and ai.state in ('resolved', 'dismissed')
       order by coalesce(ai.resolved_at, ai.raised_at) desc, ai.id desc
       limit 1;

      if found and v_answer.to_value is not distinct from to_jsonb(v_ids) then
        -- Same question, already answered. Obey it, or stay quiet - never ask again.
        v_pick := null;
        begin
          v_pick := nullif(v_answer.resolution->>'reading_id', '')::bigint;
        exception when others then
          v_pick := null;
        end;

        if v_pick is not null and v_pick = any (v_ids) then
          update bb_files
             set reading_id      = v_pick,
                 link_confidence = v_cover,
                 notes           = btrim(coalesce(notes || ' | ', '') ||
                                   'reading_id set from Stack''s Inbox answer (086)')
           where id = f.id;
          v_applied := v_applied + 1;
        else
          -- "none of these", a dismissal, or an answer naming something the question did not
          -- offer. All three mean: leave this file unlinked and do not raise it again.
          v_settled := v_settled + 1;
        end if;
        continue;
      end if;

      -- Never asked, or the candidates have moved since he answered: ask (once - raise_attention
      -- upserts the one open row).
      v_ambiguous := v_ambiguous + 1;
      if raise_attention(p_sync_run_id, 'stack_must_confirm', f.course_id, 'bb_file',
           'reading_link/' || f.id::text, 'reading_id', null, to_jsonb(v_ids),
           format('%s: the file "%s" matches %s readings equally well (%s). Pick the one it belongs to, or say it is not a reading.',
                  f.course_id, f.file_name, cardinality(v_ids), v_cites),
           jsonb_build_object('source', 'link_reading_files', 'file_id', f.id,
                              'candidates', to_jsonb(v_ids), 'citations', v_cites,
                              'answer_with', '{"reading_id": <one of candidates>} or {"accept": "none"}'))
      then v_raised := v_raised + 1; end if;
    end if;
  end loop;

  return jsonb_build_object('files_examined', v_examined, 'linked', v_linked,
                            'applied', v_applied, 'settled', v_settled,
                            'ambiguous', v_ambiguous, 'attention_raised', v_raised);
end $function$;

CREATE OR REPLACE FUNCTION public.raise_attention(p_sync_run_id bigint, p_kind text, p_course_id text, p_entity text, p_ref text, p_field text, p_from jsonb, p_to jsonb, p_question text, p_suggested jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_new boolean;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  if p_sync_run_id is not null then perform private.act_for_sync_run(p_sync_run_id); end if;
  -- A hole Stack has already dismissed or answered is not a new question.
  if p_kind in ('missing','data_gap')
     and attention_answered(p_kind, p_course_id, p_ref, p_field) then
    return false;
  end if;

  -- A disagreement Stack settled with "Keep mine", where Blackboard has not since changed its
  -- answer, is settled. If Blackboard's value moves, p_to differs and the conflict is raised.
  if p_kind = 'conflict' and attention_keep_stands(p_course_id, p_ref, p_field, p_to) then
    return false;
  end if;

  insert into attention_items
    (raised_by, kind, course_id, entity, ref, field, from_value, to_value, question, suggested)
  values
    (p_sync_run_id, p_kind, p_course_id, p_entity, p_ref, p_field, p_from, p_to, p_question, p_suggested)
  on conflict (owner_id, kind, (coalesce(course_id,'')), (coalesce(ref,'')), (coalesce(field,'')))
    where state = 'open'
  do update set from_value = excluded.from_value,
                to_value   = excluded.to_value,
                question   = excluded.question,
                suggested  = excluded.suggested,
                raised_by  = excluded.raised_by
  returning (xmax = 0) into v_new;
  return coalesce(v_new, false);
end $function$;

CREATE OR REPLACE FUNCTION public.sync_next()
 RETURNS TABLE(id bigint, created_at timestamp with time zone, params jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  return query
    select a.id, a.created_at, a.params
      from agent_requests a
     where a.kind = 'sync' and a.state = 'queued'
     order by a.created_at, a.id
     limit 1;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_claim(p_id bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  update agent_requests a
     set state = 'claimed', claimed_at = now(), claimed_by = 'sync-runner',
         claim_attempts = a.claim_attempts + 1
   where a.id = p_id and a.kind = 'sync' and a.state = 'queued';
  return found;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_close(p_id bigint, p_state text, p_report jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_req    record;
  v_run_id bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_report is null or jsonb_typeof(p_report) <> 'object'
     or jsonb_typeof(p_report->'lines') is distinct from 'array' then
    raise exception 'sync_close: the report must be an object whose lines is an array of text'
      using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_report->'lines') l
              where jsonb_typeof(l) <> 'string') then
    raise exception 'sync_close: every line of the report must be text' using errcode = '22023';
  end if;
  if p_state is null or p_state not in ('done', 'failed') then
    raise exception 'sync_close: state must be done or failed, not %', coalesce(p_state, 'null')
      using errcode = '22023';
  end if;

  select a.id, a.kind, a.state, a.claimed_by, a.run_id into v_req
    from agent_requests a where a.id = p_id for update;
  if not found or v_req.kind <> 'sync' then
    raise exception 'sync_close: % is not a sync request', p_id using errcode = '22023';
  end if;
  -- Two transitions only: this runner's claim -> done / failed, and queued -> failed (a login
  -- that died before the claim).
  if not ((v_req.state = 'claimed' and v_req.claimed_by = 'sync-runner')
          or (v_req.state = 'queued' and p_state = 'failed')) then
    raise exception 'sync_close: refusing % -> % on request % (claimed_by %)',
      v_req.state, p_state, p_id, coalesce(v_req.claimed_by, 'null') using errcode = '22023';
  end if;

  if v_req.run_id is not null then
    select s.id into v_run_id
      from sync_runs s
     where s.run_id = v_req.run_id and s.scope is distinct from 'unregistered'
     order by s.id desc
     limit 1;
  end if;

  update agent_requests a
     set state = p_state, finished_at = now(), result = p_report,
         sync_run_id = coalesce(v_run_id, a.sync_run_id)
   where a.id = p_id;

  -- 093 (R2 item 6): a failed close of a registered request fails its run at once when the run is
  -- still running (a crawl that threw never folds), with the error in notes, so Home and Activity
  -- show the failure now and not at the 30-minute rule. A run that already finished keeps its status.
  if p_state = 'failed' and v_run_id is not null then
    update sync_runs s
       set status      = 'failed',
           finished_at = coalesce(s.finished_at, now()),
           notes       = btrim(coalesce(s.notes || ' | ', '')
                               || left('sync-runner: ' || coalesce(p_report->>'error', 'failed'), 500))
     where s.id = v_run_id and s.status = 'running';
  end if;

  -- The runner's lines go where Activity already reads the fold's: summary->'changes'.
  if v_run_id is not null and jsonb_array_length(p_report->'lines') > 0 then
    update sync_runs s
       set summary = jsonb_set(coalesce(s.summary, '{}'::jsonb), '{changes}',
                               case when jsonb_typeof(s.summary->'changes') = 'array'
                                    then s.summary->'changes' else '[]'::jsonb end
                               || (p_report->'lines'))
     where s.id = v_run_id;
  end if;

  if p_report->>'error' = 'login_required' then
    perform sync_login_required();
  end if;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_enqueue(p_trigger text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- One lock for every enqueue, so two callers never insert two open syncs.
  c_lock_key constant bigint := 1400910001;
  v_id bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_trigger is null or p_trigger not in ('just', 'login') then
    raise exception 'sync_enqueue: trigger must be just or login, not %', coalesce(p_trigger, 'null')
      using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(c_lock_key);

  select a.id into v_id
    from agent_requests a
   where a.kind = 'sync' and a.state in ('queued', 'claimed')
   order by a.created_at, a.id
   limit 1;
  if found then
    return v_id;
  end if;

  -- The morning login queues the day's sync once: never on a New York day that has a done one.
  if p_trigger = 'login' and not sync_login_sync_due(now()) then
    return null;
  end if;

  insert into agent_requests (kind, scope, state, params, note)
  values ('sync', 'all', 'queued', jsonb_build_object('trigger', p_trigger),
          format('queued by the sync runner (%s)', p_trigger))
  returning id into v_id;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_own_claims()
 RETURNS TABLE(id bigint, run_id uuid, claimed_at timestamp with time zone, claim_attempts smallint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  return query
    select a.id, a.run_id, a.claimed_at, a.claim_attempts
      from agent_requests a
     where a.kind = 'sync' and a.state = 'claimed' and a.claimed_by = 'sync-runner'
     order by a.claimed_at, a.id;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_requeue_orphans()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_claim_attempts constant smallint := 3;   -- MAX_CLAIM_ATTEMPTS, the same in sync/src
  v_n integer;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- A claim the runner made but never registered died with the runner. A registered row is never
  -- requeued: its crawl may have landed, and Phase 19's terminal rule owns it.
  update agent_requests a
     set state = 'queued', claimed_at = null, claimed_by = null
   where a.kind = 'sync' and a.state = 'claimed' and a.claimed_by = 'sync-runner'
     and a.run_id is null and a.claim_attempts < c_max_claim_attempts;
  get diagnostics v_n = row_count;
  return v_n;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_sweep_stale()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_dead_letter_after  constant interval := interval '20 minutes';   -- DEAD_LETTER_MINUTES
  c_max_claim_attempts constant smallint := 3;                       -- MAX_CLAIM_ATTEMPTS
  v_n integer := 0;
  r   record;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- Flags, never releases: state is not touched and nothing is retried. A sync claim is released
  -- by Phase 19's 30-minute terminal rule (136), which raises the same ref, so the two land on one
  -- open item. An inbox_feedback claim is only flagged (R-96).
  for r in
    update agent_requests a
       set result = coalesce(a.result, '{}'::jsonb)
                    || jsonb_build_object('dead_lettered_at', now())
     where a.kind in ('sync', 'inbox_feedback') and a.state = 'claimed'
       and (coalesce(a.claimed_at, a.created_at) < now() - c_dead_letter_after
            or a.claim_attempts >= c_max_claim_attempts)
       and (a.result is null or a.result->>'dead_lettered_at' is null)
    returning a.id, a.kind, a.claim_attempts
  loop
    perform raise_attention(
      null, 'stack_must_confirm', null, 'agent_request', 'agent_request:' || r.id, null, null, null,
      case when r.claim_attempts >= c_max_claim_attempts
           then format('A %s request (%s) has been claimed %s times without finishing. Nothing retries it; if it is a sync, it is closed as interrupted 30 minutes after it started.',
                       r.kind, r.id, r.claim_attempts)
           else format('A %s request (%s) has been claimed for more than %s minutes without finishing. Nothing retries it; if it is a sync, it is closed as interrupted 30 minutes after it started.',
                       r.kind, r.id, (extract(epoch from c_dead_letter_after) / 60)::int)
      end,
      null);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_login_ok()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_n integer;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- A third way into archived (DECISIONS 2026-10-02), writing 114's closed_itself record shape.
  -- archive_attention_item() refuses open rows, so it is not used. Touches no other ref.
  update attention_items i
     set state       = 'archived',
         archived_at = now(),
         archived_by = 'sync-runner',
         decision    = jsonb_build_object('closed_itself', true,
                                          'rule',          'login check passed',
                                          'sync_run_id',   null,
                                          'trigger',       'sync_login_ok')
   where i.kind = 'stack_must_confirm' and i.course_id is null and i.ref = 'sync-login-required'
     and i.state = 'open';
  get diagnostics v_n = row_count;
  return v_n;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_login_required()
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_question constant text :=
    'Blackboard login needed — open http://127.0.0.1:6080/vnc.html and sign in with Duo';
  v_id bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- One body for both raises: the login watch's (2026-10-03) and sync_close's login_required.
  -- An item already open is updated in place by raise_attention (attention_items_open_dedupe_idx).
  perform raise_attention(null, 'stack_must_confirm', null, 'agent_request', 'sync-login-required',
                          null, null, null, c_question, null);
  select i.id into v_id
    from attention_items i
   where i.kind = 'stack_must_confirm' and i.course_id is null and i.ref = 'sync-login-required'
     and i.field is null and i.state = 'open'
   order by i.id desc
   limit 1;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_login_sync_due(p_now timestamp with time zone)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_now is null then
    raise exception 'sync_login_sync_due: p_now is required' using errcode = '22004';
  end if;
  -- The New York date, not UTC: 23:30 on the 30th (EDT) is 03:30Z on the 31st.
  return not exists (
    select 1 from agent_requests a
     where a.kind = 'sync' and a.state = 'done' and a.finished_at is not null
       and (a.finished_at at time zone 'America/New_York')::date
           = (p_now at time zone 'America/New_York')::date);
end $function$;

CREATE OR REPLACE FUNCTION public.sync_register_run(p_id bigint, p_run_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_id is null or p_run_id is null then
    return false;
  end if;
  -- One run id, one request.
  if exists (select 1 from agent_requests a where a.run_id = p_run_id and a.id <> p_id) then
    return false;
  end if;
  -- Register-first (Phase 19): setting run_id on this runner's claimed sync request fires
  -- agent_requests_open_sync_run (135), which opens the running sync_runs row, or refuses a
  -- quarantined run id with SQLSTATE 42501. That error is not caught here.
  update agent_requests a
     set run_id = p_run_id
   where a.id = p_id and a.kind = 'sync' and a.state = 'claimed'
     and a.claimed_by = 'sync-runner' and a.run_id is null;
  return found;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_run_outcome(p_run_id uuid)
 RETURNS TABLE(sync_run_id bigint, status text, summary jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- v_sync_status is security_invoker, so the runner reads the run here instead. A quarantine row
  -- (scope unregistered) is not the run.
  return query
    select s.id, s.status, s.summary
      from sync_runs s
     where s.run_id = p_run_id and s.scope is distinct from 'unregistered'
     order by s.id desc
     limit 1;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_file_worklist()
 RETURNS TABLE(id bigint, file_name text, relpath text, mime text, source_url text, bucket text, attempt_id text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- ingest/pull_files.mjs's manifest query: catalogued, never stored, not superseded, and never an
  -- outside link (161).
  return query
    select f.id, f.file_name, bb_file_relpath(f.id), f.mime_type, f.source_url,
           f.bucket::text, f.attempt_id
      from bb_files f
     where f.storage_path is null and f.superseded_by is null
       and f.source_url is not null and not bb_file_is_outside_link(f.source_url)
       -- 164: nor a Blackboard file whose link redirects to another site.
       and f.outside_url is null
     order by f.id;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_file_stored(p_id bigint, p_key text, p_relpath text, p_sha256 text, p_bytes integer, p_mime text, p_text_status text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_relpath text;
  v_status  text_status;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'sync_file_stored: sha256 must be 64 lowercase hex characters'
      using errcode = '22023';
  end if;
  if p_bytes is null or p_bytes <= 0 then
    raise exception 'sync_file_stored: bytes must be positive' using errcode = '22023';
  end if;
  if p_mime is null or btrim(p_mime) = '' then
    raise exception 'sync_file_stored: mime is required' using errcode = '22023';
  end if;
  if p_text_status is null then
    raise exception 'sync_file_stored: text_status is required' using errcode = '22023';
  end if;
  v_status := p_text_status::text_status;   -- an unknown status raises 22P02 here

  -- The row's own relpath and the key it implies (095: bb_file_storage_key = storageKeyFor). The
  -- caller cannot point a row at another path or key; the prefixes are added here, not by it.
  select bb_file_relpath(f.id) into v_relpath from bb_files f where f.id = p_id;
  if v_relpath is null then
    return false;
  end if;
  if p_relpath is distinct from v_relpath then
    raise exception 'sync_file_stored: relpath is not bb_file_relpath(%)', p_id using errcode = '22023';
  end if;
  if p_key is distinct from public.bb_file_storage_key(v_relpath) then   -- 095
    raise exception 'sync_file_stored: key is not the relpath''s storage key' using errcode = '22023';
  end if;

  -- What pull_files.mjs's bbFilesUpdateSql writes, and only onto a row with no bytes yet.
  update bb_files f
     set storage_path  = 'bb-files/' || p_key,
         local_path    = 'course context/' || p_relpath,
         sha256        = p_sha256,
         bytes         = p_bytes,
         mime_type     = case when f.bucket = 'my_submissions' then coalesce(f.mime_type, p_mime)
                              else p_mime end,
         downloaded_at = now(),
         text_status   = v_status,
         notes         = coalesce(f.notes, '') || ' | bytes pulled '
                         || to_char(now() at time zone 'America/New_York', 'YYYY-MM-DD')
                         || ' by sync-runner'
   where f.id = p_id and f.storage_path is null;
  return found;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_file_text_put(p_file_id bigint, p_units jsonb)
 RETURNS TABLE(inserted integer, present integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_units constant integer := 1000;
  c_max_chars constant bigint  := 1500000;
  v_n        integer;
  v_chars    bigint;
  v_inserted integer;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_file_id is null then
    raise exception 'sync_file_text_put: p_file_id is required' using errcode = '22023';
  end if;
  if not exists (select 1 from bb_files f where f.id = p_file_id) then
    raise exception 'sync_file_text_put: file % is not in bb_files', p_file_id using errcode = '22023';
  end if;

  if p_units is null or jsonb_typeof(p_units) <> 'array' then
    raise exception 'sync_file_text_put: p_units must be a json array' using errcode = '22023';
  end if;
  v_n := jsonb_array_length(p_units);
  if v_n < 1 then
    raise exception 'sync_file_text_put: a file puts at least one unit' using errcode = '22023';
  end if;
  if v_n > c_max_units then
    raise exception 'sync_file_text_put: too large: a file puts at most % units, not %', c_max_units, v_n
      using errcode = '54000';
  end if;

  -- Every unit is an object with one of extract_text.py's kinds, a positive number and some text.
  if exists (select 1
               from jsonb_array_elements(p_units) e
              where not coalesce(
                      jsonb_typeof(e) = 'object'
                      and jsonb_typeof(e->'unit_kind') = 'string'
                      and jsonb_typeof(e->'unit_no') = 'number'
                      and jsonb_typeof(e->'text') = 'string'
                      and (e->>'unit_kind') in ('doc', 'page', 'sheet', 'slide')
                      and case when (e->>'unit_no') ~ '^[0-9]{1,9}$'
                               then (e->>'unit_no')::integer >= 1 else false end
                      and btrim(e->>'text') <> '', false)) then
    raise exception 'sync_file_text_put: each unit needs a unit_kind of doc, page, sheet or slide, a unit_no of 1 or more and non-blank text'
      using errcode = '22023';
  end if;
  if (select count(distinct (e->>'unit_kind') || '/' || ((e->>'unit_no')::integer)::text)
        from jsonb_array_elements(p_units) e) <> v_n then
    raise exception 'sync_file_text_put: a (unit_kind, unit_no) appears twice' using errcode = '22023';
  end if;
  select coalesce(sum(char_length(e->>'text')), 0) into v_chars from jsonb_array_elements(p_units) e;
  if v_chars > c_max_chars then
    raise exception 'sync_file_text_put: too large: a file puts at most % characters, not %', c_max_chars, v_chars
      using errcode = '54000';
  end if;

  -- The unique key is (file_id, unit_kind, unit_no); a unit already there is left as it is.
  insert into bb_file_text (file_id, unit_kind, unit_no, text)
  select p_file_id, e->>'unit_kind', (e->>'unit_no')::integer, e->>'text'
    from jsonb_array_elements(p_units) with ordinality as x(e, ord)
   order by x.ord
  on conflict (file_id, unit_kind, unit_no) do nothing;
  get diagnostics v_inserted = row_count;

  return query select v_inserted, v_n - v_inserted;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_file_outside_link(p_id bigint, p_url text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_authority text;
  v_host      text;
  v_query     text;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- The same rule as ingest/fetch_signed.mjs's classifyRedirectTarget, which decides 'outside' before
  -- the runner calls this; the database does not trust the caller to have applied it.
  if p_url is null or length(p_url) > 2048 then
    raise exception 'sync_file_outside_link: the url is required and at most 2048 characters'
      using errcode = '22023';
  end if;
  if p_url !~* '^https?://[^[:space:][:cntrl:]]+$' then
    raise exception 'sync_file_outside_link: the url must be http(s) with no whitespace or control characters'
      using errcode = '22023';
  end if;

  v_authority := substring(p_url from '^[A-Za-z]+://([^/?#]*)');
  if v_authority is null or v_authority = '' then
    raise exception 'sync_file_outside_link: the url has no host' using errcode = '22023';
  end if;
  if position('@' in v_authority) > 0 then
    raise exception 'sync_file_outside_link: the url carries credentials' using errcode = '22023';
  end if;
  if left(v_authority, 1) = '[' then
    raise exception 'sync_file_outside_link: the url names an IP address' using errcode = '22023';
  end if;

  v_host := regexp_replace(lower(regexp_replace(v_authority, ':[0-9]*$', '')), '\.$', '');
  if v_host !~ '^[a-z0-9_-]+(\.[a-z0-9_-]+)+$' then
    raise exception 'sync_file_outside_link: the host is not a dotted host name' using errcode = '22023';
  end if;
  -- An IP in any spelling: the last label of a name is never all digits or 0x-hex, and a host whose
  -- last label is is read as an IPv4 address (127.0.0.1, 2130706433, 0x7f.1).
  if v_host ~ '(^|\.)(0x[0-9a-f]*|[0-9]+)$' then
    raise exception 'sync_file_outside_link: the url names an IP address' using errcode = '22023';
  end if;
  if v_host ~ '(^|\.)localhost$' then
    raise exception 'sync_file_outside_link: the url names localhost' using errcode = '22023';
  end if;
  if v_host ~ '(^|\.)(blackboard\.syracuse\.edu|blackboardcdn\.com|blackboard\.com|anthology\.com)$' then
    raise exception 'sync_file_outside_link: % is a Blackboard host, not another site', v_host
      using errcode = '22023';
  end if;
  -- A sign-in host or one of the university's own domains: a dead session, not another site. (The
  -- Blackboard check above comes first, so blackboard.syracuse.edu keeps its own message.)
  if v_host ~ '(^|\.)(login\.microsoftonline\.com|syracuse\.edu|syr\.edu)$' then
    raise exception 'sync_file_outside_link: % is a sign-in or university host, not another site', v_host
      using errcode = '22023';
  end if;
  -- A signed URL is not a link: it expires, and carries its own authorisation.
  v_query := lower(coalesce(substring(split_part(p_url, '#', 1) from '\?(.*)$'), ''));
  if v_query ~ '(^|&)(x-amz-signature|x-amz-credential|x-goog-signature|signature|sig|key-pair-id|policy|token|access_token)(=|&|$)'
     or (v_query ~ '(^|&)se(=|&|$)' and v_query ~ '(^|&)sp(=|&|$)') then
    raise exception 'sync_file_outside_link: the url at % carries a signature', v_host using errcode = '22023';
  end if;

  -- Only a catalogued, unsuperseded, never-stored row that is not yet linked, is not a submission, and
  -- does not already have an outside source_url (the worklist's own conditions, plus the last two).
  update bb_files f
     set outside_url = p_url,
         notes       = btrim(coalesce(f.notes || ' | ', '') || 'outside link to ' || v_host || ' saved '
                       || to_char(now() at time zone 'America/New_York', 'YYYY-MM-DD')
                       || ' by sync-runner')
   where f.id = p_id
     and f.storage_path is null and f.superseded_by is null
     and f.outside_url is null
     and f.source_url is not null and not bb_file_is_outside_link(f.source_url)
     and f.bucket is distinct from 'my_submissions';
  if not found then
    return false;
  end if;

  -- The bb_files statement trigger (114) has just done this; the explicit call keeps the function
  -- right on its own if that trigger is ever dropped.
  perform close_cleared_gaps(null, 'sync_file_outside_link');
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_file_pull_outcomes(p_failed jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max constant integer := 500;
  e        jsonb;
  v_id     bigint;
  v_ids    bigint[] := '{}';
  v_reason text;
  v_out    jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  if p_failed is null or jsonb_typeof(p_failed) <> 'array' then
    raise exception 'sync_file_pull_outcomes: the failures must be a jsonb array' using errcode = '22023';
  end if;
  if jsonb_array_length(p_failed) > c_max then
    raise exception 'sync_file_pull_outcomes: at most % failures in one call', c_max using errcode = '22023';
  end if;
  for e in select x from jsonb_array_elements(p_failed) x loop
    if jsonb_typeof(e) <> 'object' or jsonb_typeof(e->'id') is distinct from 'number'
       or (e->>'id') !~ '^[0-9]{1,18}$' or (e->>'id')::bigint <= 0 then
      raise exception 'sync_file_pull_outcomes: each failure needs a positive whole id' using errcode = '22023';
    end if;
    v_id := (e->>'id')::bigint;
    if not exists (select 1 from bb_files f where f.id = v_id) then
      raise exception 'sync_file_pull_outcomes: file % does not exist', v_id using errcode = '22023';
    end if;
    if v_id = any (v_ids) then
      raise exception 'sync_file_pull_outcomes: file % is listed twice', v_id using errcode = '22023';
    end if;
    v_ids := v_ids || v_id;
    if jsonb_typeof(e->'reason') is distinct from 'string' then
      raise exception 'sync_file_pull_outcomes: the reason for file % must be text', v_id using errcode = '22023';
    end if;
    v_reason := e->>'reason';
    if btrim(v_reason) = '' or length(v_reason) > 500 then
      raise exception 'sync_file_pull_outcomes: the reason for file % must be 1 to 500 characters', v_id
        using errcode = '22023';
    end if;
  end loop;

  -- (a) A file that is now stored has nothing left to report.
  delete from bb_file_pull_failures p
   using bb_files f
   where f.id = p.file_id and f.storage_path is not null;

  -- (c) what is new, read before (b) writes it: a first failure, or a changed reason. A file that
  -- is already stored is not a failure at all.
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'reason', n.reason) order by n.id), '[]'::jsonb)
    into v_out
    from (select (x->>'id')::bigint as id, x->>'reason' as reason
            from jsonb_array_elements(p_failed) x) n
    join bb_files f on f.id = n.id and f.storage_path is null
    left join bb_file_pull_failures p on p.file_id = n.id
   where p.file_id is null or p.reason <> n.reason;

  -- (b) remember them, keeping first_at.
  insert into bb_file_pull_failures (file_id, reason)
  select (x->>'id')::bigint, x->>'reason'
    from jsonb_array_elements(p_failed) x
    join bb_files f on f.id = (x->>'id')::bigint and f.storage_path is null
  on conflict (file_id) do update
     set reason = excluded.reason, last_at = clock_timestamp();

  return v_out;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_request_announcement_review(p_after bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- One lock for every announcement_review filing (this and 211's follow-up), so two callers never
  -- insert two open requests. 1400910001, 1400910002 and 1400910024 are taken.
  c_lock_key constant bigint := 1400910003;
  v_id bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- Only after a sync this runner closed done: a failed sync files nothing, and neither does a
  -- sync the Windows skill ran.
  if p_after is null or not exists (
       select 1 from agent_requests a
        where a.id = p_after and a.kind = 'sync' and a.state = 'done'
          and a.claimed_by = 'sync-runner') then
    return null;
  end if;

  perform pg_advisory_xact_lock(c_lock_key);

  -- One request at a time: an open one is the answer.
  select a.id into v_id
    from agent_requests a
   where a.kind = 'announcement_review' and a.state in ('queued', 'claimed')
   order by a.created_at, a.id
   limit 1;
  if found then
    return v_id;
  end if;

  if not exists (select 1 from v_announcements_unreviewed) then
    return null;
  end if;

  insert into agent_requests (kind, scope, state, params, note)
  values ('announcement_review', 'all', 'queued',
          jsonb_build_object('trigger', 'sync', 'after', p_after),
          format('queued by the sync runner after sync %s', p_after))
  returning id into v_id;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_request_inbox_apply(p_after bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- One lock for every inbox_feedback filing, so two callers never insert two open requests.
  c_lock_key constant bigint := 1400910002;
  v_id bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_operator();
  -- Only after a sync this runner closed done: a failed sync files nothing, and neither does a
  -- sync the Windows skill ran (it files its own).
  if p_after is null or not exists (
       select 1 from agent_requests a
        where a.id = p_after and a.kind = 'sync' and a.state = 'done'
          and a.claimed_by = 'sync-runner') then
    return null;
  end if;

  perform pg_advisory_xact_lock(c_lock_key);

  -- One request at a time (the skill's rule): an open one is the answer.
  select a.id into v_id
    from agent_requests a
   where a.kind = 'inbox_feedback' and a.state in ('queued', 'claimed')
   order by a.created_at, a.id
   limit 1;
  if found then
    return v_id;
  end if;

  -- The Inbox's "Answered, not applied" section is v_inbox_queue (090): nothing there, nothing to do.
  -- 187: nor when every row there is a held answer (inbox_apply_held_items): a sync does not try
  -- them again. A press of Apply answers does.
  if not exists (select 1 from v_inbox_queue q
                  where not exists (select 1 from public.inbox_apply_held_items() as h(id) where h.id = q.id)) then
    return null;
  end if;

  insert into agent_requests (kind, scope, state, params, note)
  values ('inbox_feedback', 'all', 'queued',
          jsonb_build_object('trigger', 'sync', 'after', p_after),
          format('queued by the sync runner after sync %s', p_after))
  returning id into v_id;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_begin(p_request_id bigint, p_tier text, p_provider text, p_model text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_state   text;
  v_conv    uuid;
  v_message uuid;
  v_id      uuid;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  if p_tier is null or p_tier not in ('low', 'mid', 'high') then
    raise exception 'workspace_begin: tier must be low, mid or high, not %', coalesce(p_tier, 'null')
      using errcode = '22023';
  end if;
  if p_provider is null or p_provider not in ('claude-cli', 'ollama', 'frontier-api') then
    raise exception 'workspace_begin: provider must be claude-cli, ollama or frontier-api, not %',
      coalesce(p_provider, 'null') using errcode = '22023';
  end if;

  select r.state, r.conversation_id, r.user_message_id
    into v_state, v_conv, v_message
    from workspace_requests r
   where r.id = p_request_id
     for update;
  if not found or v_state <> 'claimed' then
    raise exception 'workspace_begin: request % is not claimed (it is %)',
      p_request_id, coalesce(v_state, 'missing') using errcode = '22023';
  end if;
  -- One answer per request: the page joins a request to its assistant message by request_id.
  if exists (select 1 from workspace_messages m
              where m.request_id = p_request_id and m.role = 'assistant') then
    raise exception 'workspace_begin: request % already has its assistant message', p_request_id
      using errcode = '22023';
  end if;

  insert into workspace_messages (conversation_id, parent_message_id, role, request_id, tier,
                                  provider, model, finished)
  values (v_conv, v_message, 'assistant', p_request_id, p_tier, p_provider, p_model, false)
  returning id into v_id;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_finish(p_request_id bigint, p_state text, p_content text, p_tool_calls jsonb, p_error_code text, p_cost_usd numeric, p_duration_ms integer, p_claude_session_id text, p_model text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_content_max constant integer := 100000;
  c_tools_max   constant integer := 20;
  v_state   text;
  v_conv    uuid;
  v_message uuid;
  v_final   text;
  v_code    text;
  v_tools   jsonb;
  v_session text;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  if p_state is null or p_state not in ('done', 'failed') then
    raise exception 'workspace_finish: state must be done or failed, not %', coalesce(p_state, 'null')
      using errcode = '22023';
  end if;
  if p_error_code is not null
     and p_error_code not in ('budget_exceeded', 'timeout', 'stale_claim', 'provider_not_configured',
                              'cli_error', 'cancelled', 'usage_limit', 'sign_in_expired') then
    raise exception 'workspace_finish: % is not one of the eight error codes', p_error_code
      using errcode = '22023';
  end if;
  if p_tool_calls is not null and jsonb_typeof(p_tool_calls) <> 'array' then
    raise exception 'workspace_finish: p_tool_calls must be a json array, not %',
      jsonb_typeof(p_tool_calls) using errcode = '22023';
  end if;

  select r.state, r.conversation_id into v_state, v_conv
    from workspace_requests r
   where r.id = p_request_id
     for update;
  if not found then
    raise exception 'workspace_finish: request % does not exist', p_request_id
      using errcode = '22023';
  end if;
  -- 143: a queued, done or failed request is not the runner's to close.
  if v_state not in ('claimed', 'cancelled') then
    raise exception 'workspace_finish: request % is not claimed or cancelled (it is %)',
      p_request_id, v_state using errcode = '22023';
  end if;

  -- Stop wins: a request already cancelled stays cancelled, and its message gets cancelled.
  if v_state = 'cancelled' then
    v_final := 'cancelled';
    v_code  := 'cancelled';
  else
    v_final := p_state;
    v_code  := p_error_code;
    update workspace_requests r
       set state = p_state, finished_at = now(), error_code = p_error_code
     where r.id = p_request_id;
  end if;

  -- The first 20 tool calls, in call order. A longer array is cut, never refused, as content is.
  select coalesce(jsonb_agg(t.elem order by t.ord), '[]'::jsonb) into v_tools
    from jsonb_array_elements(coalesce(p_tool_calls, '[]'::jsonb)) with ordinality as t(elem, ord)
   where t.ord <= c_tools_max;

  update workspace_messages m
     set content     = left(coalesce(p_content, ''), c_content_max),
         tool_calls  = v_tools,
         error_code  = v_code,
         cost_usd    = p_cost_usd,
         duration_ms = p_duration_ms,
         model       = coalesce(p_model, m.model),
         finished    = true
   where m.request_id = p_request_id and m.role = 'assistant'
  returning m.id into v_message;

  -- The session the next turn resumes. An id that is not uuid-shaped is stored as null, never
  -- raised on: the next turn then starts fresh and replays the stored history.
  v_session := case when p_claude_session_id
                         ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                    then p_claude_session_id end;
  update workspace_conversations c
     set claude_session_id = v_session, updated_at = now()
   where c.id = v_conv;

  perform realtime.send(
    jsonb_build_object('request_id', p_request_id, 'message_id', v_message, 'state', v_final),
    'done', 'workspace:' || v_conv::text, true);
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_stream(p_request_id bigint, p_seq integer, p_delta text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_delta_max constant integer := 16000;
  v_state     text;
  v_conv      uuid;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  if char_length(p_delta) > c_delta_max then
    raise exception 'workspace_stream: a delta is at most % characters, not % (the runner splits first)',
      c_delta_max, char_length(p_delta) using errcode = '22023';
  end if;

  select r.state, r.conversation_id into v_state, v_conv
    from workspace_requests r
   where r.id = p_request_id;
  if not found or v_state <> 'claimed' then
    return false;   -- Stop was pressed, or the claim is gone: nothing is sent
  end if;

  -- An empty delta sends nothing and consumes no seq: it only answers "still claimed".
  if p_delta is null or p_delta = '' then
    return true;
  end if;

  if p_seq is null or p_seq < 1 then
    raise exception 'workspace_stream: seq starts at 1, not %', coalesce(p_seq::text, 'null')
      using errcode = '22023';
  end if;

  perform realtime.send(
    jsonb_build_object('request_id', p_request_id, 'seq', p_seq, 'delta', p_delta),
    'delta', 'workspace:' || v_conv::text, true);
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_turn_context(p_request_id bigint, p_runner text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_messages constant integer := 60;
  c_max_bytes    constant integer := 200000;
  v_state    text;
  v_by       text;
  v_conv     uuid;
  v_message  uuid;
  v_asked_at timestamptz;
  v_options  jsonb;
  v_routine  jsonb;
  v_attach   jsonb;
  v_about    text;
  v_summary  text;
  v_through  timestamptz;
  v_msgs     jsonb;
  v_total    integer;
  v_kept     integer;
  v_tier     text;
  v_courses  jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  select r.state, r.claimed_by, r.conversation_id, r.user_message_id
    into v_state, v_by, v_conv, v_message
    from workspace_requests r
   where r.id = p_request_id;
  if not found or v_state <> 'claimed' or v_by is distinct from p_runner then
    raise exception 'workspace_turn_context: request % is not claimed by %', p_request_id,
      coalesce(p_runner, 'null') using errcode = '22023';
  end if;
  select um.created_at into v_asked_at from workspace_messages um where um.id = v_message;

  -- The options. A request with no options row means: depth auto, plain, no routine, no scope.
  select jsonb_build_object('depth',             coalesce(o.depth, 'auto'),
                            'format',            coalesce(o.format, 'plain'),
                            'routine_id',        o.routine_id,
                            'course_display_id', o.course_display_id,
                            'course_ids',        to_jsonb(o.course_ids))
    into v_options
    from (select 1) one
    left join workspace_request_options o on o.request_id = p_request_id;

  select jsonb_build_object('id', rt.id, 'title', rt.title, 'instructions', rt.instructions)
    into v_routine
    from workspace_request_options o
    join workspace_routines rt on rt.id = o.routine_id
   where o.request_id = p_request_id;

  -- The attachments: a file's state is ready (it has a unit), no_text or missing; an upload's is its
  -- document's state, or missing once the document is gone.
  select coalesce(jsonb_agg(jsonb_build_object(
           'ord',   a.ord,
           'kind',  a.kind,
           'id',    case when a.kind = 'file' then a.file_id else a.document_id end,
           'title', case when a.kind = 'file' then f.file_name else d.title end,
           'state', case when a.kind = 'file'
                         then case when f.id is null then 'missing'
                                   when exists (select 1 from bb_file_text t where t.file_id = f.id) then 'ready'
                                   else 'no_text' end
                         else coalesce(d.state, 'missing') end)
         order by a.ord), '[]'::jsonb)
    into v_attach
    from workspace_request_attachments a
    left join bb_files f on a.kind = 'file' and f.id = a.file_id
    left join workspace_documents d on a.kind = 'upload' and d.id = a.document_id
   where a.request_id = p_request_id;

  select p.about_me into v_about from workspace_profile p where p.id = 1;
  select s.rolling_summary, s.summarised_through into v_summary, v_through
    from workspace_conversation_state s where s.conversation_id = v_conv;

  -- The stored messages before this request's own question and after the summary's through-point,
  -- newest first until 60 messages or 200,000 bytes are passed (the message that passes the limit is
  -- kept, so the newest is never lost), handed over oldest first. A stopped or failed answer carries
  -- its code.
  with eligible as (
    select m.id, m.role, m.content, m.created_at, m.error_code,
           row_number() over (order by m.created_at desc, m.id desc) as rn,
           coalesce(sum(octet_length(m.content)) over (order by m.created_at desc, m.id desc
                                                       rows between unbounded preceding and 1 preceding), 0) as bytes_before
      from workspace_messages m
     where m.conversation_id = v_conv
       and m.finished
       and m.id <> v_message
       and m.created_at <= v_asked_at
       and (v_through is null or m.created_at > v_through)
  ),
  kept as (
    select e.* from eligible e where e.rn <= c_max_messages and e.bytes_before < c_max_bytes
  )
  select (select count(*) from eligible)::integer,
         (select count(*) from kept)::integer,
         coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'role', k.role, 'content', k.content,
                                               'created_at', k.created_at, 'error_code', k.error_code)
                            order by k.created_at, k.id), '[]'::jsonb)
    into v_total, v_kept, v_msgs
    from kept k;

  -- The tier of the newest answer whose request had depth auto, or no options row.
  select a.tier into v_tier
    from workspace_messages a
    join workspace_requests rq on rq.id = a.request_id
    left join workspace_request_options o on o.request_id = rq.id
   where a.conversation_id = v_conv and a.role = 'assistant' and a.tier is not null
     and rq.id <> p_request_id
     and (o.request_id is null or o.depth = 'auto')
   order by a.created_at desc, a.id desc
   limit 1;

  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title_short,
                                               'display_id', coalesce(c.parent_course_id, c.id))
                            order by c.id), '[]'::jsonb)
    into v_courses
    from courses c;

  return jsonb_build_object(
    'options',            v_options,
    'routine',            v_routine,
    'attachments',        v_attach,
    'about_me',           coalesce(v_about, ''),
    'rolling_summary',    v_summary,
    'summarised_through', v_through,
    'messages',           v_msgs,
    'messages_left_out',  v_total - v_kept,
    'last_auto_tier',     v_tier,
    'courses',            v_courses,
    'today',              (now() at time zone 'America/New_York')::date);
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_planner_feed(p_request_id bigint, p_runner text, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_rows   constant integer := 60;
  c_before constant integer := 7;
  c_after  constant integer := 28;
  c_clamp  constant integer := 180;
  v_state  text;
  v_by     text;
  v_today  date := (now() at time zone 'America/New_York')::date;
  v_from   date;
  v_to     date;
  v_scope  text[];
  v_work   jsonb;
  v_work_n integer;
  v_scores jsonb;
  v_score_n integer;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  select r.state, r.claimed_by into v_state, v_by from workspace_requests r where r.id = p_request_id;
  if not found or v_state <> 'claimed' or v_by is distinct from p_runner then
    raise exception 'workspace_planner_feed: request % is not claimed by %', p_request_id,
      coalesce(p_runner, 'null') using errcode = '22023';
  end if;

  -- The window is clamped inside the function to 180 days either side of today in New York; null means
  -- 7 days back to 28 days ahead.
  v_from := least(greatest(coalesce(p_from, v_today - c_before), v_today - c_clamp), v_today + c_clamp);
  v_to   := least(greatest(coalesce(p_to,   v_today + c_after),  v_today - c_clamp), v_today + c_clamp);
  if v_to < v_from then
    v_to := v_from;
  end if;

  -- The courses are the request's own stored scope. The function takes no course argument.
  select o.course_ids into v_scope from workspace_request_options o where o.request_id = p_request_id;

  -- Work: assignments AND readings (v_work_items has both arms). Dated rows in the window, nearest
  -- today first, then the undated rows.
  select coalesce(jsonb_agg(jsonb_build_object(
           'item_kind', x.item_kind, 'item_id', x.item_id, 'course_id', x.course_id, 'title', x.title,
           'type', x.type, 'due_at', x.due_at, 'due_on', x.due_on, 'undated', x.undated,
           'status', x.status, 'points_possible', x.points_possible, 'in_workload', x.in_workload)
         order by x.rn) filter (where x.rn <= c_rows), '[]'::jsonb),
         greatest(count(*) - c_rows, 0)::integer
    into v_work, v_work_n
    from (select w.item_kind, w.item_id, w.course_id, w.title, w.type, w.due_at, w.due_on, w.undated,
                 w.status, w.points_possible, w.in_workload,
                 row_number() over (order by (w.due_on is null), abs(w.due_on - v_today), w.due_on,
                                             w.due_at, w.item_kind, w.item_id) as rn
            from v_work_items w
           where (w.due_on is null or w.due_on between v_from and v_to)
             and (v_scope is null or w.course_id = any (v_scope))) x;

  -- Scores: gradebook item columns with a score or a grade posted, newest seen first, not windowed.
  select coalesce(jsonb_agg(jsonb_build_object(
           'course_id', y.course_id, 'column_id', y.column_id, 'name', y.name, 'possible', y.possible,
           'display_score', y.display_score, 'display_grade', y.display_grade,
           'grades_released', y.grades_released, 'is_exempt', y.is_exempt,
           'submission_status', y.submission_status, 'seen_at', y.seen_at, 'assignment_id', y.assignment_id)
         order by y.rn) filter (where y.rn <= c_rows), '[]'::jsonb),
         greatest(count(*) - c_rows, 0)::integer
    into v_scores, v_score_n
    from (select g.course_id, g.column_id, g.name, g.possible, g.display_score, g.display_grade,
                 g.grades_released, g.is_exempt, g.submission_status, g.seen_at, g.assignment_id,
                 row_number() over (order by g.seen_at desc nulls last, g.id) as rn
            from v_gradebook_latest g
           where g.column_kind = 'item'
             and (g.display_score is not null or g.display_grade is not null)
             and (v_scope is null or g.course_id = any (v_scope))) y;

  return jsonb_build_object(
    'as_of',          now(),
    'from',           v_from,
    'to',             v_to,
    'work',           v_work,
    'scores',         v_scores,
    'work_more',      v_work_n,
    'scores_more',    v_score_n,
    'graded_so_far',  'on the Grades screen');
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_propose(p_request_id bigint, p_runner text, p_target text, p_row_id text, p_field text, p_value jsonb, p_reason text)
 RETURNS TABLE(proposal_id bigint, label text, old_value jsonb, new_value jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
#variable_conflict use_column
declare
  c_max_per_request constant integer := 5;
  c_reason_max      constant integer := 500;
  c_question_label  constant integer := 200;
  c_reading_id      constant text    := '^[1-9][0-9]{0,17}$';
  v_state    text;
  v_by       text;
  v_conv     uuid;
  v_course   text;
  v_label    text;
  v_exists   boolean;
  v_old      jsonb;
  v_text     text;
  v_shown    text;
  v_id       bigint;
  v_question text;
  v_short    text;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  -- 1. The request is the caller's own claim, held until this transaction ends.
  select r.state, r.claimed_by, r.conversation_id into v_state, v_by, v_conv
    from workspace_requests r where r.id = p_request_id
     for update;
  if not found or v_state <> 'claimed' or v_by is distinct from p_runner then
    raise exception 'workspace_propose: request % is not claimed by %', coalesce(p_request_id::text, 'null'),
      coalesce(p_runner, 'null') using errcode = '22023';
  end if;

  -- 2. The target and the field.
  if p_target is null or p_target not in ('assignment_progress', 'reading_progress') then
    raise exception 'workspace_propose: the target must be assignment_progress or reading_progress'
      using errcode = '22023';
  end if;
  if p_field is null
     or not (p_field in ('status', 'notes')
             or (p_target = 'assignment_progress' and p_field in ('planned_start', 'planned_finish'))) then
    raise exception 'workspace_propose: % cannot be proposed on %', coalesce(p_field, 'null'), p_target
      using errcode = '22023';
  end if;

  -- 3. The fact row, its course and its label; and the progress row's value as the planner holds it.
  if p_target = 'assignment_progress' then
    select a.course_id, a.title into v_course, v_label from assignments a where a.id = p_row_id;
    if not found then
      raise exception 'workspace_propose: there is no assignment %', coalesce(p_row_id, 'null') using errcode = '22023';
    end if;
    select true,
           case p_field when 'status'         then to_jsonb(p.status::text)
                        when 'notes'          then to_jsonb(p.notes)
                        when 'planned_start'  then to_jsonb(to_char(p.planned_start, 'YYYY-MM-DD'))
                        when 'planned_finish' then to_jsonb(to_char(p.planned_finish, 'YYYY-MM-DD'))
           end
      into v_exists, v_old
      from assignment_progress p where p.assignment_id = p_row_id;
  else
    if p_row_id is null or p_row_id !~ c_reading_id then
      raise exception 'workspace_propose: a reading is named by its whole-number id, not %', coalesce(p_row_id, 'null')
        using errcode = '22023';
    end if;
    select r.course_id, r.citation into v_course, v_label from readings r where r.id = p_row_id::bigint;
    if not found then
      raise exception 'workspace_propose: there is no reading %', p_row_id using errcode = '22023';
    end if;
    select true,
           case p_field when 'status' then to_jsonb(p.status::text)
                        when 'notes'  then to_jsonb(p.notes)
           end
      into v_exists, v_old
      from reading_progress p where p.reading_id = p_row_id::bigint;
  end if;
  v_exists := coalesce(v_exists, false);
  v_old := coalesce(v_old, 'null'::jsonb);

  -- 4. The value fits the field: the check 206 holds Stack's edit to as well (W-106).
  perform workspace_proposal_value_check(p_target, p_field, p_value);
  v_text := p_value #>> '{}';

  -- 5. The reason.
  if p_reason is null or btrim(p_reason) = '' or char_length(p_reason) > c_reason_max then
    raise exception 'workspace_propose: the reason is 1 to % characters and not only blanks', c_reason_max
      using errcode = '22023';
  end if;

  -- 6. Not the value the planner shows now.
  if p_value = v_old or (p_field = 'status' and not v_exists and v_text = 'not_started') then
    raise exception 'workspace_propose: the % of % already is that value', p_field, p_row_id using errcode = '22023';
  end if;

  -- 7. Five a turn at most.
  if (select count(*) from workspace_proposals w where w.request_id = p_request_id) >= c_max_per_request then
    raise exception 'workspace_propose: request % already holds % proposals', p_request_id, c_max_per_request
      using errcode = '54000';
  end if;

  -- 8. One proposal per field of a row per turn.
  if exists (select 1 from workspace_proposals w
              where w.request_id = p_request_id and w.target = p_target and w.row_id = p_row_id
                and w.field = p_field) then
    raise exception 'workspace_propose: the % of % is already proposed in this turn', p_field, p_row_id
      using errcode = '22023';
  end if;

  insert into workspace_proposals as w
         (request_id, conversation_id, target, row_id, course_id, label, field, old_value, new_value, reason)
  values (p_request_id, v_conv, p_target, p_row_id, v_course, v_label, p_field, v_old, p_value, p_reason)
  returning w.id into v_id;

  -- The Inbox item: one plain sentence from the label, the field and the two values.
  v_shown := case when v_old = 'null'::jsonb then null else v_old #>> '{}' end;
  v_short := left(v_label, c_question_label);
  v_question := case p_field
    when 'status' then format('The Workspace assistant proposes marking "%s" as %s (now %s).', v_short,
                              replace(v_text, '_', ' '), replace(coalesce(v_shown, 'not_started'), '_', ' '))
    when 'notes' then format('The Workspace assistant proposes replacing the note on "%s".', v_short)
    else format('The Workspace assistant proposes setting the planned %s of "%s" to %s (now %s).',
                case p_field when 'planned_start' then 'start' else 'finish' end, v_short, v_text,
                coalesce(v_shown, 'not set'))
  end;

  insert into attention_items
         (kind, state, course_id, entity, ref, field, from_value, to_value, question, suggested,
          workspace_proposal_id)
  values ('assistant_proposal', 'open', v_course, p_target, 'workspace_proposal/' || v_id, p_field, v_old, p_value,
          v_question,
          jsonb_build_object('source', 'workspace', 'proposal_id', v_id, 'conversation_id', v_conv,
                             'request_id', p_request_id, 'reason', p_reason),
          v_id);

  return query select v_id, v_label, v_old, p_value;
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_turn_put(p_request_id bigint, p_runner text, p_facts jsonb, p_sources jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_sources constant integer := 40;
  v_state    text;
  v_by       text;
  v_conv     uuid;
  v_inserted boolean;
  v_ret_state text;
  v_found_n  integer;
  v_next     integer;
  v_kept     integer := 0;
  v_el       jsonb;
  v_kind     text;
  v_origin   text;
  v_file     bigint;
  v_text     bigint;
  v_doc      bigint;
  v_doc_text bigint;
  v_course   text;
  v_ukind    text;
  v_uno      integer;
  v_title    text;
  v_sim      double precision;
  v_dkind    text;
  v_att      jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_workspace_request(p_request_id);
  select r.state, r.claimed_by, r.conversation_id into v_state, v_by, v_conv
    from workspace_requests r where r.id = p_request_id;
  if not found or v_state <> 'claimed' or v_by is distinct from p_runner then
    raise exception 'workspace_turn_put: request % is not claimed by %', p_request_id,
      coalesce(p_runner, 'null') using errcode = '22023';
  end if;
  if p_facts is not null and jsonb_typeof(p_facts) <> 'object' then
    raise exception 'workspace_turn_put: p_facts must be a json object or null' using errcode = '22023';
  end if;
  if p_sources is not null and jsonb_typeof(p_sources) <> 'array' then
    raise exception 'workspace_turn_put: p_sources must be a json array or null' using errcode = '22023';
  end if;

  if p_facts is not null then
    -- The facts: a first call writes the row and sends the event `sources`; a second call replaces
    -- the facts and sends no second event.
    -- 199: an attachment is cut to exactly {kind, id, state}; one that does not fit is dropped; five at most.
    select coalesce(jsonb_agg(jsonb_build_object('kind', x.a->>'kind', 'id', x.a->'id', 'state', x.a->>'state')
                              order by x.ord), '[]'::jsonb)
      into v_att
      from (select e.value as a, e.ord
              from jsonb_array_elements(case when jsonb_typeof(p_facts->'attachments') = 'array'
                                             then p_facts->'attachments' else '[]'::jsonb end)
                   with ordinality as e(value, ord)
             where jsonb_typeof(e.value) = 'object'
               and (e.value->>'kind') in ('file', 'upload')
               and coalesce(jsonb_typeof(e.value->'id'), 'null') in ('number', 'null')
               and (e.value->>'state') in ('read', 'cut', 'not_ready', 'failed', 'missing', 'no_text')
             order by e.ord
             limit 5) x;
    begin
      insert into workspace_turns as t
             (request_id, depth, tier, plan_state, retrieval_state, found_n, passages_n, memory_n,
              feed_rows, attachments, prompt_bytes, plan_ms, retrieval_ms, plan_cost_usd)
      values (p_request_id,
              p_facts->>'depth', p_facts->>'tier', p_facts->>'plan_state', p_facts->>'retrieval_state',
              coalesce((p_facts->>'found_n')::integer, 0), coalesce((p_facts->>'passages_n')::integer, 0),
              coalesce((p_facts->>'memory_n')::integer, 0), coalesce((p_facts->>'feed_rows')::integer, 0),
              v_att,
              (p_facts->>'prompt_bytes')::integer, (p_facts->>'plan_ms')::integer,
              (p_facts->>'retrieval_ms')::integer, (p_facts->>'plan_cost_usd')::numeric)
      on conflict (request_id) do update
         set depth = excluded.depth, tier = excluded.tier, plan_state = excluded.plan_state,
             retrieval_state = excluded.retrieval_state, found_n = excluded.found_n,
             passages_n = excluded.passages_n, memory_n = excluded.memory_n,
             feed_rows = excluded.feed_rows, attachments = excluded.attachments,
             prompt_bytes = excluded.prompt_bytes, plan_ms = excluded.plan_ms,
             retrieval_ms = excluded.retrieval_ms, plan_cost_usd = excluded.plan_cost_usd
      returning (t.xmax = 0), t.retrieval_state, t.found_n
        into v_inserted, v_ret_state, v_found_n;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'workspace_turn_put: a number in p_facts is not a number' using errcode = '22023';
    end;

    -- The sources of this call replace whatever was there.
    delete from workspace_sources s where s.request_id = p_request_id;
    v_next := 1;

    if v_inserted then
      perform realtime.send(
        jsonb_build_object('request_id', p_request_id, 'state', v_ret_state, 'found_n', v_found_n),
        'sources', 'workspace:' || v_conv::text, true);
    end if;
  else
    -- No facts: append after the rows that are there (the model''s own tool sources).
    select coalesce(max(s.ord), 0) + 1 into v_next from workspace_sources s where s.request_id = p_request_id;
  end if;

  for v_el in select e.value from jsonb_array_elements(coalesce(p_sources, '[]'::jsonb)) with ordinality as e(value, ord)
               order by e.ord
  loop
    if jsonb_typeof(v_el) <> 'object' then
      raise exception 'workspace_turn_put: each source is a json object' using errcode = '22023';
    end if;
    v_kind   := v_el->>'kind';
    v_origin := v_el->>'origin';
    if v_kind is null or v_kind not in ('material', 'upload', 'memory', 'feed')
       or v_origin is null or v_origin not in ('auto', 'attached', 'tool') then
      raise exception 'workspace_turn_put: a source needs a kind of material, upload, memory or feed and an origin of auto, attached or tool'
        using errcode = '22023';
    end if;
    -- A row past the 40th is cut, never refused (the shape above is checked for every row).
    exit when v_next > c_max_sources;

    v_file := null; v_text := null; v_doc := null; v_doc_text := null;
    v_course := null; v_ukind := null; v_uno := null; v_title := null;
    begin
      v_file     := case when jsonb_typeof(v_el->'file_id') = 'number' then (v_el->>'file_id')::bigint end;
      v_text     := case when jsonb_typeof(v_el->'text_id') = 'number' then (v_el->>'text_id')::bigint end;
      v_doc      := case when jsonb_typeof(v_el->'document_id') = 'number' then (v_el->>'document_id')::bigint end;
      v_doc_text := case when jsonb_typeof(v_el->'doc_text_id') = 'number' then (v_el->>'doc_text_id')::bigint end;
      v_sim      := case when jsonb_typeof(v_el->'similarity') = 'number'
                         then greatest(-1, least(1, (v_el->>'similarity')::double precision)) end;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'workspace_turn_put: an id in p_sources is not a whole number' using errcode = '22023';
    end;
    v_course := nullif(v_el->>'course_id', '');
    v_ukind  := case when jsonb_typeof(v_el->'unit_kind') = 'string' then left(v_el->>'unit_kind', 40) end;
    v_uno    := case when jsonb_typeof(v_el->'unit_no') = 'number' and (v_el->>'unit_no') ~ '^[0-9]{1,9}$'
                     then (v_el->>'unit_no')::integer end;
    v_title  := left(nullif(v_el->>'title', ''), 300);

    if v_kind = 'material' then
      if v_text is not null then
        -- A unit: the database fills the file, the course, the unit and the title from the unit's row.
        select t.file_id, f.course_id, t.unit_kind, t.unit_no, f.file_name
          into v_file, v_course, v_ukind, v_uno, v_title
          from bb_file_text t join bb_files f on f.id = t.file_id
         where t.id = v_text;
        if not found then continue; end if;
      elsif v_file is not null then
        -- An attached file read whole or in part: no unit.
        select f.course_id, f.file_name into v_course, v_title from bb_files f where f.id = v_file;
        if not found then continue; end if;
        v_ukind := null; v_uno := null;
      else
        continue;
      end if;
      v_doc := null; v_doc_text := null;
    elsif v_kind in ('upload', 'memory') then
      if v_doc_text is not null then
        select t.document_id, t.unit_kind, t.unit_no, d.course_id, d.title, d.kind
          into v_doc, v_ukind, v_uno, v_course, v_title, v_dkind
          from workspace_document_text t join workspace_documents d on d.id = t.document_id
         where t.id = v_doc_text;
        if not found or v_dkind <> v_kind then continue; end if;
      elsif v_doc is not null then
        select d.course_id, d.title, d.kind into v_course, v_title, v_dkind
          from workspace_documents d where d.id = v_doc;
        if not found or v_dkind <> v_kind then continue; end if;
        v_ukind := null; v_uno := null;
      else
        continue;
      end if;
      v_file := null; v_text := null;
    else
      -- feed: one row whenever the feed block is in the prompt; no ids.
      v_file := null; v_text := null; v_doc := null; v_doc_text := null;
      v_course := null; v_ukind := null; v_uno := null; v_sim := null;
      v_title := 'Planner and grades';
    end if;

    -- 199: the title is the database's own (a file's name, an upload's or a remembered item's title,
    -- or the feed's fixed title), never the caller's, cut to 200 characters.
    v_title := left(v_title, 200);
    insert into workspace_sources (request_id, ord, kind, origin, file_id, text_id, document_id, doc_text_id,
                                   course_id, unit_kind, unit_no, similarity, title)
    values (p_request_id, v_next, v_kind, v_origin, v_file, v_text, v_doc, v_doc_text,
            v_course, v_ukind, v_uno, v_sim, v_title);
    v_next := v_next + 1;
    v_kept := v_kept + 1;
  end loop;
  return v_kept;
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_job_finish(p_runner text, p_conversation_id uuid, p_kind text, p_outcome text, p_summary text, p_through timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_held     boolean;
  v_opt_out  boolean;
  v_old      text;
  v_doc      bigint;
  v_unit_text text;
  v_title    text;
  v_stored   boolean := false;
  v_doc_out  bigint;
  v_summary  text := btrim(coalesce(p_summary, ''));
  v_limit    integer;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_conversation(p_conversation_id);
  if p_runner is null or btrim(p_runner) = '' then
    raise exception 'workspace_job_finish: p_runner is required' using errcode = '22023';
  end if;
  if p_kind is null or p_kind not in ('rolling', 'memory') then
    raise exception 'workspace_job_finish: p_kind is rolling or memory, not %', coalesce(p_kind, 'null')
      using errcode = '22023';
  end if;
  if p_outcome is null or p_outcome not in ('done', 'failed', 'released') then
    raise exception 'workspace_job_finish: p_outcome is done, failed or released, not %', coalesce(p_outcome, 'null')
      using errcode = '22023';
  end if;

  select (s.job_claimed_by = p_kind || ':' || p_runner and s.job_claimed_at > now() - interval '5 minutes'),
         s.memory_opt_out, s.rolling_summary
    into v_held, v_opt_out, v_old
    from workspace_conversation_state s
   where s.conversation_id = p_conversation_id
     for update;
  if not found or v_held is not true then
    raise exception 'workspace_job_finish: the % job on conversation % is not held by % or its lease has run out', p_kind,
      p_conversation_id, p_runner using errcode = '22023';
  end if;

  if p_outcome = 'failed' then
    update workspace_conversation_state s
       set job_failures = s.job_failures + 1, job_claimed_by = null
     where s.conversation_id = p_conversation_id;
    return jsonb_build_object('stored', false, 'document_id', null);
  elsif p_outcome = 'released' then
    update workspace_conversation_state s set job_claimed_by = null where s.conversation_id = p_conversation_id;
    return jsonb_build_object('stored', false, 'document_id', null);
  end if;

  -- done
  if v_summary = '' then
    raise exception 'workspace_job_finish: a done job needs its summary' using errcode = '22023';
  end if;
  if p_through is null then
    raise exception 'workspace_job_finish: a done job needs p_through' using errcode = '22023';
  end if;
  v_limit := case p_kind when 'rolling' then 3000 else 1000 end;
  if char_length(v_summary) > v_limit then
    raise exception 'workspace_job_finish: a % summary is at most % characters, not %', p_kind,
      v_limit, char_length(v_summary) using errcode = '22023';
  end if;

  if p_kind = 'rolling' then
    v_stored := v_old is distinct from v_summary;
    update workspace_conversation_state s
       set rolling_summary = v_summary,
           summarised_through = greatest(coalesce(s.summarised_through, p_through), p_through),
           job_failures = 0, job_claimed_by = null
     where s.conversation_id = p_conversation_id;
    return jsonb_build_object('stored', v_stored, 'document_id', null);
  end if;

  -- memory: an upsert on the conversation. An opted-out conversation writes nothing.
  if v_opt_out then
    update workspace_conversation_state s set job_claimed_by = null where s.conversation_id = p_conversation_id;
    return jsonb_build_object('stored', false, 'document_id', null);
  end if;

  select left(c.title, 200) into v_title from workspace_conversations c where c.id = p_conversation_id;
  select d.id into v_doc
    from workspace_documents d
   where d.kind = 'memory' and d.conversation_id = p_conversation_id
     for update;
  if not found then
    insert into workspace_documents (kind, title, conversation_id, state)
    values ('memory', coalesce(v_title, 'Remembered conversation'), p_conversation_id, 'text_ready')
    returning id into v_doc;
    insert into workspace_document_text (document_id, unit_kind, unit_no, text)
    values (v_doc, 'doc', 1, v_summary);
    v_stored := true;
  else
    select t.text into v_unit_text
      from workspace_document_text t
     where t.document_id = v_doc and t.unit_kind = 'doc' and t.unit_no = 1;
    if found and v_unit_text = v_summary then
      -- The same summary: nothing is written and no state moves.
      v_stored := false;
    else
      -- A new summary: the old unit and its vectors go, a new unit comes (so a late embed of the old
      -- text finds no unit), and the document goes back to the state the ingest claim takes, with no
      -- try used, whatever state it was in.
      delete from workspace_text_embeddings e
       using workspace_document_text t
       where t.document_id = v_doc and e.text_id = t.id;
      delete from workspace_document_text t where t.document_id = v_doc;
      insert into workspace_document_text (document_id, unit_kind, unit_no, text)
      values (v_doc, 'doc', 1, v_summary);
      update workspace_documents d
         set state = 'text_ready', attempts = 0, error_code = null, claimed_by = null, claimed_at = null,
             title = coalesce(v_title, d.title)
       where d.id = v_doc;
      v_stored := true;
    end if;
  end if;

  update workspace_conversation_state s
     set memory_written_at = greatest(coalesce(s.memory_written_at, p_through), p_through),
         job_failures = 0, job_claimed_by = null
   where s.conversation_id = p_conversation_id;
  return jsonb_build_object('stored', v_stored, 'document_id', v_doc);
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_ingest_finish(p_runner text, p_document_id bigint, p_outcome text, p_error_code text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_tries constant integer := 3;
  v_state    text;
  v_attempts integer;
  v_units    integer;
  v_unembedded integer;
  v_unvectored integer;
  v_new      text;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_document(p_document_id);
  if p_runner is null or btrim(p_runner) = '' then
    raise exception 'workspace_ingest_finish: p_runner is required' using errcode = '22023';
  end if;
  if p_outcome is null or p_outcome not in ('indexed', 'failed', 'retry', 'release') then
    raise exception 'workspace_ingest_finish: outcome must be indexed, failed, retry or release, not %',
      coalesce(p_outcome, 'null') using errcode = '22023';
  end if;
  if p_outcome in ('failed', 'retry')
     and (p_error_code is null
          or p_error_code not in ('too_large', 'bad_type', 'bad_bytes', 'no_text', 'extract_timeout',
                                  'extract_failed', 'too_many_units', 'link_expired',
                                  'download_failed', 'embed_failed')) then
    raise exception 'workspace_ingest_finish: % needs one of the ten error codes, not %', p_outcome,
      coalesce(p_error_code, 'null') using errcode = '22023';
  end if;

  select d.state, d.attempts into v_state, v_attempts
    from workspace_documents d
   where d.id = p_document_id and d.claimed_by = p_runner
     for update;
  if not found then
    raise exception 'workspace_ingest_finish: document % is not held by %', p_document_id, p_runner
      using errcode = '22023';
  end if;
  if v_state not in ('reading', 'text_ready') then
    raise exception 'workspace_ingest_finish: document % is in state %, not reading or text_ready',
      p_document_id, v_state using errcode = '22023';
  end if;

  if p_outcome = 'indexed' then
    select count(*)::integer,
           (count(*) filter (where t.embedded_at is null))::integer,
           (count(*) filter (where not exists (select 1 from workspace_text_embeddings e where e.text_id = t.id)))::integer
      into v_units, v_unembedded, v_unvectored
      from workspace_document_text t
     where t.document_id = p_document_id;
    if v_units = 0 then
      raise exception 'workspace_ingest_finish: document % has no unit, so it cannot be indexed', p_document_id
        using errcode = '22023';
    end if;
    if v_unembedded > 0 or v_unvectored > 0 then
      raise exception 'workspace_ingest_finish: document % has % unit(s) without embedded_at and % without a vector',
        p_document_id, v_unembedded, v_unvectored using errcode = '22023';
    end if;
    v_new := 'indexed';
    update workspace_documents d
       set state = 'indexed', error_code = null, signed_url = null, signed_url_expires_at = null,
           claimed_by = null, claimed_at = null
     where d.id = p_document_id;

  elsif p_outcome = 'release' then
    -- 199: a try that made progress and ran out of time: the lease is freed, no try is counted, the
    -- document stays text_ready for the next claim.
    if v_state <> 'text_ready' then
      raise exception 'workspace_ingest_finish: only a document in text_ready can be released, not one in %', v_state
        using errcode = '22023';
    end if;
    v_new := 'text_ready';
    update workspace_documents d
       set claimed_by = null, claimed_at = null
     where d.id = p_document_id;

  elsif p_outcome = 'failed' or v_attempts + 1 >= c_tries then
    -- Failed outright, or the third try of a step that may be made again.
    v_new := 'failed';
    update workspace_documents d
       set state = 'failed', error_code = p_error_code, attempts = case when p_outcome = 'retry' then least(d.attempts + 1, 3) else d.attempts end,
           signed_url = null, signed_url_expires_at = null, claimed_by = null, claimed_at = null
     where d.id = p_document_id;

  else
    -- retry: back to the queue, one more try used. From reading it goes back to stored.
    v_new := case when v_state = 'reading' then 'stored' else v_state end;
    update workspace_documents d
       set state = v_new, attempts = d.attempts + 1, error_code = p_error_code,
           claimed_by = null, claimed_at = now()   -- 199: the time of this try, for the wait before the next
     where d.id = p_document_id;
  end if;
  return v_new;
end $function$;

CREATE OR REPLACE FUNCTION public.workspace_ingest_put_text(p_runner text, p_document_id bigint, p_units jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_units constant integer := 1000;
  c_max_chars constant bigint  := 1500000;
  v_state   text;
  v_n       integer;
  v_chars   bigint;
  v_stored  integer;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_document(p_document_id);
  if p_runner is null or btrim(p_runner) = '' then
    raise exception 'workspace_ingest_put_text: p_runner is required' using errcode = '22023';
  end if;

  select d.state into v_state
    from workspace_documents d
   where d.id = p_document_id and d.claimed_by = p_runner
     for update;
  if not found then
    raise exception 'workspace_ingest_put_text: document % is not held by %', p_document_id, p_runner
      using errcode = '22023';
  end if;
  if v_state <> 'reading' then
    raise exception 'workspace_ingest_put_text: document % is in state %, not reading', p_document_id, v_state
      using errcode = '22023';
  end if;

  if p_units is null or jsonb_typeof(p_units) <> 'array' then
    raise exception 'workspace_ingest_put_text: p_units must be a json array' using errcode = '22023';
  end if;
  v_n := jsonb_array_length(p_units);
  if v_n < 1 or v_n > c_max_units then
    raise exception 'workspace_ingest_put_text: a document holds 1 to % units, not %', c_max_units, v_n
      using errcode = '22023';
  end if;

  -- Every unit is an object with a kind, a positive number and some text; no (kind, number) twice.
  if exists (select 1
               from jsonb_array_elements(p_units) e
              where not coalesce(
                      jsonb_typeof(e) = 'object'
                      and jsonb_typeof(e->'unit_kind') = 'string'
                      and jsonb_typeof(e->'unit_no') = 'number'
                      and jsonb_typeof(e->'text') = 'string'
                      and char_length(e->>'unit_kind') between 1 and 40
                      and case when (e->>'unit_no') ~ '^[0-9]{1,9}$'
                               then (e->>'unit_no')::integer >= 1 else false end
                      and btrim(e->>'text') <> '', false)) then
    raise exception 'workspace_ingest_put_text: each unit needs a unit_kind of 1 to 40 characters, a unit_no of 1 or more and non-empty text'
      using errcode = '22023';
  end if;
  if (select count(distinct (e->>'unit_kind') || '/' || ((e->>'unit_no')::integer)::text)
        from jsonb_array_elements(p_units) e) <> v_n then
    raise exception 'workspace_ingest_put_text: a (unit_kind, unit_no) appears twice' using errcode = '22023';
  end if;
  select coalesce(sum(char_length(e->>'text')), 0) into v_chars from jsonb_array_elements(p_units) e;
  if v_chars > c_max_chars then
    raise exception 'workspace_ingest_put_text: a document holds at most % characters, not %', c_max_chars, v_chars
      using errcode = '22023';
  end if;

  -- Replace: the units the document had go, and their vectors with them, then the new set comes.
  delete from workspace_text_embeddings v
   using workspace_document_text t
   where t.document_id = p_document_id and v.text_id = t.id;
  delete from workspace_document_text t where t.document_id = p_document_id;

  insert into workspace_document_text (document_id, unit_kind, unit_no, text)
  select p_document_id, e->>'unit_kind', (e->>'unit_no')::integer, e->>'text'
    from jsonb_array_elements(p_units) with ordinality as x(e, ord)
   order by x.ord;
  get diagnostics v_stored = row_count;

  update workspace_documents d
     set state = 'text_ready', error_code = null, claimed_at = now()
   where d.id = p_document_id;
  return v_stored;
end $function$;

CREATE OR REPLACE FUNCTION public.inbox_apply_prepare(p_request bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_params jsonb;
  -- 187: the answers the worker holds, for a request a sync, a follow-up or the fallback skill filed.
  v_held   jsonb := '[]'::jsonb;   -- 187:
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if not inbox_apply_is_own_claim(p_request) then
    raise exception 'inbox_apply_prepare: request % is not the apply worker''s claim', coalesce(p_request::text, 'null')
      using errcode = '22023';
  end if;

  -- 042's writer first, always (the skill's step 2): an answer given between folds is still
  -- applied_at null, and archiving it would take it out of 042's scan for good.
  perform apply_resolutions();

  select a.params into v_params from agent_requests a where a.id = p_request;

  -- 187 (R3): a sync's, a follow-up's and the fallback skill's request carry a trigger; the Inbox
  -- button's carries none, so a press gets an empty list and tries held answers again (open item
  -- O-1). Inside a press's chain (a follow-up with retry_held, the JSON boolean true and nothing
  -- else) only what that chain itself already failed on, the request's own skip, is left alone,
  -- which is 186's rule and keeps the chain from looping. Every other request gets the held set.
  -- A login that can insert a request can at most ask for what a press does; it cannot make
  -- anything held.
  if coalesce(v_params->>'trigger', '') = '' then
    null;
  elsif v_params->'retry_held' = 'true'::jsonb then
    select coalesce(jsonb_agg(s.v order by s.ord), '[]'::jsonb) into v_held
      from jsonb_array_elements(case when jsonb_typeof(v_params->'skip') = 'array'
                                     then v_params->'skip' else '[]'::jsonb end)
           with ordinality as s(v, ord)
     where jsonb_typeof(s.v) = 'number';
  else
    select coalesce(jsonb_agg(h.id order by h.id), '[]'::jsonb) into v_held
      from public.inbox_apply_held_items() as h(id);
  end if;

  return jsonb_build_object(
    'params', coalesce(v_params, '{}'::jsonb),
    'queue', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', q.id, 'kind', q.kind, 'course_id', q.course_id, 'entity', q.entity, 'ref', q.ref,
               'field', q.field, 'question', q.question, 'state', q.state, 'accept', q.accept,
               'has_note', q.has_note, 'was_applied', q.was_applied, 'applied_at', q.applied_at,
               'resolved_at', q.resolved_at,
               -- 185: the question link_file_sessions raises (123), and nothing that only looks like it.
               'session_link', (
                 select jsonb_build_object(
                          'file_id', sl.file_id,
                          'pick', case when q.resolution->>'session_id' ~ '^[0-9]{1,18}$'
                                       then (q.resolution->>'session_id')::bigint end,
                          'file_found', f.id is not null,
                          'file_current', f.id is not null and f.superseded_by is null,
                          'file_session_id', f.session_id)
                   from (select substring(q.ref from '^session_link/([0-9]{1,18})$')::bigint as file_id) sl
                   left join bb_files f on f.id = sl.file_id
                  where q.kind = 'stack_must_confirm' and q.entity = 'bb_file' and q.field = 'session_id'
                    and sl.file_id is not null))
               order by q.course_id nulls last, q.resolved_at, q.id), '[]'::jsonb)
        from v_inbox_queue q),
    'runs_today', (
      select count(*) from agent_requests a
       where a.kind = 'inbox_feedback' and a.id <> p_request
         and a.claimed_by = 'inbox-apply-runner'
         and a.result->'claude'->>'started' = 'true'
         and (a.claimed_at at time zone 'America/New_York')::date
             = (now() at time zone 'America/New_York')::date),
    'held', v_held);   -- 187:
end $function$;

CREATE OR REPLACE FUNCTION public.inbox_apply_begin_item(p_request bigint, p_item bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if not inbox_apply_is_own_claim(p_request) then
    raise exception 'inbox_apply_begin_item: request % is not the apply worker''s claim', coalesce(p_request::text, 'null')
      using errcode = '22023';
  end if;

  -- The lock holds until the caller's transaction ends, so an Undo in the app waits for it.
  perform 1 from attention_items i
    where i.id = p_item and i.state in ('resolved', 'dismissed')
      and i.kind <> 'assistant_proposal'   -- 205: decided by 206, never applied
    for update;
  if not found then
    -- Taken back (Undo) or archived since the batch was read: the caller skips it.
    perform set_config('inbox_apply.item', '', true);
    return false;
  end if;

  perform set_config('inbox_apply.item', p_item::text, true);
  perform set_config('inbox_apply.request', p_request::text, true);
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.inbox_apply_archive(p_request bigint, p_item bigint, p_decision jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_buckets constant text[] := array['needs_change', 'applied_by_transform', 'kept', 'dismissed',
                                     'recorded_elsewhere'];
  v_wrote boolean;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if not inbox_apply_is_own_claim(p_request) then
    raise exception 'inbox_apply_archive: request % is not the apply worker''s claim', coalesce(p_request::text, 'null')
      using errcode = '22023';
  end if;
  if p_item is null or p_decision is null or jsonb_typeof(p_decision) <> 'object' then
    raise exception 'inbox_apply_archive: the decision must be a jsonb object' using errcode = '22023';
  end if;
  -- The shape the exporter renders (182) and the app reads (decision.change). Text, not trust.
  if p_decision->>'schema' is distinct from 'inbox-decision/1'
     or p_decision->>'item' is distinct from p_item::text
     or p_decision->>'request' is distinct from p_request::text
     or (p_decision->>'bucket' = any (c_buckets)) is not true
     or p_decision->>'mode' is distinct from 'unattended'
     or jsonb_typeof(p_decision->'change') is distinct from 'string'
     or btrim(p_decision->>'change') = ''
     or jsonb_typeof(p_decision->'rule') is distinct from 'string'
     or (p_decision ? 'sources' and jsonb_typeof(p_decision->'sources') <> 'array')
     or (p_decision ? 'flagged' and jsonb_typeof(p_decision->'flagged') not in ('object', 'null')) then
    raise exception 'inbox_apply_archive: the decision for item % is not an inbox-decision/1 record', p_item
      using errcode = '22023';
  end if;
  -- 186: the mark of a question nobody answered. On an answer it would make the transform read
  -- the answer as never given (163), so it is never this function's to store, whatever its value.
  if p_decision ? 'closed_itself' then
    raise exception 'inbox_apply_archive: the decision for item % carries closed_itself, which marks a question nobody answered', p_item
      using errcode = '22023';
  end if;

  perform 1 from attention_items i
    where i.id = p_item and i.state in ('resolved', 'dismissed')
      and i.kind <> 'assistant_proposal'   -- 205: a proposal is never archived
    for update;
  if not found then
    return false;
  end if;

  -- 042's F3 rule, read from the log and not from the caller: applied_at is stamped only when a
  -- row was actually written for this item by this request.
  select exists (select 1 from inbox_apply_writes w
                  where w.item_id = p_item and w.request_id = p_request) into v_wrote;
  if v_wrote then
    update attention_items i set applied_at = now()
     where i.id = p_item and i.applied_at is null;
  end if;

  perform archive_attention_item(p_item, p_decision, 'inbox-apply request ' || p_request);
  perform set_config('inbox_apply.item', '', true);
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.inbox_apply_close(p_request bigint, p_state text, p_result jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- 180's lock: every function that files an inbox_feedback request takes it.
  c_lock_key   constant bigint := 1400910002;
  c_claimant   constant text := 'inbox-apply-runner';
  -- The run errors (apply/src/report.ts) that only a run whose sign-in worked can end with.
  c_signed_in  constant text[] := array['not_applied', 'timed_out', 'usage_limit', 'budget_exceeded'];
  v_skip       bigint[] := '{}';
  v_archived   integer := 0;
  v_follow     bigint;
  v_signed_in  boolean;
  v_stuck      boolean;
  v_one        jsonb;      -- 187:
  v_params     jsonb;      -- 187: the request's params, for v_retry and the hold insert
  v_retry      boolean;    -- 187: a press of Apply answers and its chain (R3)
  v_stands     boolean;    -- 187: a hold stands for an id of this close's skip (round 4)
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if p_result is null or jsonb_typeof(p_result) <> 'object'
     or jsonb_typeof(p_result->'lines') is distinct from 'array'
     or exists (select 1 from jsonb_array_elements(p_result->'lines') l where jsonb_typeof(l) <> 'string') then
    raise exception 'inbox_apply_close: the result must be an object whose lines is an array of text'
      using errcode = '22023';
  end if;
  if p_state is null or p_state not in ('done', 'failed') then
    raise exception 'inbox_apply_close: state must be done or failed, not %', coalesce(p_state, 'null')
      using errcode = '22023';
  end if;
  if p_result ? 'skip' then
    if jsonb_typeof(p_result->'skip') <> 'array'
       or exists (select 1 from jsonb_array_elements(p_result->'skip') s where jsonb_typeof(s) <> 'number') then
      raise exception 'inbox_apply_close: skip must be an array of item ids' using errcode = '22023';
    end if;
    select coalesce(array_agg((s #>> '{}')::bigint), '{}') into v_skip
      from jsonb_array_elements(p_result->'skip') s;
  end if;
  -- 187: skip_seen is the time the run was handed for each skipped item: [{id, resolved_at}], the
  -- time exactly as inbox_apply_prepare gave it (a string) or null. Anything else is refused, as a
  -- malformed skip is. A close with no skip_seen writes no hold.
  if p_result ? 'skip_seen' then
    if jsonb_typeof(p_result->'skip_seen') <> 'array' then
      raise exception 'inbox_apply_close: skip_seen must be an array of {id, resolved_at}' using errcode = '22023';
    end if;
    for v_one in select e.value from jsonb_array_elements(p_result->'skip_seen') as e(value) loop
      if jsonb_typeof(v_one) <> 'object'
         or jsonb_typeof(v_one->'id') is distinct from 'number'
         or coalesce(jsonb_typeof(v_one->'resolved_at'), 'null') not in ('string', 'null') then
        raise exception 'inbox_apply_close: skip_seen must be an array of {id, resolved_at}' using errcode = '22023';
      end if;
      begin
        if (v_one->>'id')::numeric <> trunc((v_one->>'id')::numeric) then
          raise exception 'inbox_apply_close: skip_seen holds an id that is not a whole number' using errcode = '22023';
        end if;
        perform ((v_one->>'id')::numeric)::bigint;
        if v_one->>'resolved_at' is not null then
          perform (v_one->>'resolved_at')::timestamptz;
        end if;
      exception when others then
        raise exception 'inbox_apply_close: skip_seen holds an id or a time that does not parse' using errcode = '22023';
      end;
    end loop;
  end if;
  if jsonb_typeof(p_result->'archived') = 'number' then
    v_archived := (p_result->>'archived')::numeric::integer;
  end if;

  -- 187: select ... into v_params replaces 186's `perform 1` (same lock, same conditions).
  select a.params into v_params from agent_requests a
    where a.id = p_request and a.kind = 'inbox_feedback' and a.state = 'claimed'
      and a.claimed_by = c_claimant
    for update;
  if not found then
    raise exception 'inbox_apply_close: request % is not the apply worker''s claim', coalesce(p_request::text, 'null')
      using errcode = '22023';
  end if;
  -- 187 (R3): a retry request is one a press of Apply answers started: no trigger in its params, or
  -- retry_held as the JSON boolean true (a follow-up inside that press's chain; nothing else counts).
  v_retry := coalesce(v_params->>'trigger', '') = '' or v_params->'retry_held' = 'true'::jsonb;

  update agent_requests a
     set state = p_state, finished_at = now(), result = p_result
   where a.id = p_request;

  -- 187: the holds, before either test below. A new hold is a FAILED close's alone: the worker never
  -- closes done with an answer newly left behind (that is not_applied, a failed close), and only a
  -- failed close raises the notice. One for each id of this close's skip that skip_seen gives a time
  -- for, that is still in the queue, and whose queue row still carries that same time: an answer
  -- given again while the run was open carries a newer time and is not held, because no run tried
  -- it. A hold for the same answer is kept as it is; one for an older answer is replaced.
  if p_state = 'failed' and p_result ? 'skip_seen' then
    insert into inbox_apply_holds (item_id, request_id, resolved_at, held_at)
    select distinct on (q.id) q.id, p_request, q.resolved_at, now()
      from jsonb_array_elements(p_result->'skip_seen') as e(value)
      join v_inbox_queue q
        on q.id = ((e.value->>'id')::numeric)::bigint
       and q.resolved_at is not distinct from (e.value->>'resolved_at')::timestamptz
     where q.id = any (v_skip)
       -- 187 (round 3): the failed close of a retry follow-up writes no hold for an id in that
       -- request's own params.skip. It was handed those ids as `held`, the worker copies them into
       -- its skip with the answer's present time, and this run never tried them: an answer given
       -- again in the middle of a press's chain, or a hand-written request, would be held untried.
       -- A hold that already stands for the same answer is untouched; the id stays in v_skip, so
       -- the notice stays open. (`is not true`: the conjunction is null for an ordinary request.)
       and (coalesce(v_params->>'trigger', '') <> ''
            and v_params->'retry_held' = 'true'::jsonb
            and jsonb_typeof(v_params->'skip') = 'array'
            and v_params->'skip' @> to_jsonb(q.id)) is not true
     order by q.id
    on conflict (item_id) do update
      set request_id = excluded.request_id, resolved_at = excluded.resolved_at, held_at = excluded.held_at
      where inbox_apply_holds.resolved_at is distinct from excluded.resolved_at;
  end if;
  -- 187: and, on either close, the holds whose item has left the queue or was answered again are removed.
  delete from inbox_apply_holds h
   where not exists (select 1 from v_inbox_queue q
                      where q.id = h.item_id and q.resolved_at is not distinct from h.resolved_at);

  -- 187 (round 4): does a hold stand, after the holds above, for at least one id of this close's skip?
  -- The same test as inbox_apply_held_items (the hold's time is the queue row's own, and the row
  -- needs a reader). Only then does the notice say a sync will not try again.
  v_stands := exists (select 1 from public.inbox_apply_held_items() as h(id) where h.id = any (v_skip));

  if p_state = 'failed' then
    perform raise_attention(
      null, 'stack_must_confirm', null, 'agent_request',
      case when p_result->>'error' = 'sign_in_expired' then 'apply-login-required' else 'inbox-apply-failed' end,
      null, null, null,
      case
        when p_result->>'error' = 'sign_in_expired'
          then format('The apply worker''s Claude sign-in has expired, so Inbox apply request %s did not run. Renew the token (claude setup-token), then press Apply answers.', p_request)
        -- 187: answers a run could not apply are held. A sync does not try them again; a new answer
        -- to one of them, or a press of Apply answers, does. No Undo: the card offers none for every row.
        -- 187: Only when a hold stands for an id of this close's skip (v_stands): the old worker
        -- writes none, an answer given again during the run gets none, and an empty skip has none;
        -- the next sync tries those, so 186's sentence below is the true one.
        when p_result->>'error' = 'not_applied' and v_stands
          then format('Inbox apply request %s failed: %s. Answers it had already applied stay applied. A sync does not try again the answers it could not apply; a new answer to one of them, or a press of Apply answers, does.',
                      p_request, left(coalesce(p_result->>'error', 'no error recorded'), 200))
        else format('Inbox apply request %s failed: %s. Answers it had already applied stay applied; press Apply answers to run the rest.',
                    p_request, left(coalesce(p_result->>'error', 'no error recorded'), 200))
      end,
      null);
  end if;

  -- The two notices a failed close raises close themselves (114's closed_itself record shape), each
  -- once what it says is no longer true and not before.
  -- "Sign in again": a run that started Claude and got as far as a result has signed in.
  v_signed_in := p_result->'claude'->>'started' = 'true'
                 and (p_state = 'done' or (p_result->>'error' = any (c_signed_in)) is true);
  -- 187: "The apply run failed ... ": an answer a failed run could not apply still waits. Three arms
  -- (R4): this close's own skip; a waiting answer that is held; and 186's own arm exactly as it was
  -- (a failed request of the worker listed the id in its skip and finished at or after the answer's
  -- resolved_at), which still covers the old worker, that sends no skip_seen and so writes no
  -- hold. Only this notice reads that third arm, and it decides nothing else: the hold,
  -- inbox_apply_held_items(), sync_request_inbox_apply and prepare never read agent_requests for it,
  -- because other logins can write it (finding F2). The request just closed is in that arm when it
  -- failed.
  v_stuck := exists (
    select 1 from v_inbox_queue q
     where q.id = any (v_skip)
        or exists (select 1 from public.inbox_apply_held_items() as h(id) where h.id = q.id)
        or exists (select 1 from agent_requests a
                    where a.kind = 'inbox_feedback' and a.state = 'failed' and a.claimed_by = c_claimant
                      and jsonb_typeof(a.result->'skip') = 'array'
                      and a.result->'skip' @> to_jsonb(q.id)
                      and a.finished_at >= coalesce(q.resolved_at, '-infinity'::timestamptz)));
  update attention_items i
     set state = 'archived', archived_at = now(), archived_by = c_claimant,
         decision = jsonb_build_object('closed_itself', true, 'rule', 'a later apply run finished',
                                       'sync_run_id', null, 'trigger', 'inbox_apply_close')
   where i.kind = 'stack_must_confirm' and i.course_id is null and i.state = 'open'
     and (   (i.ref = 'apply-login-required' and v_signed_in)
          or (i.ref = 'inbox-apply-failed' and p_state = 'done' and not v_stuck));

  -- The rest of the queue: one follow-up, only after a run that archived something (so a batch
  -- that gets nowhere never loops), and never for rows this run could not apply (skip). 187: a
  -- retry request's (R3) follow-up is filed while any row outside this close's skip waits, held or
  -- not, and carries retry_held so its own prepare leaves alone only this close's skip; every other
  -- request's also leaves out the held rows, which a follow-up would only skip.
  if v_archived > 0 and exists (
       select 1 from v_inbox_queue q
        where not (q.id = any (v_skip))
          and (v_retry
               or not exists (select 1 from public.inbox_apply_held_items() as h(id) where h.id = q.id))) then
    perform pg_advisory_xact_lock(c_lock_key);
    if not exists (select 1 from agent_requests a
                    where a.kind = 'inbox_feedback' and a.state in ('queued', 'claimed')) then
      insert into agent_requests (kind, scope, state, params, note)
      values ('inbox_feedback', 'all', 'queued',
              jsonb_build_object('trigger', 'followup', 'after', p_request, 'skip', to_jsonb(v_skip))
                || case when v_retry then jsonb_build_object('retry_held', true) else '{}'::jsonb end,
              format('queued by the apply worker after request %s', p_request))
      returning id into v_follow;
    end if;
  end if;
  return v_follow;
end $function$;

CREATE OR REPLACE FUNCTION public.inbox_apply_run_facts(p_request bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_by text := 'inbox-apply request ' || p_request;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if p_request is null or not exists (
       select 1 from agent_requests a where a.id = p_request and a.kind = 'inbox_feedback') then
    raise exception 'inbox_apply_run_facts: % is not an inbox_feedback request', coalesce(p_request::text, 'null')
      using errcode = '22023';
  end if;
  return jsonb_build_object(
    'archived_ids', (select coalesce(jsonb_agg(i.id order by i.id), '[]'::jsonb)
                       from attention_items i where i.archived_by = v_by),
    'changed_ids', (select coalesce(jsonb_agg(distinct w.item_id), '[]'::jsonb)
                      from inbox_apply_writes w
                      join attention_items i on i.id = w.item_id and i.archived_by = v_by
                     where w.request_id = p_request),
    'writes', (select count(*) from inbox_apply_writes w where w.request_id = p_request),
    'unarchived_writes', (select coalesce(jsonb_agg(distinct w.item_id), '[]'::jsonb)
                            from inbox_apply_writes w
                            join attention_items i on i.id = w.item_id
                           where w.request_id = p_request and i.archived_by is distinct from v_by),
    'flagged', (select coalesce(jsonb_agg(jsonb_build_object('item', i.id, 'flagged', i.decision->'flagged')
                                          order by i.id), '[]'::jsonb)
                  from attention_items i
                 where i.archived_by = v_by and jsonb_typeof(i.decision->'flagged') = 'object'),
    'left_ids', (select coalesce(jsonb_agg(q.id order by q.id), '[]'::jsonb) from v_inbox_queue q));
end $function$;

CREATE OR REPLACE FUNCTION public.announcement_review_prepare(p_request bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_batch constant integer := 6;
  v_ids   bigint[];
  v_list  jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if not announcement_review_is_own_claim(p_request) then
    raise exception 'announcement_review_prepare: request % is not the apply worker''s claim',
      coalesce(p_request::text, 'null') using errcode = '22023';
  end if;

  -- Ids only: the text is read by the skill through its query tool.
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', u.id, 'course_id', u.course_id, 'title', u.title, 'posted_at', u.posted_at,
           'modified_at', u.modified_at, 'bb_item_id', u.bb_item_id)
           order by u.sort_at, u.id), '[]'::jsonb),
         coalesce(array_agg(u.id), '{}')
    into v_list, v_ids
    from (select v.id, v.course_id, v.title, v.posted_at, v.modified_at, v.bb_item_id,
                 coalesce(v.posted_at, v.captured_at) as sort_at
            from v_announcements_unreviewed v
           order by coalesce(v.posted_at, v.captured_at), v.id
           limit c_batch) u;

  -- One attempt per announcement handed out (a second prepare of the same request counts once):
  -- announcement_review_close refuses a post two timed-out runs could not finish.
  insert into announcement_review_attempts (announcement_id, request_id)
  select i, p_request from unnest(v_ids) i
  on conflict (announcement_id, request_id) do nothing;

  return jsonb_build_object(
    'announcements', v_list,
    -- The announcement reader has its own daily cap: only its own started runs count.
    'runs_today', (
      select count(*) from agent_requests a
       where a.kind = 'announcement_review' and a.id <> p_request
         and a.claimed_by = 'inbox-apply-runner'
         and a.result->'claude'->>'started' = 'true'
         and (a.claimed_at at time zone 'America/New_York')::date
             = (now() at time zone 'America/New_York')::date));
end $function$;

CREATE OR REPLACE FUNCTION public.announcement_review_record(p_request bigint, p_announcement bigint, p_decision jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_entries constant integer := 5;
  c_max_quote   constant integer := 500;
  c_max_ask     constant integer := 300;
  v_a        announcements%rowtype;
  v_outcome  text;
  v_summary  text;
  v_add      jsonb;
  v_change   jsonb;
  v_ask      jsonb;
  v_title_n  text;
  v_body_n   text;
  e          jsonb;
  v_quote    text;
  v_question text;
  v_slug     text;
  v_field    text;
  v_id       text;
  v_key      text;
  v_keys     text[] := '{}';
  v_fb       text[] := '{}';
  v_cur      assignments%rowtype;
  v_ts       timestamptz;
  v_dt       date;
  v_num      numeric;
  v_to       jsonb;
  v_from     jsonb;
  v_item     bigint;
  v_n        integer;
  v_ref      text;
  v_ask_n    integer := 0;
  v_sugg     jsonb;
  v_added    jsonb := '[]'::jsonb;
  v_raised   jsonb := '[]'::jsonb;
  v_due      jsonb;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if not announcement_review_is_own_claim(p_request) then
    raise exception 'announcement_review_record: request % is not the apply worker''s claim',
      coalesce(p_request::text, 'null') using errcode = '22023';
  end if;
  if p_announcement is null or p_decision is null or jsonb_typeof(p_decision) <> 'object' then
    raise exception 'announcement_review_record: the decision must be a jsonb object for an announcement id'
      using errcode = '22023';
  end if;

  -- Locked, so two recorders of one announcement queue instead of both writing.
  select * into v_a from announcements a where a.id = p_announcement for update;
  if not found then
    raise exception 'announcement_review_record: announcement % does not exist', p_announcement
      using errcode = '22023';
  end if;
  if not exists (select 1 from v_announcements_unreviewed u where u.id = p_announcement) then
    raise exception 'announcement_review_record: announcement % is already reviewed', p_announcement
      using errcode = '22023';
  end if;
  -- Security review (2026-10-19): only an announcement prepare handed to THIS request, so a post that
  -- steers the model cannot close another post's review.
  if not exists (select 1 from announcement_review_attempts t
                  where t.announcement_id = p_announcement and t.request_id = p_request) then
    raise exception 'announcement_review_record: announcement % was not handed to request %', p_announcement, p_request
      using errcode = '22023';
  end if;

  v_title_n := announcement_review_norm(v_a.title);
  v_body_n  := announcement_review_norm(v_a.body);

  -- ---------------------------------------------------------------------------------------
  -- Validation. Any failure refuses the whole decision; nothing is written before it ends.
  -- ---------------------------------------------------------------------------------------
  begin
    v_outcome := p_decision->>'outcome';
    if jsonb_typeof(p_decision->'outcome') is distinct from 'string'
       or v_outcome not in ('nothing', 'acted') then
      raise exception 'announcement_review_record: outcome must be nothing or acted' using errcode = '22023';
    end if;
    v_summary := announcement_review_text(p_decision, 'summary', 300, true);

    v_add    := coalesce(p_decision->'add',    '[]'::jsonb);
    v_change := coalesce(p_decision->'change', '[]'::jsonb);
    v_ask    := coalesce(p_decision->'ask',    '[]'::jsonb);
    if jsonb_typeof(v_add) <> 'array' or jsonb_typeof(v_change) <> 'array' or jsonb_typeof(v_ask) <> 'array' then
      raise exception 'announcement_review_record: add, change and ask must each be an array' using errcode = '22023';
    end if;
    if jsonb_array_length(v_add) > c_max_entries or jsonb_array_length(v_change) > c_max_entries
       or jsonb_array_length(v_ask) > c_max_entries then
      raise exception 'announcement_review_record: at most % entries in each of add, change and ask', c_max_entries
        using errcode = '22023';
    end if;
    if (v_outcome = 'nothing') is distinct from
       (jsonb_array_length(v_add) + jsonb_array_length(v_change) + jsonb_array_length(v_ask) = 0) then
      raise exception 'announcement_review_record: outcome is nothing if and only if add, change and ask are all empty'
        using errcode = '22023';
    end if;

    -- add
    for e in select x from jsonb_array_elements(v_add) x loop
      if jsonb_typeof(e) <> 'object' then
        raise exception 'announcement_review_record: each add entry must be an object' using errcode = '22023';
      end if;
      perform announcement_review_check_quote(e, v_title_n, v_body_n, 'an add', true);
      perform announcement_review_text(e, 'question', c_max_ask, true);
      perform announcement_review_text(e, 'title', 200, true);
      v_slug := announcement_review_text(e, 'slug', 60, true);
      if v_slug !~ '^[a-z0-9][a-z0-9-]{0,59}$' then
        raise exception 'announcement_review_record: slug % is not lowercase letters, digits and hyphens', v_slug
          using errcode = '22023';
      end if;
      v_id := v_a.course_id || '/' || v_slug;
      if exists (select 1 from assignments x where x.id = v_id) or ('add:' || v_id) = any (v_keys) then
        raise exception 'announcement_review_record: assignment % already exists', v_id using errcode = '22023';
      end if;
      v_keys := v_keys || ('add:' || v_id);
      if (e->>'type') is null or not ((e->>'type') = any (enum_range(null::assignment_type)::text[])) then
        raise exception 'announcement_review_record: type % is not an assignment type', coalesce(e->>'type', 'null')
          using errcode = '22023';
      end if;
      if (e->>'submission') is not null
         and not ((e->>'submission') = any (enum_range(null::submission_channel)::text[])) then
        raise exception 'announcement_review_record: submission % is not a submission channel', e->>'submission'
          using errcode = '22023';
      end if;
      if announcement_review_text(e, 'due_at', 64, false) is null
         and announcement_review_text(e, 'due_date', 32, false) is null
         and announcement_review_text(e, 'event_start', 64, false) is null then
        raise exception 'announcement_review_record: an add needs one of due_at, due_date or event_start'
          using errcode = '22023';
      end if;
      if announcement_review_text(e, 'due_at', 64, false) is not null
         and not announcement_review_is_iso_time(e->>'due_at') then
        raise exception 'announcement_review_record: due_at must be ISO-8601 with a Z or +-hh:mm offset'
          using errcode = '22023';
      end if;
      if announcement_review_text(e, 'event_start', 64, false) is not null
         and not announcement_review_is_iso_time(e->>'event_start') then
        raise exception 'announcement_review_record: event_start must be ISO-8601 with a Z or +-hh:mm offset'
          using errcode = '22023';
      end if;
      if announcement_review_text(e, 'due_date', 32, false) is not null
         and (e->>'due_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'announcement_review_record: due_date must be YYYY-MM-DD' using errcode = '22023';
      end if;
      v_ts := announcement_review_text(e, 'due_at', 64, false)::timestamptz;
      v_ts := announcement_review_text(e, 'event_start', 64, false)::timestamptz;
      v_dt := announcement_review_text(e, 'due_date', 32, false)::date;
      if announcement_review_text(e, 'series_key', 200, false) is not null
         and left(e->>'series_key', length(v_a.course_id) + 1) <> v_a.course_id || '/' then
        raise exception 'announcement_review_record: series_key must start with %/', v_a.course_id
          using errcode = '22023';
      end if;
      if e->'sequence_no' is not null and jsonb_typeof(e->'sequence_no') <> 'null' then
        if jsonb_typeof(e->'sequence_no') <> 'number'
           or (e->>'sequence_no')::numeric <> trunc((e->>'sequence_no')::numeric)
           or (e->>'sequence_no')::numeric not between 0 and 32767 then
          raise exception 'announcement_review_record: sequence_no must be a whole number' using errcode = '22023';
        end if;
      end if;
      if e->'points_possible' is not null and jsonb_typeof(e->'points_possible') <> 'null' then
        if jsonb_typeof(e->'points_possible') <> 'number' or (e->>'points_possible')::numeric < 0 then
          raise exception 'announcement_review_record: points_possible must be a number, zero or more'
            using errcode = '22023';
        end if;
      end if;
      perform announcement_review_text(e, 'description', 1000, false);
    end loop;

    -- change
    v_keys := '{}';
    v_fb := '{}';
    for e in select x from jsonb_array_elements(v_change) x loop
      if jsonb_typeof(e) <> 'object' then
        raise exception 'announcement_review_record: each change entry must be an object' using errcode = '22023';
      end if;
      perform announcement_review_check_quote(e, v_title_n, v_body_n, 'a change', true);
      perform announcement_review_text(e, 'question', c_max_ask, true);
      v_id := announcement_review_text(e, 'assignment_id', 200, true);
      select * into v_cur from assignments x where x.id = v_id and x.course_id = v_a.course_id;
      if not found then
        raise exception 'announcement_review_record: assignment % is not in the announcement''s course %',
          v_id, v_a.course_id using errcode = '22023';
      end if;
      v_field := announcement_review_text(e, 'field', 30, true);
      if v_field not in ('due_at', 'due_date', 'points_possible') then
        raise exception 'announcement_review_record: field % is not one of due_at, due_date, points_possible', v_field
          using errcode = '22023';
      end if;
      if v_id || '|' || v_field = any (v_keys) then
        raise exception 'announcement_review_record: two changes to % of %', v_field, v_id using errcode = '22023';
      end if;
      v_keys := v_keys || (v_id || '|' || v_field);
      if v_field = 'points_possible' then
        if jsonb_typeof(e->'to_value') is distinct from 'number' or (e->>'to_value')::numeric < 0 then
          raise exception 'announcement_review_record: to_value for points_possible must be a number, zero or more'
            using errcode = '22023';
        end if;
        if v_cur.points_possible is not distinct from (e->>'to_value')::numeric then
          raise exception 'announcement_review_record: % already has these points', v_id using errcode = '22023';
        end if;
      elsif jsonb_typeof(e->'to_value') is distinct from 'string' then
        raise exception 'announcement_review_record: to_value for % must be text', v_field using errcode = '22023';
      elsif v_field = 'due_at' then
        if not announcement_review_is_iso_time(e->>'to_value') then
          raise exception 'announcement_review_record: to_value for due_at must be ISO-8601 with a Z or +-hh:mm offset'
            using errcode = '22023';
        end if;
        if v_cur.due_at is not distinct from (e->>'to_value')::timestamptz then
          raise exception 'announcement_review_record: % already has this due_at', v_id using errcode = '22023';
        end if;
      else
        if (e->>'to_value') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          raise exception 'announcement_review_record: to_value for due_date must be YYYY-MM-DD' using errcode = '22023';
        end if;
        if v_cur.due_at is not null then
          raise exception 'announcement_review_record: % has a due_at; change due_at, not due_date', v_id
            using errcode = '22023';
        end if;
        if v_cur.due_date is not distinct from (e->>'to_value')::date then
          raise exception 'announcement_review_record: % already has this due_date', v_id using errcode = '22023';
        end if;
      end if;
      -- An open conflict somebody else raised on this field (the transform's, say) is not ours to
      -- overwrite: the change is asked instead, and two such asks about one assignment would collide.
      if exists (select 1 from attention_items i
                  where i.state = 'open' and i.kind = 'conflict' and i.course_id = v_a.course_id
                    and i.ref = v_id and i.field = v_field
                    and coalesce(i.suggested->>'source', '') <> 'announcement') then
        if v_id = any (v_fb) then
          raise exception 'announcement_review_record: two changes to % would both have to be asked', v_id
            using errcode = '22023';
        end if;
        v_fb := v_fb || v_id;
      end if;
    end loop;

    -- ask
    v_keys := '{}';
    for e in select x from jsonb_array_elements(v_ask) x loop
      if jsonb_typeof(e) <> 'object' then
        raise exception 'announcement_review_record: each ask entry must be an object' using errcode = '22023';
      end if;
      perform announcement_review_check_quote(e, v_title_n, v_body_n, 'an ask', false);
      perform announcement_review_text(e, 'question', c_max_ask, true);
      v_id := announcement_review_text(e, 'assignment_id', 200, false);
      if v_id is not null then
        if not exists (select 1 from assignments x where x.id = v_id and x.course_id = v_a.course_id) then
          raise exception 'announcement_review_record: assignment % is not in the announcement''s course %',
            v_id, v_a.course_id using errcode = '22023';
        end if;
        if v_id = any (v_keys) or v_id = any (v_fb) then
          raise exception 'announcement_review_record: two asks about %', v_id using errcode = '22023';
        end if;
        v_keys := v_keys || v_id;
      end if;
    end loop;
  exception
    when sqlstate '22023' then
      raise;
    when others then
      -- A value that does not cast (a date, a timestamp, a number) is a refusal, not a crash.
      raise exception 'announcement_review_record: the decision does not validate (%)', sqlerrm
        using errcode = '22023';
  end;

  -- ---------------------------------------------------------------------------------------
  -- Writes. Every raise carries the same `suggested`; the web keys off suggested.source.
  -- ---------------------------------------------------------------------------------------
  for e in select x from jsonb_array_elements(v_add) x loop
    v_id    := v_a.course_id || '/' || (e->>'slug');
    v_sugg  := jsonb_build_object('source', 'announcement', 'announcement_id', v_a.id,
                 'bb_item_id', v_a.bb_item_id, 'announcement_title', v_a.title,
                 'posted_at', v_a.posted_at, 'quote', e->>'quote');
    insert into assignments (id, course_id, title, type, recurrence, series_key, sequence_no,
                             due_at, due_date, event_start, points_possible, submission, description,
                             bb_item_id, source, source_ref, confidence)
    values (v_id, v_a.course_id, e->>'title', (e->>'type')::assignment_type, 'one_off',
            nullif(e->>'series_key', ''), (e->>'sequence_no')::numeric::smallint,
            nullif(e->>'due_at', '')::timestamptz, nullif(e->>'due_date', '')::date,
            nullif(e->>'event_start', '')::timestamptz, (e->>'points_possible')::numeric,
            coalesce((e->>'submission')::submission_channel, 'unknown'), nullif(e->>'description', ''),
            null, 'blackboard',
            format('announcement %s (%s)', v_a.bb_item_id, v_a.posted_at::date), 'tentative');
    select coalesce(to_jsonb(a.due_at), to_jsonb(a.due_date::text), to_jsonb(a.event_start)) into v_due
      from assignments a where a.id = v_id;
    perform raise_attention(null, 'deadline', v_a.course_id, 'assignment', v_id, 'announcement_add',
                            null, v_due, e->>'question', v_sugg);
    select i.id into v_item from attention_items i
     where i.state = 'open' and i.kind = 'deadline' and i.course_id = v_a.course_id
       and i.ref = v_id and i.field = 'announcement_add' order by i.id desc limit 1;
    insert into announcement_review_writes (request_id, announcement_id, action, assignment_id, attention_item_id)
    values (p_request, v_a.id, 'add', v_id, v_item);
    v_added := v_added || to_jsonb(v_id);
    if v_item is not null then v_raised := v_raised || to_jsonb(v_item); end if;
  end loop;

  for e in select x from jsonb_array_elements(v_change) x loop
    v_id    := e->>'assignment_id';
    v_field := e->>'field';
    v_sugg  := jsonb_build_object('source', 'announcement', 'announcement_id', v_a.id,
                 'bb_item_id', v_a.bb_item_id, 'announcement_title', v_a.title,
                 'posted_at', v_a.posted_at, 'quote', e->>'quote');
    select * into v_cur from assignments x where x.id = v_id;
    if v_field = 'points_possible' then
      v_from := to_jsonb(v_cur.points_possible);
      v_to   := to_jsonb((e->>'to_value')::numeric);
    elsif v_field = 'due_at' then
      v_from := coalesce(to_jsonb(v_cur.due_at), to_jsonb(v_cur.due_date::text));
      v_to   := to_jsonb((e->>'to_value')::timestamptz);
    else
      v_from := to_jsonb(v_cur.due_date::text);
      v_to   := to_jsonb(((e->>'to_value')::date)::text);
    end if;
    if exists (select 1 from attention_items i
                where i.state = 'open' and i.kind = 'conflict' and i.course_id = v_a.course_id
                  and i.ref = v_id and i.field = v_field
                  and coalesce(i.suggested->>'source', '') <> 'announcement') then
      -- Somebody else's open conflict stands on this field: ask, naming the announced value.
      perform raise_attention(null, 'stack_must_confirm', v_a.course_id, 'assignment', v_id, 'announcement',
                              null, v_to,
                              left(format('The announcement gives %s = %s for %s. %s',
                                          v_field, v_to #>> '{}', v_id, e->>'question'), 600),
                              v_sugg);
      select i.id into v_item from attention_items i
       where i.state = 'open' and i.kind = 'stack_must_confirm' and i.course_id = v_a.course_id
         and i.ref = v_id and i.field = 'announcement' order by i.id desc limit 1;
      insert into announcement_review_writes (request_id, announcement_id, action, assignment_id, attention_item_id)
      values (p_request, v_a.id, 'ask', v_id, v_item);
    else
      perform raise_attention(null, 'conflict', v_a.course_id, 'assignment', v_id, v_field,
                              v_from, v_to, e->>'question', v_sugg);
      select i.id into v_item from attention_items i
       where i.state = 'open' and i.kind = 'conflict' and i.course_id = v_a.course_id
         and i.ref = v_id and i.field = v_field order by i.id desc limit 1;
      insert into announcement_review_writes (request_id, announcement_id, action, assignment_id, attention_item_id)
      values (p_request, v_a.id, 'change', v_id, v_item);
    end if;
    if v_item is not null then v_raised := v_raised || to_jsonb(v_item); end if;
  end loop;

  for e in select x from jsonb_array_elements(v_ask) x loop
    v_id   := e->>'assignment_id';
    v_sugg := jsonb_build_object('source', 'announcement', 'announcement_id', v_a.id,
                'bb_item_id', v_a.bb_item_id, 'announcement_title', v_a.title,
                'posted_at', v_a.posted_at, 'quote', e->>'quote');
    if v_id is not null then
      perform raise_attention(null, 'stack_must_confirm', v_a.course_id, 'assignment', v_id, 'announcement',
                              null, null, e->>'question', v_sugg);
      v_ref := v_id;
    else
      v_ask_n := v_ask_n + 1;
      v_ref := 'announcement:' || coalesce(v_a.bb_item_id, v_a.id::text)
               || case when v_ask_n > 1 then '#' || v_ask_n else '' end;
      perform raise_attention(null, 'stack_must_confirm', v_a.course_id, 'announcement', v_ref, 'announcement',
                              null, null, e->>'question', v_sugg);
    end if;
    select i.id into v_item from attention_items i
     where i.state = 'open' and i.kind = 'stack_must_confirm' and i.course_id = v_a.course_id
       and i.ref = v_ref and i.field = 'announcement' order by i.id desc limit 1;
    insert into announcement_review_writes (request_id, announcement_id, action, assignment_id, attention_item_id)
    values (p_request, v_a.id, 'ask', v_id, v_item);
    if v_item is not null then v_raised := v_raised || to_jsonb(v_item); end if;
  end loop;

  insert into announcement_reviews (announcement_id, modified_seen, request_id, reviewed_at, outcome, summary, detail)
  values (v_a.id, coalesce(v_a.modified_at, v_a.posted_at), p_request, now(), v_outcome, v_summary, p_decision)
  on conflict (announcement_id) do update
     set modified_seen = excluded.modified_seen, request_id = excluded.request_id,
         reviewed_at = excluded.reviewed_at, outcome = excluded.outcome,
         summary = excluded.summary, detail = excluded.detail;

  return jsonb_build_object('added', v_added, 'raised', v_raised);
end $function$;

CREATE OR REPLACE FUNCTION public.announcement_review_skip(p_request bigint, p_announcement bigint, p_why text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_a announcements%rowtype;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if not announcement_review_is_own_claim(p_request) then
    raise exception 'announcement_review_skip: request % is not the apply worker''s claim',
      coalesce(p_request::text, 'null') using errcode = '22023';
  end if;
  if p_why is null or btrim(p_why) = '' or length(p_why) > 300 then
    raise exception 'announcement_review_skip: the reason must be 1 to 300 characters' using errcode = '22023';
  end if;
  select * into v_a from announcements a where a.id = p_announcement for update;
  if not found then
    raise exception 'announcement_review_skip: announcement % does not exist', coalesce(p_announcement::text, 'null')
      using errcode = '22023';
  end if;
  -- Already reviewed (or recorded by this very run): nothing to mark.
  if not exists (select 1 from v_announcements_unreviewed u where u.id = p_announcement) then
    return false;
  end if;
  -- Security review (2026-10-19): the same rule as record, only an announcement handed to this request.
  if not exists (select 1 from announcement_review_attempts t
                  where t.announcement_id = p_announcement and t.request_id = p_request) then
    raise exception 'announcement_review_skip: announcement % was not handed to request %', p_announcement, p_request
      using errcode = '22023';
  end if;

  insert into announcement_reviews (announcement_id, modified_seen, request_id, reviewed_at, outcome, summary, detail)
  values (v_a.id, coalesce(v_a.modified_at, v_a.posted_at), p_request, now(), 'refused', p_why,
          jsonb_build_object('why', p_why))
  on conflict (announcement_id) do update
     set modified_seen = excluded.modified_seen, request_id = excluded.request_id,
         reviewed_at = excluded.reviewed_at, outcome = excluded.outcome,
         summary = excluded.summary, detail = excluded.detail;
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.announcement_review_close(p_request bigint, p_state text, p_result jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- 210's lock: every function that files an announcement_review request takes it.
  c_lock_key constant bigint := 1400910003;
  v_follow   bigint;
begin
  -- 247: act for the account this job belongs to; from here on row security scopes every read and write.
  perform private.act_for_request(p_request);
  if p_result is null or jsonb_typeof(p_result) <> 'object'
     or (p_result ? 'lines' and (jsonb_typeof(p_result->'lines') <> 'array'
         or exists (select 1 from jsonb_array_elements(p_result->'lines') l where jsonb_typeof(l) <> 'string'))) then
    raise exception 'announcement_review_close: the result must be an object whose lines, if present, is an array of text'
      using errcode = '22023';
  end if;
  if p_state is null or p_state not in ('done', 'failed') then
    raise exception 'announcement_review_close: state must be done or failed, not %', coalesce(p_state, 'null')
      using errcode = '22023';
  end if;

  perform 1 from agent_requests a
    where a.id = p_request and a.kind = 'announcement_review' and a.state = 'claimed'
      and a.claimed_by = 'inbox-apply-runner'
    for update;
  if not found then
    raise exception 'announcement_review_close: request % is not the apply worker''s claim',
      coalesce(p_request::text, 'null') using errcode = '22023';
  end if;

  update agent_requests a
     set state = p_state, finished_at = now(), result = p_result
   where a.id = p_request;

  -- A post two runs of ours timed out on, or ran out of budget on, is refused so it cannot burn a
  -- third. An outage (sign_in_expired, usage_limit, cli_error, interrupted, daily_cap) is not the
  -- post's fault and never refuses anything.
  if p_state = 'failed' and p_result->>'error' in ('timed_out', 'budget_exceeded') then
    insert into announcement_reviews (announcement_id, modified_seen, request_id, reviewed_at, outcome, summary, detail)
    select u.id, coalesce(u.modified_at, u.posted_at), p_request, now(), 'refused',
           'two runs ended without a decision',
           jsonb_build_object('why', 'two runs ended without a decision', 'attempts', t.n, 'error', p_result->>'error')
      from v_announcements_unreviewed u
      join (select x.announcement_id, count(*) as n from announcement_review_attempts x
             group by x.announcement_id) t on t.announcement_id = u.id
     where t.n >= 2
       and exists (select 1 from announcement_review_attempts y
                    where y.announcement_id = u.id and y.request_id = p_request)
    on conflict (announcement_id) do update
       set modified_seen = excluded.modified_seen, request_id = excluded.request_id,
           reviewed_at = excluded.reviewed_at, outcome = excluded.outcome,
           summary = excluded.summary, detail = excluded.detail;
  end if;

  -- One follow-up for the rest, only after a run that reviewed something (a run that gets nowhere
  -- never loops).
  if p_state = 'done'
     and exists (select 1 from announcement_reviews r where r.request_id = p_request)
     and exists (select 1 from v_announcements_unreviewed) then
    perform pg_advisory_xact_lock(c_lock_key);
    if not exists (select 1 from agent_requests a
                    where a.kind = 'announcement_review' and a.state in ('queued', 'claimed')) then
      insert into agent_requests (kind, scope, state, params, note)
      values ('announcement_review', 'all', 'queued',
              jsonb_build_object('trigger', 'follow_up', 'after', p_request),
              format('queued by the apply worker after request %s', p_request))
      returning id into v_follow;
    end if;
  end if;
  return v_follow;
end $function$;

-- ALTER ... OWNER needs the new owner to hold CREATE on the schema; taken back at the end (section 7).
grant create on schema public to tenant_job;

-- owner: every function above, plus apply_resolutions() (called inside inbox_apply_prepare and
-- transform_tick_account, after they act; it takes no id of its own)
alter function public.run_transform(p_run_id uuid, p_trigger text) owner to tenant_job;
alter function public.stage_announcements(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.stage_assignments(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.stage_attempts(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.stage_content(p_run_id uuid) owner to tenant_job;
alter function public.stage_courses(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.stage_files(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.stage_gaps(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.stage_gradebook(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.supersede_replaced_files(p_run_id uuid, p_sync_run_id bigint) owner to tenant_job;
alter function public.bind_announcement_rows(p_run_id uuid) owner to tenant_job;
alter function public.bind_expected_courses(p_run_id uuid) owner to tenant_job;
alter function public.material_history_record(p_run_id uuid) owner to tenant_job;
alter function public.close_cleared_gaps(p_sync_run_id bigint, p_trigger text) owner to tenant_job;
alter function public.link_file_sessions(p_sync_run_id bigint) owner to tenant_job;
alter function public.link_reading_files(p_sync_run_id bigint) owner to tenant_job;
alter function public.raise_attention(p_sync_run_id bigint, p_kind text, p_course_id text, p_entity text, p_ref text, p_field text, p_from jsonb, p_to jsonb, p_question text, p_suggested jsonb) owner to tenant_job;
alter function public.sync_next() owner to tenant_job;
alter function public.sync_claim(p_id bigint) owner to tenant_job;
alter function public.sync_close(p_id bigint, p_state text, p_report jsonb) owner to tenant_job;
alter function public.sync_enqueue(p_trigger text) owner to tenant_job;
alter function public.sync_own_claims() owner to tenant_job;
alter function public.sync_requeue_orphans() owner to tenant_job;
alter function public.sync_sweep_stale() owner to tenant_job;
alter function public.sync_login_ok() owner to tenant_job;
alter function public.sync_login_required() owner to tenant_job;
alter function public.sync_login_sync_due(p_now timestamp with time zone) owner to tenant_job;
alter function public.sync_register_run(p_id bigint, p_run_id uuid) owner to tenant_job;
alter function public.sync_run_outcome(p_run_id uuid) owner to tenant_job;
alter function public.sync_file_worklist() owner to tenant_job;
alter function public.sync_file_stored(p_id bigint, p_key text, p_relpath text, p_sha256 text, p_bytes integer, p_mime text, p_text_status text) owner to tenant_job;
alter function public.sync_file_text_put(p_file_id bigint, p_units jsonb) owner to tenant_job;
alter function public.sync_file_outside_link(p_id bigint, p_url text) owner to tenant_job;
alter function public.sync_file_pull_outcomes(p_failed jsonb) owner to tenant_job;
alter function public.sync_request_announcement_review(p_after bigint) owner to tenant_job;
alter function public.sync_request_inbox_apply(p_after bigint) owner to tenant_job;
alter function public.workspace_begin(p_request_id bigint, p_tier text, p_provider text, p_model text) owner to tenant_job;
alter function public.workspace_finish(p_request_id bigint, p_state text, p_content text, p_tool_calls jsonb, p_error_code text, p_cost_usd numeric, p_duration_ms integer, p_claude_session_id text, p_model text) owner to tenant_job;
alter function public.workspace_stream(p_request_id bigint, p_seq integer, p_delta text) owner to tenant_job;
alter function public.workspace_turn_context(p_request_id bigint, p_runner text) owner to tenant_job;
alter function public.workspace_planner_feed(p_request_id bigint, p_runner text, p_from date, p_to date) owner to tenant_job;
alter function public.workspace_propose(p_request_id bigint, p_runner text, p_target text, p_row_id text, p_field text, p_value jsonb, p_reason text) owner to tenant_job;
alter function public.workspace_turn_put(p_request_id bigint, p_runner text, p_facts jsonb, p_sources jsonb) owner to tenant_job;
alter function public.workspace_job_finish(p_runner text, p_conversation_id uuid, p_kind text, p_outcome text, p_summary text, p_through timestamp with time zone) owner to tenant_job;
alter function public.workspace_ingest_finish(p_runner text, p_document_id bigint, p_outcome text, p_error_code text) owner to tenant_job;
alter function public.workspace_ingest_put_text(p_runner text, p_document_id bigint, p_units jsonb) owner to tenant_job;
alter function public.inbox_apply_prepare(p_request bigint) owner to tenant_job;
alter function public.inbox_apply_begin_item(p_request bigint, p_item bigint) owner to tenant_job;
alter function public.inbox_apply_archive(p_request bigint, p_item bigint, p_decision jsonb) owner to tenant_job;
alter function public.inbox_apply_close(p_request bigint, p_state text, p_result jsonb) owner to tenant_job;
alter function public.inbox_apply_run_facts(p_request bigint) owner to tenant_job;
alter function public.announcement_review_prepare(p_request bigint) owner to tenant_job;
alter function public.announcement_review_record(p_request bigint, p_announcement bigint, p_decision jsonb) owner to tenant_job;
alter function public.announcement_review_skip(p_request bigint, p_announcement bigint, p_why text) owner to tenant_job;
alter function public.announcement_review_close(p_request bigint, p_state text, p_result jsonb) owner to tenant_job;
alter function public.apply_resolutions() owner to tenant_job;

-- ---------------------------------------------------------------------------------------------
-- 5. the calendar feed reads and writes the acting account's settings row only (it was "the" row)
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.ical_collect()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started  timestamptz := clock_timestamp();
  v_cfg      app_settings%rowtype;
  v_resp     record;
  v_run      bigint;
  v_run_uuid uuid;
  v_status   text;
  v_counts   jsonb := '{}'::jsonb;
  v_error    text;
begin
  select * into v_cfg from app_settings where id and owner_id = private.acting_owner();

  -- Nothing outstanding: the overwhelmingly common case, and it must cost nothing.
  if v_cfg.ical_request_id is null then
    return jsonb_build_object('collected', false, 'reason', 'no request outstanding');
  end if;

  select status_code, content, error_msg, timed_out
    into v_resp
    from net._http_response
   where id = v_cfg.ical_request_id;

  if found and v_resp.status_code between 200 and 299
     and coalesce(v_resp.content, '') <> '' then
    v_run_uuid := gen_random_uuid();
    insert into bb_raw (run_id, kind, bb_course_id, payload)
    values (v_run_uuid, 'ical', null,
            jsonb_build_object('source', 'ical', 'url', v_cfg.ical_url,
                               'fetched_at', now(), 'body', v_resp.content));
    v_status := 'ok';
    v_counts := jsonb_build_object('bytes', length(v_resp.content), 'run_id', v_run_uuid,
                                   'request_id', v_cfg.ical_request_id,
                                   'waited_seconds',
                                   round(extract(epoch from (now() - v_cfg.ical_requested_at))));
    update app_settings set ical_request_id = null, ical_last_status = v_resp.status_code,
                            ical_last_error = null where id and owner_id = private.acting_owner();

  elsif found then
    v_status := 'failed';
    v_error  := left(coalesce(v_resp.error_msg,
                              'HTTP ' || coalesce(v_resp.status_code::text, '?')), 500);
    v_counts := jsonb_build_object('request_id', v_cfg.ical_request_id);
    update app_settings set ical_request_id = null, ical_last_status = v_resp.status_code,
                            ical_last_error = v_error where id and owner_id = private.acting_owner();

  elsif v_cfg.ical_requested_at < now() - interval '30 minutes' then
    -- The response row is not there and is not coming: either the worker never ran or the row
    -- aged out of pg_net.ttl. Half an hour is generous for a 20-second request checked every
    -- two minutes, and abandoning the id is what lets the next poll ask again.
    v_status := 'failed';
    v_error  := 'no pg_net response for request ' || v_cfg.ical_request_id ||
                ' within 30 minutes; abandoned';
    v_counts := jsonb_build_object('request_id', v_cfg.ical_request_id);
    update app_settings set ical_request_id = null, ical_last_error = v_error where id and owner_id = private.acting_owner();

  else
    return jsonb_build_object('collected', false, 'reason', 'still waiting',
                              'request_id', v_cfg.ical_request_id);
  end if;

  insert into sync_runs (status, started_at, finished_at, trigger, source, scope, summary)
  values (case when v_status = 'failed' then 'partial' else 'ok' end, v_started, now(),
          'scheduled', 'ical', 'calendar',
          jsonb_build_object(
            'stages',  jsonb_build_object('ical', v_counts),
            'changes', case when v_status = 'ok'
                            then jsonb_build_array('Calendar feed fetched')
                            else jsonb_build_array('Calendar feed could not be fetched') end,
            'attention_raised', 0,
            'errors', case when v_error is null then '[]'::jsonb
                           else jsonb_build_array(v_error) end))
  returning id into v_run;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (v_run, 'ical', v_status, v_counts, v_started, clock_timestamp(), v_error);

  return jsonb_build_object('collected', v_status = 'ok', 'status', v_status,
                            'sync_run_id', v_run, 'counts', v_counts, 'error', v_error);
end $function$;

CREATE OR REPLACE FUNCTION public.ical_poll()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_started timestamptz := clock_timestamp();
  v_cfg     app_settings%rowtype;
  v_run     bigint;
  v_status  text := 'skipped';
  v_counts  jsonb := '{}'::jsonb;
  v_error   text;
  v_collect jsonb;
  v_new_req bigint;
begin
  select * into v_cfg from app_settings where id and owner_id = private.acting_owner();

  insert into sync_runs (status, started_at, trigger, source, scope)
  values ('running', now(), 'scheduled', 'ical', 'calendar')
  returning id into v_run;

  if coalesce(btrim(v_cfg.ical_url), '') = '' then
    v_status := 'skipped';
    v_counts := jsonb_build_object('reason', 'app_settings.ical_url is blank');
  else
    -- Clear the decks first. The tick collects within two minutes of a body landing, so this
    -- normally finds nothing; it matters when the tick has not been running.
    v_collect := ical_collect();
    v_counts  := jsonb_build_object('collect', v_collect);

    select ical_request_id into v_new_req from app_settings where id and owner_id = private.acting_owner();
    if v_new_req is null then
      v_new_req := net.http_get(url := v_cfg.ical_url, timeout_milliseconds := 20000);
      update app_settings set ical_request_id = v_new_req, ical_requested_at = now() where id and owner_id = private.acting_owner();
      v_counts := v_counts || jsonb_build_object('requested', v_new_req);
      v_status := 'ok';
    else
      -- A request is still in flight. Asking again would orphan the first one.
      v_status := 'skipped';
      v_counts := v_counts || jsonb_build_object('reason', 'a request is still outstanding',
                                                 'request_id', v_new_req);
    end if;
  end if;

  insert into sync_stage_runs (sync_run_id, stage, status, counts, started_at, finished_at, error)
  values (v_run, 'ical', v_status, v_counts, v_started, clock_timestamp(), v_error);

  update sync_runs
     set status      = case when v_status = 'failed' then 'partial' else 'ok' end,
         finished_at = now(),
         summary     = jsonb_build_object(
                         'stages',  jsonb_build_object('ical', v_counts),
                         'changes', case when v_status = 'ok'
                                         then jsonb_build_array('Calendar feed requested')
                                         else jsonb_build_array('Calendar feed not set; nothing polled') end,
                         'attention_raised', 0,
                         'errors', case when v_error is null then '[]'::jsonb
                                        else jsonb_build_array(v_error) end)
   where id = v_run;

  return jsonb_build_object('sync_run_id', v_run, 'status', v_status, 'counts', v_counts,
                            'error', v_error);
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 6. dispatchers: one pass per account over the unchanged body
-- ---------------------------------------------------------------------------------------------
create or replace function private.jsonb_sum_merge(a jsonb, b jsonb) returns jsonb
  language plpgsql immutable set search_path = '' as $$
declare k text; va jsonb; vb jsonb; r jsonb := coalesce(a, '{}'::jsonb);
begin
  if b is null then return r; end if;
  for k, vb in select * from jsonb_each(b) loop
    va := r -> k;
    if va is null then
      r := r || jsonb_build_object(k, vb);
    elsif jsonb_typeof(va) = 'number' and jsonb_typeof(vb) = 'number' then
      r := r || jsonb_build_object(k, (va::text::numeric + vb::text::numeric));
    elsif jsonb_typeof(va) = 'array' and jsonb_typeof(vb) = 'array' then
      r := r || jsonb_build_object(k, va || vb);
    elsif jsonb_typeof(va) = 'boolean' and jsonb_typeof(vb) = 'boolean' then
      r := r || jsonb_build_object(k, (va::text::boolean or vb::text::boolean));
    end if;   -- otherwise the first account's value stands (the operator's: profiles are walked oldest first)
  end loop;
  return r;
end $$;
comment on function private.jsonb_sum_merge(jsonb, jsonb) is
  'Adds two tick results key by key: numbers summed, arrays joined, booleans or-ed, anything else kept from the first (247).';
grant execute on function private.jsonb_sum_merge(jsonb, jsonb) to tenant_job;

alter function public.transform_tick() rename to transform_tick_account;
revoke all on function public.transform_tick_account() from public, anon, authenticated, service_role, db_test_runner;
comment on function public.transform_tick_account() is
  'The transform tick for the acting account (the body transform_tick() had through 245). Called by transform_tick() once per account (247).';
alter function public.transform_tick_account() owner to tenant_job;
-- An owner change hands the old owner's own grant to the new owner, so the dispatcher's is given
-- after it, by the new owner.
set role tenant_job;
grant execute on function public.transform_tick_account() to postgres;
reset role;

create function public.transform_tick() returns jsonb
  language plpgsql security definer set search_path = '' as $$
declare r record; v jsonb := '{}'::jsonb;
  v_prev text := coalesce(current_setting('bb2dash.acting_owner', true), '');   -- the caller's, given back at the end
begin
  for r in select p.id from public.profiles p order by p.created_at, p.id loop
    perform private.act_for(r.id);
    v := private.jsonb_sum_merge(v, public.transform_tick_account());
  end loop;
  perform set_config('bb2dash.acting_owner', v_prev, true);
  return v || jsonb_build_object('accounts', (select count(*) from public.profiles), 'at', now());
end $$;
comment on function public.transform_tick() is
  'pg_cron, every two minutes: transform_tick_account() for each account in turn, results added key by key (247).';
revoke all on function public.transform_tick() from public, anon, authenticated;
grant execute on function public.transform_tick() to service_role, db_test_runner;

alter function public.workspace_job_claim(text, text[]) rename to workspace_job_claim_account;
revoke all on function public.workspace_job_claim_account(text, text[]) from public, anon, authenticated, service_role, workspace_runner;
comment on function public.workspace_job_claim_account(text, text[]) is
  'The rolling-summary and memory job claim for the acting account (the body workspace_job_claim() had through 245). Called by workspace_job_claim() (247).';
alter function public.workspace_job_claim_account(text, text[]) owner to tenant_job;
set role tenant_job;
grant execute on function public.workspace_job_claim_account(text, text[]) to postgres;
reset role;

create function public.workspace_job_claim(p_runner text, p_kinds text[]) returns jsonb
  language plpgsql security definer set search_path = '' as $$
declare r record; v jsonb;
  v_prev text := coalesce(current_setting('bb2dash.acting_owner', true), '');   -- the caller's, given back
begin
  -- The body's first step, for every account: the first call that asks for memory jobs stamps the
  -- time, once (nothing said before it is remembered).
  if 'memory' = any (p_kinds) then
    update public.workspace_profile p set memory_since = now() where p.id = 1 and p.memory_since is null;
  end if;
  -- No job while any account's question is queued or claimed: answers come first (the rule the
  -- body states per account, kept across accounts).
  if exists (select 1 from public.workspace_requests q where q.state in ('queued', 'claimed')) then
    return null;
  end if;
  for r in select p.id from public.profiles p order by p.created_at, p.id loop
    perform private.act_for(r.id);
    v := public.workspace_job_claim_account(p_runner, p_kinds);
    if v is not null then
      perform set_config('bb2dash.acting_owner', v_prev, true);
      return v;   -- the same shape as before; workspace_job_finish acts for the conversation's owner
    end if;
  end loop;
  perform set_config('bb2dash.acting_owner', v_prev, true);
  return null;
end $$;
comment on function public.workspace_job_claim(text, text[]) is
  'Claim one rolling-summary or memory job: workspace_job_claim_account() for each account in turn, the first job found (247).';
revoke all on function public.workspace_job_claim(text, text[]) from public, anon, authenticated;
grant execute on function public.workspace_job_claim(text, text[]) to workspace_runner;

revoke create on schema public from tenant_job;

-- ---------------------------------------------------------------------------------------------
-- 7. guards
-- ---------------------------------------------------------------------------------------------
do $$
declare v text;
begin
  -- the role cannot bypass row security
  if (select rolbypassrls or rolsuper or rolcanlogin from pg_roles where rolname = 'tenant_job') then
    raise exception '247: tenant_job may not log in, be superuser or bypass row security';
  end if;
  if has_schema_privilege('tenant_job', 'public', 'create') then
    raise exception '247: tenant_job kept CREATE on schema public';
  end if;
  -- every owned table has the tenant_job policy, and it tests owner_id
  select string_agg(c.relname, ', ') into v
    from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
     and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'owner_id' and not a.attisdropped)
     and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname
                      and 'tenant_job' = any (p.roles) and p.qual like '%owner_id%acting_owner%'
                      and p.with_check like '%owner_id%acting_owner%');
  if v is not null then raise exception '247: owned tables without the tenant_job policy: %', v; end if;
  -- every function tenant_job owns acts first, or is called only after its caller has
  select string_agg(p.proname, ', ') into v
    from pg_proc p
   where p.proowner = 'tenant_job'::regrole
     and p.prosrc not like '%perform private.act_for%'
     and p.proname not in ('apply_resolutions', 'transform_tick_account', 'workspace_job_claim_account');
  if v is not null then raise exception '247: tenant_job functions that do not act first: %', v; end if;
end $$;
