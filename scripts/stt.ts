import { transcribe } from "../src/voice/listener.js";
const t0 = Date.now();
console.log(JSON.stringify(await transcribe(process.argv[2])), `${Date.now() - t0}ms`);
