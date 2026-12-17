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
complete({ rows: [], size: 0, before: 0, fileID: "" });
await new Promise(setImmediate);
assert.equal(vm.runInContext("polling", ui), false);
for (const [older, rows, size, before] of [[false, Array(2000).fill(3), 3, 2], [true, [2,1], 3, 0], [false, [4], 4, 3]]) {
  const work = vm.runInContext("pollHistory(" + older + ")", ui);
  complete({rows, size, before, fileID: "a"});
  await work;
}
assert.equal(vm.runInContext("[history[0], ...history.slice(-3)].join()", ui), "4,3,2,1");
let stored, cleared, calls = 0;
const sessionUI = vm.createContext({
  location: { hash: "#once", pathname: "/" }, AbortSignal,
  sessionStorage: { setItem: (_, token) => { stored = token; } },
  window: { history: { replaceState: () => { cleared = true; } } },
  fetch: async (path, opts) => {
    calls++;
    const exchange = path === "/api/session";
    assert.equal(cleared, true);
    assert.equal(opts.headers["X-Ten4"], exchange ? "once" : "session");
    return { status: exchange ? 200 : 403, ok: exchange, json: async () => ({token:"session"}) };
  }
});
vm.runInContext(source.slice(source.indexOf("const code ="), source.indexOf("let state")), sessionUI);
await assert.rejects(vm.runInContext('api("/api/state")', sessionUI));
assert.equal(stored, "session");
assert.equal(calls, 2);
assert.equal(vm.runInContext("expired", sessionUI), true);
console.log("Web checks passed");
