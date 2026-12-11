// How much of each reply's wait is just starting the Claude Code process (time to its init message)?
import { query } from "@anthropic-ai/claude-agent-sdk";
import { ROOT } from "../src/config.js";

for (const model of ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]) for (let i = 0; i < 2; i++) {
  const t0 = Date.now();
  let init = 0, first = 0;
  for await (const m of query({
    prompt: "Say just: hi.",
    options: { cwd: ROOT, model, effort: "low", settingSources: [], tools: [], persistSession: false, includePartialMessages: true },
  })) {
    if (m.type === "system" && m.subtype === "init" && !init) init = Date.now() - t0;
    if (m.type === "stream_event" && !first && m.event.type === "content_block_delta") first = Date.now() - t0;
  }
  console.log(`${model.padEnd(18)} process ready ${init} ms, first word ${first} ms`);
}
