import { execFileSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA } from "../src/config.js";
import { startVoice } from "../src/voice/tts.js";
import { readSetup, voiceNote } from "../src/telegram.js";

/** Render a reply as a Telegram voice note; with --send, send it to the paired chat. */
const text = process.argv.find((a, i) => i > 1 && !a.startsWith("--")) ??
  "Done. Your **3pm** with Sam is moved to tomorrow at 10, and I've sent him the update. Anything else?";
console.log("voice server:", await startVoice());
const t = Date.now();
const ogg = await voiceNote(text);
if (!ogg) throw new Error("no voice note");
const file = join(DATA, "voice-reply-test.ogg");
writeFileSync(file, ogg);
console.log(`rendered ${ogg.length} bytes in ${Date.now() - t} ms`);
console.log(execFileSync("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name,sample_rate,channels:format=duration", "-of", "compact", file]).toString().trim());
if (process.argv.includes("--send")) {
  const s = readSetup();
  const form = new FormData();
  form.append("chat_id", String(s.ownerId));
  form.append("caption", "Voice reply test from Genesis");
  form.append("voice", new Blob([new Uint8Array(ogg)], { type: "audio/ogg" }), "genesis.ogg");
  const res: any = await (await fetch(`https://api.telegram.org/bot${s.token}/sendVoice`, { method: "POST", body: form })).json();
  console.log("sendVoice:", res.ok ? `ok (duration ${res.result.voice?.duration}s)` : res.description);
}
process.exit(0);
