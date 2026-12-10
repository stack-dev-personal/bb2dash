-- bb2dash :: 249_tenancy_bridge_off.sql
-- Phase 28, second half (tenancy). The single-tenant bridge goes off: a row written with no account
-- named fails instead of becoming Stack's, and the sign-up trigger admits a second account (an
-- @syr.edu address with a valid invite code, 240).
--
-- APPLY ONLY AFTER these are deployed (brief 128, section 6; each reads or writes as the service
-- role, which row security does not scope, or with no account in the session):
--   F-1 the apply worker's read-only `query` tool calls inbox_apply_act() first (apply/src/mcp-sql/
--       server.ts, in this PR); without it every read finds nothing once the bridge is off.
--   F-2 the `search` edge function forwards the caller's own bearer to hybrid_search_file_text (as
--       `workspace-search` already does) instead of the service key, so course-file search is the
--       caller's own; the materials server (mcp-server/) follows the same rule.
--   F-3 the `calendar-push` edge function reads and writes the operator's rows only (owner_id on
--       every calendar_events / calendar_push_runs write and read).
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
-- 3. the switch
-- ---------------------------------------------------------------------------------------------
update public.tenancy_settings set single_tenant_bridge = false where id;

do $$
begin
  if (select single_tenant_bridge from public.tenancy_settings where id) then
    raise exception '249: the single-tenant bridge is still on';
  end if;
  if private.acting_owner() is not null and auth.uid() is null
     and coalesce(current_setting('bb2dash.acting_owner', true), '') = '' then
    raise exception '249: acting_owner() still answers with no account in the session';
  end if;
end $$;
