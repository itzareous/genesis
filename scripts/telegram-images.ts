// Images sent on Telegram are saved on the Mac (full size, HEIC as JPEG), Genesis is told where, and they can be kept,
// deleted on request (to the Trash) and are swept after keepDays. Run with GENESIS_TEST=1: uses data/images.test and
// a fake Telegram server (nothing is sent). One real Genesis turn at the end ("delete that screenshot").
import { execFileSync } from "node:child_process";
import { createServer } from "node:http";
import { existsSync, readFileSync, readdirSync, rmSync, utimesSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import { TEST, config } from "../src/config.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/telegram-images.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const tmp = process.env.TMPDIR ?? "/tmp";
const png = join(tmp, "genesis-images-test.png");
const heic = join(tmp, "genesis-images-test.heic");
execFileSync("screencapture", ["-x", "-R0,0,600,400", png]);
execFileSync("sips", ["-s", "format", "heic", png, "--out", heic]);

// A fake Telegram: getFile and file downloads serve the test images; everything else just says ok.
const files: Record<string, Buffer> = { "photos/file_1.jpg": readFileSync(png), "documents/IMG_0042.HEIC": readFileSync(heic) };
const server = createServer((req, res) => {
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    const file = Object.keys(files).find((f) => req.url?.endsWith(f));
    if (file) return res.end(files[file]);
    res.setHeader("Content-Type", "application/json");
    if (req.url?.endsWith("/getFile")) {
      const id = JSON.parse(body || "{}").file_id;
      return res.end(JSON.stringify({ ok: true, result: { file_path: id === "heic" ? "documents/IMG_0042.HEIC" : "photos/file_1.jpg" } }));
    }
    res.end(JSON.stringify({ ok: true, result: {} }));
  });
});
await new Promise<void>((r) => server.listen(0, r));
process.env.GENESIS_TELEGRAM_API = `http://127.0.0.1:${(server.address() as any).port}`;

const { readSetup, Telegram } = await import("../src/telegram.js");
const { imagesDir, keptDir, listImages, sweepImages } = await import("../src/images.js");
const { imagesTool, keepImageTool, deleteImagesTool } = await import("../src/tools/images.js");
const { Brain } = await import("../src/brain.js");
const call = async (t: any, args: any) => ((await t.handler(args, {})) as any).content[0].text as string;
const trashed: string[] = [];
const inTrash = (name: string) => existsSync(join(homedir(), ".Trash", name));

rmSync(imagesDir(), { recursive: true, force: true });
const s = readSetup();
const from = { id: s.ownerId };
const chat = { id: s.ownerId, type: "private" };
let asked: { text: string; images: number }[] = [];
let brain: InstanceType<typeof Brain> | undefined;
const tg = new Telegram({
  ask: async (text, _c, images = []) => {
    asked.push({ text, images: images.length });
    if (!brain) return "ok";
    const r = await brain.ask(text, "text", { canUseTool: async (_n, input) => ({ behavior: "allow", updatedInput: input }) }, images);
    return r.text;
  },
});
const send = async (message: any) => {
  await (tg as any).handle(s.token, { message: { chat, from, ...message } }, () => {});
  await (tg as any).queue;
};

