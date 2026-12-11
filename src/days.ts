import { existsSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { query } from "@anthropic-ai/claude-agent-sdk";
import { config, paths, HOME } from "./config.js";
import { dayOf, formatLine, readTranscript, summaryPath, transcriptPath } from "./tools/day.js";
import { learnFromDay } from "./learn.js";

/**
 * End of day: turn each finished day's transcript into a short summary, then delete the transcript.
 * Runs after start-up and every half hour, so a day gets done even if the Mac slept through midnight.
 */

const CHUNK = 120_000; // characters per summarisation pass; long days are summarised in parts first

const instructions = (day: string) =>
  `You are ${config.name}, ${config.owner}'s personal assistant. Below is everything the Mac's microphone heard near ` +
  `${config.owner} on ${day} (local times). It mixes ${config.owner}, other people, and sometimes TV, video or music audio, ` +
  `and the speech recognition makes mistakes. Lines marked (to you) were said to you; ` +
  `lines starting "${config.owner}:" are ${config.owner}'s own voice and "someone else:" another person (unmarked lines: unknown).\n\n` +
  `Write ${config.owner}'s end-of-day summary in markdown, under 400 words, using only these sections and skipping empty ones:\n` +
  `## The day in brief\n3 to 5 sentences.\n` +
  `## Conversations\nWho was talked to or about, and what about, roughly when.\n` +
  `## Decisions and commitments\nIncluding promises made by or to ${config.owner}, with times.\n` +
  `## Ideas worth keeping\n` +
  `## To-dos\nA checkbox list (- [ ] ...).\n` +
  `## Notable lines\nA few short quotes with times.\n\n` +
  `Leave out TV, video and music content unless ${config.owner} reacted to it. Do not invent anything; if something is unclear, say so briefly. ` +
  `Reply with the summary only.`;

/** One self-contained question to Claude, without tools or session history (also used by learn.ts). */
export async function oneShot(prompt: string, model?: string): Promise<string> {
  return ask(prompt, model);
}

async function ask(prompt: string, model = config.model): Promise<string> {
  for await (const msg of query({
    prompt,
    options: {
      cwd: HOME,
      model,
      settingSources: [],
      tools: [],
      maxTurns: 1,
      persistSession: false, // the day's transcript is not kept in Claude Code's session history
    },
  })) {
    if (msg.type === "result") {
      if (msg.subtype === "success" && !msg.is_error) return msg.result.trim();
      throw new Error(`summary failed (${msg.subtype})`);
    }
  }
  throw new Error("summary returned nothing");
}

export async function summariseDay(day: string, lines: string[]): Promise<string> {
  const transcript = lines.join("\n");
  if (transcript.length <= CHUNK) return ask(`${instructions(day)}\n\n---\n${transcript}`);
  // A long day: take notes on each part, then summarise the notes.
  const parts: string[] = [];
  let part = "";
  for (const line of lines) {
    if (part.length + line.length > CHUNK) {
      parts.push(part);
      part = "";
    }
    part += line + "\n";
  }
  if (part) parts.push(part);
  const notes: string[] = [];
  for (const [i, p] of parts.entries()) {
    notes.push(await ask(`${instructions(day)}\n\nThis is part ${i + 1} of ${parts.length} of the day.\n\n---\n${p}`));
  }
  return ask(`${instructions(day)}\n\nBelow are summaries of each part of the day, in order. Merge them into one.\n\n---\n${notes.join("\n\n---\n")}`);
}

let running = false;

export async function summariseFinishedDays(log: (line: string) => void = () => {}) {
  if (running || !existsSync(paths.days)) return;
  running = true;
  try {
    const today = dayOf(new Date());
    const days = readdirSync(paths.days)
      .filter((f) => /^\d{4}-\d{2}-\d{2}\.jsonl$/.test(f))
      .map((f) => f.slice(0, 10))
      .filter((d) => d < today)
      .sort();
    for (const day of days) {
      const heard = readTranscript(day);
      if (heard.length) {
        const summary = await summariseDay(day, heard.map(formatLine));
        const title = new Date(`${day}T12:00:00`).toLocaleDateString("en-GB", { weekday: "long", day: "numeric", month: "long", year: "numeric" });
        writeFileSync(summaryPath(day), `# ${title}\n\n${summary}\n`);
        // What from this day is worth knowing for good: people, projects, preferences, promises.
        const learned = await learnFromDay(day, summary).catch((err) => {
          log(`learning from ${day} failed: ${(err as Error).message}`);
          return undefined;
        });
        if (learned) log(`learned ${learned.added.length} fact(s), retired ${learned.retired.length} from ${day}`);
      }
      rmSync(transcriptPath(day), { force: true }); // summary kept, transcript discarded
      log(`summarised ${day} (${heard.length} lines) and deleted its transcript`);
    }
  } catch (err) {
    log(`day summary failed: ${(err as Error).message}`);
  } finally {
    running = false;
  }
}
