import { chmodSync, copyFileSync, existsSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import type { CanUseTool, PermissionResult } from "@anthropic-ai/claude-agent-sdk";
import { config, DATA, TEST } from "./config.js";
import { describeTool } from "./util.js";
import { allowAlways, alwaysAllowed } from "./permissions.js";
import { watchScreenshots } from "./tools/screen.js";
import { canTranscribe, transcribeNote } from "./voice/listener.js";
import { render } from "./voice/tts.js";
import { speakable } from "./voice/speaker.js";
import { Outage, report } from "./health.js";
import type { ImageInput } from "./brain.js";
import { saveImage } from "./images.js";

/**
 * Genesis on your phone: a private Telegram bot (long polling, no server needed).
 * data/telegram.json holds the bot token (from @BotFather), a pairing code, and once paired, your chat id.
 * Only the paired chat is answered.
 */

const FILE = join(DATA, "telegram.json");
/** Telegram's API; a test can point it somewhere unreachable to check what happens when the network is down. */
const TELEGRAM = process.env.GENESIS_TELEGRAM_API ?? "https://api.telegram.org";

interface Setup {
  token?: string;
  pairCode?: string;
  ownerId?: number;
  ownerName?: string;
}

export const readSetup = (): Setup => {
  try {
    return existsSync(FILE) ? JSON.parse(readFileSync(FILE, "utf8")) : {};
  } catch {
    return {};
  }
};
const saveSetup = (s: Setup) => writeFileSync(FILE, JSON.stringify(s, null, 2));

async function api(token: string, method: string, body: Record<string, unknown> = {}, timeoutMs = 15_000): Promise<any> {
  const res = await fetch(`${TELEGRAM}/bot${token}/${method}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(timeoutMs),
  });
  const json: any = await res.json();
  if (!json.ok) throw new Error(`${method}: ${json.description ?? res.status}`);
  return json.result;
}

/**
 * What Genesis sent, by message id (data/telegram-sent.json, the last 300), so a reaction can be matched to its
 * message: Telegram's reaction updates carry only the message id.
 */
const SENT = join(DATA, "telegram-sent.json");
type Sent = { id: number; text: string; at: string };
let sentLog: Sent[] | undefined;
function readSent(): Sent[] {
  if (!sentLog) {
    try {
      sentLog = existsSync(SENT) ? JSON.parse(readFileSync(SENT, "utf8")) : [];
    } catch {
      sentLog = [];
    }
  }
  return sentLog!;
}
function remember(result: any, text: string) {
  const id = result?.message_id;
  if (typeof id !== "number" || !text.trim()) return;
  const log = readSent();
  log.push({ id, text: text.slice(0, 4000), at: new Date().toISOString() });
  sentLog = log.slice(-300);
  try {
    writeFileSync(SENT, JSON.stringify(sentLog));
  } catch {}
}
export const sentMessage = (id: number) => readSent().find((x) => x.id === id);

/** A reaction's meaning: yes, no, or just how they felt about it. */
const YES = new Set(["👍", "👌", "❤", "🔥", "💯", "🙏", "👏", "🤝", "🫡", "😍", "🥰", "⚡", "🏆", "✅", "🆒", "🎉", "🤩", "❤‍🔥", "😘"]);
const NO = new Set(["👎", "💔", "🤬", "😡", "🙅", "❌", "🖕", "🤮"]);
export function reactionMeaning(emoji: string): "yes" | "no" | "other" {
  const e = emoji.replace(/️/g, "");
  return YES.has(e) ? "yes" : NO.has(e) ? "no" : "other";
}
/** A message that waits on an answer: its last line asks something ("Want me to re-run them?"). */
export const asksSomething = (text: string) => /\?/.test(text.trim().split("\n").filter((l) => l.trim()).pop() ?? "");

async function sendPhoto(token: string, chatId: number, jpeg: Buffer, caption: string) {
  const form = new FormData();
  form.append("chat_id", String(chatId));
  if (caption) form.append("caption", caption.slice(0, 1000));
  form.append("photo", new Blob([new Uint8Array(jpeg)], { type: "image/jpeg" }), "screen.jpg");
  const res = await fetch(`${TELEGRAM}/bot${token}/sendPhoto`, { method: "POST", body: form, signal: AbortSignal.timeout(30_000) });
  const json: any = await res.json();
  if (!json.ok) throw new Error(`sendPhoto: ${json.description ?? res.status}`);
  remember(json.result, caption ? `(a screenshot) ${caption}` : "(a screenshot)");
}

/**
 * A request from the phone that used the screen ends with one screenshot of the result. Steps along the way aren't
 * sent: Genesis shares the moments that matter itself (send_screenshot).
 */
export function finalScreenTo(token: string, chatId: number) {
  let last: Buffer | undefined;
  watchScreenshots((jpeg) => {
    last = jpeg ?? undefined; // null: they were just sent this screen, so don't send it twice
  });
  return async () => {
    watchScreenshots(undefined);
    const shot = last;
    last = undefined;
    if (shot) await sendPhoto(token, chatId, shot, "Where it ended up").catch(() => {});
  };
}

/** Telegram's legacy Markdown: *bold* _italic_ `code` [text](url). Turn **bold** into *bold*; fall back to plain text. */
async function sendText(token: string, chatId: number, text: string, buttons?: Buttons) {
  const md = markdown(text);
  const chunks = md.match(/[\s\S]{1,3900}/g) ?? [""];
  for (const [i, chunk] of chunks.entries()) {
    // Buttons (inline keyboard) go under the last part of a long message.
    const markup = buttons?.length && i === chunks.length - 1
      ? { reply_markup: { inline_keyboard: buttons.map((row) => row.map((b) => ({ text: b.text, callback_data: b.data }))) } }
      : {};
    let sent: any;
    try {
      sent = await api(token, "sendMessage", { chat_id: chatId, text: chunk, parse_mode: "Markdown", disable_web_page_preview: true, ...markup });
    } catch {
      sent = await api(token, "sendMessage", { chat_id: chatId, text: chunk, disable_web_page_preview: true, ...markup });
    }
    remember(sent, chunk);
  }
}

/** Telegram's legacy Markdown for a caption, or null to send it plain. */
const markdown = (text: string) => text.replace(/\*\*(.+?)\*\*/g, "*$1*").replace(/^#+\s*/gm, "");

/**
 * A reply as a Telegram voice note in Genesis's own voice: each sentence rendered by the voice server, joined and
 * encoded to Ogg/Opus. null if it can't be made (voice server down, nothing speakable, or too long to listen to).
 */
export async function voiceNote(text: string, max = 1500): Promise<Buffer | null> {
  const clean = speakable(text);
  if (!clean || clean.length > max) return null;
  // Group sentences into pieces of a few hundred characters, each one /speak call.
  const pieces: string[] = [];
  for (const sentence of clean.match(/[^.!?]+[.!?]+["”’)]*\s*|[^.!?]+$/g) ?? [clean]) {
    if (pieces.length && pieces[pieces.length - 1].length + sentence.length < 300) pieces[pieces.length - 1] += sentence;
    else pieces.push(sentence);
  }
  const wavs: string[] = [];
  const ogg = join(DATA, `tg-reply-${Date.now()}.ogg`);
  try {
    for (const piece of pieces) {
      const wav = await render(piece.trim());
      if (!wav) return null;
      wavs.push(wav);
    }
    const inputs = wavs.flatMap((w) => ["-i", w]);
    const join_ = `${wavs.map((_, i) => `[${i}:a]`).join("")}concat=n=${wavs.length}:v=0:a=1`;
    // libopus when this ffmpeg has it (Homebrew's); the download's small ffmpeg has FFmpeg's own Opus encoder.
    const encode = (codec: string[]) => promisify(execFile)(
      "ffmpeg",
      ["-hide_banner", "-loglevel", "error", "-y", ...inputs, "-filter_complex", join_, ...codec, "-b:a", "32k", "-ac", "1", "-ar", "48000", ogg],
      { timeout: 60_000 },
    );
    await encode(["-c:a", "libopus"]).catch(() => encode(["-c:a", "opus", "-strict", "experimental"]));
    return readFileSync(ogg);
  } catch {
    return null;
  } finally {
    for (const f of [...wavs, ogg]) rmSync(f, { force: true });
  }
}

async function sendVoice(token: string, chatId: number, ogg: Buffer, caption: string, said = caption) {
  const post = async (parseMode: boolean) => {
    const form = new FormData();
    form.append("chat_id", String(chatId));
    if (caption) form.append("caption", parseMode ? markdown(caption) : caption);
    if (caption && parseMode) form.append("parse_mode", "Markdown");
    form.append("voice", new Blob([new Uint8Array(ogg)], { type: "audio/ogg" }), "genesis.ogg");
    const res = await fetch(`${TELEGRAM}/bot${token}/sendVoice`, { method: "POST", body: form, signal: AbortSignal.timeout(30_000) });
    const json: any = await res.json();
    if (!json.ok) throw new Error(`sendVoice: ${json.description ?? res.status}`);
    remember(json.result, `(a voice note) ${said}`);
  };
  await post(true).catch(() => post(false));
}

/** A voice note (or audio file) from Telegram, transcribed on the Mac with Whisper. "" if nothing intelligible. */
/**
 * A photo (or an image sent as a file, HEIC included) from Telegram, ready for Genesis to look at: converted to JPEG
 * and scaled to at most 1600 px (the Mac's sips), base64.
 */
/**
 * Download a photo: saved full size in the images folder (so it can be used on the Mac), and a smaller JPEG of it
 * for Genesis to look at. If saving fails, Genesis still sees it (and `saved` is undefined).
 */
async function photoFor(token: string, photo: any, caption: string, log: (line: string) => void): Promise<{ image: ImageInput; saved?: string }> {
  const file = await api(token, "getFile", { file_id: photo.file_id });
  const res = await fetch(`${TELEGRAM}/file/bot${token}/${file.file_path}`, { signal: AbortSignal.timeout(60_000) });
  if (!res.ok) throw new Error(`download failed (${res.status})`);
  const bytes = Buffer.from(await res.arrayBuffer());
  let saved: string | undefined;
  try {
    saved = await saveImage(bytes, photo.file_name ?? file.file_path ?? "photo.jpg", caption);
  } catch (err) {
    log(`telegram: couldn't save the photo: ${(err as Error).message}`);
  }
  const stem = join(DATA, `tg-photo-${Date.now()}-${Math.random().toString(36).slice(2, 6)}`);
  const source = `${stem}.src`;
  const jpeg = `${stem}.jpg`;
  writeFileSync(source, bytes);
  try {
    await promisify(execFile)("sips", ["-s", "format", "jpeg", "-s", "formatOptions", "82", "-Z", "1600", source, "--out", jpeg], { timeout: 60_000 });
    return { image: { mediaType: "image/jpeg", data: readFileSync(jpeg).toString("base64") }, saved };
  } finally {
    rmSync(source, { force: true });
    rmSync(jpeg, { force: true });
  }
}

/** The photo in a message: the largest size of a photo, or an image sent as a file. */
/**
 * What a message replies to (Telegram's reply_to_message, or just the part they quoted), so "read this to me" has
 * its "this". Text or caption; a voice note, photo or file without text is named. "" when it isn't a reply.
 */
export function quotedOf(m: any, botName = config.name): string {
  const r = m?.reply_to_message;
  if (!r) return "";
  const picked = String(m.quote?.text ?? "").trim(); // they selected part of the message to quote
  const body = picked || String(r.text ?? r.caption ?? "").trim()
    || (r.voice || r.audio ? "(a voice note)" : photoOf(r) ? "(a photo)" : r.document ? `(a file: ${r.document.file_name ?? "unnamed"})` : "(no text)");
  const whose = r.from?.is_bot ? `your own earlier message (${botName})` : "their own earlier message";
  const cut = body.length > 6000 ? `${body.slice(0, 6000)}…` : body;
  return `[replying to ${whose}${picked ? ", the part they quoted" : ""}: «${cut}»]`;
}

/** They asked for the answer as a voice note ("as a vn", "voice note", "read it to me", "say it out loud"). */
export const wantsVoice = (said: string) =>
  /\b(vn|voice ?(note|message|memo)|audio)\b|\bread (it|this|that|them)( out)?( (to|for) me| aloud| out)\b|\b(say|read) it (out )?(loud|aloud)\b/i.test(said);

function photoOf(m: any): any {
  if (Array.isArray(m?.photo) && m.photo.length) return m.photo[m.photo.length - 1];
  if (m?.document && String(m.document.mime_type ?? "").startsWith("image/")) return m.document;
  return undefined;
}

/** The last voice note neither Whisper model could make out, kept (only that one) so what went wrong can be checked. */
const UNHEARD = join(DATA, "tg-voice-unheard.oga");

async function transcribeVoice(token: string, voice: { file_id: string; duration?: number }, log: (line: string) => void): Promise<string> {
  const file = await api(token, "getFile", { file_id: voice.file_id });
  const res = await fetch(`${TELEGRAM}/file/bot${token}/${file.file_path}`, { signal: AbortSignal.timeout(60_000) });
  if (!res.ok) throw new Error(`download failed (${res.status})`);
  const stem = join(DATA, `tg-voice-${Date.now()}`);
  const source = `${stem}.oga`;
  const wav = `${stem}.wav`;
  writeFileSync(source, Buffer.from(await res.arrayBuffer()));
  try {
    // Telegram voice notes are Ogg/Opus; Whisper wants 16 kHz mono WAV.
    await promisify(execFile)("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-i", source, "-ar", "16000", "-ac", "1", wav], { timeout: 60_000 });
    const { text, model } = await transcribeNote(wav, voice.duration ?? 0);
    if (model === "large") log(`telegram: the quick Whisper model heard little in that ${voice.duration ?? "?"}s voice note; the large one was used`);
    if (!text) {
      copyFileSync(source, UNHEARD);
      chmodSync(UNHEARD, 0o600);
      log(`telegram: nothing heard in a ${voice.duration ?? "?"}s voice note (${statSync(source).size} bytes); kept as ${UNHEARD}`);
    }
    return text;
  } finally {
    rmSync(source, { force: true });
    rmSync(wav, { force: true });
  }
}

