import { role } from "../_shared/auth.ts";
export const MAX_TRANSCRIPT = 4000; // Unicode scalars; the apps count the same way
export type Project = { id: string; name: string };
export type Card = { id: string; title: string; project_id: string | null };
export type ParsedTask = {
  title: string;
  project_id: string | null;
  /** Suggested name for a project the speaker named that isn't in the list. Only when project_id is null. */
  new_project: string | null;
  estimate_min: number | null;
  estimate_guessed: boolean;
  /** A board card's id. Present only when the request sent a board. */
  task_id?: string | null;
  /** A spoken past range, device-local "YYYY-MM-DD HH:mm". Present only when the request sent `now`. */
  past_from?: string | null;
  past_to?: string | null;
  past_guessed?: boolean;
};
export type Caller = (transcript: string, projects: Project[], board?: Card[], now?: string) => Promise<unknown>;

const WIRE = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/;
/** Day number and minute, read as if UTC: only dates and differences are compared. null unless a real date and time. */
function wire(s: unknown): { day: number; min: number } | null {
  const m = typeof s === "string" ? WIRE.exec(s) : null;
  if (!m) return null;
  const [y, mo, d, h, mi] = m.slice(1).map(Number);
  const t = Date.UTC(y, mo - 1, d, h, mi), back = new Date(t);
  if (h > 23 || mi > 59 || back.getUTCDate() !== d || back.getUTCMonth() !== mo - 1) return null;
  return { day: Math.floor(t / 86_400_000), min: t / 60_000 };
}
export const validNow = (s: unknown): s is string => wire(s) !== null;

/** Kept only when both ends are on `now`'s date or the day before, the same date, end after start, at most 12 h. */
function past(o: Record<string, unknown>, now: string) {
  const f = wire(o.past_from), t = wire(o.past_to), n = wire(now)!;
  const ok = f && t && f.day === t.day && (f.day === n.day ? f.min < n.min : f.day === n.day - 1) && t.min > f.min && t.min - f.min <= 720;
  return ok ? { past_from: o.past_from as string, past_to: o.past_to as string, past_guessed: o.past_guessed === true }
    : { past_from: null, past_to: null, past_guessed: false };
}

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

/** Keeps well-formed tasks: non-empty title, known project or null (else a suggested new project name or null), whole-minute estimate 1–1440 or null. */
export function clean(raw: unknown, projects: Project[], board?: Card[], now?: string): ParsedTask[] {
  const items = (raw as { tasks?: unknown } | null)?.tasks;
  if (!Array.isArray(items)) throw new Error("response has no tasks array");
  const known = new Set(projects.map((p) => p.id));
  const cards = new Set(board?.map((c) => c.id)); // each id is used once, so repeats come back null
  return items.flatMap((t) => {
    if (typeof t !== "object" || t === null) return [];
    const o = t as Record<string, unknown>;
    const title = typeof o.title === "string" ? o.title.trim().slice(0, 200) : "";
    if (!title) return [];
    const pid = typeof o.project_id === "string" && known.has(o.project_id) ? o.project_id : null;
    const np = pid === null && typeof o.new_project === "string" ? o.new_project.trim().slice(0, 60) : "";
    const m = o.estimate_min;
    const est = typeof m === "number" && Number.isInteger(m) && m >= 1 && m <= 1440 ? m : null;
    const task: ParsedTask = { title, project_id: pid, new_project: np || null, estimate_min: est, estimate_guessed: est !== null && o.estimate_guessed === true };
    if (now) {
      const p = past(o, now);
      Object.assign(task, p, p.past_from ? { estimate_min: null, estimate_guessed: false } : {});
    }
    if (!board) return [task];
    return [{ ...task, task_id: typeof o.task_id === "string" && cards.delete(o.task_id) ? o.task_id : null }];
  });
}

export async function handle(req: Request, call: Caller | null): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "method" });
  if (role(req) !== "authenticated") return json(401, { error: "auth" });
  let body: { transcript?: unknown; projects?: unknown; board?: unknown; now?: unknown };
  try { body = await req.json(); } catch { return json(400, { error: "bad_json" }); }
  const transcript = typeof body?.transcript === "string" ? body.transcript.trim() : "";
  if (!transcript) return json(400, { error: "empty" });
  if ([...transcript].length > MAX_TRANSCRIPT) return json(413, { error: "too_long" });
  const projects = (Array.isArray(body.projects) ? body.projects : []).filter(
    (p): p is Project => typeof p?.id === "string" && typeof p?.name === "string",
  ).slice(0, 200).map(({ id, name }) => ({ id, name: name.slice(0, 100) }));
  const board = Array.isArray(body.board)
    ? body.board.filter((c): c is Card => typeof c?.id === "string" && typeof c?.title === "string").slice(0, 200)
      .map(({ id, title, project_id }) => ({ id, title: title.slice(0, 200), project_id: typeof project_id === "string" ? project_id : null }))
    : undefined;
  const now = validNow(body.now) ? body.now : undefined;
  if (!call) return json(503, { error: "ai_unavailable" });
  try {
    return json(200, { tasks: clean(await call(transcript, projects, board, now), projects, board, now) });
  } catch (e) {
    console.error("parse-tasks:", e instanceof Error ? e.message : e);
    return json(502, { error: "ai_failed" });
  }
}
