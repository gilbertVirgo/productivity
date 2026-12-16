begin;
select plan(51);

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000d1', 'moves@test.local'),
  ('00000000-0000-0000-0000-0000000000d2', 'goals@test.local'),
  ('00000000-0000-0000-0000-0000000000d3', 'other@test.local');
update public.profile set timezone = 'Europe/London'
 where user_id in ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000d3');
insert into public.project (id, user_id, name, created_at) values
  ('40000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000d1', 'P', '2026-10-01'),
  ('40000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000d1', 'F', '2026-10-01'),
  ('40000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000d1', 'Q', '2026-10-01');

-- Shared vectors: Shared/Tests/CoreTests/MoveVectorsTests.swift sharedVectors has the same (V9 ids a3, a4 here: ids are unique). Vector k is on 2026-11-k UTC.
create function pg_temp.at(k int, t text) returns timestamptz language sql as $$
  select ('2026-11-' || lpad(k::text, 2, '0') || ' ' || t || '+00')::timestamptz $$;
create function pg_temp.pid(n text) returns uuid language sql as $$
  select case n when 'P' then '40000000-0000-0000-0000-00000000000a'::uuid when 'F' then '40000000-0000-0000-0000-00000000000b'::uuid
                else '40000000-0000-0000-0000-00000000000c'::uuid end $$;
create function pg_temp.stint(k int, s text default '08:40:00.000', e text default '09:52:00.000', brk boolean default true)
returns uuid language plpgsql as $$
declare sid uuid := gen_random_uuid();
begin
  insert into public.session (id, user_id, project_id, started_at, ended_at, end_kind, device)
  values (sid, '00000000-0000-0000-0000-0000000000d1', pg_temp.pid('P'), pg_temp.at(k, s), pg_temp.at(k, e), 'stopped', 'mac');
  if brk then
    insert into public.session_event (user_id, session_id, at, type) values
      ('00000000-0000-0000-0000-0000000000d1', sid, pg_temp.at(k, '09:10:00.000'), 'break_start'),
      ('00000000-0000-0000-0000-0000000000d1', sid, pg_temp.at(k, '09:22:00.000'), 'break_end');
  end if;
  return sid;
end $$;
create function pg_temp.mv(k int, f text, t text, s text, e text, c text default '10:00:00.000', mid uuid default gen_random_uuid())
returns void language sql as $$
  insert into public.time_move (id, user_id, from_project, to_project, started_at, ended_at, created_at)
  values (mid, '00000000-0000-0000-0000-0000000000d1', pg_temp.pid(f), pg_temp.pid(t), pg_temp.at(k, s), pg_temp.at(k, e), pg_temp.at(k, c)) $$;
create function pg_temp.parts(sid uuid) returns text language sql as $$
  select string_agg(format('%s %s-%s %s/%s', pr.name, to_char(ct.part_start at time zone 'UTC', 'HH24:MI:SS.MS'),
                           to_char(ct.part_end at time zone 'UTC', 'HH24:MI:SS.MS'), ct.focused_sec, ct.break_sec), '; ' order by ct.part_start)
    from public.credited_totals ct join public.project pr on pr.id = ct.project_id where ct.session_id = sid $$;
create temp table v (name text primary key, sid uuid);

insert into v values ('1', pg_temp.stint(1)); select pg_temp.mv(1, 'P', 'F', '08:40:00.000', '09:52:00.000');
insert into v values ('2', pg_temp.stint(2)); select pg_temp.mv(2, 'P', 'F', '08:40:00.000', '09:00:00.000');
insert into v values ('3', pg_temp.stint(3)); select pg_temp.mv(3, 'P', 'F', '09:00:00.000', '09:30:00.000');
insert into v values ('4', pg_temp.stint(4)); select pg_temp.mv(4, 'P', 'F', '09:40:00.000', '09:52:00.000');
insert into v values ('5', pg_temp.stint(5)); select pg_temp.mv(5, 'P', 'F', '09:15:00.000', '10:30:00.000');
insert into v values ('6', pg_temp.stint(6)); select pg_temp.mv(6, 'P', 'F', '08:40:00.000', '09:52:00.000');
  select pg_temp.mv(6, 'P', 'Q', '08:40:00.000', '09:52:00.000', '10:05:00.000');
insert into v values ('7', pg_temp.stint(7)); select pg_temp.mv(7, 'P', 'F', '08:40:00.000', '09:52:00.000');
  select pg_temp.mv(7, 'P', 'P', '09:00:00.000', '09:52:00.000', '10:05:00.000');
