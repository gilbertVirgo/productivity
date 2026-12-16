-- Task first, groups optional (docs/superpowers/specs/2026-12-15-task-first-timeline-design.md §2).
-- Storage keeps its names: a "group" is a project. A stint's task is first_task_id; new stints write project_id null.
-- A stint's group: its task's current group, else (old stints, no task) its recorded project_id. Core.Credit does the same.

alter table public.task alter column project_id drop not null;
alter table public.session alter column project_id drop not null;

-- Moves gain kinds (spec §2.4). Only `project` moves are scoped to a recorded project; the rest apply to every finished stint
-- in their range. No check constraints and no new foreign keys (R13): one failing row fails the batch upsert.
alter table public.time_move
  alter column from_project drop not null,
  alter column to_project drop not null,
  add column kind text not null default 'project', -- project, task, focus, remove, cancel
  add column task_id uuid,                         -- task: the stretch counts as this task's time
  add column cancels uuid;                         -- cancel: this move no longer counts
create index time_move_user_ended_idx on public.time_move (user_id, ended_at);
create index time_move_user_cancels_idx on public.time_move (user_id, cancels) where cancels is not null;

-- The phone reads the task too, to find the group. Appended: create or replace keeps the columns before it.
create or replace view public.session_totals with (security_invoker = true) as
select s.id as session_id, s.user_id, t.focused_sec, t.offtask_sec, t.break_sec, t.idle_sec, t.sleep_sec,
       s.project_id, s.started_at, s.ended_at, s.first_task_id
from public.session s
cross join lateral public.compute_session_totals(
  s.started_at,
  coalesce(s.ended_at, now()),
  coalesce((select jsonb_agg(jsonb_build_object('type', ev.type, 'at', ev.at))
              from public.session_event ev where ev.session_id = s.id), '[]'::jsonb)
) t;

drop view public.credited_totals;
drop function public.credited_parts(uuid, uuid, timestamptz, timestamptz, jsonb);

-- Port of Core.Credit.parts (Shared/Sources/Core/Moves.swift). Keep the two in lockstep: the vectors in
-- supabase/tests/08_time_move_test.sql and Shared/Tests/CoreTests/MoveVectorsTests.swift are the same.
-- Whole-ms edges; a move edge within 2 ms of a stint edge is that edge. Cancels take the moves they name out first.
-- Per stretch the newest project, task or remove move (created_at ms, then the lower id) says what it counts for:
--   none: the stint's own (its task and that task's group, or with no task its recorded project);
--   project (from the recorded project): to_project, the task kept; to the recorded project is the stint's own again;
--   task: task_id and its group; remove: nothing.
-- Any focus move over a stretch counts its idle, sleep and off-task as focused. Neighbours alike are one part; one part over the
-- whole stint keeps compute_session_totals of the stint; otherwise a part is F(end) - F(start); all-zero parts are left out.
create function public.credited_parts(p_user uuid, p_project uuid, p_task uuid, p_start timestamptz, p_end timestamptz, p_events jsonb)
returns table (project_id uuid, task_id uuid, part_start timestamptz, part_end timestamptz,
               focused_sec int, offtask_sec int, break_sec int, idle_sec int, sleep_sec int)
