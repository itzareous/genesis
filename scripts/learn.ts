// Dry runs of nightly learning (nothing is written): a thin real summary, and a rich made-up one.
import { readFileSync } from "node:fs";
import { learnFromDay } from "../src/learn.js";

const real = readFileSync("data/days/2026-11-21.md", "utf8");
console.log("== 21 November (real, thin)\n", await learnFromDay("2026-11-21", real, { apply: false }));

const madeUp = `## The day in brief
A busy work day. The owner decided to shut the side project down for good after the YouTube channel got a strike, and to focus on the main product.
## Conversations
- 10:05 with Sam, the backend engineer: the payments release goes out Thursday.
- 15:30 the owner promised Maya (an investor contact at Northwind Ventures) the pitch deck by Friday.
- In passing, the owner said they hate morning meetings before 10.
- A football match was on TV in the evening.
## To-dos
- [ ] Send Maya the deck by Friday`;
console.log("== made-up day\n", await learnFromDay("2026-11-23", madeUp, { apply: false }));
process.exit(0);