export interface TelegramHooks {
  /** Ask Genesis on the owner's behalf (with any photos they sent); resolves with the reply text. */
  ask(text: string, canUseTool: CanUseTool, images?: ImageInput[]): Promise<string>;
  /** Approve or decline something an employee proposed; resolves with what happened. */
  employeeDecision?(runId: string, proposalId: string, decision: "approve" | "decline"): Promise<string>;
  /** A job in the career digest: i = interested, s = save, x = skip. */
  careerDecision?(jobId: string, what: string): string;
  /** A project hand-off: carry on (the next member starts) or stop the project; resolves with what happened. */
  projectDecision?(projectId: string, decision: "continue" | "stop"): Promise<string>;
  /** Run a crew member's usual job now (the ▶️ button under /crew); resolves with what happened. */
  employeeRun?(employeeId: string): Promise<string>;
  /** A /command answered from Genesis's own data, or null to treat it as a normal message. */
  command?(name: string): { text: string; buttons?: Buttons } | null;
  /** An emoji reaction to one of Genesis's messages that isn't an answer (text undefined if it's older than the log): kept as context. */
  reaction?(emoji: string, text: string | undefined): void;
  /** The command menu Telegram shows. */
  commands?: { command: string; description: string }[];
}

export type Buttons = { text: string; data: string }[][];