insert into v values ('8', pg_temp.stint(8));
  select pg_temp.mv(8, 'P', 'F', '08:40:00.000', '09:20:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000a1');
  select pg_temp.mv(8, 'P', 'Q', '09:00:00.000', '09:52:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000a2');
insert into v values ('9', pg_temp.stint(9));
  select pg_temp.mv(9, 'P', 'F', '08:40:00.000', '09:20:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000a3');
  select pg_temp.mv(9, 'P', 'Q', '09:00:00.000', '09:52:00.000', '10:00:00.001', '50000000-0000-0000-0000-0000000000a4');
insert into v values ('10', pg_temp.stint(10, '08:39:59.999')); select pg_temp.mv(10, 'P', 'F', '08:40:00.001', '09:52:00.000');
insert into v values ('11a', pg_temp.stint(11, '08:00:00.000', '08:40:00.000', false)), ('11b', pg_temp.stint(11));
  select pg_temp.mv(11, 'P', 'F', '08:39:59.999', '09:52:00.000');
insert into v values ('12', pg_temp.stint(12)); select pg_temp.mv(12, 'Q', 'F', '08:40:00.000', '09:52:00.000');
insert into v values ('13', pg_temp.stint(13)); select pg_temp.mv(13, 'P', 'F', '09:00:00.000', '09:00:00.000');
insert into v values ('14', pg_temp.stint(14)); select pg_temp.mv(14, 'P', 'F', '10:00:00.000', '11:00:00.000');
insert into v values ('15', pg_temp.stint(15));
  select pg_temp.mv(15, 'P', 'F', '08:40:00.000', '09:52:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000b2');
  select pg_temp.mv(15, 'P', 'Q', '08:40:00.000', '09:52:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000b1');
insert into v values ('16', pg_temp.stint(16)); select pg_temp.mv(16, 'P', 'F', '09:00:00.400', '09:30:00.600');

create function pg_temp.of(n text) returns text language sql as $$ select pg_temp.parts((select sid from v where name = n)) $$;
select is(pg_temp.of('1'), 'F 08:40:00.000-09:52:00.000 3600/720', 'V1 whole');
select is(pg_temp.of('2'), 'F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720', 'V2 start');
select is(pg_temp.of('3'), 'P 08:40:00.000-09:00:00.000 1200/0; F 09:00:00.000-09:30:00.000 1080/720; P 09:30:00.000-09:52:00.000 1320/0', 'V3 middle, break inside');
select is(pg_temp.of('4'), 'P 08:40:00.000-09:40:00.000 2880/720; F 09:40:00.000-09:52:00.000 720/0', 'V4 end');
select is(pg_temp.of('5'), 'P 08:40:00.000-09:15:00.000 1800/300; F 09:15:00.000-09:52:00.000 1800/420', 'V5 break across the edge, move past the end');
select is(pg_temp.of('6'), 'Q 08:40:00.000-09:52:00.000 3600/720', 'V6 chained: newest wins');
select is(pg_temp.of('7'), 'F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720', 'V7 moved back');
select is(pg_temp.of('8'), 'F 08:40:00.000-09:20:00.000 1800/600; Q 09:20:00.000-09:52:00.000 1800/120', 'V8 same ms: lower id');
select is(pg_temp.of('9'), 'F 08:40:00.000-09:00:00.000 1200/0; Q 09:00:00.000-09:52:00.000 2400/720', 'V9 one ms newer wins');
select is(pg_temp.of('10'), 'F 08:39:59.999-09:52:00.000 3601/720', 'V10 an edge 2 ms off is the stint''s');
select is(pg_temp.of('11a'), 'P 08:00:00.000-08:40:00.000 2400/0', 'V11 the stint before keeps its last second');
select is(pg_temp.of('11b'), 'F 08:40:00.000-09:52:00.000 3600/720', 'V11 the moved stint is whole');
select is(pg_temp.of('12'), 'P 08:40:00.000-09:52:00.000 3600/720', 'V12 another project''s move');
select is(pg_temp.of('13'), 'P 08:40:00.000-09:52:00.000 3600/720', 'V13 empty move');
select is(pg_temp.of('14'), 'P 08:40:00.000-09:52:00.000 3600/720', 'V14 move outside');
select is(pg_temp.of('15'), 'Q 08:40:00.000-09:52:00.000 3600/720', 'V15 lower id wins the tie');
select is(pg_temp.of('16'), 'P 08:40:00.000-09:00:00.400 1200/0; F 09:00:00.400-09:30:00.600 1080/720; P 09:30:00.600-09:52:00.000 1320/0', 'V16 fractional edges');
-- Task first (spec 2026-12-15 §2): the vectors V17-V24 in MoveVectorsTests.swift taskVectors. T1 in P, T2 in F, T3 no group, T4 in Q.
insert into public.task (id, user_id, project_id, title) values
  ('42000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d1', '40000000-0000-0000-0000-00000000000a', 'T1'),
  ('42000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d1', '40000000-0000-0000-0000-00000000000b', 'T2'),
  ('42000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-0000000000d1', null, 'T3'),
  ('42000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-0000000000d1', '40000000-0000-0000-0000-00000000000c', 'T4');
