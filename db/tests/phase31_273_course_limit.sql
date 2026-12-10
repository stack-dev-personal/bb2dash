-- bb2dash :: db/tests/phase31_273_course_limit.sql  (Phase 31, brief 127 Appendix A)
-- The plan course limit (273): per account, per term, counted by subject + number; refused with 23514
-- "billing: course limit"; a paid plan or a comp is unlimited; a lapse keeps what is there.
-- Needs 270-273 on top of Phase 28 (240-249). Locally:
--   EXTRA="db/migrations/270_*.sql db/migrations/271_*.sql db/migrations/272_*.sql db/migrations/273_*.sql" \
--     scripts/tenancy-localdb/up.sh && scripts/tenancy-localdb/test.sh db/tests/phase31_273_course_limit.sql
-- One transaction, rolled back. Runs as a superuser (or db_test_runner).

begin;

do $$
begin
  if to_regclass('public.tenancy_settings') is not null then
    update public.tenancy_settings set single_tenant_bridge = false where id;
    insert into public.invite_codes (code, max_uses, note) values ('PHASE31LIMIT', 2, 'db/tests/phase31_273_course_limit.sql');
    execute $i$insert into auth.users (id, email, raw_user_meta_data) values
      ('00000000-0000-4000-8000-0000000003a1', 'p31.limit.a@syr.edu', '{"invite_code":"PHASE31LIMIT"}'),
      ('00000000-0000-4000-8000-0000000003b1', 'p31.limit.b@syr.edu', '{"invite_code":"PHASE31LIMIT"}')$i$;
  else
    insert into auth.users (id, email) values
      ('00000000-0000-4000-8000-0000000003a1', 'p31.limit.a@syr.edu'),
      ('00000000-0000-4000-8000-0000000003b1', 'p31.limit.b@syr.edu');
  end if;
  insert into public.terms (id, name, start_date, end_date) values
    ('P31TA', 'Phase 31 test term A', '2031-01-10', '2031-05-10'),
    ('P31TB', 'Phase 31 test term B', '2031-08-25', '2031-12-15');
  -- B is comped on Plus (unlimited); A has nothing, so A is on Free (6 a term).
  insert into public.billing_grants (owner_id, plan_id, reason)
  values ('00000000-0000-4000-8000-0000000003b1', 'plus', 'phase31_273 test');
end $$;

-- A helper for this transaction only: one course row, written as the superuser with the owner named.
create function pg_temp.p31_course(p_owner uuid, p_term text, p_id text, p_subject text, p_number text)
returns void language sql as $f$
  insert into public.courses (owner_id, id, term_id, bb_course_id, subject, number, section, title_bb, title_short)
  values (p_owner, p_id, p_term, p_id || '.M001.' || p_term, p_subject, p_number, 'M001', p_id, p_id)
$f$;

do $$
declare
  a constant uuid := '00000000-0000-4000-8000-0000000003a1';
  b constant uuid := '00000000-0000-4000-8000-0000000003b1';
  i int;
  v_state text; v_msg text; v_detail text;
