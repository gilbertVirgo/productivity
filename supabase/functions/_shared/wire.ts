/** Device-local "YYYY-MM-DD HH:mm", as the apps send `now` and spoken past times. */
const WIRE = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/;
/** Day number and minute, read as if UTC: only dates and differences are compared. null unless a real date and time. */
export function wire(s: unknown): { day: number; min: number } | null {
  const m = typeof s === "string" ? WIRE.exec(s) : null;
  if (!m) return null;
  const [y, mo, d, h, mi] = m.slice(1).map(Number);
  const t = Date.UTC(y, mo - 1, d, h, mi), back = new Date(t);
  if (h > 23 || mi > 59 || back.getUTCDate() !== d || back.getUTCMonth() !== mo - 1) return null;
  return { day: Math.floor(t / 86_400_000), min: t / 60_000 };
}
export const validNow = (s: unknown): s is string => wire(s) !== null;

/** A spoken past range is kept only when both ends are on `now`'s date or the day before, the same date, end after start,
 *  start before now, at most 12 h. */
export function pastOk(from: unknown, to: unknown, now: string): boolean {
  const f = wire(from), t = wire(to), n = wire(now)!;
  return !!(f && t && f.day === t.day && (f.day === n.day ? f.min < n.min : f.day === n.day - 1) && t.min > f.min && t.min - f.min <= 720);
}

export const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
