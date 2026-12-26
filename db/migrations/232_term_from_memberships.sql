-- bb2dash :: db/migrations/232_term_from_memberships.sql
-- Sprint 4, Phase 27 (new-semester onboarding; intake 122). Block 230-239. Follows 231.
--
-- WHY. Stack (2026-12-17): "I shouldn't need to enter anything." Blackboard's memberships list, which
-- every sync already stores, names each shell `SUBJ.NUM.SECTION.TERMCODE.Title` and its term
-- ("Spring 2027"). That is enough to stand a new term up with its courses, with no typing:
--   the term:    code (SPRING27) and name (Spring 2027), from the shells and the membership's termName;
--   a course:    subject, number, section and title from the shell's name, its Blackboard id from the
--                membership, so it is bound at once.
-- What the list does not carry: the term's dates (estimated here from the season and marked so; they
-- only widen the calendar read), credits, meeting times and rooms (optional), and lecture vs lab (every
-- shell is entered as its own course, kind 'lecture').
--
-- WHAT
--   1. terms.dates_estimated (false for every term a person entered). A trigger clears it whenever a
--      person or a function changes the dates without setting it themselves.
--   2. bb_term_ordinal(code): WINTER27 -> 20270 (the January intersession, after FALL26), SPRING27 -> 20271,
--      SUMMER27 -> 20272, FALL26 -> 20263; null for any other season, so an unknown code is never
--      mistaken for a new term.
--   3. onboard_from_memberships(p_run_id), SECURITY DEFINER, called first by bind_expected_courses:
--        a. A term newer than every term bb2dash knows (by ordinal), named by at least one student
--           membership of the run, is created PLANNED, dates estimated. With no term at all, only the
--           newest one is. Older terms (last spring, the years before) are never created, and an
--           archived or existing term is never touched.
--        b. For each student membership whose shell belongs to a PLANNED term and resolves to no course:
--           an expected course carrying its code (entered by hand) is bound to it; otherwise a course
--           is created from the shell (provision_course's id rule) and bound at once (source
--           'blackboard'). The active term is left as it was: a shell there that matches no course still
--           raises stage_courses' question.
--      Returns {terms_created, courses_created, bound}.
--   4. bind_expected_courses: 231's body (md5 f3f812b0ccebb8792da5819105c8ce7a, checked below) with
--      onboard_from_memberships called first and its counts merged into the stage's counts.
--   5. A guard block.
--
-- Rollover (activate_term) stays a press: archiving the old term stops its crawl, and its last grades
-- may still be posting.
--
-- Additive: one column with a default, one trigger, two functions added, one body replaced in place.

