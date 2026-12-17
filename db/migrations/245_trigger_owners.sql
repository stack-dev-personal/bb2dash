-- bb2dash :: 245_trigger_owners.sql
-- Phase 28 (tenancy foundation). The two triggers that write a row of their own take its owner
-- from the row that fired them, instead of the column default.
--
-- Found by db/tests/phase28_tenancy_isolation.sql with the single-tenant bridge off: claiming a
-- sync request for account A failed with "null value in column owner_id of relation sync_runs",
-- because sync_request_open_run (135) runs with no user in the session and named no owner. That is
-- the failure the bridge is designed to turn into (240): loud, never a row written as someone else.
-- These are the only two trigger functions in public that insert (catalog query in the Phase 28
-- brief); job entry points are the second half of the phase.
--
-- 1. sync_request_open_run (135): the run's sync_runs row is owned by the sync request's owner.
-- 2. inbox_apply_log_write (181): the log row is owned by the owner of the row written, and the
--    answered Inbox item it names must belong to that same owner. Before, any answered item could
--    vouch for a write to any row; with several accounts that would let one account's answer
--    authorise a write to another's planner.
-- Each body is the live one (pg_get_functiondef after 244), changed only where marked "245".
-- Signatures, security, search_path and so grants are unchanged.

create or replace function public.sync_request_open_run()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
begin
  -- A quarantined run id is refused. The tick recorded this crawl as one nobody registered; taking
  -- it now would fold payloads that landed with no owner's claim behind them.
  if exists (select 1 from sync_runs s
              where s.run_id = new.run_id and s.scope = 'unregistered') then
    raise exception
      'run % was quarantined as an unregistered crawl; refusing to register it on sync request %',
      new.run_id, new.id
      using errcode = '42501',
            hint = 'Crawl again under a new run id: claim the request with its run_id first, then pass that id to bb.runAll.';
  end if;

  -- Open the run. One real row per run: a second claim, or a re-touch of state or run_id, adds none.
  if not exists (select 1 from sync_runs s
                  where s.run_id = new.run_id and s.scope is distinct from 'unregistered') then
    insert into sync_runs (run_id, status, started_at, trigger, source, scope, owner_id)   -- 245
    values (new.run_id, 'running', clock_timestamp(), 'manual', 'blackboard', 'all', new.owner_id);
  end if;

  return null;   -- an AFTER ROW trigger's return value is ignored
end $function$;

create or replace function public.inbox_apply_log_write()
 returns trigger
 language plpgsql
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_item    bigint;
  v_request bigint;
  v_new     jsonb := to_jsonb(new);
  v_old     jsonb;
begin
  -- Invoker rights on purpose: this runs as inbox_apply_runner (the trigger's WHEN), with the
  -- role's own select on attention_items and insert on the log.
  begin
    v_item    := nullif(current_setting('inbox_apply.item', true), '')::bigint;
    v_request := nullif(current_setting('inbox_apply.request', true), '')::bigint;
  exception when others then
    v_item := null;
  end;
  if v_item is null or not exists (
       select 1 from attention_items i where i.id = v_item and i.state in ('resolved', 'dismissed')
          and i.kind <> 'assistant_proposal'   -- 205
          and i.owner_id = new.owner_id) then  -- 245: the answer and the row have one owner
    raise exception 'inbox_apply_log_write: a write to % must name an answered Inbox item of the same account; call inbox_apply_begin_item first',
      tg_table_name using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    v_old := to_jsonb(old);
  end if;
  insert into inbox_apply_writes (request_id, item_id, table_name, op, row_key, old_row, new_row, owner_id)  -- 245
  values (v_request, v_item, tg_table_name, lower(tg_op),
          coalesce(v_new->>'id', v_new->>'assignment_id'), v_old, v_new, new.owner_id);
  return null;
end $function$;

do $$
begin
  if not exists (select 1 from pg_proc where proname = 'sync_request_open_run' and prosrc like '%new.owner_id%')
     or not exists (select 1 from pg_proc where proname = 'inbox_apply_log_write' and prosrc like '%i.owner_id = new.owner_id%') then
    raise exception 'FAIL 245: a trigger function did not take the new body';
  end if;
end $$;
