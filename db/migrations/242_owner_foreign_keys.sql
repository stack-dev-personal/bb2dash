-- bb2dash :: 242_owner_foreign_keys.sql
-- Phase 28 (tenancy foundation). No row may point at another account's row.
--
-- WHY: a foreign key check runs without row security. With `course_id references courses(id)`,
-- user A could insert an assignment_progress, a planner event or a grade link that points at user
-- B's row, and could learn whether one of B's ids exists from the error. Row security on the child
-- does not stop it: the child row is A's own.
--
-- RULE (tenancy contract section 3): a child references its parent by the pair
-- (owner_id, parent_id). The database then refuses any child whose owner differs from its
-- parent's. Every foreign key between two owned tables is rewritten this way, keeping its name and
-- its delete rule; an `on delete set null` names only the parent id column (Postgres 15+), so the
-- child's owner_id is never nulled.
--
-- Parents get `unique (owner_id, <key>)` (`<table>_owner_key`) as the target. Their existing
-- primary keys and unique indexes are NOT changed here: functions name them in ON CONFLICT
-- targets, and the second half of Phase 28 changes both together (tenant-scoped natural keys and
-- the course uuid key). While the single-tenant bridge is on there is one account, so a global key
-- cannot collide between tenants.
--
-- Generated from the catalog after 241 (71 foreign keys, 20 parents), then reviewed; the check at
-- the end fails the migration if any foreign key between two owned tables still lacks owner_id.

-- ---------------------------------------------------------------------------------------------
-- 1. parent keys
-- ---------------------------------------------------------------------------------------------
alter table public.agent_requests add constraint agent_requests_owner_key unique (owner_id, id);
alter table public.announcements add constraint announcements_owner_key unique (owner_id, id);
alter table public.assignments add constraint assignments_owner_key unique (owner_id, id);
alter table public.attention_items add constraint attention_items_owner_key unique (owner_id, id);
alter table public.bb_content add constraint bb_content_owner_key unique (owner_id, id);
alter table public.bb_file_text add constraint bb_file_text_owner_key unique (owner_id, id);
alter table public.bb_files add constraint bb_files_owner_key unique (owner_id, id);
alter table public.courses add constraint courses_owner_key unique (owner_id, id);
alter table public.grade_components add constraint grade_components_owner_key unique (owner_id, id);
alter table public.planner_event_series add constraint planner_event_series_owner_key unique (owner_id, id);
alter table public.readings add constraint readings_owner_key unique (owner_id, id);
alter table public.sessions add constraint sessions_owner_key unique (owner_id, id);
alter table public.sync_runs add constraint sync_runs_owner_key unique (owner_id, id);
alter table public.workspace_conversations add constraint workspace_conversations_owner_key unique (owner_id, id);
alter table public.workspace_document_text add constraint workspace_document_text_owner_key unique (owner_id, id);
alter table public.workspace_documents add constraint workspace_documents_owner_key unique (owner_id, id);
alter table public.workspace_messages add constraint workspace_messages_owner_key unique (owner_id, id);
alter table public.workspace_proposals add constraint workspace_proposals_owner_key unique (owner_id, id);
alter table public.workspace_requests add constraint workspace_requests_owner_key unique (owner_id, id);
alter table public.workspace_routines add constraint workspace_routines_owner_key unique (owner_id, id);

-- ---------------------------------------------------------------------------------------------
-- 2. foreign keys, rewritten as (owner_id, key)
-- ---------------------------------------------------------------------------------------------
alter table public.announcement_review_attempts drop constraint announcement_review_attempts_request_id_fkey,
  add constraint announcement_review_attempts_request_id_fkey foreign key (owner_id, request_id) references public.agent_requests (owner_id, id) on delete cascade;
alter table public.announcement_review_writes drop constraint announcement_review_writes_request_id_fkey,
  add constraint announcement_review_writes_request_id_fkey foreign key (owner_id, request_id) references public.agent_requests (owner_id, id);
alter table public.announcement_reviews drop constraint announcement_reviews_request_id_fkey,
  add constraint announcement_reviews_request_id_fkey foreign key (owner_id, request_id) references public.agent_requests (owner_id, id);
alter table public.inbox_apply_writes drop constraint inbox_apply_writes_request_id_fkey,
  add constraint inbox_apply_writes_request_id_fkey foreign key (owner_id, request_id) references public.agent_requests (owner_id, id);
alter table public.announcement_review_attempts drop constraint announcement_review_attempts_announcement_id_fkey,
  add constraint announcement_review_attempts_announcement_id_fkey foreign key (owner_id, announcement_id) references public.announcements (owner_id, id) on delete cascade;
