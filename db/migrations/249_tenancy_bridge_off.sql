-- bb2dash :: 249_tenancy_bridge_off.sql
-- Phase 28, second half (tenancy). The single-tenant bridge goes off: a row written with no account
-- named fails instead of becoming Stack's, and the sign-up trigger admits a second account (an
-- @syr.edu address with a valid invite code, 240).
--
-- APPLY ONLY AFTER these are deployed against 248 (brief 128, section 6; each reads or writes as the
-- service role, which row security does not scope, or with no account in the session):
--   F-1 the apply container, rebuilt: its read-only `query` tool calls inbox_apply_act() (248) first;
--       without it every read finds nothing once the bridge is off.
--   F-2 the `search` edge function, which calls search_files (248) with the caller's own token and
--       holds no service key; `workspace-search`, which passes the request id on to
--       workspace_search_for_request (248); `workspace` and `workspace-2` rebuilt, whose runner and
--       batch child name the request; section 2 below takes workspace_search away from the service
--       role. The materials server in Claude Code reads through materials_text and materials_courses.
--   F-3 the `calendar-push` edge function: the desired set through calendar_push_desired (248),
--       owner_id on every calendar_events, calendar_push_runs and app_settings read and write;
--       scripts/google-consent.mjs writes the operator's app_settings row only.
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
-- 2. no account, no Workspace search: the runner names its request (workspace_search_for_request,
-- 248) once it is rebuilt from this PR, and the service role keeps no unscoped way in
-- ---------------------------------------------------------------------------------------------
revoke execute on function public.workspace_search(text, extensions.vector, text[], text[], integer, double precision, text) from service_role;
revoke execute on function public.workspace_attachment_read(text, bigint, integer) from service_role;

-- ---------------------------------------------------------------------------------------------
-- 3. the switch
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
