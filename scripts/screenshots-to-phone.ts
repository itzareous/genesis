// Screenshots to the phone: one final screen per request (not one per step), no duplicate when Genesis has just sent
// that screen itself, and chosen screenshots spaced out in code. Uses a fake Telegram server: nothing is really sent.
import { createServer } from "node:http";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const photos: string[] = [];
const server = createServer((req, res) => {
  let body = "";
  req.on("data", (c) => (body += c.toString("latin1")));
  req.on("end", () => {
    if (req.url?.endsWith("/sendPhoto")) photos.push(body.match(/name="caption"\r\n\r\n([^\r]*)/)?.[1] ?? "?");
    res.setHeader("Content-Type", "application/json");
    res.end(JSON.stringify({ ok: true, result: {} }));
  });
});
await new Promise<void>((r) => server.listen(0, r));
process.env.GENESIS_TELEGRAM_API = `http://127.0.0.1:${(server.address() as any).port}`;
const { finalScreenTo } = await import("../src/telegram.js");
const { noteScreenshot, shareScreen, shareScreenshotsWith, SHARE_GAP_MS } = await import("../src/tools/screen.js");
const shot = (n: number) => Buffer.from(`jpeg-${n}`);
shareScreenshotsWith(async (_jpeg, caption) => {
  photos.push(`chosen: ${caption}`);
  return true;
});

// A phone request that clicks around eight times: only the end result goes out.
let finish = finalScreenTo("t", 1);
for (let i = 1; i <= 8; i++) noteScreenshot(shot(i), `step ${i}`);
await finish();
check("eight steps → one photo, of where it ended up", photos.length === 1 && photos[0] === "Where it ended up", photos.join(" | "));

// Genesis acts, then sends the result itself as its last step: one photo, not two of the same screen.
photos.length = 0;
let t = Date.now();
finish = finalScreenTo("t", 1);
noteScreenshot(shot(1), "step");
await shareScreen(shot(2), "The page loaded", t);
await finish();
check("a chosen screenshot as the last step isn't followed by the same screen again", photos.length === 1 && photos[0] === "chosen: The page loaded", photos.join(" | "));

// Genesis sends one mid-task, keeps working: the final screen still goes out.
photos.length = 0;
t += SHARE_GAP_MS + 1;
finish = finalScreenTo("t", 1);
await shareScreen(shot(3), "Claude Code finished", t);
noteScreenshot(shot(4), "step");
await finish();
check("…but if it carries on after, the final screen still goes", photos.length === 2 && photos[1] === "Where it ended up", photos.join(" | "));

// Trying to send a stream of them: spaced out in code.
photos.length = 0;
t += SHARE_GAP_MS + 1;
const replies = [];
for (let i = 0; i < 5; i++) replies.push(await shareScreen(shot(i), `try ${i}`, t + i * 1000));
replies.push(await shareScreen(shot(9), "later", t + SHARE_GAP_MS + 1));
check("five in five seconds → one sent, the rest told why", photos.length === 2 && replies.filter((r) => r.startsWith("Not sent")).length === 4, photos.join(" | "));
check("one goes again once the gap has passed", photos[1] === "chosen: later");

server.close();
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
