-- Scan jobs for the hybrid pipeline.
--
-- Storage layout:
--   captures/<org_id>/<job_id>/photos/*        raw photos (private)
--   captures/<org_id>/<job_id>/device/model.usdz  model built on the iPhone/iPad (private)
--   models/<org_id>/<job_id>/*                 deliverables: model.glb, model.usdz, poster.webp, spin.mp4

-- Retailers (organisations) and who belongs to them
create table public.orgs (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  tier text not null default 'standard' check (tier in ('self_serve', 'standard', 'premium')),
  created_at timestamptz not null default now()
);

create table public.org_members (
  org_id uuid not null references public.orgs (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null default 'member' check (role in ('owner', 'member')),
  primary key (org_id, user_id)
);

create type public.scan_route as enum ('device', 'hybrid', 'server');
create type public.scan_status as enum (
  'draft',         -- created, capture not finished
  'uploading',     -- app is uploading photos / device model
  'queued',        -- ready for a worker
  'processing',    -- claimed by a worker
  'ready',         -- passed quality check, deliverables published
  'needs_review',  -- built but failed quality check; a person should look
  'failed'         -- pipeline error after all retries
);

create table public.scan_jobs (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs (id) on delete cascade,
  created_by uuid references auth.users (id),
  sku text not null,
  product_name text,
  tier text not null default 'standard' check (tier in ('self_serve', 'standard', 'premium')),
  route public.scan_route not null default 'server',
  route_reasons text[] not null default '{}',
  status public.scan_status not null default 'draft',
  device_info jsonb not null default '{}',   -- capability report from the capture app
  photos_uploaded boolean not null default false,
  device_model_uploaded boolean not null default false,
  priority int not null default 0,
  attempts int not null default 0,
  claimed_by text,
  claimed_at timestamptz,
  quality jsonb,                             -- evaluateQuality() result
  report jsonb,                              -- full pipeline report
  outputs jsonb,                             -- public URLs of deliverables
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index scan_jobs_queue_idx on public.scan_jobs (status, priority desc, created_at)
  where status = 'queued';
create index scan_jobs_org_idx on public.scan_jobs (org_id, created_at desc);

create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

create trigger scan_jobs_touch before update on public.scan_jobs
  for each row execute function public.touch_updated_at();

-- Customers (anyone but the service role) can't pick their own tier, touch worker-owned
-- fields, or send premium work to the cheaper on-device route.
create or replace function public.guard_scan_job() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(auth.role(), '') = 'service_role' then
    return new;
  end if;

  select tier into new.tier from public.orgs where id = new.org_id;
  if new.tier = 'premium' then
    new.route := 'server';
  end if;

  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.attempts := 0;
    new.priority := 0;
  else
    new.org_id := old.org_id;
    new.created_by := old.created_by;
    new.attempts := old.attempts;
    new.priority := old.priority;
  end if;
  new.claimed_by := null;
  new.claimed_at := null;
  new.quality := null;
  new.report := null;
  new.outputs := null;
  new.error := null;
  return new;
end $$;

create trigger scan_jobs_guard before insert or update on public.scan_jobs
  for each row execute function public.guard_scan_job();

-- Workers call this to take the next job. SKIP LOCKED lets several Macs share the queue.
-- Jobs stuck in 'processing' for over 2 hours (crashed worker) are put back in the queue.
create or replace function public.claim_next_scan_job(p_worker text)
returns setof public.scan_jobs
language plpgsql security definer set search_path = public as $$
begin
  update public.scan_jobs
     set status = 'queued', claimed_by = null, claimed_at = null
   where status = 'processing' and claimed_at < now() - interval '2 hours';

  return query
  update public.scan_jobs j
     set status = 'processing', claimed_by = p_worker, claimed_at = now(), attempts = j.attempts + 1
   where j.id = (
     select id from public.scan_jobs
      where status = 'queued' and attempts < 3
      order by priority desc, created_at
      for update skip locked
      limit 1)
  returning j.*;
end $$;

revoke execute on function public.claim_next_scan_job(text) from public, anon, authenticated;
grant execute on function public.claim_next_scan_job(text) to service_role;

-- Row level security: members see and create their own org's jobs; workers use the service role.
alter table public.orgs enable row level security;
alter table public.org_members enable row level security;
alter table public.scan_jobs enable row level security;

create or replace function public.is_org_member(p_org uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.org_members where org_id = p_org and user_id = auth.uid());
$$;

create policy "members read their orgs" on public.orgs
  for select using (public.is_org_member(id));

create policy "members read memberships" on public.org_members
  for select using (public.is_org_member(org_id));

create policy "members read jobs" on public.scan_jobs
  for select using (public.is_org_member(org_id));

create policy "members create jobs" on public.scan_jobs
  for insert with check (public.is_org_member(org_id) and status in ('draft', 'uploading'));

-- Members may only move their own job forward from draft/uploading to queued.
create policy "members submit jobs" on public.scan_jobs
  for update using (public.is_org_member(org_id) and status in ('draft', 'uploading'))
  with check (public.is_org_member(org_id) and status in ('draft', 'uploading', 'queued'));

-- Storage buckets
insert into storage.buckets (id, name, public)
values ('captures', 'captures', false), ('models', 'models', true)
on conflict (id) do nothing;

-- Members can upload captures into their own org folder: captures/<org_id>/...
create policy "members upload captures" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'captures' and public.is_org_member(((storage.foldername(name))[1])::uuid));

create policy "members read captures" on storage.objects
  for select to authenticated
  using (bucket_id = 'captures' and public.is_org_member(((storage.foldername(name))[1])::uuid));