export class Telegram {
  private approvals = new Map<string, (decision: string) => void>();
  private queue: Promise<unknown> = Promise.resolve(); // one question at a time
  /** Photos sent together arrive as separate messages with one media_group_id: gathered into one question. */
  private albums = new Map<string, { messages: any[]; timer: NodeJS.Timeout }>();

  constructor(private hooks: TelegramHooks) {}

  /** Paired and ready to message the owner. */
  get paired(): boolean {
    const s = readSetup();
    return Boolean(s.token && s.ownerId);
  }

  /** A screenshot to the owner's phone (send_screenshot). */
  async photo(jpeg: Buffer, caption: string): Promise<boolean> {
    const s = readSetup();
    if (!s.token || !s.ownerId) return false;
    return sendPhoto(s.token, s.ownerId, jpeg, caption).then(() => true, () => false);
  }

  /** Message the owner (reminders while they're away from the Mac). */
  async notify(text: string, buttons?: Buttons): Promise<boolean> {
    const s = readSetup();
    if (!s.token || !s.ownerId) return false;
    try {
      await sendText(s.token, s.ownerId, text, buttons);
      return true;
    } catch {
      return false;
    }
  }

  async run(log: (line: string) => void) {
    if (TEST) return void log("telegram: test engine, not polling (sending still works)");
    let offset = 0;
    let token = "";
    const reach = new Outage("telegram", "Telegram");
    for (;;) {
      const s = readSetup();
      if (!s.token) {
        await wait(10_000); // waiting for a token from Settings
        continue;
      }
      if (s.token !== token) {
        token = s.token;
        offset = 0;
        log("telegram: connected");
        // The menu of /commands Telegram shows next to the message box.
        if (this.hooks.commands) api(token, "setMyCommands", { commands: this.hooks.commands }).catch(() => {});
      }
      try {
        const updates: any[] = await api(token, "getUpdates", { offset, timeout: 25, allowed_updates: ["message", "callback_query", "message_reaction"] }, 35_000);
        reach.ok();
        report("telegram", { ok: true, lastOk: new Date().toISOString() });
        for (const u of updates) {
          offset = u.update_id + 1;
          await this.handle(token, u, log).catch((err) => log(`telegram: ${err.message}`));
        }
      } catch (err) {
        log(`telegram: ${(err as Error).message}`);
        reach.failed((err as Error).message);
        report("telegram", { ok: false, downSince: new Date(reach.down ?? Date.now()).toISOString(), error: (err as Error).message });
        await wait(5_000);
      }
    }
  }