alter table public.announcement_review_writes drop constraint announcement_review_writes_announcement_id_fkey,
  add constraint announcement_review_writes_announcement_id_fkey foreign key (owner_id, announcement_id) references public.announcements (owner_id, id) on delete cascade;
alter table public.announcement_reviews drop constraint announcement_reviews_announcement_id_fkey,
  add constraint announcement_reviews_announcement_id_fkey foreign key (owner_id, announcement_id) references public.announcements (owner_id, id) on delete cascade;
alter table public.assignment_progress drop constraint assignment_progress_assignment_id_fkey,
  add constraint assignment_progress_assignment_id_fkey foreign key (owner_id, assignment_id) references public.assignments (owner_id, id) on delete cascade;
alter table public.bb_content drop constraint bb_content_assignment_id_fkey,
  add constraint bb_content_assignment_id_fkey foreign key (owner_id, assignment_id) references public.assignments (owner_id, id);
alter table public.bb_files drop constraint bb_files_assignment_id_fkey,
  add constraint bb_files_assignment_id_fkey foreign key (owner_id, assignment_id) references public.assignments (owner_id, id);
alter table public.announcement_review_writes drop constraint announcement_review_writes_attention_item_id_fkey,
  add constraint announcement_review_writes_attention_item_id_fkey foreign key (owner_id, attention_item_id) references public.attention_items (owner_id, id);
alter table public.inbox_apply_holds drop constraint inbox_apply_holds_item_id_fkey,
  add constraint inbox_apply_holds_item_id_fkey foreign key (owner_id, item_id) references public.attention_items (owner_id, id) on delete cascade;
alter table public.inbox_apply_writes drop constraint inbox_apply_writes_item_id_fkey,
  add constraint inbox_apply_writes_item_id_fkey foreign key (owner_id, item_id) references public.attention_items (owner_id, id);
alter table public.bb_content drop constraint bb_content_parent_id_fkey,
  add constraint bb_content_parent_id_fkey foreign key (owner_id, parent_id) references public.bb_content (owner_id, id);
alter table public.bb_text_embeddings drop constraint bb_text_embeddings_text_id_fkey,
  add constraint bb_text_embeddings_text_id_fkey foreign key (owner_id, text_id) references public.bb_file_text (owner_id, id) on delete cascade;
alter table public.bb_file_pull_failures drop constraint bb_file_pull_failures_file_id_fkey,
  add constraint bb_file_pull_failures_file_id_fkey foreign key (owner_id, file_id) references public.bb_files (owner_id, id) on delete cascade;
alter table public.bb_file_text drop constraint bb_file_text_file_id_fkey,
  add constraint bb_file_text_file_id_fkey foreign key (owner_id, file_id) references public.bb_files (owner_id, id) on delete cascade;
alter table public.bb_files drop constraint bb_files_superseded_by_fkey,
  add constraint bb_files_superseded_by_fkey foreign key (owner_id, superseded_by) references public.bb_files (owner_id, id);
alter table public.bb_material_history drop constraint bb_material_history_bb_file_id_fkey,
  add constraint bb_material_history_bb_file_id_fkey foreign key (owner_id, bb_file_id) references public.bb_files (owner_id, id) on delete set null (bb_file_id);
alter table public.announcements drop constraint announcements_course_id_fkey,
  add constraint announcements_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.assignments drop constraint assignments_course_id_fkey,
  add constraint assignments_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.attention_items drop constraint attention_items_course_id_fkey,
  add constraint attention_items_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.bb_attempts drop constraint bb_attempts_course_id_fkey,
  add constraint bb_attempts_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id);
alter table public.bb_content drop constraint bb_content_course_id_fkey,
  add constraint bb_content_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.bb_files drop constraint bb_files_course_id_fkey,
  add constraint bb_files_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id);
alter table public.bb_gradebook drop constraint bb_gradebook_course_id_fkey,
  add constraint bb_gradebook_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id);
alter table public.bb_material_history drop constraint bb_material_history_course_id_fkey,
  add constraint bb_material_history_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.course_maps drop constraint course_maps_course_id_fkey,
  add constraint course_maps_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.course_staff drop constraint course_staff_course_id_fkey,
  add constraint course_staff_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.courses drop constraint courses_parent_course_id_fkey,
  add constraint courses_parent_course_id_fkey foreign key (owner_id, parent_course_id) references public.courses (owner_id, id);
