-- bb2dash :: 249_tenancy_bridge_off.sql
-- Phase 28, second half (tenancy). The single-tenant bridge goes off: a row written with no account
-- named fails instead of becoming Stack's, and the sign-up trigger admits a second account (an
-- @syr.edu address with a valid invite code, 240).
--
-- APPLY ONLY AFTER these are deployed (brief 128, section 6; each reads or writes as the service
-- role, which row security does not scope, or with no account in the session):
--   F-1 the apply worker's read-only `query` tool calls inbox_apply_act() first (apply/src/mcp-sql/
--       server.ts, in this PR); without it every read finds nothing once the bridge is off.
--   F-2 the `search` edge function calls search_files (section 3) with the caller's own token and
--       holds no service key; the Workspace runner and its batch child (workspace/, mcp-server/)
--       name the request, and `workspace-search` calls workspace_search_for_request and
--       workspace_attachment_read_for_request (in this PR). Deploy and rebuild them first: section 3
--       takes workspace_search away from the service role.
--   F-3 the `calendar-push` edge function reads and writes the operator's rows only: the desired set
--       through calendar_push_desired (section 3), owner_id on every calendar_events,
--       calendar_push_runs and app_settings read and write; scripts/google-consent.mjs writes the
--       operator's app_settings row only (in this PR).
-- With the bridge on, all of 240-248 behave as before for the one account; this file is the switch.

-- ---------------------------------------------------------------------------------------------
-- 1. embeddings written by the service role (embed-corpus, workspace-embed) take their text row's
-- owner. A child can only ever get its own parent's owner, and the composite key (242) checks it.
-- ---------------------------------------------------------------------------------------------
create or replace function private.owner_from_text_row() returns trigger
  language plpgsql security definer set search_path = '' as $$
begin
  if new.owner_id is null then
    if tg_table_name = 'bb_text_embeddings' then
      select t.owner_id into new.owner_id from public.bb_file_text t where t.id = new.text_id;
    elsif tg_table_name = 'workspace_text_embeddings' then
      select t.owner_id into new.owner_id from public.workspace_document_text t where t.id = new.text_id;
    end if;
  end if;
  return new;
end $$;
comment on function private.owner_from_text_row() is
  'BEFORE INSERT on the two embedding tables: a row written with no account acting takes the owner of the text row it embeds (249).';
revoke all on function private.owner_from_text_row() from public, anon, authenticated, service_role;

create trigger bb_text_embeddings_owner before insert on public.bb_text_embeddings
  for each row execute function private.owner_from_text_row();
create trigger workspace_text_embeddings_owner before insert on public.workspace_text_embeddings
  for each row execute function private.owner_from_text_row();

-- ---------------------------------------------------------------------------------------------
-- 2. the apply worker's reads act for the account whose request it holds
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
  'The apply worker''s read-only query tool calls this first in its transaction: it acts for the account whose inbox_feedback or announcement_review request the worker holds (one at a time), or for nobody (249).';
revoke all on function public.inbox_apply_act() from public, anon, authenticated, service_role;
grant execute on function public.inbox_apply_act() to inbox_apply_runner, db_test_runner;

-- ---------------------------------------------------------------------------------------------
-- 3. search acts for an account (F-2). The search functions are SECURITY INVOKER: under a user's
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
-- workspace_search and workspace_attachment_read lose service_role: called with no account they
-- would read every account's uploads and memory.
-- ---------------------------------------------------------------------------------------------
grant create on schema public to tenant_job;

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
  'Course-file search for one account (249): the signed-in caller''s, or the operator''s for the service role. Rows are those of search_file_text, match_file_text or hybrid_search_file_text, as JSON objects.';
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
  'workspace_search for the account that owns the Workspace request (249). An unknown request reads nothing.';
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
  'workspace_attachment_read for the account that owns the Workspace request (249): another account''s file or upload reads as missing.';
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
  'One course-file text unit with its file, for one account (249): the signed-in caller''s, or the operator''s for the service role. Another account''s unit reads as missing.';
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
  'The course list of one account (249): the signed-in caller''s, or the operator''s for the service role.';
revoke all on function public.materials_courses() from public, anon;
grant execute on function public.materials_courses() to authenticated, service_role, db_test_runner;
alter function public.materials_courses() owner to tenant_job;

-- F-3. The Google push is the operator's (248). The calendar-push edge function holds the service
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
  'The Google push''s desired set (v_calendar_push_items) for the operator alone (249, F-3); the calendar-push edge function pages through it.';
revoke all on function public.calendar_push_desired() from public, anon, authenticated;
grant execute on function public.calendar_push_desired() to service_role, db_test_runner;
alter function public.calendar_push_desired() owner to tenant_job;

revoke create on schema public from tenant_job;

revoke execute on function public.workspace_search(text, extensions.vector, text[], text[], integer, double precision, text) from service_role;
revoke execute on function public.workspace_attachment_read(text, bigint, integer) from service_role;

-- ---------------------------------------------------------------------------------------------
-- 4. the switch
-- ---------------------------------------------------------------------------------------------
update public.tenancy_settings set single_tenant_bridge = false where id;

do $$
begin
  if has_schema_privilege('tenant_job', 'public', 'create') then
    raise exception '249: tenant_job kept CREATE on schema public';
  end if;
  if has_function_privilege('service_role', 'public.workspace_search(text, extensions.vector, text[], text[], integer, double precision, text)', 'execute')
     or has_function_privilege('service_role', 'public.workspace_attachment_read(text, bigint, integer)', 'execute') then
    raise exception '249: the service role can still search the Workspace store with no account';
  end if;
  if (select single_tenant_bridge from public.tenancy_settings where id) then
    raise exception '249: the single-tenant bridge is still on';
  end if;
  if private.acting_owner() is not null and auth.uid() is null
     and coalesce(current_setting('bb2dash.acting_owner', true), '') = '' then
    raise exception '249: acting_owner() still answers with no account in the session';
  end if;
end $$;