create function pg_temp.tid(n text) returns uuid language sql as $$ select ('42000000-0000-0000-0000-00000000000' || substr(n, 2))::uuid $$;
create function pg_temp.tstint(k int, task text, rec text default null, idle boolean default false)
returns uuid language plpgsql as $$
declare sid uuid := pg_temp.stint(k);
begin
  update public.session set project_id = case when rec is null then null else pg_temp.pid(rec) end, first_task_id = pg_temp.tid(task) where id = sid;
  if idle then
    insert into public.session_event (user_id, session_id, at, type) values
      ('00000000-0000-0000-0000-0000000000d1', sid, pg_temp.at(k, '09:30:00.000'), 'idle_start'),
      ('00000000-0000-0000-0000-0000000000d1', sid, pg_temp.at(k, '09:40:00.000'), 'idle_end');
  end if;
  return sid;
end $$;
create function pg_temp.km(k int, kind text, s text, e text, c text default '10:00:00.000', task text default null, cancels uuid default null,
                           mid uuid default gen_random_uuid()) returns uuid language sql as $$
  insert into public.time_move (id, user_id, kind, task_id, cancels, started_at, ended_at, created_at)
  values (mid, '00000000-0000-0000-0000-0000000000d1', kind, case when task is null then null else pg_temp.tid(task) end, cancels,
          pg_temp.at(k, s), pg_temp.at(k, e), pg_temp.at(k, c)) returning id $$;
create function pg_temp.told(n text) returns text language sql as $$
  select string_agg(format('%s/%s %s-%s %s/%s', coalesce(pr.name, '-'), coalesce(tk.title, '-'), to_char(ct.part_start at time zone 'UTC', 'HH24:MI'),
                           to_char(ct.part_end at time zone 'UTC', 'HH24:MI'), ct.focused_sec, ct.break_sec), '; ' order by ct.part_start)
    from public.credited_totals ct left join public.project pr on pr.id = ct.project_id left join public.task tk on tk.id = ct.task_id
   where ct.session_id = (select sid from v where name = n) $$;
insert into v values ('17', pg_temp.tstint(17, 'T1')); select pg_temp.km(17, 'task', '09:00:00.000', '09:30:00.000', task => 'T2');
insert into v values ('18', pg_temp.tstint(18, 'T1', idle => true)); select pg_temp.km(18, 'focus', '09:25:00.000', '09:45:00.000');
insert into v values ('19', pg_temp.tstint(19, 'T1', idle => true)); select pg_temp.km(19, 'focus', '08:40:00.000', '09:52:00.000');
insert into v values ('20', pg_temp.tstint(20, 'T1')); select pg_temp.km(20, 'remove', '09:00:00.000', '09:30:00.000');
insert into v values ('21', pg_temp.tstint(21, 'T1')); select pg_temp.km(21, 'task', '08:40:00.000', '09:52:00.000', task => 'T2');
  select pg_temp.km(21, 'cancel', '08:40:00.000', '09:52:00.000', '10:10:00.000',
                    cancels => pg_temp.km(21, 'remove', '08:40:00.000', '09:52:00.000', '10:05:00.000'));