alter table public.grade_column_links drop constraint grade_column_links_course_id_fkey,
  add constraint grade_column_links_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.grade_components drop constraint grade_components_course_id_fkey,
  add constraint grade_components_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.grade_scenarios drop constraint grade_scenarios_course_id_fkey,
  add constraint grade_scenarios_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.grading_schemes drop constraint grading_schemes_course_id_fkey,
  add constraint grading_schemes_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.meetings drop constraint meetings_course_id_fkey,
  add constraint meetings_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.planner_events drop constraint planner_events_course_id_fkey,
  add constraint planner_events_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id);
alter table public.readings drop constraint readings_course_id_fkey,
  add constraint readings_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.sessions drop constraint sessions_course_id_fkey,
  add constraint sessions_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete cascade;
alter table public.sync_stage_runs drop constraint sync_stage_runs_course_id_fkey,
  add constraint sync_stage_runs_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id);
alter table public.workspace_documents drop constraint workspace_documents_course_id_fkey,
  add constraint workspace_documents_course_id_fkey foreign key (owner_id, course_id) references public.courses (owner_id, id) on delete set null (course_id);
alter table public.assignments drop constraint assignments_component_id_fkey,
  add constraint assignments_component_id_fkey foreign key (owner_id, component_id) references public.grade_components (owner_id, id);
alter table public.grade_column_links drop constraint grade_column_links_component_id_fkey,
  add constraint grade_column_links_component_id_fkey foreign key (owner_id, component_id) references public.grade_components (owner_id, id) on delete cascade;
alter table public.grade_components drop constraint grade_components_parent_id_fkey,
  add constraint grade_components_parent_id_fkey foreign key (owner_id, parent_id) references public.grade_components (owner_id, id);
alter table public.planner_events drop constraint planner_events_series_id_fkey,
  add constraint planner_events_series_id_fkey foreign key (owner_id, series_id) references public.planner_event_series (owner_id, id) on delete set null (series_id);
alter table public.bb_files drop constraint bb_files_reading_id_fkey,
  add constraint bb_files_reading_id_fkey foreign key (owner_id, reading_id) references public.readings (owner_id, id);
alter table public.reading_progress drop constraint reading_progress_reading_id_fkey,
  add constraint reading_progress_reading_id_fkey foreign key (owner_id, reading_id) references public.readings (owner_id, id) on delete cascade;
alter table public.bb_files drop constraint bb_files_session_id_fkey,
  add constraint bb_files_session_id_fkey foreign key (owner_id, session_id) references public.sessions (owner_id, id);
alter table public.agent_requests drop constraint agent_requests_sync_run_id_fkey,
  add constraint agent_requests_sync_run_id_fkey foreign key (owner_id, sync_run_id) references public.sync_runs (owner_id, id);
alter table public.attention_items drop constraint attention_items_raised_by_fkey,
  add constraint attention_items_raised_by_fkey foreign key (owner_id, raised_by) references public.sync_runs (owner_id, id);
alter table public.bb_attempts drop constraint bb_attempts_sync_run_id_fkey,
  add constraint bb_attempts_sync_run_id_fkey foreign key (owner_id, sync_run_id) references public.sync_runs (owner_id, id);
alter table public.bb_gradebook drop constraint bb_gradebook_sync_run_id_fkey,
  add constraint bb_gradebook_sync_run_id_fkey foreign key (owner_id, sync_run_id) references public.sync_runs (owner_id, id);
alter table public.sync_stage_runs drop constraint sync_stage_runs_sync_run_id_fkey,
  add constraint sync_stage_runs_sync_run_id_fkey foreign key (owner_id, sync_run_id) references public.sync_runs (owner_id, id) on delete cascade;
alter table public.workspace_conversation_state drop constraint workspace_conversation_state_conversation_id_fkey,
  add constraint workspace_conversation_state_conversation_id_fkey foreign key (owner_id, conversation_id) references public.workspace_conversations (owner_id, id) on delete cascade;
alter table public.workspace_documents drop constraint workspace_documents_conversation_id_fkey,
  add constraint workspace_documents_conversation_id_fkey foreign key (owner_id, conversation_id) references public.workspace_conversations (owner_id, id) on delete cascade;
alter table public.workspace_messages drop constraint workspace_messages_conversation_id_fkey,
  add constraint workspace_messages_conversation_id_fkey foreign key (owner_id, conversation_id) references public.workspace_conversations (owner_id, id) on delete cascade;
alter table public.workspace_proposals drop constraint workspace_proposals_conversation_id_fkey,
  add constraint workspace_proposals_conversation_id_fkey foreign key (owner_id, conversation_id) references public.workspace_conversations (owner_id, id);