try {
  console.log("== saving");
  await send({ photo: [{ file_id: "small" }, { file_id: "png" }], caption: "Use this for the hero section!" });
  const first = listImages()[0];
  check("a photo is saved in the images folder, named by time and caption", Boolean(first) && first.path.startsWith(imagesDir()) && / Use this for the hero section\.jpg$/.test(first.name), first?.name);
  check("full size (not the small copy Genesis looks at)", Boolean(first) && readFileSync(first.path).equals(files["photos/file_1.jpg"]));
  check("Genesis is told where it is", asked[0]?.text.includes(`[saved on the Mac: ${first?.path}]`) && asked[0].images === 1, asked[0]?.text.split("\n").at(-1));

  await send({ document: { file_id: "heic", file_name: "IMG_0042.HEIC", mime_type: "image/heic" } });
  const second = listImages()[0];
  const format = second ? execFileSync("sips", ["-g", "format", second.path]).toString() : "";
  check("an iPhone HEIC file is saved as a JPEG others can open", Boolean(second) && second.name.endsWith(".jpg") && /format: jpeg/.test(format), second?.name);

  console.log("\n== Genesis's tools");
  const list = await call(imagesTool, {});
  check("telegram_images lists both, newest first, with paths and when they go", list.indexOf(second.name) < list.indexOf(first.name) && list.includes(first.path) && /goes to the Trash/.test(list));
  const kept = await call(keepImageTool, { which: "hero" });
  check("keep_image moves it into Kept", kept.includes(keptDir()) && existsSync(join(keptDir(), first.name)) && !existsSync(first.path), kept);
  check("…and the list says it's kept", (await call(imagesTool, {})).includes(`${first.name} (`) && /kept\)/.test(await call(imagesTool, {})));
  const ambiguous = await call(deleteImagesTool, { which: "2026" });
  check("delete_images with a vague name asks which (deletes nothing)", /be more specific|matches/.test(ambiguous) || listImages().length === 2, ambiguous.split("\n")[0]);
  const del = await call(deleteImagesTool, { which: "latest" });
  trashed.push(second.name);
  check("delete_images moves it to the Trash (can be undone)", !existsSync(second.path) && inTrash(second.name), del);

  console.log("\n== the sweep");
  await send({ photo: [{ file_id: "png" }], caption: "old one" });
  await send({ photo: [{ file_id: "png" }], caption: "four days old" });
  await send({ photo: [{ file_id: "png" }], caption: "fresh" });
  const age = (name: string, days: number) => {
    const f = listImages().find((i) => i.name.includes(name))!;
    const t = (Date.now() - days * 86_400_000) / 1000;
    utimesSync(f.path, t, t);
    return f;
  };
  const old = age("old one", 8);
  age("four days old", 4);
  const keptOld = listImages().find((i) => i.kept)!;
  utimesSync(keptOld.path, (Date.now() - 30 * 86_400_000) / 1000, (Date.now() - 30 * 86_400_000) / 1000);
  let gone = await sweepImages();
  trashed.push(...gone);
  check("after 7 days it goes to the Trash; younger ones and kept ones stay", gone.length === 1 && gone[0] === old.name && inTrash(old.name) && existsSync(keptOld.path), gone.join(", "));
  (config as any).images = { ...(config as any).images, keepDays: 3 };
  gone = await sweepImages();
  trashed.push(...gone);
  check("the number of days comes from Settings (3 → the four-day-old one goes)", gone.length === 1 && /four days old/.test(gone[0]), gone.join(", "));
  delete (config as any).images.keepDays;

  console.log("\n== asking Genesis (one real turn)");
  brain = new Brain();
  asked = [];
  await send({ photo: [{ file_id: "png" }], caption: "screenshot of my menu bar, just for this test" });
  const shot = listImages().find((i) => /menu bar/.test(i.name))!;
  const before = existsSync(shot.path);
  await (tg as any).handle(s.token, { message: { chat, from, text: "Actually, delete that screenshot." } }, () => {});
  await (tg as any).queue;
  trashed.push(shot.name);
  check("\"delete that screenshot\" → Genesis deletes the one just sent (to the Trash)", before && !existsSync(shot.path) && inTrash(shot.name));
  check("…and the fresh one and the kept one are still there", listImages().some((i) => /fresh/.test(i.name)) && listImages().some((i) => i.kept));
} finally {
  server.close();
  for (const name of trashed) rmSync(join(homedir(), ".Trash", name), { force: true }); // tidy the Trash after ourselves
  rmSync(imagesDir(), { recursive: true, force: true });
  rmSync(png, { force: true });
  rmSync(heic, { force: true });
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
