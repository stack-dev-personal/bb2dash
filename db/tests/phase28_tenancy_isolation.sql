-- bb2dash :: db/tests/phase28_tenancy_isolation.sql
-- Phase 28 (tenancy, migrations 240-249): two accounts, A and B, cannot see, change,
-- reference or delete each other's rows, or Stack's.
--
-- RUN IT where 240-244 are applied and the session may write auth.users and tenancy_settings: the
-- local test database (scripts/tenancy-localdb.sh, as `postgres`) or a Supabase branch. Not on prod
-- as db_test_runner: that role cannot create accounts, by design. One transaction, rolled back.
--
-- What it proves, each as a numbered check:
--   1  sign-up gate: bridge on refuses a second account; wrong domain and missing invite refused
--   2  every owned table, read as A, holds no row whose owner is not A (generic over the catalog)
--   3  every view, read as a brand-new account C, returns nothing of A's, B's or Stack's
--   4  A cannot insert a row owned by B, nor move its own row to B
--   5  A cannot update or delete B's rows (0 rows touched)
--   6  A cannot point a child row at B's parent (composite keys, 242), and cannot tell B's id from
--      a missing one
--   7  anon reads nothing and cannot insert into bb_raw; bb_raw_put only into an open run, as the
--      run's owner; a signed-in caller only into its own run
--   8  the user-callable functions serve B for B's rows only (248); Google push and the acceptance
--      helper refuse B; term state is per account
--   9  Storage: B cannot read A's object or write into A's prefix; anon cannot write into any
--      account's prefix
--  10  catalog guards: RLS on every owned table, no anon policy in public, the definer functions
--      reachable by anon/authenticated are exactly the reviewed list
--  11  per-account keys (246): B may use A's course id, Blackboard shell id and upload hash; a new
--      account gets its default rows (settings, Workspace profile, effort weights, routines)
--  12  background jobs (247): tenant_job, acting for B, reads and writes only B's rows; the act_for
--      helpers take the owner from the job row and clear it for an unknown id; the sync runner
--      (the operator's) never claims B's sync nor lists B's files; the tick runs once per account
--  13  deleting account A deletes every row A owns and nothing of B's
--  14  search (249): search_files reads the caller's account (the operator's for the service role,
--      nothing for anon); the Workspace search and attachment read read the request's account; the
--      service role can no longer search the Workspace store with no account; Google push's desired
--      set is the operator's alone

begin;
-- The runners act as the owner for every unit (249); this one names every account itself.
select set_config('bb2dash.acting_owner', '', true);

-- ------------------------------------------------------------------------------------------
-- helpers
-- ------------------------------------------------------------------------------------------
create function pg_temp.t28_as(p_sub uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_sub::text, ''), true);
  perform set_config('request.jwt.claims',
                     case when p_sub is null then '{"role":"anon"}'
                          else json_build_object('sub', p_sub, 'role', 'authenticated')::text end, true);
end $$;

-- Run p_sql as p_role with sub p_sub: 'ok:<rows>' or '<sqlstate> <message>'.
create function pg_temp.t28_try(p_role text, p_sub uuid, p_sql text) returns text
  language plpgsql as $$
declare n bigint; v text;
begin
  perform pg_temp.t28_as(p_sub);
  execute format('set local role %I', p_role);
  begin
    execute p_sql;
    get diagnostics n = row_count;
    v := 'ok:' || n;
  exception when others then
    v := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  perform pg_temp.t28_as(null);
  return v;
end $$;

-- A scalar read as p_role / p_sub.
create function pg_temp.t28_val(p_role text, p_sub uuid, p_sql text) returns text
  language plpgsql as $$
declare v text;
begin
  perform pg_temp.t28_as(p_sub);
  execute format('set local role %I', p_role);
  begin
    execute p_sql into v;
  exception when others then
    v := 'ERR ' || sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  perform pg_temp.t28_as(null);
  return v;
end $$;

-- ------------------------------------------------------------------------------------------
-- 1. sign-up gate
-- ------------------------------------------------------------------------------------------
do $$
declare v_fail text[] := '{}';
begin
  insert into public.invite_codes (code, max_uses) values ('PHASE28TEST', 3);

  -- bridge on (as before 249, whatever this database has): a second account is refused
  update public.tenancy_settings set single_tenant_bridge = true where id;
  begin
    insert into auth.users (id, email, aud, role, raw_user_meta_data)
    values ('a28a0000-0000-4000-8000-00000000000a', 'alice28@syr.edu', 'authenticated', 'authenticated',
            '{"invite_code":"PHASE28TEST"}');
    v_fail := v_fail || 'bridge on let a second account in'::text;
  exception when insufficient_privilege then null;
  end;

  update public.tenancy_settings set single_tenant_bridge = false where id;

  begin
    insert into auth.users (id, email, aud, role, raw_user_meta_data)
    values ('a28a0000-0000-4000-8000-0000000000ee', 'eve28@gmail.com', 'authenticated', 'authenticated',
            '{"invite_code":"PHASE28TEST"}');
    v_fail := v_fail || 'a non-syr.edu email was accepted'::text;
  exception when insufficient_privilege then null;
  end;
  begin
    insert into auth.users (id, email, aud, role)
    values ('a28a0000-0000-4000-8000-0000000000ef', 'eve28@syr.edu', 'authenticated', 'authenticated');
    v_fail := v_fail || 'sign-up with no invite code was accepted'::text;
  exception when insufficient_privilege then null;
  end;
  begin
    insert into auth.users (id, email, aud, role, raw_user_meta_data)
    values ('a28a0000-0000-4000-8000-0000000000f0', 'eve29@syr.edu', 'authenticated', 'authenticated',
            '{"invite_code":"NOSUCHCODE1"}');
    v_fail := v_fail || 'sign-up with an unknown invite code was accepted'::text;
  exception when insufficient_privilege then null;
  end;

  insert into auth.users (id, email, aud, role, raw_user_meta_data) values
    ('a28a0000-0000-4000-8000-00000000000a', 'alice28@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"phase28test"}'),
    ('a28a0000-0000-4000-8000-00000000000b', 'bob28@syr.edu',   'authenticated', 'authenticated', '{"invite_code":"PHASE28TEST"}'),
    ('a28a0000-0000-4000-8000-00000000000c', 'carol28@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE28TEST"}');

  begin
    insert into auth.users (id, email, aud, role, raw_user_meta_data)
    values ('a28a0000-0000-4000-8000-0000000000f1', 'dan28@syr.edu', 'authenticated', 'authenticated',
            '{"invite_code":"PHASE28TEST"}');
    v_fail := v_fail || 'an invite code was used past max_uses'::text;
  exception when insufficient_privilege then null;
  end;

  if (select count(*) from public.profiles where id in ('a28a0000-0000-4000-8000-00000000000a',
       'a28a0000-0000-4000-8000-00000000000b', 'a28a0000-0000-4000-8000-00000000000c') and not is_operator) <> 3 then
    v_fail := v_fail || 'A, B and C did not get non-operator profiles'::text;
  end if;

  -- with the bridge off, a write that names no owner and has no user fails instead of landing as Stack
  begin
    insert into public.planner_events (kind, title, starts_at, ends_at) values ('event', 'x', now(), now() + interval '1 hour');
    v_fail := v_fail || 'bridge off: an ownerless insert did not fail'::text;
  exception when not_null_violation or unique_violation or undefined_column then null;
  end;

  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (1): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- seed: A and B each write their own rows through their own row security
