-- 250_bb_connections.sql: Phase 29, the Blackboard connection for each user (brief 129 §3).
--
-- The password itself is NOT here. It is sealed in the student's browser to the sign-in worker's X25519
-- public key (libsodium crypto_box_seal) and stored as ciphertext in Phase 30's `user_secrets`
-- (migration 260, kind 'blackboard_password'). Nothing in this database can decrypt it: the private key is
-- only on the worker. This migration holds what is not secret:
--   * bb_credential_keys: the worker's public keys, by key_id ('bb-v1', ...), one active;
--   * bb_connections: one row per user, the state the Connections page shows;
--   * bb_credential_events: every store, use, sign-in, refusal and deletion, never a secret or a NetID;
--   * bb_connect_allowlist: Stack's Q1 (a), 2026-12-10: stored passwords only for accounts on this list
--     (his own and the seeded fake student) until SU ITS says in writing that the mode is acceptable.
-- Tenancy per Phase 28's contract v1: owner_id references auth.users on delete cascade, policies on
-- owner_id = (select auth.uid()), writes only through the functions in 251.

create table public.bb_credential_keys (
  key_id      text primary key check (key_id ~ '^bb-v[0-9]+$'),
  public_key  bytea not null check (octet_length(public_key) = 32),
  -- First 16 hex characters of SHA-256 over the public key: shown on the Connections page so a student
  -- (or Stack) can compare it with the worker's own, and pinned in the worker.
  fingerprint text not null generated always as (left(encode(extensions.digest(public_key, 'sha256'), 'hex'), 16)) stored,
  active      boolean not null default false,
  created_at  timestamptz not null default now()
);
create unique index bb_credential_keys_one_active on public.bb_credential_keys (active) where active;
alter table public.bb_credential_keys enable row level security;
-- Public keys are public: any signed-in user may read them (the onboarding page seals to the active one).
create policy bb_credential_keys_read on public.bb_credential_keys for select to authenticated using (true);

create table public.bb_connections (
  owner_id        uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  status          text not null default 'none' check (status in (
                    'none',          -- never connected
                    'connecting',    -- a sign-in job is open
                    'connected',     -- Blackboard answered users/me after a sign-in
                    'needs_signin',  -- the session died, or MFA was not completed
                    'bad_password',  -- Microsoft refused the password; the stored one is invalid
                    'disconnected')),-- the student disconnected: password revoked, profile wiped
  netid_hint      text check (netid_hint ~ '^[a-z0-9]{1,2}\*{3}$'),
  -- Q5 (a): the password is revoked at the active term's end plus 14 days, or 120 days after its last
  -- use, whichever is first (252's sweep). Recomputed on every store and every use.
  password_expires_at timestamptz,
  last_signin_at  timestamptz,
  last_ok_at      timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
alter table public.bb_connections enable row level security;
create policy bb_connections_owner_read on public.bb_connections for select to authenticated
  using (owner_id = (select auth.uid()));

create table public.bb_credential_events (
  id        bigint generated always as identity primary key,
  owner_id  uuid not null references auth.users (id) on delete cascade,
  event     text not null check (event in (
              'stored', 'used', 'signin_ok', 'already_signed_in', 'bad_username', 'bad_password',
              'mfa_denied', 'mfa_timeout', 'needs_window', 'signin_error', 'revoked', 'expired',
              'profile_wiped', 'session_lapsed')),
  actor     text not null check (actor in ('user', 'worker', 'sweep')),
  at        timestamptz not null default now()
);
create index bb_credential_events_owner_at on public.bb_credential_events (owner_id, at desc);
alter table public.bb_credential_events enable row level security;
create policy bb_credential_events_owner_read on public.bb_credential_events for select to authenticated
  using (owner_id = (select auth.uid()));

create table public.bb_connect_allowlist (
  owner_id   uuid primary key references auth.users (id) on delete cascade,
  reason     text not null,
  added_at   timestamptz not null default now()
);
-- No policy: nobody reads or writes it from a browser. Rows go in by hand or by a seed.
alter table public.bb_connect_allowlist enable row level security;

-- Stack's own account, if it exists in this database (it does on prod; a fresh branch has none).
insert into public.bb_connect_allowlist (owner_id, reason)
select u.id, 'owner (Stack), Q1 (a) 2026-12-10'
from auth.users u where lower(u.email) = 'emstacho@syr.edu'
on conflict do nothing;

-- Supabase's default privileges grant every new table to anon and authenticated; take them back so no
-- write path exists even if a broad policy is added later (security review, 2026-12-10), then grant reads.
revoke all on public.bb_credential_keys, public.bb_connections, public.bb_credential_events,
  public.bb_connect_allowlist from public, anon, authenticated;
grant select on public.bb_credential_keys, public.bb_connections, public.bb_credential_events to authenticated;

do $$
begin
  if has_table_privilege('authenticated', 'public.bb_credential_keys', 'insert, update, delete')
     or has_table_privilege('authenticated', 'public.bb_connect_allowlist', 'select, insert, update, delete')
     or has_table_privilege('authenticated', 'public.bb_connections', 'insert, update, delete') then
    raise exception 'FAIL 250: the browser can write a key, the allow-list or a connection';
  end if;
end $$;