language sql stable set search_path = public, pg_temp as $$
  with b as (
    select round(extract(epoch from p_start) * 1000)::bigint as s, round(extract(epoch from p_end) * 1000)::bigint as e
  ),
  m as (
    select tm.id, tm.kind, tm.to_project, tm.task_id, round(extract(epoch from tm.created_at) * 1000)::bigint as c,
           case when abs(x.a - b.s) <= 2 then b.s when abs(x.a - b.e) <= 2 then b.e else least(greatest(x.a, b.s), b.e) end as a,
           case when abs(x.z - b.s) <= 2 then b.s when abs(x.z - b.e) <= 2 then b.e else least(greatest(x.z, b.s), b.e) end as z
      from b, time_move tm
      cross join lateral (select round(extract(epoch from tm.started_at) * 1000)::bigint as a,
                                 round(extract(epoch from tm.ended_at) * 1000)::bigint as z) x
     where tm.user_id = p_user and tm.started_at <= p_end and tm.ended_at >= p_start
       and case tm.kind when 'project' then tm.from_project = p_project and tm.to_project is not null
                        when 'task' then tm.task_id is not null
                        when 'focus' then true
                        when 'remove' then true
                        else false end
       and not exists (select 1 from time_move k where k.user_id = p_user and k.cancels = tm.id and k.kind = 'cancel')
  ),
  live as (select * from m where z > a),
  cut as (select s as x from b where e > s union select e from b where e > s
          union select a from live union select z from live),
  iv as (select x as a, lead(x) over (order by x) as z from cut),
  won as (
    select iv.a, iv.z, w.kind, w.to_project, w.task_id,
           exists (select 1 from live l where l.kind = 'focus' and l.a <= iv.a and l.z >= iv.z) as f
      from iv
      left join lateral (select l.kind, l.to_project, l.task_id from live l
                          where l.kind <> 'focus' and l.a <= iv.a and l.z >= iv.z order by l.c desc, l.id limit 1) w on true
     where iv.z is not null
  ),
  who as (
    select a, z, f, coalesce(kind = 'remove', false) as gone,
           case when kind = 'task' then won.task_id else p_task end as tid,
           case when kind = 'task' then (select tk.project_id from task tk where tk.id = won.task_id)
                when kind = 'project' and to_project <> p_project then to_project
                when p_task is not null then (select tk.project_id from task tk where tk.id = p_task)
                else p_project end as pid
      from won
  ),
  edged as (select who.*, case when (gone, tid, pid, f) is distinct from lag((gone, tid, pid, f)) over (order by a) then 1 else 0 end as fresh
              from who),
  grouped as (select edged.*, sum(fresh) over (order by a) as g from edged),
  seg as (select pid, tid, f, min(a) as a, max(z) as z from grouped where not gone group by g, pid, tid, f),
  n as (select (select count(*) from seg) = 1 and not exists (select 1 from grouped where gone) as whole),
  raw as (
    select seg.pid, seg.tid, seg.f, p_start as ps, p_end as pe, t.focused_sec as fo, t.offtask_sec as ot, t.break_sec as br,
           t.idle_sec as id, t.sleep_sec as sl
      from seg, n, compute_session_totals(p_start, p_end, p_events) t
     where n.whole
    union all
    select seg.pid, seg.tid, seg.f, timestamptz 'epoch' + seg.a * interval '1 millisecond', timestamptz 'epoch' + seg.z * interval '1 millisecond',
           f1.focused_sec - f0.focused_sec, f1.offtask_sec - f0.offtask_sec, f1.break_sec - f0.break_sec,
           f1.idle_sec - f0.idle_sec, f1.sleep_sec - f0.sleep_sec
      from seg, n, b,
           lateral compute_session_totals(timestamptz 'epoch' + b.s * interval '1 millisecond',
                                          timestamptz 'epoch' + seg.z * interval '1 millisecond', p_events) f1,
           lateral compute_session_totals(timestamptz 'epoch' + b.s * interval '1 millisecond',
                                          timestamptz 'epoch' + seg.a * interval '1 millisecond', p_events) f0
     where not n.whole
  )
  select pid, tid, ps, pe,
         fo + case when f then ot + id + sl else 0 end, case when f then 0 else ot end, br,
         case when f then 0 else id end, case when f then 0 else sl end
    from raw
   where fo + ot + br + id + sl > 0 or (select whole from n)
$$;
revoke execute on function public.credited_parts(uuid, uuid, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function public.credited_parts(uuid, uuid, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Finished stints as parts, each with the task and group it counts for. started_at is the stint's: a part counts in the period
-- its stint started in (R5). Goals and the share page read it by project_id, which is now the group.
create view public.credited_totals with (security_invoker = true) as
select s.id as session_id, s.user_id, c.project_id, c.task_id, s.project_id as recorded_project, s.started_at, s.ended_at,
       c.part_start, c.part_end, c.focused_sec, c.offtask_sec, c.break_sec, c.idle_sec, c.sleep_sec
from public.session s
cross join lateral public.credited_parts(s.user_id, s.project_id, s.first_task_id, s.started_at, s.ended_at,
  coalesce((select jsonb_agg(jsonb_build_object('type', ev.type, 'at', ev.at))
              from public.session_event ev where ev.session_id = s.id), '[]'::jsonb)) c
where s.ended_at is not null;
grant select on public.credited_totals to authenticated, service_role;
