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
    showModal() { this.open = true; }, close() { this.open = false; this.handlers.close?.(); },
    set innerHTML(html) { this.rows = parse(html); this.html = html; },
    insertAdjacentHTML(_, html) { this.rows.push(...parse(html)); },
    set textContent(text) { if (id === "#toast") toasts.push(text); },
    fire(type, target, event) { if (!this.disabled) return this.handlers[type]?.({ target: target ?? this, preventDefault() {}, ...event }); },
  };
  const context = vm.createContext({
    document: {
      querySelector: id => element(id.split(" ")[0]), activeElement: null,
      querySelectorAll: s => element(s.split(" ")[0]).rows,
    },
    location: { hash: "", pathname: "/" }, sessionStorage: { getItem: () => "session" }, window: {}, getSelection: () => null,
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
function fakeServer(config, rows = []) {
  const server = {
    config: { fillerWords: [], vocabulary: [], replacements: {}, snippets: {}, preferredMic: "", speechModel: "parakeet-v2", ...config },
    puts: [], hold: null, slow: null,
    get revisions() { return { replacements: JSON.stringify(server.config.replacements), snippets: JSON.stringify(server.config.snippets) }; },
    async answer(path, opts) {
      if (path.startsWith("/api/history")) return [200, { rows, size: rows.length, before: 0, fileID: "" }];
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

// Word fixes are matched as Config.applyReplacements does. The expected texts came from that function.
const matcher = openPage(fakeServer({}));
for (const [fixes, text, expected] of [
  [{ cube: "kube" }, "Cube, CUBE and cubes. Icecube", "kube, kube and cubes. Icecube"],
  [{ "cloud code": "Claude Code", cloud: "Claude" }, "cloud code in the cloud", "Claude Code in the Claude"],
  [{ cube: "kube", kube: "K8s" }, "cube kube", "kube K8s"], // a fix sees the original wording
  [{ don: "Dawn" }, "don't Don", "Dawn't Dawn"],
  [{ cafe: "X" }, "caf\u00e9 cafe\u0301 cafe", "caf\u00e9 cafe\u0301 X"],
  [{ "\u00e9t\u00e9": "X" }, "\u00c9t\u00e9 \u00e9t\u00e9s", "X \u00e9t\u00e9s"],
  [{ strasse: "X" }, "die Stra\u00dfe und STRASSE", "die X und X"],
  [{ "stra\u00dfe": "X" }, "die Strasse", "die X"],
  [{ "c++": "X" }, "c++ c++a", "c++ Xa"],
  [{ "a.b": "$1 $& \\1" }, "a.b axb", "$1 $& \\1 axb"],
  [{ Foo: "1", foo: "2" }, "foo FOO", "1 1"],
  [{}, "as is", "as is"],
]) assert.equal(matcher.run(`applyFixes(${JSON.stringify(text)}, ${JSON.stringify(fixes)})`), expected, text);

// A selection becomes whole words without the punctuation around them, and which of several it is.
for (const [text, part, expected] of [
  ["The cube, now.", "ub", { heard: "cube", nth: 0 }],
  ["The cube, now.", " cube, ", { heard: "cube", nth: 0 }],
  ["A caf\u00e9 cube", "af", { heard: "caf\u00e9", nth: 0 }],
  ["cloud  code here", "oud  co", { heard: "cloud code", nth: 0 }],
  ["one, two", ", ", null],
]) assert.equal(JSON.stringify(matcher.run(`pickWords(${JSON.stringify(text)}, ${text.indexOf(part)}, ${text.indexOf(part) + part.length})`)), JSON.stringify(expected));
assert.equal(matcher.run('pickWords("cube or Cube", 8, 12).nth'), 1);

// Fix this word.
const spoken = (localText, more) => ({ mode: "dictate", date: "2026-01-02T03:04:05Z", outputMode: "local", app: "Editor", audioSeconds: 1, sttMs: 9, localText, ...more });
/// Opens the form for one dictation, as if `heard` had been selected there.
async function fixing(texts, { fixes = {}, heard = "", should = "", at = 0 } = {}) {
  const server = fakeServer({ replacements: fixes }, texts.map(t => typeof t === "string" ? spoken(t) : t));
  const page = openPage(server);
  await settle();
  page.$("#saveReps").click = () => page.$("#saveReps").fire("click");
  page.server = server;
  page.type = (heard, should) => { [page.$("#fixHeard").value, page.$("#fixShould").value] = [heard, should]; page.$("#fixForm").fire("input"); };
  page.submit = async () => { if (!page.$("#fixSave").disabled) page.$("#fixForm").fire("submit"); await settle(); };
  page.press = async dataset => { page.$("#fixDialog").fire("click", { dataset }); await settle(); };
  page.notes = () => unescape((page.$("#fixNotes").html ?? "").replace(/<[^>]*>/g, ""));
  page.$("#list").fire("click", { dataset: { fix: String(at) } });
  assert.equal(page.$("#fixDialog").open, true);
  page.type(heard, should);
  return page;
}
{
  // A plain fix: the count, the examples, the save and the undo.
  const fixes = { existing: "Keep", __proto__x: "1" };
  const p = await fixing(["Restart the cube now.", "The CUBE is up.", "Two cubes.", "Nothing here.", spoken("", { sttError: "too short" })],
    { fixes, heard: "cube", should: "Kube" });
  assert.ok(p.notes().includes("Would have changed 2 of 4 loaded dictations"), p.notes());
  assert.ok(p.$("#fixNotes").html.includes("The <del>CUBE</del> <ins>Kube</ins> is up."), p.$("#fixNotes").html);
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { ...fixes, cube: "Kube" });
  await p.press({ act: "undo" });
  assert.deepEqual(p.server.config.replacements, fixes);
  assert.ok(p.notes().includes("Undone"), p.notes());
}
{
  // Undo changes nothing once the list has changed somewhere else.
  const p = await fixing(["Restart the cube."], { heard: "cube", should: "Kube" });
  await p.submit();
  p.server.config.replacements = { ...p.server.config.replacements, other: "tab" };
  await p.press({ act: "undo" });
  assert.deepEqual(p.server.config.replacements, { cube: "Kube", other: "tab" });
  assert.ok(p.notes().includes("nothing was undone"), p.notes());
}
{
  // An outdated list is refused, and the next try starts from the new one.
  const p = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  p.server.config.replacements = { a: "1", other: "tab" };
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { a: "1", other: "tab" });
  assert.ok(p.notes().includes("changed somewhere else"), p.notes());
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { a: "1", other: "tab", cube: "Kube" });
}
// What would never work is refused, with the reason.
for (const [text, heard, should, reason, fixes] of [
  ["Restart the cube.", "", "Kube", "Type the word"],
  ["Restart the cube.", "cube", " ", "Type what it should have been"],
  ["Restart the cube.", "cube", "cube", "already"],
  ["Restart the Kube.", "kube", "Kube", "already"],
  ["Call room 12 now.", "room 12", "Room B", "numbers"],
  ["Well, cube it.", "well, cube", "Kube", "punctuation"],
  ["The comma here.", "comma", "Kama", "punctuation"],
  ["Please restart the old cube.", "please restart the old cube", "x", "four words"],
  ["Restart the cube.", "cub", "Kube", "isn't in this dictation"],
  ["Use c++ here.", "c++", "C", "isn't in this dictation"],
  ["Restart the cube.", "Cube", "Kube", "already becomes “K8s”", { cube: "K8s" }],
  ["Try cloud code.", "code", "Kode", "already becomes “Claude Code”", { "cloud code": "Claude Code" }],
  [spoken("The cube control works.", { beforeFillers: "The cube, um, control works." }), "cube control", "kubectl", "filler"],
  ["Restart the cube.", "cube", "Kube", "200", Object.fromEntries(Array.from({ length: 200 }, (_, i) => ["word" + i, "x"]))],
]) {
  const p = await fixing([text], { fixes, heard, should });
  assert.ok(p.notes().includes(reason), `${heard} → ${should}: ${p.notes()}`);
  assert.equal(p.$("#fixSave").disabled, true, heard);
  await p.submit();
  assert.deepEqual(p.server.puts, []);
}
{
  // A common word needs a second click, and a longer phrase is offered.
  const p = await fixing(["Restart their now."], { heard: "their", should: "there" });
  assert.ok(p.notes().includes("common word"), p.notes());
  await p.submit();
  assert.deepEqual(p.server.puts, []);
  p.type("their", "they're"); // another fix starts over
  await p.submit();
  assert.deepEqual(p.server.puts, []);
  await p.press({ act: "longer", i: "0" });
  assert.deepEqual([p.$("#fixHeard").value, p.$("#fixShould").value], ["Restart their", "Restart they're"]);
  p.type("their", "there");
  await p.submit();
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { their: "there" });
}
{
  // So does a word in more than three other dictations, right or wrong there.
  const others = n => ["Ask atlas.", ...Array(n).fill("Atlas is here.")];
  const few = await fixing(others(3), { heard: "atlas", should: "Atlas" });
  assert.ok(few.notes().includes("changed 1 of 4"), few.notes()); // the others are right already
  await few.submit();
  assert.equal(few.server.puts.length, 1);
  const many = await fixing(others(4), { heard: "atlas", should: "Atlas" });
  assert.ok(many.notes().includes("in 4 other"), many.notes());
  await many.submit();
  assert.equal(many.server.puts.length, 0);
  await many.submit();
  assert.equal(many.server.puts.length, 1);
}
{
  // The wrong word came from a fix: that one can go, and come back.
  const p = await fixing(["Restart the Cube."], { fixes: { kube: "Cube", a: "1" }, heard: "Cube", should: "cubicle" });
  assert.ok(p.notes().includes("“kube” → “Cube”"), p.notes());
  await p.submit();
  assert.deepEqual(p.server.puts, []);
  await p.press({ act: "remove", i: "0" });
  assert.deepEqual(p.server.config.replacements, { a: "1" });
  await p.press({ act: "undo" });
  assert.deepEqual(p.server.config.replacements, { kube: "Cube", a: "1" });
}
{
  // Unsaved edits in the card come first, and stay.
  const p = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  const draft = p.$("#reps").rows[0].fields;
  draft[1].value = "draft";
  p.$("#reps").fire("input");
  p.$("#fixForm").fire("input");
  assert.ok(p.notes().includes("unsaved"), p.notes());
  assert.equal(p.$("#fixSave").disabled, true);
  await p.press({ act: "saveCard" });
  assert.deepEqual(p.server.config.replacements, { a: "draft" });
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { a: "draft", cube: "Kube" });
  // A draft typed while a fix is being saved is kept, and can't overwrite the fix.
  const q = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  q.$("#fixForm").fire("submit");
  q.$("#reps").rows[0].fields[1].value = "draft";
  q.$("#reps").fire("input");
  await settle();
  assert.equal(q.$("#reps").rows[0].fields[1].value, "draft");
  q.$("#saveReps").fire("click");
  await settle();
  assert.deepEqual(q.server.config.replacements, { a: "1", cube: "Kube" });
}
{
  // Dictations, fixes and typed words are text, never HTML.
  const evil = '<img src=x onerror=alert(1)> cube "><script>alert(1)</script>';
  const p = await fixing([evil, "other " + evil], { fixes: { '<b>"x': "cube" }, heard: "cube", should: '<i onclick="x">' });
  assert.ok(p.notes().includes('<i onclick="x">'), p.notes());
  for (const id of ["#fixNotes", "#list"])
    assert.ok(!/<(?:img|script|b|i)\b/.test(p.$(id).html), p.$(id).html);
  assert.ok(!/data-copy="[^"]*"[^>]*onerror/.test(p.$("#list").html));
}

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
