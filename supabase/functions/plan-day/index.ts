import { handle } from "./plan.ts";
import { claudeCaller } from "./claude.ts";

const key = Deno.env.get("ANTHROPIC_API_KEY");
const call = key ? claudeCaller(key) : null; // no key: 503, and the apps say planning by talking isn't available

Deno.serve((req) => handle(req, call));
