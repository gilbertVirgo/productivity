import { role } from "../_shared/auth.ts";
import { json, pastOk, validNow } from "../_shared/wire.ts";

export const MAX_CHARS = 20_000; // the whole conversation, Unicode scalars
export type Turn = { role: "user" | "assistant"; text: string };
export type Break = { name: string; start: number; minutes: number };
export type Block = { task: string; start: number; minutes: number };
export type Plan = { start: number; end: number; breaks: Break[]; blocks: Block[] };
export type Task = { id: string; title: string; group_id: string | null; estimate_min: number | null; usual_min: number | null; today_min: number; done: boolean };
export type Group = { id: string; name: string };
export type Usual = { title: string; minutes: number };
export type Past = { task: string | null; from: string; to: string };
/** What Claude is given: everything as the apps sent it, cleaned. */
export type State = { messages: Turn[]; mode: "plan" | "wind_down"; now: string; plan: Plan; tasks: Task[]; groups: Group[]; usual: Usual[]; today: Past[] };
export type Caller = (s: State) => Promise<unknown>;

const TYPES = ["add_task", "place", "set_length", "remove", "done", "add_break", "remove_break", "set_day", "add_past", "remove_past", "offer_start", "offer_picture"] as const;
export type Change = { type: (typeof TYPES)[number] } & Record<string, unknown>;

const str = (v: unknown, max: number) => typeof v === "string" ? v.trim().slice(0, max) : "";
const int = (v: unknown, lo: number, hi: number) => typeof v === "number" && Number.isInteger(v) && v >= lo && v <= hi ? v : null;
const arr = (v: unknown) => Array.isArray(v) ? v as Record<string, unknown>[] : [];

