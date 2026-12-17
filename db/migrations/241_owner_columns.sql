-- bb2dash :: 241_owner_columns.sql
-- Phase 28 (tenancy foundation). Every table that holds one user's data gets
--
--     owner_id uuid not null default private.acting_owner()
--              references auth.users(id) on delete cascade
--
-- back-filled to app_owner() (Stack, the only account), and an index on owner_id.
--
-- HOW: for each table, `add column ... not null default '<Stack's uid>'` is a catalog-only change
-- in Postgres 11+ (no table rewrite, every existing row reads the constant), then the default is
-- switched to private.acting_owner() (240) for new rows. So the back-fill needs no UPDATE and no
-- lock longer than the ALTER itself, which matters on bb_text_embeddings.
--
-- WHICH TABLES: every table in public except
--   terms                          the school calendar, shared by every account (244 adds per-owner
--                                  term state and narrows the policies);
--   profiles, invite_codes, invite_redemptions, tenancy_settings   240's own;
--   workspace_runner_heartbeat, workspace_runner_beats, workspace_ingest_heartbeat
--                                  service health of the runners, not anyone's data (243).
-- The DO block at the end fails the migration if any other public table lacks owner_id, so a table
-- added between drafting and applying cannot slip through.
--
-- `on delete cascade`: deleting an account deletes every row it owns. That is the "delete my data"
-- path, and it is why owner_id references auth.users and not profiles (profiles also cascades).

do $$
declare
  v_owner  uuid := public.app_owner();
  t        text;
  v_tables text[] := array[
    'agent_requests', 'announcement_review_attempts', 'announcement_review_writes',
    'announcement_reviews', 'announcements', 'app_settings', 'assignment_progress', 'assignments',
    'attention_items', 'bb_attempts', 'bb_content', 'bb_file_pull_failures', 'bb_file_text',
    'bb_files', 'bb_gradebook', 'bb_material_history', 'bb_raw', 'bb_text_embeddings',
    'calendar_events', 'calendar_push_runs', 'course_maps', 'course_staff', 'courses', 'effort_base',
    'grade_column_links', 'grade_components', 'grade_scenarios', 'grading_schemes',
    'inbox_apply_holds', 'inbox_apply_writes', 'meetings', 'planner_event_series', 'planner_events',
    'reading_progress', 'readings', 'sessions', 'sync_runs', 'sync_stage_runs',
    'workspace_conversation_state', 'workspace_conversations', 'workspace_document_text',
    'workspace_documents', 'workspace_messages', 'workspace_profile', 'workspace_proposals',
    'workspace_request_attachments', 'workspace_request_options', 'workspace_requests',
    'workspace_routines', 'workspace_sources', 'workspace_text_embeddings', 'workspace_turns'];
begin
  if v_owner is null then
    raise exception 'FAIL 241: app_owner() is null; refusing to back-fill owner_id';
  end if;

  foreach t in array v_tables loop
    if not exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = t and column_name = 'owner_id') then
      execute format('alter table public.%I add column owner_id uuid not null default %L', t, v_owner);
    end if;
    execute format('alter table public.%I alter column owner_id set default private.acting_owner()', t);
    if not exists (select 1 from pg_constraint
                    where conrelid = format('public.%I', t)::regclass and conname = t || '_owner_fk') then
      execute format('alter table public.%I add constraint %I foreign key (owner_id) '
                     'references auth.users(id) on delete cascade', t, t || '_owner_fk');
    end if;
    execute format('create index if not exists %I on public.%I (owner_id)', t || '_owner_idx', t);
    execute format('comment on column public.%I.owner_id is %L', t,
                   'The account that owns this row (241). Row security: owner_id = auth.uid(). '
                   'Default private.acting_owner().');
  end loop;
end $$;

-- Every public table is either owned or on the reviewed exception list.
do $$
declare v_missing text;
begin
  select string_agg(c.relname, ', ' order by c.relname) into v_missing
    from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
     and c.relname not in ('terms', 'profiles', 'invite_codes', 'invite_redemptions',
                           'tenancy_settings', 'workspace_runner_heartbeat',
                           'workspace_runner_beats', 'workspace_ingest_heartbeat')
     and not exists (select 1 from pg_attribute a
                      where a.attrelid = c.oid and a.attname = 'owner_id' and not a.attisdropped);
  if v_missing is not null then
    raise exception 'FAIL 241: public tables with no owner_id: %', v_missing;
  end if;
  if exists (select 1 from pg_attribute a join pg_class c on c.oid = a.attrelid
              where c.relnamespace = 'public'::regnamespace and a.attname = 'owner_id'
                and c.relkind in ('r', 'p') and not a.attnotnull) then
    raise exception 'FAIL 241: an owner_id column is nullable';
  end if;
end $$;
