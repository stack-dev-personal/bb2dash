-- bb2dash :: 246_tenant_keys.sql
-- Phase 28, second half (tenancy). Every natural key is unique per account, not across accounts.
--
-- WHY: 242 made every foreign key (owner_id, key), but primary keys and unique indexes were still
-- global: two students in the same Blackboard course share its shell id (`_123_1`), the same file
-- URLs and item ids; both would have `IST.445`. With one account that cannot collide (the
-- single-tenant bridge, 240). With a second, the second student's sync would fail on, or worse
-- `do nothing` past, the first student's rows. So every key that is a name from the outside world
-- (a course code, a Blackboard id, a file URL, a hash, a Google event id) or a singleton gets
-- owner_id in front, and every ON CONFLICT that names one of them follows.
--
-- COURSE KEY (decision 2026-12-10, flagged to Stack): courses keep their text id (`IST.445`,
-- `IST.445.SPRING27` for a retake, Phase 27's provision_course naming) as the key within an account;
-- the primary key is (owner_id, id). A uuid surrogate (intake Q4 option a) would retype course_id in
-- 20 tables, 55 functions, 26 views and the web app for the same isolation.
--
-- NOT CHANGED: keys made of generated ids (bigint identity, uuid) or of a run id (bb_raw,
-- bb_attempts, bb_gradebook, bb_material_history: a run belongs to one account, 244), which cannot
-- collide between accounts.
--
-- ALSO: private.seed_account_defaults(uuid) gives a new account the rows a single-tenant install got
-- from migrations (app_settings, workspace_profile, effort_base, workspace_routines), from a trigger on
-- profiles. effort_base and the routines are copied from the operator's rows: product templates,
-- no personal data.

-- ---------------------------------------------------------------------------------------------
-- 1. primary keys (owner_id, key)
-- ---------------------------------------------------------------------------------------------
-- 1a. drop the foreign keys that name the three re-keyed parents (re-added unchanged in 1c)
alter table public.assignment_progress drop constraint assignment_progress_assignment_id_fkey;
alter table public.bb_content drop constraint bb_content_assignment_id_fkey;
alter table public.bb_files drop constraint bb_files_assignment_id_fkey;
alter table public.announcements drop constraint announcements_course_id_fkey;
alter table public.assignments drop constraint assignments_course_id_fkey;
alter table public.attention_items drop constraint attention_items_course_id_fkey;
alter table public.bb_attempts drop constraint bb_attempts_course_id_fkey;
alter table public.bb_content drop constraint bb_content_course_id_fkey;
alter table public.bb_files drop constraint bb_files_course_id_fkey;
alter table public.bb_gradebook drop constraint bb_gradebook_course_id_fkey;
alter table public.bb_material_history drop constraint bb_material_history_course_id_fkey;
alter table public.course_maps drop constraint course_maps_course_id_fkey;
alter table public.course_staff drop constraint course_staff_course_id_fkey;
alter table public.courses drop constraint courses_parent_course_id_fkey;
alter table public.grade_column_links drop constraint grade_column_links_course_id_fkey;
alter table public.grade_components drop constraint grade_components_course_id_fkey;
alter table public.grade_scenarios drop constraint grade_scenarios_course_id_fkey;
alter table public.grading_schemes drop constraint grading_schemes_course_id_fkey;
alter table public.meetings drop constraint meetings_course_id_fkey;
alter table public.planner_events drop constraint planner_events_course_id_fkey;
alter table public.readings drop constraint readings_course_id_fkey;
alter table public.sessions drop constraint sessions_course_id_fkey;
alter table public.sync_stage_runs drop constraint sync_stage_runs_course_id_fkey;
alter table public.workspace_documents drop constraint workspace_documents_course_id_fkey;
alter table public.workspace_request_options drop constraint workspace_request_options_routine_id_fkey;

-- 1b. courses, assignments and workspace_routines: (owner_id, id) was 242's unique target; it
-- becomes the primary key. The others had no owner-scoped key yet.
alter table public.courses drop constraint courses_owner_key, drop constraint courses_pkey,
  add constraint courses_pkey primary key (owner_id, id);
alter table public.assignments drop constraint assignments_owner_key, drop constraint assignments_pkey,
  add constraint assignments_pkey primary key (owner_id, id);
alter table public.workspace_routines drop constraint workspace_routines_owner_key,
  drop constraint workspace_routines_pkey, add constraint workspace_routines_pkey primary key (owner_id, id);
alter table public.assignment_progress drop constraint assignment_progress_pkey,
  add constraint assignment_progress_pkey primary key (owner_id, assignment_id);
alter table public.calendar_events drop constraint calendar_events_pkey,
  add constraint calendar_events_pkey primary key (owner_id, source, ref_id);
alter table public.effort_base drop constraint effort_base_pkey,
  add constraint effort_base_pkey primary key (owner_id, type);
alter table public.grade_column_links drop constraint grade_column_links_pkey,
  add constraint grade_column_links_pkey primary key (owner_id, course_id, column_id);
alter table public.grade_scenarios drop constraint grade_scenarios_pkey,
  add constraint grade_scenarios_pkey primary key (owner_id, course_id);
alter table public.grading_schemes drop constraint grading_schemes_pkey,
  add constraint grading_schemes_pkey primary key (owner_id, course_id);
alter table public.app_settings drop constraint app_settings_pkey,
  add constraint app_settings_pkey primary key (owner_id, id);
alter table public.workspace_profile drop constraint workspace_profile_pkey,
  add constraint workspace_profile_pkey primary key (owner_id, id);

-- 1c. the same foreign keys, unchanged, now on the new primary keys
alter table public.assignment_progress add constraint assignment_progress_assignment_id_fkey FOREIGN KEY (owner_id, assignment_id) REFERENCES assignments(owner_id, id) ON DELETE CASCADE;
alter table public.bb_content add constraint bb_content_assignment_id_fkey FOREIGN KEY (owner_id, assignment_id) REFERENCES assignments(owner_id, id);
alter table public.bb_files add constraint bb_files_assignment_id_fkey FOREIGN KEY (owner_id, assignment_id) REFERENCES assignments(owner_id, id);
alter table public.announcements add constraint announcements_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.assignments add constraint assignments_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.attention_items add constraint attention_items_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.bb_attempts add constraint bb_attempts_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id);
alter table public.bb_content add constraint bb_content_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.bb_files add constraint bb_files_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id);
alter table public.bb_gradebook add constraint bb_gradebook_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id);
alter table public.bb_material_history add constraint bb_material_history_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.course_maps add constraint course_maps_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.course_staff add constraint course_staff_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.courses add constraint courses_parent_course_id_fkey FOREIGN KEY (owner_id, parent_course_id) REFERENCES courses(owner_id, id);
alter table public.grade_column_links add constraint grade_column_links_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.grade_components add constraint grade_components_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.grade_scenarios add constraint grade_scenarios_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.grading_schemes add constraint grading_schemes_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.meetings add constraint meetings_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.planner_events add constraint planner_events_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id);
alter table public.readings add constraint readings_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.sessions add constraint sessions_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE CASCADE;
alter table public.sync_stage_runs add constraint sync_stage_runs_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id);
alter table public.workspace_documents add constraint workspace_documents_course_id_fkey FOREIGN KEY (owner_id, course_id) REFERENCES courses(owner_id, id) ON DELETE SET NULL (course_id);
alter table public.workspace_request_options add constraint workspace_request_options_routine_id_fkey FOREIGN KEY (owner_id, routine_id) REFERENCES workspace_routines(owner_id, id);