-- ------------------------------------------------------------------------------------------
do $$
declare v text; u uuid; c text; s text;
begin
  foreach s in array array['a', 'b'] loop
    u := ('a28a0000-0000-4000-8000-00000000000' || s)::uuid;
    c := upper(s) || '28.101';
    foreach v in array array[
      format($q$insert into public.courses (id, term_id, bb_course_id, subject, number, section, title_bb, title_short, kind, source)
                values (%L, 'FALL26', %L, %L, '101', 'M001', 'Test', 'Test', 'lecture', 'syllabus')$q$,
             c, c || '.M001.FALL26', upper(s) || '28'),
      format($q$insert into public.assignments (id, course_id, title, type, source) values (%L, %L, 'Essay', 'paper', 'syllabus')$q$,
             c || '/essay', c),
      format($q$insert into public.assignment_progress (assignment_id, status) values (%L, 'in_progress')$q$, c || '/essay'),
      format($q$insert into public.workspace_conversations (title) values (%L)$q$, 'chat ' || s),
      format($q$insert into public.planner_events (kind, course_id, title, starts_at, ends_at)
                values ('event', %L, 'study', now(), now() + interval '1 hour')$q$, c)
    ] loop
      if pg_temp.t28_try('authenticated', u, v) not like 'ok:1' then
        raise exception 'FAIL phase28 (seed %): % -> %', s, left(v, 60), pg_temp.t28_try('authenticated', u, v);
      end if;
    end loop;
  end loop;
end $$;

-- ------------------------------------------------------------------------------------------
-- 2. every owned table, read as A, shows only A's rows; and A sees its own
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  r record; v text; v_fail text[] := '{}';
begin
  for r in select c.relname from pg_class c
            where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
              and exists (select 1 from pg_attribute x where x.attrelid = c.oid and x.attname = 'owner_id')
            order by 1 loop
    v := pg_temp.t28_val('authenticated', a,
           format('select count(*) from public.%I where owner_id is distinct from %L', r.relname, a));
    if v <> '0' and v not like 'ERR 42501%' then
      v_fail := v_fail || format('%s: %s', r.relname, v);
    end if;
  end loop;
  if pg_temp.t28_val('authenticated', a, 'select count(*) from public.courses') <> '1' then
    v_fail := v_fail || 'A does not see exactly its one course'::text;
  end if;
  if pg_temp.t28_val('authenticated', a, 'select count(*) from public.assignment_progress') <> '1' then
    v_fail := v_fail || 'A does not see exactly its one progress row'::text;
  end if;
  if pg_temp.t28_val('authenticated', a, 'select count(*) from public.profiles') <> '1' then
    v_fail := v_fail || 'A sees a profile other than its own'::text;
  end if;
  if pg_temp.t28_val('authenticated', a, 'select count(*) from public.invite_codes') not like 'ERR 42501%' then
    v_fail := v_fail || 'A can read invite_codes'::text;
  end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (2): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 3. every view, read as C (no rows of its own), returns nothing of anyone else's
-- ------------------------------------------------------------------------------------------
do $$
declare
  cc uuid := 'a28a0000-0000-4000-8000-00000000000c';
  r record; v text; v_fail text[] := '{}';
  -- aggregate status views: one row of counts over C's own (empty) rows; checked by value below
  v_status_views text[] := array['v_workspace_index_status', 'v_workspace_status'];
