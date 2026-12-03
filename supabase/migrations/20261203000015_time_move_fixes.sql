-- Review fixes for 20261203000014_time_move (.superpowers/sdd/2026-12-03-change-project/t2-review.md I1, I2, M1, M2).

-- I2: append-only by privilege as well as by policy (0010's default privileges granted update and delete).
revoke update, delete, truncate on public.time_move from public, anon, authenticated;

-- M1: not an API entry point. credited_totals is security_invoker, so authenticated keeps execute for the view.
revoke execute on function public.credited_parts(uuid, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function public.credited_parts(uuid, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- I1: updated_at reads parts of stints started since last week's Monday only (the page shows this week and last).
-- M2: a closed day this week shows the target it was closed with, and a missed one never reads as reaching it.
-- Otherwise as in 20261203000014.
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
  gr_target numeric;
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
          gr_actual := null; gr_met := null; gr_target := null;
          if d < today then
            select actual, met, target into gr_actual, gr_met, gr_target from goal_result
             where project_id = p.id and period = 'day' and period_start = d and goal_kind = 'hours';
          end if;
          -- A missed result's actual is rounded (close_periods), so it could read 2.00 of 2: show the floor of the two.
          days := days || jsonb_build_object('date', d, 'kind', 'hours', 'target', coalesce(gr_target, p.daily_hours_goal),
            'actual', case when gr_met then gr_actual
                           when gr_met is not null then least(gr_actual, round(floor(secs / 36.0) / 100, 2))
                           else round(floor(secs / 36.0) / 100, 2) end,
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
                    where ct.user_id = uid and pr.shared and pr.archived_at is null
                      -- The page shows this week and last; it prints only a weekday and time. Bounds the parts it computes.
                      and ct.started_at >= (wk - 7)::timestamp at time zone tz),
    'projects', projects);
end $$;
