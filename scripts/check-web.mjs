import { readFileSync } from "node:fs";
import { strict as assert } from "node:assert";
import vm from "node:vm";

const html = readFileSync(new URL("../web/index.html", import.meta.url), "utf8");
const source = html.split("<script>")[1].split("</script>")[0];
new vm.Script(source);
const settle = async () => { for (let i = 0; i < 5; i++) await new Promise(setImmediate); };
const unescape = s => s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&amp;/g, "&");

/// The whole page script on a small stand-in for the browser, with a server that answers when told to.
function openPage(server) {
  const elements = {}, toasts = [];
  const parse = html => html.split(/<div class="(?:rep|snip)">/).slice(1).map(row => {
    const fields = [...row.matchAll(/<input[^>]* value="([^"]*)"/g)].map(m => ({ value: unescape(m[1]), focus() {} }));
    const area = row.match(/<textarea[^>]*>\n?([^<]*)<\/textarea>/);
    if (area) fields.push({ value: unescape(area[1]), focus() {} });
    return { fields, querySelectorAll: () => fields, querySelector: s => fields[[".f", ".n"].includes(s) ? 0 : 1] };
  });
  const element = id => elements[id] ??= {
    id, handlers: {}, rows: [], dataset: {}, classList: { add() {}, remove() {}, toggle() {} }, focus() {},
    disabled: new RegExp(`id="${id.slice(1)}"[^>]* disabled`).test(html),
    addEventListener(type, callback) { this.handlers[type] = callback; },
    set innerHTML(html) { this.rows = parse(html); this.html = html; },
    insertAdjacentHTML(_, html) { this.rows.push(...parse(html)); },
    set textContent(text) { if (id === "#toast") toasts.push(text); },
    fire(type, target) { if (!this.disabled) return this.handlers[type]?.({ target: target ?? this }); },
  };
  const context = vm.createContext({
    document: {
      querySelector: id => element(id.split(" ")[0]), activeElement: null,
      querySelectorAll: s => element(s.split(" ")[0]).rows,
    },
    location: { hash: "", pathname: "/" }, sessionStorage: { getItem: () => "session" }, window: {},
    AbortSignal, TextEncoder, Intl, setInterval() {}, setTimeout() {}, clearTimeout() {},
    fetch: async (path, opts) => {
      const [status, body] = await server.answer(path, opts);
      return { ok: status < 400, status, json: async () => JSON.parse(JSON.stringify(body)) };
    },
  });
  vm.runInContext(source, context);
  return { $: element, toasts, run: code => vm.runInContext(code, context) };
}

/// Keeps the two lists as Ten4 does: a save replaces one, unless it was based on another version.
function fakeServer(config) {
  const server = {
    config: { fillerWords: [], vocabulary: [], replacements: {}, snippets: {}, preferredMic: "", speechModel: "parakeet-v2", ...config },
    puts: [], hold: null, slow: null,
    get revisions() { return { replacements: JSON.stringify(server.config.replacements), snippets: JSON.stringify(server.config.snippets) }; },
    async answer(path, opts) {
      if (path.startsWith("/api/history")) return [200, { rows: [], size: 0, before: 0, fileID: "" }];
      if (path === "/api/state") {
        const state = { config: server.config, revisions: server.revisions, mics: [], ready: true, status: "" };
        await server.hold;
        return [200, state];
      }
      const { basedOn, ...changes } = JSON.parse(opts.body);
      server.puts.push(changes);
      await server.slow;
      if (basedOn && Object.keys(basedOn).some(k => basedOn[k] !== server.revisions[k])) return [409, { error: "changed somewhere else" }];
      server.config = { ...server.config, ...changes };
      return [200, { ...server.config, config: server.config, revisions: server.revisions }];
    },
  };
  return server;
}

