import { assertEquals } from "@std/assert";
import { clean, handle, MAX_CHARS, minute, read, type Caller, type State } from "./plan.ts";
import { messages } from "./claude.ts";

const T1 = "11111111-1111-1111-1111-111111111111", G1 = "22222222-2222-2222-2222-222222222222";
const jwt = (role: string) => `x.${btoa(JSON.stringify({ role })).replaceAll("=", "")}.y`;
const req = (body: unknown, role = "authenticated", method = "POST") =>
  new Request("http://x/plan-day", {
    method,
    headers: { Authorization: `Bearer ${jwt(role)}`, "Content-Type": "application/json" },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
const body = (extra: Record<string, unknown> = {}) => ({
  messages: [{ role: "assistant", text: "Morning. What do you want to get done today?" }, { role: "user", text: "Invoice December, then email Ana." }],
  mode: "plan", now: "2026-12-16 08:40",
  plan: { start: 540, end: 1020, breaks: [], blocks: [] },
  tasks: [{ id: T1, title: "Invoice December", group_id: G1, estimate_min: null, usual_min: 50, today_min: 0, done: false }],
  groups: [{ id: G1, name: "Personal" }], usual: [{ title: "invoice december", minutes: 50 }],
  ...extra,
});
const state = read(body()) as State;
const reply = (changes: unknown[]) => ({ say: " Invoice December took about 50 minutes last time. An hour? ", changes });
const c = (type: string, f: Record<string, unknown> = {}) => ({ type, task: null, ref: null, title: null, group_id: null, new_group: null,
  start: null, end: null, minutes: null, name: null, from: null, to: null, ...f });

Deno.test("405, 401 and 400s", async () => {
  assertEquals((await handle(req(null, "authenticated", "GET"), null)).status, 405);
  assertEquals((await handle(req(body(), "anon"), null)).status, 401);
  assertEquals((await handle(req(body({ messages: [] })), null)).status, 400);
  assertEquals((await handle(req(body({ messages: [{ role: "assistant", text: "Hi" }] })), null)).status, 400); // nothing said yet
  assertEquals((await handle(req(body({ now: "16 Dec 8:40" })), null)).status, 400);
  assertEquals((await handle(req(body({ messages: [{ role: "user", text: "x".repeat(MAX_CHARS + 1) }] })), null)).status, 413);
});

Deno.test("503 without a key", async () => {
  const r = await handle(req(body()), null);
  assertEquals([r.status, await r.json()], [503, { error: "ai_unavailable" }]);
});

Deno.test("502 when Claude fails or says nothing", async () => {
  assertEquals((await handle(req(body()), async () => { throw new Error("down"); })).status, 502);
  assertEquals((await handle(req(body()), async () => ({ changes: [] }))).status, 502);
});

Deno.test("the state reaches Claude, cleaned", async () => {
  let seen: State | null = null;
  const spy: Caller = async (s) => { seen = s; return reply([]); };
  const r = await handle(req(body({ tasks: [...body().tasks, { id: 5, title: "bad" }], plan: { start: 540, end: 1020, breaks: [{ name: "Lunch", start: 750, minutes: 45 }, { name: "" }], blocks: [] } })), spy);
  assertEquals(r.status, 200);
  assertEquals(seen!.tasks.length, 1);
  assertEquals(seen!.plan.breaks, [{ name: "Lunch", start: 750, minutes: 45 }]);
  assertEquals(seen!.mode, "plan");
});

Deno.test("changes are cleaned: refs, known tasks, times, lengths", () => {
  const out = clean(reply([
    c("add_task", { ref: "n1", title: " Email Ana ", group_id: "nope", new_group: "Acme" }),
    c("add_task", { ref: "n1", title: "Twice" }),                // a ref used twice
    c("place", { task: T1, start: "09:00", minutes: 60 }),
    c("place", { task: "n1", start: null, minutes: null }),
    c("place", { task: "n9" }),                                   // unknown ref
    c("place", { task: "33333333-3333-3333-3333-333333333333" }), // unknown task
    c("set_length", { task: T1, minutes: 0 }),                    // bad length
    c("set_length", { task: T1, minutes: 45 }),
    c("add_break", { name: null, start: "12:30", minutes: 45 }),
    c("add_break", { name: "Coffee", start: "25:00", minutes: 10 }),
    c("set_day", { start: "09:00", end: "18:00" }),
    c("set_day", { start: "18:00", end: "09:00" }),
    c("remove", { task: T1 }), c("done", { task: "n1" }), c("offer_start", { task: T1 }), c("offer_picture"),
    c("juggle"), "junk",
  ]), state);
  assertEquals(out.say, "Invoice December took about 50 minutes last time. An hour?");
  assertEquals(out.changes, [
    { type: "add_task", ref: "n1", title: "Email Ana", group_id: null, new_group: "Acme" },
    { type: "place", task: T1, start: 540, minutes: 60 },
    { type: "place", task: "n1", start: null, minutes: null },
    { type: "set_length", task: T1, minutes: 45 },
    { type: "add_break", name: "Lunch", start: 750, minutes: 45 },
    { type: "set_day", start: 540, end: 1080 },
    { type: "remove", task: T1 }, { type: "done", task: "n1" }, { type: "offer_start", task: T1 }, { type: "offer_picture" },
  ]);
});

Deno.test("spoken past time: today before now, or yesterday", () => {
  const past = (from: string, to: string) => clean(reply([c("add_past", { task: T1, from, to })]), state).changes.length;
  assertEquals(past("2026-12-16 07:30", "2026-12-16 08:10"), 1);
  assertEquals(past("2026-12-15 16:00", "2026-12-15 17:00"), 1);
  assertEquals(past("2026-12-16 09:00", "2026-12-16 09:30"), 0); // still to come
  assertEquals(past("2026-12-14 16:00", "2026-12-14 17:00"), 0);
  assertEquals(past("2026-12-16 08:10", "2026-12-16 07:30"), 0);
  // Taking recorded time off: same rules, no task needed.
  const cut = (from: string, to: string) => clean(reply([c("remove_past", { from, to })]), state).changes;
  assertEquals(cut("2026-12-16 07:30", "2026-12-16 08:10"), [{ type: "remove_past", from: "2026-12-16 07:30", to: "2026-12-16 08:10" }]);
  assertEquals(cut("2026-12-16 09:00", "2026-12-16 09:30"), []);
});

Deno.test("today's recorded bars go to Claude with their titles", () => {
  const s = read(body({ today: [{ task: T1, from: "2026-12-16 07:30", to: "2026-12-16 08:10" }, { task: null, from: "x", to: 3 }] })) as State;
  assertEquals(s.today.length, 1);
  assertEquals((messages(s)[2].content as string).includes('Today: [{"task":"' + T1 + '","from":"2026-12-16 07:30","to":"2026-12-16 08:10","title":"Invoice December"}]'), true);
});

Deno.test("turns alternate from the person, the state goes with their latest words", () => {
  const m = messages(state);
  assertEquals(m.map((x) => x.role), ["user", "assistant", "user"]);
  const last = m[2].content as string;
  assertEquals(last.includes("Now: 2026-12-16 08:40") && last.includes('"day":"09:00 to 17:00"') && last.endsWith("They said: Invoice December, then email Ana."), true);
});

Deno.test("clock times", () => {
  assertEquals([minute("9:05"), minute("17:00"), minute("24:00"), minute("24:01"), minute("9.05")], [545, 1020, 1440, null, null]);
});
