import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { findImages, imagesDir, keepDays, keepImage, listImages, trashImages } from "../images.js";

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });
const when = (d: Date) =>
  d.toLocaleString("en-GB", { timeZone: config.timezone, weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });

export const imagesTool = tool(
  "telegram_images",
  `Images the owner sent on Telegram, saved on the Mac (in ${imagesDir().replace(/^\/Users\/[^/]+/, "~")}): name, full path, when, ` +
    "and whether they're kept. Use the path to hand one to Claude Code, open or place it in an app, or attach it.",
  { limit: z.number().optional().describe("How many, newest first (default 10).") },
  async ({ limit }) => {
    const all = listImages().slice(0, limit ?? 10);
    if (!all.length) return text("No saved images.");
    return text(
      all
        .map((i) => `- ${i.name} (${when(i.savedAt)}; ${i.kept ? "kept" : `goes to the Trash ${when(i.deletesOn!)}`})\n  ${i.path}`)
        .join("\n"),
    );
  },
);

export const keepImageTool = tool(
  "keep_image",
  `Keep a saved Telegram image for good: it moves into the Kept folder and isn't deleted after ${keepDays()} days. ` +
    'Name it by part of its file name, or "latest".',
  { which: z.string() },
  async ({ which }) => {
    const found = findImages(which);
    if (found.length !== 1) return text(found.length ? `That matches ${found.length} images; be more specific:\n${found.map((i) => `- ${i.name}`).join("\n")}` : "No saved image matches that.");
    return text(`Kept: ${keepImage(found[0])}`);
  },
);

export const deleteImagesTool = tool(
  "delete_images",
  'Delete saved Telegram images when the owner asks ("delete that screenshot", "clear my images"). They go to the Trash, ' +
    'so it can be undone from Finder. Name one by part of its file name, "latest" for the last one, or "all" for every one not kept.',
  { which: z.string() },
  async ({ which }) => {
    const found = findImages(which);
    if (!found.length) return text("No saved image matches that.");
    const many = which.trim().toLowerCase() === "all";
    if (found.length > 1 && !many) return text(`That matches ${found.length} images; be more specific:\n${found.map((i) => `- ${i.name}`).join("\n")}`);
    const n = await trashImages(found);
    return text(`Moved ${n} image${n === 1 ? "" : "s"} to the Trash${many ? " (kept ones stay)" : `: ${found[0].name}`}.`);
  },
);

export const imageTools = [imagesTool, keepImageTool, deleteImagesTool];
