import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { tellApp } from "../bridge.js";

/** Genesis's dots become a picture for a few seconds: short text, an icon, a progress ring or a live countdown. */
export const showTool = tool(
  "show",
  "Turn your dots into a picture while you answer: short text (e.g. '31°', '3:15', '12'), an icon, a progress ring, " +
    "or a live countdown. Icons: sun, partly cloudy, cloud, rain, drizzle, storm, fog, snow, wind, moon, check, cross, " +
    "mail, calendar, clock, timer, alarm, heart, warning, music, star, bolt, battery, phone, laptop, home, car, fire, " +
    "thumbs up, money, chart, location, wifi, lock, bell, gift, coffee, play.",
  {
    text: z.string().max(8).optional().describe("Very short: a number, temperature, time or one word."),
    icon: z.string().optional(),
    progress: z.number().min(0).max(100).optional().describe("Percent, drawn as a ring (battery, progress)."),
    countdown: z.number().min(1).max(3600).optional().describe("Seconds: a live countdown with a shrinking ring."),
    seconds: z.number().min(2).max(600).optional().describe("How long to hold it (default 6)."),
  },
  async (args) => {
    tellApp({ t: "show", ...args });
    return { content: [{ type: "text" as const, text: "Showing it." }] };
  },
);
