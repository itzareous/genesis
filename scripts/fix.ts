// What Genesis would do for each current problem (dry run: nothing is restarted or re-run).
import { checkAll, fix } from "../src/watch.js";

for (const c of (await checkAll()).filter((c) => !c.ok)) {
  console.log(`${c.name}: ${c.detail}\n  → ${c.fix ? await fix(c.id, { dryRun: true }) : "no automatic fix"}`);
}
process.exit(0);