const lists = [
  { key: "replacements", list: "#reps", add: "#addRep", save: "#saveReps" },
  { key: "snippets", list: "#snips", add: "#addSnip", save: "#saveSnips" },
];
for (const { key, list, add, save } of lists) {
  // Adding and saving before the saved list has loaded must not replace it.
  let release;
  const slow = fakeServer({ [key]: { existing: "keep" } });
  slow.hold = new Promise(resolve => { release = resolve; });
  const early = openPage(slow);
  early.$(add).fire("click");
  early.$(save).fire("click");
  release();
  await settle();
  early.$(add).fire("click");
  const row = early.$(list).rows.at(-1).fields;
  [row[0].value, row[1].value] = ["new", "test"];
  early.$(list).fire("input");
  early.$(save).fire("click");
  await settle();
  assert.deepEqual(slow.config[key], { existing: "keep", new: "test" }, key + ": saved list lost");

  // A second tab changed the list while this one has a draft.
  const shared = fakeServer({ [key]: { a: "1" } });
  const [one, two] = [openPage(shared), openPage(shared)];
  await settle();
  for (const [page, name] of [[one, "one"], [two, "two"]]) {
    page.$(add).fire("click");
    page.$(list).rows.at(-1).fields[0].value = name;
    page.$(list).rows.at(-1).fields[1].value = "text";
    page.$(save).fire("click");
    await settle();
  }
  assert.deepEqual(shared.config[key], { a: "1", one: "text" }, key + ": another tab's change lost");
  assert.ok(two.toasts.at(-1).startsWith("Not saved: changed somewhere else"));
  await two.run("pollState()");
  assert.equal(two.$(list).rows.at(-1).fields[0].value, "two"); // the draft is still there
  // The tab that saved can go on, and so can one that typed during its save.
  one.$(list).rows.at(-1).fields[1].value = "text 2";
  one.$(list).fire("input");
  one.$(save).fire("click");
  one.$(list).rows.at(-1).fields[1].value = "text 3";
  one.$(list).fire("input");
  await settle();
  assert.equal(shared.config[key].one, "text 2");
  assert.equal(one.$(list).rows.at(-1).fields[1].value, "text 3");
  one.$(save).fire("click");
  await settle();
  assert.equal(shared.config[key].one, "text 3");

  // A state that was requested before a save finished shows the old list.
  shared.hold = new Promise(resolve => { release = resolve; });
  const stale = one.run("pollState()");
  one.$(list).rows.at(-1).fields[1].value = "text 4";
  one.$(list).fire("input");
  one.$(save).fire("click");
  await settle();
  assert.equal(shared.config[key].one, "text 4");
  release();
  await stale;
  assert.equal(one.$(list).rows.at(-1).fields[1].value, "text 4");
  shared.hold = null;

  // Without edits there is nothing to save.
  shared.puts.length = 0;
  one.$(save).fire("click");
  await settle();
  assert.deepEqual(shared.puts, [], key + ": saved without edits");

  // A list waiting its turn to be saved keeps the version its rows came from, or the one its own last save made.
  for (const own of [false, true]) {
    const queued = fakeServer({ [key]: { a: "1" } }), tab = openPage(queued);
    await settle();
    const edit = text => { tab.$(list).rows[0].fields[1].value = text; tab.$(list).fire("input"); tab.$(save).fire("click"); };
    queued.slow = new Promise(resolve => { release = resolve; });
    if (own) edit("2"); else tab.run("save({ sounds: true })");
    await settle();
    edit("3");
    if (!own) queued.config = { ...queued.config, [key]: { a: "1", remote: "new" } }; // another tab saves
    release();
    await settle();
    assert.deepEqual(queued.config[key], own ? { a: "3" } : { a: "1", remote: "new" }, key + ": queued save");
    assert.equal(tab.$(list).rows[0].fields[1].value, "3");
  }

  // A name JavaScript treats as special is a name like any other.
  const special = fakeServer({ [key]: JSON.parse('{"__proto__":"x","a":"1"}') }), tab = openPage(special);
  await settle();
  tab.$(list).fire("input");
  tab.$(save).fire("click");
  await settle();
  assert.equal(JSON.stringify(special.config[key]), '{"__proto__":"x","a":"1"}', key + ": special name lost");
}

const snips = fakeServer({ snippets: { "office address": "\n1 Example Street\nSampletown", 'a"b': "</textarea><b>" } });
const page = openPage(snips);
await settle();
assert.deepEqual(page.$("#snips").rows.map(r => r.fields.map(f => f.value)),
  [["office address", "\n1 Example Street\nSampletown"], ['a"b', "</textarea><b>"]]);
const saveRows = async (...rows) => {
  page.$("#snips").rows = rows.map(values => {
    const fields = values.map(value => ({ value }));
    return { fields, querySelectorAll: () => fields, querySelector: s => fields[s === ".n" ? 0 : 1] };
  });
  page.$("#snips").fire("input");
  snips.puts = [];
  page.$("#saveSnips").fire("click");
  await settle();
  return snips.puts;
};
for (const bad of [[["a", "1"], ["a", "2"]], [["", "text"]], [["name", ""]],
                   [["caf\u00e9", "1"], ["cafe\u0301", "2"]], // the same name, stored in two ways
                   Array.from({ length: 41 }, (_, i) => ["item " + i, "é".repeat(5000)])]) { // 410 KB
  page.toasts.length = 0;
  assert.deepEqual(await saveRows(...bad), []);
  assert.ok(page.toasts.at(-1).startsWith("Not saved: "), page.toasts.at(-1));
}
assert.ok(page.toasts.at(-1).includes("411 KB together and can be 400 KB"), page.toasts.at(-1));
assert.deepEqual(await saveRows([" cafe\u0301 ", "1\n2"], ["", ""]), [{ snippets: { "caf\u00e9": "1\n2" } }]);
assert.equal(JSON.stringify(await saveRows(["__proto__", "x"])), '[{"snippets":{"__proto__":"x"}}]');

// History: one request at a time, and older pages after newer ones.
const handlers = {};
let complete, requests = 0;
const ui = vm.createContext({
  $: id => ({ addEventListener(type, callback) { handlers[id + type] = callback; } }),
  api: () => { requests++; return new Promise(resolve => { complete = resolve; }); },
  renderStats() {}, renderHistory() {},
});
vm.runInContext(source.slice(source.indexOf("let state"), source.indexOf("function toast")) +
  source.slice(source.indexOf("let before ="), source.indexOf("// Events")), ui);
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
