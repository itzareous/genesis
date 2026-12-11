// Hands-free check: synthesise phrases, run them through the engine as utterances, print the protocol output.
import { execFileSync, spawn } from "node:child_process";
const phrases = process.argv.slice(2);
const files = phrases.map((p, i) => {
  execFileSync("say", ["-v", "Daniel", "-o", `data/w${i}.aiff`, p]);
  execFileSync("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-i", `data/w${i}.aiff`, "-ac", "1", "-ar", "16000", `data/w${i}.wav`]);
  return `${process.cwd()}/data/w${i}.wav`;
});
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "inherit"], env: { ...process.env, GENESIS_TEST: "1" } });
let i = 0;
const next = () => {
  if (i >= files.length) return setTimeout(() => core.kill(), 500);
  console.log(`\n>>> "${phrases[i]}"`);
  core.stdin.write(JSON.stringify({ t: "utterance", path: files[i++], followUp: false }) + "\n");
};
core.stdout.on("data", (d) => {
  for (const line of String(d).split("\n").filter(Boolean)) {
    const m = JSON.parse(line);
    if (m.t === "delta") process.stdout.write(m.text);
    else if (m.t !== "state" || m.s === "idle") console.log(JSON.stringify(m));
    if (m.t === "ready" || m.t === "ignored" || (m.t === "state" && m.s === "idle")) setTimeout(next, 300);
  }
});
