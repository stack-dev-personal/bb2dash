-- bb2dash :: db/migrations/260_user_secrets.sql
-- Phase 30 (AI providers), sprint 4. Block 260-269. Shared with Phase 29 (credential vault), which agreed
-- on 2026-12-10 to use this one table for the Blackboard password instead of a second store.
--
-- WHY. A SaaS user brings secrets the app must keep: an Anthropic API key (Phase 30, "bring your own key")
-- and a Blackboard password (Phase 29). The intake's risk R-3 asks that they be encrypted at rest with a key
-- the database cannot use on its own, never returned to the browser, every use logged, and revocable.
--
-- THE SCHEME ('x25519-sealed'). Each secret is sealed with libsodium's crypto_box_seal (X25519 +
-- XSalsa20-Poly1305, an anonymous sealed box) to the PUBLIC key of the one worker that needs it:
--   key_id 'ai-v<n>'  the Workspace runner (container `workspace`), for anthropic_api_key;
--   key_id 'bb-v<n>'  the Blackboard sign-in worker (container `connect`, Phase 29), for blackboard_password.
-- The matching private keys live only as file secrets in those containers. The database, the edge
-- functions, Vercel and the browser hold public keys at most, so nothing but the one worker can open a
-- secret, and the AI runner can never open a Blackboard password (nor the sync an API key). Supabase Vault
-- was not used: its decrypted_secrets view hands plaintext to a privileged SQL session.
-- The sealed plaintext is JSON {"v":1,"owner":"<uuid>","kind":"<kind>","secret":"...", ...extra}; the
-- opening worker refuses a payload whose owner or kind differs from the row it came from, so a ciphertext
-- copied onto another user's row is useless. The shape lives in supabase/functions/_shared/sealed.ts.
--
-- WHAT
--   1. user_secrets          one row per stored secret; one live (not revoked) row per (owner_id, kind).
--   2. user_secret_uses      append-only log of every time a worker was handed a ciphertext.
--   3. user_secret_store()   the one writer: revokes the owner's live row of that kind, inserts the new one.
--                            service_role and postgres only (edge functions, Phase 29's SECURITY DEFINER put).
--   4. user_secret_revoke()  the owner's own revoke (browser, authenticated): the ciphertext is dropped.
--   5. user_secret_mark()    status after a check (service_role): valid / invalid.
--      user_secret_expire()  a server-side revoke by id and owner (service_role): Phase 29's expiry sweep.
--   6. privileges, then a guard block over what this file states.
--
-- Tenancy follows the Phase 28 contract v1 (/mnt/project-files/sprint-4/phase28_tenancy_contract.md):
-- owner_id with default auth.uid(), composite unique (owner_id, id), owner-only RLS on the
-- (select auth.uid()) form, no app_owner() in any policy.
--
-- Additive: two tables, five functions. No earlier object changes. No key, password or DSN is in this file.

-- =============================================================================================
-- 0. Premises
-- =============================================================================================
do $$
begin
  if to_regprocedure('auth.uid()') is null then
    raise exception '260: auth.uid() does not exist; this file needs Supabase auth';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated')
     or not exists (select 1 from pg_roles where rolname = 'service_role') then
    raise exception '260: the roles authenticated and service_role must exist';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'tenant_job')
     or to_regprocedure('private.acting_owner()') is null then
    raise exception '260: role tenant_job / private.acting_owner() missing; apply Phase 28 (247) first';
  end if;
end $$;

