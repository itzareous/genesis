import { execFile } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, renameSync, statSync, writeFileSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { basename, extname, join } from "node:path";
import { promisify } from "node:util";
import { DATA, TEST, config } from "./config.js";

/**
 * Images sent to Genesis on Telegram, saved on the Mac so they can be used: handed to Claude Code, placed in Figma,
 * attached to a doc or an email. They're moved to the Trash after `keepDays` (default 7) unless kept (moved into
 * Kept/). A copy made somewhere else is its own file, so it's never touched.
 */

const run = promisify(execFile);

interface ImagesConfig {
  dir?: string;
  keepDays?: number;
}
const cfg = (): ImagesConfig => (config as unknown as { images?: ImagesConfig }).images ?? {};
const home = (p: string) => p.replace(/^~(?=\/|$)/, homedir());

/** Test engines use their own folder, so a test never fills (or sweeps) the real one. */
export const imagesDir = () => (TEST ? join(DATA, "images.test") : home(cfg().dir ?? "~/Pictures/Genesis"));
export const keptDir = () => join(imagesDir(), "Kept");
export const keepDays = () => Math.max(1, Math.round(cfg().keepDays ?? 7));

const IMAGE = /\.(jpe?g|png|gif|webp|heic|heif|tiff?|bmp)$/i;

export interface SavedImage {
  name: string;
  path: string;
  savedAt: Date;
  kept: boolean;
  /** When the sweep will move it to the Trash (not for kept ones). */
  deletesOn?: Date;
}

/** A short, readable file name: when it came in, plus the first words of its caption. */
function fileName(at: Date, caption: string, ext: string): string {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-GB", { timeZone: config.timezone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23" })
      .formatToParts(at)
      .map((x) => [x.type, x.value]),
  );
  const words = caption.replace(/[^\p{L}\p{N} ]+/gu, " ").trim().split(/\s+/).filter(Boolean).slice(0, 6).join(" ");
  return `${p.year}-${p.month}-${p.day} ${p.hour}.${p.minute}.${p.second}${words ? ` ${words}` : ""}${ext}`;
}

/**
 * Save an image as it came (full size). iPhone HEIC becomes JPEG, so Figma, docs and email can all take it.
 * Returns the saved file's path.
 */
export async function saveImage(bytes: Buffer, originalName: string, caption = "", at = new Date()): Promise<string> {
  const dir = imagesDir();
  mkdirSync(dir, { recursive: true });
  let ext = extname(originalName).toLowerCase() || ".jpg";
  const heic = ext === ".heic" || ext === ".heif";
  if (ext === ".jpeg") ext = ".jpg";
  let name = fileName(at, caption, heic ? ".jpg" : ext);
  for (let i = 2; existsSync(join(dir, name)) || existsSync(join(keptDir(), name)); i++) name = name.replace(/( \d+)?(\.\w+)$/, ` ${i}$2`);
  const path = join(dir, name);
  if (!heic) {
    writeFileSync(path, bytes);
    return path;
  }
  const source = join(DATA, `tg-photo-${Date.now()}-src${ext}`);
  writeFileSync(source, bytes);
  try {
    await run("sips", ["-s", "format", "jpeg", "-s", "formatOptions", "90", source, "--out", path], { timeout: 60_000 });
  } finally {
    rmSync(source, { force: true });
  }
  return path;
}

/** Saved images, newest first. */
export function listImages(): SavedImage[] {
  const out: SavedImage[] = [];
  const days = keepDays();
  for (const [dir, kept] of [[imagesDir(), false], [keptDir(), true]] as const) {
    if (!existsSync(dir)) continue;
    for (const name of readdirSync(dir)) {
      if (!IMAGE.test(name)) continue;
      const path = join(dir, name);
      const savedAt = statSync(path).mtime;
      out.push({ name, path, savedAt, kept, deletesOn: kept ? undefined : new Date(savedAt.getTime() + days * 86_400_000) });
    }
  }
  return out.sort((a, b) => b.savedAt.getTime() - a.savedAt.getTime());
}

/** Find saved images by (part of) their name, or "latest". */
export function findImages(which: string): SavedImage[] {
  const all = listImages();
  const q = which.trim().toLowerCase();
  if (!q || q === "latest" || q === "last") return all.slice(0, 1);
  if (q === "all") return all.filter((i) => !i.kept);
  return all.filter((i) => i.name.toLowerCase().includes(q) || i.path.toLowerCase() === q);
}

/** Keep one for good: it moves into Kept/ and the sweep leaves it alone. Returns its new path. */
export function keepImage(image: SavedImage): string {
  if (image.kept) return image.path;
  mkdirSync(keptDir(), { recursive: true });
  const to = join(keptDir(), image.name);
  renameSync(image.path, to);
  return to;
}

/** Move images to the Trash (so a mistake can be undone from Finder). Returns how many went. */
export async function trashImages(images: SavedImage[]): Promise<number> {
  const paths = images.map((i) => i.path).filter((p) => existsSync(p));
  if (!paths.length) return 0;
  await run("/usr/bin/trash", paths, { timeout: 30_000 });
  return paths.filter((p) => !existsSync(p)).length;
}

/** The daily tidy: images older than keepDays (not kept) go to the Trash. */
export async function sweepImages(now = new Date()): Promise<string[]> {
  const old = listImages().filter((i) => !i.kept && i.deletesOn && i.deletesOn <= now);
  if (old.length) await trashImages(old);
  return old.map((i) => basename(i.path));
}
