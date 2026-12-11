// End-to-end voice turn without a mic: synthesise a question with `say`, transcribe, ask, speak the reply.
import { execFileSync } from "node:child_process";
import { Brain } from "../src/brain.js";
import { transcribe } from "../src/voice/listener.js";
import { Speaker } from "../src/voice/speaker.js";

const brain = new Brain();
const speaker = new Speaker();
for (const spoken of process.argv.slice(2)) {
  execFileSync("say", ["-v", "Daniel", "-o", "data/q.aiff", spoken]);
  execFileSync("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-i", "data/q.aiff", "-ac", "1", "-ar", "16000", "data/q.wav"]);
  let t = Date.now();
  const heard = await transcribe("data/q.wav");
  console.log(`heard (${Date.now() - t}ms): ${heard}`);
  t = Date.now();
  let first = 0;
  const r = await brain.ask(heard, "voice", {
    onText: (d) => { if (!first) first = Date.now() - t; process.stdout.write(d); speaker.push(d); },
    onTool: (n, i) => console.log(`\n  [tool] ${n} ${JSON.stringify(i)}`),
  });
  speaker.flush();
  console.log(`\n  first words after ${first}ms, done in ${Date.now() - t}ms, ok=${r.ok}\n`);
  await speaker.idle();
}
process.exit(0);