-- =============================================================================================
-- 1. user_secrets
-- =============================================================================================
create table public.user_secrets (
  id            uuid primary key default gen_random_uuid(),
  owner_id      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  kind          text not null
                constraint user_secrets_kind_known
                check (kind in ('anthropic_api_key', 'blackboard_password')),
  scheme        text not null default 'x25519-sealed'
                constraint user_secrets_scheme_known
                check (scheme in ('x25519-sealed')),
  key_id        text not null
                constraint user_secrets_key_id_shape
                check (key_id ~ '^[a-z]+-v[0-9]{1,4}$'),
  ciphertext    bytea
                constraint user_secrets_ciphertext_size
                check (ciphertext is null or octet_length(ciphertext) between 49 and 8192),
  hint          text
                constraint user_secrets_hint_short
                check (hint is null or char_length(hint) between 1 and 4),
  status        text not null default 'unverified'
                constraint user_secrets_status_known
                check (status in ('unverified', 'valid', 'invalid', 'revoked')),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  verified_at   timestamptz,
  last_used_at  timestamptz,
  revoked_at    timestamptz,
  -- Each kind is sealed to its own worker's key: an API key never to the sync's, a password never to the runner's.
  constraint user_secrets_key_for_kind
    check ((kind = 'anthropic_api_key' and key_id like 'ai-v%')
        or (kind = 'blackboard_password' and key_id like 'bb-v%')),
  -- A revoked row holds no ciphertext, and only a revoked row lacks one.
  constraint user_secrets_revoked_shape
    check ((status = 'revoked') = (ciphertext is null)
       and (status = 'revoked') = (revoked_at is not null)),
  constraint user_secrets_owner_id_key unique (owner_id, id)
);

create unique index user_secrets_one_live
  on public.user_secrets (owner_id, kind)
  where status <> 'revoked';

comment on table public.user_secrets is
  'Secrets a user gave the app (260): an Anthropic API key, a Blackboard password. Each is a libsodium '
  'sealed box to the public key of the one worker that uses it (key_id), so nothing in the database, the '
  'edge functions or the browser can open it. One live row per (owner_id, kind); a revoked row keeps its '
  'metadata and drops its ciphertext. The owner reads every column but ciphertext; nobody writes but '
  'user_secret_store / user_secret_mark / user_secret_revoke.';
comment on column public.user_secrets.key_id is
  'The recipient key: ai-v<n> (the Workspace runner) or bb-v<n> (the Blackboard sign-in worker, container connect). A new version is a new '
  'key pair; rows sealed to an old one stay readable while that worker still holds the old private key.';
comment on column public.user_secrets.hint is
  'At most the last four characters, for the settings page ("...a1B2"). Null for a password.';

alter table public.user_secrets enable row level security;
create policy user_secrets_owner_read on public.user_secrets
  for select to authenticated
  using (owner_id = (select auth.uid()));

-- =============================================================================================
-- 2. user_secret_uses
-- =============================================================================================
create table public.user_secret_uses (
  id          bigint generated always as identity primary key,
  owner_id    uuid not null references auth.users (id) on delete cascade,
  secret_id   uuid not null,
  used_by     text not null constraint user_secret_uses_used_by_short check (char_length(used_by) between 1 and 120),
  purpose     text not null constraint user_secret_uses_purpose_short check (char_length(purpose) between 1 and 120),
  at          timestamptz not null default now(),
  constraint user_secret_uses_secret_fkey
    foreign key (owner_id, secret_id) references public.user_secrets (owner_id, id) on delete cascade
);

create index user_secret_uses_secret_idx on public.user_secret_uses (secret_id, at desc);
create index user_secret_uses_owner_idx on public.user_secret_uses (owner_id, at desc);

comment on table public.user_secret_uses is
  'Every time a worker was handed a sealed secret (260): who (runner or worker name), for what (e.g. '
  '"workspace request 812"), when. Written only by the SECURITY DEFINER function that hands it over; the '
  'owner reads their own rows.';

alter table public.user_secret_uses enable row level security;
create policy user_secret_uses_owner_read on public.user_secret_uses
  for select to authenticated
  using (owner_id = (select auth.uid()));

-- =============================================================================================
-- 3. user_secret_store: the one writer
-- =============================================================================================
create or replace function public.user_secret_store(
    p_owner uuid, p_kind text, p_key_id text, p_ciphertext bytea, p_hint text, p_status text default 'unverified')
  returns uuid
  language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  if p_owner is null or not exists (select 1 from auth.users u where u.id = p_owner) then
    raise exception 'user_secret_store: unknown owner' using errcode = '22023';
  end if;
  if p_ciphertext is null then
    raise exception 'user_secret_store: no ciphertext' using errcode = '22023';
  end if;
  if p_status is null or p_status not in ('unverified', 'valid') then
    raise exception 'user_secret_store: a new secret is unverified or valid, not %', coalesce(p_status, 'null')
      using errcode = '22023';
  end if;
  -- Serialise two stores of the same owner and kind, so the one-live-row index never races.
  perform pg_advisory_xact_lock(hashtextextended('user_secret_store:' || p_owner::text || ':' || coalesce(p_kind, ''), 260));

  update public.user_secrets s
     set status = 'revoked', ciphertext = null, revoked_at = now(), updated_at = now()
   where s.owner_id = p_owner and s.kind = p_kind and s.status <> 'revoked';

  insert into public.user_secrets (owner_id, kind, scheme, key_id, ciphertext, hint, status, verified_at)
  values (p_owner, p_kind, 'x25519-sealed', p_key_id, p_ciphertext, p_hint, p_status,
          case when p_status = 'valid' then now() end)
  returning id into v_id;
  return v_id;