do $$
begin
  if to_regprocedure('public.bind_expected_courses(uuid)') is null
     or (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.bind_expected_courses(uuid)'))
        <> 'f3f812b0ccebb8792da5819105c8ce7a' then
    raise exception '232: bind_expected_courses is not 231''s body; apply 231 first, and nothing since may replace it';
  end if;
end $$;

-- =============================================================================================
-- 1. terms.dates_estimated
-- =============================================================================================
alter table public.terms
  add column if not exists dates_estimated boolean not null default false;

comment on column public.terms.dates_estimated is
  'True when the term was created from Blackboard''s memberships and its dates are the season''s estimate '
  '(232). Cleared by terms_dates_estimated_clear when the dates are changed.';

create or replace function public.terms_dates_estimated_clear()
  returns trigger
  language plpgsql set search_path = public, pg_temp as $$
begin
  if (new.start_date, new.end_date) is distinct from (old.start_date, old.end_date)
     and new.dates_estimated is not distinct from old.dates_estimated then
    new.dates_estimated := false;
  end if;
  return new;
end $$;

drop trigger if exists terms_dates_estimated_clear on public.terms;
create trigger terms_dates_estimated_clear
  before update on public.terms
  for each row execute function public.terms_dates_estimated_clear();

revoke all on function public.terms_dates_estimated_clear() from public, anon, authenticated;

-- =============================================================================================
-- 2. bb_term_ordinal
-- =============================================================================================
create or replace function public.bb_term_ordinal(p_code text)
  returns integer
  language sql immutable set search_path = public, pg_temp as $$
  select case when m[1] in ('WINTER', 'SPRING', 'SUMMER', 'FALL')
              then (2000 + m[2]::int) * 10
                   + case m[1] when 'WINTER' then 0 when 'SPRING' then 1 when 'SUMMER' then 2 else 3 end
         end
    from (select regexp_match(upper(coalesce(p_code, '')), '^([A-Z]+)([0-9]{2})$') as m) x;
$$;

comment on function public.bb_term_ordinal(text) is
  'Order of a Syracuse term code: WINTER27 -> 20270 (January intersession), SPRING27 -> 20271, '
  'SUMMER27 -> 20272, FALL27 -> 20273; null for any other code (232).';

grant execute on function public.bb_term_ordinal(text) to authenticated, db_test_runner;

-- =============================================================================================
-- 3. onboard_from_memberships
-- =============================================================================================
create or replace function public.onboard_from_memberships(p_run_id uuid)
  returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_newest int;
  v_any_term boolean;
  t record;
  s record;
  v_season text;
  v_year int;
  v_start date;
  v_end date;
  v_id text;
  v_have record;
  v_terms int := 0;
  v_courses int := 0;
  v_bound int := 0;
begin
  -- The run's student memberships whose names carry a shell code, with that code's parts.
  create temp table if not exists _onboard_shells (
    bb_id text, code text, term_code text, term_name text, subject text, number text, section text,
    title text) on commit drop;
  truncate _onboard_shells;
  insert into _onboard_shells
  select distinct on (e->>'id')
         e->>'id', x.code, split_part(x.code, '.', 4), nullif(btrim(e->>'termName'), ''),
         split_part(x.code, '.', 1), split_part(x.code, '.', 2), split_part(x.code, '.', 3),
         left(nullif(btrim(substr(e->>'name', length(x.code) + 2)), ''), 120)
    from bb_raw m,
         jsonb_array_elements(coalesce(m.payload->'results', '[]'::jsonb)) e,
         lateral (select bb_shell_code(e->>'name') as code) x
   where m.run_id = p_run_id and m.kind = 'memberships'
     and x.code is not null
     and e->>'id' ~ '^_[0-9]+_1$'
     and coalesce(e->>'role', 'S') = 'S';

  -- a. New terms.
  select max(bb_term_ordinal(coalesce(bb_term_code, id))), count(*) > 0
    into v_newest, v_any_term
    from terms;

  for t in
    select term_code, bb_term_ordinal(term_code) as ord,
           mode() within group (order by term_name) as term_name
      from _onboard_shells
     where bb_term_ordinal(term_code) is not null
     group by term_code
    having bb_term_ordinal(term_code) > coalesce(v_newest, 0)
     order by 2 desc
  loop
    exit when not v_any_term and v_terms > 0;   -- no term at all: only the newest is created
    if exists (select 1 from terms where id = t.term_code or bb_term_code = t.term_code) then
      continue;
    end if;
    v_season := regexp_replace(t.term_code, '[0-9]+$', '');
    v_year := 2000 + right(t.term_code, 2)::int;
    -- The season's usual Syracuse dates; marked estimated, and only used to widen the calendar read.
    v_start := case v_season when 'WINTER' then make_date(v_year - 1, 12, 20)
                             when 'SPRING' then make_date(v_year, 1, 12)
                             when 'SUMMER' then make_date(v_year, 5, 18)
                             else make_date(v_year, 8, 24) end;
    v_end   := case v_season when 'WINTER' then make_date(v_year, 1, 16)
                             when 'SPRING' then make_date(v_year, 5, 9)
                             when 'SUMMER' then make_date(v_year, 8, 14)
                             else make_date(v_year, 12, 16) end;
    insert into terms (id, name, start_date, end_date, status, bb_term_name, bb_term_code,
                       dates_estimated, notes)
    values (t.term_code,
            coalesce(t.term_name, initcap(v_season) || ' ' || v_year),
            v_start, v_end, 'planned',
            coalesce(t.term_name, initcap(v_season) || ' ' || v_year),
            t.term_code, true,
            'Created from Blackboard''s course list (232); dates estimated from the season.');
    v_terms := v_terms + 1;
  end loop;

  -- b. Courses of planned terms.
  for s in
    select o.*, tm.id as term_id
      from _onboard_shells o
      join terms tm on tm.bb_term_code = o.term_code and tm.status = 'planned'
     where bb_resolve_course(o.bb_id) is null
     order by o.subject, o.number, o.section
  loop
    -- A course already carrying this code: entered by hand and waiting, it is bound below; bound to
    -- another shell, it is left alone.
    v_id := null;
    select c.id, (c.provisioning = 'expected' and c.bb_id is null) as waiting
      into v_have
      from courses c
     where c.bb_course_id = s.code;
    if found then
      continue when not v_have.waiting;
      v_id := v_have.id;
    else
      if s.subject !~ '^[A-Z]{2,4}$' or s.number !~ '^[0-9]{3}[A-Z]?$' or s.section !~ '^[A-Z0-9]{1,6}$' then
        continue;
      end if;
      v_id := provision_course(s.term_id, s.subject, s.number, s.section,
                               coalesce(s.title, s.subject || ' ' || s.number), 'lecture');
      update courses set source = 'blackboard' where id = v_id;
      v_courses := v_courses + 1;
    end if;
    update courses c
       set bb_id = s.bb_id,
           bb_url = 'https://blackboard.syracuse.edu/ultra/courses/' || s.bb_id || '/outline',
           provisioning = 'bound',
           bound_at = now()
     where c.id = v_id and c.provisioning = 'expected' and c.bb_id is null;
    if found then v_bound := v_bound + 1; end if;
  end loop;

  return jsonb_build_object('terms_created', v_terms, 'courses_created', v_courses, 'bound', v_bound);
end $$;

comment on function public.onboard_from_memberships(uuid) is
  'From a registered run''s memberships row: create each term newer than every known term as planned '
  '(dates estimated), and bind every student shell of a planned term to its course, creating the course '
  'from the shell''s name when nobody entered it. SECURITY DEFINER; called by bind_expected_courses (232).';

revoke all on function public.onboard_from_memberships(uuid) from public, anon, authenticated, service_role;
grant execute on function public.onboard_from_memberships(uuid) to db_test_runner;

-- =============================================================================================
-- 4. bind_expected_courses
-- =============================================================================================
create or replace function public.bind_expected_courses(p_run_id uuid)
  returns jsonb
  language plpgsql security definer set search_path = public, pg_temp as $$
declare
  r record;
  v_code text;
  v_bound int := 0;
  v_unmatched int := 0;
  v_locked int := 0;
  v_opened int := 0;
  v_n int;
  v_auto jsonb;
begin
  -- 0. (232) A new term and its courses, from the run's memberships row, before anything else.
  v_auto := onboard_from_memberships(p_run_id);

  -- a. Bind: a crawled shell ('course') or a refused one ('course_locked') that resolves to no
  --    course binds to the ONE expected course carrying its code.
  for r in
    select b.bb_course_id, b.payload->'course'->>'name' as course_name,
           (select e->>'name'
              from bb_raw m, jsonb_array_elements(coalesce(m.payload->'results', '[]'::jsonb)) e
             where m.run_id = p_run_id and m.kind = 'memberships' and e->>'id' = b.bb_course_id
             limit 1) as membership_name
      from bb_raw b
     where b.run_id = p_run_id and b.kind in ('course', 'course_locked')
       and b.bb_course_id is not null
       and bb_resolve_course(b.bb_course_id) is null
  loop
    v_code := coalesce(bb_shell_code(r.course_name), bb_shell_code(r.membership_name));
    if v_code is null then
      v_unmatched := v_unmatched + 1;
      continue;
    end if;
    update courses c
       set bb_id = r.bb_course_id,
           bb_url = 'https://blackboard.syracuse.edu/ultra/courses/' || r.bb_course_id || '/outline',
           provisioning = 'bound',
           bound_at = now()
     where c.bb_course_id = v_code and c.provisioning = 'expected' and c.bb_id is null;
    get diagnostics v_n = row_count;
    if v_n = 1 then v_bound := v_bound + 1; else v_unmatched := v_unmatched + 1; end if;
  end loop;

  -- b. Access: what this run found for each course it reached. A shell posted both ways in one run
  --    (it cannot be, but if it were) reads 'open': a full crawl is the stronger evidence.
  with seen as (
    select bb_resolve_course(b.bb_course_id) as course_id,
           case when bool_or(b.kind = 'course') then 'open' else 'locked' end as access
      from bb_raw b
     where b.run_id = p_run_id and b.kind in ('course', 'course_locked')
       and b.bb_course_id is not null
     group by 1
  ),
  changed as (
    update courses c
       set bb_access = s.access,
           bb_access_at = now()
      from seen s
     where s.course_id is not null and c.id = s.course_id
       and c.bb_access is distinct from s.access
    returning s.access
  )
  select count(*) filter (where access = 'locked'), count(*) filter (where access = 'open')
    into v_locked, v_opened
    from changed;

  return jsonb_build_object('bound', v_bound + coalesce((v_auto->>'bound')::int, 0),
                            'unmatched', v_unmatched,
                            'locked', v_locked, 'opened', v_opened,
                            'terms_created', coalesce((v_auto->>'terms_created')::int, 0),
                            'courses_created', coalesce((v_auto->>'courses_created')::int, 0));
end $$;

comment on function public.bind_expected_courses(uuid) is
  'Stand up a new term and its courses from the run''s memberships (onboard_from_memberships, 232), bind each '
  'shell of a registered run (crawled, or refused as locked) that resolves to no course to the expected course '
  'carrying its code, then record each reached course''s access (open or locked). Called by run_transform '
  'before stage_courses, as the stage bind_courses (230, 231, 232).';

revoke all on function public.bind_expected_courses(uuid) from public, anon, authenticated, service_role;
grant execute on function public.bind_expected_courses(uuid) to db_test_runner;

-- =============================================================================================
-- 5. Guard
-- =============================================================================================
do $$
begin
  if bb_term_ordinal('SPRING27') <> 20271 or bb_term_ordinal('FALL26') <> 20263
     or bb_term_ordinal('SUMMER27') <> 20272 or bb_term_ordinal('WINTER27') <> 20270
     or bb_term_ordinal('WINTER27') <= bb_term_ordinal('FALL26') or bb_term_ordinal('INTER27') is not null
     or bb_term_ordinal('SPRING27') <= bb_term_ordinal('FALL26') then
    raise exception 'FAIL 232: bb_term_ordinal';
  end if;
  if not (select p.prosecdef from pg_proc p where p.oid = 'public.onboard_from_memberships(uuid)'::regprocedure)
     or has_function_privilege('anon', 'public.onboard_from_memberships(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.onboard_from_memberships(uuid)', 'execute')
     or has_function_privilege('service_role', 'public.onboard_from_memberships(uuid)', 'execute')
     or has_function_privilege('sync_runner', 'public.onboard_from_memberships(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.bind_expected_courses(uuid)', 'execute') then
    raise exception 'FAIL 232: onboard_from_memberships or bind_expected_courses is executable beyond run_transform';
  end if;
  if position('onboard_from_memberships(p_run_id)' in
              (select prosrc from pg_proc where oid = 'public.bind_expected_courses(uuid)'::regprocedure)) = 0 then
    raise exception 'FAIL 232: bind_expected_courses does not call onboard_from_memberships';
  end if;
  if exists (select 1 from terms where dates_estimated) then
    raise exception 'FAIL 232: a term reads estimated before any run created one';
  end if;
end $$;
