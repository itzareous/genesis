// Run every system check once and print the report Genesis sees.
import { checkAll, report } from "../src/watch.js";

const t0 = Date.now();
console.log(report(await checkAll()));
console.log(`(${((Date.now() - t0) / 1000).toFixed(1)}s)`);