end $$;

comment on function public.user_secret_store(uuid, text, text, bytea, text, text) is
  'Stores a sealed secret for p_owner (260): revokes the owner''s live row of that kind first (its '
  'ciphertext dropped), then inserts the new one and returns its id. The caller must have read p_owner from '
  'a verified JWT (the ai-key edge function, Phase 29''s bb_credential_put), never from a request body. '
  'service_role and postgres only.';

-- =============================================================================================
-- 4. user_secret_revoke: the owner's own
-- =============================================================================================
create or replace function public.user_secret_revoke(p_kind text)
  returns boolean
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_n     integer;
begin
  if v_owner is null then
    raise exception 'user_secret_revoke: not signed in' using errcode = '42501';
  end if;
  update public.user_secrets s
     set status = 'revoked', ciphertext = null, revoked_at = now(), updated_at = now()
   where s.owner_id = v_owner and s.kind = p_kind and s.status <> 'revoked';
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;

comment on function public.user_secret_revoke(text) is
  'Revokes the caller''s own live secret of kind p_kind (260): the ciphertext is dropped at once and the row '
  'kept as a record. True when there was one. authenticated only; the owner is auth.uid(), never an argument.';

-- =============================================================================================
-- 5. user_secret_mark: status after a check
-- =============================================================================================
create or replace function public.user_secret_mark(p_secret_id uuid, p_owner uuid, p_status text)
  returns boolean
  language plpgsql security definer set search_path = '' as $$
declare
  v_n integer;
begin
  if p_status is null or p_status not in ('valid', 'invalid') then
    raise exception 'user_secret_mark: status must be valid or invalid' using errcode = '22023';
  end if;
  update public.user_secrets s
     set status = p_status, updated_at = now(),
         verified_at = case when p_status = 'valid' then now() else s.verified_at end
   where s.id = p_secret_id and s.owner_id = p_owner and s.status <> 'revoked';
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;

comment on function public.user_secret_mark(uuid, uuid, text) is
  'Marks a live secret valid or invalid after a check (260). Takes the owner as well as the id so a caller '
  'that read the wrong id changes nothing. service_role and postgres only (Phase 30''s runner marks a key '
  'invalid through its own function, 263).';

