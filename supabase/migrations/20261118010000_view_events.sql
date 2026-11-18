-- Viewer analytics: views, rotations, AR opens, shares. Written by the public viewer page
-- with the anon key (insert only); read by the retailer's members.

create table public.view_events (
  id bigint generated always as identity primary key,
  org_id uuid not null references public.orgs (id) on delete cascade,
  job_id uuid not null references public.scan_jobs (id) on delete cascade,
  event text not null check (event in ('view', 'interact', 'ar_click', 'ar_open', 'share', 'embed_copy')),
  session_id uuid not null,
  platform text check (platform in ('ios', 'android', 'desktop')),
  embedded boolean not null default false,
  referrer text check (char_length(referrer) <= 255),
  created_at timestamptz not null default now()
);

create index view_events_job_idx on public.view_events (job_id, created_at desc);
create index view_events_org_idx on public.view_events (org_id, created_at desc);

alter table public.view_events enable row level security;

-- Anonymous visitors can't read scan_jobs, so the check runs as a definer function.
create or replace function public.is_published_model(p_job uuid, p_org uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.scan_jobs where id = p_job and org_id = p_org and status = 'ready');
$$;

-- Anyone may record an event, but only for a model that is actually published,
-- and the org must match the job (stops writing fake events against other retailers).
create policy "public records events for published models" on public.view_events
  for insert to anon, authenticated
  with check (public.is_published_model(job_id, org_id));

create policy "members read their events" on public.view_events
  for select using (public.is_org_member(org_id));

-- Per-product summary for the retailer dashboard.
create or replace view public.model_stats with (security_invoker = true) as
select
  job_id,
  org_id,
  count(*) filter (where event = 'view')                          as views,
  count(distinct session_id) filter (where event = 'view')        as unique_viewers,
  count(*) filter (where event = 'interact')                      as interactions,
  count(*) filter (where event in ('ar_click', 'ar_open'))        as ar_opens,
  count(*) filter (where event = 'share')                         as shares,
  round(100.0 * count(*) filter (where event = 'interact')
        / nullif(count(*) filter (where event = 'view'), 0), 1)   as interaction_rate_pct
from public.view_events
group by job_id, org_id;
