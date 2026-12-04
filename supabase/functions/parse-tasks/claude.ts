import Anthropic from "@anthropic-ai/sdk";
import { zodOutputFormat } from "@anthropic-ai/sdk/helpers/zod";
import { z } from "zod";
import type { Caller } from "./parse.ts";

const Task = z.object({
  title: z.string(),
  project_id: z.string().nullable(),
  new_project: z.string().nullable(),
  estimate_min: z.number().nullable(),
  estimate_guessed: z.boolean(),
});
const Past = { past_from: z.string().nullable(), past_to: z.string().nullable(), past_guessed: z.boolean() };
const output = (board: boolean, now: boolean) => {
  const t = now ? Task.extend(Past) : Task;
  return z.object({ tasks: z.array(board ? t.extend({ task_id: z.string().nullable() }) : t) });
};

const SYSTEM = `You turn a freelancer's spoken to-do list into separate tasks.
- One task per distinct action. Title: short and imperative, in the speaker's own words, under 80 characters. Leave out filler ("um", "I need to").
- project_id: the id of a project from the list only when the speaker clearly refers to it (by name or an obvious short form). Otherwise null. Never invent ids.
- new_project: when project_id is null but the task clearly belongs to a client, product or project the speaker names (or strongly implies), a short project name for it (Title Case, 1–3 words, e.g. "Acme Rebrand"). Use the same name for every task of that project. Otherwise null.
- estimate_min: if the speaker states a duration, use it in minutes with estimate_guessed false. Otherwise give a realistic guess in minutes with estimate_guessed true, or null if there's no sensible guess.
- If nothing in the transcript is a task, return an empty list.`;

const BOARD = `
- You are also given the cards already on the speaker's board. task_id: a card's id only when the speaker clearly means that same piece of work, even in different words. Otherwise null. Use each card at most once. Never invent ids. Only list what the speaker mentions.`;

const PAST = `
- You are also given the speaker's local time now ("YYYY-MM-DD HH:mm"). past_from and past_to: only for work the speaker says is already done ("I forgot to enter", "I did", "I picked up"), in the same format, read against now: "1:30" in the afternoon is 13:30 today; "yesterday 4 to 5" is yesterday. "At 1:30 for 40 minutes" gives from and from plus 40. A vague time ("around 2", "after lunch") gives a 30 minute range with past_guessed true. Never later than now. Otherwise both null and past_guessed false. When past_from is set, estimate_min is null.`;

export function claudeCaller(apiKey: string): Caller {
  const client = new Anthropic({ apiKey, maxRetries: 1, timeout: 25_000 });
  return async (transcript, projects, board, now) => {
    const res = await client.messages.parse({
      model: "claude-haiku-5-5",
      max_tokens: 8000,
      system: SYSTEM + (board ? BOARD : "") + (now ? PAST : ""),
      messages: [{ role: "user", content: `${now ? `Now: ${now}\n\n` : ""}Projects:\n${JSON.stringify(projects)}\n\n${board ? `Board:\n${JSON.stringify(board)}\n\n` : ""}Transcript:\n${transcript}` }],
      output_config: { format: zodOutputFormat(output(!!board, !!now)), effort: "low" },
    });
    if (res.stop_reason !== "end_turn" || !res.parsed_output) throw new Error(`no output (stop_reason ${res.stop_reason})`);
    return res.parsed_output;
  };
}
