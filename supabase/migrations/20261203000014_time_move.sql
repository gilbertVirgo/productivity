-- Change the project of recorded time (docs/superpowers/specs/2026-12-01-change-project-design.md §3, §5, §7).
-- A move is laid over recorded stints when time is counted. Recorded rows never change; session_totals stays as it is
-- (older phones merge with its one row per stint).

create table public.time_move (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  from_project uuid not null,  -- always the recorded project (rule 2); from = to moves back (rule 3)
  to_project uuid not null,
  started_at timestamptz not null,
  ended_at timestamptz not null,
  created_at timestamptz not null default now(),  -- the client's, whole ms: rule 1 compares it
  updated_at timestamptz not null default now(),
  server_updated_at timestamptz not null default now(),
  -- No check constraints (R13): one failing row fails the batch upsert, and push runs before pull, so all sync would stop.
  -- A project deleted on the server takes its moves with it; no app path deletes projects.
  foreign key (from_project, user_id) references public.project (id, user_id) on delete cascade,
  foreign key (to_project, user_id) references public.project (id, user_id) on delete cascade
);
create index on public.time_move (user_id, server_updated_at);
create index on public.time_move (user_id, from_project, started_at);
create trigger stamp_server_updated_at before insert or update on public.time_move
  for each row execute function public.stamp_server_updated_at();

-- Never edited (rule 6): select and insert only, like session_event. Clients push with ignoreDuplicates.
alter table public.time_move enable row level security;
create policy owner_select on public.time_move for select to authenticated using (user_id = (select auth.uid()));
create policy owner_insert on public.time_move for insert to authenticated with check (user_id = (select auth.uid()));
grant select, insert on public.time_move to authenticated;
grant all on public.time_move to service_role;
alter publication supabase_realtime add table public.time_move;

-- Port of Core.Credit.parts (Shared/Sources/Core/Moves.swift). Keep the two in lockstep: the vectors in
-- supabase/tests/08_time_move_test.sql and Shared/Tests/CoreTests/MoveVectorsTests.swift are the same.
-- Whole-ms edges; a move edge within 2 ms of a stint edge is that edge; per stretch the newest created_at (ms) wins, then the
-- lower id; neighbours of one project are one part; a split part is F(end) - F(start) of the stint's running totals; one project
-- over the whole stint keeps compute_session_totals of the stint; all-zero parts of a split are left out.
-- Security invoker: through credited_totals a user sees their own moves; definer callers pass the session's user.
create function public.credited_parts(p_user uuid, p_project uuid, p_start timestamptz, p_end timestamptz, p_events jsonb)
returns table (project_id uuid, part_start timestamptz, part_end timestamptz,
               focused_sec int, offtask_sec int, break_sec int, idle_sec int, sleep_sec int)