begin
  for r in select c.relname from pg_class c
            where c.relnamespace = 'public'::regnamespace and c.relkind in ('v', 'm') order by 1 loop
    continue when r.relname = any (v_status_views);
    v := pg_temp.t28_val('authenticated', cc, format('select count(*) from public.%I', r.relname));
    if v <> '0' and v not like 'ERR 42501%' then
      v_fail := v_fail || format('%s: %s', r.relname, v);
    end if;
  end loop;
  v := pg_temp.t28_val('authenticated', cc,
         'select concat_ws(''|'', course_units_indexed, course_files_text_pending, uploads_indexed, memory_indexed) from public.v_workspace_index_status');
  if v <> '0|0|0|0' then v_fail := v_fail || format('v_workspace_index_status: %s', v); end if;
  v := pg_temp.t28_val('authenticated', cc, 'select open_requests::text from public.v_workspace_status');
  if v <> '0' then v_fail := v_fail || format('v_workspace_status.open_requests: %s', v); end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (3): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 4 and 5. A cannot write as B, move its row to B, or touch B's rows
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  v text; v_fail text[] := '{}';
begin
  v := pg_temp.t28_try('authenticated', a, format(
         $q$insert into public.workspace_conversations (title, owner_id) values ('x', %L)$q$, b));
  if v not like '42501%' then v_fail := v_fail || format('4a insert owned by B: %s', v); end if;
  v := pg_temp.t28_try('authenticated', a, format(
         $q$update public.courses set owner_id = %L where id = 'A28.101'$q$, b));
  if v not like '42501%' then v_fail := v_fail || format('4b move own course to B: %s', v); end if;

  v := pg_temp.t28_try('authenticated', a, $q$update public.assignment_progress set status = 'submitted' where assignment_id = 'B28.101/essay'$q$);
  if v <> 'ok:0' then v_fail := v_fail || format('5a update B progress: %s', v); end if;
  v := pg_temp.t28_try('authenticated', a, $q$delete from public.courses where id = 'B28.101'$q$);
  if v <> 'ok:0' then v_fail := v_fail || format('5b delete B course: %s', v); end if;
  v := pg_temp.t28_try('authenticated', a, $q$update public.courses set title_short = 'pwned'$q$);
  if v <> 'ok:1' then v_fail := v_fail || format('5c blanket update touched other rows: %s', v); end if;
  if (select title_short from public.courses where id = 'B28.101') <> 'Test' then
    v_fail := v_fail || '5d B course changed'::text;
  end if;
  if (select count(*) from public.courses where title_short = 'pwned') <> 1 then
    v_fail := v_fail || '5e A''s blanket update reached Stack''s or B''s courses'::text;
  end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (4/5): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 6. composite keys: no child of A's may point at B's parent; B's id looks like a missing one
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  v_b text; v_none text; v text; v_fail text[] := '{}';
begin
  v_b := pg_temp.t28_try('authenticated', a,
           $q$insert into public.assignments (id, course_id, title, type, source) values ('A28.101/x', 'B28.101', 'x', 'paper', 'syllabus')$q$);
  v_none := pg_temp.t28_try('authenticated', a,
           $q$insert into public.assignments (id, course_id, title, type, source) values ('A28.101/y', 'NO.SUCH', 'x', 'paper', 'syllabus')$q$);
  if v_b not like '23503%' then v_fail := v_fail || format('6a child of B course: %s', v_b); end if;
  if split_part(v_b, ' ', 1) <> split_part(v_none, ' ', 1) then
    v_fail := v_fail || format('6b B''s id and a missing id answer differently: %s / %s', v_b, v_none);
  end if;
  v := pg_temp.t28_try('authenticated', a,
         $q$insert into public.planner_events (kind, course_id, title, starts_at, ends_at) values ('event', 'ECN.304', 'x', now(), now() + interval '1 hour')$q$);
  if v not like '23503%' then v_fail := v_fail || format('6c child of Stack course: %s', v); end if;
  v := pg_temp.t28_try('authenticated', a, format(
         $q$insert into public.workspace_messages (conversation_id, role, content, finished) values (%L, 'user', 'hi', true)$q$,
         (select id from public.workspace_conversations where title = 'chat b')));
  if v not like '23503%' and v not like '42501%' then v_fail := v_fail || format('6d message into B conversation: %s', v); end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (6): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 7. anon and bb_raw
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  run_a uuid := 'f28f0000-0000-4000-8000-00000000000a';
  v text; v_fail text[] := '{}';