-- ---------------------------------------------------------------------------------------------
-- 2. unique constraints and indexes (owner_id, ...)
-- ---------------------------------------------------------------------------------------------
alter table public.courses drop constraint courses_bb_course_id_key,
  add constraint courses_bb_course_id_key unique (owner_id, bb_course_id);
alter table public.courses drop constraint courses_bb_id_key,
  add constraint courses_bb_id_key unique (owner_id, bb_id);
alter table public.announcements drop constraint announcements_course_id_bb_item_id_key,
  add constraint announcements_course_id_bb_item_id_key unique (owner_id, course_id, bb_item_id);
alter table public.bb_content drop constraint bb_content_course_item_key,
  add constraint bb_content_course_item_key unique (owner_id, course_id, bb_item_id);
alter table public.bb_files drop constraint bb_files_bb_course_id_source_url_key,
  add constraint bb_files_bb_course_id_source_url_key unique (owner_id, bb_course_id, source_url);
alter table public.calendar_events drop constraint calendar_events_event_id_key,
  add constraint calendar_events_event_id_key unique (owner_id, event_id);
alter table public.course_maps drop constraint course_maps_course_id_version_key,
  add constraint course_maps_course_id_version_key unique (owner_id, course_id, version);
alter table public.grade_components drop constraint grade_components_course_id_code_key,
  add constraint grade_components_course_id_code_key unique (owner_id, course_id, code);