  private async handle(token: string, u: any, log: (line: string) => void) {
    const setup = readSetup();
    if (u.callback_query) {
      const q = u.callback_query;
      if (q.from?.id !== setup.ownerId) return;
      const data = String(q.data ?? "");
      if (data.startsWith("er:")) {
        // ▶️ Run <crew member> now, under /crew
        await api(token, "answerCallbackQuery", { callback_query_id: q.id, text: "On it" }).catch(() => {});
        await sendText(token, q.message.chat.id, (await this.hooks.employeeRun?.(data.slice(3))) ?? "Couldn't reach the crew.");
        return;
      }
      if (data.startsWith("cj:")) {
        // A job in the career digest. Buttons go first so it can't be pressed twice.
        const [, what, jobId] = data.split(":");
        const said = this.hooks.careerDecision?.(jobId, what) ?? "Couldn't reach the job search.";
        await api(token, "answerCallbackQuery", { callback_query_id: q.id, text: said.split(":")[0] }).catch(() => {});
        await api(token, "editMessageReplyMarkup", { chat_id: q.message.chat.id, message_id: q.message.message_id, reply_markup: { inline_keyboard: [] } }).catch(() => {});
        await sendText(token, q.message.chat.id, `${what === "x" ? "👎" : what === "s" ? "💾" : "👍"} ${said}`);
        return;
      }
      if (/^p[cx]:/.test(data)) {
        // A project hand-off: pc = carry on, px = stop. Buttons go first so it can't be pressed twice.
        const go = data.startsWith("pc:");
        await api(token, "answerCallbackQuery", { callback_query_id: q.id, text: go ? "Carrying on" : "Stopping" }).catch(() => {});
        await api(token, "editMessageReplyMarkup", { chat_id: q.message.chat.id, message_id: q.message.message_id, reply_markup: { inline_keyboard: [] } }).catch(() => {});
        const result = (await this.hooks.projectDecision?.(data.slice(3), go ? "continue" : "stop")) ?? "Couldn't reach the projects.";
        await sendText(token, q.message.chat.id, `${go ? "▶️" : "⏹"} ${result}`);
        return;
      }
      if (/^e[ad]:/.test(data)) {
        // An employee's request: ea = approve, ed = decline. Take the buttons away first so it can't be pressed twice.
        const [kind, runId, proposalId] = data.split(":");
        const approve = kind === "ea";
        await api(token, "answerCallbackQuery", { callback_query_id: q.id, text: approve ? "On it…" : "Declined" }).catch(() => {});
        await api(token, "editMessageReplyMarkup", { chat_id: q.message.chat.id, message_id: q.message.message_id, reply_markup: { inline_keyboard: [] } }).catch(() => {});
        const result = (await this.hooks.employeeDecision?.(runId, proposalId, approve ? "approve" : "decline")) ?? "Couldn't reach the crew.";
        await sendText(token, q.message.chat.id, `${approve ? "✅" : "✖️"} ${result}`);
        return;
      }
      const [id, decision] = data.split(":");
      this.approvals.get(id)?.(decision);
      await api(token, "answerCallbackQuery", { callback_query_id: q.id, text: decision === "deny" ? "Denied" : decision === "always" ? "Allowed from now on" : "Allowed" });
      await api(token, "editMessageReplyMarkup", { chat_id: q.message.chat.id, message_id: q.message.message_id, reply_markup: { inline_keyboard: [] } }).catch(() => {});
      return;
    }
    if (u.message_reaction) return this.reacted(token, u.message_reaction, setup, log);
    const m = u.message;
    if (!m || m.chat?.type !== "private") return;
    const voice = m.voice ?? m.audio ?? m.video_note; // spoken messages are handled like typed ones
    const photo = photoOf(m);
    if (!m.text && !voice && !photo) return;
    const from = m.from?.id as number;
    const text = String(m.text ?? m.caption ?? "").trim();

    if (!setup.ownerId) {
      // Not paired yet: the first person to send the code from Settings becomes the owner.
      const code = text.replace(/^\/(pair|start)\s*/i, "").trim();
      if (setup.pairCode && code === setup.pairCode) {
        saveSetup({ ...setup, ownerId: from, ownerName: m.from?.first_name, pairCode: undefined });
        log(`telegram: paired with ${m.from?.first_name ?? from}`);
        await sendText(token, m.chat.id, `Paired. Hi ${config.owner}, it's ${config.name}. Message me here any time your Mac is on.`);
      } else {
        await sendText(token, m.chat.id, "Send the pairing code shown in Genesis → Settings → Phone.");
      }
      return;
    }
    if (from !== setup.ownerId) return; // private bot: say nothing to anyone else

    // /usage, /crew (or /employees), /waiting…: answered straight away from Genesis's own data, no Claude call.
    const cmd = text.match(/^\/([a-z]+)(?:@\w+)?\b/i);
    const answer = cmd ? this.hooks.command?.(cmd[1].toLowerCase()) : null;
    if (answer) return void (await sendText(token, m.chat.id, answer.text, answer.buttons));

    const chatId = m.chat.id;
    // An album: wait a moment for the rest of its photos, then ask once with all of them.
    if (photo && m.media_group_id) {
      const album = this.albums.get(m.media_group_id) ?? { messages: [], timer: undefined as unknown as NodeJS.Timeout };
      clearTimeout(album.timer);
      album.messages.push(m);
      album.timer = setTimeout(() => {
        this.albums.delete(m.media_group_id);
        const caption = album.messages.map((x) => String(x.caption ?? "").trim()).find(Boolean) ?? "";
        const quote = album.messages.map((x) => quotedOf(x)).find(Boolean) ?? "";
        void this.converse(token, chatId, caption, undefined, album.messages.map(photoOf).filter(Boolean), log, quote);
      }, 1500);
      this.albums.set(m.media_group_id, album);
      return;
    }
    await this.converse(token, chatId, text, voice, photo ? [photo] : [], log, quotedOf(m));
  }

