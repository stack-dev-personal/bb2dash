-- bb2dash :: 243_owner_policies.sql
-- Phase 28 (tenancy foundation). Row security keyed to the signed-in user.
--
-- Before: every policy for `authenticated` was `(select auth.uid()) = (select app_owner())` (020,
-- 076, and every later table): one account could see everything, any other account nothing.
-- After: the same policies, same names, same commands, with that predicate replaced by
--
--     owner_id = (select auth.uid())
--
-- and every other condition a policy carried kept as it was (e.g. workspace_requests_owner_cancel's
-- state checks, workspace_messages_owner_insert's role = 'user'). `(select auth.uid())` is the
-- initplan form (076): computed once per statement. No policy calls app_owner() after this file.
--
-- inbox_apply_runner's policies (181, 185, 187, 107) were `using (true)`: the role is one worker for
-- one owner. They become `owner_id = (select private.acting_owner())`: the worker sees and writes
-- only the rows of the owner it is acting for (240: the job's bb2dash.acting_owner setting, or
-- Stack while the single-tenant bridge is on). Their other conditions are kept.
--
-- Not owned, handled here by hand:
--   terms              a shared school calendar: every signed-in user reads it; only an operator
--                      account (profiles.is_operator) writes it. Per-owner term state is 244.
--   workspace_runner_heartbeat, workspace_ingest_heartbeat, workspace_runner_beats
--                      runner names and poll times, nothing about any user: readable by every
--                      account (a uid with a profile), so each Workspace page can say whether the
--                      runners are up. A uid with no account still reads nothing (143, 202).
--
-- Generated from the catalog after 242 by rewriting each policy's expression text, then reviewed.
-- The check at the end fails the migration if any policy in public or storage still calls
-- app_owner(), or any owned table has an `authenticated` policy that does not test owner_id.

alter policy agent_requests_owner_all on public.agent_requests
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy announcement_review_writes_owner_read on public.announcement_review_writes
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy announcement_reviews_owner_read on public.announcement_reviews
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy announcements_inbox_apply_read on public.announcements
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy announcements_owner_all on public.announcements
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy app_settings_inbox_apply_read on public.app_settings
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy app_settings_inbox_apply_update on public.app_settings
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner))
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy app_settings_owner_all on public.app_settings
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy assignment_progress_inbox_apply_insert on public.assignment_progress
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy assignment_progress_inbox_apply_read on public.assignment_progress
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy assignment_progress_inbox_apply_update on public.assignment_progress
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner))
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy assignment_progress_owner_all on public.assignment_progress
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy assignments_inbox_apply_insert on public.assignments
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy assignments_inbox_apply_read on public.assignments
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy assignments_inbox_apply_update on public.assignments
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner))
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy assignments_owner_all on public.assignments
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy attention_items_inbox_apply_read on public.attention_items
  using ((owner_id = ( SELECT private.acting_owner() AS acting_owner)) AND (kind <> 'assistant_proposal'::text));