alter table public.sessions drop constraint sessions_course_id_session_date_topic_key,
  add constraint sessions_course_id_session_date_topic_key unique (owner_id, course_id, session_date, topic);

drop index public.agent_requests_one_open_announcement_review;
create unique index agent_requests_one_open_announcement_review on public.agent_requests (owner_id, kind)
  where kind = 'announcement_review' and state = any (array['queued', 'claimed']);
drop index public.agent_requests_one_open_inbox_feedback;
create unique index agent_requests_one_open_inbox_feedback on public.agent_requests (owner_id, kind)
  where kind = 'inbox_feedback' and state = any (array['queued', 'claimed']);
drop index public.attention_items_open_dedupe_idx;
create unique index attention_items_open_dedupe_idx on public.attention_items
  (owner_id, kind, coalesce(course_id, ''), coalesce(ref, ''), coalesce(field, ''))
  where state = 'open';
drop index public.workspace_documents_upload_sha256_key;
create unique index workspace_documents_upload_sha256_key on public.workspace_documents (owner_id, sha256)
  where kind = 'upload';

-- ---------------------------------------------------------------------------------------------
-- 3. the ON CONFLICT targets that name those keys. Bodies are the live ones (pg_get_functiondef
-- after 245, with Phase 27's 230), changed only in the conflict target; the inserted rows take
-- owner_id from its default, so the target matches the row's own account.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.raise_attention(p_sync_run_id bigint, p_kind text, p_course_id text, p_entity text, p_ref text, p_field text, p_from jsonb, p_to jsonb, p_question text, p_suggested jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_new boolean;
begin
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

CREATE OR REPLACE FUNCTION public.stage_content(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_uid             uuid := auth.uid();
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
  if auth.uid() is null or auth.uid() is distinct from public.app_owner() then
    raise exception 'workspace_upload_register: only the owner may register an upload'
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

  v_key := 'u/' || p_sha256;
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
-- ---------------------------------------------------------------------------------------------
-- 4. a new account's default rows
-- ---------------------------------------------------------------------------------------------
create or replace function private.seed_account_defaults(p_owner uuid)
  returns void
  language plpgsql security definer set search_path = '' as $$
declare
  v_template uuid;
begin
  if p_owner is null then
    raise exception 'seed_account_defaults: no account' using errcode = '22004';
  end if;
  insert into public.app_settings (owner_id) values (p_owner) on conflict do nothing;
  insert into public.workspace_profile (id, owner_id) values (1, p_owner) on conflict do nothing;
  select p.id into v_template from public.profiles p
   where p.is_operator and p.id <> p_owner order by p.created_at limit 1;
  if v_template is not null then
    insert into public.effort_base (type, base, in_workload, category, glyph, owner_id)
    select e.type, e.base, e.in_workload, e.category, e.glyph, p_owner
      from public.effort_base e where e.owner_id = v_template
    on conflict do nothing;
    insert into public.workspace_routines (id, grp, title, description, needs, sort, enabled, instructions, owner_id)
    select r.id, r.grp, r.title, r.description, r.needs, r.sort, r.enabled, r.instructions, p_owner
      from public.workspace_routines r where r.owner_id = v_template
    on conflict do nothing;
  end if;
end $$;
comment on function private.seed_account_defaults(uuid) is
  'A new account''s settings row, Workspace profile, effort weights and routines (the last two copied from the operator''s rows: templates). Called from the profiles insert trigger (246).';
revoke all on function private.seed_account_defaults(uuid) from public, anon, authenticated, service_role;

create or replace function private.on_profile_created()
  returns trigger
  language plpgsql security definer set search_path = '' as $$
begin
  perform private.seed_account_defaults(new.id);
  return new;
end $$;
revoke all on function private.on_profile_created() from public, anon, authenticated, service_role;
create trigger profiles_seed_defaults after insert on public.profiles
  for each row execute function private.on_profile_created();

-- ---------------------------------------------------------------------------------------------
-- 5. guard: no unique key on an owned table is global, unless it is made of generated or run ids
-- ---------------------------------------------------------------------------------------------
do $$
declare
  v_bad text;
begin
  select string_agg(ic.relname, ', ' order by ic.relname) into v_bad
    from pg_index i
    join pg_class ic on ic.oid = i.indexrelid
   where i.indisunique
     and exists (select 1 from pg_attribute a where a.attrelid = i.indrelid and a.attname = 'owner_id')
     and i.indrelid::regclass::text not like 'pg_temp%'
     and i.indrelid in (select c.oid from pg_class c where c.relnamespace = 'public'::regnamespace)
     and not exists (select 1 from pg_attribute a where a.attrelid = i.indrelid
                      and a.attnum = any (i.indkey) and a.attname = 'owner_id')
     and ic.relname not in (
       -- generated ids
       'agent_requests_pkey', 'announcement_review_attempts_pkey', 'announcement_review_writes_pkey',
       'announcement_reviews_pkey', 'announcements_pkey', 'attention_items_pkey',
       'attention_items_workspace_proposal_idx', 'bb_attempts_pkey', 'bb_content_pkey',
       'bb_file_pull_failures_pkey', 'bb_file_text_file_id_unit_kind_unit_no_key', 'bb_file_text_pkey',
       'bb_files_pkey', 'bb_gradebook_pkey', 'bb_material_history_pkey', 'bb_raw_pkey',
       'bb_text_embeddings_pkey', 'bb_text_embeddings_text_id_model_part_no_key', 'calendar_push_runs_pkey',
       'course_maps_pkey', 'course_staff_pkey', 'grade_components_pkey', 'inbox_apply_holds_pkey',
       'inbox_apply_writes_pkey', 'meetings_pkey', 'planner_event_series_pkey', 'planner_events_pkey',
       'reading_progress_pkey', 'readings_pkey', 'sessions_pkey', 'sync_runs_pkey', 'sync_stage_runs_pkey',
       'workspace_conversation_state_pkey', 'workspace_conversations_pkey', 'workspace_document_text_key',
       'workspace_document_text_pkey', 'workspace_documents_memory_conversation_key',
       'workspace_documents_pkey', 'workspace_messages_pkey', 'workspace_proposals_one_per_field',
       'workspace_proposals_pkey', 'workspace_request_attachments_pkey', 'workspace_request_options_pkey',
       'workspace_requests_one_open', 'workspace_requests_pkey', 'workspace_sources_pkey',
       'workspace_text_embeddings_key', 'workspace_text_embeddings_pkey', 'workspace_turns_pkey',
       -- run ids (one run, one account: 244)
       'bb_attempts_run_id_course_id_attempt_id_key', 'bb_gradebook_run_id_course_id_column_id_key',
       'bb_material_history_key', 'bb_raw_run_kind_shell_uidx');
  if v_bad is not null then
    raise exception '246: unique keys still global on owned tables: %', v_bad;
  end if;
end $$;