begin
  if (select max_courses from public.billing_entitlements(a)) is distinct from 6 then
    raise exception 'setup: A should be on Free with 6 courses a term';
  end if;

  -- T1: six courses in term A pass.
  for i in 1..6 loop
    perform pg_temp.p31_course(a, 'P31TA', 'TST.' || (100 + i), 'TST', (100 + i)::text);
  end loop;

  -- T2: the seventh is refused, 23514, with the plan and the count in DETAIL.
  begin
    perform pg_temp.p31_course(a, 'P31TA', 'TST.107', 'TST', '107');
    raise exception 'T2: a seventh course on Free was accepted';
  exception when check_violation then
    get stacked diagnostics v_msg = message_text, v_detail = pg_exception_detail;
    if v_msg <> 'billing: course limit' or v_detail not like '%free%6%P31TA%6%' then
      raise exception 'T2: wrong refusal: % / %', v_msg, v_detail;
    end if;
  end;

  -- T3: a second shell of a number already there (a recitation) adds no course; lower case too.
  perform pg_temp.p31_course(a, 'P31TA', 'TST.101.recitation', 'tst', '101');

  -- T4: the limit is per term: term B is empty for A.
  perform pg_temp.p31_course(a, 'P31TB', 'TST.201', 'TST', '201');

  -- T5: moving a course from term B into the full term A is refused; editing a full term's row is not.
  begin
    update public.courses set term_id = 'P31TA' where owner_id = a and id = 'TST.201';
    raise exception 'T5: moving a course into a full term was accepted';
  exception when check_violation then null;
  end;
  update public.courses set title_short = 'renamed' where owner_id = a and id = 'TST.101';
  -- renumbering a course in place to another new number keeps the count at 6, so it passes
  update public.courses set number = '199' where owner_id = a and id = 'TST.106';

  -- T6: B, comped on Plus, has no limit; and B's rows never count against A: with 8 of B's in term B,
  -- A (1 there) still adds a second.
  for i in 1..8 loop
    perform pg_temp.p31_course(b, 'P31TA', 'TST.' || (100 + i), 'TST', (100 + i)::text);
    perform pg_temp.p31_course(b, 'P31TB', 'OTH.' || (300 + i), 'OTH', (300 + i)::text);
  end loop;
  perform pg_temp.p31_course(a, 'P31TB', 'TST.202', 'TST', '202');

  -- T7: A on Student (unlimited), then a lapse to Free.
  insert into public.billing_grants (owner_id, plan_id, reason) values (a, 'student', 'phase31_273 T7');
  perform pg_temp.p31_course(a, 'P31TA', 'TST.107', 'TST', '107');
  perform pg_temp.p31_course(a, 'P31TA', 'TST.108', 'TST', '108');
  delete from public.billing_grants where owner_id = a;
  if (select count(*) from public.courses where owner_id = a and term_id = 'P31TA') <> 9 then
    raise exception 'T7: a lapse must keep every course (expected 9 rows)';
  end if;
  begin
    perform pg_temp.p31_course(a, 'P31TA', 'TST.109', 'TST', '109');
    raise exception 'T7: a new course past the limit after a lapse was accepted';
  exception when check_violation then null;
  end;
end $$;

-- T8 (Phase 28's row security in place): A signed in, inserting under courses_owner_all, is refused too,
-- although A's own row security is what the insert runs under.
do $$
begin
  if not exists (select 1 from pg_policies where tablename = 'courses' and policyname = 'courses_owner_all') then
    return;
  end if;
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000003a1","role":"authenticated"}', true);
  execute 'set local role authenticated';
  begin
    insert into public.courses (owner_id, id, term_id, bb_course_id, subject, number, section, title_bb, title_short)
    values ('00000000-0000-4000-8000-0000000003a1', 'TST.110', 'P31TB', 'TST.110.M001.P31TB', 'TST', '110', 'M001', 'x', 'x');
    -- term B holds 2 of A's courses, so this one passes
  end;
  insert into public.courses (owner_id, id, term_id, bb_course_id, subject, number, section, title_bb, title_short)
  select '00000000-0000-4000-8000-0000000003a1', 'TST.2' || g, 'P31TB', 'TST.2' || g || '.M001.P31TB', 'TST', '2' || g, 'M001', 'x', 'x'
    from generate_series(11, 13) g;   -- 6 in term B now
  begin
    insert into public.courses (owner_id, id, term_id, bb_course_id, subject, number, section, title_bb, title_short)
    values ('00000000-0000-4000-8000-0000000003a1', 'TST.299', 'P31TB', 'TST.299.M001.P31TB', 'TST', '299', 'M001', 'x', 'x');
    raise exception 'T8: a signed-in seventh course was accepted';
  exception when check_violation then null;
  end;
  execute 'reset role';
end $$;

-- T9: the trigger function is callable by no client role.
do $$
begin
  if has_function_privilege('authenticated', 'private.billing_enforce_course_limit()', 'execute')
     or has_function_privilege('service_role', 'private.billing_enforce_course_limit()', 'execute') then
    raise exception 'T9: a client role can execute the trigger function';
  end if;
end $$;

select 'phase31_273_course_limit: PASS' as result;
rollback;
