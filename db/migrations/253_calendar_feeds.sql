-- 253_calendar_feeds.sql: Phase 29, a subscribable calendar feed per user (brief 129 §5, intake Q7 (c)).
--
-- A student copies one secret link (`/api/calendar/<token>.ics`) into Google Calendar, Outlook or Apple
-- Calendar; their calendar app fetches it every few hours. No Google token to expire (Stack's own Google
-- push, Phase 11, is unchanged).
--
-- The token is 32 random bytes, shown once. Only its SHA-256 is stored: unlike a password the server
-- never needs it back, it only compares, so here a hash is the right tool. "Reset link" revokes the old
-- one and issues a new one.
--
-- Depends on Phase 28's tenancy (contract v3): assignments.owner_id, and courses keyed (owner_id, id) with
-- text ids (246). The course label is subject and number ('IST 445'), as calendar-push writes it (060).
-- The feed reads only the token's owner's rows.

create table public.calendar_feeds (
  owner_id        uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  token_hash      bytea not null unique check (octet_length(token_hash) = 32),
  created_at      timestamptz not null default now(),
  last_fetched_at timestamptz
);
alter table public.calendar_feeds enable row level security;
create policy calendar_feeds_owner_read on public.calendar_feeds for select to authenticated
  using (owner_id = (select auth.uid()));
revoke all on public.calendar_feeds from public, anon, authenticated;
grant select (owner_id, created_at, last_fetched_at) on public.calendar_feeds to authenticated;

-- A new link for the caller; the old one stops working at once. Returns the token, the only time it exists.
create or replace function public.calendar_feed_reset() returns text
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_token text;
begin
  if v_owner is null then
    raise exception 'calendar_feed_reset: not signed in' using errcode = '42501';
  end if;
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into public.calendar_feeds (owner_id, token_hash)
  values (v_owner, extensions.digest(v_token, 'sha256'))
  on conflict (owner_id) do update
    set token_hash = excluded.token_hash, created_at = now(), last_fetched_at = null;
  return v_token;
end $$;

create or replace function public.calendar_feed_revoke() returns boolean
  language plpgsql security definer set search_path = '' as $$
declare
  v_n integer;
begin
  delete from public.calendar_feeds f where f.owner_id = auth.uid();
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;

-- What the feed serves for a token: the owner's dated work from 30 days back to 180 ahead. Callable by
-- anon (a calendar app has no session); a token that matches nothing returns no rows, the same as an
-- owner with nothing due, so the answer says nothing about which tokens exist.
create or replace function public.calendar_feed_events(p_token text)
  returns table (uid text, summary text, starts_at timestamptz, ends_at timestamptz, all_day date, course text)
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return;
  end if;
  update public.calendar_feeds f set last_fetched_at = now()
   where f.token_hash = extensions.digest(p_token, 'sha256')
  returning f.owner_id into v_owner;
  if v_owner is null then
    return;
  end if;
  return query
  select a.id || '@bb2dash',
         c.subject || ' ' || c.number || ': ' || a.title,
         coalesce(a.event_start, a.due_at),
         coalesce(a.event_end, a.event_start, a.due_at),
         case when coalesce(a.event_start, a.due_at) is null then a.due_date end,
         c.subject || ' ' || c.number
    from public.assignments a
    join public.courses c on c.owner_id = a.owner_id and c.id = a.course_id
   where a.owner_id = v_owner
     and coalesce(a.event_start, a.due_at, a.due_date::timestamptz) between now() - interval '30 days'
                                                                       and now() + interval '180 days'
   order by 3 nulls last, 5;
end $$;

revoke all on function public.calendar_feed_reset(), public.calendar_feed_revoke(),
  public.calendar_feed_events(text) from public, anon, authenticated;
grant execute on function public.calendar_feed_reset(), public.calendar_feed_revoke() to authenticated;
grant execute on function public.calendar_feed_events(text) to anon, authenticated;

do $$
begin
  if has_column_privilege('authenticated', 'public.calendar_feeds', 'token_hash', 'select')
     or has_table_privilege('anon', 'public.calendar_feeds', 'select') then
    raise exception 'FAIL 253: a feed token hash is readable from a browser';
  end if;
end $$;
