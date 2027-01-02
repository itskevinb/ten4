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
    set textContent(text) { this.text = text; if (id === "#toast") toasts.push(text); },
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
      if (path === "/api/state" && server.offline) return [500, { error: "offline" }];
      if (path === "/api/state") {
        const state = { config: server.config, revisions: server.revisions, mics: [], ready: true, status: "", ...server.now };
        await server.hold;
        return [200, state];
      }
      const { basedOn, ...changes } = JSON.parse(opts.body);
      server.puts.push(changes);
      await server.slow;
      if (basedOn && Object.keys(basedOn).some(k => basedOn[k] !== server.revisions[k])) return [409, { error: "changed somewhere else" }];
      server.config = { ...server.config, ...changes };
      if (server.lost) throw new Error("no answer");
      return [200, { ...server.config, config: server.config, revisions: server.revisions }];
    },
  };
  return server;
}

{
  // A bot message or a note isn't Claude's work, and Cancel goes once it is too late.
  const server = fakeServer({}), page = openPage(server);
  const shown = async now => { server.now = now; await page.run("pollState()"); return [page.$("#statusText").text, !page.$("#cancelAgent").hidden]; };
  await settle();
  assert.deepEqual(await shown({ agentBusy: true, agentRequest: "what is new" }), ["Claude: “what is new”", true]);
  assert.deepEqual(await shown({ agentBusy: true }), ["Working on your request", true]);
  assert.deepEqual(await shown({ agentBusy: true, agentLate: true }), ["Working on your request", false]);
  assert.deepEqual(await shown({}), ["Ready", false]);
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

// A selection becomes whole words without the punctuation around them, and which of several it is (-1 is none of them).
for (const [text, part, expected] of [
  ["The cube, now.", "ub", { heard: "cube", nth: 0 }],
  ["The cube, now.", " cube, ", { heard: "cube", nth: 0 }],
  ["A caf\u00e9 cube", "af", { heard: "caf\u00e9", nth: 0 }],
  ["cloud  code here", "oud  co", { heard: "cloud code", nth: -1 }],
  ["one, two", ", ", null],
]) assert.equal(JSON.stringify(matcher.run(`pickWords(${JSON.stringify(text)}, ${text.indexOf(part)}, ${text.indexOf(part) + part.length})`)), JSON.stringify(expected));
assert.equal(matcher.run('pickWords("cube or Cube", 8, 12).nth'), 1);
for (const [text, from, nth] of [["go go go", 0, 0], ["go go go", 3, -1], ["go go go go", 3, -1], ["go go go go", 6, 1]])
  assert.equal(matcher.run(`pickWords("${text}", ${from}, ${from + 5}).nth`), nth, text + " from " + from);

// Fix this word.
const spoken = (localText, more) => ({ mode: "dictate", date: "2026-01-02T03:04:05Z", outputMode: "local", app: "Editor", audioSeconds: 1, sttMs: 9, localText, ...more });
/// Opens the form for one dictation, as if `heard` had been selected there.
async function fixing(texts, { fixes = {}, heard = "", should = "", at = 0 } = {}) {
  const server = fakeServer({ replacements: fixes }, texts.map(t => typeof t === "string" ? spoken(t) : t));
  const page = openPage(server);
  await settle();
  page.server = server;
  page.slow = () => { let go; server.slow = new Promise(r => { go = r; }); return async () => { server.slow = null; go(); await settle(); }; };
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
  assert.ok(p.notes().includes("would have changed 2 of 4 loaded dictations"), p.notes());
  assert.ok(/estimate from saved text/i.test(p.notes()) && p.notes().includes("Terminal"), p.notes());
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
  ["Restart the cube.", "cube", "👩\u200d💻", "invisible"],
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
// What recognition may write differently can still be fixed, with a second click.
for (const [text, heard, reason] of [
  ["We sell B2B tools.", "B2B", "numbers and punctuation"],
  ["Well, cube it.", "Well, cube", "numbers and punctuation"],
  ["Use a comma here.", "comma", "numbers and punctuation"],
  ["Paint the red green blue cube.", "the red green blue cube", "long phrase"],
]) {
  const p = await fixing([text], { heard, should: "Kube" });
  assert.ok(p.notes().includes(reason) && p.notes().includes("may not match"), p.notes());
  await p.submit();
  assert.deepEqual(p.server.puts, [], heard);
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { [heard]: "Kube" });
}
{
  // The fix is about the place that was selected, even where another fix wins or the word comes twice.
  const at = (text, heard, nth, should, fixes) => {
    const server = fakeServer({ replacements: fixes ?? {} }, [spoken(text)]), page = openPage(server);
    return settle().then(() => {
      page.run(`openFix(history[0], ${JSON.stringify({ heard, nth })})`);
      page.$("#fixShould").value = should;
      page.$("#fixForm").fire("input");
      return { page, html: page.$("#fixNotes").html };
    });
  };
  const fixes = { "claude code": "Claude Code" };
  const covered = await at("Claude Code then code", "Code", 0, "Kode", fixes);
  assert.ok(covered.html.includes("“claude code” already becomes"), covered.html);
  assert.equal(covered.page.$("#fixSave").disabled, true);
  assert.ok((await at("Claude Code then code", "code", 1, "Kode", fixes)).html.includes("then <del>code</del> <ins>Kode</ins>"));
  const second = await at("use their work then their plan", "their", 1, "there");
  assert.ok(second.html.includes("use their work then <del>their</del> <ins>there</ins> plan"), second.html);
  second.page.$("#fixDialog").fire("click", { dataset: { act: "longer", i: "1" } });
  assert.ok(second.page.$("#fixNotes").html.includes("then <del>their plan</del> <ins>there plan</ins>"), second.page.$("#fixNotes").html);
}
{
  // Repeated words can be selected where no fix would match them. Another place is never taken instead.
  const pick = async (text, from, to, should, fixes) => {
    const p = await fixing([text], { fixes });
    p.run(`openFix(history[0], pickWords(history[0].localText, ${from}, ${to}))`);
    p.$("#fixShould").value = should;
    p.$("#fixForm").fire("input");
    return p;
  };
  const refused = p => {
    assert.ok(p.notes().includes("can't place this phrase"), p.notes());
    assert.equal(p.$("#fixSave").disabled, true);
    assert.ok(!p.$("#fixNotes").html.includes("<del>"), p.$("#fixNotes").html);
  };
  refused(await pick("go go go", 3, 8, "move"));
  refused(await pick("go go go go", 3, 8, "move"));
  refused(await pick("the go go go go", 10, 15, "move", { "the go": "Hugo" })); // that fix moves the places of this one
  refused(await pick(spoken("go go go", { beforeFillers: "go um go go" }), 0, 5, "move"));
  const last = await pick("go go go", 6, 8, "move");
  await last.press({ act: "longer", i: "0" });
  assert.equal(last.$("#fixHeard").value, "go go");
  refused(last);
  const first = await pick("go go go", 0, 5, "move");
  assert.ok(first.$("#fixNotes").html.includes("<del>go go</del> <ins>move</ins> go"), first.$("#fixNotes").html);
}
{
  // Ordinary speech and every word of a spoken command need a second click, on their own or together.
  for (const heard of ["skip", "skip it", "a lot of", "stop the music", "bullet points", "hey", "whats", "what's", "wont", "won't", "doesnt", "doesn't", "isnt", "isn't", "snippet"]) {
    const p = await fixing([heard + " Atlas"], { heard, should: "Kube" });
    assert.ok(p.notes().includes("everyday speech"), heard + ": " + p.notes());
    await p.submit();
    assert.deepEqual(p.server.puts, [], heard);
  }
  const swift = name => readFileSync(new URL(`../Sources/Ten4/${name}.swift`, import.meta.url), "utf8");
  const between = (text, from, to) => { const a = text.indexOf(from), b = text.indexOf(to, a); assert.ok(a >= 0 && b > a, from); return text.slice(a, b); };
  const patterns = [
    ...between(swift("QuickCommands"), "private static let rules", "static func run").match(/#".*?"#/g), // the rest is labels and AppleScript
    between(swift("HomeAssistant"), "private static let colors", "static func hasDecimal"),
    between(swift("Selection"), "case bullets", "static func"),
    between(swift("Wake"), "cancelRegex = ", "static func isCancel"),
    between(swift("ScratchThat"), "[[", "contains"), between(swift("VoiceNote"), "starts(with:", ") ?"),
    between(swift("VoiceNote"), "let leadIns", "/// These could also"), // not the misheard forms: those are what a fix is for
    between(swift("VoiceCommand"), "static let leadIns", "/// Where the words"),
    between(swift("Snippets"), "past(verb:", ")"), between(swift("BotMessage"), "past(verb:", ")"),
    between(swift("Snippets"), "spoken.words[first] ==", "{"), between(swift("BotMessage"), "spoken.words.dropFirst(start).first ==", "?"),
    // Written out first, or the match below would find pieces such as "won", "ue" and the name "noun". Both spellings: recognition can drop the apostrophe.
    between(swift("ScreenQuestion"), "let noun", "static func asks").replace(/\\\(\w+\)/g, " ").replace("dialog(?:ue)?", "dialog|dialogue")
      .replace("pop ?up", "pop up|popup").replace("what(?:'?s| is)", "what's|whats|what is").replace(/(\w+)'\?(\w+)/g, "$1'$2|$1$2"),
  ].join("\n").replace(/\/\/.*/g, "");
  const spokenWords = new Set([...patterns.matchAll(/"([^"\n]*)"/g)].flatMap(m => m[1].replace(/\\./g, " ").match(/[a-z]{2,}(?:'[a-z]+)?/g) ?? []));
  for (const word of ["dialogue", "popup", "what's", "whats", "won't", "wont", "doesnt", "isnt", "compiling", "screen", "snippet", "bot", "insert", "message", "would", "make"]) assert.ok(spokenWords.has(word), word);
  assert.ok(spokenWords.has("skip") && spokenWords.has("bullet") && spokenWords.has("turquoise") && spokenWords.has("weather"), [...spokenWords].join(" "));
  assert.deepEqual([...spokenWords].filter(w => !matcher.run(`isCommon(${JSON.stringify(w)})`)), []);
}
{
  // While a save runs, the form is frozen and can't be closed.
  const p = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  let release = p.slow();
  await p.submit();
  assert.equal(p.$("#fixFrame").disabled, true);
  assert.ok(p.notes().includes("Saving…"), p.notes());
  await p.press({ act: "close" });
  assert.equal(p.$("#fixDialog").open, true);
  let kept = false;
  p.$("#fixDialog").fire("cancel", null, { preventDefault() { kept = true; } });
  assert.ok(kept);
  p.$("#fixDialog").close(); // a browser may close it anyway
  assert.equal(p.$("#fixDialog").open, true);
  // Ten4 saves it, but the page lost sight of Ten4 meanwhile.
  p.server.offline = true;
  await p.run("pollState()");
  await release();
  assert.ok(p.notes().includes("Saved."), p.notes());
  assert.equal(p.$("#fixFrame").disabled, false);
  p.server.offline = false;
  await p.run("pollState()");
  await p.press({ act: "undo" });
  assert.deepEqual(p.server.config.replacements, { a: "1" });
}
{
  // The answer got lost: say so, and say what the list has now.
  const p = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  p.server.lost = true;
  await p.submit();
  assert.ok(p.notes().includes("isn't clear") && p.notes().includes("now has “cube” → “Kube”"), p.notes());
  assert.ok(!p.notes().includes("Not saved"), p.notes());
  // The fix in the list may be another tab's, so there is nothing to undo.
  p.server.lost = false;
  assert.equal(p.$("#fixUndo").hidden, true);
  await p.press({ act: "undo" });
  assert.deepEqual(p.server.config.replacements, { a: "1", cube: "Kube" });
  const q = await fixing(["Restart the cube."], { heard: "cube", should: "Kube" });
  const answer = q.server.answer;
  q.server.answer = async (path, opts) => { if (opts?.method === "PUT") throw new Error("no answer"); return answer(path, opts); };
  await q.submit();
  assert.ok(q.notes().includes("isn't clear") && q.notes().includes("now has no fix for “cube”"), q.notes());
  q.server.answer = answer;
  await q.submit();
  assert.deepEqual(q.server.config.replacements, { cube: "Kube" });
  // The same when the answer to Undo gets lost.
  q.server.answer = async (path, opts) => { if (opts?.method === "PUT") throw new Error("no answer"); return answer(path, opts); };
  await q.press({ act: "undo" });
  assert.ok(q.notes().includes("isn't clear") && q.notes().includes("now has “cube” → “Kube”"), q.notes());
  assert.equal(q.$("#fixUndo").hidden, true);
}
{
  // A card row that can't be saved stops the save, here and in the card, and the draft stays.
  for (const [left, right, reason] of [["", "orphan", "“orphan” has no"], ["a", "2", "“a” is on the left twice"], ["cafe\u0301", "x", "twice"]]) {
    const p = await fixing(["Restart the cube."], { fixes: { a: "1", "caf\u00e9": "2" }, heard: "cube", should: "Kube" });
    p.$("#addRep").fire("click");
    p.$("#addRep").fire("click"); // an empty row is fine
    [p.$("#reps").rows[2].fields[0].value, p.$("#reps").rows[2].fields[1].value] = [left, right];
    p.$("#fixForm").fire("input");
    await p.press({ act: "saveCard" });
    assert.ok(p.notes().includes(reason), p.notes());
    assert.ok(p.$("#fixNotes").html.includes('data-act="card"'));
    p.$("#saveReps").fire("click");
    await settle();
    assert.ok(p.toasts.at(-1).includes(reason), p.toasts.at(-1));
    assert.deepEqual(p.server.puts, []);
    assert.equal(p.$("#reps").rows[2].fields[1].value, right);
  }
}
for (const edited of [false, true]) {
  // Two tabs: a card save that waits behind a slow save can't erase a fix the other tab saved meanwhile.
  const b = await fixing(["Restart the cube."], { fixes: { base: "B" }, heard: "cube", should: "Kube" });
  const a = openPage(b.server), row = () => a.$("#reps").rows[0].fields[1];
  await settle();
  const release = b.slow();
  a.run('save({ outputMode: "compare" })');
  await settle();
  if (edited) { row().value = "draft"; a.$("#reps").fire("input"); }
  a.$("#saveReps").fire("click");
  b.server.slow = null; // only that first save is slow
  await b.submit();
  assert.deepEqual(b.server.config.replacements, { base: "B", cube: "Kube" });
  await a.run("pollState()");
  await release();
  assert.deepEqual(b.server.config.replacements, { base: "B", cube: "Kube" });
  assert.equal(row().value, edited ? "draft" : "B");
}
{
  // The form and the card share one list: a draft made from an older version is refused in the form too, and
  // after a fix the card goes on from the new version.
  const p = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  const edit = text => { p.$("#reps").rows[0].fields[1].value = text; p.$("#reps").fire("input"); };
  edit("draft");
  p.server.config.replacements = { a: "1", other: "tab" };
  await p.run("pollState()");
  await p.press({ act: "saveCard" });
  assert.deepEqual(p.server.config.replacements, { a: "1", other: "tab" });
  assert.ok(p.notes().includes("changed somewhere else") && p.notes().includes("unsaved edits"), p.notes());
  assert.equal(p.$("#reps").rows[0].fields[1].value, "draft");
  const q = await fixing(["Restart the cube."], { fixes: { a: "1" }, heard: "cube", should: "Kube" });
  await q.submit();
  q.$("#reps").rows[0].fields[1].value = "2";
  q.$("#reps").fire("input");
  q.$("#saveReps").fire("click");
  await settle();
  assert.deepEqual(q.server.config.replacements, { a: "2", cube: "Kube" });
}
{
  // New history waits while the form is open.
  const p = await fixing(["Restart the cube."], { heard: "cube", should: "Kube" });
  const rows = [spoken("New cube."), spoken("Restart the cube.")];
  p.server.answer = (answer => (path, opts) => path.startsWith("/api/history") ? [200, { rows, size: 2, before: 0, fileID: "" }] : answer(path, opts))(p.server.answer);
  await p.run("pollHistory()");
  assert.equal(p.run("history.length"), 1);
  await p.press({ act: "close" });
  await p.run("pollHistory()");
  assert.equal(p.run("history[0].localText"), "New cube.");
}
{
  // A common word needs a second click, and a longer phrase is offered.
  const p = await fixing(["Restart their now."], { heard: "their", should: "there" });
  assert.ok(p.notes().includes("everyday speech"), p.notes());
  await p.submit();
  assert.deepEqual(p.server.puts, []);
  p.type("their", "they're"); // another fix starts over
  await p.submit();
  assert.deepEqual(p.server.puts, []);
  await p.press({ act: "longer", i: "0" });
  assert.deepEqual([p.$("#fixHeard").value, p.$("#fixShould").value], ["Restart their", "Restart they're"]);
  p.type("their", "there");
  await p.submit();
  p.type("their", "ther"); // typing takes the first click back, even when the same words return
  p.type("their", "there");
  await p.submit();
  assert.deepEqual(p.server.puts, []);
  await p.submit();
  assert.deepEqual(p.server.config.replacements, { their: "there" });
}
{
  // So does a word the fix would change in more than three other dictations.
  const others = n => ["Ask atlas.", ...Array(n).fill("The atlas is here."), ...Array(9).fill("Atlas is right.")];
  const few = await fixing(others(3), { heard: "atlas", should: "Atlas" });
  assert.ok(few.notes().includes("changed 4 of 13"), few.notes()); // the rest are right already
  await few.submit();
  assert.equal(few.server.puts.length, 1);
  const many = await fixing(others(4), { heard: "atlas", should: "Atlas" });
  assert.ok(many.notes().includes("change 4 other"), many.notes());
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
  renderStats() {}, renderHistory() {}, listInUse: () => false,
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
