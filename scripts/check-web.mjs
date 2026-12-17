import { readFileSync } from "node:fs";
import { strict as assert } from "node:assert";
import vm from "node:vm";

const html = readFileSync(new URL("../web/index.html", import.meta.url), "utf8");
const source = html.split("<script>")[1].split("</script>")[0];
new vm.Script(source);
const handlers = {};
const $ = id => ({ addEventListener(type, callback) { handlers[id + type] = callback; } });
let complete, requests = 0;
const ui = vm.createContext({
  $, document: { querySelectorAll: () => [] },
  save: () => new Promise(resolve => { complete = resolve; }),
  api: () => { requests++; return new Promise(resolve => { complete = resolve; }); },
  renderSettings() {}, renderStats() {}, renderHistory() {},
});
vm.runInContext(source.slice(source.indexOf("let state"), source.indexOf("function toast")) +
  source.slice(source.indexOf("let before ="), source.indexOf("// Events")) +
  source.slice(source.indexOf('$("#reps").addEventListener'), source.indexOf('$("#vocab").addEventListener')), ui);
handlers["#repsinput"]();
handlers["#saveRepsclick"]();
handlers["#repsinput"]();
complete(true);
await new Promise(setImmediate);
assert.equal(vm.runInContext("repsDirty", ui), true);
handlers["#saveRepsclick"]();
complete(true);
await new Promise(setImmediate);
assert.equal(vm.runInContext("repsDirty", ui), false);
vm.runInContext("pollHistory(); pollHistory()", ui);
assert.equal(requests, 1);
complete({ rows: [], size: 0, before: 0 });
await new Promise(setImmediate);
assert.equal(vm.runInContext("polling", ui), false);
console.log("Web checks passed");