begin
  insert into public.agent_requests (kind, state, run_id, claimed_at, claimed_by, owner_id)
  values ('sync', 'claimed', run_a, now(), 'phase28-test', a);

  v := pg_temp.t28_val('anon', null, 'select count(*) from public.courses');
  if v <> '0' and v not like 'ERR 42501%' then v_fail := v_fail || format('7a anon reads courses: %s', v); end if;
  v := pg_temp.t28_try('anon', null,
         format($q$insert into public.bb_raw (run_id, kind, payload) values (%L, 'calendar', '{}')$q$, run_a));
  if v not like '42501%' then v_fail := v_fail || format('7b anon direct bb_raw insert: %s', v); end if;
  v := pg_temp.t28_try('authenticated', a,
         format($q$insert into public.bb_raw (run_id, kind, payload) values (%L, 'calendar', '{}')$q$, run_a));
  if v not like '42501%' then v_fail := v_fail || format('7c signed-in direct bb_raw insert: %s', v); end if;
  v := pg_temp.t28_try('anon', null,
         $q$select public.bb_raw_put('f28f0000-0000-4000-8000-0000000000ff', 'calendar', null, '{}')$q$);
  if v not like '42501%' then v_fail := v_fail || format('7d put into an unregistered run: %s', v); end if;
  v := pg_temp.t28_try('anon', null,
         format($q$select public.bb_raw_put(%L, 'calendar', null, '{"k":1}')$q$, run_a));
  if v <> 'ok:1' then v_fail := v_fail || format('7e anon put into an open run: %s', v); end if;
  if (select owner_id from public.bb_raw where run_id = run_a and kind = 'calendar') is distinct from a then
    v_fail := v_fail || '7f the put row is not owned by the run''s owner'::text;
  end if;
  v := pg_temp.t28_try('authenticated', b,
         format($q$select public.bb_raw_put(%L, 'course', 'X', '{}')$q$, run_a));
  if v not like '42501%' then v_fail := v_fail || format('7g B puts into A''s run: %s', v); end if;
  v := pg_temp.t28_try('authenticated', a,
         format($q$select public.bb_raw_put(%L, 'course', 'A28.101.M001.FALL26', '{}')$q$, run_a));
  if v <> 'ok:1' then v_fail := v_fail || format('7h A puts into its own run: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b, format('select count(*) from public.bb_raw where run_id = %L', run_a));
  if v <> '0' then v_fail := v_fail || format('7i B reads A''s raw rows: %s', v); end if;
  update public.agent_requests set state = 'done', finished_at = now() where run_id = run_a;
  v := pg_temp.t28_try('anon', null,
         format($q$select public.bb_raw_put(%L, 'announcements', null, '{}')$q$, run_a));
  if v not like '42501%' then v_fail := v_fail || format('7j put after the run closed: %s', v); end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (7): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 8. the functions a user calls (248): the Workspace calls and Phase 27's term calls serve B for B's
--    own rows only; the operator's Google push and acceptance helper still refuse B
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  op uuid := public.app_owner();
  v text; v_fail text[] := '{}'; f text; v_doc bigint; v_conv_a uuid; v_sha text := repeat('ab', 32);
  v_op_terms text := (select string_agg(term_id || ':' || status, ',' order by term_id) from public.term_enrollments
                       where owner_id = public.app_owner());
begin
  foreach f in array array['select public.calendar_push_now()', $q$select public.inbox_accept_question('x28abc', 'x')$q$] loop
    v := pg_temp.t28_try('authenticated', b, f);
    if v not like '42501%' and v not like 'P0001%only the owner%' then v_fail := v_fail || format('%s -> %s', f, v); end if;
  end loop;

  -- A's upload and conversation: to B they do not exist, and nothing of A's changes
  insert into public.workspace_documents (kind, title, mime, byte_size, sha256, storage_key, state, owner_id)
  values ('upload', 'a.md', 'text/markdown', 1, v_sha, 'u/' || a::text || '/' || v_sha, 'failed', a) returning id into v_doc;
  select id into v_conv_a from public.workspace_conversations where title = 'chat a';
  foreach f in array array[
    format('select public.workspace_document_delete(%s, false)', v_doc),
    format($q$select public.workspace_upload_retry(%s, 'https://x', now())$q$, v_doc),
    format($q$select public.workspace_ask_with(%L, 'hi', '{}')$q$, v_conv_a)] loop
    v := pg_temp.t28_try('authenticated', b, f);
    if v like 'ok%' then v_fail := v_fail || format('B on A''s row: %s -> %s', f, v); end if;
  end loop;
  if (select state from public.workspace_documents where id = v_doc) <> 'failed' then v_fail := v_fail || 'A''s upload changed'::text; end if;
  if exists (select 1 from public.workspace_requests where conversation_id = v_conv_a) then v_fail := v_fail || 'B asked in A''s conversation'::text; end if;
  -- on its own conversation B is no longer refused as "not the owner"
  v := pg_temp.t28_try('authenticated', b, format($q$select public.workspace_ask_with(%L, 'hi', '{}')$q$,
         (select id from public.workspace_conversations where title = 'chat b')));
  if v like '42501%' then v_fail := v_fail || format('B refused on its own conversation: %s', v); end if;
  -- B's upload key is under B's prefix; A's prefix is refused
  v := pg_temp.t28_try('authenticated', b, format($q$select public.workspace_upload_register(%L, 't', 'text/markdown', 1, %L, now() + interval '1 day', null)$q$,
         v_sha, 'https://goultdzqcavefcgnifdy.supabase.co/storage/v1/object/sign/workspace-uploads/u/' || a::text || '/' || v_sha || '?token=x'));
  if v like 'ok%' then v_fail := v_fail || format('B registered under A''s prefix: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, format($q$select public.workspace_upload_register(%L, 't', 'text/markdown', 1, %L, now() + interval '1 day', null)$q$,
         v_sha, 'https://goultdzqcavefcgnifdy.supabase.co/storage/v1/object/sign/workspace-uploads/u/' || b::text || '/' || v_sha || '?token=x'));
  if v not like 'ok%' or not exists (select 1 from public.workspace_documents where owner_id = b and sha256 = v_sha) then
    v_fail := v_fail || format('B could not register its own copy of a file A also has: %s', v);
  end if;

  -- terms: B onboards and activates FALL26 for itself; the operator's term state is untouched
  v := pg_temp.t28_try('authenticated', b, $q$select public.onboard_term('FALL26', 'Fall 2026', '2026-08-24', '2026-12-18')$q$);
  if v not like 'ok%' then v_fail := v_fail || format('B onboard_term FALL26: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, $q$select public.activate_term('FALL26')$q$);
  if v not like 'ok%' then v_fail := v_fail || format('B activate_term: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b, $q$select string_agg(id || ':' || status, ',') from public.v_my_terms$q$);
  if v is distinct from 'FALL26:active' then v_fail := v_fail || format('B''s v_my_terms: %s', v); end if;
  v := pg_temp.t28_val('authenticated', a, $q$select count(*)::text from public.v_my_terms$q$);
  if v <> '0' then v_fail := v_fail || format('A sees %s terms it never onboarded', v); end if;
  if (select string_agg(term_id || ':' || status, ',' order by term_id) from public.term_enrollments where owner_id = op)
     is distinct from v_op_terms then
    v_fail := v_fail || 'B''s activate_term changed the operator''s term state'::text;
  end if;
  v := pg_temp.t28_try('authenticated', b, $q$select public.onboard_term('SPRING29', 'Spring 2029', '2029-01-10', '2029-05-01')$q$);
  if v not like '22023%calendar%' then v_fail := v_fail || format('B wrote the school calendar: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, $q$update public.terms set name = 'x' where id = 'FALL26'$q$);
  if v <> 'ok:0' and v not like '42501%' then v_fail := v_fail || format('B updated the school calendar: %s', v); end if;

  delete from public.workspace_documents where id = v_doc or (owner_id = b and sha256 = v_sha);
  delete from public.term_enrollments where owner_id = b;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (8): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 9. Storage
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  v text; v_fail text[] := '{}';
begin
  v := pg_temp.t28_try('authenticated', a, format(
         $q$insert into storage.objects (bucket_id, name) values ('bb-files', %L)$q$, a || '/A28.101/notes.pdf'));
  if v <> 'ok:1' then v_fail := v_fail || format('9a A writes its own prefix: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b, format(
         $q$select count(*) from storage.objects where bucket_id = 'bb-files' and name = %L$q$, a || '/A28.101/notes.pdf'));
  if v <> '0' then v_fail := v_fail || format('9b B reads A''s object: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, format(
         $q$insert into storage.objects (bucket_id, name) values ('bb-files', %L)$q$, a || '/A28.101/planted.pdf'));
  if v not like '42501%' then v_fail := v_fail || format('9c B writes into A''s prefix: %s', v); end if;
  v := pg_temp.t28_try('anon', null, format(
         $q$insert into storage.objects (bucket_id, name) values ('bb-files', %L)$q$, a || '/A28.101/anon.pdf'));
  if v not like '42501%' then v_fail := v_fail || format('9d anon writes into A''s prefix: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, format(
         $q$insert into storage.objects (bucket_id, name) values ('workspace-uploads', %L)$q$, 'u/' || a || '/' || repeat('a', 64)));
  if v not like '42501%' then v_fail := v_fail || format('9e B uploads into A''s workspace prefix: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, format(
         $q$insert into storage.objects (bucket_id, name) values ('workspace-uploads', %L)$q$, 'u/' || repeat('b', 64)));
  if v not like '42501%' then v_fail := v_fail || format('9f B uses the legacy operator upload name: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b,
         $q$select count(*) from storage.objects where bucket_id in ('bb-files', 'workspace-uploads')$q$);
  if v <> '0' then v_fail := v_fail || format('9g B lists objects it does not own: %s', v); end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (9): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 10. catalog guards