-- =============================================================================================
-- 5b. user_secret_expire: a server-side revoke (Phase 29's expiry sweep)
-- =============================================================================================
create or replace function public.user_secret_expire(p_secret_id uuid, p_owner uuid)
  returns boolean
  language plpgsql security definer set search_path = '' as $$
declare
  v_n integer;
begin
  update public.user_secrets s
     set status = 'revoked', ciphertext = null, revoked_at = now(), updated_at = now()
   where s.id = p_secret_id and s.owner_id = p_owner and s.status <> 'revoked';
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;

comment on function public.user_secret_expire(uuid, uuid) is
  'Revokes one live secret from the server side (260), for an expiry sweep or an account clean-up: the same '
  'end as user_secret_revoke, the row kept with its ciphertext dropped. Takes the owner as well as the id. '
  'service_role and postgres only.';

-- =============================================================================================
-- 6. Privileges
-- =============================================================================================
-- Supabase's default privileges grant every new table to anon, authenticated and service_role; take them back.
revoke all on public.user_secrets, public.user_secret_uses from public, anon, authenticated;
revoke all on public.user_secrets, public.user_secret_uses from service_role;
-- The owner reads everything but the ciphertext. A `select *` from the browser is refused on purpose.
grant select (id, owner_id, kind, scheme, key_id, hint, status, created_at, updated_at, verified_at,
              last_used_at, revoked_at)
  on public.user_secrets to authenticated;
grant select on public.user_secret_uses to authenticated;
-- service_role reads metadata (the edge function's status reply); it writes only through the functions.
grant select (id, owner_id, kind, scheme, key_id, hint, status, created_at, updated_at, verified_at,
              last_used_at, revoked_at)
  on public.user_secrets to service_role;

revoke all on function
  public.user_secret_store(uuid, text, text, bytea, text, text),
  public.user_secret_revoke(text),
  public.user_secret_mark(uuid, uuid, text),
  public.user_secret_expire(uuid, uuid)
from public, anon, authenticated, service_role;
grant execute on function public.user_secret_store(uuid, text, text, bytea, text, text) to service_role;
grant execute on function public.user_secret_mark(uuid, uuid, text) to service_role;
grant execute on function public.user_secret_expire(uuid, uuid) to service_role;
grant execute on function public.user_secret_revoke(text) to authenticated;

-- Phase 28's job role (tenancy contract v3, 4b): the runner's functions (263) are owned by tenant_job and act
-- for the claimed row's owner first, so row security, not only their own filters, scopes what they read. It
-- reads a key (ciphertext included: it hands the sealed box to the runner), logs its use, and may change only
-- the status and use stamps; it never inserts or deletes a key.
create policy user_secrets_tenant_job on public.user_secrets for all to tenant_job
  using (owner_id = (select private.acting_owner())) with check (owner_id = (select private.acting_owner()));
create policy user_secret_uses_tenant_job on public.user_secret_uses for all to tenant_job
  using (owner_id = (select private.acting_owner())) with check (owner_id = (select private.acting_owner()));
grant select on public.user_secrets to tenant_job;
grant update (status, updated_at, last_used_at) on public.user_secrets to tenant_job;
grant select, insert on public.user_secret_uses to tenant_job;

-- =============================================================================================
-- 7. Guard
-- =============================================================================================
do $$
declare
  v_bad text;
begin
  -- (a) Nobody but postgres can read a ciphertext through a grant.
  if has_column_privilege('authenticated', 'public.user_secrets', 'ciphertext', 'select')
     or has_column_privilege('anon', 'public.user_secrets', 'ciphertext', 'select')
     or has_column_privilege('service_role', 'public.user_secrets', 'ciphertext', 'select') then
    raise exception 'FAIL 260: a browser or service role can select user_secrets.ciphertext';
  end if;
  -- (b) No role but postgres writes either table directly.
  select string_agg(r || ' on ' || t, ', ') into v_bad
    from unnest(array['anon', 'authenticated', 'service_role']) r,
         unnest(array['public.user_secrets', 'public.user_secret_uses']) t
   where has_table_privilege(r, t, 'insert, update, delete, truncate, references, trigger')
      or has_any_column_privilege(r, t, 'insert, update, references');
  if v_bad is not null then
    raise exception 'FAIL 260: a direct write grant exists: %', v_bad;
  end if;
  -- (c) anon holds nothing.
  if has_any_column_privilege('anon', 'public.user_secrets', 'select')
     or has_table_privilege('anon', 'public.user_secret_uses', 'select') then
    raise exception 'FAIL 260: anon can read a secret table';
  end if;
  -- (d) Row security is on for both.
  if exists (select 1 from pg_class c
              where c.oid in ('public.user_secrets'::regclass, 'public.user_secret_uses'::regclass)
                and not c.relrowsecurity) then
    raise exception 'FAIL 260: row security is off';
  end if;
  -- (e) The store and mark functions are not callable from a browser; anon calls nothing.
  if has_function_privilege('authenticated', 'public.user_secret_store(uuid, text, text, bytea, text, text)', 'execute')
     or has_function_privilege('authenticated', 'public.user_secret_mark(uuid, uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'public.user_secret_expire(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'public.user_secret_revoke(text)', 'execute')
     or has_function_privilege('anon', 'public.user_secret_store(uuid, text, text, bytea, text, text)', 'execute') then
    raise exception 'FAIL 260: a secret function is executable by the wrong role';
  end if;
end $$;
