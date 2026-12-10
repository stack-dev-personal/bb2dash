-- bb2dash :: db/migrations/264_ai_settings_view.sql
-- Phase 30 (AI providers), sprint 4. Block 260-269.
--
-- WHY. The settings page (web /settings/ai) needs, for the signed-in user alone, what 261 keeps internal:
-- the mode their turns run under now, the modes their plan lets them pick, the plan's app-key cap and model
-- tiers, their key's public facts (status and last four characters, never the ciphertext) and this month's
-- spend. One read, so the page never pieces a decision together from parts it may not see (ai_entitlement and
-- ai_effective_mode stay unexecutable by any API role).
--
-- WHAT
--   ai_settings_view() -> jsonb, for auth.uid() only; SECURITY DEFINER, authenticated only. No argument
--   names an owner, so no caller can read another owner's settings.

do $$
begin
  if to_regprocedure('public.ai_effective_mode(uuid)') is null
     or to_regprocedure('public.ai_usage_month(uuid,date)') is null then
    raise exception '264: apply 261 and 262 first';
  end if;
end $$;

create or replace function public.ai_settings_view()
  returns jsonb
  language plpgsql stable security definer set search_path = '' as $$
declare
  v_owner    uuid := auth.uid();
  v_operator boolean;
  v_ent      record;
  v_usage    record;
  v_key      jsonb;
  v_chosen   text;
  v_modes    text[];
begin
  if v_owner is null then
    raise exception 'ai_settings_view: not signed in' using errcode = '42501';
  end if;
  v_operator := exists (select 1 from public.ai_operator_cli_owners o where o.owner_id = v_owner);
  select * into v_ent from public.ai_entitlement(v_owner);
  select * into v_usage from public.ai_usage_month(v_owner, (now() at time zone 'UTC')::date);
  select s.mode into v_chosen from public.ai_provider_settings s where s.owner_id = v_owner;

  -- Pickable modes, in the page's order: the plan's own, then the operator's subscription for the operator.
  select coalesce(array_agg(m order by o), array[]::text[]) into v_modes
    from unnest(array['byok', 'app_key', 'subscription_cli']) with ordinality as t(m, o)
   where (m = 'subscription_cli' and v_operator)
      or (m <> 'subscription_cli' and m = any (coalesce(v_ent.ai_modes, array[]::text[])));

  select jsonb_build_object(
           'status', s.status, 'hint', s.hint, 'created_at', s.created_at,
           'verified_at', s.verified_at, 'last_used_at', s.last_used_at)
    into v_key
    from public.user_secrets s
   where s.owner_id = v_owner and s.kind = 'anthropic_api_key' and s.status <> 'revoked'
   limit 1;

  return jsonb_build_object(
    'mode', public.ai_effective_mode(v_owner),
    'chosen_mode', v_chosen,
    'modes', to_jsonb(v_modes),
    'model_tiers', to_jsonb(coalesce(v_ent.model_tiers, array[]::text[])),
    'cap_usd_micros', v_ent.cap_usd_micros,
    'plan_known', v_ent.from_billing,
    'key', v_key,
    'month', to_char(date_trunc('month', now() at time zone 'UTC'), 'YYYY-MM'),
    'usage', jsonb_build_object(
      'cost_usd_micros', v_usage.cost_usd_micros,
      'app_key_cost_usd_micros', v_usage.app_key_cost_usd_micros,
      'byok_cost_usd_micros', v_usage.byok_cost_usd_micros,
      'input_tokens', v_usage.input_tokens,
      'output_tokens', v_usage.output_tokens,
      'calls', v_usage.calls));
end $$;

comment on function public.ai_settings_view() is
  'The signed-in user''s AI settings for the settings page (264): effective and chosen mode, pickable modes, '
  'plan tiers and app-key cap, the live key''s status and last four characters (never its ciphertext), and '
  'this month''s usage. auth.uid() only; authenticated only.';

revoke all on function public.ai_settings_view() from public, anon, authenticated, service_role;
grant execute on function public.ai_settings_view() to authenticated;

do $$
begin
  if has_function_privilege('anon', 'public.ai_settings_view()', 'execute') then
    raise exception 'FAIL 264: anon can execute ai_settings_view';
  end if;
  if pg_get_functiondef('public.ai_settings_view()'::regprocedure) ~ 'ciphertext' then
    raise exception 'FAIL 264: ai_settings_view names the ciphertext column';
  end if;
end $$;