insert into v values ('22', pg_temp.tstint(22, 'T4', 'P'));
insert into v values ('23', pg_temp.tstint(23, 'T3'));
insert into v values ('24', pg_temp.tstint(24, 'T1')); select pg_temp.mv(24, 'P', 'F', '08:40:00.000', '09:52:00.000');
select is(pg_temp.told('17'), 'P/T1 08:40-09:00 1200/0; F/T2 09:00-09:30 1080/720; P/T1 09:30-09:52 1320/0', 'V17 task move: its group follows the task');
select is(pg_temp.told('18'), 'P/T1 08:40-09:25 1980/720; P/T1 09:25-09:45 1200/0; P/T1 09:45-09:52 420/0', 'V18 focus counts idle as focused');
select is(pg_temp.told('19'), 'P/T1 08:40-09:52 3600/720', 'V19 focus over the whole stint');
select is(pg_temp.told('20'), 'P/T1 08:40-09:00 1200/0; P/T1 09:30-09:52 1320/0', 'V20 remove counts for nothing');
select is(pg_temp.told('21'), 'F/T2 08:40-09:52 3600/720', 'V21 cancel: as before the remove, older moves included');
select is(pg_temp.told('22'), 'Q/T4 08:40-09:52 3600/720', 'V22 a stint with a task counts for the task''s group, not the recorded one');
select is(pg_temp.told('23'), '-/T3 08:40-09:52 3600/720', 'V23 a task with no group');
select is(pg_temp.told('24'), 'P/T1 08:40-09:52 3600/720', 'V24 a project move needs the recorded project');
select is((select first_task_id from public.session_totals where session_id = (select sid from v where name = '23')),
          '42000000-0000-0000-0000-000000000003'::uuid, 'session_totals lists the task');
select is((select project_id from public.session where id = (select sid from v where name = '23')), null, 'a stint needs no project');
update public.task set project_id = '40000000-0000-0000-0000-00000000000b' where id = '42000000-0000-0000-0000-000000000003';
select is(pg_temp.told('23'), 'F/T3 08:40-09:52 3600/720', 'changing a task''s group moves its time');

select is((select project_id from public.session_totals where session_id = (select sid from v where name = '1')),
          '40000000-0000-0000-0000-00000000000a'::uuid, 'session_totals still says the recorded project');

-- Goals (spec §8): the new project's closed goal rises, the old one's never falls. d2: S and Fs (shared), 1 h every day.
insert into public.project (id, user_id, name, created_at, daily_hours_goal, daily_goal_days, shared, share_alias) values
  ('41000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d2', 'S', '2026-11-01', 1, '{1,2,3,4,5,6,7}', false, ''),
  ('41000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d2', 'Fs', '2026-11-01', 1, '{1,2,3,4,5,6,7}', true, 'Client');
insert into public.session (user_id, project_id, started_at, ended_at, end_kind) values
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000001', '2026-11-25 09:00+00', '2026-11-25 10:00+00', 'stopped'),
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000002', '2026-11-24 09:00+00', '2026-11-24 10:00+00', 'stopped'),
  -- 59m 59s: closes as (1.00, missed), since close_periods rounds
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000002', '2026-11-23 09:00+00', '2026-11-23 09:59:59.9+00', 'stopped');
create function pg_temp.res(pid text, d date) returns text language sql as $$
  select (actual, met)::text from public.goal_result where project_id = pid::uuid and period = 'day' and period_start = d and goal_kind = 'hours' $$;
select public.close_periods('2026-11-26 12:00+00');
select is(pg_temp.res('41000000-0000-0000-0000-000000000001', '2026-11-25'), '(1.00,t)', 'S met on the 25th');
select is(pg_temp.res('41000000-0000-0000-0000-000000000002', '2026-11-25'), '(0.00,f)', 'Fs missed on the 25th');
-- The 25th's hour goes to Fs; the 24th's hour of Fs goes to S. Both after their days closed.
insert into public.time_move (user_id, from_project, to_project, started_at, ended_at, created_at) values
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000001', '41000000-0000-0000-0000-000000000002',
   '2026-11-25 09:00+00', '2026-11-25 10:00+00', '2026-11-26 12:30+00'),
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000002', '41000000-0000-0000-0000-000000000001',
   '2026-11-24 09:00+00', '2026-11-24 10:00+00', '2026-11-26 12:30+00');
select public.close_periods('2026-11-26 13:00+00');
select is(pg_temp.res('41000000-0000-0000-0000-000000000002', '2026-11-25'), '(1.00,t)', 'the new project''s closed day rises');
select is(pg_temp.res('41000000-0000-0000-0000-000000000001', '2026-11-25'), '(1.00,t)', 'the old project''s closed day never falls');
select is((select count(*)::int from public.point_event p join public.goal_result g on g.id = p.ref_id
            where g.project_id = '41000000-0000-0000-0000-000000000002' and g.period_start = '2026-11-25'), 1,
          'rising to met pays the goal once (B15 accepted: moving it around can pay again)');