-- ------------------------------------------------------------------------------------------
do $$
declare v text; v_fail text[] := '{}';
begin
  select string_agg(c.relname, ', ') into v from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and not c.relrowsecurity;
  if v is not null then v_fail := v_fail || format('RLS off: %s', v); end if;

  select string_agg(tablename || '.' || policyname, ', ') into v from pg_policies
   where schemaname = 'public' and 'anon' = any (roles);
  if v is not null then v_fail := v_fail || format('anon policies: %s', v); end if;

  -- definer functions anon or authenticated can call: only reviewed ones. Phase 28's must all be
  -- there; a later phase's are allowed once reviewed here (each acts on auth.uid() only, or refuses
  -- 42501 unless its user argument is auth.uid()):
  --   Phase 30 (260-264): ai_settings_set_mode, ai_settings_view, ai_usage_month, user_secret_revoke
  --   Phase 29 (250-254), reviewed 2026-12-10 at a65690b: bb_credential_put, bb_disconnect,
  --     bb_ingest_request, bb_login_submit_code, bb_signin_request, calendar_feed_reset,
  --     calendar_feed_revoke (each on auth.uid()'s rows only, refusing 42501 without one), and
  --     calendar_feed_events, which anon may call too: the 43-character feed token is the capability,
  --     stored as a sha256 hash, and the rows are that token's owner's only (an unknown token: none)
  select string_agg(p.proname, ', ' order by p.proname) into v from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prosecdef
     and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))
     and p.proname <> all (array['app_owner', 'bb_raw_put', 'calendar_push_now', 'inbox_accept_question',
                                 'workspace_ask_with', 'workspace_document_delete', 'workspace_upload_register',
                                 'workspace_upload_retry', 'search_files', 'materials_text', 'materials_courses',
                                 'ai_settings_set_mode', 'ai_settings_view', 'ai_usage_month', 'user_secret_revoke',
                                 'bb_credential_put', 'bb_disconnect', 'bb_ingest_request', 'bb_login_submit_code',
                                 'bb_signin_request', 'calendar_feed_reset', 'calendar_feed_revoke',
                                 'calendar_feed_events']);
  if v is not null then
    v_fail := v_fail || format('unreviewed definer functions reachable by users: %s', v);
  end if;
  select string_agg(x, ', ') into v
    from unnest(array['app_owner', 'bb_raw_put', 'calendar_push_now', 'inbox_accept_question', 'workspace_ask_with',
                      'workspace_document_delete', 'workspace_upload_register', 'workspace_upload_retry',
                      'search_files', 'materials_text', 'materials_courses']) x
   where not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = x
                       and p.prosecdef and has_function_privilege('authenticated', p.oid, 'execute'));
  if v is not null then
    v_fail := v_fail || format('Phase 28''s user-callable definer functions missing: %s', v);
  end if;
  select string_agg(p.proname, ', ' order by p.proname) into v from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prosecdef and has_function_privilege('anon', p.oid, 'execute');
  if v is distinct from 'bb_raw_put' and v is distinct from 'bb_raw_put, calendar_feed_events' then
    v_fail := v_fail || format('definer functions anon can call: %s', v);
  end if;

  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (10): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 11. per-account keys (246) and a new account's default rows
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  op uuid := public.app_owner();
  v text; v_fail text[] := '{}'; s text; t text;
