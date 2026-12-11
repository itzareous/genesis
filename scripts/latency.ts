// Time from question to first word, and to the end of the reply, over a few turns.
import { Brain } from "../src/brain.js";

const brain = new Brain();
brain.reset();
brain.warm();
await new Promise((r) => setTimeout(r, 4000)); // as at launch: the session starts before the first question
const questions = ["Say just: hello.", "What's seven times six? Just the number.", "Name one planet. One word."];
for (const q of questions) {
  const t0 = Date.now();
  let first = 0;
  const res = await brain.ask(q, "text", { onText: () => { if (!first) first = Date.now() - t0; } });
  console.log(`${String(first).padStart(5)} ms to first word, ${String(Date.now() - t0).padStart(5)} ms total  | ${res.text.slice(0, 40)}`);
}

process.exit(0);
