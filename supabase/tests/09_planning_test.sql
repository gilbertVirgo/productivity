begin;
select plan(9);
select has_column('public', 'task', 'planned_at', 'tasks can be planned');
select col_is_null('public', 'task', 'planned_at', 'null is not planned');
select col_is_pk('public', 'day_plan', array['user_id', 'day'], 'one day plan per user and day');
select col_default_is('public', 'day_plan', 'breaks', '''[]''::jsonb', 'no breaks by default');

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000000a', 'a@test.local'),
  ('00000000-0000-0000-0000-00000000000b', 'b@test.local');
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000a","role":"authenticated"}';

insert into public.task (title, source) values ('Drawn', 'timeline');
select is((select count(*)::int from public.task where source = 'timeline'), 1, 'any task source syncs (R13)');

insert into public.day_plan (day, updated_at, breaks)
  values ('2026-12-16', '2026-12-16 09:00+00', '[{"name": "Lunch", "start": "2026-12-16T12:30:00Z", "minutes": 45}]');
update public.day_plan set breaks = '[]', updated_at = '2026-12-16 08:00+00' where day = '2026-12-16';
select is((select breaks->0->>'name' from public.day_plan), 'Lunch', 'a stale update is skipped');
select ok((select server_updated_at is not null from public.day_plan), 'server stamps the pull cursor');

set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000b","role":"authenticated"}';
select is((select count(*)::int from public.day_plan), 0, 'another user sees no day plans');
select throws_ok(
  $$ insert into public.day_plan (user_id, day) values ('00000000-0000-0000-0000-00000000000a', '2026-12-17') $$,
  '42501', null, 'nor writes one for them');
select * from finish();
rollback;
