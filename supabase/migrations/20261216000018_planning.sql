-- Planning on the timeline (docs/superpowers/specs/2026-12-15-task-first-timeline-design.md §4).
-- A planned block is a task with planned_at (null = not planned) and estimate_min (30 when null).
alter table public.task add column planned_at timestamptz;
-- R13: one row a check rejects fails the whole batch upsert. Tasks made on the timeline wrote 'timeline' here.
alter table public.task drop constraint task_source_check;

-- One row per user and day: today's hours (null = the Setting) and its breaks,
-- jsonb [{"name": "Lunch", "start": "<timestamptz>", "minutes": 45}].
create table public.day_plan (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  day date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  server_updated_at timestamptz not null default now(),
  starts_at timestamptz,
  ends_at timestamptz,
  breaks jsonb not null default '[]',
  primary key (user_id, day)
);
create index on public.day_plan (user_id, server_updated_at);
create trigger stamp_server_updated_at before insert or update on public.day_plan
  for each row execute function public.stamp_server_updated_at();
create trigger reject_stale before update on public.day_plan
  for each row execute function public.reject_stale_update();
alter table public.day_plan enable row level security;
create policy owner_all on public.day_plan for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
grant select, insert, update, delete on public.day_plan to authenticated;
grant all on public.day_plan to service_role;
alter publication supabase_realtime add table public.day_plan;