/** "HH:mm" to minutes from midnight, and back. */
export function minute(s: unknown): number | null {
  const m = typeof s === "string" ? /^(\d{1,2}):(\d{2})$/.exec(s.trim()) : null;
  if (!m) return null;
  const h = Number(m[1]), mi = Number(m[2]);
  return h <= 24 && mi <= 59 && h * 60 + mi <= 1440 ? h * 60 + mi : null;
}
export const clock = (m: number) => `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;

/** The request, cleaned; null when it can't be planned from. */
export function read(body: Record<string, unknown>): State | { error: string; status: number } {
  const messages = arr(body.messages).filter((t) => (t?.role === "user" || t?.role === "assistant") && typeof t?.text === "string")
    .slice(-60).map((t) => ({ role: t.role as Turn["role"], text: (t.text as string).trim() })).filter((t) => t.text);
  if (!messages.length || messages[messages.length - 1].role !== "user") return { error: "empty", status: 400 };
  if (messages.reduce((n, t) => n + [...t.text].length, 0) > MAX_CHARS) return { error: "too_long", status: 413 };
  if (!validNow(body.now)) return { error: "now", status: 400 };
  const p = (body.plan ?? {}) as Record<string, unknown>;
  const start = int(p.start, 0, 1440) ?? 540, end = int(p.end, 0, 1440) ?? 1020;
  const plan: Plan = {
    start, end: Math.max(end, start),
    breaks: arr(p.breaks).flatMap((b) => {
      const s = int(b?.start, 0, 1440), m = int(b?.minutes, 1, 720), n = str(b?.name, 40);
      return s !== null && m !== null && n ? [{ name: n, start: s, minutes: m }] : [];
    }).slice(0, 20),
    blocks: arr(p.blocks).flatMap((b) => {
      const s = int(b?.start, 0, 1440), m = int(b?.minutes, 1, 1440);
      return typeof b?.task === "string" && s !== null && m !== null ? [{ task: b.task, start: s, minutes: m }] : [];
    }).slice(0, 100),
  };
  const tasks: Task[] = arr(body.tasks).filter((t) => typeof t?.id === "string" && typeof t?.title === "string").slice(0, 200).map((t) => ({
    id: t.id as string, title: str(t.title, 200), group_id: typeof t.group_id === "string" ? t.group_id : null,
    estimate_min: int(t.estimate_min, 1, 1440), usual_min: int(t.usual_min, 1, 1440), today_min: int(t.today_min, 0, 1440) ?? 0, done: t.done === true,
  }));
  const groups = arr(body.groups).filter((g) => typeof g?.id === "string" && typeof g?.name === "string").slice(0, 200)
    .map((g) => ({ id: g.id as string, name: str(g.name, 100) }));
  const usual = arr(body.usual).flatMap((u) => {
    const m = int(u?.minutes, 1, 1440), t = str(u?.title, 200);
    return m !== null && t ? [{ title: t, minutes: m }] : [];
  }).slice(0, 150);
  const today = arr(body.today).filter((p) => typeof p?.from === "string" && typeof p?.to === "string").slice(0, 100)
    .map((p) => ({ task: typeof p.task === "string" ? p.task : null, from: p.from as string, to: p.to as string }));
  return { messages, mode: body.mode === "wind_down" ? "wind_down" : "plan", now: body.now as string, plan, tasks, groups, usual, today };
}

/** Keeps the words and each well-formed change: tasks it knows (or added earlier in the same reply), times of day as minutes,
 *  lengths 1 to 720 minutes, past ranges today or yesterday and before now. Anything else is dropped. */
export function clean(raw: unknown, s: State): { say: string; changes: Change[] } {
  const r = raw as { say?: unknown; changes?: unknown } | null;
  if (typeof r?.say !== "string") throw new Error("response has no say");
  const known = new Set(s.tasks.map((t) => t.id)), groups = new Set(s.groups.map((g) => g.id)), refs = new Set<string>();
  const task = (v: unknown) => typeof v === "string" && (known.has(v) || refs.has(v)) ? v : null;
  const changes = arr(r.changes).flatMap((c): Change[] => {
    const t = task(c?.task), mins = int(c?.minutes, 1, 720), start = minute(c?.start);
    switch (c?.type) {
      case "add_task": {
        const ref = str(c.ref, 20), title = str(c.title, 200);
        if (!ref || !title || refs.has(ref) || known.has(ref)) return [];
        refs.add(ref);
        const gid = typeof c.group_id === "string" && groups.has(c.group_id) ? c.group_id : null;
        return [{ type: "add_task", ref, title, group_id: gid, new_group: gid === null ? str(c.new_group, 60) || null : null }];
      }
      case "place": return t ? [{ type: "place", task: t, start, minutes: mins }] : [];
      case "set_length": return t && mins ? [{ type: "set_length", task: t, minutes: mins }] : [];
      case "remove": case "done": case "offer_start": return t ? [{ type: c.type, task: t }] : [];
      case "add_break": {
        const name = str(c.name, 40) || "Lunch";
        return start !== null && mins ? [{ type: "add_break", name, start, minutes: mins }] : [];
      }
      case "remove_break": return str(c.name, 40) ? [{ type: "remove_break", name: str(c.name, 40) }] : [];
      case "set_day": {
        const end = minute(c.end);
        return start !== null && end !== null && end > start ? [{ type: "set_day", start, end }] : [];
      }
      case "add_past": return t && pastOk(c.from, c.to, s.now) ? [{ type: "add_past", task: t, from: c.from, to: c.to }] : [];
      case "remove_past": return pastOk(c.from, c.to, s.now) ? [{ type: "remove_past", from: c.from, to: c.to }] : [];
      case "offer_picture": return [{ type: "offer_picture" }];
      default: return [];
    }
  });
  return { say: r.say.trim().slice(0, 600), changes };
}

export async function handle(req: Request, call: Caller | null): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "method" });
  if (role(req) !== "authenticated") return json(401, { error: "auth" });
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json(400, { error: "bad_json" }); }
  if (typeof body !== "object" || body === null) return json(400, { error: "bad_json" });
  const s = read(body);
  if ("error" in s) return json(s.status, { error: s.error });
  if (!call) return json(503, { error: "ai_unavailable" });
  try {
    return json(200, clean(await call(s), s));
  } catch (e) {
    console.error("plan-day:", e instanceof Error ? e.message : e);
    return json(502, { error: "ai_failed" });
  }
}
