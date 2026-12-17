-- bb2dash :: 244_raw_put_and_storage.sql
-- Phase 28 (tenancy foundation). Close the anonymous write paths into owned tables, and scope the
-- two Storage buckets per owner.
--
-- ---------------------------------------------------------------------------------------------
-- 1. bb_raw: no more anonymous inserts; public.bb_raw_put(run, kind, shell, payload)
-- ---------------------------------------------------------------------------------------------
-- Before: `bb_raw_anon_insert` (002, kept by 020) let anyone holding the publishable key insert a
-- raw crawl row (DECISIONS 2026-09-03 accepted it for one user). With several accounts it is a
-- cross-tenant write hole: nothing says whose crawl a row is.
-- After: the crawler calls bb_raw_put. The run id is the capability. A crawl may land only under a
-- run id that a claimed sync request carries (135: the sync claims its request with the run id
-- BEFORE it crawls), and the row takes that request's owner_id. So:
--   * an anonymous caller (the container sync's in-page crawler, which holds only the publishable
--     key) can write only into a run that is open right now, and only as that run's owner;
--   * a signed-in caller (the browser crawler of Phase 29) can write only into its own run;
--   * a run id is a random uuid that only the claimer knows, and it stops working when the request
--     leaves `claimed`.
-- What a caller cannot do: choose the owner, write into a closed or unregistered run, or write as
-- another account. A duplicate (run, kind, shell) still fails on bb_raw_run_kind_shell_uidx, as the
-- REST insert did.
-- The crawler change is one line (ingest/bb_crawler.js `post`): POST /rest/v1/rpc/bb_raw_put with
-- the same four fields prefixed p_. The legacy "crawl first, register after" path (the Windows
-- skill before Phase 19) no longer lands rows; Phase 19's container sync already registers first.
--
-- ---------------------------------------------------------------------------------------------
-- 2. bb_files: the anonymous insert policy is dropped
-- ---------------------------------------------------------------------------------------------
-- `bb_files_anon_insert` (003, narrowed by 049). Nothing in sync/, ingest/ or skills/ inserts
-- bb_files over REST any more (files are catalogued by stage_files; texts go through
-- sync_file_text_put since 200). Cut-over check: grep again before applying to prod.
--
-- ---------------------------------------------------------------------------------------------
-- 3. Storage
-- ---------------------------------------------------------------------------------------------
-- Object names: a new account's objects live under its uid, `<owner uuid>/...` in bb-files and
-- `u/<owner uuid>/<sha256>` in workspace-uploads. Stack's existing objects keep their names
-- (bb-files: the relpath; workspace-uploads: u/<sha256>); they are his through the catalog row that
-- names them (bb_files.storage_path, workspace_documents.storage_key), and those rows are under
-- row security, so "a catalog row I can see names this object" is an owner check.
--   bb-files
--     read, update, delete: own prefix, or a bb_files row of mine names the object;
--     insert (signed in):   own prefix only;
--     insert (anonymous):   the container sync's upload with the publishable key, still needed until
--                           the sync uploads as its tenant (second half of Phase 28). Narrowed to
--                           names whose first segment is NOT a uuid, so an anonymous caller can never
--                           write into any account's prefix. Stack's legacy namespace keeps the risk
--                           DECISIONS 2026-09-03 accepted; insert-only, no upsert, as before.
--   workspace-uploads
--     read, update, delete: own prefix, or a workspace_documents row of mine names the object;
--     insert: u/<own uid>/<sha256>; the legacy u/<sha256> form only for the operator account, whose
--             workspace_upload_register still writes that form until the second half.

-- 1. bb_raw ------------------------------------------------------------------------------------
create or replace function public.bb_raw_put(p_run_id uuid, p_kind text, p_bb_course_id text,
                                             p_payload jsonb)
  returns void language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid;
begin
  if p_run_id is null or p_kind is null or p_payload is null then
    raise exception 'bb_raw_put: run, kind and payload are required' using errcode = '22004';
  end if;

  select r.owner_id into v_owner
    from public.agent_requests r
   where r.kind = 'sync' and r.state = 'claimed' and r.run_id = p_run_id
   limit 1;
  if v_owner is null then
    raise exception 'bb_raw_put: run % is not open on a claimed sync request', p_run_id
      using errcode = '42501';
  end if;
  if auth.uid() is not null and auth.uid() <> v_owner then
    raise exception 'bb_raw_put: run % belongs to another account', p_run_id using errcode = '42501';
  end if;

  insert into public.bb_raw (run_id, kind, bb_course_id, payload, owner_id)
  values (p_run_id, p_kind, p_bb_course_id, p_payload, v_owner);
end $$;

comment on function public.bb_raw_put(uuid, text, text, jsonb) is
  'The only way a crawl lands in bb_raw (244). The run id must be on a claimed sync request; the '
  'row takes that request''s owner_id. A signed-in caller may write only into its own run. '
  'Executable by anon (the container crawler holds only the publishable key) and authenticated.';

