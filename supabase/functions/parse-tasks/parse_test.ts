import { assertEquals } from "@std/assert";
import { clean, handle, MAX_TRANSCRIPT, type Caller, type Project } from "./parse.ts";

const P = [{ id: "11111111-1111-1111-1111-111111111111", name: "Northwind" }];

// Gateway-verified JWTs: only the payload matters here.
const jwt = (role: string) => `x.${btoa(JSON.stringify({ role })).replaceAll("=", "")}.y`;
const req = (body: unknown, role = "authenticated", method = "POST") =>
  new Request("http://x/parse-tasks", {
    method,
    headers: { Authorization: `Bearer ${jwt(role)}`, "Content-Type": "application/json" },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
const ok: Caller = async () => ({
  tasks: [
    { title: " Send invoice ", project_id: P[0].id, estimate_min: 15, estimate_guessed: false },
    { title: "   ", project_id: null, estimate_min: null, estimate_guessed: false },
    { title: "Call bank", project_id: "not-a-project", estimate_min: 0, estimate_guessed: true },
  ],
});

Deno.test("clean keeps good tasks, drops empty titles, nulls unknown project and bad estimate, keeps new-project suggestions only without a project", () => {
  const raw = { tasks: [
    { title: "A", project_id: P[0].id, estimate_min: 30, estimate_guessed: true },
    { title: "", project_id: null, estimate_min: null, estimate_guessed: false },
    { title: "B", project_id: "nope", estimate_min: 2000, estimate_guessed: true },
    { title: "C", project_id: null, estimate_min: 12.5, estimate_guessed: false },
    { title: "D", project_id: null, new_project: "  Acme Rebrand ", estimate_min: null, estimate_guessed: false },
    { title: "E", project_id: P[0].id, new_project: "Ignored", estimate_min: null, estimate_guessed: false },
    { title: "F", project_id: null, new_project: "   ", estimate_min: null, estimate_guessed: false },
    "junk",
  ] };
  assertEquals(clean(raw, P), [
    { title: "A", project_id: P[0].id, new_project: null, estimate_min: 30, estimate_guessed: true },
    { title: "B", project_id: null, new_project: null, estimate_min: null, estimate_guessed: false },
    { title: "C", project_id: null, new_project: null, estimate_min: null, estimate_guessed: false },
    { title: "D", project_id: null, new_project: "Acme Rebrand", estimate_min: null, estimate_guessed: false },
    { title: "E", project_id: P[0].id, new_project: null, estimate_min: null, estimate_guessed: false },
    { title: "F", project_id: null, new_project: null, estimate_min: null, estimate_guessed: false },
  ]);
});

Deno.test("clean throws on a response without a tasks array", () => {
  let threw = false;
  try { clean({ nope: 1 }, P); } catch { threw = true; }
  assertEquals(threw, true);
});

Deno.test("200 with cleaned tasks", async () => {
  const r = await handle(req({ transcript: "send invoice, call bank", projects: P }), ok);
  assertEquals(r.status, 200);
  assertEquals(await r.json(), { tasks: [
    { title: "Send invoice", project_id: P[0].id, new_project: null, estimate_min: 15, estimate_guessed: false },
    { title: "Call bank", project_id: null, new_project: null, estimate_min: null, estimate_guessed: false },
  ] });
});

Deno.test("passes the transcript and only well-formed projects to Claude", async () => {
  let seen: unknown[] = [];
  const spy: Caller = async (t, p) => { seen = [t, p]; return { tasks: [] }; };
  await handle(req({ transcript: "  hi  ", projects: [...P, { id: 3 }, "x"] }), spy);
  assertEquals(seen, ["hi", P]);
});

Deno.test("caps projects at 200 and names at 100 chars", async () => {
  let seen: Project[] = [];
  const spy: Caller = async (_t, p) => { seen = p; return { tasks: [] }; };
  const many = Array.from({ length: 250 }, (_, i) => ({ id: `id${i}`, name: i === 0 ? "n".repeat(150) : "p" }));
  await handle(req({ transcript: "hi", projects: many }), spy);
  assertEquals(seen.length, 200);
  assertEquals(seen[0].name.length, 100);
});

Deno.test("error statuses", async () => {
  assertEquals((await handle(req({}, "authenticated", "GET"), ok)).status, 405);
  assertEquals((await handle(req({ transcript: "x" }, "anon"), ok)).status, 401);
  assertEquals((await handle(req({ transcript: "   " }), ok)).status, 400);
  assertEquals((await handle(req({ transcript: "a".repeat(MAX_TRANSCRIPT + 1) }), ok)).status, 413);
  assertEquals((await handle(req({ transcript: "é".repeat(MAX_TRANSCRIPT) }), ok)).status, 200);
  assertEquals((await handle(req({ transcript: "x" }), null)).status, 503);
  assertEquals((await handle(req({ transcript: "x" }), async () => { throw new Error("boom"); })).status, 502);
  assertEquals((await handle(req({ transcript: "x" }), async () => ({ bad: true }))).status, 502);
  const bad = new Request("http://x", { method: "POST", headers: { Authorization: `Bearer ${jwt("authenticated")}` }, body: "{" });
  assertEquals((await handle(bad, ok)).status, 400);
});

Deno.test("board: task_id kept only when it was sent, repeats and unknown become null, junk cards dropped", async () => {
  const card = { id: "c1", title: "Send invoice", project_id: P[0].id };
  let seen: unknown;
  const call: Caller = async (_t, _p, b) => {
    seen = b;
    return { tasks: ["c1", "c1", "nope", 3].map((task_id) => ({ title: "x", project_id: null, estimate_min: null, estimate_guessed: false, task_id })) };
  };
  const r = await handle(req({ transcript: "hi", projects: P, board: [card, { id: 1 }, null] }), call);
  assertEquals((await r.json()).tasks.map((t: { task_id: unknown }) => t.task_id), ["c1", null, null, null]);
  assertEquals(seen, [card]);
});

Deno.test("no board: nothing extra is passed or returned", async () => {
  let seen: unknown = "unset";
  const call: Caller = async (_t, _p, b) => { seen = b; return { tasks: [{ title: "x", task_id: "c1" }] }; };
  const r = await handle(req({ transcript: "hi", projects: P }), call);
  assertEquals(seen, undefined);
  assertEquals("task_id" in (await r.json()).tasks[0], false);
});

const NOW = "2026-12-03 15:20";
const pastTask = (past_from: unknown, past_to: unknown, past_guessed: unknown = false) =>
  ({ title: "Pick up gazebo", project_id: null, new_project: null, estimate_min: 40, estimate_guessed: false, past_from, past_to, past_guessed });

Deno.test("past: today and yesterday ranges kept, estimate cleared", () => {
  const out = clean({ tasks: [pastTask("2026-12-03 13:30", "2026-12-03 14:10"), pastTask("2026-12-02 16:00", "2026-12-02 17:00", true)] }, P, undefined, NOW);
  assertEquals(out.map((t) => [t.past_from, t.past_to, t.past_guessed, t.estimate_min]), [
    ["2026-12-03 13:30", "2026-12-03 14:10", false, null],
    ["2026-12-02 16:00", "2026-12-02 17:00", true, null],
  ]);
});

Deno.test("past: bad ranges dropped, task kept", () => {
  const bad = [
    pastTask("2026-12-03 14:10", "2026-12-03 13:30"), // end before start
    pastTask("2026-12-02 23:30", "2026-12-03 00:30"), // across midnight
    pastTask("2026-12-01 10:00", "2026-12-01 11:00"), // two days back
    pastTask("2026-12-03 00:10", "2026-12-03 12:40"), // over 12 h
    pastTask("1:30pm", "2:10pm"), // malformed
    pastTask("2026-12-03 25:00", "2026-12-03 26:00"), // not a time
    pastTask("2026-02-30 10:00", "2026-02-30 11:00"), // not a date
    pastTask("2026-12-03 16:00", "2026-12-03 17:00"), // still to come
  ];
  const out = clean({ tasks: bad }, P, undefined, NOW);
  assertEquals(out.length, bad.length);
  for (const t of out) assertEquals([t.past_from, t.past_to, t.past_guessed, t.estimate_min], [null, null, false, 40]);
});

Deno.test("past: no now, no past fields; a valid now reaches the caller", async () => {
  assertEquals("past_from" in clean({ tasks: [pastTask("2026-12-03 13:30", "2026-12-03 14:10")] }, P)[0], false);
  let seen: unknown = "unset";
  const call: Caller = async (_t, _p, _b, now) => { seen = now; return { tasks: [pastTask("2026-12-03 13:30", "2026-12-03 14:10")] }; };
  const r = await handle(req({ transcript: "hi", projects: P, now: NOW }), call);
  assertEquals(seen, NOW);
  assertEquals((await r.json()).tasks[0].past_from, "2026-12-03 13:30");
  const r2 = await handle(req({ transcript: "hi", projects: P, now: "yesterday" }), call);
  assertEquals(seen, undefined);
  assertEquals("past_from" in (await r2.json()).tasks[0], false);
});