  /**
   * The owner reacted to one of Genesis's messages. A yes or no emoji on a recent question is its answer (Genesis acts
   * on it and replies); anything else is light feedback, kept as context without a reply. Removing a reaction does nothing.
   */
  private async reacted(token: string, r: any, setup: Setup, log: (line: string) => void) {
    if (r.chat?.type !== "private" || r.user?.id !== setup.ownerId || !this.hooks.reaction) return;
    const had = new Set((r.old_reaction ?? []).map((x: any) => x.emoji ?? x.custom_emoji_id));
    const added = (r.new_reaction ?? []).filter((x: any) => x.type === "emoji" && !had.has(x.emoji)).map((x: any) => String(x.emoji));
    if (!added.length) return;
    const emoji = added.join("");
    const msg = sentMessage(r.message_id);
    const meaning = added.map(reactionMeaning).find((x: string) => x !== "other") ?? "other";
    const fresh = msg && Date.now() - Date.parse(msg.at) < 48 * 3_600_000;
    const as = meaning !== "other" && fresh && asksSomething(msg!.text) ? meaning : "feedback";
    log(`telegram: reaction ${emoji} on ${msg ? `“${msg.text.replace(/\s+/g, " ").slice(0, 60)}”` : `message ${r.message_id} (not in the log)`} → ${as}`);
    if (as === "feedback") return this.hooks.reaction(emoji, msg?.text);
    const chatId = r.chat.id;
    this.queue = this.queue.then(async () => {
      const typing = setInterval(() => api(token, "sendChatAction", { chat_id: chatId, action: "typing" }).catch(() => {}), 4_000);
      api(token, "sendChatAction", { chat_id: chatId, action: "typing" }).catch(() => {});
      const finishScreenshots = finalScreenTo(token, chatId);
      try {
        const answer = as === "yes" ? "yes: go ahead with what you offered or asked" : "no: don't do it, and drop it";
        const quoted = msg!.text.replace(/\s+/g, " ").trim();
        const reply = await this.hooks.ask(
          `[reaction: ${config.owner} reacted ${emoji} to your message «${quoted.length > 600 ? `${quoted.slice(0, 600)}…` : quoted}». ` +
            `That's their answer to your question, ${answer}. Reply in a line with what you did.]`,
          this.approver(token, chatId));
        await finishScreenshots();
        await sendText(token, chatId, `${emoji} ${reply || "Done."}`);
      } finally {
        await finishScreenshots();
        clearInterval(typing);
      }
    }).catch((err) => log(`telegram: ${(err as Error).message}`));
  }

