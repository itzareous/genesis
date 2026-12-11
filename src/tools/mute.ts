import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { isMuted, mute, unmute } from "../mute.js";

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

/** Genesis's own voice on or off (meetings): the model's way in, for anything the plain voice commands don't cover. */
export const muteTool = tool(
  "mute_genesis",
  `Mute your own voice (not the Mac's sound: that's set_volume), e.g. "mute until my meeting ends", "stay quiet till 3". ` +
    `While muted you don't speak at all: replies show on screen, and what you'd bring up yourself goes to Telegram or waits. ` +
    `For "until the meeting ends", look up the event happening now on ${config.owner}'s calendar and pass its end time. ` +
    `No minutes or until = until ${config.owner} unmutes. unmute: true turns your voice back on.`,
  {
    minutes: z.number().positive().max(24 * 60).optional(),
    until: z.string().optional().describe("ISO 8601 time with offset, e.g. the current meeting's end"),
    rest_of_day: z.boolean().optional(),
    unmute: z.boolean().optional(),
  },
  async ({ minutes, until, rest_of_day, unmute: off }) => {
    if (off) return text(unmute());
    if (until) {
      const at = new Date(until);
      if (Number.isNaN(at.getTime())) return text("That time didn't make sense; pass an ISO time.");
      return text(mute({ until: at }));
    }
    const said = mute(rest_of_day ? "day" : minutes ? { minutes } : "forever");
    return text(isMuted() ? `${said} Your reply now shows on screen only.` : said);
  },
);
