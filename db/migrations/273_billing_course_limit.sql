-- bb2dash :: db/migrations/273_billing_course_limit.sql
-- Phase 31, the billing stub (brief 127, Appendix A). Block 270-279. APPLY AFTER Phase 28's 249.
--
-- WHY. A plan's max_courses (Free: 6 a term) was a number on a card; nothing enforced it. This makes the
-- database refuse a course past the limit, whoever writes it: provision_course (Phase 27/28, the one
-- function that inserts courses today) or a signed-in user's own insert under courses_owner_all.
--
-- THE RULE.
--   * Counted per account and per TERM, not across terms: planning next term must not need this term's
--     courses deleted first, and an archived term's courses are history, not use.
--   * A course is a SUBJECT + NUMBER in that term, not a row: GEO 103's lecture and its recitation are two
--     shells (two rows, Phase 27's "GEO.103.recitation") of one course, and a student would not read
--     "6 courses" as "6 shells". A second shell of a number already there never counts.
--   * The limit is billing_entitlements(owner).max_courses (272, the one read); null is unlimited (Student,
--     Plus, Owner). A lapse to Free keeps every course already there (B-4: nothing is deleted, past the
--     limit is read-only); it only refuses the next new one.
--   * Fires on INSERT, and on an UPDATE that moves a row to another term, subject or number.
--   * Refused with SQLSTATE 23514 (check_violation), message "billing: course limit", the plan and limit
--     in DETAIL and a HINT naming /billing/plans, so a caller can tell it from any other check.
--   * Two inserts for one account and term at once cannot both pass: the trigger takes a transaction
--     advisory lock on (owner, term) before it counts.
--
-- WHO. The trigger function is SECURITY DEFINER (owned by postgres) so it counts every row of the account,
-- whatever the writer's row security shows, and so billing_entitlements' self-only check passes for any
-- caller (272). It reads courses and billing tables only, writes nothing, and is executable by no role.
--
-- Additive: one function, one trigger.

do $$
begin
  if to_regprocedure('public.billing_entitlements(uuid)') is null then
    raise exception '273: billing_entitlements(uuid) does not exist; apply 272 first';
  end if;
  if not exists (select 1 from pg_attribute where attrelid = 'public.courses'::regclass
                  and attname = 'owner_id' and not attisdropped) then
    raise exception '273: courses.owner_id does not exist; apply Phase 28 (241, through 249) first';
  end if;
end $$;

create or replace function private.billing_enforce_course_limit() returns trigger
  language plpgsql security definer set search_path = '' as $$
declare
  v_max  integer;
  v_plan text;
  v_used integer;
begin
  if tg_op = 'UPDATE'
     and new.owner_id is not distinct from old.owner_id
     and new.term_id  is not distinct from old.term_id
     and upper(new.subject) is not distinct from upper(old.subject)
     and upper(new.number)  is not distinct from upper(old.number) then
    return new;
  end if;
  if new.owner_id is null then
    return new;   -- the not-null constraint refuses it; this is not the place to say so
  end if;

  select e.max_courses, e.plan_id into v_max, v_plan from public.billing_entitlements(new.owner_id) e;
  if v_max is null then
    return new;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('billing_course_limit:' || new.owner_id::text || ':' || new.term_id, 0));

  -- Another shell of a course the account already has this term adds nothing.
  if exists (select 1 from public.courses c
              where c.owner_id = new.owner_id and c.term_id = new.term_id
                and upper(c.subject) = upper(new.subject) and upper(c.number) = upper(new.number)
                and (tg_op = 'INSERT' or (c.owner_id, c.id) is distinct from (old.owner_id, old.id))) then
    return new;
  end if;

  select count(distinct (upper(c.subject), upper(c.number))) into v_used
    from public.courses c
   where c.owner_id = new.owner_id and c.term_id = new.term_id
     and (tg_op = 'INSERT' or (c.owner_id, c.id) is distinct from (old.owner_id, old.id));

  if v_used >= v_max then
    raise exception 'billing: course limit'
      using errcode = '23514',
            detail  = format('The %s plan allows %s courses a term; %s already has %s.', v_plan, v_max, new.term_id, v_used),
            hint    = 'A paid plan has no course limit: /billing/plans';
  end if;
  return new;
end $$;

comment on function private.billing_enforce_course_limit() is
  'BEFORE INSERT/UPDATE on courses (273, Phase 31): refuses a new course (subject + number) past the '
  'account''s plan max_courses in that term (billing_entitlements). 23514 "billing: course limit".';
revoke all on function private.billing_enforce_course_limit() from public, anon, authenticated, service_role;

drop trigger if exists courses_billing_course_limit on public.courses;
create trigger courses_billing_course_limit
  before insert or update of owner_id, term_id, subject, number on public.courses
  for each row execute function private.billing_enforce_course_limit();

-- Guard: the function is reachable only through the trigger.
do $$
declare r text;
begin
  foreach r in array array['anon', 'authenticated', 'service_role'] loop
    if exists (select 1 from pg_roles where rolname = r)
       and has_function_privilege(r, 'private.billing_enforce_course_limit()', 'execute') then
      raise exception '273: % can execute billing_enforce_course_limit', r;
    end if;
  end loop;
end $$;
