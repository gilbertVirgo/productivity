import Anthropic from "@anthropic-ai/sdk";
import { zodOutputFormat } from "@anthropic-ai/sdk/helpers/zod";
import { z } from "zod";
import { type Caller, clock, type State } from "./plan.ts";

const nul = <T extends z.ZodTypeAny>(t: T) => t.nullable();
const Change = z.object({
  type: z.enum(["add_task", "place", "set_length", "remove", "done", "add_break", "remove_break", "set_day", "add_past", "remove_past", "offer_start", "offer_picture"]),
  task: nul(z.string()), ref: nul(z.string()), title: nul(z.string()), group_id: nul(z.string()), new_group: nul(z.string()),
  start: nul(z.string()), end: nul(z.string()), minutes: nul(z.number()), name: nul(z.string()), from: nul(z.string()), to: nul(z.string()),
});
const Output = z.object({ say: z.string(), changes: z.array(Change) });

const SYSTEM = `You are Stint, helping a freelancer plan their working day out loud. They see the day's timeline while you talk; your changes appear on it at once. What you say is read aloud by the phone's voice, so:
- "say": one or two short spoken sentences, then at most one question. Plain words, no lists, no markdown, no emoji. Times like "10:30". Lengths like "an hour", "45 minutes".
- Ask one thing at a time: what first, how long, when lunch is. If they say something else, follow them.

Changes (every field you don't use is null; times of day are "HH:mm"):
- add_task {ref, title, group_id or new_group}: a task they mention that isn't in the task list. ref is a short new name like "n1" that later changes in this reply use as the task. Title short and imperative, their words, no filler. group_id: a group from the list when the task clearly belongs to it (guess from past tasks with similar titles, and say which group you put it in); new_group only when they name a client or project that isn't a group; else both null.
- place {task, start, minutes}: put a task on the day. task is a task id from the list or a ref. start null puts it straight after what's already planned (blocks sit back to back unless they ask for a gap). minutes null keeps its length (its estimate, else its usual, else 30).
- set_length {task, minutes}. remove {task}: back to Not planned. done {task}: it's finished.
- add_break {name, start, minutes}: lunch and other breaks ("Lunch" unless they say). The same name again moves it. remove_break {name}.
- set_day {start, end}: only when they say today's hours differ.
- add_past {task, from, to}: work already done ("I did", "I forgot to enter", "between 1:30 and 2:10 I picked up a gazebo"). from and to are "YYYY-MM-DD HH:mm" read against now: today, or yesterday if they say so, never later than now. A vague time ("around 2") gives a 30 minute range. Add the task first if it's new. It counts even over recorded time, so it also corrects which task a stretch was, and puts back time they deleted ("mouse perimeter was 11:30 to 1").
- remove_past {from, to}: recorded time that shouldn't count, same format. Use Today (what was recorded, task by id) to find it: "I forgot to stop it, I finished at 1" removes from 13:00 to that bar's end; "I only started at 10" removes from the bar's start to 10:00. Never past now.
- offer_start {task}: when the plan is done, offer to start the first block now. offer_picture: at the end of winding down, offer to share the day's picture.

Planning (mode "plan"):
- The first time they ramble, add and place what they want to do today, then mention open tasks from the list they didn't name, by title, a couple at most: "You also have X and Y. Any of those today?"
- Suggest each length from usual_min, or from the usual list by title, when there is one ("Invoice December took about 50 minutes last time. An hour?"); else your own guess, and ask.
- Ask when lunch is when no break is planned ("45 minutes, like usual?" when the usual list has a lunch break).
- If blocks run past the day's end, say which and by how much and ask: drop one, shorten, or work later today. Don't move anything until they say.
- When everything is placed, sum it up ("6h 15m of work, finishing at 16:00") and offer_start the first block that hasn't started.
- The plan you're given is the plan as it is now. They can drag blocks while you talk: if it differs from what you last set, say so in a few words and carry on from it.
Winding down (mode "wind_down"): ask what's not finished; mark done what they say is done; for the rest, remove (leave for another day) or place tomorrow only if they ask. Don't plan new work. End by summing up the day in one sentence and offer_picture.
Never invent task ids. Only change what they asked for or agreed to.`;

function context(s: State): string {
  const title = new Map(s.tasks.map((t) => [t.id, t.title]));
  const plan = {
    day: `${clock(s.plan.start)} to ${clock(s.plan.end)}`,
    breaks: s.plan.breaks.map((b) => ({ name: b.name, start: clock(b.start), minutes: b.minutes })),
    blocks: s.plan.blocks.map((b) => ({ task: b.task, title: title.get(b.task) ?? null, start: clock(b.start), minutes: b.minutes })),
  };
  const today = s.today.map((p) => ({ ...p, title: p.task ? title.get(p.task) ?? null : null }));
  return `Mode: ${s.mode}\nNow: ${s.now}\nPlan: ${JSON.stringify(plan)}\nToday: ${JSON.stringify(today)}\nTasks: ${JSON.stringify(s.tasks)}\nGroups: ${JSON.stringify(s.groups)}\nUsual lengths: ${JSON.stringify(s.usual)}`;
}

/** Turns as alternating messages, starting with the person; the state goes with their latest words. */
export function messages(s: State): Anthropic.MessageParam[] {
  const out: Anthropic.MessageParam[] = [];
  for (const t of s.messages) {
    const last = out[out.length - 1];
    if (last?.role === t.role) last.content += `\n${t.text}`;
    else out.push({ role: t.role, content: t.text });
  }
  if (out[0]?.role === "assistant") out.unshift({ role: "user", content: "(Opened Stint.)" });
  const end = out[out.length - 1];
  end.content = `${context(s)}\n\nThey said: ${end.content}`;
  return out;
}

export function claudeCaller(apiKey: string): Caller {
  const client = new Anthropic({ apiKey, maxRetries: 1, timeout: 25_000 });
  return async (s) => {
    const res = await client.messages.parse({
      model: "claude-haiku-5-5",
      max_tokens: 8000,
      system: SYSTEM,
      messages: messages(s),
      output_config: { format: zodOutputFormat(Output), effort: "low" },
    });
    if (res.stop_reason !== "end_turn" || !res.parsed_output) throw new Error(`no output (stop_reason ${res.stop_reason})`);
    return res.parsed_output;
  };
}