  /** One message (typed, spoken, or photos with a caption) to Genesis, and its reply back. */
  private async converse(token: string, chatId: number, text: string, voice: any, photos: any[], log: (line: string) => void, quote = "") {
    this.queue = this.queue.then(async () => {
      const typing = setInterval(() => api(token, "sendChatAction", { chat_id: chatId, action: "typing" }).catch(() => {}), 4_000);
      api(token, "sendChatAction", { chat_id: chatId, action: "typing" }).catch(() => {});
      const finishScreenshots = finalScreenTo(token, chatId);
      try {
        let said = text;
        if (voice && !canTranscribe()) {
          log("telegram: voice note, but whisper-server, ffmpeg or the Whisper model isn't on this Mac");
          await sendText(token, chatId, "I can't listen to voice notes on this Mac yet. Could you type it instead?");
          return;
        }
        if (voice) {
          try {
            said = await transcribeVoice(token, voice, log);
          } catch (err) {
            log(`telegram: voice note failed: ${(err as Error).message}`);
            await sendText(token, chatId, "I couldn't process that voice note. Try again, or type it?");
            return;
          }
          if (!said) {
            await sendText(token, chatId, "I couldn't make out that voice note. Could you say it again?");
            return;
          }
          log(`telegram: voice note → "${said.slice(0, 80)}"`);
        }
        let images: ImageInput[] = [];
        let saved: string[] = [];
        if (photos.length) {
          try {
            const got = await Promise.all(photos.map((p) => photoFor(token, p, said, log)));
            images = got.map((g) => g.image);
            saved = got.flatMap((g) => (g.saved ? [g.saved] : []));
          } catch (err) {
            log(`telegram: photo failed: ${(err as Error).message}`);
            await sendText(token, chatId, "I couldn't open that photo. Could you send it again?");
            return;
          }
          log(`telegram: ${images.length} photo(s)${said ? ` with "${said.slice(0, 60)}"` : ""}`);
        }
        const where = saved.length ? `\n[saved on the Mac: ${saved.join(" ; ")}]` : "";
        const what = images.length
          ? `(${images.length === 1 ? "a photo" : `${images.length} photos`}${said ? "" : ", no caption: say what it is and what they probably want, briefly"}) ${said}${where}`
          : voice ? `(voice note, transcribed) ${said}` : said;
        // Asked for a voice note: the reply goes back as one, so it's written to be heard.
        const asked = wantsVoice(said);
        const hear = asked ? "\n[they asked for a voice note: your reply is sent as one in your voice, so write it to be heard: plain sentences, no markdown, lists, links or emoji]" : "";
        if (quote) log(`telegram: replying to ${quote.slice(0, 80)}`);
        const reply = await this.hooks.ask(`${quote ? `${quote}\n` : ""}${what.trim()}${hear}`, this.approver(token, chatId), images);
        await finishScreenshots(); // the final screen before the reply, so the reply reads as its caption
        // For a voice note, show what was heard first, so a mishearing is obvious.
        // An empty reply means Genesis only used tools (a failure comes back with its reason as the reply).
        const written = `${voice ? `🎙 _“${said}”_\n\n` : ""}${reply || "Done."}`;
        // A voice note gets a voice note back (the text as its caption); so does a typed "as a vn". Otherwise text.
        const spoken = (voice || asked) && reply ? await voiceNote(reply, asked ? 6000 : 1500) : null;
        if (!spoken) {
          await sendText(token, chatId, written);
          if (asked && reply) await sendText(token, chatId, "_I couldn't make a voice note just now (my voice isn't running on the Mac), so it's text this time._");
        } else if (asked && written.length > 1000) await sendVoice(token, chatId, spoken, "", reply).catch(() => sendText(token, chatId, written)); // a long read: just the voice note
        else if (written.length <= 1000) await sendVoice(token, chatId, spoken, written).catch(() => sendText(token, chatId, written));
        else {
          await sendText(token, chatId, written);
          await sendVoice(token, chatId, spoken, "").catch(() => {});
        }
      } finally {
        await finishScreenshots();
        clearInterval(typing);
      }
    }).catch((err) => log(`telegram: ${(err as Error).message}`));
    // Not awaited: the poll loop must keep reading updates while this runs, or the Allow / Deny button presses
    // for its own approvals are never seen (the request waits, is aborted, and shows as denied). The queue still
    // keeps messages in order, one at a time; the catch keeps one failure from stopping every message after it.
  }

  /** Approvals for actions Genesis wants to take on a Telegram request: Allow / Deny buttons in the chat. */
  private approver(token: string, chatId: number): CanUseTool {
    return (toolName, input, { signal }) =>
      new Promise<PermissionResult>((resolve) => {
        if (alwaysAllowed(toolName)) return resolve({ behavior: "allow", updatedInput: input });
        const id = Math.random().toString(36).slice(2, 10);
        const finish = (decision: string) => {
          this.approvals.delete(id);
          if (decision === "always") allowAlways(toolName);
          resolve(decision === "allow" || decision === "always"
            ? { behavior: "allow", updatedInput: input }
            : { behavior: "deny", message: `${config.owner} declined this action.` });
        };
        this.approvals.set(id, finish);
        signal.addEventListener("abort", () => finish("deny"));
        api(token, "sendMessage", {
          chat_id: chatId,
          text: `I want to run:\n${describeTool(toolName, input)}`,
          reply_markup: {
            inline_keyboard: [[
              { text: "Allow", callback_data: `${id}:allow` },
              { text: "Always", callback_data: `${id}:always` },
              { text: "Deny", callback_data: `${id}:deny` },
            ]],
          },
        }).catch(() => finish("deny"));
      });
  }
}
