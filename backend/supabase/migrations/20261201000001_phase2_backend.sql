-- Phase 2: backend chat support.
-- * usage_snapshot(): counters the Worker needs for quota and spend-cap decisions (service_role only).
-- * Provider configuration seed: Anthropic Haiku 5.5 (simple) and Sonnet 5.5 (complex), labelled mock last.
-- * Plan limits adjusted for adaptive-thinking models (thinking tokens count as output tokens).

create or replace function public.usage_snapshot(p_user_id uuid)
returns table (
  daily_chat_requests     bigint,
  monthly_output_tokens   bigint,
  global_spend_today_usd  numeric
)
language sql
stable
security invoker
set search_path = public
as $$
  select
    (select count(*) from public.usage_events
      where user_id = p_user_id and event_type = 'chat'
        and created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'),
    (select coalesce(sum(output_tokens), 0) from public.usage_events
      where user_id = p_user_id
        and created_at >= date_trunc('month', now() at time zone 'utc') at time zone 'utc'),
    (select coalesce(sum(estimated_cost_usd), 0) from public.usage_events
      where created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc');
$$;

revoke all on function public.usage_snapshot(uuid) from public, anon, authenticated;
grant execute on function public.usage_snapshot(uuid) to service_role;

-- Provider configuration. secret_name is the NAME of a Cloudflare Worker secret, never a key.
-- Prices: USD per million tokens (Anthropic list prices, checked 2026-11-30; Haiku 5.5 price applies
-- to prompts up to 100K tokens, which the Worker's history cap keeps us under).
insert into public.ai_provider_configurations
  (provider, model, purpose, enabled, priority, secret_name, max_output_tokens, timeout_ms,
   input_cost_per_mtok_usd, output_cost_per_mtok_usd)
values
  ('anthropic', 'claude-haiku-5-5',  'chat_simple',  true,   10, 'ANTHROPIC_API_KEY', 4000,  90000, 0.10, 0.50),
  ('anthropic', 'claude-sonnet-5-5', 'chat_complex', true,   10, 'ANTHROPIC_API_KEY', 8000, 150000, 2.00, 10.00),
  -- If Sonnet is unavailable before the first token, fall back to Haiku for complex questions.
  ('anthropic', 'claude-haiku-5-5',  'chat_complex', true,   20, 'ANTHROPIC_API_KEY', 4000,  90000, 0.10, 0.50),
  -- Labelled development mock. The Worker only uses it when ALLOW_MOCK_PROVIDER=true.
  ('mock',      'mock-1',            'chat_simple',  true, 1000, null,                4000,  30000, 0, 0),
  ('mock',      'mock-1',            'chat_complex', true, 1000, null,                8000,  30000, 0, 0)
on conflict (provider, model, purpose) do nothing;

update public.plan_limits set max_output_tokens = 4000, monthly_output_tokens = 300000 where plan = 'free';
update public.plan_limits set max_output_tokens = 8000 where plan in ('pro', 'business');
