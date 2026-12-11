import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { tellApp } from "../bridge.js";
import { enqueue, findEmployee } from "../employees.js";
import { findRoutine, listRoutines, routineTask } from "../routines.js";

/** Genesis's side of routines: start or stop watching (Teach by watching), list them, and do one (itself or by a member). */

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

export const watchMeTool = tool(
  "watch_me",
  `Start Teach by watching: ${config.owner} shows you a task once on the Mac ("watch me", "let me show you how I do this") ` +
    `and it becomes a routine they review. A small indicator shows it's watching; it stops when they press Stop, say "stop ` +
    `watching", or after 10 minutes. Password fields are never recorded. Say you're watching and that they can talk you through it.`,
  {},
  async () => {
    tellApp({ t: "teachStart" });
    return text("Watching now (the indicator is at the top of the screen). They can talk you through it; it stops on Stop, “stop watching”, or after 10 minutes.");
  },
);

export const stopWatchingTool = tool(
  "stop_watching",
  `Stop Teach by watching ("stop watching", "that's it", "done"). The routine is written up for ${config.owner} to review on the Crew page.`,
  {},
  async () => {
    tellApp({ t: "teachStop" });
    return text(`Stopped. I'm writing it up as a routine; it'll be on the Crew page for ${config.owner} to check and save.`);
  },
);

export const routinesTool = tool(
  "routines",
  `${config.owner}'s routines (tasks they showed you once): their names, when they're used and what changes each time.`,
  {},
  async () => {
    const all = listRoutines();
    if (!all.length) return text(`No routines yet. ${config.owner} can teach one with “watch me”.`);
    return text(all.map((r) => `- ${r.title} (${r.status === "saved" ? "saved" : r.status === "draft" ? "waiting for review" : r.status}): ${r.when}` +
      `${r.inputs.length ? ` Changes each time: ${r.inputs.map((i) => i.name).join(", ")}.` : ""}`).join("\n"));
  },
);

export const runRoutineTool = tool(
  "run_routine",
  `Do one of ${config.owner}'s saved routines ("do my invoice routine for Acme"). Give the details that change each time. ` +
    `Without member, you get the steps and do them yourself now with your screen tools. With member (a crew member who can ` +
    `use the screen or a browser), it's handed to them and they report back.`,
  {
    routine: z.string().describe("The routine's name, or part of it"),
    details: z.record(z.string(), z.string()).optional().describe("This time's details, by the routine's input names"),
    member: z.string().optional().describe("A crew member to hand it to, instead of doing it yourself"),
  },
  async ({ routine, details = {}, member }) => {
    const r = findRoutine(routine);
    if (!r) return text(`No saved routine called “${routine}”. ${listRoutines().filter((x) => x.status === "saved").map((x) => x.title).join(", ") || "There are none yet."}`);
    const task = routineTask(r, details);
    if (member) {
      const e = findEmployee(member);
      if (!e) return text(`No crew member called “${member}”.`);
      if (!r.needs.some((n) => e.capabilities.includes(n))) {
        return text(`${e.name} can't do it: it needs ${r.needs.map((n) => (n === "screen" ? "the screen" : "a browser")).join(" or ")}, which ${e.name} doesn't have.`);
      }
      enqueue(e, task, "chat");
      return text(`Handed “${r.title}” to ${e.name}. They'll report back.`);
    }
    return text(`${task}\n\nDo it now, with your screen tools. Say briefly when it's done.`);
  },
);

export const routineTools = [watchMeTool, stopWatchingTool, routinesTool, runRoutineTool];
