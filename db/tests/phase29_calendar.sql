-- bb2dash :: db/tests/phase29_calendar.sql
-- Phase 29's calendar feed (253): one secret link per user, only its hash stored, only the owner's work
-- served, reset revokes. One transaction, rolled back. Local: scripts/phase29-localdb.sh.
\set ON_ERROR_STOP on
begin;

insert into public.courses (id, owner_id, code) values
  ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000f1', 'IST.445'),
  ('10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000b1', 'ECN.304');
insert into public.assignments (id, owner_id, course_id, title, due_at, due_date, event_start, event_end) values
  ('IST.445/quiz-01', '00000000-0000-4000-8000-0000000000f1', '10000000-0000-4000-8000-000000000001', 'Quiz 1', now() + interval '3 days', null, null, null),
  ('IST.445/paper',   '00000000-0000-4000-8000-0000000000f1', '10000000-0000-4000-8000-000000000001', 'Paper', null, current_date + 10, null, null),
  ('IST.445/exam',    '00000000-0000-4000-8000-0000000000f1', '10000000-0000-4000-8000-000000000001', 'Exam', null, null, now() + interval '20 days', now() + interval '20 days 2 hours'),
  ('IST.445/old',     '00000000-0000-4000-8000-0000000000f1', '10000000-0000-4000-8000-000000000001', 'Old', now() - interval '60 days', null, null, null),
  ('ECN.304/ps-1',    '00000000-0000-4000-8000-0000000000b1', '10000000-0000-4000-8000-000000000002', 'PS 1', now() + interval '2 days', null, null, null);

create temp table t (k text primary key, v text);
grant all on t to public;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
insert into t select 'tok', public.calendar_feed_reset();
do $$ begin
  assert (select v from t where k = 'tok') ~ '^[A-Za-z0-9_-]{43}$', 'token is 43 url-safe characters';
  assert (select count(*) from public.calendar_feeds) = 1, 'owner sees their feed row';
  begin perform token_hash from public.calendar_feeds; assert false, 'hash readable';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

do $$ begin
  assert (select token_hash from public.calendar_feeds where owner_id = '00000000-0000-4000-8000-0000000000f1')
       = extensions.digest((select v from t where k = 'tok'), 'sha256'), 'only the SHA-256 is stored';
  assert not exists (select 1 from public.calendar_feeds where encode(token_hash, 'escape') like '%' || (select v from t where k = 'tok') || '%'),
    'the token itself is nowhere';
end $$;

set local role anon;
do $$
declare v_tok text := (select v from t where k = 'tok');
begin
  assert (select count(*) from public.calendar_feed_events(v_tok)) = 3, 'three dated items in the window, not the old one';
  assert (select array_agg(summary order by summary) from public.calendar_feed_events(v_tok))::text
       = '{"IST.445: Exam","IST.445: Paper","IST.445: Quiz 1"}', 'summaries';
  assert (select all_day from public.calendar_feed_events(v_tok) where uid = 'IST.445/paper@bb2dash') = current_date + 10, 'date-only is all-day';
  assert (select ends_at - starts_at from public.calendar_feed_events(v_tok) where uid = 'IST.445/exam@bb2dash') = interval '2 hours', 'exam has its span';
  assert (select count(*) from public.calendar_feed_events(v_tok) where course = 'ECN.304') = 0, 'never another student''s work';
  assert (select count(*) from public.calendar_feed_events('x' || substr(v_tok, 2))) = 0, 'a wrong token serves nothing';
  assert (select count(*) from public.calendar_feed_events('short')) = 0, 'a malformed token serves nothing';
  begin perform public.calendar_feed_reset(); assert false, 'anon reset';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
insert into t select 'tok2', public.calendar_feed_reset();
reset role;
set local role anon;
do $$ begin
  assert (select count(*) from public.calendar_feed_events((select v from t where k = 'tok'))) = 0, 'reset revokes the old link';
  assert (select count(*) from public.calendar_feed_events((select v from t where k = 'tok2'))) = 3, 'the new link works';
end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
do $$ begin
  assert public.calendar_feed_revoke(), 'revoke';
  assert (select count(*) from public.calendar_feed_events((select v from t where k = 'tok2'))) = 0, 'revoked link serves nothing';
end $$;
reset role;

\echo 'phase29_calendar: all assertions passed'
rollback;