alter policy attention_items_owner_all on public.attention_items
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_attempts_owner_all on public.bb_attempts
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_content_owner_all on public.bb_content
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_file_pull_failures_owner_read on public.bb_file_pull_failures
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_file_text_owner_all on public.bb_file_text
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_files_inbox_apply_read on public.bb_files
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy bb_files_owner_all on public.bb_files
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_gradebook_inbox_apply_read on public.bb_gradebook
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy bb_gradebook_owner_all on public.bb_gradebook
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_material_history_owner_read on public.bb_material_history
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_raw_owner_all on public.bb_raw
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy bb_text_embeddings_owner_all on public.bb_text_embeddings
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy calendar_events_owner_read on public.calendar_events
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy calendar_push_runs_owner_read on public.calendar_push_runs
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy course_maps_owner_all on public.course_maps
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy course_staff_inbox_apply_insert on public.course_staff
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy course_staff_inbox_apply_read on public.course_staff
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy course_staff_inbox_apply_update on public.course_staff
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner))
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy course_staff_owner_all on public.course_staff
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy courses_inbox_apply_read on public.courses
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy courses_inbox_apply_update on public.courses
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner))
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy courses_owner_all on public.courses
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy effort_base_owner_all on public.effort_base
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy grade_column_links_owner_all on public.grade_column_links
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy grade_components_inbox_apply_read on public.grade_components
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy grade_components_owner_all on public.grade_components
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy grade_scenarios_owner_all on public.grade_scenarios
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy grading_schemes_owner_all on public.grading_schemes
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy inbox_apply_writes_owner_read on public.inbox_apply_writes
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy inbox_apply_writes_runner_insert on public.inbox_apply_writes
  with check (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy meetings_owner_all on public.meetings
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_event_series_owner_delete on public.planner_event_series
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_event_series_owner_insert on public.planner_event_series
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_event_series_owner_select on public.planner_event_series
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_event_series_owner_update on public.planner_event_series
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_events_owner_delete on public.planner_events
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_events_owner_insert on public.planner_events
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_events_owner_select on public.planner_events
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy planner_events_owner_update on public.planner_events
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy reading_progress_owner_all on public.reading_progress
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy readings_owner_all on public.readings
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy sessions_inbox_apply_read on public.sessions
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy sessions_owner_all on public.sessions
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy sync_runs_inbox_apply_read on public.sync_runs
  using (owner_id = ( SELECT private.acting_owner() AS acting_owner));
alter policy sync_runs_owner_all on public.sync_runs
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy sync_stage_runs_owner_all on public.sync_stage_runs
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_conversation_state_owner_select on public.workspace_conversation_state
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_conversations_owner_insert on public.workspace_conversations
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_conversations_owner_select on public.workspace_conversations
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_conversations_owner_update on public.workspace_conversations
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_document_text_owner_select on public.workspace_document_text
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_documents_owner_select on public.workspace_documents
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_documents_owner_update on public.workspace_documents
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_messages_owner_insert on public.workspace_messages
  with check ((owner_id = ( SELECT auth.uid() AS uid)) AND (role = 'user'::text) AND finished);
alter policy workspace_messages_owner_select on public.workspace_messages
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_profile_owner_select on public.workspace_profile
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_profile_owner_update on public.workspace_profile
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_proposals_owner_select on public.workspace_proposals
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_proposals_owner_update on public.workspace_proposals
  using (owner_id = ( SELECT auth.uid() AS uid))
  with check (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_request_attachments_owner_select on public.workspace_request_attachments
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_request_options_owner_select on public.workspace_request_options
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_requests_owner_cancel on public.workspace_requests
  using ((owner_id = ( SELECT auth.uid() AS uid)) AND (state = ANY (ARRAY['queued'::text, 'claimed'::text])))
  with check ((owner_id = ( SELECT auth.uid() AS uid)) AND (state = 'cancelled'::text) AND (error_code = 'cancelled'::text));
alter policy workspace_requests_owner_insert on public.workspace_requests
  with check ((owner_id = ( SELECT auth.uid() AS uid)) AND (state = 'queued'::text) AND (EXISTS ( SELECT 1
   FROM workspace_messages m
  WHERE ((m.id = workspace_requests.user_message_id) AND (m.conversation_id = workspace_requests.conversation_id) AND (m.role = 'user'::text)))));
alter policy workspace_requests_owner_select on public.workspace_requests
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_routines_owner_select on public.workspace_routines
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_sources_owner_select on public.workspace_sources
  using (owner_id = ( SELECT auth.uid() AS uid));
alter policy workspace_turns_owner_select on public.workspace_turns
  using (owner_id = ( SELECT auth.uid() AS uid));

-- terms: shared read, operator write.
drop policy if exists terms_owner_all on public.terms;
drop policy if exists terms_read on public.terms;
create policy terms_read on public.terms for select to authenticated using (true);
drop policy if exists terms_operator_write on public.terms;
create policy terms_operator_write on public.terms for all to authenticated
  using ((select p.is_operator from public.profiles p where p.id = (select auth.uid())))
  with check ((select p.is_operator from public.profiles p where p.id = (select auth.uid())));

-- runner health: readable by every account.
alter policy workspace_runner_heartbeat_owner_select on public.workspace_runner_heartbeat
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid())));
alter policy workspace_ingest_heartbeat_owner_select on public.workspace_ingest_heartbeat
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid())));
alter policy workspace_runner_beats_owner_select on public.workspace_runner_beats
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid())));

do $$
declare v_bad text;
begin
  select string_agg(schemaname || '.' || tablename || '.' || policyname, ', ') into v_bad
    from pg_policies
   where schemaname in ('public', 'storage') and tablename <> 'objects'
     and (coalesce(qual, '') || coalesce(with_check, '')) like '%app_owner%';
  if v_bad is not null then
    raise exception 'FAIL 243: policies still calling app_owner(): %', v_bad;
  end if;

  select string_agg(p.tablename || '.' || p.policyname, ', ') into v_bad
    from pg_policies p
   where p.schemaname = 'public' and 'authenticated' = any (p.roles)
     and exists (select 1 from information_schema.columns c
                  where c.table_schema = 'public' and c.table_name = p.tablename and c.column_name = 'owner_id')
     and (coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '')) not like '%owner_id = ( SELECT auth.uid() AS uid)%';
  if v_bad is not null then
    raise exception 'FAIL 243: owned-table policies for authenticated that do not test owner_id: %', v_bad;
  end if;
end $$;