-- Share page (R7, B9): moved time counts for the project it moved to; a closed day this week stays as its result says.
insert into public.share_link (user_id, friend_label) values ('00000000-0000-0000-0000-0000000000d2', 'Sam');
create function pg_temp.page() returns jsonb language sql as $$
  select public.share_data_at((select token from public.share_link where user_id = '00000000-0000-0000-0000-0000000000d2'), '2026-11-26 13:00+00') $$;
select is(jsonb_path_query_first(pg_temp.page(), '$.projects[0].days[*] ? (@.date == "2026-11-25")') ->> 'status', 'met',
          'time moved onto a shared project counts on the page');
select is(jsonb_path_query_first(pg_temp.page(), '$.projects[0].days[*] ? (@.date == "2026-11-24")') ->> 'status', 'met',
          'a closed day moved away from stays met, as its result (B9: keep it met)');
select is((pg_temp.page() ->> 'updated_at')::timestamptz, '2026-11-25 10:00+00'::timestamptz, 'updated_at is the last part on a shared project (R7)');
select is(public.share_data_at((select token from public.share_link where user_id = '00000000-0000-0000-0000-0000000000d2'),
                               '2026-12-30 12:00+00') ->> 'updated_at', null, 'updated_at looks back only to last week, as far as the page shows');
-- A missed closed day never reads as reaching its target, and keeps the target it was closed with.
update public.project set daily_hours_goal = 2 where id = '41000000-0000-0000-0000-000000000002';
create function pg_temp.day23() returns jsonb language sql as $$
  select jsonb_path_query_first(pg_temp.page(), '$.projects[0].days[*] ? (@.date == "2026-11-23")') $$;
select is(pg_temp.day23() ->> 'status', 'missed', 'a day closed short is missed');
select is((pg_temp.day23() ->> 'actual')::numeric, 0.99, 'its hours are floored, not the result''s rounded 1.00');
select is((pg_temp.day23() ->> 'target')::numeric, 1::numeric, 'its target is the one it was closed with');

-- Rows: append-only, the client's created_at, owner only (R13).
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated"}';
insert into public.time_move (id, from_project, to_project, started_at, ended_at, created_at) values
  ('50000000-0000-0000-0000-0000000000c1', '40000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000b',
   '2026-11-20 08:00+00', '2026-11-20 09:00+00', '2026-11-20 09:30:00.123+00');
select is((select created_at from public.time_move where id = '50000000-0000-0000-0000-0000000000c1'),
          '2026-11-20 09:30:00.123+00'::timestamptz, 'created_at is the client''s');
select throws_ok($$ update public.time_move set to_project = '40000000-0000-0000-0000-00000000000c' $$, '42501', null,
                 'a client cannot edit a move');
select throws_ok($$ delete from public.time_move $$, '42501', null, 'a client cannot delete a move');
select is((select to_project from public.time_move where id = '50000000-0000-0000-0000-0000000000c1'),
          '40000000-0000-0000-0000-00000000000b'::uuid, 'a move is never edited or deleted by a client');
select lives_ok($$ insert into public.time_move (id, from_project, to_project, started_at, ended_at, created_at) values
  ('50000000-0000-0000-0000-0000000000c1', '40000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000c',
   '2026-11-20 08:00+00', '2026-11-20 09:00+00', now()) on conflict (id) do nothing $$, 'a move sent again is ignored');
select is((select count(distinct user_id)::int from public.credited_totals), 1, 'credited_totals shows only your own');
reset role;
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-0000000000d3","role":"authenticated"}';
select is((select count(*)::int from public.time_move), 0, 'another user sees no moves');
select throws_ok($$ insert into public.time_move (from_project, to_project, started_at, ended_at, created_at) values
  ('40000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000a', now(), now(), now()) $$,
  '23503', null, 'cannot move another user''s project');
reset role;
set local role anon;
select throws_ok($$ select * from public.credited_parts('00000000-0000-0000-0000-0000000000d1', '40000000-0000-0000-0000-00000000000a', null, now(), now(), '[]') $$,
                 '42501', null, 'anon cannot call credited_parts');
reset role;
select has_index('public', 'time_move', 'time_move_user_from_ended_idx', array['user_id', 'from_project', 'ended_at'],
  'credited_parts can bound its scan by ended_at (migration 16)');
select * from finish();
rollback;