revoke all on function public.bb_raw_put(uuid, text, text, jsonb) from public;
grant execute on function public.bb_raw_put(uuid, text, text, jsonb) to anon, authenticated, service_role;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'db_test_runner') then
    grant execute on function public.bb_raw_put(uuid, text, text, jsonb) to db_test_runner;
  end if;
end $$;

drop policy if exists bb_raw_anon_insert on public.bb_raw;
revoke insert, update, delete on public.bb_raw from anon;
-- Signed-in users read their own raw rows; writes go through bb_raw_put only.
drop policy if exists bb_raw_owner_all on public.bb_raw;
drop policy if exists bb_raw_owner_read on public.bb_raw;
create policy bb_raw_owner_read on public.bb_raw for select to authenticated
  using (owner_id = (select auth.uid()));

-- 2. bb_files ----------------------------------------------------------------------------------
drop policy if exists bb_files_anon_insert on public.bb_files;
revoke insert, update, delete on public.bb_files from anon;

-- 3. Storage -----------------------------------------------------------------------------------
create index if not exists bb_files_storage_path_idx on public.bb_files (storage_path)
  where storage_path is not null;
create index if not exists workspace_documents_storage_key_idx on public.workspace_documents (storage_key)
  where storage_key is not null;

-- bb-files
drop policy if exists bb_files_auth_all on storage.objects;
drop policy if exists bb_files_owner_select on storage.objects;
create policy bb_files_owner_select on storage.objects for select to authenticated
  using (bucket_id = 'bb-files'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or exists (select 1 from public.bb_files f where f.storage_path = objects.name)));
drop policy if exists bb_files_owner_insert on storage.objects;
create policy bb_files_owner_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'bb-files' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists bb_files_owner_update on storage.objects;
create policy bb_files_owner_update on storage.objects for update to authenticated
  using (bucket_id = 'bb-files'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or exists (select 1 from public.bb_files f where f.storage_path = objects.name)))
  with check (bucket_id = 'bb-files'
              and ((storage.foldername(name))[1] = (select auth.uid())::text
                   or exists (select 1 from public.bb_files f where f.storage_path = objects.name)));
drop policy if exists bb_files_owner_delete on storage.objects;
create policy bb_files_owner_delete on storage.objects for delete to authenticated
  using (bucket_id = 'bb-files'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or exists (select 1 from public.bb_files f where f.storage_path = objects.name)));

drop policy if exists bb_files_anon_insert on storage.objects;
create policy bb_files_anon_insert on storage.objects for insert to anon
  with check (bucket_id = 'bb-files'
              and coalesce((storage.foldername(name))[1], '')
                  !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

-- workspace-uploads
alter policy workspace_uploads_owner_select on storage.objects
  using (bucket_id = 'workspace-uploads'
         and ((storage.foldername(name))[2] = (select auth.uid())::text
              or exists (select 1 from public.workspace_documents d where d.storage_key = objects.name)));
alter policy workspace_uploads_owner_delete on storage.objects
  using (bucket_id = 'workspace-uploads'
         and ((storage.foldername(name))[2] = (select auth.uid())::text
              or exists (select 1 from public.workspace_documents d where d.storage_key = objects.name)));
alter policy workspace_uploads_owner_insert on storage.objects
  with check (bucket_id = 'workspace-uploads'
              and (name = 'u/' || (select auth.uid())::text || '/' || substring(name from '[0-9a-f]{64}$')
                   and name ~ '^u/[0-9a-f-]{36}/[0-9a-f]{64}$'
                   or name ~ '^u/[0-9a-f]{64}$'
                      and (select p.is_operator from public.profiles p where p.id = (select auth.uid()))));
alter policy workspace_uploads_owner_update on storage.objects
  using (bucket_id = 'workspace-uploads'
         and ((storage.foldername(name))[2] = (select auth.uid())::text
              or exists (select 1 from public.workspace_documents d where d.storage_key = objects.name)))
  with check (bucket_id = 'workspace-uploads'
              and ((storage.foldername(name))[2] = (select auth.uid())::text
                   or name ~ '^u/[0-9a-f]{64}$'
                      and (select p.is_operator from public.profiles p where p.id = (select auth.uid()))));

do $$
declare v_bad text;
begin
  select string_agg(policyname, ', ') into v_bad from pg_policies
   where schemaname = 'storage' and (coalesce(qual, '') || coalesce(with_check, '')) like '%app_owner%';
  if v_bad is not null then
    raise exception 'FAIL 244: storage policies still calling app_owner(): %', v_bad;
  end if;
  if exists (select 1 from pg_policies where schemaname = 'public' and 'anon' = any (roles)) then
    raise exception 'FAIL 244: a public table still has a policy for anon: %',
      (select string_agg(tablename || '.' || policyname, ', ') from pg_policies
        where schemaname = 'public' and 'anon' = any (roles));
  end if;
end $$;
