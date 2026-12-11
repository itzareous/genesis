// Genesis reads photos sent on Telegram (a photo with a question, an image file with no caption, an album).
// Run with GENESIS_TEST=1. The bot first sends the test image to the paired chat (to get real Telegram file ids);
// Genesis's answers go there too.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { TEST } from "../src/config.js";
import { Brain, type ImageInput } from "../src/brain.js";
import { readSetup, Telegram } from "../src/telegram.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/telegram-photo.ts <image.png>");
const png = process.argv[2];
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const s = readSetup();
const upload = async (method: "sendPhoto" | "sendDocument", field: string, file: string, type: string) => {
  const form = new FormData();
  form.append("chat_id", String(s.ownerId));
  form.append("caption", "(Genesis photo test: the image I'll ask about)");
  form.append(field, new Blob([new Uint8Array(readFileSync(file))], { type }), file.split("/").pop());
  const json: any = await (await fetch(`https://api.telegram.org/bot${s.token}/${method}`, { method: "POST", body: form })).json();
  if (!json.ok) throw new Error(json.description);
  return json.result;
};
const heic = join(process.env.TMPDIR ?? "/tmp", "genesis-photo-test.heic");
execFileSync("sips", ["-s", "format", "heic", png, "--out", heic]);
const photoMsg = await upload("sendPhoto", "photo", png, "image/png");
const docMsg = await upload("sendDocument", "document", heic, "image/heic");

const brain = new Brain();
const seen: { text: string; images: number }[] = [];
let answers: string[] = [];
const tg = new Telegram({
  ask: async (text, _canUseTool, images: ImageInput[] = []) => {
    seen.push({ text, images: images.length });
    if (text.startsWith("(2 photos")) return "(album received)";
    const res = await brain.ask(text, "text", { canUseTool: async (_n, input) => ({ behavior: "allow", updatedInput: input }) }, images);
    answers.push(res.text);
    return res.text;
  },
});
const from = { id: s.ownerId };
const chat = { id: s.ownerId, type: "private" };

console.log("== a photo with a question");
await (tg as any).handle(s.token, { message: { chat, from, photo: photoMsg.photo, caption: "What page of the Genesis dashboard is this, and what does the Claude usage tile say?" } }, console.log);
await (tg as any).queue;
console.log(`  Genesis: ${answers[0]}`);
check("it sees the photo and answers from it", seen[0]?.images === 1 && /health/i.test(answers[0] ?? "") && /55/.test(answers[0] ?? ""));

console.log("\n== an iPhone (HEIC) image sent as a file, no caption");
await (tg as any).handle(s.token, { message: { chat, from, document: docMsg.document } }, console.log);
await (tg as any).queue;
console.log(`  Genesis: ${answers[1]}`);
check("converted and understood, without a caption", seen[1]?.images === 1 && /no caption/.test(seen[1].text) && /health|dashboard|genesis/i.test(answers[1] ?? ""));

console.log("\n== an album of two photos");
for (const p of [photoMsg, photoMsg]) {
  await (tg as any).handle(s.token, { message: { chat, from, photo: p.photo, media_group_id: "album-test", caption: p === photoMsg && seen.length === 2 ? "Compare these" : undefined } }, console.log);
}
await new Promise((r) => setTimeout(r, 2500));
await (tg as any).queue;
check("one question with both photos", seen.length === 3 && seen[2].images === 2, JSON.stringify(seen[2]));
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
