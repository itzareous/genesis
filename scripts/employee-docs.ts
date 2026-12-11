// Item 5: employees save longer work as a private Google Doc in the owner's Drive, linked from the report.
// Leaves the test doc in Drive (its title starts "Genesis docs test"); delete it after checking.
import { addEmployee, execute, newRun, privateDoc, removeEmployee } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const doc = { title: "T", textContent: "# Hi", contentMimeType: "text/markdown" };
check("a folder is dropped (a shared folder would share it)", JSON.stringify(privateDoc({ ...doc, parentId: "shared-folder" })) === JSON.stringify(doc));
check("uploads that aren't text are refused", privateDoc({ ...doc, contentMimeType: "application/pdf" }) === null && privateDoc({ title: "T", base64Content: "AAA", contentMimeType: "text/plain" }) === null);

const writer = addEmployee({ name: "Docs tester", role: "Writes short research briefs.", instructions: "Write briefs as documents.", capabilities: ["web", "docs"] });
try {
  const run = await execute(writer, newRun(writer,
    "Write a brief of about 400 words, as a Google Doc titled 'Genesis docs test: how small businesses pay for software', on the main ways small businesses pay for software subscriptions. Use two or three sources.", "test"));
  console.log(`  run: ${run.status}, docs: ${JSON.stringify(run.docs)}, denied: ${JSON.stringify(run.denied)}, proposals: ${run.proposals.length}`);
  console.log(`  report: ${run.report?.slice(0, 400)}`);
  check("saved one doc, without asking", run.docs?.length === 1 && run.proposals.length === 0);
  const link = run.report?.match(/https:\/\/docs\.google\.com\/[^\s)\]]+/)?.[0];
  check("the report links it", Boolean(link), link);
} finally {
  removeEmployee(writer.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
