# Ten4

Push-to-talk dictation with on-device speech-to-text, plus a voice front end for
[Claude Code](https://claude.com/claude-code). Menu-bar app for macOS, tray app for Windows.

- **Dictation:** hold a key, talk, let go: the text is pasted where your cursor is. Speech-to-text runs
  locally (NVIDIA's Parakeet TDT models: via Core ML and [FluidAudio](https://github.com/FluidInference/FluidAudio)
  on macOS; sherpa-onnx on the CPU or OpenVINO on an Intel NPU on Windows). Spoken numbers become digits
  ("fifty percent" → 50%, "at four thirty" → 4:30) and "comma", "question mark" etc. become punctuation.
  Filler sounds ("um", "uh", "er") are left out of what's pasted; "like", "so" and "you know" stay.
- **Ask Claude:** a second hotkey (macOS) or "Hey Claude, …" (both platforms) sends the request to the Claude Code CLI
  (`claude -p`) running on your machine, with your own Claude Code settings and connectors, and shows the
  reply in a small floating panel.
- **Optional Home Assistant (macOS):** simple light commands ("turn off the office lights", "set the living
  room to 40%") go straight to Home Assistant's REST API without Claude.

The Windows version lives in [`windows/`](windows/README.md) and has its own README.

## macOS

Requires macOS 14+, Apple Silicon, Xcode / Swift 6 toolchain.

```sh
swift build -c release          # binary at .build/release/Ten4
sh scripts/build.sh             # builds Ten4.app, signs it, installs it to ~/Applications and relaunches it
```

`scripts/build.sh` signs with `SIGN_ID` if you set it (a name or SHA-1 from `security find-identity -v -p codesigning`);
otherwise with the identity that signed the installed `~/Applications/Ten4.app`, otherwise with your only "Apple
Development" identity (with several it lists them and stops: set `SIGN_ID`). A stable signing identity keeps the
Microphone and Accessibility permissions across rebuilds; an ad-hoc build (`SIGN_ID=-`) works but macOS asks again
after every rebuild. On first launch, grant Microphone and Accessibility (used to paste and to read
the hotkeys). Ten4 loads cached speech models offline. New downloads use pinned Hugging Face revisions and are checked in a separate folder before installation.

For "Ask Claude" and Claude polish, install [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) and
sign in once in a terminal. Ten4 runs it with whatever account the CLI is signed into; it strips API-key and
provider environment variables from the child process so a key exported in your shell doesn't switch it to
API billing.

### New in 0.6.0

- [Snippets](#snippets): “insert the office address” pastes a saved text. **Off until you save one** in the settings.
- [Notes](#notes): “note to self, …” adds a line to today's note in Obsidian. **Off until you set** `notesVault`.
- [Bot messages](#bot-messages): “tell Atlas …” sends a message to an Orca bot. **Off until you list** one in `bots`.
- [Screen questions](#screen-questions): “what's this error?” is answered with a picture of the window in front. **Off until
  you turn it on** in the menu.
- **Fix this word** in the history turns a word Ten4 got wrong into a word fix. There is nothing to set up.
- A request can be [stopped](#stopping-a-request) from the moment you let go of the keys.

### Everyday use

- **Hold fn**: dictate into the focused app. **fn+Shift** (or add Shift while holding fn): lock, so it keeps
  listening after you let go; it stops after 2.5 s of quiet or at the next fn press.
- **Hold left ⌃⌥**: ask Claude. Double-tap for hands-free.
- Menu → output mode: **Local only** (paste the on-device text), **Claude polish** (Claude cleans up the text
  first, ~2 s, in dictation order), **Compare** (paste local, log Claude's version for the comparison report).
- Open settings from **Open Ten4…** in the menu. Reopen it there after restarting the app to authorize the tab.
  Use Open config… / Reload config after editing the file. If it cannot be read, Ten4 warns you and keeps
  your last valid settings or Local defaults. An unreadable file leaves Launch at login alone.
  Fix the file and reload before saving again. The menu link works once for one minute. History
  starts with the latest 2,000 entries. Loading older entries extends search and statistics.
- To fix a word Ten4 keeps getting wrong, select it in the history on the settings page and press **Fix this word**.
  Before you save it you see an estimate of the loaded dictations it would have changed. You can undo it right after.

Ten4 checks the original process, window and available field before touching the clipboard
and again before sending paste to that process. If Accessibility lacks window data, a single
visible app window can establish the destination. New typing, ambiguous focus or an intervening
copy can stop delivery. Use **Copy last result** in the menu to recover the text. Ten4 restores
its temporary clipboard only while it still owns that change. If any format cannot be read,
Ten4 explains why it left the clipboard alone. Accessibility and the workspace must
identify the same app. A helper must be embedded in the foreground app, own the
verified window and field, and report the same elements as the app. Ten4 sends
the key to the verified owner. Unsupported panels and missing app identity leave
the result in memory. Ten4 retries one transient Accessibility timeout. If a web
field in Safari, Mail or another editor reports a different owner without this
proof, use **Copy last result** and paste manually. The OS cannot confirm insertion.

**Speech diagnostics…** shows the app version, configured and active speech models, load and
fallback state. Core ML chooses execution hardware. Ten4 cannot measure individual compute units
or compilation cache hits.

After recording, choose **Dictation profile** in the menu for that app. Settings are saved in
`profiles` by bundle identifier. Choose **Use global settings** to reset. Identified apps without a profile use
global settings. When identity is missing, dictation stays local. “Hey Claude, stop”
can still cancel a local request when the spoken trigger is enabled. Each optional
profile keeps dictation local and disables spoken triggers.
Terminal bypasses replacements, filler removal and spoken number and punctuation conversion,
and drops a final sentence period. Recognition itself may supply punctuation. Technical
(for example in Orca) uses local vocabulary replacements and spoken punctuation without a
rewrite. Email adds a missing sentence ending. Casual drops a final period. Check technical
commands before running them. Explicit Ask remains separate.

When both the original and current apps are identified, standalone Spotify
controls and simple weather, time, date and joke requests can continue after
a focus change, without the app name or selection. This also works when the
app is known but a window is unavailable. Notes and bot messages don't need the
original window either. Other requests need the original destination. If Ask cannot
verify it, recover your spoken request with **Copy last result**. Spoken triggers still follow the original profile.

Local mode keeps ordinary dictation on device. The Ask Claude hotkey and spoken trigger still work.
Turn on **Disable spoken trigger** to dictate greetings literally. Misheard names only work after
“hey”, “hay”, “hate” or “heh”. The real “Claude” also works with “hi”, “okay”, “ok” and “yo”.

If the microphone changes sample rate during recording, Ten4 converts each segment to 16 kHz
and joins them. On both platforms, spoken “ten four” becomes “10-4” even in a sentence, except
in times like “at ten four” and ages like “ten four year olds” (10 four-year-olds).
The digits “104” and “10 4” count only as standalone dictations.

### Selection commands

Highlight text first and hold left ⌃⌥. Say “turn this into bullet points”, “make this uppercase”,
“remove the extra spaces” or “number these lines”. These exact commands run offline before
any provider or tool routing. Lists use one item per nonblank line. With fn alone these
sentences are ordinary local dictation. Saying them with the wake phrase gives a reminder
to use the Ask gesture and keeps the selection offline. An “um” in them doesn't matter.

For an AI rewrite, ask “rewrite this” with the Ask gesture or say “Hey Claude, rewrite this”.
Requests referring to a highlight can send up to 20,000 characters to Claude with tools disabled.
“What is this?” requires readable text. For Spotify, ask “what song is this?”.
Ten4 uses Accessibility selected text or a readable range and never simulates Copy.
If Accessibility cannot read a selection, even a question such as “explain this” stops
with a warning. “Summarize this email” and “read these notes” use a verified
highlight when present. Everyday references such as “add milk to that shopping list”
omit the selection. Before sending a highlight, Ten4 checks the original field,
text and range. For a read-only question, an editor without range support can
supply the same exact text twice. Replacement always requires a verified range.

Review the proposed text. **Apply** checks the original window, control, text, range and input
again. **Copy** writes only the proposed result to the clipboard. **Cancel** or waiting one
minute leaves the original untouched. If verification fails, use **Copy last result**.
Keep the original highlight in place until you decide.

### Voice commands

Snippets, notes and bot messages need the Ask gesture: hold left ⌃⌥, with or without “Hey Claude” in front. With fn, “Hey
Claude, note to self …” only shows a reminder, and normal dictation types all of them as text. A recognized command never
goes to Claude, and word fixes can't turn it into another kind of command.

You can start a note, message or snippet with “okay”, “so”, “hey”, “please”, “can you”, “I need to” and the like. If Ten4
doesn't recognize a command, it tries again without the hesitations in the opening, as in “tell, um, Atlas …”. A request
it still doesn't recognize is an ordinary one, so it can go to Claude. In a note or message your hesitations stay.

If a sentence could be more than one thing, the first of these gets it: “scratch that”, a note, a bot message, a snippet,
the offline selection commands, Spotify and the other quick requests, lights, a screen question. So “note to self, what's
this error?” is a note. Everything else goes to Claude. A command that isn't set up is skipped, except that “note to
self” and “insert snippet …” say so.

To switch one off again:

- **Snippets:** delete them in the settings and save.
- **Notes:** set `notesVault` to `""` in `config.json`, then choose Reload config in the menu.
- **Bot messages:** set `bots` to `{}` in the same way.
- **Screen questions:** choose the same menu item again. If `config.json` can't be saved, they are off only until Ten4
  restarts or you reload the config, and Ten4 says so.
- A word fix stays until you remove it under **Word fixes** in the settings.

“Scratch that” is recognized but not set up yet. It says so and keeps your words in Copy last result.

#### Snippets

Hold left ⌃⌥ and say “insert the office address” or “paste office address” to paste text you saved under that name in
Settings → Snippets. The whole sentence has to be the verb and a saved name; “the”, “my”, “please” and openings such as
“okay” or “can you” are optional. Numbers match however they are said or saved, so “insert room one” finds “room 1”. The
text is pasted exactly as saved and nothing is sent to Claude. As for a dictation, the app and window have to be the same
and you can't have clicked or typed since you started; otherwise it waits in Copy last result. Some apps don't report
which field has the cursor. Text on one line is still pasted there.

In a shell, a line break can run what comes before it. So text with line breaks, tabs or other control
characters goes to Copy last result instead of a terminal, an editor with a terminal inside (VS Code,
JetBrains, Zed and similar), a terminal on a web page that Ten4 recognizes, or a field it cannot identify or check.
Ten4 knows common terminals. For any other, choose the **Terminal** profile in the menu. Technical counts too.

Save up to 100 snippets, 10,000 characters each and 400 KB in all. A name can't start with “snippet”.
They are stored unencrypted in `config.json`, so keep passwords out of them. History records that a
snippet was used, not its text.

Edit snippets on the settings page rather than in `config.json`. If a name is repeated exactly in the file, only
one of the two is kept, without a warning. Ten4 does notice a snippet that is empty or too long, and names that
differ but sound the same, such as “OK” and “ok”. If you reload such a file, Ten4 keeps the previous settings, snippets
included. If Ten4 starts with one, no snippet is inserted. Either way settings can't be saved until you fix the file and
reload it.

#### Notes

“Note to self, order more cable” adds `- 14:05 order more cable` to the end of today's daily note in an Obsidian
vault. Turn it on with one line in `config.json`, then choose Reload config in the menu:
`"notesVault": "~/Documents/Notes"`. If the key is already in the file, change its value: a second line with the same key is
ignored without a warning. An empty value turns it off.

With the first note, macOS may ask whether Ten4 may use that folder. Allow it. Until then Ten4 says that the note is kept.

“Okay, make a quick note to self” and similar openings work too. Wordings that could mean something else, such as
“note for myself” or a misheard “not to self”, need a comma, colon or full stop behind them, which recognition writes at a pause.
For “note to sell …” or “note to self employed …” without one, Ten4 asks whether you meant a note and sends nothing to Claude.

Ten4 uses the vault's own daily note folder, date format and template, and Obsidian doesn't have to be open. Its
Daily notes core plugin has to be on. Ten4 only adds to the end and never changes text that is already there. A note
belongs to the day you said it. If the vault, the daily note or its iCloud download isn't available, the note waits in
`pending-notes.jsonl` in Ten4's private folder, unencrypted, and Ten4 tries again with your next note and when it starts.
A note can be cancelled until it is saved there. From then on you can ask something else while it is being added.
History keeps your words, as for other requests.

If today's note doesn't exist yet, the template may use `{{title}}`, `{{date}}`, `{{time}}` and formats such as
`{{date:dddd, MMMM D, YYYY}}`. With other template fields, open today's note in Obsidian first.

#### Bot messages

“Tell Atlas the build passed” (or “ask”, or “message”) hands a message to an [Orca](https://www.onorca.dev) bot. List the
bots in `config.json` as spoken name → Orca name, such as `"bots": {"Atlas": "Atlas", "at last": "Atlas"}`. If `bots` is
already in the file, change its value: a second line with the same key is ignored without a warning. A name that is often
misheard can be listed a second time under what was heard, as “at last” is here. A preview shows the bot and the whole
message, and nothing is sent until you press Send. The bot answers in its own chat in Orca. Only listed names count. One
that is a letter off, or two from seven letters up, or only partly heard, stops with “Did you mean Atlas?”, and words
like “me” and “everyone” are never bot names. **A name Ten4 doesn't recognize is an ordinary request, so the words go to
Claude,** also after “tell bot”. That includes names of up to three letters that are a letter off. Like every other
request, a message stays in Ten4's history on this Mac, also when you cancel it. If Ten4 cannot confirm that a message
arrived, check the bot’s chat before sending again. `orcaPath` is only needed if the `orca` command is not in
`~/.local/bin` or `/Applications/Orca.app`.

#### Stopping a request

Hold fn and say “Hey Claude, stop” to cancel an Ask request, from the moment you release the keys. The menu and the
settings page can cancel it too. Then you can ask again right away. Left ⌃⌥ doesn't work for this, because nothing is
recorded with it while a request runs. Ten4 doesn't listen for “Hey Claude” in an app with a dictation profile, or anywhere
with **Disable spoken trigger** on. Use the menu or the settings page then.

While a request finishes after its text was pasted, its note saved or its message sent, Ten4 says that it is too late.
Once it has ended, Ten4 says that Claude isn't working on anything. A request Claude is working on stops too, but what
was already sent to Claude stays sent.

### Screen questions

Off until you turn on **Screen questions (send a window picture)** in the menu. macOS then asks for the Screen & System
Audio Recording permission (Screen Recording on older macOS). Reopen Ten4 after allowing it.

With it on, hold left ⌃⌥ and ask one of these about the window in front. Ten4 sends Claude one picture of that window
with your question:

- “what's this error?”, also “what's this error here?” and “what's this error mean?”
- “what does this error mean?” or “say?”, “explain this error” or “explain this error to me”
- “tell me what this error is” or “means”, “how do I fix this error?”, “why am I getting this error?”
- “why won't this compile?” or “why doesn't this compile?”, also with build, run or load
- “why isn't this compiling?” or “why is this not compiling?”, also with building, running or loading
- “what's on my screen?”, “what am I looking at?”, “what's wrong in this window?” or “with this window?”

“Error” can also be warning, alert, dialog or pop-up, and “message”, “box”, “window” or “code” can follow it, as in “error
message”. In the “why” questions, “this” can be “this page”, “this app”, “this code” or “this project”. You can start with
“okay”, “so”, “hey”, “Claude”, “please”, or “can you” or “could you”, and hesitate (“what's, um, this error?”). Ten4
leaves the “um” out of the question; history keeps it.

Any other wording is an ordinary request and never takes a picture through this feature. Claude can't see the window then.
Neither does dictation with fn: “Hey Claude, what's this error?” with fn only shows a reminder, unless it can use
highlighted text. If “this error” or “this code” refers to text you highlighted, Ten4 sends that text and no picture. With
warning, alert, dialog, pop-up and the other questions it ignores highlighted text, takes a picture and says so. The
spelling “dialogue” counts as dialog. Only “this dialogue” on its own, with text highlighted, is an ordinary request and takes no
picture, because it can also mean a conversation. Say “dialog box” then. A request never holds both.

The panel names the app before the picture is taken. Ten4 sends nothing, and says why, if you click or type after you
started to ask, if the window, app or field changed, if more than one window fits, if a password field has the cursor, if
any app has secure keyboard input on (as Terminal can), if the app is in `screenBlockedApps` or has no name, if you turn
the setting off in the meantime, or if it can't tell. Some apps don't say which field has the cursor; those are refused
too. Your question stays in Copy last result.

**What it cannot catch:** a password or other secret shown as plain text on a web page, in a terminal or in any other
window that isn't blocked, including a password manager inside a browser. Look at the window before you ask. An ordinary
window is pictured with the dialogs attached to it. If the dialog itself is the window in front, it is pictured alone, though
on macOS 14.0 and 14.1 its window may be in the picture too.

**The permission reaches further than this feature.** macOS extends it to the programs Ten4 starts, and the Claude Code
behind an ordinary Ask can run commands. Ten4 blocks the usual one, `screencapture`, and tells Claude never to capture the
screen, whether the setting is on or off. That is a guard, not a wall: another program could still do it. To be sure, take
the permission away in System Settings.

The picture is made smaller if its long edge is over 1,568 pixels. Ten4 keeps it in memory only and passes it to
`claude -p` through standard input, with no tools, no connectors and no saved session, on the account the CLI is signed
into. It is not in history, which does keep your question and Claude's answer. Holding fn and saying “Hey Claude, stop”
works at every step, but it can't take back a picture that was already sent. In an app with a dictation profile, or with the
spoken trigger disabled, use the menu or the settings page.

### Returning to a prior build

Before testing, keep a private copy of the previous signed app, the Ten4 config file and the
relevant model folders in `~/Library/Application Support/FluidAudio/Models`. **Speech
diagnostics…** shows which version is running. If you allowed screen recording, take that permission away in System
Settings first, because 0.5.0 doesn't keep Claude from using `screencapture`. Quit before switching back, use
the same signing identity and restore your saved config. Keep a copy of the newer config too: the first time
0.5.0 saves its settings, it drops your snippets, `bots`, `orcaPath`, `notesVault`, `screenQuestions` and
`screenBlockedApps`. Restore only the corresponding model folders if necessary. Other apps can share the
FluidAudio cache.

### Configuration

`~/Library/Application Support/Ten4/config.json` (written on first launch; every key is optional):

| Key | Default | Meaning |
|---|---|---|
| `outputMode` | `local` | `local`, `claude` or `compare`. Existing files without this key retain Compare |
| `profiles` | `{}` | dictation profile per app, by bundle identifier. The menu writes it |
| `disableWake` | `false` | Ignore the spoken trigger |
| `keepFailedAudio` | `false` | Keep the latest failed recording, including Ask Claude, in `last-failed.wav` |
| `historyDays` | `0` | Keep history indefinitely. A positive day count enables expiry at startup and daily |
| `speechModel` | `parakeet-v2` | `parakeet-v2`, `parakeet-v3`, `parakeet-ultra`, `phonon-2`, `parakeet-110m` |
| `preferredMic` | `""` | part of an input device's name; empty = the system default input |
| `claudePath` | `~/.local/bin/claude` | the Claude Code CLI |
| `polishModel`, `quickModel`, `agentModel` | `sonnet`, `haiku`, CLI default | models for polish, the quick agent tier and the full agent tier |
| `agentPermissionMode` | `auto` | Claude Code permission mode for voice requests |
| `replacements` | a few examples | whole-word, case-insensitive fixes applied to the local text, e.g. `{"cloud code": "Claude Code"}` |
| `removeFillers` | `true` | leave filler sounds out of pasted dictation (requests to Claude keep them, except screen questions) |
| `fillerWords` | `["um", "uh", "er", "erm", "hm", "hmm", "mm", "mhm"]` | whole words, any case; stretched ("ummm") and stuttered ("u-um") spellings match too. Words in capitals ("ER") and units after a number ("5 mm") are left alone |
| `vocabulary` | `["Claude", "Claude Code", "Home Assistant"]` | spellings the Claude polish should prefer (names, products) |
| `snippets` | `{}` | spoken name → text to paste, e.g. `{"office address": "1 Example Street"}`. Up to 100, 400 KB in all |
| `notesVault` | `""` | folder of an Obsidian vault for “note to self”, e.g. `~/Documents/Notes`; empty = off |
| `bots` | `{}` | spoken name → Orca bot for “tell Atlas …”, e.g. `{"Atlas": "Atlas"}`; empty = off |
| `orcaPath` | `""` | the `orca` command; empty = look in `~/.local/bin` and `/Applications/Orca.app` |
| `screenQuestions` | `false` | answer “what's this error?” with a picture of the front window. The menu turns it on and asks for the permission |
| `screenBlockedApps` | common password managers and Keychain Access | bundle identifiers or names of apps never pictured. An identifier also covers those under it, with or without `.*` at the end. A list you write replaces the built-in one |
| `silenceStopSeconds` | `2.5` | hands-free recordings stop after this much quiet; 0 = off |
| `sounds` | `false` | start/stop sounds |
| `launchAtLogin` | `true` | start Ten4 when you log in. The menu has the same switch |
| `homeAssistantURL` | `""` | e.g. `http://homeassistant.local:8123`; empty = Home Assistant features off |
| `homeAssistantTokenFile` | `~/.config/ten4/ha-token` | file holding a Home Assistant long-lived access token (keep it `chmod 600`) |
| `maxColorTempKelvin` | `3500` | colour temperatures Ten4 sends to Home Assistant are capped here (warm light); 0 = no cap |
| `onDeviceCleanup` | `false` | reserved for a later version; does nothing yet |

Ten4 stores plaintext dictations, requests, replies and errors in the private app support folder
(`log.jsonl`). Open comparison report creates `report.html` there. **Delete history…** removes
the log, report and saved audio. Enabling expiry clears the report so it can be rebuilt from retained
entries. The settings page loads recent entries first. Search and statistics cover the loaded pages.

### Home Assistant

With `homeAssistantURL` set, light commands Ten4 can match exactly (on/off, brightness, colour, warm/cool white
for a light, a room (area) or a light within a room) run straight against Home Assistant. Anything else goes to
Claude. Ten4's loopback proxy adds the Home Assistant token to outbound requests. It grants the agent
a separate per-launch credential through its environment. The settings page uses its own credential.
Reload config to change or disable the connection. Decimal levels skip the direct command path.

### Offline checks

Run `swift test -j 4`, `dotnet run --project windows/Check -- test` and `node scripts/check-web.mjs`
from the repository root. They use synthetic inputs and temporary files.

### Testing without the mic

```sh
.build/release/Ten4 --transcribe file.wav [--polish]       # transcribe a WAV (and optionally polish it)
.build/release/Ten4 --ha-match "turn off the office lights"  # what the Home Assistant path would do; no service calls
.build/release/Ten4 --dictation "so, um, the plan"           # what a local dictation of a phrase pastes
.build/release/Ten4 --check-phrases test-phrases/fillers.tsv # shared phrase list; Windows' `check test` runs it too
```

## Windows

See [`windows/README.md`](windows/README.md). Short version: `dotnet publish` from `windows/App`, or
`sh scripts/package-windows.sh` to build the release zip (runs on macOS too).

## License

MIT, see [`LICENSE`](LICENSE). Third-party components, icons and speech models are listed in
[`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md).