alter table public.workspace_requests drop constraint workspace_requests_conversation_id_fkey,
  add constraint workspace_requests_conversation_id_fkey foreign key (owner_id, conversation_id) references public.workspace_conversations (owner_id, id) on delete cascade;
alter table public.workspace_text_embeddings drop constraint workspace_text_embeddings_text_id_fkey,
  add constraint workspace_text_embeddings_text_id_fkey foreign key (owner_id, text_id) references public.workspace_document_text (owner_id, id) on delete cascade;
alter table public.workspace_document_text drop constraint workspace_document_text_document_id_fkey,
  add constraint workspace_document_text_document_id_fkey foreign key (owner_id, document_id) references public.workspace_documents (owner_id, id) on delete cascade;
alter table public.workspace_request_attachments drop constraint workspace_request_attachments_document_id_fkey,
  add constraint workspace_request_attachments_document_id_fkey foreign key (owner_id, document_id) references public.workspace_documents (owner_id, id) on delete set null (document_id);
alter table public.workspace_sources drop constraint workspace_sources_document_id_fkey,
  add constraint workspace_sources_document_id_fkey foreign key (owner_id, document_id) references public.workspace_documents (owner_id, id) on delete set null (document_id);
alter table public.workspace_messages drop constraint workspace_messages_parent_message_id_fkey,
  add constraint workspace_messages_parent_message_id_fkey foreign key (owner_id, parent_message_id) references public.workspace_messages (owner_id, id) on delete set null (parent_message_id);
alter table public.workspace_requests drop constraint workspace_requests_user_message_id_fkey,
  add constraint workspace_requests_user_message_id_fkey foreign key (owner_id, user_message_id) references public.workspace_messages (owner_id, id) on delete cascade;
alter table public.attention_items drop constraint attention_items_workspace_proposal_id_fkey,
  add constraint attention_items_workspace_proposal_id_fkey foreign key (owner_id, workspace_proposal_id) references public.workspace_proposals (owner_id, id);
alter table public.workspace_messages drop constraint workspace_messages_request_id_fkey,
  add constraint workspace_messages_request_id_fkey foreign key (owner_id, request_id) references public.workspace_requests (owner_id, id) on delete set null (request_id);
alter table public.workspace_proposals drop constraint workspace_proposals_request_id_fkey,
  add constraint workspace_proposals_request_id_fkey foreign key (owner_id, request_id) references public.workspace_requests (owner_id, id);
alter table public.workspace_request_attachments drop constraint workspace_request_attachments_request_id_fkey,
  add constraint workspace_request_attachments_request_id_fkey foreign key (owner_id, request_id) references public.workspace_requests (owner_id, id) on delete cascade;
alter table public.workspace_request_options drop constraint workspace_request_options_request_id_fkey,
  add constraint workspace_request_options_request_id_fkey foreign key (owner_id, request_id) references public.workspace_requests (owner_id, id) on delete cascade;
alter table public.workspace_sources drop constraint workspace_sources_request_id_fkey,
  add constraint workspace_sources_request_id_fkey foreign key (owner_id, request_id) references public.workspace_requests (owner_id, id) on delete cascade;
alter table public.workspace_turns drop constraint workspace_turns_request_id_fkey,
  add constraint workspace_turns_request_id_fkey foreign key (owner_id, request_id) references public.workspace_requests (owner_id, id) on delete cascade;
alter table public.workspace_request_options drop constraint workspace_request_options_routine_id_fkey,
  add constraint workspace_request_options_routine_id_fkey foreign key (owner_id, routine_id) references public.workspace_routines (owner_id, id);

-- ---------------------------------------------------------------------------------------------
-- 3. check
-- ---------------------------------------------------------------------------------------------
do $$
declare v_bad text;
begin
  select string_agg(k.conrelid::regclass || '.' || k.conname, ', ') into v_bad
    from pg_constraint k
   where k.contype = 'f' and k.connamespace = 'public'::regnamespace
     and exists (select 1 from pg_attribute a where a.attrelid = k.confrelid and a.attname = 'owner_id')
     and exists (select 1 from pg_attribute a where a.attrelid = k.conrelid and a.attname = 'owner_id')
     and not exists (select 1 from pg_attribute a
                      where a.attrelid = k.conrelid and a.attnum = k.conkey[1] and a.attname = 'owner_id');
  if v_bad is not null then
    raise exception 'FAIL 242: foreign keys between owned tables without owner_id: %', v_bad;
  end if;
end $$;