language sql stable set search_path = public, pg_temp as $$
  with b as (
    select round(extract(epoch from p_start) * 1000)::bigint as s, round(extract(epoch from p_end) * 1000)::bigint as e
  ),
  m as (
    select tm.id, tm.to_project, round(extract(epoch from tm.created_at) * 1000)::bigint as c,
           case when abs(x.a - b.s) <= 2 then b.s when abs(x.a - b.e) <= 2 then b.e else least(greatest(x.a, b.s), b.e) end as a,
           case when abs(x.z - b.s) <= 2 then b.s when abs(x.z - b.e) <= 2 then b.e else least(greatest(x.z, b.s), b.e) end as z
      from b, time_move tm
      cross join lateral (select round(extract(epoch from tm.started_at) * 1000)::bigint as a,
                                 round(extract(epoch from tm.ended_at) * 1000)::bigint as z) x
     where tm.user_id = p_user and tm.from_project = p_project
       and tm.started_at <= p_end and tm.ended_at >= p_start
  ),
  live as (select * from m where z > a),
  cut as (select s as x from b where e > s union select e from b where e > s
          union select a from live union select z from live),
  iv as (select x as a, lead(x) over (order by x) as z from cut),
  won as (
    select iv.a, iv.z,
           coalesce((select l.to_project from live l where l.a <= iv.a and l.z >= iv.z order by l.c desc, l.id limit 1), p_project) as p
      from iv where iv.z is not null
  ),
  edged as (select won.*, case when p is distinct from lag(p) over (order by a) then 1 else 0 end as fresh from won),
  grouped as (select edged.*, sum(fresh) over (order by a) as g from edged),
  seg as (select p, min(a) as a, max(z) as z from grouped group by g, p),
  n as (select count(*) as k from seg)
  select seg.p, p_start, p_end, t.focused_sec, t.offtask_sec, t.break_sec, t.idle_sec, t.sleep_sec
    from seg, n, compute_session_totals(p_start, p_end, p_events) t
   where n.k = 1
  union all
  select seg.p, timestamptz 'epoch' + seg.a * interval '1 millisecond', timestamptz 'epoch' + seg.z * interval '1 millisecond',
         f1.focused_sec - f0.focused_sec, f1.offtask_sec - f0.offtask_sec, f1.break_sec - f0.break_sec,
         f1.idle_sec - f0.idle_sec, f1.sleep_sec - f0.sleep_sec
    from seg, n, b,
         lateral compute_session_totals(timestamptz 'epoch' + b.s * interval '1 millisecond',
                                        timestamptz 'epoch' + seg.z * interval '1 millisecond', p_events) f1,
         lateral compute_session_totals(timestamptz 'epoch' + b.s * interval '1 millisecond',
                                        timestamptz 'epoch' + seg.a * interval '1 millisecond', p_events) f0
   where n.k > 1
     and (f1.focused_sec - f0.focused_sec) + (f1.offtask_sec - f0.offtask_sec) + (f1.break_sec - f0.break_sec)
       + (f1.idle_sec - f0.idle_sec) + (f1.sleep_sec - f0.sleep_sec) > 0
$$;

-- Finished stints as parts, each with the project it counts for. started_at is the stint's: a part counts in the period its
-- stint started in (R5). For goals, the share page and friends; the phone counts locally (spec §6).
create view public.credited_totals with (security_invoker = true) as
select s.id as session_id, s.user_id, c.project_id, s.project_id as recorded_project, s.started_at, s.ended_at,
       c.part_start, c.part_end, c.focused_sec, c.offtask_sec, c.break_sec, c.idle_sec, c.sleep_sec
from public.session s
cross join lateral public.credited_parts(s.user_id, s.project_id, s.started_at, s.ended_at,
  coalesce((select jsonb_agg(jsonb_build_object('type', ev.type, 'at', ev.at))
              from public.session_event ev where ev.session_id = s.id), '[]'::jsonb)) c
where s.ended_at is not null;
grant select on public.credited_totals to authenticated, service_role;

-- Goals close on the time each project is credited with (spec §5, §8). Otherwise as 20261125000003.
create or replace function public.close_periods(p_now timestamptz default now())
returns int
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  lookback constant int := 14;  -- ponytail: periods older than 14 days are never closed; widen if cron can be down longer
  pr record;
  p public.project;
  tz text;
  today date;
  lower date;
  d date;
  t0 timestamptz;
  t1 timestamptz;
  secs numeric;
  cnt int;
  n int := 0;
