import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { paths } from "../config.js";
import { clockOf } from "./day.js";

/** Something Genesis will say out loud at a set time (data/reminders.json). */
export interface Reminder {
  id: string;
  at: string; // ISO time
  text: string;
  done?: boolean;
}

export function readReminders(): Reminder[] {
  try {
    return existsSync(paths.reminders) ? JSON.parse(readFileSync(paths.reminders, "utf8")) : [];
  } catch {
    return [];
  }
}

export function writeReminders(list: Reminder[]) {
  // Keep a day of finished ones for context; drop the rest.
  const cutoff = Date.now() - 86_400_000;
  writeFileSync(paths.reminders, JSON.stringify(list.filter((r) => !r.done || Date.parse(r.at) > cutoff), null, 2));
}

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });
const describe = (r: Reminder) => {
  const d = new Date(r.at);
  const day = d.toDateString() === new Date().toDateString() ? "today" : d.toDateString();
  return `${clockOf(r.at)} ${day}: ${r.text}`;
};

export const remindTool = tool(
  "remind",
  "Set a reminder you will say out loud at a given time (for the owner, or a heads-up before a calendar event). " +
    "Use the [now: …] time to work out absolute times for things like 'in 20 minutes'.",
  {
    at: z.string().describe("When, as an ISO 8601 date-time with timezone offset, e.g. 2026-11-22T15:00:00+01:00."),
    text: z.string().min(2).describe("Just the task or event, short and without the owner's name, e.g. 'call Sam about the payments release' or 'team standup in 10 minutes'."),
  },
  async ({ at, text: what }) => {
    const when = Date.parse(at);
    if (Number.isNaN(when)) return text(`"${at}" isn't a date-time I can read.`);
    if (when < Date.now() - 60_000) return text("That time has already passed.");
    const list = readReminders();
    // Same thing at (nearly) the same time: don't set it twice (start-up sets calendar heads-ups on every launch).
    if (list.some((r) => !r.done && Math.abs(Date.parse(r.at) - when) < 5 * 60_000 && r.text.toLowerCase() === what.toLowerCase())) {
      return text("Already set.");
    }
    const r: Reminder = { id: randomUUID().slice(0, 8), at: new Date(when).toISOString(), text: what.trim() };
    writeReminders([...list, r]);
    return text(`Set for ${describe(r)}`);
  },
);

export const remindersTool = tool("reminders", "List upcoming reminders.", {}, async () => {
  const upcoming = readReminders().filter((r) => !r.done).sort((a, b) => a.at.localeCompare(b.at));
  return text(upcoming.length ? upcoming.map((r) => `[${r.id}] ${describe(r)}`).join("\n") : "No reminders set.");
});

export const cancelReminderTool = tool(
  "cancel_reminder",
  "Cancel reminders by id, or by a phrase their text contains.",
  { match: z.string().min(2) },
  async ({ match }) => {
    const list = readReminders();
    const m = match.toLowerCase();
    const hit = list.filter((r) => !r.done && (r.id === match || r.text.toLowerCase().includes(m)));
    writeReminders(list.filter((r) => !hit.includes(r)));
    return text(hit.length ? `Cancelled: ${hit.map((r) => r.text).join("; ")}` : "No matching reminder.");
  },
);
