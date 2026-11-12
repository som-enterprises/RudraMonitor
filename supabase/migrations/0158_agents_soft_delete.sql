-- 0158_agents_soft_delete.sql
-- Switch agent removal from hard DELETE to soft-delete.
--
-- Why: today's client-side `supabase.from('agents').delete().eq('id', X)` cascades
-- into 12 child tables, including `activity_logs` (1.3 M rows) and
-- `system_metrics` (0.7 M rows). Even without a Postgres statement_timeout,
-- Supabase's REST layer caps each request at ~8 s. For a long-lived agent with
-- 100 k+ activity rows the cascade exceeds that envelope and the client sees
-- `canceling statement due to statement timeout` — the error on the Agents page
-- when removing "Pooja" / "Atrayee". The removal silently fails and the licence
-- seat stays occupied.
--
-- The UI copy already says "This frees the licence seat. Historical activity,
-- screenshots and alerts are kept." — soft-delete matches that promise. No
-- cascade fires, so the request completes in O(1) rows and the operator's
-- licence counter drops immediately.

alter table public.agents
  add column if not exists deleted_at timestamptz;

create index if not exists idx_agents_deleted_at_null
  on public.agents (org_id)
  where deleted_at is null;

-- Hide soft-deleted rows from every SELECT. We keep writes allowed (ALL policy
-- unchanged) so (a) the soft-delete UPDATE itself succeeds, (b) an admin
-- restoring a row by clearing deleted_at can still see+update it via a
-- service-role script. Every normal `.from('agents').select(...)` call across
-- the dashboard (15 call sites, 9 files as of this migration) now excludes
-- removed agents automatically — no client change needed beyond swapping
-- DELETE for the new RPC below.
drop policy if exists agents_select on public.agents;
create policy agents_select on public.agents
  for select
  using (
    org_id in (select user_org_ids())
    and deleted_at is null
  );

-- RPC the dashboard calls in place of DELETE. Accepts an array so bulk-remove
-- on the Agents page lands in a single round-trip. SECURITY DEFINER with an
-- explicit org-ownership check — we won't let one org soft-delete another's
-- agents even if a client sent a foreign id.
create or replace function public.soft_delete_agents(agent_ids uuid[])
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_orgs uuid[];
  touched int;
begin
  select coalesce(array_agg(x), '{}'::uuid[]) into caller_orgs
    from unnest(public.user_org_ids()) as x;

  update public.agents
     set deleted_at = now(),
         status = 'offline'
   where id = any(agent_ids)
     and org_id = any(caller_orgs)
     and deleted_at is null;

  get diagnostics touched = row_count;
  return touched;
end;
$$;

revoke all on function public.soft_delete_agents(uuid[]) from public, anon;
grant execute on function public.soft_delete_agents(uuid[]) to authenticated;

comment on function public.soft_delete_agents(uuid[]) is
  'Soft-removes caller-owned agents (sets deleted_at). Hides them from the
   dashboard via the agents_select RLS policy, frees licence seats, preserves
   historical activity_logs / screenshots / alerts. Returns rows touched.';