begin
  for pr in select user_id, timezone from profile loop
    tz := pr.timezone;
    -- 2 h grace: a day closes at 02:05 local, a week at Monday 02:05, so late-syncing sessions still count.
    -- ponytail: sessions stretched past 2 h after midnight (e.g. by Mac sleep) still lose their day; widen if it bites.
    today := ((p_now - interval '2 hours') at time zone tz)::date;
    for p in select * from project where user_id = pr.user_id and archived_at is null loop
      lower := greatest((p.created_at at time zone tz)::date, today - lookback);

      -- days
      for d in select g::date from generate_series(lower, today - 1, interval '1 day') g loop
        continue when not (extract(isodow from d)::smallint = any (p.daily_goal_days));
        t0 := d::timestamp at time zone tz;
        t1 := (d + 1)::timestamp at time zone tz;
        if p.daily_hours_goal is not null then
          select coalesce(sum(ct.focused_sec), 0) into secs
            from credited_totals ct  -- user_id first: the credited project can't use session (project_id, started_at)
           where ct.user_id = p.user_id and ct.project_id = p.id and ct.started_at >= t0 and ct.started_at < t1;
          n := n + record_goal(p, 'day', d, 'hours', p.daily_hours_goal, round(secs / 3600.0, 2),
                               secs >= p.daily_hours_goal * 3600, p_now);
        end if;
        if p.tasks_goal is not null and p.tasks_goal_period = 'day' then
          select count(*) into cnt from task where project_id = p.id and done_at >= t0 and done_at < t1;
          n := n + record_goal(p, 'day', d, 'tasks', p.tasks_goal, cnt, cnt >= p.tasks_goal, p_now);
        end if;
      end loop;

      -- weeks (ISO, Monday start), only those fully before the current week
      for d in select g::date
                 from generate_series(date_trunc('week', lower)::date, date_trunc('week', today)::date - 7,
                                      interval '7 days') g loop
        t0 := d::timestamp at time zone tz;
        t1 := (d + 7)::timestamp at time zone tz;
        if p.weekly_hours_goal is not null then
          select coalesce(sum(ct.focused_sec), 0) into secs
            from credited_totals ct  -- user_id first: the credited project can't use session (project_id, started_at)
           where ct.user_id = p.user_id and ct.project_id = p.id and ct.started_at >= t0 and ct.started_at < t1;
          n := n + record_goal(p, 'week', d, 'hours', p.weekly_hours_goal, round(secs / 3600.0, 2),
                               secs >= p.weekly_hours_goal * 3600, p_now);
        end if;
        if p.tasks_goal is not null and p.tasks_goal_period = 'week' then
          select count(*) into cnt from task where project_id = p.id and done_at >= t0 and done_at < t1;
          n := n + record_goal(p, 'week', d, 'tasks', p.tasks_goal, cnt, cnt >= p.tasks_goal, p_now);
        end if;
      end loop;
    end loop;
  end loop;
  return n;
end $$;

-- The share page counts credited time; a closed day this week shows its result (B9: keep it met). Otherwise as 20261126000009.
create or replace function public.share_data_at(p_token text, p_now timestamptz)
returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  uid uuid;
  tz text;
  shown text;
  today date;
  wk date;
  w0 timestamptz;
  w1 timestamptz;
  elapsed numeric;
  p public.project;
  n int := 0;
  d date;
  d0 timestamptz;
  d1 timestamptz;
  day_elapsed numeric;
  secs numeric;
  cnt int;
  goals jsonb;
  days jsonb;
  projects jsonb := '[]';
  gr_actual numeric;
  gr_met boolean;
