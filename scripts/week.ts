import { weekDays, weekMaterial, writeWeeklyReview } from "../src/week.js";

/** Write this week's review now and print it (--material: just show what it's written from). */
console.log("days:", weekDays().join(", "));
const material = weekMaterial();
console.log(`material: ${material.length} chars`);
if (process.argv.includes("--material")) console.log(material);
else {
  const t = Date.now();
  console.log(await writeWeeklyReview());
  console.log(`(${Math.round((Date.now() - t) / 1000)} s)`);
}
process.exit(0);