begin
  -- B names a course, an assignment and a Blackboard shell exactly as A did
  foreach v in array array[
    $q$insert into public.courses (id, term_id, bb_course_id, subject, number, section, title_bb, title_short, kind, source)
       values ('A28.101', 'FALL26', 'A28.101.M001.FALL26', 'A28', '101', 'M001', 'Twin', 'Twin', 'lecture', 'syllabus')$q$,
    $q$insert into public.assignments (id, course_id, title, type, source) values ('A28.101/essay', 'A28.101', 'Essay', 'paper', 'syllabus')$q$,
    $q$insert into public.assignment_progress (assignment_id, status) values ('A28.101/essay', 'planned')
       on conflict (owner_id, assignment_id) do update set status = 'planned'$q$
  ] loop
    if pg_temp.t28_try('authenticated', b, v) not like 'ok:1' then
      v_fail := v_fail || format('B %s -> %s', left(v, 50), pg_temp.t28_try('authenticated', b, v));
    end if;
  end loop;
  -- A's row is untouched by B's upsert on the same key
  select status::text into t from public.assignment_progress where owner_id = a and assignment_id = 'A28.101/essay';
  if t is distinct from 'in_progress' then v_fail := v_fail || format('A''s progress became %s', t); end if;
  -- the default rows: one settings row and one profile each; the operator's effort weights and routines
  foreach s in array array['a', 'b'] loop
    v := pg_temp.t28_val('authenticated', ('a28a0000-0000-4000-8000-00000000000' || s)::uuid,
           'select concat_ws(''|'', (select count(*) from public.app_settings), (select count(*) from public.workspace_profile),
                   (select count(*) from public.effort_base), (select count(*) from public.workspace_routines))');
    t := concat_ws('|', 1, 1, (select count(*) from public.effort_base where owner_id = op),
                   (select count(*) from public.workspace_routines where owner_id = op));
    if v is distinct from t then v_fail := v_fail || format('%s default rows %s, expected %s', s, v, t); end if;
  end loop;
  -- leave B as check 12 expects it: one course
  perform pg_temp.t28_try('authenticated', b, $q$delete from public.courses where id = 'A28.101'$q$);
  if (select count(*) from public.courses where owner_id = b) <> 1 then v_fail := v_fail || 'B''s twin course stayed'::text; end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (11): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 12. background jobs run under row security for the account they act for (247)
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  r record; v text; v_fail text[] := '{}'; v_req bigint; v_file bigint; v_wreq bigint; v_conv uuid;
begin
  -- 12a. as tenant_job acting for B: no owned table shows a row that is not B's
  perform set_config('bb2dash.acting_owner', b::text, true);
  for r in select c.relname from pg_class c
            where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
              and exists (select 1 from pg_attribute x where x.attrelid = c.oid and x.attname = 'owner_id')
            order by 1 loop
    v := pg_temp.t28_val('tenant_job', null,
           format('select count(*) from public.%I where owner_id is distinct from %L', r.relname, b));
    -- no grant at all (42501) fails closed: a table no job function reads (e.g. Phase 31's billing
    -- writes, postgres-owned definer functions called by service_role only)
    if v <> '0' and v not like 'ERR 42501%' then
      v_fail := v_fail || format('12a %s shows %s rows not B''s', r.relname, v);
    end if;
  end loop;
  if pg_temp.t28_val('tenant_job', null, 'select count(*) from public.courses') <> '1' then
    v_fail := v_fail || '12a tenant_job acting for B does not see B''s one course'::text;
  end if;
  -- 12b. its inserts are stamped B; a row for A is refused; A's rows cannot be touched
  perform set_config('bb2dash.acting_owner', b::text, true);
  v := pg_temp.t28_try('tenant_job', null, $q$insert into public.planner_events (kind, title, starts_at, ends_at)
                                             values ('event', 'job wrote this', now(), now() + interval '1 hour')$q$);
  if v <> 'ok:1' or not exists (select 1 from public.planner_events where title = 'job wrote this' and owner_id = b) then
    v_fail := v_fail || format('12b insert as B: %s', v);
  end if;
  perform set_config('bb2dash.acting_owner', b::text, true);
  v := pg_temp.t28_try('tenant_job', null, format($q$insert into public.planner_events (kind, title, starts_at, ends_at, owner_id)
                                                    values ('event', 'for A', now(), now() + interval '1 hour', %L)$q$, a));
  if v not like '42501%' then v_fail := v_fail || format('12b insert for A as B: %s', v); end if;
  perform set_config('bb2dash.acting_owner', b::text, true);
  v := pg_temp.t28_try('tenant_job', null, $q$update public.courses set title_short = 'x' where id = 'A28.101'$q$);
  if v <> 'ok:0' then v_fail := v_fail || format('12b update of A''s course as B: %s', v); end if;
  -- 12c. with no account acting, a job sees nothing (bridge off)
  perform set_config('bb2dash.acting_owner', '', true);
  if pg_temp.t28_val('tenant_job', null, 'select count(*) from public.courses') <> '0' then
    v_fail := v_fail || '12c tenant_job with no account sees courses'::text;
  end if;

  -- 12d. the helpers: the owner comes from the job row; an unknown id clears it
  insert into public.agent_requests (kind, scope, state, params, note, owner_id)
  values ('sync', 'all', 'queued', '{}'::jsonb, 'phase28 B sync', b) returning id into v_req;
  perform set_config('bb2dash.acting_owner', a::text, true);
  perform private.act_for_request(v_req);
  if current_setting('bb2dash.acting_owner', true) <> b::text then v_fail := v_fail || '12d act_for_request did not act for B'::text; end if;
  perform private.act_for_request(-1);
  if coalesce(current_setting('bb2dash.acting_owner', true), '') <> '' then v_fail := v_fail || '12d an unknown request kept an account'::text; end if;
  perform private.act_for_run('f28f0000-0000-4000-8000-0000000000ff');
  if coalesce(current_setting('bb2dash.acting_owner', true), '') <> '' then v_fail := v_fail || '12d an unknown run kept an account'::text; end if;

  -- 12e. the sync runner is the operator's: B's queued sync is not offered, B's file is not listed
  insert into public.bb_files (course_id, file_name, source_url, bb_course_id, owner_id)
  values ('B28.101', 'b.pdf', 'https://blackboard.syracuse.edu/bbcswebdav/b28/b.pdf', 'B28.101.M001.FALL26', b) returning id into v_file;
  perform set_config('bb2dash.acting_owner', '', true);
  v := pg_temp.t28_val('sync_runner', null, format('select count(*) from public.sync_next() n where n.id = %s', v_req));
  if v <> '0' then v_fail := v_fail || format('12e sync_next offered B''s sync: %s', v); end if;
  v := pg_temp.t28_val('sync_runner', null, format('select count(*) from public.sync_file_worklist() w where w.id = %s', v_file));
  if v <> '0' then v_fail := v_fail || format('12e sync_file_worklist listed B''s file: %s', v); end if;
  v := pg_temp.t28_val('sync_runner', null, format('select public.sync_claim(%s)::text', v_req));
  if v <> 'false' then v_fail := v_fail || format('12e sync_claim took B''s sync: %s', v); end if;

  -- 12g (249). an embedding the service role writes with no account acting takes its text row's owner
  insert into public.bb_file_text (file_id, unit_kind, unit_no, text, owner_id)
  values (v_file, 'page', 1, 'b text', b);
  perform set_config('bb2dash.acting_owner', '', true);
  v := pg_temp.t28_try('service_role', null, format($q$insert into public.bb_text_embeddings (text_id, part_no, model, embedding)
         select t.id, 1, 'gte-small', array_fill(0.01::real, array[384])::extensions.vector
           from public.bb_file_text t where t.file_id = %s$q$, v_file));
  if v <> 'ok:1' or not exists (select 1 from public.bb_text_embeddings e join public.bb_file_text t on t.id = e.text_id
                                 where t.file_id = v_file and e.owner_id = b) then
    v_fail := v_fail || format('12g service-role embedding did not take B''s owner: %s', v);
  end if;
  -- 12h (249). the apply worker's reads act for the account whose request it holds, and for nobody otherwise
  if public.inbox_apply_act() is not null then v_fail := v_fail || '12h inbox_apply_act acted with no request held'::text; end if;
  update public.agent_requests set kind = 'inbox_feedback', state = 'claimed', claimed_by = 'inbox-apply-runner' where id = v_req;
  if public.inbox_apply_act() is distinct from b then v_fail := v_fail || '12h inbox_apply_act did not act for B'::text; end if;
  perform set_config('bb2dash.acting_owner', '', true);

  -- 12i (231 in 247). a locked shell in B's crawl marks B's course locked and never A's, though both
  -- courses carry the same Blackboard shell id
  update public.courses set bb_id = '_t28_shell' where id in ('A28.101', 'B28.101');
  insert into public.bb_raw (run_id, bb_course_id, kind, payload, owner_id)
  values ('f28f0000-0000-4000-8000-0000000000b1', '_t28_shell', 'course_locked', '{"locked": true}'::jsonb, b);
  insert into public.agent_requests (kind, scope, state, params, note, run_id, owner_id)
  values ('sync', 'all', 'claimed', '{}'::jsonb, 'phase28 B locked crawl', 'f28f0000-0000-4000-8000-0000000000b1', b);
  v := public.bind_expected_courses('f28f0000-0000-4000-8000-0000000000b1')::text;
  if (v::jsonb ->> 'locked') is distinct from '1' then v_fail := v_fail || format('12i bind_expected_courses for B: %s', v); end if;
  if (select bb_access from public.courses where owner_id = b and id = 'B28.101') is distinct from 'locked'
     or (select bb_access from public.courses where owner_id = a and id = 'A28.101') is not null then
    v_fail := v_fail || '12i a locked shell in B''s crawl did not mark B''s course alone'::text;
  end if;
  update public.courses set bb_id = null, bb_access = null, bb_access_at = null where id in ('A28.101', 'B28.101');
  delete from public.agent_requests where run_id = 'f28f0000-0000-4000-8000-0000000000b1';
  delete from public.bb_raw where run_id = 'f28f0000-0000-4000-8000-0000000000b1';
  perform set_config('bb2dash.acting_owner', '', true);

  -- 12j (232 in 248). B's memberships naming a term nobody has: the calendar gains it (season dates,
  -- estimated, its name from the code, not from the crawl), B alone is enrolled and gets the course
  insert into public.bb_raw (run_id, bb_course_id, kind, payload, owner_id)
  values ('f28f0000-0000-4000-8000-0000000000b2', null, 'memberships', jsonb_build_object('results', jsonb_build_array(
            jsonb_build_object('id', '_928001_1', 'name', 'IST.901.M001.SPRING98.Twin Shell', 'role', 'S',
                               'termName', 'Not A Term Name'))), b);
  insert into public.agent_requests (kind, scope, state, params, note, run_id, owner_id)
  values ('sync', 'all', 'claimed', '{}'::jsonb, 'phase28 B memberships', 'f28f0000-0000-4000-8000-0000000000b2', b);
  v := public.onboard_from_memberships('f28f0000-0000-4000-8000-0000000000b2')::text;
  if v::jsonb ->> 'terms_created' is distinct from '1' or v::jsonb ->> 'courses_created' is distinct from '1' then
    v_fail := v_fail || format('12j onboard_from_memberships for B: %s', v);
  end if;
  if not exists (select 1 from public.terms where id = 'SPRING98' and name = 'Spring 2098' and dates_estimated
                    and start_date = date '2098-01-12') then
    v_fail := v_fail || '12j the calendar row for SPRING98 is not the season estimate'::text;
  end if;
  if (select string_agg(owner_id::text, ',') from public.term_enrollments where term_id = 'SPRING98') is distinct from b::text
     or (select string_agg(owner_id::text, ',') from public.courses where bb_id = '_928001_1') is distinct from b::text then
    v_fail := v_fail || '12j SPRING98 or its course went to an account other than B'::text;
  end if;
  delete from public.courses where bb_id = '_928001_1';
  delete from public.term_enrollments where term_id = 'SPRING98';
  delete from public.terms where id = 'SPRING98';
  delete from public.agent_requests where run_id = 'f28f0000-0000-4000-8000-0000000000b2';
  delete from public.bb_raw where run_id = 'f28f0000-0000-4000-8000-0000000000b2';
  perform set_config('bb2dash.acting_owner', '', true);

  -- 12f. the tick runs once for each account
  v := (public.transform_tick() ->> 'accounts');
  if v::int <> (select count(*) from public.profiles) then v_fail := v_fail || format('12f tick accounts %s', v); end if;

  delete from public.planner_events where title = 'job wrote this';
  delete from public.bb_text_embeddings e using public.bb_file_text t where t.id = e.text_id and t.file_id = v_file;
  delete from public.bb_file_text where file_id = v_file;
  delete from public.bb_files where id = v_file;
  delete from public.agent_requests where id = v_req;
  perform set_config('bb2dash.acting_owner', '', true);
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (12): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 14. search reads one account (249)
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  v text; v_fail text[] := '{}'; v_fa bigint; v_fb bigint; v_conv uuid; v_wreq bigint;
  c_emb constant text := 'array_fill(0.01::real, array[384])::extensions.vector';
