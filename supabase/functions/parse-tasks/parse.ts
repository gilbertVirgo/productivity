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
};
export type Caller = (transcript: string, projects: Project[], board?: Card[]) => Promise<unknown>;

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

/** Keeps well-formed tasks: non-empty title, known project or null (else a suggested new project name or null), whole-minute estimate 1–1440 or null. */
export function clean(raw: unknown, projects: Project[], board?: Card[]): ParsedTask[] {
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
    const task = { title, project_id: pid, new_project: np || null, estimate_min: est, estimate_guessed: est !== null && o.estimate_guessed === true };
    if (!board) return [task];
    return [{ ...task, task_id: typeof o.task_id === "string" && cards.delete(o.task_id) ? o.task_id : null }];
  });
}

export async function handle(req: Request, call: Caller | null): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "method" });
  if (role(req) !== "authenticated") return json(401, { error: "auth" });
  let body: { transcript?: unknown; projects?: unknown; board?: unknown };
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
  if (!call) return json(503, { error: "ai_unavailable" });
  try {
    return json(200, { tasks: clean(await call(transcript, projects, board), projects, board) });
  } catch (e) {
    console.error("parse-tasks:", e instanceof Error ? e.message : e);
    return json(502, { error: "ai_failed" });
  }
}
