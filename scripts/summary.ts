// Summarise a made-up past day (2000-01-01), print the result, and clean up.
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { paths } from "../src/config.js";
import { summariseFinishedDays } from "../src/days.js";
import { summaryPath, transcriptPath } from "../src/tools/day.js";

const day = "2000-01-01";
const lines: [string, string, boolean?][] = [
  ["09:02", "Morning. Did the payments thing go out last night?"],
  ["09:03", "Not yet, Sam said he'd push it after lunch."],
  ["09:15", "Genesis, what's the weather today?", true],
  ["10:40", "Okay so for the newsletter, what if we send the best clip at 6pm instead of noon?"],
  ["10:41", "Yeah, engagement is better in the evening."],
  ["13:05", "In tonight's episode, the detective finally confronts Marcus."],
  ["15:30", "I promised Maya I'd send her the pitch deck by Friday."],
  ["15:31", "Remind me to book the venue for the launch."],
  ["18:20", "We should try a referral discount for hotels on the app, maybe ten percent."],
];
mkdirSync(paths.days, { recursive: true });
writeFileSync(
  transcriptPath(day),
  lines.map(([t, text, to]) => JSON.stringify({ at: `${day}T${t}:00+01:00`, text, ...(to ? { to: "genesis" } : {}) })).join("\n") + "\n",
);
await summariseFinishedDays(console.log);
console.log("transcript deleted:", !existsSync(transcriptPath(day)));
console.log(readFileSync(summaryPath(day), "utf8"));
rmSync(summaryPath(day));