begin
  -- Unknown, revoked and malformed tokens all return null: the page can't tell them apart.
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then return null; end if;
  select user_id into uid from share_link where token = p_token and revoked_at is null;
  if uid is null then return null; end if;
  select timezone, display_name into tz, shown from profile where user_id = uid;
  if tz is null then return null; end if;

  today := (p_now at time zone tz)::date;
  wk := date_trunc('week', today)::date;
  w0 := wk::timestamp at time zone tz;
  w1 := (wk + 7)::timestamp at time zone tz;
  elapsed := extract(epoch from p_now - w0) / extract(epoch from w1 - w0);

  for p in select * from project where user_id = uid and shared and archived_at is null order by created_at, id loop
    n := n + 1;

    goals := '[]';
    if p.weekly_hours_goal is not null then
      select coalesce(sum(focused_sec), 0) into secs from credited_totals
       where user_id = uid and project_id = p.id and started_at >= w0 and started_at < w1;
      -- Shown hours round down (to 0.01), so a goal that isn't met never displays as reaching its target.
      goals := goals || jsonb_build_object('kind', 'hours', 'target', p.weekly_hours_goal,
        'actual', round(floor(secs / 36.0) / 100, 2), 'status', goal_status(p.weekly_hours_goal * 3600, secs, elapsed, false));
    end if;
    if p.tasks_goal is not null and p.tasks_goal_period = 'week' then
      select count(*) into cnt from task where project_id = p.id and done_at >= w0 and done_at < w1;
      goals := goals || jsonb_build_object('kind', 'tasks', 'target', p.tasks_goal,
        'actual', cnt, 'status', goal_status(p.tasks_goal, cnt, elapsed, false));
    end if;

    days := '[]';
    for d in select g::date from generate_series(wk, wk + 6, interval '1 day') g loop
      continue when not (extract(isodow from d)::smallint = any (p.daily_goal_days));
      continue when d < (p.created_at at time zone tz)::date; -- like close_periods: no result before the project existed
      d0 := d::timestamp at time zone tz;
      d1 := (d + 1)::timestamp at time zone tz;
      day_elapsed := least(1, greatest(0, extract(epoch from p_now - d0) / extract(epoch from d1 - d0)));
      if p.daily_hours_goal is not null then
        if d > today then
          days := days || jsonb_build_object('date', d, 'kind', 'hours', 'target', p.daily_hours_goal,
                                             'actual', null, 'status', 'upcoming');
        else
          select coalesce(sum(focused_sec), 0) into secs from credited_totals
           where user_id = uid and project_id = p.id and started_at >= d0 and started_at < d1;
          gr_actual := null; gr_met := null;
          if d < today then
            select actual, met into gr_actual, gr_met from goal_result
             where project_id = p.id and period = 'day' and period_start = d and goal_kind = 'hours';
          end if;
          days := days || jsonb_build_object('date', d, 'kind', 'hours', 'target', p.daily_hours_goal,
            'actual', coalesce(gr_actual, round(floor(secs / 36.0) / 100, 2)),
            'status', case when gr_met then 'met' when gr_met is not null then 'missed'
                           else goal_status(p.daily_hours_goal * 3600, secs, day_elapsed, d < today) end);
        end if;
      end if;
      if p.tasks_goal is not null and p.tasks_goal_period = 'day' then
        if d > today then
          days := days || jsonb_build_object('date', d, 'kind', 'tasks', 'target', p.tasks_goal,
                                             'actual', null, 'status', 'upcoming');
        else
          select count(*) into cnt from task where project_id = p.id and done_at >= d0 and done_at < d1;
          days := days || jsonb_build_object('date', d, 'kind', 'tasks', 'target', p.tasks_goal,
            'actual', cnt, 'status', goal_status(p.tasks_goal, cnt, day_elapsed, d < today));
        end if;
      end if;
    end loop;

    projects := projects || jsonb_build_object(
      'alias', coalesce(nullif(p.share_alias, ''), 'Project ' || n),
      'goals', goals,
      'days', days,
      'last_week', coalesce((
        select jsonb_agg(jsonb_build_object('period', period, 'period_start', period_start, 'kind', goal_kind,
                                            'target', target, 'actual', actual, 'met', met)
                         order by period desc, period_start, goal_kind)
          from goal_result
         where project_id = p.id
           and ((period = 'week' and period_start = wk - 7)
             or (period = 'day' and period_start >= wk - 7 and period_start < wk))), '[]'));
  end loop;

  return jsonb_build_object(
    'display_name', shown,
    'week_start', wk,
    'week_end', wk + 6,
    -- Last finished part credited to a shared project (R7): running sessions aren't counted, so they don't move it either.
    'updated_at', (select date_trunc('minute', max(ct.part_end)) from credited_totals ct join project pr on pr.id = ct.project_id
                    where ct.user_id = uid and pr.shared and pr.archived_at is null),
    'projects', projects);
end $$;
