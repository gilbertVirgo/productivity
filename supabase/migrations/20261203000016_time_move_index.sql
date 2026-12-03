-- Final review M1 (.superpowers/sdd/2026-12-03-change-project/final-review.md): credited_parts reads a stint's moves with
-- `user_id = ? and from_project = ? and started_at <= p_end and ended_at >= p_start`. The (user_id, from_project, started_at) index
-- bounds only the upper end, so every older move of the project was scanned per stint. Bounded by ended_at, a recent stint
-- (close_periods, the share page) reads only moves that end after it starts. Index only: no row or function changes.
create index time_move_user_from_ended_idx on public.time_move (user_id, from_project, ended_at);