begin
  perform set_config('bb2dash.acting_owner', '', true);
  insert into public.bb_files (file_name, source_url, bb_course_id, owner_id)
  values ('a14.pdf', 'https://blackboard.syracuse.edu/bbcswebdav/t14/a.pdf', 'T14.101.M001.FALL26', a) returning id into v_fa;
  insert into public.bb_files (file_name, source_url, bb_course_id, owner_id)
  values ('b14.pdf', 'https://blackboard.syracuse.edu/bbcswebdav/t14/b.pdf', 'T14.101.M001.FALL26', b) returning id into v_fb;
  insert into public.bb_file_text (file_id, unit_kind, unit_no, text, owner_id)
  values (v_fa, 'page', 1, 'zebrafish habitat notes for A', a), (v_fb, 'page', 1, 'zebrafish habitat notes for B', b);
  insert into public.bb_text_embeddings (text_id, part_no, model, embedding, owner_id)
  select t.id, 1, 'gte-small', array_fill(0.01::real, array[384])::extensions.vector, t.owner_id
    from public.bb_file_text t where t.file_id in (v_fa, v_fb);

  -- 14a. a signed-in caller finds its own file and never the other account's, in every mode
  v := pg_temp.t28_val('authenticated', b, format(
         $q$select string_agg(r->>'file_id', ',') from public.search_files('fts', 'zebrafish') r$q$));
  if v is distinct from v_fb::text then v_fail := v_fail || format('14a fts as B: %s', v); end if;
  v := pg_temp.t28_val('authenticated', a, format(
         $q$select string_agg(distinct r->>'file_id', ',') from public.search_files('hybrid', 'zebrafish', %s) r$q$, c_emb));
  if v is distinct from v_fa::text then v_fail := v_fail || format('14a hybrid as A: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b, format(
         $q$select string_agg(distinct r->>'file_id', ',') from public.search_files('vector', null, %s) r
             where (r->>'file_id')::bigint in (%s, %s)$q$, c_emb, v_fa, v_fb));
  if v is distinct from v_fb::text then v_fail := v_fail || format('14a vector as B: %s', v); end if;
  -- 14b. the service role reads the operator's files only; anon is refused
  v := pg_temp.t28_val('service_role', null, format(
         $q$select count(*) from public.search_files('hybrid', 'zebrafish', %s) r
             where (r->>'file_id')::bigint in (%s, %s)$q$, c_emb, v_fa, v_fb));
  if v <> '0' then v_fail := v_fail || format('14b service role found A''s or B''s file: %s', v); end if;
  v := pg_temp.t28_try('anon', null, $q$select count(*) from public.search_files('fts', 'zebrafish')$q$);
  if v not like '42501%' then v_fail := v_fail || format('14b anon: %s', v); end if;

  -- 14b2. the materials server's point reads: the same rule
  v := pg_temp.t28_val('authenticated', b, format($q$select count(*) from public.materials_text(%s)$q$,
         (select id from public.bb_file_text where file_id = v_fa)));
  if v <> '0' then v_fail := v_fail || format('14b2 B read A''s text unit: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b, format($q$select (r->'bb_files'->>'id') from public.materials_text(%s) r$q$,
         (select id from public.bb_file_text where file_id = v_fb)));
  if v is distinct from v_fb::text then v_fail := v_fail || format('14b2 B did not read its own unit: %s', v); end if;
  v := pg_temp.t28_val('service_role', null, format($q$select count(*) from public.materials_text(%s)$q$,
         (select id from public.bb_file_text where file_id = v_fb)));
  if v <> '0' then v_fail := v_fail || format('14b2 service role read B''s text unit: %s', v); end if;
  v := pg_temp.t28_val('authenticated', b, $q$select string_agg(r->>'id', ',') from public.materials_courses() r$q$);
  if v is distinct from (select string_agg(id, ',' order by id) from public.courses where owner_id = b) then
    v_fail := v_fail || format('14b2 B''s course list: %s', v);
  end if;
  v := pg_temp.t28_val('service_role', null, format($q$select count(*) from public.materials_courses() r
         where r->>'id' in (select id from public.courses where owner_id in (%L, %L))
           and not exists (select 1 from public.courses o where o.id = r->>'id' and o.owner_id = public.app_owner())$q$, a, b));
  if v <> '0' then v_fail := v_fail || format('14b2 service role listed A''s or B''s courses: %s', v); end if;

  -- 14c. the Workspace search and attachment read read the request's account
  insert into public.workspace_conversations (title, owner_id) values ('chat 14', b) returning id into v_conv;
  v := pg_temp.t28_try('authenticated', b, format($q$select public.workspace_ask_with(%L, 'zebrafish?', '{}')$q$, v_conv));
  select id into v_wreq from public.workspace_requests where conversation_id = v_conv;
  if v_wreq is null then v_fail := v_fail || format('14c B could not ask: %s', v); end if;
  v := pg_temp.t28_val('service_role', null, format(
         $q$select string_agg(distinct file_id::text, ',') from public.workspace_search_for_request(%s, 'zebrafish', %s, array['material'])
             where file_id in (%s, %s)$q$, v_wreq, c_emb, v_fa, v_fb));
  if v is distinct from v_fb::text then v_fail := v_fail || format('14c Workspace search for B''s request: %s', v); end if;
  v := pg_temp.t28_val('service_role', null, format(
         $q$select public.workspace_attachment_read_for_request(%s, 'file', %s, 1000) ->> 'state'$q$, v_wreq, v_fa));
  if v is distinct from 'missing' then v_fail := v_fail || format('14c B''s request read A''s file: %s', v); end if;
  v := pg_temp.t28_val('service_role', null, format(
         $q$select public.workspace_attachment_read_for_request(%s, 'file', %s, 1000) ->> 'units_total'$q$, v_wreq, v_fb));
  if v is distinct from '1' then v_fail := v_fail || format('14c B''s request did not read B''s file: %s', v); end if;
  v := pg_temp.t28_val('service_role', null, format(
         $q$select count(*) from public.workspace_search_for_request(-1, 'zebrafish', %s, array['material'])
             where file_id in (%s, %s)$q$, c_emb, v_fa, v_fb));
  if v <> '0' then v_fail := v_fail || format('14c an unknown request found files: %s', v); end if;
  -- 14d. no account, no Workspace search
  v := pg_temp.t28_try('service_role', null, format(
         $q$select count(*) from public.workspace_search('zebrafish', %s)$q$, c_emb));
  if v not like '42501%' then v_fail := v_fail || format('14d service role searched the Workspace store: %s', v); end if;
  v := pg_temp.t28_try('service_role', null, format(
         $q$select public.workspace_attachment_read('file', %s, 1000)$q$, v_fa));
  if v not like '42501%' then v_fail := v_fail || format('14d service role read an attachment: %s', v); end if;

  -- 14e. Google push's desired set is the operator's alone (F-3)
  insert into public.planner_events (kind, title, starts_at, ends_at, owner_id)
  values ('event', 'push14 B', now() + interval '1 day', now() + interval '1 day 1 hour', b),
         ('event', 'push14 op', now() + interval '1 day', now() + interval '1 day 1 hour', public.app_owner());
  v := pg_temp.t28_val('service_role', null,
         $q$select string_agg(title, ',' order by title) from public.calendar_push_desired() where title like 'push14%'$q$);
  if v is distinct from 'push14 op' then v_fail := v_fail || format('14e the push''s desired set: %s', v); end if;
  v := pg_temp.t28_try('authenticated', b, 'select count(*) from public.calendar_push_desired()');
  if v not like '42501%' then v_fail := v_fail || format('14e B called the push''s desired set: %s', v); end if;
  delete from public.planner_events where title like 'push14%';

  perform set_config('bb2dash.acting_owner', '', true);
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (14): %', array_to_string(v_fail, '; '); end if;
end $$;

