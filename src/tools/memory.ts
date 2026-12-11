import { existsSync, readFileSync, writeFileSync, appendFileSync } from "node:fs";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { paths } from "../config.js";

export function readMemory(): string {
  return existsSync(paths.memory) ? readFileSync(paths.memory, "utf8") : "";
}

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

export const rememberTool = tool(
  "remember",
  "Save one durable fact or preference about the owner to long-term memory. One fact per call, written as a short standalone sentence.",
  { fact: z.string().min(3).describe("The fact, e.g. 'Prefers morning briefs at 7:30am.'") },
  async ({ fact }) => {
    const clean = fact.replace(/\s+/g, " ").trim();
    if (readMemory().includes(clean)) return text("Already remembered.");
    const date = new Date().toISOString().slice(0, 10);
    appendFileSync(paths.memory, `- ${clean} (${date})\n`);
    return text(`Remembered: ${clean}`);
  },
);

export const forgetTool = tool(
  "forget",
  "Remove facts from long-term memory whose text contains the given phrase (case-insensitive).",
  { phrase: z.string().min(3) },
  async ({ phrase }) => {
    const lines = readMemory().split("\n").filter(Boolean);
    const keep = lines.filter((l) => !l.toLowerCase().includes(phrase.toLowerCase()));
    const removed = lines.length - keep.length;
    writeFileSync(paths.memory, keep.length ? keep.join("\n") + "\n" : "");
    return text(removed ? `Forgot ${removed} fact(s).` : "Nothing matched.");
  },
);
