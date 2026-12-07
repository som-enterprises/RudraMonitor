-- Adds opt-in control for sending the daily invoice digest when the 24-hour
-- window contains ZERO invoices. Default = false, i.e. the digest stays quiet
-- on empty days so orgs don't receive "0 new" mail every evening.
--
-- An org that genuinely wants the daily heartbeat (e.g. to confirm the
-- pipeline is alive) can flip this to true.

alter table public.organizations
  add column if not exists invoice_digest_send_when_empty boolean not null default false;

comment on column public.organizations.invoice_digest_send_when_empty is
  'When false (default) the daily invoice digest is skipped on days with 0 invoices in the last 24h. When true, send an empty-state mail anyway.';
