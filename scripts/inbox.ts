// Run the background inbox check once against the real Gmail, without marking anything as reported.
import { checkInbox, inboxHours } from "../src/inbox.js";

const t0 = Date.now();
const found = await checkInbox({ record: false, trace: (l) => console.log("  ", l) });
console.log(`within alert hours: ${inboxHours()}; took ${((Date.now() - t0) / 1000).toFixed(1)}s`);
console.log(found.length ? found : "nothing new needs you");
process.exit(0);
