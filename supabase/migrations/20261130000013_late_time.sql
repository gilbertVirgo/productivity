-- Phone time recorded without a signal can arrive after its week has closed (spec 2026-11-30 track from phone §6).
-- A closed hours result now rises when the total did, against the target it was closed with, and is never lowered.
-- close_periods already recomputes the last 14 days every hour. created_at moves so clients pull the row again.
create or replace function public.record_goal(p_project public.project, p_period text, p_start date, p_kind text,
                                              p_target numeric, p_actual numeric, p_met boolean, p_now timestamptz)
returns int
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  gid uuid;
  was goal_result;
  now_met boolean := p_met;
begin
  insert into goal_result (user_id, project_id, period, period_start, goal_kind, target, actual, met)
  values (p_project.user_id, p_project.id, p_period, p_start, p_kind, p_target, p_actual, p_met)
  on conflict (project_id, period, period_start, goal_kind) do nothing
  returning id into gid;
  if gid is null then
    select * into was from goal_result
     where project_id = p_project.id and period = p_period and period_start = p_start and goal_kind = p_kind for update;
    if p_kind <> 'hours' or p_actual <= was.actual then return 0; end if;
    now_met := was.met or (case when p_target = was.target then p_met else p_actual >= was.target end);
    update goal_result set actual = p_actual, met = now_met, created_at = now(), updated_at = now() where id = was.id;
    if was.met or not now_met then return 1; end if;
    gid := was.id;
  end if;
  if now_met then
    insert into point_event (user_id, at, delta, kind, ref_id, note)
    values (p_project.user_id, p_now,
            case p_period when 'day' then 20 else 100 end,
            case p_period when 'day' then 'daily_goal' else 'weekly_goal' end,
            gid, p_project.name);
  end if;
  return 1;
end $$;