-- ------------------------------------------------------------------------------------------
-- 13. deleting A deletes everything A owns and nothing else
-- ------------------------------------------------------------------------------------------
do $$
declare
  a uuid := 'a28a0000-0000-4000-8000-00000000000a';
  b uuid := 'a28a0000-0000-4000-8000-00000000000b';
  r record; n bigint; v_fail text[] := '{}'; v_b_before bigint; v_b_after bigint;
begin
  select count(*) into v_b_before from public.courses where owner_id = b;
  delete from auth.users where id = a;
  for r in select c.relname from pg_class c
            where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
              and exists (select 1 from pg_attribute x where x.attrelid = c.oid and x.attname = 'owner_id') loop
    execute format('select count(*) from public.%I where owner_id = %L', r.relname, a) into n;
    if n > 0 then v_fail := v_fail || format('%s keeps %s rows of A', r.relname, n); end if;
  end loop;
  select count(*) into v_b_after from public.courses where owner_id = b;
  if v_b_after <> v_b_before or v_b_after <> 1 then v_fail := v_fail || 'B lost rows'::text; end if;
  if exists (select 1 from public.profiles where id = a) then v_fail := v_fail || 'A''s profile survived'::text; end if;
  if cardinality(v_fail) > 0 then raise exception 'FAIL phase28 (13): %', array_to_string(v_fail, '; '); end if;
end $$;

select 'phase28_tenancy_isolation: PASS' as result;

rollback;
